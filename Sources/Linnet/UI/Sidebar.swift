import SwiftUI
import AppKit

struct Sidebar: View {
    @Bindable var win: WindowModel
    private var app: AppModel { win.app }
    @State private var query = ""
    @State private var collapsed: Set<String> = []
    @State private var expandedGroups: Set<String> = []
    @State private var archiveOpen = false
    @State private var pendingDelete: SessionMeta?
    @State private var pickerOpen = false
    @State private var pickerQuery = ""
    @State private var highlightedIndex = 0
    @State private var scrollTrigger = 0
    @FocusState private var pickerFocused: Bool
    @State private var clickMonitor = PickerClickMonitor()
    /// Advances once a minute so "5 min ago" doesn't go stale while nothing else changes.
    @State private var now = Date()

    private static let relFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private var words: [String] {
        query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Sessions passing `include`, filtered by the search. While searching, title matches
    /// (including AI titles) come first, then chat-text matches; each tier stays newest-first.
    private func search(_ include: (SessionMeta) -> Bool) -> [SessionMeta] {
        let w = words
        let base = app.index.sessions.filter(include)
        guard !w.isEmpty else { return base }
        var byTitle: [SessionMeta] = [], byText: [SessionMeta] = []
        for s in base {
            let title = app.title(for: s).lowercased()
            if w.allSatisfy({ title.contains($0) }) { byTitle.append(s) }
            else if app.index.matches(s, words: w) { byText.append(s) }
        }
        return byTitle + byText
    }

    private var groups: [(cwd: String, sessions: [SessionMeta])] {
        let list = search { !app.archived.contains($0.id) && win.belongs($0.cwd) }
        var order: [String] = []
        var map: [String: [SessionMeta]] = [:]
        for s in list {
            if map[s.cwd] == nil { order.append(s.cwd) }
            map[s.cwd, default: []].append(s)
        }
        return order.map { ($0, map[$0]!) }
    }

    private var archivedList: [SessionMeta] {
        search { app.archived.contains($0.id) && win.belongs($0.cwd) }
    }

    /// Sessions that were just created and aren't on disk yet.
    private var unsaved: [LiveSession] {
        let known = Set(app.index.sessions.map(\.id))
        return app.open.values.filter { !known.contains($0.id) && !app.archived.contains($0.id) && win.belongs($0.cwd) }.sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        VStack(spacing: 0) {

            UsageFooter(usage: UsageStore.shared)
                .padding(.bottom, 4)

            HStack(spacing: 8) {
                Button { win.newSession() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 14, weight: .bold))
                        Text("New session").font(Theme.font(Theme.baseSize))
                        Spacer()
                        Text("⌘N").font(Theme.font(Theme.baseSize - 2)).foregroundStyle(Theme.faint)
                    }
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface2))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border))
                }
                .buttonStyle(.plain)
                Button { win.pickFolderAndSwitch() } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 15)).foregroundStyle(Theme.dim)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border))
                }
                .buttonStyle(.plain).help("Open folder in this window")
            }
            .padding(.horizontal, 12).padding(.top, 10)

            projectPicker
                .padding(.horizontal, 12).padding(.top, 8)

            let currentGroups = groups
            let currentArch = archivedList
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.faint)
                        TextField("Search", text: $query)
                            .textFieldStyle(.plain)
                            .font(Theme.font(Theme.baseSize))
                            .foregroundStyle(Theme.text)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                    .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, words.isEmpty ? 10 : 4)

                    if !words.isEmpty {
                        let n = currentGroups.reduce(0) { $0 + $1.sessions.count } + currentArch.count
                        Text((n == 1 ? "1 match" : "\(n) matches") + (app.index.searchReady ? "" : " · indexing chats…"))
                            .font(Theme.font(Theme.baseSize - 3))
                            .foregroundStyle(Theme.faint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 22).padding(.bottom, 6)
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2, pinnedViews: []) {
                            // Distinct identity from the indexed rows below: once the CLI writes the file the
                            // chat moves there, and a shared id made the lazy stack keep this stale "new" row.
                            ForEach(unsaved, id: \.unsavedKey) { s in
                                row(id: s.id, title: s.title, subtitle: "new", running: s.isRunning) { win.selectedID = s.id }
                            }
                            ForEach(currentGroups, id: \.cwd) { g in
                                // A folder window only ever has one group, and the title bar already names it.
                                let showHeader = win.project == nil
                                let isCollapsed = showHeader && collapsed.contains(g.cwd)
                                if showHeader {
                                    Button {
                                        withAnimation(.spring(duration: 0.25)) {
                                            if isCollapsed { collapsed.remove(g.cwd) } else { collapsed.insert(g.cwd) }
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10, weight: .bold))
                                                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                                            Text((g.cwd as NSString).lastPathComponent.uppercased())
                                                .font(Theme.bold(Theme.baseSize - 3))
                                                .tracking(0.8)
                                            Spacer()
                                            Text("\(g.sessions.count)").font(Theme.font(Theme.baseSize - 3))
                                        }
                                        .foregroundStyle(Theme.dim)
                                        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("New session here") { win.newSession(in: g.cwd) }
                                        if win.project != g.cwd { Button("Open in New Window") { app.openProject(g.cwd) } }
                                        Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: g.cwd) }
                                    }
                                }
                                if !isCollapsed {
                                    let showAll = !words.isEmpty || expandedGroups.contains(g.cwd)
                                    let limit = showAll ? g.sessions.count : 30
                                    ForEach(g.sessions.prefix(limit)) { s in
                                        row(id: s.id, title: app.title(for: s),
                                            subtitle: relative(s.modified), running: app.open[s.id]?.isRunning ?? false) { win.select(s) }
                                    }
                                    if !showAll && g.sessions.count > 30 {
                                        Button("Show all \(g.sessions.count) chats") {
                                            expandedGroups.insert(g.cwd)
                                        }
                                        .buttonStyle(.plain)
                                        .font(Theme.font(Theme.baseSize - 3))
                                        .foregroundStyle(Theme.faint)
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                    }
                                }
                            }
                            if !currentArch.isEmpty {
                                Button {
                                    withAnimation(.spring(duration: 0.25)) { archiveOpen.toggle() }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                            .rotationEffect(.degrees(archiveOpen ? 90 : 0))
                                        Text("ARCHIVED").font(Theme.bold(Theme.baseSize - 3)).tracking(0.8)
                                        Spacer()
                                        Text("\(currentArch.count)").font(Theme.font(Theme.baseSize - 3))
                                    }
                                    .foregroundStyle(Theme.dim)
                                    .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if archiveOpen {
                                    // Distinct identity from the main list so the lazy stack doesn't reuse the un-archived row.
                                    ForEach(currentArch, id: \.archiveKey) { s in
                                        row(id: s.id, title: app.title(for: s), subtitle: relative(s.modified),
                                            running: app.open[s.id]?.isRunning ?? false, archived: s) { win.select(s) }
                                            .id(s.archiveKey)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .scrollIndicators(.never)
                }

                if pickerOpen {
                    ProjectDropdownList(
                        folders: filteredFolders,
                        current: win.project,
                        highlightedIndex: $highlightedIndex,
                        scrollTrigger: scrollTrigger,
                        folderName: folderName,
                        onSelect: selectProject,
                        onRemove: removeProject
                    )
                    .background(AnchorView { clickMonitor.menuView = $0 })
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .transition(.opacity)
                    .zIndex(10)
                }
            }
        }
        // Don't bleed up into the title bar (Color backgrounds extend into safe areas by default).
        .background(Theme.sidebar, ignoresSafeAreaEdges: [])
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                now = Date()
            }
        }
        .confirmationDialog("Delete this chat permanently?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { meta in
            Button("Delete", role: .destructive) {
                if win.selectedID == meta.id { win.selectedID = nil }
                withAnimation(.easeOut(duration: 0.15)) { app.deletePermanently(meta) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { meta in
            Text("“\(app.title(for: meta))” will be removed from disk. This can't be undone.")
        }
    }

    private var projectFolders: [String] {
        var list = app.recentProjects
        if let cur = win.project, !list.contains(cur), !app.hiddenProjects.contains(cur), FileManager.default.fileExists(atPath: cur) {
            list.insert(cur, at: 0)
        }
        return list
    }

    private func folderName(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private var filteredFolders: [String] {
        let all = projectFolders
        let q = pickerQuery.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        var tier0: [String] = [] // exact folder name
        var tier1: [String] = [] // prefix of folder name
        var tier2: [String] = [] // substring of folder name
        var tier3: [String] = [] // fuzzy subsequence of folder name
        var tier4: [String] = [] // substring of full path
        for p in all {
            let name = folderName(p).lowercased()
            if name == q { tier0.append(p) }
            else if name.hasPrefix(q) { tier1.append(p) }
            else if name.contains(q) { tier2.append(p) }
            else if isSubsequence(q, of: name) { tier3.append(p) }
            else if p.lowercased().contains(q) { tier4.append(p) }
        }
        return tier0 + tier1 + tier2 + tier3 + tier4
    }

    private func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var idx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[idx...].firstIndex(of: ch) else { return false }
            idx = haystack.index(after: found)
        }
        return true
    }

    private var suggestedFolder: String? {
        let list = filteredFolders
        guard !list.isEmpty else { return nil }
        return list[min(max(0, highlightedIndex), list.count - 1)]
    }

    private func openPicker() {
        pickerQuery = ""
        highlightedIndex = 0
        withAnimation(.easeOut(duration: 0.12)) { pickerOpen = true }
        DispatchQueue.main.async { pickerFocused = true }
        clickMonitor.start { closePicker() }
    }

    private func closePicker() {
        clickMonitor.stop()
        withAnimation(.easeOut(duration: 0.1)) { pickerOpen = false }
        pickerQuery = ""
        pickerFocused = false
    }

    private func removeProject(_ folder: String) {
        withAnimation(.easeOut(duration: 0.15)) { app.hideProject(folder) }
        let count = filteredFolders.count
        if highlightedIndex >= count { highlightedIndex = max(0, count - 1) }
        pickerFocused = true
    }

    private func selectProject(_ folder: String) {
        closePicker()
        win.switchProject(folder)
    }

    private func selectHighlighted() {
        guard let target = suggestedFolder else { closePicker(); return }
        selectProject(target)
    }

    private var projectPicker: some View {
        HStack(spacing: 8) {
            Image(systemName: pickerOpen ? "magnifyingglass" : "folder.fill")
                .font(.system(size: 12))
                .foregroundStyle(pickerOpen ? Theme.faint : Theme.accent)
                .frame(width: 14)

            if pickerOpen {
                ZStack(alignment: .leading) {
                    if pickerQuery.isEmpty {
                        Text(win.title)
                            .font(Theme.font(Theme.baseSize - 1))
                            .foregroundStyle(Theme.faint)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    } else if let match = suggestedFolder {
                        let name = folderName(match)
                        if name.lowercased().hasPrefix(pickerQuery.lowercased()), name.count > pickerQuery.count {
                            HStack(spacing: 0) {
                                Text(pickerQuery).opacity(0)
                                Text(String(name.dropFirst(pickerQuery.count)))
                                    .foregroundStyle(Theme.faint)
                            }
                            .font(Theme.font(Theme.baseSize - 1))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                        }
                    }

                    TextField("", text: $pickerQuery)
                        .textFieldStyle(.plain)
                        .font(Theme.font(Theme.baseSize - 1))
                        .foregroundStyle(Theme.text)
                        .focused($pickerFocused)
                        .onSubmit { selectHighlighted() }
                        .onKeyPress(.downArrow) {
                            let n = filteredFolders.count
                            guard n > 0 else { return .ignored }
                            highlightedIndex = (highlightedIndex + 1) % n
                            scrollTrigger += 1
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            let n = filteredFolders.count
                            guard n > 0 else { return .ignored }
                            highlightedIndex = (highlightedIndex - 1 + n) % n
                            scrollTrigger += 1
                            return .handled
                        }
                        .onKeyPress(.tab) {
                            guard let match = suggestedFolder else { return .ignored }
                            let name = folderName(match)
                            if pickerQuery.lowercased() != name.lowercased() {
                                pickerQuery = name
                                return .handled
                            }
                            return .ignored
                        }
                        .onKeyPress(.escape) {
                            closePicker()
                            return .handled
                        }
                }
            } else {
                Text(win.title)
                    .font(Theme.font(Theme.baseSize - 1))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }

            if pickerOpen, let match = suggestedFolder, !pickerQuery.isEmpty {
                let name = folderName(match)
                if !name.lowercased().hasPrefix(pickerQuery.lowercased()) {
                    Text(name)
                        .font(Theme.font(Theme.baseSize - 3))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(1)
                }
            }

            Button {
                if pickerOpen { closePicker() } else { openPicker() }
            } label: {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface2))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(pickerOpen ? Theme.accent.opacity(0.7) : Theme.border))
        .background(AnchorView { clickMonitor.boxView = $0 })
        .demoTarget("projectPicker")
        .contentShape(Rectangle())
        .onTapGesture {
            if !pickerOpen { openPicker() } else { pickerFocused = true }
        }
        .onChange(of: pickerQuery) { _, _ in highlightedIndex = 0 }
        .onChange(of: pickerFocused) { _, focused in
            if !focused && pickerOpen {
                // Defer slightly so a tap inside the dropdown can run first if it moved focus.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if pickerOpen && !pickerFocused { closePicker() }
                }
            }
        }
        .onDisappear { clickMonitor.stop() }
        .help(win.project.map { "Switch project folder (\($0))" } ?? "Switch project folder")
    }

    private func row(id: String, title: String, subtitle: String, running: Bool, archived: SessionMeta? = nil, action: @escaping () -> Void) -> some View {
        SidebarRow(
            id: id,
            title: title,
            subtitle: subtitle,
            running: running,
            selected: win.selectedID == id,
            isOpen: app.open[id] != nil,
            archived: archived,
            action: action,
            onClose: { win.close(id) },
            onArchive: { withAnimation(.easeOut(duration: 0.15)) { win.archive(id) } },
            onUnarchive: { withAnimation(.easeOut(duration: 0.15)) { app.unarchive(id) } },
            onRequestDelete: { pendingDelete = $0 }
        )
    }

    private func relative(_ d: Date) -> String {
        // A file written a moment ago can carry a timestamp a hair ahead of now, which read "in 0s".
        Self.relFormatter.localizedString(fromTimeInterval: min(-1, d.timeIntervalSince(max(now, Date()))))
    }
}

