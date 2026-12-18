import SwiftUI

/// Menu bar commands, mirroring the File / Playback / View menus of QuickTime Player and IINA.
struct PlayerCommands: Commands {
    let engine: PlayerEngine

    var body: some Commands {
        // MARK: File
        CommandGroup(replacing: .newItem) {
            Button("Open…") { engine.presentOpenPanel() }
                .keyboardShortcut("o", modifiers: .command)
            Button("Add to Playlist…") { engine.presentOpenPanel(append: true) }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Button("Open URL…") { engine.activeSheet = .openURL }
                .keyboardShortcut("u", modifiers: .command)

            Menu("Open Recent") {
                ForEach(engine.recents.prefix(10)) { entry in
                    Button(entry.title) { engine.openRecent(entry) }
                }
                Divider()
                Button("Clear Menu") { engine.clearRecents() }
                    .disabled(engine.recents.isEmpty)
            }

            Divider()

            Button("Load Subtitle…") { engine.chooseSubtitleFile() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!engine.hasMedia)
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save Frame…") { Task { await engine.saveScreenshot() } }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!engine.hasMedia)
            Button("Copy Frame") { Task { await engine.copyScreenshot() } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!engine.hasMedia)
            Divider()
            Button("Export…") { engine.activeSheet = .export }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!engine.hasMedia)
            Button("Merge Playlist Clips…") { Task { await engine.mergePlaylist() } }
                .disabled(engine.playlist.count < 2)
        }

        // MARK: Playback
        CommandMenu("Playback") {
            Button(engine.isPlaying ? "Pause" : "Play") { engine.togglePlayPause() }
                .disabled(!engine.hasMedia)
            Button("Stop") { engine.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!engine.hasMedia)

            Divider()

            Button("Skip Back 10 Seconds") { engine.skip(by: -10) }
                .keyboardShortcut(.leftArrow, modifiers: .option)
            Button("Skip Forward 10 Seconds") { engine.skip(by: 10) }
                .keyboardShortcut(.rightArrow, modifiers: .option)
            Button("Previous Frame") { engine.stepFrame(by: -1) }
            Button("Next Frame") { engine.stepFrame(by: 1) }
            Button("Go to Time…") { engine.activeSheet = .goToTime }
                .keyboardShortcut("j", modifiers: .command)
                .disabled(!engine.hasMedia)

            Divider()

            Button("Previous Item") { engine.previousTrack() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button("Next Item") { engine.nextTrack() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Previous Chapter") { engine.previousChapter() }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Next Chapter") { engine.nextChapter() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

            Divider()

            Menu("Speed") {
                Button("Slower") { engine.changeSpeed(by: -0.25) }
                Button("Faster") { engine.changeSpeed(by: 0.25) }
                Button("Normal Speed") { engine.resetSpeed() }
                Divider()
                ForEach(PlayerEngine.speedSteps, id: \.self) { step in
                    Button("\(step, format: .number.precision(.fractionLength(0...2)))×") {
                        engine.speed = step
                    }
                }
            }

            Divider()

            Button(abLoopTitle) { engine.cycleABLoop() }
                .disabled(!engine.hasMedia)
            Button("Repeat: \(engine.loopMode.rawValue)") { engine.cycleLoopMode() }
            Button(engine.shuffleEnabled ? "Turn Shuffle Off" : "Turn Shuffle On") { engine.toggleShuffle() }

            Divider()

            Button("Add Bookmark") { engine.addBookmark() }
                .disabled(!engine.hasMedia)
            Button("Next Subtitle Track") { engine.cycleSubtitles() }
                .disabled(!engine.hasMedia)
            Button("Next Audio Track") { engine.cycleAudioTrack() }
                .disabled(!engine.hasMedia)
            Button(engine.isMuted ? "Unmute" : "Mute") { engine.toggleMute() }
        }

        // MARK: View
        CommandGroup(after: .toolbar) {
            Button(engine.showSidebar ? "Hide Sidebar" : "Show Sidebar") {
                engine.showSidebar.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])

            Button(engine.isAlwaysOnTop ? "Stop Floating on Top" : "Float on Top") {
                engine.toggleAlwaysOnTop()
            }

            Divider()

            Button("Half Size") { engine.resizeWindow(scale: 0.5) }
                .keyboardShortcut("1", modifiers: .command)
            Button("Actual Size") { engine.resizeWindow(scale: 1) }
                .keyboardShortcut("2", modifiers: .command)
            Button("Double Size") { engine.resizeWindow(scale: 2) }
                .keyboardShortcut("3", modifiers: .command)

            Divider()

            Button("Rotate Right") { engine.rotate(by: 90) }
                .keyboardShortcut("r", modifiers: .command)
            Button("Rotate Left") { engine.rotate(by: -90) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
        }
    }

    private var abLoopTitle: String {
        if engine.abLoop.isActive {
            return "Clear A–B Loop"
        } else if engine.abLoop.hasPartialA {
            return "Set Loop End (B)"
        }
        return "Set Loop Start (A)"
    }
}
