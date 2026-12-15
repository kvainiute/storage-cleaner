import AppKit
import Foundation

struct LargeFile: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let size: Int64
    let modified: Date?
}

struct CleanupItem: Identifiable {
    var id: URL { url }
    let url: URL
    let info: ItemInfo
    let size: Int64
    let appRunning: Bool
    var contentsOnly = false
}

enum Scanner {
    private static let sizeKeys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]

    /// Returns nil when the folder can't be read (usually a missing Full Disk Access grant).
    static func items(in folder: URL, name: String, kind: CategoryKind) -> [CleanupItem]? {
        guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: sizeKeys) else {
            return nil
        }
        if case .flat(let impact, let note) = kind {
            let size = children.reduce(0) { $0 + itemSize($1) }
            let info = ItemInfo(name: name, note: note, impact: impact)
            return [CleanupItem(url: folder, info: info, size: size, appRunning: false, contentsOnly: true)]
        }
        return children
            .filter { $0.lastPathComponent != ".DS_Store" }
            .map { url in
                let info = Catalog.describe(url, kind: kind)
                let running = info.bundleID.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty } ?? false
                return CleanupItem(url: url, info: info, size: itemSize(url), appRunning: running)
            }
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
    }

    /// Returns the number of entries that couldn't be removed.
    static func delete(_ item: CleanupItem) -> Int {
        if item.contentsOnly { return removeContents(of: item.url) }
        do {
            try FileManager.default.removeItem(at: item.url)
            return 0
        } catch {
            return FileManager.default.fileExists(atPath: item.url.path) ? max(1, removeContents(of: item.url)) : 0
        }
    }

    static func largeFiles(in root: URL, skipping skipped: [URL], minSize: Int64, limit: Int) -> [LargeFile] {
        let keys = sizeKeys + [.contentModificationDateKey]
        let skipPaths = Set(skipped.map(\.path))
        guard let e = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return [] }

        var found: [LargeFile] = []
        for case let url as URL in e {
            if skipPaths.contains(url.path) {
                e.skipDescendants()
                continue
            }
            let size = fileSize(url)
            guard size >= minSize else { continue }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            found.append(LargeFile(url: url, size: size, modified: modified))
        }
        return Array(found.sorted { $0.size > $1.size }.prefix(limit))
    }

    static func diskStats() -> (name: String, total: Int64, free: Int64) {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys)
        return (v?.volumeName ?? "Disk", Int64(v?.volumeTotalCapacity ?? 0), v?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    static func itemSize(_ url: URL) -> Int64 {
        guard let v = try? url.resourceValues(forKeys: Set(sizeKeys)) else { return 0 }
        if v.isDirectory != true { return fileSize(url) }
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: sizeKeys, options: [], errorHandler: { _, _ in true }) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in e {
            total += fileSize(file)
        }
        return total
    }

    private static func removeContents(of url: URL) -> Int {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else { return 1 }
        var failures = 0
        for item in items {
            do { try fm.removeItem(at: item) } catch { failures += 1 }
        }
        return failures
    }

    private static func fileSize(_ url: URL) -> Int64 {
        guard let v = try? url.resourceValues(forKeys: Set(sizeKeys)), v.isRegularFile == true else { return 0 }
        return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
