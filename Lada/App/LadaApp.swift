import SwiftUI

@main
public struct LadaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    public init() {}

    public var body: some Scene {
        WindowGroup("Låda — Apple Container Studio") {
            MainWindowView(appState: appState)
                .frame(minWidth: 1060, minHeight: 680)
                .onAppear {
                    appDelegate.appState = appState
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    appState.updates.isPromptPresented = true
                    Task { await appState.updates.check(userInitiated: true) }
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("New Container…") {
                    appState.createContainerInitialRequest = nil
                    appState.showCreateContainerSheet = true
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button("Pull Image…") {
                    appState.selectedSection = .images
                    appState.showPullImageSheet = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Divider()

                Button("Refresh Runtime State") {
                    Task { await appState.userRefresh() }
                }
                .keyboardShortcut("r", modifiers: [.command])

                Button("Command Palette…") {
                    appState.showCommandPalette.toggle()
                }
                .keyboardShortcut("k", modifiers: [.command])
            }

            CommandMenu("Navigate") {
                Button("Overview") { appState.selectedSection = .overview }
                    .keyboardShortcut("1", modifiers: [.command])
                Button("Containers") { appState.selectedSection = .containers }
                    .keyboardShortcut("2", modifiers: [.command])
                Button("Compose Stacks") { appState.selectedSection = .stacks }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Images") { appState.selectedSection = .images }
                    .keyboardShortcut("3", modifiers: [.command])
                Button("Image Library (Docker Hub)") { appState.selectedSection = .imageLibrary }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Button("VM Library") { appState.selectedSection = .vmLibrary }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Dockerfile Editor") { appState.selectedSection = .dockerfileEditor }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Networks") { appState.selectedSection = .networks }
                    .keyboardShortcut("5", modifiers: [.command])
                Button("Volumes") { appState.selectedSection = .volumes }
                    .keyboardShortcut("6", modifiers: [.command])
                Button("Container Machines") { appState.selectedSection = .machines }
                    .keyboardShortcut("7", modifiers: [.command])
                Button("VM Overview") { appState.selectedSection = .vmOverview }
                    .keyboardShortcut("4", modifiers: [.command])
                Button("Virtual Machines") { appState.selectedSection = .virtualMachines }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Registries") { appState.selectedSection = .registries }
                    .keyboardShortcut("8", modifiers: [.command])
                Button("Activity") { appState.selectedSection = .activity }
                    .keyboardShortcut("9", modifiers: [.command])
                Button("Settings") { appState.selectedSection = .settings }
                    .keyboardShortcut("0", modifiers: [.command])
                Divider()
                Button("Setup & Runtime Wizard…") {
                    appState.showSetupWizard = true
                }
            }

            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appState.selectedSection = .settings
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
        }

        WindowGroup("Virtual Machine", id: VMDisplayWindow.windowID, for: UUID.self) { $id in
            if let id {
                VMDisplayWindow(appState: appState, id: id)
            }
        }
        .defaultSize(width: 1280, height: 820)
        // Title and toolbar share one short bar, so the VM's screen gets the height.
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))

        MenuBarExtra("Låda", systemImage: "shippingbox.fill") {
            MenuBarPopoverView(appState: appState)
        }
        .menuBarExtraStyle(.window)
    }
}
