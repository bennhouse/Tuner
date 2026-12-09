import Foundation
import TunerDSP

/// `Tuner --selftest`: the whole input chain (filters, decimation, ring buffer, MPM, smoothing) on synthetic
/// guitar-like tones at 44.1, 48 and 96 kHz. Reports the worst cent error and the time to the first reading.
enum SelfTest {
    static func run() -> Int32 {
        var failures = 0
        // literal b-amp loop vs the vDSP version: same maths
        do {
            var x = [Float](repeating: 0, count: Analyser.window)
            for i in x.indices { x[i] = sin(2 * .pi * 110 * Float(i) / 12000) + 0.5 * sin(2 * .pi * 220 * Float(i) / 12000) }
            var c1: Float = 0, c2: Float = 0
            let a = tf_mpm_reference(x, Int32(x.count), 12000, 438, &c1)
            let b = tf_mpm(x, Int32(x.count), 12000, 438, &c2)
            let d = abs(1200 * log2(a / b))
            print(String(format: "mpm fast vs reference: %.5f cents apart (clarity %.4f / %.4f)", d, c1, c2))
            if d > 0.01 { failures += 1 }
        }
        // notes from low B (B0 on a 5-string bass = 30.9 Hz, B1 = 61.7 Hz) to E6 (1318.5 Hz)
        let midis = [23, 28, 35, 40, 45, 50, 52, 55, 59, 64, 69, 76, 81, 88]
        let detunes: [Float] = [-23.4, -7.7, 0, 0.6, 4.3, 18.9]
        for (fs, inh) in [(44100.0, 0.0), (48000.0, 0.0), (96000.0, 0.0), (48000.0, 0.00008)] {
            var worst: Float = 0, worstRaw: Float = 0, worstAt = "", firstMax = 0.0, misses = 0
            for m in midis {
                for d in detunes {
                    let f0 = 440 * pow(2, (Float(m - 69) + d / 100) / 12)
                    let r = simulate(fs: fs, f0: Double(f0), seconds: 0.6, noise: 0.003, inh: inh)
                    guard let first = r.first, r.midi == m + (d > 50 ? 1 : 0) else {
                        misses += 1; print(String(format: "  MISS %@%d %+.1f ct @ %.0f Hz: got midi %d", Notes.name(m), Notes.octave(m), d, fs, r.midi)); continue
                    }
                    let err = abs(r.cents - d), raw = abs(r.rawCents - d)
                    if err > worst { worst = err; worstAt = String(format: "%@%d %+.1f", Notes.name(m), Notes.octave(m), d) }
                    worstRaw = max(worstRaw, raw)
                    firstMax = max(firstMax, first)
                }
            }
            print(String(format: "%5.1f kHz%@: worst error %.3f ct (needle, %@), %.3f ct (raw), first reading <= %.0f ms, misses %d",
                         fs / 1000, inh > 0 ? " (real string, partials sharp: info)" : "", worst, worstAt, worstRaw, firstMax * 1000, misses))
            if (inh == 0 && worst > 0.5) || misses > 0 || firstMax > 0.2 { failures += 1 }
        }
        // silence and noise: no note
        let n = simulate(fs: 48000, f0: 0, seconds: 1, noise: 0.01)
        print("noise only: \(n.midi < 0 ? "no note (ok)" : "note \(n.midi) (WRONG)")")
        if n.midi >= 0 { failures += 1 }
        // continuous use on one analyser: loud unpitched playing (chords, pick noise, muting), a pause,
        // then a soft note. The noise floor must come back down: the note is still seen.
        do {
            let feed = tf_create()!; defer { tf_destroy(feed) }
            tf_configure(feed, 48000)
            tf_set_channel(feed, 0, 1, 0)
            let a = Analyser()
            var rng = SystemRandomNumberGenerator()
            let fs = 48000.0, block = 256
            var t = 0, nextTick = 0.0, seen = false
            var x = [Float](repeating: 0, count: block)
            let f0 = 110.0   // A2, soft: peak about -34 dBFS
            while Double(t) / fs < 13 {
                let sec = Double(t) / fs
                for i in 0..<block {
                    let time = Double(t + i) / fs
                    if sec < 10 { x[i] = 0.3 * Float.random(in: -1...1, using: &rng) }       // 10 s of loud noise
                    else if sec < 11 { x[i] = 0.0002 * Float.random(in: -1...1, using: &rng) } // 1 s pause
                    else { x[i] = Float(0.02 * (sin(2 * .pi * f0 * time) + 0.6 * sin(4 * .pi * f0 * time))) }
                }
                x.withUnsafeBufferPointer { tf_push(feed, $0.baseAddress!, Int32(block), 1) }
                t += block
                while nextTick <= Double(t) / fs {
                    let r = a.tick(feed: feed, written: tf_write_pos(feed), now: nextTick)
                    if nextTick > 11, r.active, r.midi == 45 { seen = true }
                    nextTick += 1.0 / 60
                }
            }
            print("soft note after 10 s of loud noise: \(seen ? "seen (ok)" : "MISSED (sensitivity lost)") floor \(String(format: "%.1f", 20 * log10(max(a.noiseFloor, 1e-9)))) dBFS")
            if !seen { failures += 1 }
        }
        // CPU: one analysis
        let t0 = Date()
        let a = Analyser()
        var x = [Float](repeating: 0, count: Analyser.window)
        for i in x.indices { x[i] = sin(2 * .pi * 82.4 * Float(i) / 12000) }
        a.load(x)
        for _ in 0..<600 { a.analyse(rate: 12000, now: 0) }
        let per = Date().timeIntervalSince(t0) / 600
        print(String(format: "analysis: %.3f ms each = %.2f%% of one core at 60 Hz", per * 1000, per * 60 * 100))
        print(failures == 0 ? "SELFTEST OK" : "SELFTEST FAILED (\(failures))")
        return failures == 0 ? 0 : 1
    }

