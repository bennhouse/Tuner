# Tuner

**Status:** Stable · part of [Selfmade Utilities](https://github.com/bennhouse)

Tiny chromatic tuner for the instrument input of an audio interface. Input only: nothing is ever played
(the output streams are switched off for its IOProc and zeroed anyway). Normal window, no menu bar item.

- **Engine:** b-rig's tuner. The chosen channel goes through two 1 kHz Butterworth low-passes and is
  decimated to ~12 kHz (4x at 44.1/48 kHz, 8x at 96). Then the McLeod Pitch Method (b-amp) runs on a
  1536-sample window at 60 Hz, gated at -56 dBFS and 10 dB over the measured input noise (a floor that falls in silence, rises
  slowly and stays under -34 dBFS), with clarity
  ≥ 0.85. Added on top: vDSP dot products with prefix-sum energy (same maths, much faster), and a second
  NSDF peak k periods away for sub-cent precision on high notes.
- **Input:** the saved device (by UID) and channel. Otherwise the first real interface on its instrument
  channel (named like one, else 2: Scarlett Solo input 2), otherwise the system's default input. A missing
  device never overwrites the saved choice; it is used again when it comes back. It never changes the
  device's sample rate, buffer size or the system default.
- **Light:** analysis off the main thread, redraw only on change, and nothing runs while the window is covered
  or minimised.

## Build

    scripts/setup-signing.sh      # once: local signing identity (keeps the microphone permission)
    scripts/build-app.sh          # build, sign, install in /Applications, launch
    NO_INSTALL=1 scripts/build-app.sh

Signed with the hardened runtime; its one exception is the microphone (`Resources/Tuner.entitlements`).
Not notarized: that needs a Developer ID certificate.

## Test hooks

    .build/release/Tuner --selftest      # whole chain on synthetic tones at 44.1/48/96 kHz
    .build/release/Tuner --list-inputs   # input devices as Tuner sees them
    TUNER_DEMO="G#3 +14.6" TUNER_SNAPSHOT=out.png build/Tuner.app/Contents/MacOS/Tuner   # also "-", "denied"
    open -a Tuner --env TUNER_LOG=~/Library/Logs/Tuner-live.log   # device, level and reading every 0.5 s

The icon comes from IconKit/Artwork (`scripts/make-icon.swift` only makes a placeholder when
`Resources/AppIcon.icns` is missing). At 16 and 32 px it uses `icon-source-16/32.png`, copies with thicker
strokes (IconKit/Artwork/thicken.swift), so the fork stays readable.

Theme: the suite's "Studio Matte" (neutral matte greys, no system blue).
