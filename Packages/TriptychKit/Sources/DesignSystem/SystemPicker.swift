#if os(iOS)
import MediaEngine
import PhotosUI
import SwiftUI

/// Both the app and the share extension receive only this explicit selection.
/// No library handle, preselection identifiers or additional Photos permission.
public struct SystemPicker: UIViewControllerRepresentable {
    private let selected: @MainActor ([NSItemProvider]) -> Void

    private let limit: Int

    public init(limit: Int = Journey.size.upperBound, selected: @escaping @MainActor ([NSItemProvider]) -> Void) {
        self.limit = min(Journey.size.upperBound, max(1, limit))
        self.selected = selected
    }

    public func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .livePhotos
        configuration.selection = .ordered
        configuration.selectionLimit = limit
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    public func makeCoordinator() -> Coordinator { Coordinator(selected: selected) }

    public static func dismantleUIViewController(_ picker: PHPickerViewController, coordinator: Coordinator) {
        picker.delegate = nil
        coordinator.selected = nil
    }

    @MainActor
    public final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        fileprivate var selected: (@MainActor ([NSItemProvider]) -> Void)?

        fileprivate init(selected: @escaping @MainActor ([NSItemProvider]) -> Void) { self.selected = selected }

        public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let completion = selected
            selected = nil
            completion?(results.map(\.itemProvider))
        }
    }
}
#endif
