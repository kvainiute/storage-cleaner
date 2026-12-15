import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var docker: DockerModel
    @State private var tab = Tab.cleanup

    enum Tab { case cleanup, docker, largeFiles }

    var body: some View {
        VStack(spacing: 0) {
            DiskHeader()
            Picker("", selection: $tab) {
                Text("Cleanup").tag(Tab.cleanup)
                Text("Docker").tag(Tab.docker)
                Text("Large files").tag(Tab.largeFiles)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal)
            .padding(.bottom, 8)

            switch tab {
            case .cleanup: CategoriesView()
            case .docker: DockerView()
            case .largeFiles: LargeFilesView()
            }
        }
        .toolbar {
            Button {
                model.refresh()
                if tab == .docker { docker.load() }
            } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
        .alert(model.message ?? "", isPresented: Binding(
            get: { model.message != nil },
            set: { if !$0 { model.message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        }
    }
}

struct DiskHeader: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let used = max(0, model.totalBytes - model.freeBytes)
        let ratio = model.totalBytes > 0 ? Double(used) / Double(model.totalBytes) : 0

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.volumeName).font(.title2.bold())
                Spacer()
                Text("\(formatBytes(model.freeBytes)) free of \(formatBytes(model.totalBytes))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ProgressView(value: ratio)
                .tint(ratio > 0.9 ? .red : ratio > 0.75 ? .orange : .accentColor)
            Text("\(formatBytes(used)) used (\(Int(ratio * 100))%)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

// MARK: - Cleanup

private enum PendingDelete: Identifiable {
    case bulk(CleanupCategory)
    case item(CleanupItem, CleanupCategory)

    var id: String {
        switch self {
        case .bulk(let c): "bulk-" + c.id
        case .item(let i, _): i.url.path
        }
    }
}

struct CategoriesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var expanded = Set<String>()
    @State private var pending: PendingDelete?

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(model.categories) { category in
                    if category.hasBreakdown && !category.items.isEmpty {
                        DisclosureGroup(isExpanded: binding(for: category.id)) {
                            ForEach(category.items.filter { $0.size >= 1_000_000 }) { item in
                                ItemRow(item: item) { pending = .item(item, category) }
                            }
                            let small = category.items.filter { $0.size < 1_000_000 }
                            if !small.isEmpty {
                                Text("\(small.count) more under 1 MB · \(formatBytes(small.reduce(0) { $0 + $1.size }))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } label: {
                            CategoryHeader(category: category) { pending = .bulk(category) }
                        }
                    } else {
                        CategoryHeader(category: category) { pending = .bulk(category) }
                    }
                }
            }
            Divider()
            HStack {
                Text("Low-impact reclaimable: \(formatBytes(model.reclaimable))").font(.headline).monospacedDigit()
                Spacer()
                ImpactLegend()
            }
            .padding()
        }
        .confirmationDialog(dialogTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { p in
            switch p {
            case .bulk(let c):
                Button("Delete \(formatBytes(c.bulkSize))", role: .destructive) { model.cleanLowImpact(in: c) }
            case .item(let i, let c):
                Button("Delete \(formatBytes(i.size))", role: .destructive) { model.delete(i, from: c) }
            }
        } message: { p in
            Text(dialogMessage(p))
        }
    }

    private var dialogTitle: String {
        switch pending {
        case .bulk(let c): "\(c.bulkLabel): \(c.name)?"
        case .item(let i, _): "Delete \(i.info.name)?"
        case nil: ""
        }
    }

    private func dialogMessage(_ p: PendingDelete) -> String {
        switch p {
        case .bulk(let c):
            let names = c.bulkItems.prefix(8).map { "• \($0.info.name) (\(formatBytes($0.size)))" }.joined(separator: "\n")
            let more = c.bulkItems.count > 8 ? "\n…and \(c.bulkItems.count - 8) more" : ""
            let skipped = c.items.count - c.bulkItems.count
            let skippedText = skipped > 0 ? "\n\nSkipped: \(skipped) medium/high-impact item(s) or caches of running apps. Delete those one by one." : ""
            return "Permanently deletes \(c.bulkItems.count) item(s):\n\(names)\(more)\(skippedText)"
        case .item(let i, _):
            var text = "\(i.info.impact.label): \(i.info.note)\n\n\(i.url.path)"
            if i.appRunning { text += "\n\nThe app is running. Quit it first or it may misbehave." }
            return text + "\n\nThis is permanent."
        }
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } }
        )
    }
}

