import SwiftUI
import UniformTypeIdentifiers

enum Picking: Int, Identifiable {
    case files, folder
    var id: Int { rawValue }
}

/// The Files app's picker. Files are handed over as copies, which also works where opening in place does not.
struct FilePicker: UIViewControllerRepresentable {
    let folder: Bool
    let picked: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(picked) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: folder ? [.folder] : [.item], asCopy: !folder)
        p.allowsMultipleSelection = !folder
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ p: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let picked: ([URL]) -> Void
        init(_ picked: @escaping ([URL]) -> Void) { self.picked = picked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { picked(urls) }
    }
}