struct SidebarRow: View {
    let id: String
    let title: String
    let subtitle: String
    let running: Bool
    let selected: Bool
    let isOpen: Bool
    let archived: SessionMeta?
    let action: () -> Void
    let onClose: () -> Void
    let onArchive: () -> Void
    let onUnarchive: () -> Void
    let onRequestDelete: (SessionMeta) -> Void

    @State private var hover = false

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .light)).foregroundStyle(Theme.dim)
                .frame(width: 24, height: 24).hoverHighlight(radius: 6)
        }
        .buttonStyle(.plain).help(help)
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if running { PuzzleCubeSpinner(size: 12) }
                else {
                    Circle().fill(isOpen ? Theme.accent.opacity(0.8) : Theme.faint.opacity(0.0))
                        .frame(width: 5, height: 5)
                }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.font(Theme.baseSize))
                    .foregroundStyle(selected ? Theme.textStrong : Theme.text)
                    .lineLimit(1)
                Text(subtitle).font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 0)
            if hover {
                if let meta = archived {
                    iconButton("arrow.uturn.backward", help: "Restore", action: onUnarchive)
                    DeleteIconButton { onRequestDelete(meta) }
                } else {
                    iconButton("archivebox", help: "Archive", action: onArchive)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(selected ? Theme.accent.opacity(0.13) : .clear)
        )
        .overlay(alignment: .leading) {
            if selected {
                RoundedRectangle(cornerRadius: 2).fill(Theme.accent).frame(width: 3, height: 18).offset(x: -2)
            }
        }
        .hoverHighlight()
        .onHover { hover = $0 }
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .contextMenu {
            if isOpen { Button("Close session", action: onClose) }
            if let meta = archived {
                Button("Restore", action: onUnarchive)
                Button("Delete Permanently…") { onRequestDelete(meta) }
            } else {
                Button("Archive", action: onArchive)
            }
        }
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// Material-style outlined trash can; turns red on hover.
private extension SessionMeta {
    var archiveKey: String { "archived:" + id }
}

private extension LiveSession {
    var unsavedKey: String { "unsaved:" + id }
}

struct DeleteIconButton: View {
    var help: String = "Delete permanently"
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            TrashShape()
                .fill(hover ? Theme.red : Theme.dim, style: FillStyle(eoFill: true))
                .frame(width: 16, height: 16)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Theme.red.opacity(0.12) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .help(help)
    }
}