struct CategoryHeader: View {
    @EnvironmentObject private var model: AppModel
    let category: CleanupCategory
    let onClean: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(category.name).font(.body.weight(.semibold))
                    if !category.hasBreakdown, let item = category.items.first {
                        ImpactBadge(impact: item.info.impact)
                    }
                }
                Text(category.hasBreakdown ? category.detail : (category.items.first?.info.note ?? category.detail))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()

            if category.accessDenied {
                Button("Grant access…") { model.openFullDiskAccessSettings() }
                    .help("Needs Full Disk Access in System Settings › Privacy & Security")
            } else if category.scanned && !model.busy {
                Text(formatBytes(category.size)).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
            } else {
                ProgressView().controlSize(.small).frame(minWidth: 70, alignment: .trailing)
            }

            RevealButton(url: category.url)

            Button(category.bulkLabel, action: onClean)
                .disabled(category.bulkSize == 0 || model.busy)
                .help(category.hasBreakdown ? "Deletes only low-impact items; skips caches of running apps" : "")
        }
        .padding(.vertical, 4)
    }
}

struct ItemRow: View {
    @EnvironmentObject private var model: AppModel
    let item: CleanupItem
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.info.name).lineLimit(1)
                    ImpactBadge(impact: item.info.impact)
                    if item.appRunning {
                        Text("Running").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Text(item.info.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text(formatBytes(item.size)).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
            RevealButton(url: item.url)
            Button("Delete", action: onDelete).disabled(model.busy)
        }
        .padding(.vertical, 2)
    }
}

struct RevealButton: View {
    @EnvironmentObject private var model: AppModel
    let url: URL

    var body: some View {
        Button { model.reveal([url]) } label: { Image(systemName: "folder") }
            .buttonStyle(.borderless)
            .help("Show in Finder")
    }
}

struct ImpactLegend: View {
    var body: some View {
        HStack(spacing: 6) {
            ImpactBadge(impact: .low).help("Recreated automatically; at most a slower next run")
            ImpactBadge(impact: .medium).help("Costs time: re-downloads, re-indexing, rebuilds, or loses non-critical data")
            ImpactBadge(impact: .high).help("Breaks something until you act, or loses data you may need")
        }
    }
}

// MARK: - Docker

struct DockerView: View {
    @EnvironmentObject private var docker: DockerModel
    @State private var pending: DockerAction?

