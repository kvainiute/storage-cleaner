import AppKit
import SwiftUI

enum Impact: Int, Comparable {
    case low, medium, high

    static func < (a: Impact, b: Impact) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .low: "Low impact"
        case .medium: "Medium impact"
        case .high: "High impact"
        }
    }

    var color: Color {
        switch self {
        case .low: .green
        case .medium: .orange
        case .high: .red
        }
    }
}

struct ItemInfo {
    var name: String
    var note: String
    var impact: Impact
    var bundleID: String? = nil
}

enum CategoryKind {
    case caches, toolCache, logs, trash, derivedData, deviceSupport, archives
    case flat(Impact, String)
}

enum Catalog {
    private static let libraryCaches: [String: ItemInfo] = [
        "homebrew": .init(name: "Homebrew downloads", note: "Downloaded bottles and sources (same as `brew cleanup -s`). Installed packages are untouched; reinstalls re-download.", impact: .low),
        "pip": .init(name: "pip", note: "Downloaded wheels. Next `pip install` re-downloads.", impact: .low),
        "pypoetry": .init(name: "Poetry", note: "Package and virtualenv cache. Poetry-managed venvs living here must be recreated (`poetry install`).", impact: .medium),
        "yarn": .init(name: "Yarn (v1) cache", note: "Package cache. Next install re-downloads; offline installs stop working.", impact: .low),
        "ms-playwright": .init(name: "Playwright browsers", note: "Browser binaries for Playwright. Tests fail until you run `npx playwright install`.", impact: .high),
        "ms-playwright-go": .init(name: "Playwright (Go) browsers", note: "Browser binaries. Tests fail until reinstalled.", impact: .high),
        "cypress": .init(name: "Cypress binary", note: "Cypress app binary. Re-downloaded by `npx cypress install`; tests fail until then.", impact: .medium),
        "go-build": .init(name: "Go build cache", note: "Compiled packages (same as `go clean -cache`). Next build and test run are slower.", impact: .low),
        "golangci-lint": .init(name: "golangci-lint cache", note: "Lint results cache. Next lint run is slower.", impact: .low),
        "jetbrains": .init(name: "JetBrains IDEs", note: "Indexes and caches. Next project open re-indexes (can take minutes). Settings and plugins are kept.", impact: .medium),
        "cocoapods": .init(name: "CocoaPods", note: "Pod download cache. Next `pod install` re-downloads.", impact: .low),
        "node-gyp": .init(name: "node-gyp headers", note: "Node headers for native modules. Re-downloaded on the next native build.", impact: .low),
        "typescript": .init(name: "TypeScript", note: "Type acquisition cache used by editors. Recreated automatically.", impact: .low),
        "electron": .init(name: "Electron downloads", note: "Downloaded Electron binaries. Re-downloaded on next install.", impact: .low),
        "electron-builder": .init(name: "electron-builder", note: "Packaging tool downloads. Re-downloaded on next build.", impact: .low),
        "pnpm": .init(name: "pnpm metadata", note: "Registry metadata cache. Recreated on next install.", impact: .low),
        "deno": .init(name: "Deno", note: "Remote module and compile cache. Re-fetched on next run.", impact: .low),
        "com.apple.dt.xcode": .init(name: "Xcode", note: "Xcode download and UI caches. Quit Xcode first; it recreates them.", impact: .low, bundleID: "com.apple.dt.Xcode"),
        "google": .init(name: "Google Chrome & co.", note: "Browser cache. Pages load slower once; logins, history and tabs are not affected.", impact: .low, bundleID: "com.google.Chrome"),
        "firefox": .init(name: "Firefox", note: "Browser cache. Pages load slower once; logins and history are not affected.", impact: .low, bundleID: "org.mozilla.firefox"),
        "mozilla": .init(name: "Firefox", note: "Browser cache. Pages load slower once; logins and history are not affected.", impact: .low, bundleID: "org.mozilla.firefox"),
        "com.apple.safari": .init(name: "Safari", note: "Browser cache. Pages load slower once; logins and history are not affected.", impact: .low, bundleID: "com.apple.Safari"),
    ]

