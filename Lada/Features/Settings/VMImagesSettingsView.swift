import SwiftUI

/// Settings → VM Images: the same image library as the VM Library page.
struct VMImagesSettingsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VMLibraryView(appState: appState, title: "VM Images")
    }
}
