import SwiftUI

// MARK: - Sheets

struct OpenURLSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open URL").font(.title3.weight(.semibold))
            Text("Enter a web address to a video or HLS stream (http/https).")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("https://example.com/video.mp4", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(open)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open", action: open)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func open() {
        engine.openURLString(text)
        dismiss()
    }
}

struct GoToTimeSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Go to Time").font(.title3.weight(.semibold))
            Text("Enter seconds (90), mm:ss (1:30) or hh:mm:ss (0:01:30).")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField(TimeFormatter.string(from: engine.currentTime), text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(go)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Go", action: go)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(TimeFormatter.parseTimecode(text) == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func go() {
        if let target = TimeFormatter.parseTimecode(text) {
            engine.seek(to: target)
        }
        dismiss()
    }
}

struct ExportSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var quality: ExportQualityOption = .hd1080p
    @State private var trimToLoop = false
    @State private var applyFilters = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export / Trim").font(.title3.weight(.semibold))
            Text("Save \u{201C}\(engine.currentPlaylistItem?.title ?? "video")\u{201D} in a new format, or just the A\u{2013}B loop region.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Picker("Quality", selection: $quality) {
                ForEach(ExportQualityOption.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }

            Toggle(isOn: $trimToLoop) {
                if engine.abLoop.isActive, let a = engine.abLoop.pointA, let b = engine.abLoop.pointB {
                    Text("Only export loop region (\(TimeFormatter.string(from: a)) \u{2013} \(TimeFormatter.string(from: b)))")
                } else {
                    Text("Only export loop region (set an A\u{2013}B loop first)")
                }
            }
            .disabled(!engine.abLoop.isActive)

            Toggle("Bake in video adjustments & filters", isOn: $applyFilters)
                .disabled(!engine.adjustments.hasColorFilterChanges || quality == .audioOnlyM4A)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export\u{2026}") {
                    let q = quality
                    let trim = trimToLoop && engine.abLoop.isActive
                    let filters = applyFilters && engine.adjustments.hasColorFilterChanges
                    dismiss()
                    Task { await engine.exportCurrent(quality: q, trimToABLoop: trim, applyFilters: filters) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