/// Material Icons `delete_outline` (24×24 grid), drawn as a filled even-odd path.
struct TrashShape: Shape {
    func path(in r: CGRect) -> Path {
        let k = min(r.width, r.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * k, y: r.minY + y * k) }
        var path = Path()
        // Body: M6 19c0 1.1.9 2 2 2h8c1.1 0 2-.9 2-2V7H6z
        path.move(to: p(6, 19))
        path.addCurve(to: p(8, 21), control1: p(6, 20.1), control2: p(6.9, 21))
        path.addLine(to: p(16, 21))
        path.addCurve(to: p(18, 19), control1: p(17.1, 21), control2: p(18, 20.1))
        path.addLine(to: p(18, 7)); path.addLine(to: p(6, 7)); path.closeSubpath()
        // Hollow: M8 9h8v10H8z
        path.move(to: p(8, 9)); path.addLine(to: p(16, 9)); path.addLine(to: p(16, 19)); path.addLine(to: p(8, 19)); path.closeSubpath()
        // Lid + handle: M15.5 4l-1-1h-5l-1 1H5v2h14V4z
        path.move(to: p(15.5, 4)); path.addLine(to: p(14.5, 3)); path.addLine(to: p(9.5, 3)); path.addLine(to: p(8.5, 4))
        path.addLine(to: p(5, 4)); path.addLine(to: p(5, 6)); path.addLine(to: p(19, 6)); path.addLine(to: p(19, 4)); path.closeSubpath()
        return path
    }
}

