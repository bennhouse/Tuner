# Changelog

## 1.0

First release: a small chromatic tuner for the instrument input of an audio interface, built on b-rig's tuner engine.

- Studio Matte look, like the suite's other pro tools: neutral matte greys, the suite's desaturated green and red for the needle and cents, no glow, no focus ring.
- The tuner no longer gets less sensitive the longer it runs: silence lowers the noise floor again, it rises at about 5 dB/s and never above -34 dBFS.
- No redraws while the needle is still; a sample-rate change restarts the analysis cleanly.
- Hardened runtime, with only audio input allowed; a readable icon at 16 and 32 px.
