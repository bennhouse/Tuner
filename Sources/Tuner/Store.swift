import AppKit
import AVFoundation
import CoreAudio
import SwiftUI
import TunerDSP

/// The app's state: input choice (kept between sessions), permission, and the 60 Hz analysis.
@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    enum Status: Equatable { case starting, denied, noInput, listening, paused }

    @Published private(set) var reading = Reading()
    @Published private(set) var status = Status.starting
    @Published private(set) var devices: [InputDevice] = []
    @Published private(set) var current: InputDevice?
    @Published private(set) var channel = 0
    @Published var reference: Int = 440 { didSet { UserDefaults.standard.set(reference, forKey: Keys.reference); analysisQueue.async { [a = analyser, r = reference] in a.reference = Float(r) } } }
    @Published var onTop = false { didSet { UserDefaults.standard.set(onTop, forKey: Keys.onTop); applyOnTop() } }

    private enum Keys { static let uid = "inputUID", channels = "channelByUID", reference = "referenceA4", onTop = "keepOnTop" }
    private let capture = InputCapture()
    private let analyser = Analyser()
    private let analysisQueue = DispatchQueue(label: "tuner.analysis", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var visible = true
    private var demo = false

    private init() {
        let d = UserDefaults.standard
        // the interface's rate changed (Logic, Audio MIDI Setup): a clean restart, as for a new device
        capture.onRateChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let dev = self.current else { return }
                self.begin(dev, self.channel)
            }
        }
        _reference = Published(initialValue: d.object(forKey: Keys.reference) as? Int ?? 440)
        _onTop = Published(initialValue: d.bool(forKey: Keys.onTop))
        analyser.reference = Float(reference)
        var a = HAL.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.devicesChanged() }
        }
    }

    // MARK: start, permission

    func start() {
        if demo { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: connect()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { ok ? Store.shared.connect() : (Store.shared.status = .denied) }
            }
        default: status = .denied
        }
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    // MARK: input choice

    /// The saved device when it's there; otherwise the first real interface, otherwise the system's
    /// default input. Falling back never overwrites the saved choice.
    private func connect() {
        devices = HAL.inputDevices()
        let d = UserDefaults.standard
        let saved = d.string(forKey: Keys.uid)
        let dev = devices.first { $0.uid == saved } ?? devices.first { $0.external } ?? devices.first { $0.id == HAL.defaultInput() } ?? devices.first
        guard let dev else { capture.stop(); current = nil; status = .noInput; stopTimer(); return }
        let ch = channelFor(dev)
        if current == dev, channel == ch, capture.running { return }
        begin(dev, ch)
    }

    private func channelFor(_ dev: InputDevice) -> Int {
        let map = UserDefaults.standard.dictionary(forKey: Keys.channels) as? [String: Int] ?? [:]
        if let c = map[dev.uid], c >= 1, c <= dev.channels { return c }
        return dev.defaultChannel
    }

    func choose(_ dev: InputDevice, channel ch: Int) {
        let d = UserDefaults.standard
        d.set(dev.uid, forKey: Keys.uid)
        var map = d.dictionary(forKey: Keys.channels) as? [String: Int] ?? [:]
        map[dev.uid] = ch
        d.set(map, forKey: Keys.channels)
        begin(dev, ch)
    }

    private func begin(_ dev: InputDevice, _ ch: Int) {
        stopTimer()
        analysisQueue.sync { analyser.reset() }
        reading = Reading()
        current = dev; channel = ch
        guard visible else { capture.stop(); status = .paused; return }
        if capture.start(dev, channel: ch) { status = .listening; startTimer() } else { status = .noInput }
    }

    private func devicesChanged() {
        guard !demo, status != .denied, status != .starting else { return }
        let before = current?.uid
        devices = HAL.inputDevices()
        // the device we use went away, or the saved one came back
        if let before, !devices.contains(where: { $0.uid == before }) { capture.stop(); current = nil }
        // an interface plugged in (or the saved one back): connect() prefers saved, then external, and does
        // nothing when the choice is unchanged
        connect()
    }

    // MARK: window visibility: nothing runs while the window can't be seen

    func setVisible(_ v: Bool) {
        guard v != visible, !demo else { return }
        visible = v
        if v { if let d = current { begin(d, channel) } else { start() } }
        else { stopTimer(); capture.stop(); status = .paused }
    }

    // MARK: 60 Hz analysis off the main thread; the window only redraws when the reading changes

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: analysisQueue)
        t.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .milliseconds(1))
        let feed = capture.feed, a = analyser
        var last = Reading()
        // TUNER_LOG=<path>: input level and reading twice a second (live tests)
        let log = ProcessInfo.processInfo.environment["TUNER_LOG"].flatMap { p -> FileHandle? in
            FileManager.default.createFile(atPath: p, contents: nil); return FileHandle(forWritingAtPath: p)
        }
        if let log, let d = current {
            log.write("device \(d.name) uid \(d.uid) channel \(channel) of \(d.channels) streams \(d.streams) rate \(HAL.sampleRate(d.id)) decimated \(tf_rate(feed)) streamUsage \(capture.streamUsageStatus)\n".data(using: .utf8)!)
        }
        var ticks = 0
        t.setEventHandler {
            let r = a.tick(feed: feed, written: tf_write_pos(feed), now: ProcessInfo.processInfo.systemUptime)
            ticks += 1
            if let log, ticks % 30 == 0 {
                let pk = tf_take_peak(feed)
                let note = r.midi >= 0 ? "\(Notes.name(r.midi))\(Notes.octave(r.midi))" : "-"
                log.write(String(format: "t %.1f peak %.1f dBFS floor %.1f dBFS written %ld note %@ %+.2f ct %.3f Hz active %d\n", Double(ticks) / 60,
                                 20 * log10(max(pk, 1e-9)), 20 * log10(max(a.noiseFloor, 1e-9)), tf_write_pos(feed), note, r.cents, r.hz,
                                 r.active ? 1 : 0).data(using: .utf8)!)
            }
            if r != last {
                last = r
                DispatchQueue.main.async { MainActor.assumeIsolated { Store.shared.reading = r } }
            }
        }
        t.resume()
        timer = t
    }

    private func stopTimer() { timer?.cancel(); timer = nil }

    // MARK: window

    func applyOnTop() {
        for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("main") == true || w.title == "Tuner" { w.level = onTop ? .floating : .normal }
    }

    /// TUNER_DEMO="E2 +2.4" (or "-", "denied"): a fixed state for snapshots.
    func setDemo(_ spec: String) {
        demo = true
        current = InputDevice(id: 0, uid: "demo", name: "Scarlett Solo 4th Gen", channelNames: ["", ""], streams: [2], external: true)
        channel = 2
        if spec == "denied" { status = .denied; return }
        status = .listening
        let parts = spec.split(separator: " ")
        guard let n = parts.first, n != "-" else { return }
        let letters = n.prefix { !$0.isNumber && $0 != "-" }
        let oct = Int(n.dropFirst(letters.count)) ?? 2
        let idx = Notes.names.firstIndex(of: String(letters)) ?? 4
        let midi = (oct + 1) * 12 + idx
        let c = Float(parts.count > 1 ? Double(parts[1]) ?? 0 : 0)
        let hz = Float(reference) * pow(2, (Float(midi - 69) + c / 100) / 12)
        reading = Reading(midi: midi, cents: c, hz: hz, active: true)
    }
}
