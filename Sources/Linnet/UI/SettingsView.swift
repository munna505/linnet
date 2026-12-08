import SwiftUI
import AppKit

struct SettingsView: View {
    @Bindable private var theme = ThemeSettings.shared
    @Bindable private var auth = AuthManager.shared

    @AppStorage("notifyOnFinish") private var notifyOnFinish = true
    @AppStorage("autoTitleSessions") private var autoTitleSessions = true
    @AppStorage("enableChrome") private var enableChrome = true
    @AppStorage("defaultFolder") private var defaultFolder = ""
    @AppStorage("defaultModel") private var defaultModel = ""
    @AppStorage("defaultEffort") private var defaultEffort = ""
    @AppStorage("defaultPermissionMode") private var defaultPermissionMode = PermissionMode.manual.rawValue

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            defaultsTab
                .tabItem { Label("Defaults", systemImage: "slider.horizontal.3") }
            accountTab
                .tabItem { Label("Account & CLI", systemImage: "person.crop.circle") }
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .preferredColorScheme(theme.appearance.colorScheme)
    }

    private var generalTab: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $theme.appearance) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 12) {
                    Text("Text size")
                    Slider(value: $theme.baseSize, in: 11...24, step: 1)
                    Text("\(Int(theme.baseSize.rounded())) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                    Button("Reset") {
                        theme.baseSize = ThemeSettings.defaultSize
                    }
                    .disabled(abs(theme.baseSize - ThemeSettings.defaultSize) < 0.5)
                }
            }

            Section("Behavior") {
                Toggle("Notify when a background reply finishes", isOn: $notifyOnFinish)
                Toggle("Auto-generate AI session titles", isOn: $autoTitleSessions)
            }
        }
        .formStyle(.grouped)
    }

    private var defaultsTab: some View {
        Form {
            Section("New Sessions") {
                Picker("Default model", selection: Binding(
                    get: {
                        if defaultModel.isEmpty { return "" }
                        return ModelOption.all.first { $0.matches(defaultModel) }?.id ?? defaultModel
                    },
                    set: { defaultModel = $0 }
                )) {
                    Text("CLI Default (\(ModelOption.label(for: ResolvedSettings.shared.model)))").tag("")
                    Divider()
                    ForEach(ModelOption.all) { m in
                        Text(m.label).tag(m.id)
                    }
                }

                Picker("Default effort", selection: $defaultEffort) {
                    Text("CLI Default" + (ResolvedSettings.shared.effort.map { " (\($0))" } ?? "")).tag("")
                    Divider()
                    ForEach(EffortMenu.levels, id: \.self) { level in
                        Text(level.capitalized).tag(level)
                    }
                }

                Picker("Permission mode", selection: $defaultPermissionMode) {
                    ForEach(PermissionMode.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }

                Toggle("Enable Chrome browser integration (--chrome)", isOn: $enableChrome)
            }

            Section("Workspace") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Default folder")
                        Text(displayDefaultFolder)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if !defaultFolder.isEmpty {
                        Button("Reset") { defaultFolder = "" }
                    }
                    Button("Choose…") { pickDefaultFolder() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var accountTab: some View {
        Form {
            Section("Claude Account") {
                if let st = auth.status, st.loggedIn {
                    LabeledContent("Status", value: "Signed in")
                    if let email = st.email, !email.isEmpty {
                        LabeledContent("Email", value: email)
                    }
                    if let plan = st.planLabel {
                        LabeledContent("Plan", value: plan)
                    }
                    if let method = st.authMethod, !method.isEmpty {
                        LabeledContent("Method", value: method)
                    }
                    HStack {
                        Button("Refresh") { auth.check(reprobeSettings: true) }
                            .disabled(auth.isChecking)
                        Spacer()
                        Button("Sign Out", role: .destructive) { auth.logout() }
                    }
                } else {
                    LabeledContent("Status", value: auth.state == .cliMissing ? "CLI not installed" : "Not signed in")
                    HStack {
                        Button("Refresh") { auth.check(reprobeSettings: true) }
                            .disabled(auth.isChecking)
                        Spacer()
                        if auth.state != .cliMissing {
                            Button("Sign In…") { auth.state = .needsLogin }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }

            Section("Claude Code CLI") {
                LabeledContent("Binary") {
                    Text((auth.cliPath ?? "Not found").replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let v = auth.cliVersion {
                    LabeledContent("Version", value: v)
                }
                HStack {
                    Button("Locate Binary…") { pickCLIBinary() }
                    if UserDefaults.standard.string(forKey: "claudeBinary") != nil {
                        Button("Auto-detect") {
                            CLILocator.setCustomBinary(nil)
                            auth.check(reprobeSettings: true)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { auth.refreshVersionIfNeeded() }
    }

    private var displayDefaultFolder: String {
        let path = defaultFolder.isEmpty ? AppModel.fallbackFolder() : defaultFolder
        return path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func pickDefaultFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Select"
        if !defaultFolder.isEmpty {
            p.directoryURL = URL(fileURLWithPath: defaultFolder)
        }
        if p.runModal() == .OK, let path = p.url?.path {
            defaultFolder = path
        }
    }

    private func pickCLIBinary() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = false
        p.prompt = "Select"
        if p.runModal() == .OK, let path = p.url?.path {
            CLILocator.setCustomBinary(path)
            auth.check(reprobeSettings: true)
        }
    }
}
