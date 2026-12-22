import SwiftUI

@MainActor
final class Store: ObservableObject {
    @Published var readings: [Reading] = []
    @Published var updated: Date?

    init() {
        Task { while true { await refresh(); try? await Task.sleep(for: .seconds(60)) } }
    }

    func refresh() async {
        async let c = readClaude()
        async let x = readCodex()
        async let g = readGoogle()
        // OpenCode Go, DeepSeek and DeepInfra are paused; their readers stay in Providers.swift.
        let fresh = await [c, x, g]
        // A failed fetch (a 429 from polling, a dropped connection) keeps the last good reading, marked stale.
        readings = fresh.map { new in
            guard !new.hasData, let e = new.error,
                  var old = readings.first(where: { $0.name == new.name && $0.hasData }) else { return new }
            if old.note == nil || old.note!.hasPrefix("Last fetch failed") {
                old.note = "Last fetch failed (\(e)); showing \(old.asOf.formatted(date: .omitted, time: .shortened))"
            }
            old.stale = true
            return old
        }
        updated = Date()
    }

    var menuBarReadings: [Reading] { readings.filter { $0.short != "DS" && $0.short != "DI" } }

    var title: String {
        if readings.isEmpty { return "Loading" }
        return menuBarReadings.map { r in
            r.unknown ? "\(r.name) unknown" : r.binding.map { "\(r.name) \(Int($0.percent.rounded()))%\($0.blocked ? " limited" : "")" }!
        }.joined(separator: ", ")
    }

    /// The menubar label as one template image, so macOS tints it white or black to match the menubar.
    /// A MenuBarExtra label draws only one image and one text, so the row of logos is rendered here.
    var menuBarImage: NSImage {
        let renderer = ImageRenderer(content: MenuBarLabel(readings: menuBarReadings, loading: readings.isEmpty))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}

struct MenuBarLabel: View {
    let readings: [Reading]
    let loading: Bool

    var body: some View {
        HStack(spacing: 9) {
            if loading { Text("…") }
            ForEach(readings) { r in
                HStack(spacing: 3) {
                    ProviderLogo(short: r.short).frame(width: 14, height: 14)
                    if r.unknown {
                        Image(systemName: "nosign")
                    } else if let b = r.binding {
                        Text("\(Int(b.percent.rounded()))%\(b.blocked ? "!" : "")")
                    }
                }
            }
        }
        .font(.system(size: NSFont.menuBarFont(ofSize: 0).pointSize).monospacedDigit())
        .foregroundStyle(.black)
        .padding(.vertical, 1)
    }
}

struct ProviderLogo: View {
    let short: String

    var body: some View {
        if let shape = ProviderIcon.shapes[short] {
            LogoShape(source: Path(shape)).fill(style: FillStyle(eoFill: true))
        }
    }
}

struct LogoShape: Shape {
    let source: Path

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        let transform = CGAffineTransform(translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
            .scaledBy(x: scale, y: scale)
        return source.applying(transform)
    }
}

@main
struct UsageBarApp: App {
    @StateObject private var store = Store()

    init() { NSApplication.shared.setActivationPolicy(.accessory) }

    var body: some Scene {
        MenuBarExtra {
            PanelView(store: store)
        } label: {
            Image(nsImage: store.menuBarImage).renderingMode(.template).accessibilityLabel(store.title)
        }
            .menuBarExtraStyle(.window)
    }
}

struct PanelView: View {
    @ObservedObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(store.readings) { r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ProviderLogo(short: r.short).frame(width: 15, height: 15)
                        Text(r.name).font(.headline)
                    }
                    if let e = r.error {
                        Text(e).font(.caption).foregroundStyle(.red)
                    }
                    if r.error == nil || !r.facts.isEmpty {
                        ForEach(r.windows) { WindowRow(w: $0) }
                        ForEach(r.facts, id: \.self) { Text($0).font(.caption) }
                        if let n = r.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            Divider()
            HStack {
                Text(store.updated.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" } ?? "Loading…")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Refresh") { Task { await store.refresh() } }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

struct WindowRow: View {
    let w: UsageWindow

    var tint: Color { w.blocked || w.percent >= 90 ? .red : w.percent >= 70 ? .orange : .accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(w.label).font(.caption)
                Spacer()
                Text("\(Int(w.percent.rounded()))%\(w.blocked ? " limited" : "")").font(.caption).monospacedDigit()
                    .foregroundStyle(w.blocked ? Color.red : Color.primary)
                if let d = w.resetsAt {
                    Text("resets \(d, format: .relative(presentation: .numeric))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            ProgressView(value: min(max(w.percent, 0), 100), total: 100).tint(tint)
        }
    }
}
