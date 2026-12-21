import SwiftUI

@main
struct NitpickApp: App {
    init() {
        #if DEBUG
        if ReviewSmokeFixture.enabled { return }
        #endif
        GlobalGitignore.restore()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1200, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Repository...") {
                    NotificationCenter.default.post(name: .openRepository, object: nil)
                }
                .keyboardShortcut("o")
            }

            ReviewCommands()
        }

        Settings {
            SettingsView()
        }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @AppStorage("promptPreamble") private var preamble = PromptPreamble.defaultText
    @AppStorage("gitAuthorName") private var gitName = ""
    @AppStorage("gitAuthorEmail") private var gitEmail = ""
    @State private var globalGitignorePath: String?
    @State private var globalGitignoreError: String?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Used for commit author/committer identity.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextField("Name", text: $gitName, prompt: Text("Your Name"))
                    TextField("Email", text: $gitEmail, prompt: Text("you@example.com"))
                }
            } header: {
                Text("Git Identity")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The sandbox can't read ~/.gitconfig, so pick your global gitignore here to hide files it ignores.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Text(globalGitignorePath ?? "None")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(globalGitignorePath == nil ? .secondary : .primary)

                        Spacer()

                        if globalGitignorePath != nil || GlobalGitignore.restoreError != nil {
                            Button("Remove") {
                                do {
                                    try GlobalGitignore.clear()
                                    globalGitignorePath = nil
                                    globalGitignoreError = nil
                                } catch {
                                    globalGitignoreError = error.localizedDescription
                                }
                            }
                        }
                        Button("Choose…") { chooseGlobalGitignore() }
                    }

                    if let globalGitignoreError {
                        Text(globalGitignoreError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            } header: {
                Text("Global Gitignore")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This text is prepended to every generated prompt.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextEditor(text: $preamble)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 120)

                    HStack {
                        Spacer()
                        Button("Reset to Default") {
                            preamble = PromptPreamble.defaultText
                        }
                    }
                }
            } header: {
                Text("Prompt Preamble")
            }
            Section("Saved Reviews") {
                ReviewCleanupButton()
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 480)
        .onAppear {
            globalGitignorePath = GlobalGitignore.currentPath
            globalGitignoreError = GlobalGitignore.accessError
        }
    }

    private func chooseGlobalGitignore() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        // Sandboxed, homeDirectoryForCurrentUser is the container; start in the real home folder.
        if let passwd = getpwuid(getuid()) {
            panel.directoryURL = URL(fileURLWithPath: String(cString: passwd.pointee.pw_dir))
        }
        panel.message = "Select your global gitignore (the file set as core.excludesfile in ~/.gitconfig)"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try GlobalGitignore.set(url)
            globalGitignorePath = GlobalGitignore.currentPath
            globalGitignoreError = nil
        } catch {
            globalGitignoreError = error.localizedDescription
        }
    }
}

enum PromptPreamble {
    static let defaultText = """
        I've reviewed the changes and left some comments below. Please go through each comment carefully. \
        For issues you agree with, implement the fix. For those you disagree with, explain your reasoning so we can discuss.
        """
}

// MARK: - Review Menu Commands

struct ReviewCommands: Commands {
    @FocusedValue(\.appState) private var state
    @AppStorage("lastRepoBookmark") private var lastBookmark: Data?
    @AppStorage("lastRepoPath") private var lastPath: String?

    private var canNavigateComments: Bool {
        guard let state, !state.isLoading, !state.loadFailed else { return false }
        return state.currentComments.contains { !$0.lineIds.isEmpty }
    }

    var body: some Commands {
        CommandMenu("Review") {
            Button("Refresh Diffs") {
                guard let state else { return }
                Task { await state.refreshDiff() }
            }
            .keyboardShortcut("r")
            .disabled(state?.repository == nil)

            Divider()

            Button("Review & Copy…") {
                state?.previewPrompt()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(state?.repository == nil || state?.isLoading == true)

            Button("Copy Prompt") {
                state?.generatePrompt()
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(state?.readyToCopy.isEmpty != false || state?.loadFailed == true || state?.showPromptPreview == true)

            Divider()

            Button("Toggle Unified / Side-by-Side") {
                guard let state else { return }
                state.diffViewMode = state.diffViewMode == .unified ? .sideBySide : .unified
            }
            .keyboardShortcut("\\")
            .disabled(state?.selectedFile == nil)

            Divider()

            Button("Next Unreviewed") {
                state?.selectNextUnreviewed()
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(state?.canSelectNextUnreviewed != true)

            Button("Next Comment") {
                state?.nextComment()
            }
            .keyboardShortcut("]")
            .disabled(!canNavigateComments)

            Button("Previous Comment") {
                state?.previousComment()
            }
            .keyboardShortcut("[")
            .disabled(!canNavigateComments)

            Divider()

            Button("Show Saved Reviews in Finder") {
                guard let state else { return }
                do {
                    try FileManager.default.createDirectory(at: state.reviewDirectory, withIntermediateDirectories: true)
                    if !NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: state.reviewDirectory.path) {
                        state.errorMessage = "Finder could not open the saved reviews folder."
                    }
                } catch {
                    state.errorMessage = error.localizedDescription
                }
            }
            .disabled(state == nil)

            Button("Forget Last Repository…") {
                let alert = NSAlert()
                alert.messageText = "Forget the last repository?"
                alert.informativeText = "Nitpick will start on the welcome screen next time. This window stays open and your saved reviews are kept."
                alert.addButton(withTitle: "Forget Repository")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                lastBookmark = nil
                lastPath = nil
            }
            .disabled(state?.isLoading == true || (lastBookmark == nil && lastPath == nil))
        }
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let openRepository = Notification.Name("openRepository")
}
