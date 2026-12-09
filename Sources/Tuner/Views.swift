import AppKit
import SwiftUI

// "Full Black" (Linee guida estetica.md): one black plane, hairlines, explicit greys, four text sizes.
/// The whole window is drawn at 1.5x the first design (the user asked for a 50% larger window).
let K: CGFloat = 1.5

enum TypeScale {
    static let title: CGFloat = 21 * K
    static let large: CGFloat = 15 * K
    static let body: CGFloat = 13 * K
    static let small: CGFloat = 11 * K
}

extension Color {
    static let quiet = Color.white.opacity(0.55)
    static let soft = Color.white.opacity(0.68)
    /// Needle colours: a full red and a green of the same contrast on black (6.5:1 and 6.6:1).
    static let inTune = Color(red: 0x1F / 255, green: 0xA6 / 255, blue: 0x4D / 255)
    static let offTune = Color(red: 0xFF / 255, green: 0x50 / 255, blue: 0x47 / 255)
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
}

/// Within ±3 cents, as b-rig.
private func inTune(_ r: Reading) -> Bool { r.active && abs(r.cents) < 3 }
private func stateColor(_ r: Reading) -> Color { inTune(r) ? .inTune : .offTune }

struct ContentView: View {
    static let size = CGSize(width: 472 * K, height: 178 * K - 28)   // + the hidden title bar (28)
    @ObservedObject private var store = Store.shared

    var body: some View {
        VStack(spacing: 0) {
            switch store.status {
            case .denied: DeniedView().frame(maxHeight: .infinity)
            default:
                NoteView(reading: store.reading, empty: store.status == .noInput)
                    .frame(height: 58 * K)
                MeterView(reading: store.reading)
                    .frame(height: 30 * K)
                    .padding(.horizontal, 18 * K)
                ReadoutRow(reading: store.reading, status: store.status)
                    .padding(.horizontal, 18 * K)
                    .padding(.top, 3 * K)
                Spacer(minLength: 0)
            }
            Hairline().padding(.horizontal, 12 * K)
            Footer().frame(height: 27 * K)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .padding(.top, -6 * K)                          // the note sits close under the traffic lights
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(.primary)
    }
}

/// The note, the protagonist: letter centred, sharp and octave in a fixed column beside it, so the
/// letter never moves when a sharp appears.
struct NoteView: View {
    let reading: Reading
    let empty: Bool

    var body: some View {
        let has = reading.midi >= 0 && reading.active   // silence: nothing shown
        let name = has ? Notes.name(reading.midi) : " "  // no note: blank, height kept
        let letter = String(name.prefix(1)), sharp = name.count > 1
        HStack(alignment: .firstTextBaseline, spacing: 2 * K) {
            Color.clear.frame(width: 18 * K, height: 1)
            Text(letter)
                .font(.system(size: 46 * K, weight: .semibold))
                .foregroundStyle(Color.white)
                .contentTransition(.opacity)
            VStack(alignment: .leading, spacing: 0) {
                Text("♯").font(.system(size: TypeScale.title, weight: .semibold)).opacity(sharp ? 1 : 0)
                    .foregroundStyle(Color.white)
                Text(has ? "\(Notes.octave(reading.midi))" : " ")
                    .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.quiet)
            }
            .frame(width: 18 * K, alignment: .leading)
            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 2 * K }
        }
        .opacity(reading.active ? 1 : (has ? 0.4 : (empty ? 0.25 : 0.4)))
        .animation(.easeInOut(duration: 0.2), value: inTune(reading))
        .animation(.easeInOut(duration: 0.4), value: reading.active)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(has ? "\(name) \(Notes.octave(reading.midi))" : "No note")
    }
}

/// -50...+50 cents: one hairline with a few ticks, and the needle (green in tune, red off).
struct MeterView: View {
    let reading: Reading

