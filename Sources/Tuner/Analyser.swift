import Foundation
import TunerDSP

/// What the window shows. `active` stays true for 1.2 s after the last pitched window, then the note fades.
struct Reading: Equatable {
    var midi = -1
    var cents: Float = 0      // smoothed, what the needle shows
    var hz: Float = 0
    var active = false
    var strobe: Float = 0     // strobe phase (moves at a speed proportional to the cents)
}

/// b-rig's TunerAnalyser: a 1536-sample window (~128 ms at 12 kHz), gate at -56 dBFS and 10 dB over the
/// measured noise of the input, McLeod pitch method with clarity >= 0.85, light smoothing. Called at 60 Hz.
final class Analyser {
    static let window = 1536
    static let gatePeak: Float = 0.0016
    static let minClarity: Float = 0.85
    static let hold = 1.2
    static let floorCeiling: Float = 0.02   // -34 dBFS

    var reference: Float = 440
    private(set) var hz: Float = 0, cents: Float = 0, shown: Float = 0, strobe: Float = 0
    private(set) var midi = -1
    private var lastValid = -Double.infinity
    private var floorPk: Float = 0
    var noiseFloor: Float { floorPk }
    private var buf = [Float](repeating: 0, count: Analyser.window)

    func reset() { hz = 0; cents = 0; shown = 0; midi = -1; lastValid = -.infinity; floorPk = 0 }

    func active(now: Double) -> Bool { midi >= 0 && now - lastValid < Self.hold }

    /// One 60 Hz tick on the feed's newest samples. `written` = samples written so far.
    func tick(feed: OpaquePointer, written: Int, now: Double) -> Reading {
        strobe += shown * 0.04
        if written >= Self.window {
            buf.withUnsafeMutableBufferPointer { tf_copy(feed, $0.baseAddress, Int32(Self.window), written) }
            _ = analyse(rate: tf_rate(feed), now: now)
        }
        return reading(now: now)
    }

    func reading(now: Double) -> Reading {
        let on = active(now: now)
        return Reading(midi: midi, cents: shown, hz: hz, active: on, strobe: on ? strobe : 0)
    }

    /// Runs the analysis on `buf`. Returns true when a pitch was accepted.
    @discardableResult
    func analyse(rate: Double, now: Double) -> Bool {
        var pk: Float = 0
        for v in buf { pk = max(pk, abs(v)) }
        if pk < Self.gatePeak {                            // silence: the last note stays, then fades
            floorPk = min(floorPk, pk)                     // and the noise floor comes back down
            return false
        }
        var clarity: Float = 0
        let f = buf.withUnsafeBufferPointer {
            tf_mpm_refined($0.baseAddress, Int32(Self.window), rate, Int32(rate / 27.5) + 2, &clarity)
        }
        // noise of the input: unpitched windows give its level; a note must be 10 dB over it.
        // It falls at once to a quieter window, but rises slowly (about 5 dB a second) and never above
        // -34 dBFS: strummed chords, pick and muting noise are unpitched too, and with a fast rise and no
        // way down in silence they used to lift it for good (the tuner got deafer the longer it ran).
        if clarity < 0.5 { floorPk = min(Self.floorCeiling, floorPk <= 0 ? pk : min(pk, floorPk * 1.01)) }
        if pk < floorPk * 3.2 { return false }
        if f < 27 || f > 1400 || clarity < Self.minClarity { return false }
        hz = (hz > 0 && abs(f - hz) < hz * 0.03) ? hz + 0.6 * (f - hz) : f
        let m = 69 + 12 * log2(hz / reference)
        let newMidi = Int(m.rounded())
        if newMidi != midi { shown = (m - Float(newMidi)) * 100 }
        midi = newMidi
        cents = (m - Float(midi)) * 100
        shown += 0.5 * (cents - shown)
        lastValid = now
        return true
    }

    /// For the self-test: analyse a ready-made decimated window.
    func load(_ x: [Float]) { buf = x }
}

enum Notes {
    static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    static func name(_ midi: Int) -> String { names[(midi % 12 + 12) % 12] }
    static func octave(_ midi: Int) -> Int { midi / 12 - 1 }
}
