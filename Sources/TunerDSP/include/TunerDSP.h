#pragma once
#include <CoreAudio/CoreAudio.h>
#include <stdatomic.h>

// The tuner's input path, as in b-rig: the chosen input channel goes through two 1 kHz Butterworth
// low-passes and is decimated to about 12 kHz (4x at 44.1/48 kHz) into a lock-free ring buffer.
// Everything here runs on the audio thread: no allocation, no locks.

typedef struct TunerFeed TunerFeed;   // opaque (atomics inside)

TunerFeed* tf_create(void);
void tf_destroy(TunerFeed* f);
/// Where the channel is in the device's input buffers: buffer index, channels in it, channel inside it.
void tf_set_channel(TunerFeed* f, int buffer, int stride, int offset);
/// Decimated sample rate (what the analysis sees).
double tf_rate(const TunerFeed* f);
/// Full-rate peak of the channel since the last call (and resets it).
float tf_take_peak(TunerFeed* f);
/// Registers tf_ioproc on the device for this feed.
OSStatus tf_create_ioproc(AudioObjectID dev, TunerFeed* f, AudioDeviceIOProcID* out);
/// Switches off, for this IOProc, every output stream and every input stream but `inputStream`.
OSStatus tf_set_stream_usage(AudioObjectID dev, AudioDeviceIOProcID proc, int inputStream);

/// Sets filters and decimation for the device's sample rate and clears the state (call while stopped).
void tf_configure(TunerFeed* f, double deviceRate);
/// Pushes `frames` samples (interleaved by `stride`, starting at `x`).
void tf_push(TunerFeed* f, const float* x, int frames, int stride);
/// Copies the newest `n` samples ending at `end` (a writePos value) into `out`.
void tf_copy(const TunerFeed* f, float* out, int n, long end);
long tf_write_pos(const TunerFeed* f);

/// The IOProc: reads only the input buffer that holds the channel and silences any output buffer.
OSStatus tf_ioproc(AudioObjectID dev, const AudioTimeStamp* now,
                   const AudioBufferList* inData, const AudioTimeStamp* inTime,
                   AudioBufferList* outData, const AudioTimeStamp* outTime, void* client);

/// McLeod Pitch Method (b-amp/b-rig): NSDF, first peak above 0.8 x the highest, parabolic interpolation.
/// Same maths as b-rig, with the dot products done by vDSP and the energy term by prefix sums.
float tf_mpm(const float* x, int n, double fs, int maxLag, float* clarity);
/// The literal b-amp loop, kept as the reference for the self-test.
float tf_mpm_reference(const float* x, int n, double fs, int maxLag, float* clarity);
/// MPM, then the same period measured on a later NSDF peak (k periods away) for sub-cent precision at
/// short periods (high notes), where the parabola on a single period is coarse.
float tf_mpm_refined(const float* x, int n, double fs, int maxLag, float* clarity);