struct ProjectDropdownList: View {
    let folders: [String]
    let current: String?
    @Binding var highlightedIndex: Int
    let scrollTrigger: Int
    let folderName: (String) -> String
    let onSelect: (String) -> Void
    let onRemove: (String) -> Void
    @State private var measuredHeight: CGFloat?
    @State private var hovered: String?

    private var targetHeight: CGFloat {
        let fallback = min(CGFloat(max(1, folders.count)) * 31 + 12, 280)
        return min(max(measuredHeight ?? fallback, 38), 280)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if folders.isEmpty {
                Text("No matching folders")
                    .font(Theme.font(Theme.baseSize - 1))
                    .foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 10)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(folders.enumerated()), id: \.element) { idx, p in
                                let isCurrent = current == p
                                let isHighlighted = idx == min(max(0, highlightedIndex), folders.count - 1)
                                Button { onSelect(p) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isCurrent ? "folder.fill" : "folder")
                                            .font(.system(size: 12))
                                            .foregroundStyle(isCurrent || isHighlighted ? Theme.accent : Theme.dim)
                                            .frame(width: 16)
                                        Text(folderName(p))
                                            .font(isCurrent || isHighlighted ? Theme.bold(Theme.baseSize - 1) : Theme.font(Theme.baseSize - 1))
                                            .foregroundStyle(isCurrent || isHighlighted ? Theme.textStrong : Theme.text)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        if hovered == p {
                                            DeleteIconButton(help: "Remove from list") { onRemove(p) }
                                                .padding(.vertical, -4)
                                        } else if isHighlighted && !isCurrent {
                                            Text("↩")
                                                .font(Theme.font(Theme.baseSize - 3))
                                                .foregroundStyle(Theme.faint)
                                        } else if isCurrent {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(Theme.accent)
                                        }
                                    }
                                    .padding(.horizontal, 8).padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7)
                                            .fill(isHighlighted ? Theme.accent.opacity(0.16) : .clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(p)
                                .onHover { h in
                                    if h { highlightedIndex = idx; hovered = p } else if hovered == p { hovered = nil }
                                }
                                .help(Paths.display(p))
                            }
                        }
                        .padding(6)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredHeight = $0 }
                    }
                    .scrollIndicators(.never)
                    .frame(height: targetHeight)
                    .onChange(of: scrollTrigger) { _, _ in
                        guard highlightedIndex >= 0, highlightedIndex < folders.count else { return }
                        proxy.scrollTo(folders[highlightedIndex], anchor: .center)
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border))
        .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
    }
}

