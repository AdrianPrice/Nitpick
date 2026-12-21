import SwiftUI

struct BranchComparisonSheet: View {
    let checkout: Worktree
    let onSelect: (BranchComparison) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var branches: [String] = []
    @State private var selected = ""
    @State private var error: String?
    @State private var loading = true
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Compare committed changes").font(.headline)
            Text("Compare \(checkout.displayName) from the merge base. Excludes uncommitted files.")
            if loading {
                ProgressView().controlSize(.small)
            } else if branches.isEmpty && error == nil {
                Text("No other branches are available locally.").foregroundStyle(.secondary)
            } else if !branches.isEmpty {
                Picker("Base branch", selection: $selected) {
                    ForEach(branches, id: \.self) { ref in
                        let remote = ref.hasPrefix("refs/remotes/")
                        Text(String(ref.dropFirst(remote ? 13 : 11)) + (remote ? " (remote)" : "")).tag(ref)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            Text("Uses local references only. To update a comparison, choose a base again.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Compare") { selection = selected }
                    .keyboardShortcut(.defaultAction)
                    .disabled(loading || selected.isEmpty || selection != nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 440)
        .task {
            do {
                branches = try await GitService().comparisonBranches(at: checkout.path)
                selected = ["refs/heads/main", "refs/heads/master", "refs/remotes/origin/main"]
                    .first(where: branches.contains) ?? branches.first ?? ""
            } catch { self.error = error.localizedDescription }
            loading = false
        }
        .task(id: selection) {
            guard let selection else { return }
            do {
                let range = try await GitService().comparison(at: checkout.path, against: selection)
                try Task.checkCancellation()
                onSelect(range)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                self.selection = nil
            }
        }
    }
}
