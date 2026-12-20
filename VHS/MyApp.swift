import SwiftUI

@main
struct MyApp: App {
    @State private var settings: AppSettings
    @State private var engine: PlayerEngine
    @State private var pendingOpenURLs: [URL] = []
    @State private var openURLDebounceTask: Task<Void, Never>?

    init() {
        // libVLC's OpenGL video layer commits Core Animation transactions from its render
        // thread, which newer macOS releases abort on by default. Must be set BEFORE
        // constructing PlayerEngine / VLCBackend so Core Animation caches it at startup.
        setenv("CA_ASSERT_MAIN_THREAD_TRANSACTIONS", "0", 1)

        let sharedSettings = AppSettings.shared
        _settings = State(initialValue: sharedSettings)
        _engine = State(initialValue: PlayerEngine(settings: sharedSettings))
    }

    var body: some Scene {
        Window("VHS", id: "main") {
            ContentView()
                .environment(engine)
                .environment(settings)
                .onOpenURL { url in
                    enqueueExternalOpenURL(url)
                }
                .preferredColorScheme(settings.appearanceMode.colorScheme)
                .tint(settings.accentTheme.color)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 680)
        .commands {
            PlayerCommands(engine: engine)
        }

        Settings {
            SettingsView()
                .environment(engine)
                .environment(settings)
        }
    }

    /// Coalesces multi-file Finder "Open With" / Dock drops delivered one-by-one into a single batch open.
    private func enqueueExternalOpenURL(_ url: URL) {
        pendingOpenURLs.append(url)
        openURLDebounceTask?.cancel()
        openURLDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled else { return }
            let batch = pendingOpenURLs
            pendingOpenURLs.removeAll()
            guard !batch.isEmpty else { return }
            engine.openFiles(batch)
        }
    }
}