final class PickerClickMonitor {
    weak var boxView: NSView?
    weak var menuView: NSView?
    private var monitor: Any?

    func start(onOutside: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self else { return event }
            if let w = self.boxView?.window, event.window === w {
                let pt = event.locationInWindow
                let inBox = self.boxView.map { $0.bounds.contains($0.convert(pt, from: nil)) } ?? false
                let inMenu = self.menuView.map { $0.bounds.contains($0.convert(pt, from: nil)) } ?? false
                if !inBox && !inMenu {
                    DispatchQueue.main.async { onOutside() }
                }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { stop() }
}

struct AnchorView: NSViewRepresentable {
    let assign: (NSView) -> Void
    final class Coordinator { weak var assigned: NSView? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.assigned = v
        DispatchQueue.main.async { assign(v) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        if context.coordinator.assigned !== v {
            context.coordinator.assigned = v
            DispatchQueue.main.async { assign(v) }
        }
    }
}

struct UsageFooter: View {
    let usage: UsageStore
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(alignment: .leading, spacing: 10) {
                bar("5-hour", usage.fiveHour, now: ctx.date)
                bar("Weekly", usage.sevenDay, now: ctx.date)
                if let fable = usage.fable {
                    bar(fable.label, RateWindow(utilization: fable.utilization, resetsAt: fable.resetsAt), now: ctx.date)
                }
            }
        }
        .padding(14)
        .background(Theme.surface.opacity(0.6))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    @ViewBuilder private func bar(_ label: String, _ saved: RateWindow?, now: Date) -> some View {
        // Past its reset time the saved number is out of date: the window starts over empty.
        let expired = saved.map { $0.resetsAt > 0 && $0.resetsAt <= now.timeIntervalSince1970 } ?? false
        let w = expired ? RateWindow(utilization: 0, resetsAt: 0) : saved
        let u = min(1, max(0, w?.utilization ?? 0))
        let color = u > 0.85 ? Theme.red : (u > 0.6 ? Theme.accent2 : Theme.green)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).font(Theme.font(Theme.baseSize - 2)).foregroundStyle(Theme.dim)
                Spacer()
                if let w {
                    Text("\(Int((w.utilization * 100).rounded()))%").font(Theme.bold(Theme.baseSize - 2)).foregroundStyle(color)
                    if w.resetsAt > 0 {
                        Text("· " + resets(w.resetsAt, now: now)).font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.faint)
                    }
                } else {
                    Text("—").font(Theme.font(Theme.baseSize - 2)).foregroundStyle(Theme.faint)
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.surface2)
                    Capsule().fill(LinearGradient(colors: [color.opacity(0.7), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, g.size.width * u))
                        .animation(.spring(duration: 0.6), value: u)
                }
            }
            .frame(height: 5)
        }
    }

    private func resets(_ t: Double, now: Date) -> String {
        let s = Int(t - now.timeIntervalSince1970)
        if s < 3600 { return "resets in \(s / 60)m" }
        if s < 86400 { return "resets in \(s / 3600)h \((s % 3600) / 60)m" }
        return "resets in \(s / 86400)d \((s % 86400) / 3600)h"
    }
}