    var body: some View {
        Canvas { ctx, size in
            let y = size.height / 2
            let w = size.width
            let x = { (c: Float) -> CGFloat in w / 2 + CGFloat(max(-1, min(1, c / 50))) * (w / 2 - 2) }
            ctx.fill(Path(CGRect(x: 0, y: y - 0.5, width: w, height: 1)), with: .color(.white.opacity(0.14)))
            // A tick every 10 cents (the wide window has room): 0 tall, the rest short and faint.
            for i in -5...5 {
                let c = Float(i * 10)
                let h: CGFloat = i == 0 ? 14 * K : (abs(i) == 5 ? 6 * K : 4 * K)
                let a: Double = i == 0 ? 0.6 : (abs(i) == 5 ? 0.3 : 0.22)
                let tx = (x(c) * 2).rounded() / 2
                ctx.fill(Path(CGRect(x: tx - 0.5, y: y - h / 2, width: 1, height: h)), with: .color(.white.opacity(a)))
            }
            if reading.midi >= 0, reading.active {
                let nx = x(reading.cents)
                let needle = Path(roundedRect: CGRect(x: nx - 2.5, y: y - 13 * K, width: 5, height: 26 * K), cornerRadius: 2.5)
                var glow = ctx
                glow.addFilter(.shadow(color: stateColor(reading).opacity(0.55), radius: 6))
                glow.fill(needle, with: .color(stateColor(reading)))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Tuning")
        .accessibilityValue(reading.active ? String(format: "%+.1f cents", reading.cents) : "No note")
    }
}

struct ReadoutRow: View {
    let reading: Reading
    let status: Store.Status

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if reading.active {
                Text(cents).foregroundStyle(stateColor(reading))
                Spacer()
                Text(String(format: "%.2f Hz", reading.hz)).foregroundStyle(Color.quiet)
            } else {
                Spacer()
                Text(message).foregroundStyle(Color.quiet)
                Spacer()
            }
        }
        .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
        .lineLimit(1)
        .animation(.easeInOut(duration: 0.25), value: reading.active)
    }

    private var cents: String {
        let c = (reading.cents * 10).rounded() / 10
        return c == 0 ? "0.0 ct" : String(format: "%+.1f ct", c)
    }

    private var message: String {
        switch status {
        case .noInput: "No input"
        case .paused: "Paused"
        case .starting: " "
        default: " "   // silence: blank
        }
    }
}

struct DeniedView: View {
    @State private var hover = false
    var body: some View {
        VStack(spacing: 6 * K) {
            Text("Microphone access is off").font(.system(size: TypeScale.body, weight: .medium)).foregroundStyle(Color.soft)
            Button("Open Privacy Settings") { Store.shared.openPrivacySettings() }
                .buttonStyle(.plain)
                .font(.system(size: TypeScale.body, weight: .semibold))
                .foregroundStyle(hover ? Color.white : Color.white.opacity(0.92))
                .onHover { hover = $0 }
        }
    }
}

/// Bottom corners: the input (device and channel) on the left, the A4 reference on the right.
struct Footer: View {
    @ObservedObject private var store = Store.shared

    var body: some View {
        HStack(spacing: 8 * K) {
            Menu {
                InputMenuItems()
            } label: {
                FooterLabel(text: inputText)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Input")
            Spacer(minLength: 0)
            Menu {
                ReferenceMenuItems()
            } label: {
                FooterLabel(text: "A \(store.reference)")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Reference pitch")
        }
        .padding(.horizontal, 12 * K)
    }

    private var inputText: String {
        guard let d = store.current else { return "No input" }
        let name = d.name.count > 24 ? String(d.name.prefix(23)) + "…" : d.name
        return d.channels > 1 ? "\(name) · In \(store.channel)" : name
    }
}

struct FooterLabel: View {
    let text: String
    @State private var hover = false
    var body: some View {
        Text(text)
            .font(.system(size: TypeScale.small, weight: .medium).monospacedDigit())
            .foregroundStyle(hover ? Color.soft : Color.quiet)
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

struct InputMenuItems: View {
    @ObservedObject private var store = Store.shared
    var body: some View {
        if store.devices.isEmpty { Text("No Inputs") }
        ForEach(store.devices) { d in
            if d.channels == 1 {
                Toggle(d.name, isOn: Binding(get: { store.current?.uid == d.uid }, set: { _ in store.choose(d, channel: 1) }))
            } else {
                Menu(d.name) {
                    ForEach(1...d.channels, id: \.self) { c in
                        let n = d.channelNames[c - 1]
                        Toggle(n.isEmpty || n == "\(c)" ? "Input \(c)" : "Input \(c) - \(n)",
                               isOn: Binding(get: { store.current?.uid == d.uid && store.channel == c }, set: { _ in store.choose(d, channel: c) }))
                    }
                }
            }
        }
    }
}

struct ReferenceMenuItems: View {
    @ObservedObject private var store = Store.shared
    var body: some View {
        ForEach([432, 436, 437, 438, 439, 440, 441, 442, 443, 444, 446], id: \.self) { hz in
            Toggle("A4 = \(hz) Hz", isOn: Binding(get: { store.reference == hz }, set: { _ in store.reference = hz }))
        }
    }
}
