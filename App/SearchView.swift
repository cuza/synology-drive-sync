import DriveAPI
import SwiftUI

/// Searches the drive on the NAS, so files that are not downloaded are found too.
struct SearchView: View {
    @ObservedObject var account: AccountController
    @State private var keyword = ""
    @State private var results: [DriveItem] = []
    @State private var message: String?
    @State private var searching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Search My Drive", text: $keyword)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { search() }
                if searching { ProgressView().controlSize(.small) }
                Button("Search") { search() }
                    .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty || searching)
            }
            if let message {
                Text(message).foregroundStyle(.secondary)
            }
            List(results, id: \.fileID) { item in
                Button {
                    Task { await account.reveal(item) }
                } label: {
                    HStack {
                        Image(systemName: item.isDirectory ? "folder" : "doc")
                        Text(item.name)
                        Spacer()
                        Text(item.modified.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("Click a result to show it in Finder.").font(.callout).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(minWidth: 460, minHeight: 360)
    }

    private func search() {
        let text = keyword.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        searching = true
        message = nil
        Task {
            defer { searching = false }
            do {
                results = try await account.search(text)
                message = results.isEmpty ? "Nothing found for \"\(text)\"." : nil
            } catch {
                results = []
                message = "The search could not reach the NAS."
            }
        }
    }
}
