import SwiftUI
import AppKit

/// Shown only when the `claude` CLI is missing or not logged in yet.
/// Drives `claude auth login` underneath so the app shares the exact CLI session.
struct AuthGateView: View {
    @Bindable var auth: AuthManager
    @State private var authCode = ""
    @State private var copiedInstall = false
    @State private var copiedURL = false
    @State private var showCodeField = false

    private let installCommand = "curl -fsSL https://claude.ai/install.sh | bash"

    var body: some View {
        ZStack {
            Theme.bg
            VStack(spacing: 20) {
                LinnetSpinner(size: 54)

                if auth.state == .cliMissing {
                    missingCLIView
                } else {
                    loginView
                }
            }
            .padding(32)
            .frame(maxWidth: 480)
            .background(RoundedRectangle(cornerRadius: 18).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.border))
            .shadow(color: Color.black.opacity(0.22), radius: 28, y: 12)
            .padding(24)
        }
    }

    @ViewBuilder
    private var loginView: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text("Sign in to Claude")
                    .font(Theme.bold(22))
                    .foregroundStyle(Theme.textStrong)
                Text("Linnet runs on your local Claude Code CLI. Sign in once to connect your account.")
                    .font(Theme.font(Theme.baseSize - 2))
                    .foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if auth.isLoggingIn {
                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for sign-in in your browser…")
                            .font(Theme.font(Theme.baseSize - 2))
                            .foregroundStyle(Theme.text)
                    }

                    if let url = auth.loginURL {
                        HStack(spacing: 8) {
                            Button { NSWorkspace.shared.open(url) } label: {
                                Label("Open sign-in page", systemImage: "arrow.up.forward.app")
                                    .font(Theme.bold(Theme.baseSize - 3))
                                    .foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.plain)

                            Text("·").foregroundStyle(Theme.faint)

                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                copiedURL = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedURL = false }
                            } label: {
                                Label(copiedURL ? "Copied" : "Copy link", systemImage: copiedURL ? "checkmark" : "doc.on.doc")
                                    .font(Theme.font(Theme.baseSize - 3))
                                    .foregroundStyle(copiedURL ? Theme.green : Theme.dim)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if auth.needsCodeInput || showCodeField {
                        HStack(spacing: 8) {
                            TextField("Paste authorization code…", text: $authCode)
                                .textFieldStyle(.plain)
                                .font(Theme.mono(Theme.baseSize - 3))
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
                                .onSubmit { submitCode() }

                            Button("Submit") { submitCode() }
                                .buttonStyle(.plain)
                                .font(Theme.bold(Theme.baseSize - 3))
                                .foregroundStyle(Theme.onAccent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(Theme.accent))
                                .disabled(authCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } else {
                        Button("Have an authorization code?") { showCodeField = true }
                            .buttonStyle(.plain)
                            .font(Theme.font(Theme.baseSize - 3))
                            .foregroundStyle(Theme.faint)
                    }

                    Button("Cancel") {
                        auth.cancelLogin()
                        authCode = ""
                        showCodeField = false
                    }
                    .buttonStyle(.plain)
                    .font(Theme.font(Theme.baseSize - 3))
                    .foregroundStyle(Theme.dim)
                    .padding(.top, 2)
                }
                .padding(.top, 4)
            } else {
                VStack(spacing: 12) {
                    Button {
                        authCode = ""
                        showCodeField = false
                        auth.startLogin(method: .claudeai)
                    } label: {
                        Text("Sign in with Claude")
                            .font(Theme.bold(Theme.baseSize - 1))
                            .foregroundStyle(Theme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing)))
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 12) {
                        Button("API Console") { auth.startLogin(method: .console) }
                            .buttonStyle(.plain)
                            .font(Theme.font(Theme.baseSize - 3))
                            .foregroundStyle(Theme.dim)
                        Text("·").foregroundStyle(Theme.faint)
                        Button("SSO") { auth.startLogin(method: .sso) }
                            .buttonStyle(.plain)
                            .font(Theme.font(Theme.baseSize - 3))
                            .foregroundStyle(Theme.dim)
                        Text("·").foregroundStyle(Theme.faint)
                        Button {
                            auth.check(reprobeSettings: true)
                        } label: {
                            HStack(spacing: 4) {
                                if auth.isChecking { ProgressView().controlSize(.mini) }
                                Text("Check again")
                            }
                        }
                        .buttonStyle(.plain)
                        .font(Theme.font(Theme.baseSize - 3))
                        .foregroundStyle(Theme.dim)
                    }
                }
            }

            if let err = auth.loginError, !err.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.red)
                    Text(err)
                        .font(Theme.font(Theme.baseSize - 3))
                        .foregroundStyle(Theme.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.red.opacity(0.08)))
            }
        }
    }

    @ViewBuilder
    private var missingCLIView: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text("Claude Code CLI Required")
                    .font(Theme.bold(22))
                    .foregroundStyle(Theme.textStrong)
                Text("Linnet drives the official `claude` CLI underneath so it shares your login, tools, MCP servers, and CLAUDE.md.")
                    .font(Theme.font(Theme.baseSize - 2))
                    .foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Install in Terminal:")
                    .font(Theme.font(Theme.baseSize - 3))
                    .foregroundStyle(Theme.dim)
                HStack(spacing: 8) {
                    Text(installCommand)
                        .font(Theme.mono(Theme.baseSize - 3))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(installCommand, forType: .string)
                        copiedInstall = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedInstall = false }
                    } label: {
                        Image(systemName: copiedInstall ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12))
                            .foregroundStyle(copiedInstall ? Theme.green : Theme.dim)
                    }
                    .buttonStyle(.plain)
                    .help("Copy install command")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
            }

            HStack(spacing: 10) {
                Button {
                    auth.check(reprobeSettings: true)
                } label: {
                    HStack(spacing: 6) {
                        if auth.isChecking { ProgressView().controlSize(.mini) }
                        Text("Check Again")
                    }
                    .font(Theme.bold(Theme.baseSize - 2))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing)))
                }
                .buttonStyle(.plain)

                Button("Locate claude…") { pickCLIBinary() }
                    .buttonStyle(.plain)
                    .font(Theme.font(Theme.baseSize - 2))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Theme.surface2))
                    .overlay(Capsule().stroke(Theme.border))
            }
        }
    }

    private func submitCode() {
        let code = authCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        auth.submitAuthCode(code)
        authCode = ""
    }

    private func pickCLIBinary() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = false
        p.prompt = "Select"
        p.message = "Select the `claude` CLI executable"
        if p.runModal() == .OK, let path = p.url?.path {
            CLILocator.setCustomBinary(path)
            auth.check(reprobeSettings: true)
        }
    }
}
