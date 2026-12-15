import AppKit
import Foundation

struct CleanupCategory: Identifiable {
    let id: String
    let name: String
    let detail: String
    let url: URL
    let kind: CategoryKind
    var items: [CleanupItem] = []
    var scanned = false
    var accessDenied = false

    var size: Int64 { items.reduce(0) { $0 + $1.size } }
    var bulkItems: [CleanupItem] { items.filter { $0.info.impact == .low && !$0.appRunning } }
    var bulkSize: Int64 { bulkItems.reduce(0) { $0 + $1.size } }
    var hasBreakdown: Bool {
        if case .flat = kind { return false }
        return true
    }
    var bulkLabel: String {
        if case .trash = kind { return "Empty Trash" }
        return hasBreakdown ? "Clean low-impact" : "Clean"
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var volumeName = ""
    @Published var totalBytes: Int64 = 0
    @Published var freeBytes: Int64 = 0
    @Published var categories: [CleanupCategory] = []
    @Published var largeFiles: [LargeFile] = []
    @Published var scanningFiles = false
    @Published var filesScanned = false
    @Published var busy = false
    @Published var message: String?

    private let home = FileManager.default.homeDirectoryForCurrentUser

    init() {
        categories = Self.knownCategories(home: home)
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
        refresh()
    }

    var reclaimable: Int64 { categories.reduce(0) { $0 + $1.bulkSize } }

    func refresh() {
        refreshDiskStats()
        for c in categories { rescan(c.id) }
    }

    func refreshDiskStats() {
        let s = Scanner.diskStats()
        volumeName = s.name
        totalBytes = s.total
        freeBytes = s.free
    }

    func cleanLowImpact(in category: CleanupCategory) {
        delete(category.bulkItems, from: category, label: category.name)
    }

    func delete(_ item: CleanupItem, from category: CleanupCategory) {
        delete([item], from: category, label: item.info.name)
    }

    private func delete(_ items: [CleanupItem], from category: CleanupCategory, label: String) {
        busy = true
        let freeBefore = freeBytes
        Task.detached(priority: .userInitiated) {
            let failures = items.reduce(0) { $0 + Scanner.delete($1) }
            let rescanned = Scanner.items(in: category.url, name: category.name, kind: category.kind)
            await MainActor.run {
                self.apply(category.id, items: rescanned)
                self.busy = false
                self.refreshDiskStats()
                let removed = items.reduce(0) { $0 + $1.size } - Self.remainingSize(of: items, in: rescanned)
                var text = "Removed \(formatBytes(max(0, removed))) from \(label)."
                if self.freeBytes > freeBefore {
                    text += " Free space is now \(formatBytes(self.freeBytes))."
                }
                if failures > 0 {
                    text += " \(failures) item(s) were in use or protected and were skipped."
                }
                self.message = text
            }
        }
    }

    func scanLargeFiles() {
        scanningFiles = true
        let root = home
        let skipped = [home.appending(path: "Library"), home.appending(path: ".Trash")]
        Task.detached(priority: .userInitiated) {
            let files = Scanner.largeFiles(in: root, skipping: skipped, minSize: 100_000_000, limit: 200)
            await MainActor.run {
                self.largeFiles = files
                self.scanningFiles = false
                self.filesScanned = true
            }
        }
    }

    func moveToTrash(_ urls: Set<URL>) {
        var moved: [URL] = []
        var bytes: Int64 = 0
        for file in largeFiles where urls.contains(file.url) {
            if (try? FileManager.default.trashItem(at: file.url, resultingItemURL: nil)) != nil {
                moved.append(file.url)
                bytes += file.size
            }
        }
        largeFiles.removeAll { moved.contains($0.url) }
        rescan("trash")
        let failed = urls.count - moved.count
        message = "Moved \(moved.count) file(s) to the Trash. Empty the Trash to free \(formatBytes(bytes))."
            + (failed > 0 ? " \(failed) couldn't be moved." : "")
    }

    func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    private func rescan(_ id: String) {
        guard let c = categories.first(where: { $0.id == id }) else { return }
        Task.detached(priority: .utility) {
            let items = Scanner.items(in: c.url, name: c.name, kind: c.kind)
            await MainActor.run { self.apply(id, items: items) }
        }
    }

    private func apply(_ id: String, items: [CleanupItem]?) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[i].items = items ?? []
        categories[i].accessDenied = items == nil
        categories[i].scanned = true
    }

    private nonisolated static func remainingSize(of deleted: [CleanupItem], in rescanned: [CleanupItem]?) -> Int64 {
        let urls = Set(deleted.map(\.url))
        return (rescanned ?? []).filter { urls.contains($0.url) }.reduce(0) { $0 + $1.size }
    }

    private static func knownCategories(home: URL) -> [CleanupCategory] {
        func c(_ id: String, _ name: String, _ detail: String, _ path: String, _ kind: CategoryKind) -> CleanupCategory {
            CleanupCategory(id: id, name: name, detail: detail, url: home.appending(path: path), kind: kind)
        }
        return [
            c("trash", "Trash", "Files you already deleted.", ".Trash", .trash),
            c("caches", "App & tool caches", "~/Library/Caches. Running apps are skipped by bulk clean.", "Library/Caches", .caches),
            c("dotcache", "Developer tool caches", "~/.cache", ".cache", .toolCache),
            c("logs", "Logs", "~/Library/Logs", "Library/Logs", .logs),
            c("derived", "Xcode DerivedData", "Per-project build products and indexes.", "Library/Developer/Xcode/DerivedData", .derivedData),
            c("devicesupport", "Xcode iOS device support", "Debug symbols per iOS version.", "Library/Developer/Xcode/iOS DeviceSupport", .deviceSupport),
            c("archives", "Xcode archives", "Archived builds. Never bulk-cleaned.", "Library/Developer/Xcode/Archives", .archives),
            c("simcaches", "Simulator caches", "CoreSimulator caches.", "Library/Developer/CoreSimulator/Caches",
              .flat(.low, "Simulator dyld and runtime caches. Recreated on next simulator boot (first boot slower).")),
            c("npm", "npm cache", "~/.npm/_cacache", ".npm/_cacache",
              .flat(.low, "Downloaded packages. Next install re-downloads; installed node_modules are untouched.")),
            c("pnpm", "pnpm store", "~/Library/pnpm/store", "Library/pnpm/store",
              .flat(.medium, "Content-addressed package store. Projects may need `pnpm install` again; `pnpm store prune` is the gentler option.")),
            c("yarnberry", "Yarn Berry cache", "~/.yarn/berry/cache", ".yarn/berry/cache",
              .flat(.low, "Global Yarn 2+ cache. Next install re-downloads.")),
            c("gradle", "Gradle caches", "~/.gradle/caches", ".gradle/caches",
              .flat(.low, "Dependencies and build cache. Next build re-downloads everything (slow).")),
            c("maven", "Maven repository", "~/.m2/repository", ".m2/repository",
              .flat(.medium, "Local Maven repo. Dependencies re-download, but artifacts you `mvn install`ed locally are lost.")),
            c("cargo", "Cargo registry", "~/.cargo/registry", ".cargo/registry",
              .flat(.low, "Downloaded crates and their sources. Re-fetched on next build.")),
        ]
    }
}
