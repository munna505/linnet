import SwiftUI

struct Sidebar: View {
    @Bindable var app: AppModel
    @State private var query = ""
    @State private var collapsed: Set<String> = []

    private var groups: [(cwd: String, sessions: [SessionMeta])] {
        let list = app.index.sessions.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.cwd.localizedCaseInsensitiveContains(query)
        }
        var order: [String] = []
        var map: [String: [SessionMeta]] = [:]
        for s in list {
            if map[s.cwd] == nil { order.append(s.cwd) }
            map[s.cwd, default: []].append(s)
        }
        return order.map { ($0, map[$0]!) }
    }

    /// Sessions that were just created and aren't on disk yet.
    private var unsaved: [LiveSession] {
        let known = Set(app.index.sessions.map(\.id))
        return app.open.values.filter { !known.contains($0.id) }.sorted { $0.title < $1.title }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { app.newSession() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 12, weight: .bold))
                        Text("New session").font(Theme.font(Theme.baseSize - 2))
                        Spacer()
                        Text("⌘N").font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.faint)
                    }
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface2))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border))
                }
                .buttonStyle(.plain)
                Button { app.newSessionPickingFolder() } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 13)).foregroundStyle(Theme.dim)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.border))
                }
                .buttonStyle(.plain).help("New session in folder… (⇧⌘N)")
            }
            .padding(.horizontal, 12).padding(.top, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.faint)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.font(Theme.baseSize - 2))
                    .foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            .padding(.horizontal, 12).padding(.vertical, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: []) {
                    ForEach(unsaved) { s in
                        row(id: s.id, title: s.title, subtitle: "new", running: s.isRunning) { app.selectedID = s.id }
                    }
                    ForEach(groups, id: \.cwd) { g in
                        let isCollapsed = collapsed.contains(g.cwd)
                        Button {
                            withAnimation(.spring(duration: 0.25)) {
                                if isCollapsed { collapsed.remove(g.cwd) } else { collapsed.insert(g.cwd) }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .bold))
                                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                                Text((g.cwd as NSString).lastPathComponent.uppercased())
                                    .font(Theme.bold(Theme.baseSize - 5))
                                    .tracking(0.8)
                                Spacer()
                                Text("\(g.sessions.count)").font(Theme.font(Theme.baseSize - 5))
                            }
                            .foregroundStyle(Theme.dim)
                            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("New session here") { app.newSession(in: g.cwd) }
                            Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: g.cwd) }
                        }
                        if !isCollapsed {
                            ForEach(g.sessions.prefix(30)) { s in
                                row(id: s.id, title: app.open[s.id]?.title ?? s.title,
                                    subtitle: relative(s.modified), running: app.open[s.id]?.isRunning ?? false) { app.select(s) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.never)

            UsageFooter(usage: UsageStore.shared)
        }
        .background(Theme.sidebar)
    }

    private func row(id: String, title: String, subtitle: String, running: Bool, action: @escaping () -> Void) -> some View {
        let selected = app.selectedID == id
        return HStack(spacing: 8) {
            ZStack {
                if running { BloomSpinner(size: 12) }
                else {
                    Circle().fill(app.open[id] != nil ? Theme.accent.opacity(0.8) : Theme.faint.opacity(0.0))
                        .frame(width: 5, height: 5)
                }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.font(Theme.baseSize - 2))
                    .foregroundStyle(selected ? Color.white : Theme.text)
                    .lineLimit(1)
                Text(subtitle).font(Theme.font(Theme.baseSize - 5)).foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 0)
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
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .contextMenu {
            if app.open[id] != nil { Button("Close session") { app.close(id) } }
        }
        .animation(.easeOut(duration: 0.15), value: selected)
    }

    private func relative(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: d, relativeTo: .now)
    }
}

struct UsageFooter: View {
    let usage: UsageStore
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            bar("5-hour", usage.fiveHour)
            bar("Weekly", usage.sevenDay)
        }
        .padding(14)
        .background(Theme.surface.opacity(0.6))
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    @ViewBuilder private func bar(_ label: String, _ w: RateWindow?) -> some View {
        let u = w?.utilization ?? 0
        let color = u > 0.85 ? Theme.red : (u > 0.6 ? Theme.accent2 : Theme.green)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.dim)
                Spacer()
                if let w {
                    Text("\(Int((w.utilization * 100).rounded()))%").font(Theme.bold(Theme.baseSize - 4)).foregroundStyle(color)
                    Text("· " + resets(w.resetsAt)).font(Theme.font(Theme.baseSize - 5)).foregroundStyle(Theme.faint)
                } else {
                    Text("—").font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.faint)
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

    private func resets(_ t: Double) -> String {
        let s = Int(t - Date().timeIntervalSince1970)
        if s <= 0 { return "resetting" }
        if s < 3600 { return "resets in \(s / 60)m" }
        if s < 86400 { return "resets in \(s / 3600)h \((s % 3600) / 60)m" }
        return "resets in \(s / 86400)d \((s % 86400) / 3600)h"
    }
}
