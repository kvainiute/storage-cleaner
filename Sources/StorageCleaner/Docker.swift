import AppKit
import Foundation

struct DockerUsage: Identifiable {
    var id: String { type }
    let type: String
    let total: String
    let active: String
    let size: Int64
    let reclaimable: Int64
}

struct DockerImage: Identifiable {
    var id: String { ref + imageID }
    let ref: String
    let imageID: String
    let size: Int64
    let created: String
    let usedBy: Int
    var dangling: Bool { ref.hasPrefix("<none>") }
}

struct DockerContainer: Identifiable {
    let id: String
    let name: String
    let image: String
    let running: Bool
    let status: String
    let size: Int64?
}

struct DockerVolume: Identifiable {
    var id: String { name }
    let name: String
    let size: Int64?
    let links: Int?
}

struct DockerAction: Identifiable {
    var id: String { args.joined(separator: " ") }
    let title: String
    let detail: String
    let impact: Impact
    let args: [String]

    var command: String { "docker " + args.joined(separator: " ") }
}

enum DockerCLI {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path
    private static let searchPaths = [
        "/usr/local/bin", "/opt/homebrew/bin", "\(home)/.docker/bin", "\(home)/.orbstack/bin",
        "/Applications/Docker.app/Contents/Resources/bin", "/Applications/OrbStack.app/Contents/MacOS/xbin",
    ]