    private static let dotCache: [String: ItemInfo] = [
        "huggingface": .init(name: "Hugging Face models", note: "Downloaded models and datasets. Re-downloading can be many GB and take a long time.", impact: .medium),
        "puppeteer": .init(name: "Puppeteer browsers", note: "Chrome for Puppeteer. Scripts fail until `npx puppeteer browsers install chrome`.", impact: .high),
        "ms-playwright": .init(name: "Playwright browsers", note: "Tests fail until `npx playwright install`.", impact: .high),
        "pre-commit": .init(name: "pre-commit", note: "Hook environments. Rebuilt on the next commit (first commit is slow).", impact: .low),
        "uv": .init(name: "uv", note: "Python package cache. Next `uv sync` re-downloads; venvs are not affected.", impact: .low),
        "pip": .init(name: "pip", note: "Downloaded wheels. Next install re-downloads.", impact: .low),
        "bazel": .init(name: "Bazel", note: "Output base and caches. Next build is a full rebuild.", impact: .medium),
        "selenium": .init(name: "Selenium Manager", note: "Browser drivers. Re-downloaded on next run.", impact: .low),
        "turbo": .init(name: "Turborepo", note: "Local task cache. Next run re-executes all tasks.", impact: .low),
        "node": .init(name: "Node tooling (corepack etc.)", note: "Package-manager binaries. Re-fetched on demand.", impact: .low),
    ]

    private static let logs: [String: ItemInfo] = [
        "diagnosticreports": .init(name: "Crash reports", note: "App crash and hang reports. Only needed if you want to debug past crashes.", impact: .medium),
    ]

    static func describe(_ url: URL, kind: CategoryKind) -> ItemInfo {
        let folder = url.lastPathComponent
        let key = folder.lowercased()
        switch kind {
        case .caches:
            return libraryCaches[key] ?? appCache(folder)
        case .toolCache:
            return dotCache[key] ?? .init(name: folder, note: "Tool cache. Usually recreated by its tool on next use.", impact: .low)
        case .logs:
            if let known = logs[key] { return known }
            let app = appName(for: folder)
            return .init(name: app ?? folder, note: "Log files. Only used for troubleshooting.", impact: .low, bundleID: app != nil ? folder : nil)
        case .trash:
            return .init(name: folder, note: "Already in the Trash. Deleting is permanent.", impact: .low)
        case .derivedData:
            let project = projectName(fromDerivedData: folder)
            if project == folder, folder.hasSuffix(".noindex") {
                return .init(name: folder, note: "Shared Xcode cache. Recreated on next build.", impact: .low)
            }
            return .init(name: project, note: "Build products and index for \(project). Next build is a full rebuild; indexing restarts.", impact: .low)
        case .deviceSupport:
            return .init(name: folder, note: "Debug symbols for this OS version. Copied again from the device next time you connect it (takes several minutes). Old versions are safe to drop.", impact: .low)
        case .archives:
            return .init(name: "Archives from \(folder)", note: "Needed to re-export, re-upload, or symbolicate crash reports for builds you shipped.", impact: .high)
        case .flat(let impact, let note):
            return .init(name: folder, note: note, impact: impact)
        }
    }

    private static func appCache(_ folder: String) -> ItemInfo {
        if let app = appName(for: folder) {
            return .init(name: app, note: "\(app) cache. Recreated automatically; the app may be slower on its next launch.", impact: .low, bundleID: folder)
        }
        if let (app, parentID) = parentApp(for: folder) {
            return .init(name: "\(app) (helper/updater)", note: "Cache of a \(app) helper process. Recreated automatically.", impact: .low, bundleID: parentID)
        }
        if folder.lowercased().hasPrefix("com.apple.") {
            return .init(name: "macOS · \(folder.dropFirst("com.apple.".count))", note: "System cache, recreated by macOS. Protected items are skipped.", impact: .low)
        }
        let looksLikeBundleID = folder.split(separator: ".").count >= 3
        return .init(
            name: folder,
            note: looksLikeBundleID ? "Cache of an app that isn't installed anymore. Safe to delete." : "Cache folder. Its owner recreates it on next use.",
            impact: .low
        )
    }

    private static func appName(for bundleID: String) -> String? {
        guard bundleID.contains("."),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private static func parentApp(for bundleID: String) -> (String, String)? {
        var parts = bundleID.split(separator: ".").map(String.init)
        while parts.count > 2 {
            parts.removeLast()
            let candidate = parts.joined(separator: ".")
            if let name = appName(for: candidate) { return (name, candidate) }
        }
        return nil
    }

    private static func projectName(fromDerivedData folder: String) -> String {
        guard let dash = folder.lastIndex(of: "-") else { return folder }
        let hash = folder[folder.index(after: dash)...]
        return hash.count == 28 && hash.allSatisfy(\.isLowercase) ? String(folder[..<dash]) : folder
    }
}

struct ImpactBadge: View {
    let impact: Impact

    var body: some View {
        Text(impact.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(impact.color)
            .background(impact.color.opacity(0.15), in: Capsule())
    }
}
