import DesignSystem
import MediaEngine
import PhotosUI
import SwiftUI

struct LiveImportPicker: View {
    let completion: @MainActor (Result<Void, Error>?) -> Void
    @State private var selection: [NSItemProvider] = []

    var body: some View {
        Group {
            if selection.isEmpty {
                SystemPicker { providers in
                    if providers.isEmpty { completion(nil) }
                    else { selection = providers }
                }
            } else {
                IntakeProgress(providers: selection, fromShare: false) { result in
                    switch result {
                    case .failure: selection = []
                    default: completion(result)
                    }
                }
            }
        }
        .interactiveDismissDisabled(!selection.isEmpty)
    }
}

private struct SystemPicker: UIViewControllerRepresentable {
    let selected: @MainActor ([NSItemProvider]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .livePhotos
        configuration.selection = .ordered
        configuration.selectionLimit = Journey.size.upperBound
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(selected: selected) }

    @MainActor
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let selected: @MainActor ([NSItemProvider]) -> Void

        init(selected: @escaping @MainActor ([NSItemProvider]) -> Void) { self.selected = selected }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            selected(results.map(\.itemProvider))
        }
    }
}