    static let binary: URL? = searchPaths
        .map { URL(fileURLWithPath: $0).appending(path: "docker") }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }

    struct Result {
        let ok: Bool
        let out: String
        let err: String
        let timedOut: Bool
    }

    static func run(_ args: [String], timeout: TimeInterval) -> Result {
        guard let binary else { return Result(ok: false, out: "", err: "Docker CLI not found", timedOut: false) }
        let p = Process()
        p.executableURL = binary
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (searchPaths + ["/usr/bin", "/bin"]).joined(separator: ":")
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice

        do { try p.run() } catch {
            return Result(ok: false, out: "", err: error.localizedDescription, timedOut: false)
        }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()

        let timedOut = p.terminationReason == .uncaughtSignal
        return Result(
            ok: p.terminationStatus == 0 && !timedOut,
            out: String(decoding: outData, as: UTF8.self),
            err: String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
            timedOut: timedOut
        )
    }

    static func jsonLines(_ text: String) -> [[String: Any]] {
        text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    static func string(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    static func int(_ v: Any?) -> Int? { Int(string(v)) }

    /// Parses docker's human sizes ("1.2GB", "512kB (virtual 1GB)", "3.4MiB") or raw byte counts.
    static func bytes(_ v: Any?) -> Int64? {
        if let n = v as? NSNumber { return n.int64Value }
        let s = string(v).trimmingCharacters(in: .whitespaces)
        let number = s.prefix { $0.isNumber || $0 == "." }
        let unit = String(s.dropFirst(number.count).drop { $0 == " " }.prefix { $0.isLetter })
        guard let value = Double(number), unit.hasSuffix("B") else { return nil }
        let base: Double = unit.contains("i") ? 1024 : 1000
        let power: Double = switch unit.first?.uppercased() {
        case "K": 1
        case "M": 2
        case "G": 3
        case "T": 4
        case "P": 5
        default: 0
        }
        return Int64(value * pow(base, power))
    }
}

@MainActor
final class DockerModel: ObservableObject {
    enum State: Equatable {
        case idle, loading, ready
        case unavailable(String)
    }

    @Published var state = State.idle
    @Published var usage: [DockerUsage] = []
    @Published var images: [DockerImage] = []
    @Published var containers: [DockerContainer] = []
    @Published var volumes: [DockerVolume] = []
    @Published var vmDisk: (label: String, size: Int64)?
    @Published var busy = false
    @Published var message: String?

    let desktopApp: URL? = ["/Applications/Docker.app", "/Applications/OrbStack.app"]
        .map { URL(fileURLWithPath: $0) }
        .first { FileManager.default.fileExists(atPath: $0.path) }

    var quickActions: [DockerAction] {
        let buildCache = usage.first { $0.type == "Build Cache" }?.reclaimable
        let images = usage.first { $0.type == "Images" }?.reclaimable
        let stopped = containers.filter { !$0.running }.count
        let dangling = self.images.filter(\.dangling).count
        return [
            DockerAction(
                title: "Prune dangling build cache" + (buildCache.map { " · up to \(formatBytes($0))" } ?? ""),
                detail: "Removes build cache not referenced by any image. Builds that relied on those layers re-run those steps.",
                impact: .low, args: ["builder", "prune", "-f"]),
            DockerAction(
                title: "Prune all unused build cache",
                detail: "Removes every cache entry not used by a running build. Next `docker build` of every project starts cold (slow, re-downloads dependencies). Running containers and images are not affected.",
                impact: .medium, args: ["builder", "prune", "-a", "-f"]),
            DockerAction(
                title: "Remove dangling images (\(dangling))",
                detail: "Removes untagged <none> images left behind by rebuilds. Nothing references them.",
                impact: .low, args: ["image", "prune", "-f"]),
            DockerAction(
                title: "Remove stopped containers (\(stopped))",
                detail: "Deletes stopped containers, their writable layer and logs. Anything written inside a container (not in a volume) is lost. `docker compose up` recreates them.",
                impact: .medium, args: ["container", "prune", "-f"]),
            DockerAction(
                title: "Remove all images without containers" + (images.map { " · up to \(formatBytes($0))" } ?? ""),
                detail: "Deletes every image not used by a container, including base images. Next build or run re-pulls/rebuilds them (slow, uses bandwidth).",
                impact: .medium, args: ["image", "prune", "-a", "-f"]),
        ]
    }

    func removeAction(for image: DockerImage) -> DockerAction {
        DockerAction(
            title: "Remove image \(image.ref)",
            detail: "Deletes this image (\(formatBytes(image.size)); layers shared with other images are kept). It has to be pulled or rebuilt to use again.",
            impact: image.dangling ? .low : .medium,
            args: ["image", "rm", image.dangling ? image.imageID : image.ref])
    }

    func removeAction(for container: DockerContainer) -> DockerAction {
        DockerAction(
            title: "Remove container \(container.name)",
            detail: "Deletes the container, its writable layer and logs. Data in named volumes is kept.",
            impact: .medium, args: ["container", "rm", container.id])
    }

    func removeAction(for volume: DockerVolume) -> DockerAction {
        DockerAction(
            title: "Delete volume \(volume.name)",
            detail: "Permanently deletes all data in this volume, e.g. a local database. This cannot be undone.",
            impact: .high, args: ["volume", "rm", volume.name])
    }

    func loadIfNeeded() {
        if state == .idle { load() }
    }

    func load() {
        state = .loading
        Task.detached(priority: .userInitiated) {
            let snapshot = Self.fetch()
            await MainActor.run { self.apply(snapshot) }
        }
    }

    func perform(_ action: DockerAction) {
        busy = true
        Task.detached(priority: .userInitiated) {
            let result = DockerCLI.run(action.args, timeout: 900)
            let snapshot = Self.fetch()
            await MainActor.run {
                self.busy = false
                self.apply(snapshot)
                let lastLine = result.out.split(separator: "\n").last.map(String.init) ?? ""
                self.message = result.ok
                    ? "Done: \(action.command)" + (lastLine.isEmpty ? "" : "\n\(lastLine)")
                    : "Failed: \(action.command)\n\(result.timedOut ? "Timed out." : result.err)"
            }
        }
    }

    func openDesktopApp() {
        if let desktopApp { NSWorkspace.shared.open(desktopApp) }
    }

    private struct Snapshot {
        var error: String?
        var usage: [DockerUsage] = []
        var images: [DockerImage] = []
        var containers: [DockerContainer] = []
        var volumes: [DockerVolume] = []
        var vmDisk: (String, Int64)?
    }

    private func apply(_ s: Snapshot) {
        vmDisk = s.vmDisk.map { (label: $0.0, size: $0.1) }
        if let error = s.error {
            state = .unavailable(error)
            return
        }
        usage = s.usage
        images = s.images
        containers = s.containers
        volumes = s.volumes
        state = .ready
    }

    private nonisolated static func fetch() -> Snapshot {
        var s = Snapshot()
        s.vmDisk = vmDiskSize()
        guard DockerCLI.binary != nil else {
            s.error = "Docker CLI not found. Install Docker Desktop, OrbStack or Colima."
            return s
        }
        let info = DockerCLI.run(["info", "--format", "{{.ServerVersion}}"], timeout: 20)
        guard info.ok else {
            s.error = info.timedOut
                ? "Docker isn't responding. It may be starting up or in Resource Saver mode."
                : "Docker engine isn't running. Start Docker Desktop (or OrbStack/Colima) and retry.\n\(info.err)"
            return s
        }

        s.usage = DockerCLI.jsonLines(DockerCLI.run(["system", "df", "--format", "{{json .}}"], timeout: 60).out).map {
            DockerUsage(
                type: DockerCLI.string($0["Type"]),
                total: DockerCLI.string($0["TotalCount"]),
                active: DockerCLI.string($0["Active"]),
                size: DockerCLI.bytes($0["Size"]) ?? 0,
                reclaimable: DockerCLI.bytes($0["Reclaimable"]) ?? 0)
        }

        s.containers = DockerCLI.jsonLines(DockerCLI.run(["ps", "-a", "-s", "--format", "{{json .}}"], timeout: 60).out).map {
            let state = DockerCLI.string($0["State"])
            let status = DockerCLI.string($0["Status"])
            return DockerContainer(
                id: DockerCLI.string($0["ID"]),
                name: DockerCLI.string($0["Names"]),
                image: DockerCLI.string($0["Image"]),
                running: state.isEmpty ? status.hasPrefix("Up") : state == "running",
                status: status,
                size: DockerCLI.bytes($0["Size"]))
        }
        let usedRefs = s.containers.map(\.image)

        s.images = DockerCLI.jsonLines(DockerCLI.run(["image", "ls", "--format", "{{json .}}"], timeout: 60).out).map {
            let repo = DockerCLI.string($0["Repository"])
            let tag = DockerCLI.string($0["Tag"])
            let id = DockerCLI.string($0["ID"])
            let ref = "\(repo):\(tag)"
            let usedBy = usedRefs.filter { used in
                used == ref || (tag == "latest" && used == repo) || (!id.isEmpty && id.hasPrefix(used.replacingOccurrences(of: "sha256:", with: "")))
            }.count
            return DockerImage(ref: ref, imageID: id, size: DockerCLI.bytes($0["Size"]) ?? 0,
                               created: DockerCLI.string($0["CreatedSince"]), usedBy: usedBy)
        }
        .sorted { $0.size > $1.size }

        s.volumes = volumesWithSizes() ?? DockerCLI.jsonLines(DockerCLI.run(["volume", "ls", "--format", "{{json .}}"], timeout: 30).out).map {
            DockerVolume(name: DockerCLI.string($0["Name"]), size: nil, links: nil)
        }
        return s
    }

    private nonisolated static func volumesWithSizes() -> [DockerVolume]? {
        let result = DockerCLI.run(["system", "df", "-v", "--format", "{{json .Volumes}}"], timeout: 120)
        guard result.ok,
              let raw = try? JSONSerialization.jsonObject(with: Data(result.out.utf8)),
              let list = raw as? [[String: Any]] else { return nil }
        return list.map {
            DockerVolume(name: DockerCLI.string($0["Name"]), size: DockerCLI.bytes($0["Size"]), links: DockerCLI.int($0["Links"]))
        }
        .sorted { ($0.size ?? 0) > ($1.size ?? 0) }
    }

    private nonisolated static func vmDiskSize() -> (String, Int64)? {
        let base = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            ("Docker Desktop disk image", "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"),
            ("Docker Desktop disk image", "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.qcow2"),
        ]
        for (label, path) in candidates {
            let url = base.appending(path: path)
            if let v = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]), let size = v.totalFileAllocatedSize {
                return (label, Int64(size))
            }
        }
        return nil
    }
}