    struct Result { var midi = -1; var cents: Float = 0; var rawCents: Float = 0; var first: Double? }

    /// Plays a plucked, harmonic-rich tone (2nd harmonic louder than the fundamental, slight string
    /// inharmonicity, decay, noise) through the feed in 256-frame blocks, ticking the analyser at 60 Hz.
    static func simulate(fs: Double, f0: Double, seconds: Double, noise: Float, inh: Double = 0.00008) -> Result {
        let feed = tf_create()!; defer { tf_destroy(feed) }
        tf_configure(feed, fs)
        tf_set_channel(feed, 0, 2, 1)
        let a = Analyser()
        var rng = SystemRandomNumberGenerator()
        let block = 256, total = Int(fs * seconds)
        var buf = [Float](repeating: 0, count: block * 2)   // interleaved stereo, the tone on channel 2
        var t = 0, nextTick = 0.0, res = Result()
        let amps: [Double] = [0.5, 0.8, 0.45, 0.3, 0.2, 0.12]
        while t < total {
            for i in 0..<block {
                let time = Double(t + i) / fs
                var s = 0.0
                if f0 > 0 {
                    for (k, amp) in amps.enumerated() {
                        let h = Double(k + 1), fh = f0 * h * sqrt(1 + inh * h * h)   // inharmonicity
                        if fh < fs / 2 { s += amp * sin(2 * .pi * fh * time) * exp(-time * (1.2 + 0.6 * h)) }
                    }
                    s *= 0.25
                }
                buf[i * 2] = 0
                buf[i * 2 + 1] = Float(s) + noise * Float.random(in: -1...1, using: &rng)
            }
            buf.withUnsafeBufferPointer { tf_push(feed, $0.baseAddress! + 1, Int32(block), 2) }
            t += block
            let now = Double(t) / fs
            while nextTick <= now {
                let r = a.tick(feed: feed, written: tf_write_pos(feed), now: nextTick)
                if r.active, res.first == nil { res.first = nextTick }
                nextTick += 1.0 / 60
            }
        }
        res.midi = a.active(now: Double(total) / fs) ? a.midi : -1
        res.cents = a.shown
        res.rawCents = a.cents
        return res
    }
}

