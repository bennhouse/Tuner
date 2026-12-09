import AppKit
import SwiftUI

// "Studio Matte" (linee_guida_estetica_studio_matte.md): one dark, opaque plane of neutral greys
// (R = G = B), white text, no system blue, 1 pt lines. Colour only for the tuning state, desaturated.
/// The whole window is drawn at 1.5x the first design (the user asked for a 50% larger window).
let K: CGFloat = 1.5

enum TypeScale {
    static let title: CGFloat = 21 * K
    static let large: CGFloat = 15 * K
    static let body: CGFloat = 13 * K
    static let small: CGFloat = 11 * K
}

// MARK: Palette (the suite's Studio Matte tokens)

extension Color {
    /// Top bar, frame, side panels: the tuner's one plane.
    static let window = Color(white: 0.09)
    /// The one colour of every 1 pt line.
    static let line = Color.white.opacity(0.09)
    /// Buttons.
    static let raised = Color(white: 0.165)
    static let raisedHover = Color(white: 0.20)
    /// Meter track (as a slider track).
    static let track = Color.white.opacity(0.14)
    /// Titles, main items, active values.
    static let strong = Color(white: 0.94)
    /// Secondary text, labels.
    static let soft = Color(white: 0.68)
    /// Secondary metadata, units.
    static let quiet = Color(white: 0.44)
    /// Functional states, desaturated: the needle and the cents.
    static let inTune = Color(hex: 0x6BA38A)
    static let offTune = Color(hex: 0xC96A63)

    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

extension NSColor {
    static let matteWindow = NSColor(white: 0.09, alpha: 1)
}

enum Motion {
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Standard: (0.3, 0, 0.2, 1), 0.22 s. With Reduce Motion every animation is a 0.15 s fade.
    static var standard: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .timingCurve(0.3, 0, 0.2, 1, duration: 0.22) }
    /// Pointer over a control.
    static var hover: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .easeOut(duration: 0.12) }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Color.line).frame(height: 1) }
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
        .background(Color.window.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(.white)
        .focusEffectDisabled()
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
                .foregroundStyle(Color.strong)
                .contentTransition(.opacity)
            VStack(alignment: .leading, spacing: 0) {
                Text("♯").font(.system(size: TypeScale.title, weight: .semibold)).opacity(sharp ? 1 : 0)
                    .foregroundStyle(Color.strong)
                Text(has ? "\(Notes.octave(reading.midi))" : " ")
                    .font(.system(size: TypeScale.body, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.quiet)
            }
            .frame(width: 18 * K, alignment: .leading)
            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 2 * K }
        }
        .opacity(reading.active ? 1 : (has ? 0.4 : (empty ? 0.25 : 0.4)))
        .animation(Motion.standard, value: inTune(reading))
        .animation(Motion.standard, value: reading.active)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(has ? "\(name) \(Notes.octave(reading.midi))" : "No note")
    }
}

/// -50...+50 cents: one line with a few ticks, and the needle (matte green in tune, matte red off), flat.
struct MeterView: View {
    let reading: Reading

    var body: some View {
        Canvas { ctx, size in
            let y = size.height / 2
            let w = size.width
            let x = { (c: Float) -> CGFloat in w / 2 + CGFloat(max(-1, min(1, c / 50))) * (w / 2 - 2) }
            ctx.fill(Path(CGRect(x: 0, y: y - 0.5, width: w, height: 1)), with: .color(.track))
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
                ctx.fill(needle, with: .color(stateColor(reading)))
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
        .animation(Motion.standard, value: reading.active)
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
        VStack(spacing: 10 * K) {
            Text("Microphone access is off").font(.system(size: TypeScale.body, weight: .medium)).foregroundStyle(Color.soft)
            // secondary button: raised, 1 pt line, strong text; raisedHover on hover
            Button { Store.shared.openPrivacySettings() } label: {
                Text("Open Privacy Settings")
                    .font(.system(size: TypeScale.body, weight: .medium))
                    .foregroundStyle(Color.strong)
                    .padding(.horizontal, 12 * K)
                    .frame(height: 28 * K)
                    .background(RoundedRectangle(cornerRadius: 7 * K).fill(hover ? Color.raisedHover : Color.raised))
                    .overlay(RoundedRectangle(cornerRadius: 7 * K).strokeBorder(Color.line, lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Motion.hover) { hover = h } }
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
            .foregroundStyle(hover ? Color.strong : Color.soft)
            .onHover { h in withAnimation(Motion.hover) { hover = h } }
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