    var body: some View {
        Group {
            switch docker.state {
            case .idle, .loading:
                VStack { Spacer(); ProgressView("Asking Docker…"); Spacer() }.frame(maxWidth: .infinity)
            case .unavailable(let reason):
                unavailable(reason)
            case .ready:
                content
            }
        }
        .onAppear { docker.loadIfNeeded() }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { action in
            Button(action.impact == .high ? "Delete permanently" : "Run", role: .destructive) { docker.perform(action) }
        } message: { action in
            Text("\(action.impact.label): \(action.detail)\n\nRuns: \(action.command)")
        }
        .alert(docker.message ?? "", isPresented: Binding(get: { docker.message != nil }, set: { if !$0 { docker.message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func unavailable(_ reason: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "shippingbox").font(.system(size: 36)).foregroundStyle(.secondary)
            Text(reason).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            if let disk = docker.vmDisk {
                Text("\(disk.label): \(formatBytes(disk.size)) on disk").font(.callout).monospacedDigit()
            }
            HStack {
                if docker.desktopApp != nil { Button("Start Docker") { docker.openDesktopApp() } }
                Button("Retry") { docker.load() }.keyboardShortcut(.defaultAction)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding()
    }

    private var content: some View {
        List {
            Section("Overview") {
                ForEach(docker.usage) { u in
                    HStack {
                        Text(u.type)
                        Text("\(u.total) total, \(u.active) active").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(formatBytes(u.size)).monospacedDigit()
                        Text("\(formatBytes(u.reclaimable)) reclaimable").font(.caption).foregroundStyle(.secondary)
                            .monospacedDigit().frame(minWidth: 130, alignment: .trailing)
                    }
                }
                if let disk = docker.vmDisk {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(disk.label)
                            Spacer()
                            Text(formatBytes(disk.size)).monospacedDigit()
                        }
                        Text("What Docker actually takes on your Mac. It shrinks after pruning once the VM releases freed blocks, which can take a few minutes.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section("Quick cleanup") {
                ForEach(docker.quickActions) { action in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(action.title)
                                ImpactBadge(impact: action.impact)
                            }
                            Text(action.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Text(action.command).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button("Run…") { pending = action }.disabled(docker.busy)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Images (\(docker.images.count))") {
                ForEach(docker.images) { image in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(image.ref).lineLimit(1).truncationMode(.middle)
                            Text("\(image.created) · " + (image.usedBy > 0 ? "used by \(image.usedBy) container(s)" : "not used by any container"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(formatBytes(image.size)).monospacedDigit()
                        Button("Remove…") { pending = docker.removeAction(for: image) }
                            .disabled(docker.busy || image.usedBy > 0)
                            .help(image.usedBy > 0 ? "Remove its containers first" : "")
                    }
                }
            }

            Section("Containers (\(docker.containers.count))") {
                ForEach(docker.containers) { c in
                    HStack(spacing: 12) {
                        Circle().fill(c.running ? .green : .secondary).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name).lineLimit(1)
                            Text("\(c.image) · \(c.status)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if let size = c.size { Text(formatBytes(size)).monospacedDigit() }
                        Button("Remove…") { pending = docker.removeAction(for: c) }
                            .disabled(docker.busy || c.running)
                            .help(c.running ? "Stop the container first" : "")
                    }
                }
            }

            Section("Volumes (\(docker.volumes.count))") {
                ForEach(docker.volumes) { v in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(v.name).lineLimit(1).truncationMode(.middle)
                                ImpactBadge(impact: .high)
                            }
                            Text(volumeCaption(v)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let size = v.size { Text(formatBytes(size)).monospacedDigit() }
                        Button("Delete…") { pending = docker.removeAction(for: v) }
                            .disabled(docker.busy || (v.links ?? 0) > 0)
                            .help((v.links ?? 0) > 0 ? "In use by a container" : "")
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if docker.busy {
                ProgressView("Running…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding()
            }
        }
    }

    private func volumeCaption(_ v: DockerVolume) -> String {
        let usage = v.links.map { $0 > 0 ? "used by \($0) container(s)" : "not attached to any container" } ?? "usage unknown"
        return "Holds persistent data (databases, uploads…) · \(usage)"
    }
}

// MARK: - Large files

struct LargeFilesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection = Set<URL>()
    @State private var confirmTrash = false

    private let home = FileManager.default.homeDirectoryForCurrentUser.path

    var body: some View {
        VStack(spacing: 0) {
            if model.scanningFiles {
                Spacer()
                ProgressView("Scanning your home folder…")
                Spacer()
            } else if !model.filesScanned {
                Spacer()
                VStack(spacing: 12) {
                    Text("Find files over 100 MB in your home folder.").foregroundStyle(.secondary)
                    Button("Scan") { model.scanLargeFiles() }.controlSize(.large).keyboardShortcut(.defaultAction)
                }
                Spacer()
            } else {
                Table(model.largeFiles, selection: $selection) {
                    TableColumn("Name") { Text($0.url.lastPathComponent).lineLimit(1) }
                    TableColumn("Size") { Text(formatBytes($0.size)).monospacedDigit() }.width(90)
                    TableColumn("Modified") { Text($0.modified?.formatted(date: .abbreviated, time: .omitted) ?? "") }.width(110)
                    TableColumn("Location") {
                        Text($0.url.deletingLastPathComponent().path.replacingOccurrences(of: home, with: "~"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                }
                .contextMenu(forSelectionType: URL.self) { urls in
                    Button("Show in Finder") { model.reveal(Array(urls)) }
                    Button("Move to Trash") { selection = urls; confirmTrash = true }
                } primaryAction: { urls in
                    model.reveal(Array(urls))
                }
            }

            Divider()
            HStack {
                Text(summary).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Rescan") { model.scanLargeFiles() }.disabled(model.scanningFiles || !model.filesScanned)
                Button("Show in Finder") { model.reveal(Array(selection)) }.disabled(selection.isEmpty)
                Button("Move to Trash") { confirmTrash = true }.disabled(selection.isEmpty)
            }
            .padding()
        }
        .confirmationDialog("Move \(selection.count) file(s) to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) {
                model.moveToTrash(selection)
                selection = []
            }
        }
    }

    private var summary: String {
        guard model.filesScanned else { return "" }
        let selected = model.largeFiles.filter { selection.contains($0.url) }
        if selected.isEmpty {
            return "\(model.largeFiles.count) files · \(formatBytes(model.largeFiles.map(\.size).reduce(0, +)))"
        }
        return "\(selected.count) selected · \(formatBytes(selected.map(\.size).reduce(0, +)))"
    }
}
