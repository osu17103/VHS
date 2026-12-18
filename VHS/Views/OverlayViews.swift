import SwiftUI

// MARK: - Overlays

/// Renders external (.srt / .vtt) subtitles over the video.
struct SubtitleOverlay: View {
    @Environment(PlayerEngine.self) private var engine
    var controlsVisible: Bool

    var body: some View {
        let appearance = engine.subtitleAppearance
        if let text = engine.currentSubtitleText {
            VStack {
                Spacer()
                Text(text)
                    .font(.system(size: appearance.fontSize, weight: appearance.boldText ? .semibold : .regular))
                    .foregroundStyle(appearance.colorOption.swiftUIColor)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 2)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.black.opacity(appearance.backgroundOpacity))
                    )
                    .padding(.horizontal, 40)
                    .padding(.bottom, appearance.bottomOffset + (controlsVisible ? 70 : 0))
                    .animation(.easeInOut(duration: 0.25), value: controlsVisible)
            }
            .allowsHitTesting(false)
        }
    }
}

struct OSDView: View {
    let message: OSDMessage

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: message.icon)
                    .font(.system(size: 20, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text(message.title).font(.headline)
                    if let detail = message.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let level = message.level {
                ProgressView(value: level)
                    .progressViewStyle(.linear)
                    .frame(width: 160)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }
}

// MARK: - Welcome screen

struct WelcomeView: View {
    @Environment(PlayerEngine.self) private var engine
    var isDropTargeted: Bool

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "play.rectangle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)

            VStack(spacing: 6) {
                Text("Drop a video here")
                    .font(.title.weight(.semibold))
                Text("or open a file or folder from your Mac")
                    .foregroundStyle(.secondary)
            }

            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button("Open Files\u{2026}", systemImage: "folder") { engine.presentOpenPanel() }
                        .buttonStyle(.glassProminent)
                    Button("Open URL\u{2026}", systemImage: "link") { engine.activeSheet = .openURL }
                        .buttonStyle(.glass)
                }
                .controlSize(.large)
            }

            if !engine.recents.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Recent")
                            .font(.headline)
                        Spacer()
                        Button("Clear") { engine.clearRecents() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    ForEach(engine.recents.prefix(6)) { entry in
                        Button {
                            engine.openRecent(entry)
                        } label: {
                            HStack {
                                Image(systemName: "film")
                                    .foregroundStyle(.secondary)
                                Text(entry.title).lineLimit(1)
                                Spacer()
                                if entry.progressFraction > 0.01 {
                                    ProgressView(value: entry.progressFraction)
                                        .frame(width: 60)
                                    Text(TimeFormatter.string(from: entry.lastPosition))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 3)
                    }
                }
                .padding(16)
                .frame(maxWidth: 420)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(20)
            }
        }
    }
}
