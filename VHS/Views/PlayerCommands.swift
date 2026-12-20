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
            Button("Add Watched Library Folder…") { engine.presentAddWatchedFolderPanel() }
                .keyboardShortcut("l", modifiers: [.command, .shift])

            Menu("Open Recent") {
                ForEach(engine.recents.prefix(10)) { entry in
                    Button(entry.title) { engine.openRecent(entry) }
                }
                if !engine.recents.isEmpty {
                    Divider()
                }
                Button("Clear Menu") { engine.clearRecents() }
                    .disabled(engine.recents.isEmpty)
            }

            Menu("Saved Playlists (\(engine.savedPlaylistStore.playlists.count)/\(SavedPlaylistStore.maxPlaylists))") {
                if engine.savedPlaylistStore.playlists.isEmpty {
                    Text("No Saved Playlists")
                } else {
                    ForEach(engine.savedPlaylistStore.playlists) { saved in
                        Button("\(saved.name) (\(saved.trackCount))") {
                            engine.playSavedPlaylist(saved)
                        }
                    }
                }
                Divider()
                Button("Save Current Playlist…") {
                    engine.presentSaveCurrentPlaylistSheet()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(engine.playlist.isEmpty)

                Button("New Saved Playlist from Files…") {
                    engine.createSavedPlaylistFromOpenPanel()
                }
            }

            Divider()

            Button("Rename Current Video…") {
                engine.presentQuickRenameSheet()
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(!engine.canRenameCurrentMedia)

            Button("Batch Rename Videos…") {
                engine.presentBatchRenameForLibrary()
            }
            .keyboardShortcut("r", modifiers: [.command, .option, .shift])

            Menu("Finder Tags") {
                Button("Quick Tag Popover…") {
                    engine.showQuickTagPopover.toggle()
                }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(!engine.canTagCurrentMedia || engine.showFileHub)

                Divider()

                ForEach(FinderColorTag.allCases) { colorTag in
                    let hasTag = engine.currentFinderTags.contains {
                        $0.caseInsensitiveCompare(colorTag.rawValue) == .orderedSame
                    }
                    Button(hasTag ? "✓ \(colorTag.rawValue)" : colorTag.rawValue) {
                        engine.toggleFinderTag(colorTag.rawValue)
                    }
                    .keyboardShortcut(
                        KeyEquivalent(Character("\(colorTag.shortcutDigit)")),
                        modifiers: .control
                    )
                    .disabled(!engine.canTagCurrentMedia || engine.showFileHub)
                }
            }

            Divider()

            Button("Load Subtitle…") { engine.chooseSubtitleFile() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!engine.hasMedia)

            Button(engine.isGeneratingAISubtitles ? "Cancel AI Subtitles" : "Generate AI Subtitles") {
                if engine.isGeneratingAISubtitles {
                    engine.cancelAISubtitles()
                } else {
                    engine.generateAISubtitles()
                }
            }
            .keyboardShortcut("g", modifiers: [.command, .option])
            .disabled(!engine.canGenerateAISubtitles)

            Button("Export Subtitles (.srt)…") { engine.exportCurrentSubtitlesAsSRT() }
                .disabled(engine.externalCues.isEmpty)

            Divider()

            Button("Reveal Current File in Finder") {
                engine.revealCurrentInFinder()
            }
            .disabled(engine.currentPlaylistItem?.url.isFileURL != true)

            Button("Move Current Video to Trash", role: .destructive) {
                engine.requestTrashCurrentVideo()
            }
            .disabled(!engine.canTrashCurrentMedia)
        }

        CommandGroup(replacing: .saveItem) {
            Button("Save Frame…") { Task { await engine.saveScreenshot() } }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!engine.hasMedia)
            Button("Copy Frame") { Task { await engine.copyScreenshot() } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!engine.hasMedia)
            Divider()
            Button("One-Click Lossless Remux to MP4…") {
                Task { await engine.oneClickRemuxCurrentToMP4() }
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(!engine.canRemuxCurrentToMP4)

            Button("Remux / Trim Clip / Animated GIF…") { engine.activeSheet = .export }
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

            Button("Rewind \(AppSettings.formatSeconds(engine.settings.rewindFastForwardSeconds))") {
                engine.skip(by: -engine.settings.rewindFastForwardSeconds)
            }
            .disabled(!engine.hasMedia)

            Button("Fast-Forward \(AppSettings.formatSeconds(engine.settings.rewindFastForwardSeconds))") {
                engine.skip(by: engine.settings.rewindFastForwardSeconds)
            }
            .disabled(!engine.hasMedia)

            Button("Skip Back \(engine.settings.skipInterval) Seconds") {
                engine.skip(by: -Double(engine.settings.skipInterval))
            }
            .disabled(!engine.hasMedia)
            Button("Skip Forward \(engine.settings.skipInterval) Seconds") {
                engine.skip(by: Double(engine.settings.skipInterval))
            }
            .disabled(!engine.hasMedia)
            Button("Previous Frame") { engine.stepFrame(by: -1) }
                .disabled(!engine.hasMedia)
            Button("Next Frame") { engine.stepFrame(by: 1) }
                .disabled(!engine.hasMedia)
            Button("Go to Time…") { engine.activeSheet = .goToTime }
                .keyboardShortcut("j", modifiers: .command)
                .disabled(!engine.hasMedia)

            Divider()

            Button("Previous Item") { engine.previousTrack() }
                .disabled(!engine.hasMedia)
            Button("Next Item") { engine.nextTrack() }
                .disabled(!engine.hasMedia)
            Button("Previous Chapter") { engine.previousChapter() }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!engine.hasMedia)
            Button("Next Chapter") { engine.nextChapter() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!engine.hasMedia)

            Divider()

            Menu("Speed") {
                Button("Slower") { engine.changeSpeed(by: -0.25) }
                Button("Faster") { engine.changeSpeed(by: 0.25) }
                Button("Normal Speed") { engine.resetSpeed() }
                Divider()
                ForEach(PlayerEngine.speedSteps, id: \.self) { step in
                    let label = String(format: "%.2g\u{00D7}", step)
                    Button(engine.speed == step ? "✓ \(label)" : label) {
                        engine.speed = step
                        engine.applySpeed()
                    }
                }
            }

            Menu("Audio Equalizer") {
                Button(engine.equalizer.isEnabled ? "Disable Equalizer" : "Enable Equalizer") {
                    engine.equalizer.isEnabled.toggle()
                    engine.applyEqualizer()
                }
                Divider()
                ForEach(BuiltInAudioEQPreset.presets) { preset in
                    Button(engine.equalizer.presetName == preset.name ? "✓ \(preset.name)" : preset.name) {
                        engine.selectBuiltInEQPreset(preset)
                    }
                }
                if !engine.profileStore.customEQPresets.isEmpty {
                    Divider()
                    ForEach(engine.profileStore.customEQPresets) { custom in
                        Button(engine.equalizer.presetName == custom.name ? "✓ \(custom.name)" : custom.name) {
                            engine.selectCustomEQPreset(custom)
                        }
                    }
                }
            }

            Divider()

            Button(abLoopTitle) { engine.cycleABLoop() }
                .disabled(!engine.hasMedia)
            Button("Repeat: \(engine.loopMode.rawValue)") { engine.cycleLoopMode() }
            Button(engine.shuffleEnabled ? "Turn Shuffle Off" : "Turn Shuffle On") { engine.toggleShuffle() }

            Divider()

            Button("Add Chapter at Current Time…") { engine.presentAddChapterSheet() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!engine.canEditChapters || engine.isSavingChapters)
            Button("Save Chapters to Video File") {
                Task { await engine.saveChaptersToCurrentFile() }
            }
            .keyboardShortcut("m", modifiers: [.command, .option])
            .disabled(!engine.canEditChapters || engine.isSavingChapters || (!engine.hasUnsavedChapters && engine.chapters.isEmpty))

            Button("Add Labeled Bookmark…") { engine.presentAddLabeledBookmarkSheet() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(!engine.hasMedia)
            Button("Quick Bookmark at Current Time") { engine.addBookmark() }
                .disabled(!engine.hasMedia)

            Button("Next Subtitle Track") { engine.cycleSubtitles() }
                .disabled(!engine.hasMedia)
            Button("Next Audio Track") { engine.cycleAudioTrack() }
                .disabled(!engine.hasMedia)
            Button(engine.isMuted ? "Unmute" : "Mute") { engine.toggleMute() }
        }

        // MARK: View
        CommandGroup(after: .toolbar) {
            Button(engine.showFileHub ? "Close File Hub" : "Open File Hub") {
                engine.toggleFileHub()
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])

            Button("Back to Home") {
                engine.returnToHome()
            }
            .disabled(!engine.hasMedia && !engine.showFileHub)

            Divider()

            Button(engine.showSidebar ? "Hide Sidebar" : "Show Sidebar") {
                engine.showSidebar.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])

            Button(engine.showSidebar && engine.sidebarSection == .library ? "Hide Smart Folder Library" : "Show Smart Folder Library") {
                if engine.showSidebar && engine.sidebarSection == .library {
                    engine.showSidebar = false
                } else {
                    engine.sidebarSection = .library
                    engine.showSidebar = true
                }
            }
            .keyboardShortcut("1", modifiers: [.command, .option])

            Divider()

            Button(engine.pipBridge.isPiPActive ? "Exit Picture in Picture" : "Enter Picture in Picture") {
                engine.togglePictureInPicture()
            }
            .keyboardShortcut("p", modifiers: [.command, .control])
            .disabled(!engine.hasMedia)

            Button(engine.isChromelessFloating ? "Exit Chromeless Floating Mode" : "Enter Chromeless Floating Mode") {
                engine.toggleChromelessFloatingMode()
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(!engine.hasMedia || engine.showFileHub)

            Button(engine.isAlwaysOnTop ? "Stop Floating on Top" : "Float on Top") {
                engine.toggleAlwaysOnTop()
            }

            Divider()

            Button("Half Size") { engine.resizeWindow(scale: 0.5) }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(!engine.hasMedia)
            Button("Actual Size") { engine.resizeWindow(scale: 1) }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(!engine.hasMedia)
            Button("Double Size") { engine.resizeWindow(scale: 2) }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(!engine.hasMedia)

            Divider()

            Button("Rotate Right") { engine.rotate(by: 90) }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!engine.hasMedia)
            Button("Rotate Left") { engine.rotate(by: -90) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!engine.hasMedia)
        }

        // MARK: Help
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts…") {
                engine.activeSheet = .keyboardShortcuts
            }
            .keyboardShortcut("/", modifiers: .command)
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
