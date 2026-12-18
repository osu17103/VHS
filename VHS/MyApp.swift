import SwiftUI

@main
struct MyApp: App {
    @State private var engine = PlayerEngine()

    var body: some Scene {
        Window("Video Player", id: "main") {
            ContentView()
                .environment(engine)
                .onOpenURL { url in
                    engine.openFiles([url])
                }
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 680)
        .commands {
            PlayerCommands(engine: engine)
        }
    }
}
