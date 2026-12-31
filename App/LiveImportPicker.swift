import DesignSystem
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
