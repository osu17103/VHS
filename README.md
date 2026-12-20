# VHS

A native macOS video player and personal media hub built with **SwiftUI**, **Liquid Glass**, **AVFoundation**, and **VLCKit**.

VHS combines Apple Silicon hardware-accelerated playback with universal format support (MKV, AVI, WebM, FLV, FLAC, Opus, and more), a full-screen File Hub for organizing local videos, on-device AI subtitle generation, lossless MP4 remuxing, and deep macOS integration.

---

## Features

### Dual-Engine Playback
- **AVFoundation + libVLC Fallback**: Hardware-accelerated VideoToolbox decoding and HDR/EDR via `AVPlayerLayer`, seamlessly falling back to `VLCKit` for containers and codecs like MKV, WebM, AVI, WMV, DivX, FLAC, and Opus.
- **Smooth Scrubbing & Hover Previews**: Chase-to-time seeking with LRU-cached timeline thumbnail previews and nearest-frame fallback while scrubbing.
- **Native macOS Integration**: Picture-in-Picture (`⌃⌘P`), Chromeless Always-on-Top Floating Mode (`⌥⌘F`), Control Center & Lock Screen Now Playing metadata with artwork, native document proxy URL, auto-pause on Mac sleep/screen lock, and auto-fading window traffic lights.

### File Hub & Smart Organization
- **File Hub (`⇧⌘H`)**: Grid and list browser with custom collections, search, Finder tag filtering, watch-status tracking, and single-click playback.
- **Smart Folder Library (`⌥⌘1`)**: Live-watched macOS folders with automatic metadata probing and persistent resume positions.
- **Finder Tags & In-App File Management**: Toggle macOS Finder color tags (`⌃1`–`⌃7`), quick rename (`⌥⌘R`), batch rename (`⇧⌥⌘R`), and move-to-Trash-and-advance (`⌘⌫`) while preserving playback history and bookmarks.
- **Saved Playlists**: Up to 10 persistent saved playlist slots with security-scoped file bookmarks for instant one-click playback.

### Audio, Video & Subtitles
- **10-Band Real-Time Audio Equalizer**: Per-file or global EQ presets with tactile vertical faders.
- **Live Video Adjustments**: Brightness, contrast, saturation, exposure, hue, rotation, horizontal/vertical flip, zoom/pan, and aspect ratio controls.
- **Subtitles & On-Device AI Captions**: External `.srt` / `.vtt` support with live delay tuning (`Z` / `X`), customizable styling, and one-click AI subtitle generation (`⌥⌘G`).
- **Chapters, Bookmarks & A–B Loop**: Embedded chapter navigation, custom labeled bookmarks (`B` / `⇧B`), in-place chapter saving, and A–B loop playback (`A`).
- **Lossless Remux & Clip Export**: One-click lossless remux to `.mp4` (`⌥⌘E`), trimmed clip export, animated GIF creation, and frame capture (`S` / `⇧⌘C`).

---

## Keyboard & Trackpad Shortcuts

| Action | Shortcut |
| --- | --- |
| Play / Pause | `Space` / `K` |
| Skip Back / Forward | `←` / `→` (`⇧` for 6×) |
| Jump Interval Back / Forward | `J` / `L` |
| Scroll Wheel Seek | `Mouse Wheel` |
| Scroll Wheel Volume | `⌥ + Mouse Wheel` |
| Volume Up / Down / Mute | `↑` / `↓` / `M` |
| Previous / Next Frame | `,` / `.` |
| Speed Slower / Faster / 1× | `[` / `]` / `\` |
| Set / Clear A–B Loop | `A` |
| Toggle File Hub | `⇧⌘H` |
| Toggle Sidebar / Smart Library | `⌥⌘S` / `⌥⌘1` |
| Picture in Picture / Floating Mode | `⌃⌘P` / `⌥⌘F` |
| Toggle Full Screen | `F` |
| Quick Rename / Batch Rename | `⌥⌘R` / `⇧⌥⌘R` |
| Toggle Finder Color Tags | `⌃1` – `⌃7` |
| Full Shortcuts Reference | `⌘/` |

---

## Requirements & Building from Source

- **macOS** with **Xcode** (SwiftUI Liquid Glass SDK)
- **Swift Package Dependency**: [`vlckit-spm`](https://github.com/tylerjonesio/vlckit-spm) (resolved automatically by Xcode)
- **Optional**: `ffmpeg` (installed via Homebrew or configured in **Settings → Paths**) for lossless MKV→MP4 remuxing, clip export, and VLC timeline hover thumbnails.

### Build Steps

1. Clone the repository:
   ```bash
   git clone https://github.com/osu17103/VHS.git
   cd VHS
   ```
2. Open `VHS.xcodeproj` in Xcode:
   ```bash
   open VHS.xcodeproj
   ```
3. Wait for Xcode to finish resolving the `vlckit-spm` Swift package.
4. Select your Development Team under **Signing & Capabilities** (or build with ad-hoc signing locally).
5. Press **`⌘R`** to build and run **VHS**.

---

## Project Structure

```text
VHS/
├── MyApp.swift                    # App entry point & scenes
├── ContentView.swift              # Main player stage, gestures & chrome
├── Engine/
│   ├── PlayerEngine.swift         # Observable playback engine & system hooks
│   └── VLCBackend.swift           # libVLC fallback player wrapper
├── Models/
│   ├── AppSettings.swift          # Persistent preferences & defaults
│   ├── MediaModels.swift          # Playlist, chapter, EQ & adjustment models
│   └── SubtitleParser.swift       # SRT/VTT cue parser
├── Services/
│   ├── AISubtitleService.swift    # On-device AI subtitle generation
│   ├── DiskAccessService.swift    # Security-scoped folder bookmark manager
│   ├── FileHubStore.swift         # File Hub library, collections & thumbnail cache
│   ├── FinderTagService.swift     # Native macOS Finder tag read/write
│   ├── MediaExporter.swift        # Clip export, merge, GIF & chapter embedding
│   ├── MediaLibraryStore.swift    # Smart watched folders & probe cache
│   ├── MediaProfileStore.swift    # Per-file resume, speed, EQ & track memory
│   ├── RemuxAndClipService.swift  # Lossless ffmpeg remuxing & trimming
│   ├── SavedPlaylistStore.swift   # Persistent saved playlist slots & sidecars
│   ├── TimelineThumbnailService.swift # LRU hover-preview frame generator
│   └── VideoFilterPipeline.swift  # Core Image filters & 10-band Audio EQ tap
└── Views/
    ├── ControlsView.swift         # Liquid Glass transport bar & SeekBar
    ├── FileHubView.swift          # Full-screen media hub UI
    ├── OverlayViews.swift         # Subtitles, OSD & Welcome screen
    ├── PlayerCommands.swift       # Native macOS menu bar commands
    ├── PlayerVideoView.swift      # AVPlayerLayer & PiP controller bridge
    ├── SettingsView.swift         # Preferences window
    ├── Sheets.swift               # Export, rename, playlists & shortcuts sheets
    └── SidebarView.swift          # Playlist, library, chapters, EQ & inspector
```

---

## License

VHS is released under the [MIT License](LICENSE).

This project links against [VLCKit](https://code.videolan.org/videolan/VLCKit) (via [`vlckit-spm`](https://github.com/tylerjonesio/vlckit-spm)), which is licensed under the **GNU Lesser General Public License (LGPL) v2.1 or later**.
