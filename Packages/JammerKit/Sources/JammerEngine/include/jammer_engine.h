// Jammer's realtime core: a C API over a small C++20 engine.
//
// Threads:
// - The audio device thread calls only `jm_engine_pull` / `jm_engine_au_render`.
//   Both are `nonblocking`: the compiler (-Werror=function-effects) refuses any
//   allocation, lock or blocking call reachable from them.
// - A render worker inside the engine renders the current plan ahead of the
//   playhead into a lock-free ring buffer (reads files, mixes clips).
// - Everything else (building plans, offline renders, reading sources) runs on
//   ordinary threads.
//
// Plans are immutable once finalized. Publishing a new plan never blocks the
// audio thread: the worker picks it up at its next block.

#ifndef JAMMER_ENGINE_H
#define JAMMER_ENGINE_H

#include <stdbool.h>
#include <stdint.h>
#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>

#ifdef __cplusplus
extern "C" {
#endif

// Marks audio-thread entry points: noexcept, and checked by the compiler to be nonblocking.
#if defined(__cplusplus)
#define JM_NONBLOCKING noexcept __attribute__((nonblocking))
#elif defined(__clang__)
#define JM_NONBLOCKING __attribute__((nonblocking))
#else
#define JM_NONBLOCKING
#endif

// MARK: Sources

/// Sample encodings a source can be read from.
typedef enum jm_sample_format {
    JM_PCM_U8 = 1,   ///< unsigned 8-bit (WAV)
    JM_PCM_I8 = 2,   ///< signed 8-bit (AIFF)
    JM_PCM_I16 = 3,
    JM_PCM_I24 = 4,
    JM_PCM_I32 = 5,
    JM_PCM_F32 = 6,
    JM_PCM_F64 = 7,
} jm_sample_format;

/// An interleaved PCM region of a file, read with pread (never on the audio thread).
typedef struct jm_source jm_source;

/// Opens `frames` frames of interleaved PCM starting at byte `data_offset`.
/// Returns NULL if the file can't be opened.
jm_source *_Nullable jm_source_open(const char *_Nonnull path, int64_t data_offset, int64_t frames,
                                    int32_t channels, jm_sample_format format, bool big_endian);
/// An in-memory source (tests, generated audio). Copies `frames * channels` floats.
jm_source *_Nonnull jm_source_create_memory(const float *_Nonnull interleaved, int64_t frames, int32_t channels);
void jm_source_release(jm_source *_Nullable source);
int64_t jm_source_frames(const jm_source *_Nonnull source);
int32_t jm_source_channels(const jm_source *_Nonnull source);
/// Reads up to `frames` frames from `frame` as interleaved float in [-1, 1).
/// Integer samples are scaled by 2^(bits-1), so int16/int24 round-trip bit-exactly.
/// Returns the frames read; past the end it reads fewer. Thread-safe.
int64_t jm_source_read(const jm_source *_Nonnull source, int64_t frame, int64_t frames, float *_Nonnull interleaved);

// MARK: Plans

/// What the engine plays: tracks of clips over sources, compiled from the document model.
typedef struct jm_plan jm_plan;

typedef enum jm_fade_shape {
    JM_FADE_LINEAR = 0,
    JM_FADE_EQUAL_POWER = 1,
} jm_fade_shape;

jm_plan *_Nonnull jm_plan_create(int32_t channels, double sample_rate);
/// Adds a source the plan's clips can refer to (retained). Returns its index.
int32_t jm_plan_add_source(jm_plan *_Nonnull plan, jm_source *_Nonnull source);
/// How a source's channels go into the document's: `gains` is source_channels × the plan's channels, row by
/// source channel. Without it a mono source goes to every channel and the others channel for channel.
void jm_plan_set_source_matrix(jm_plan *_Nonnull plan, int32_t source, const float *_Nonnull gains, int32_t source_channels);
/// The surround panner's layout: each loudspeaker's channel and direction (degrees, azimuth positive to the
/// left; an elevation above 0 puts it in the height layer), or an Ambisonics order (1–3) with no loudspeakers.
void jm_plan_set_pan_layout(jm_plan *_Nonnull plan, int32_t order, const int32_t *_Nullable channels,
                            const double *_Nullable azimuths, const double *_Nullable elevations, int32_t count);
/// A bus's image turned round the listener (degrees over the timeline; one point for a fixed turn), in a
/// loudspeaker layout set with jm_plan_set_pan_layout first.
void jm_plan_set_bus_turn(jm_plan *_Nonnull plan, int32_t bus, const int64_t *_Nonnull frames, const float *_Nonnull values, int32_t count);
/// A mono or stereo source placed by the surround panner: its azimuth and elevation over the timeline (straight
/// lines between points, degrees; one point for a fixed place) and a stereo source's width.
void jm_plan_set_source_placement(jm_plan *_Nonnull plan, int32_t source,
                                  const int64_t *_Nonnull az_frames, const float *_Nonnull az_values, int32_t az_count,
                                  const int64_t *_Nonnull el_frames, const float *_Nonnull el_values, int32_t el_count, double width);
/// A sound field (AmbiX of `order` 1–3, the source's channel count) turned round the listener as it plays: its
/// yaw, pitch and roll over the timeline (degrees, straight lines between points; one point each for a fixed
/// turn), and `base`, how the turned field goes into the document (components × the plan's channels, row by
/// component: the field itself into an Ambisonics document, or a decoder into loudspeakers).
void jm_plan_set_source_turn(jm_plan *_Nonnull plan, int32_t source, int32_t order, const float *_Nonnull base,
                             const int64_t *_Nonnull yaw_frames, const float *_Nonnull yaw_values, int32_t yaw_count,
                             const int64_t *_Nonnull pitch_frames, const float *_Nonnull pitch_values, int32_t pitch_count,
                             const int64_t *_Nonnull roll_frames, const float *_Nonnull roll_values, int32_t roll_count);
/// A bus's sound field turned round the listener, in an Ambisonics document of `order` 1–3 (as many channels as
/// the field has components): its yaw, pitch and roll over the timeline, as jm_plan_set_source_turn's, after
/// the bus's fader.
void jm_plan_set_bus_field_turn(jm_plan *_Nonnull plan, int32_t bus, int32_t order,
                                const int64_t *_Nonnull yaw_frames, const float *_Nonnull yaw_values, int32_t yaw_count,
                                const int64_t *_Nonnull pitch_frames, const float *_Nonnull pitch_values, int32_t pitch_count,
                                const int64_t *_Nonnull roll_frames, const float *_Nonnull roll_values, int32_t roll_count);
/// Adds a track. Gain is linear. Returns its index.
int32_t jm_plan_add_track(jm_plan *_Nonnull plan, float gain, bool mute);
/// Adds a clip: `length` frames of `source` from `source_start`, placed at `timeline_start`.
/// Fades are in frames and lie inside the clip. Gain is linear.
void jm_plan_add_clip(jm_plan *_Nonnull plan, int32_t track, int32_t source, int64_t source_start,
                      int64_t timeline_start, int64_t length, float gain,
                      int64_t fade_in, int64_t fade_out, jm_fade_shape shape);
/// Adds a bus: what is routed to it is summed, given this gain and pan, and passed on (to the output
/// until `jm_plan_set_bus_output` says another bus). `pan_l` and `pan_r` are the gains of the left and
/// right channel, 1 and 1 at the centre; they only apply to stereo plans. Returns its index.
int32_t jm_plan_add_bus(jm_plan *_Nonnull plan, float gain, bool mute, float pan_l, float pan_r);
/// Sends a bus on to another bus (-1: the output). A bus can't feed itself; a loop is cut at finalize.
void jm_plan_set_bus_output(jm_plan *_Nonnull plan, int32_t bus, int32_t output);
/// Routes a track to a bus (-1: the output) with a pan. A plan where nothing is routed or panned
/// renders exactly as it did before buses existed.
void jm_plan_set_track_route(jm_plan *_Nonnull plan, int32_t track, int32_t bus, float pan_l, float pan_r);
/// Sends a copy of a track to a bus, with a gain: before the track's fader and pan (`pre`), or after
/// them. A muted track sends nothing.
void jm_plan_add_track_send(jm_plan *_Nonnull plan, int32_t track, int32_t bus, float gain, bool pre);
/// The same from one bus to another. A send that would close a loop is cut at finalize.
void jm_plan_add_bus_send(jm_plan *_Nonnull plan, int32_t bus, int32_t to, float gain, bool pre);
/// After finalize: the longest path through the mixer, in frames (0 without plugins on buses), and the
/// delay added to a track's or a bus's own way out so that it lines up with the longest path it meets.
int64_t jm_plan_total_latency(const jm_plan *_Nonnull plan);
int64_t jm_plan_compensation(const jm_plan *_Nonnull plan, bool bus, int32_t index);
/// Sorts and freezes the plan. Must be called before rendering or publishing.
/// Automation of one parameter of a plugin on a strip (`kind` 0 a track, 1 a bus, 2 the master): the
/// unit's place in the strip's chain, the unit's own number for the parameter (an Audio Unit's parameter
/// id), and points (frame on the timeline, value in the parameter's own unit) with a straight line
/// between them, the first value before the first point and the last after the last. The parameter is
/// set once every 512 frames, before those frames are worked, to the line's value where they enter the
/// strip's plugins; so what is rendered depends only on the place on the timeline. Before finalize.
void jm_plan_add_param_curve(jm_plan *_Nonnull plan, int32_t kind, int32_t index, int32_t unit, uint32_t parameter,
                             const int64_t *_Nonnull frames, const float *_Nonnull values, int32_t count);
void jm_plan_finalize(jm_plan *_Nonnull plan);
/// Lets `plan` go on from where `previous` has got to, instead of starting afresh: when both are
/// finalized, have the very same plugin chains and graphs of the same shape (a mute, a level, a pan or a
/// send's level changed, nothing added or removed), the running state moves over: delay lines, the place
/// on the timeline, the plugins' tails. The next render of `plan` must then be from the frame after the
/// last one rendered of `previous`. Returns false, with nothing done, when it can't be (the plan then
/// starts afresh as it always did). The engine does this by itself when it is given a new plan while it
/// plays. Not for use while either plan is being rendered on another thread.
bool jm_plan_continue_from(jm_plan *_Nonnull plan, jm_plan *_Nonnull previous);
void jm_plan_release(jm_plan *_Nullable plan);
/// The end of the last clip, in frames.
int64_t jm_plan_length(const jm_plan *_Nonnull plan);
int32_t jm_plan_channels(const jm_plan *_Nonnull plan);

/// Renders `frames` frames from `start` as interleaved float. Deterministic: the
/// same plan and range always give the same bits, whatever the block size.
/// Not for the audio thread. Returns false if the plan isn't finalized.
bool jm_render(const jm_plan *_Nonnull plan, int64_t start, int64_t frames, float *_Nonnull interleaved);

// MARK: Insert chains (Audio Units)
//
// A track can run its audio through a chain of Audio Units before its gain. Chains run in
// the render worker or an offline render, never on the device thread. Each chain keeps
// its own stream position: rendering from anywhere other than where it left off resets
// the units and pre-rolls `preroll` frames, and the chain's total latency is compensated,
// so the track stays in time with the others. Units process fixed 512-frame quanta, so
// the output doesn't depend on the caller's block size.

/// One Audio Unit instance, set up by the caller: non-interleaved float32 at the plan's
/// rate and channel count on input and output bus 0, maximum frames per slice >= 512,
/// initialized. Takes over the unit's input render callback. `release(context)` runs
/// when the last chain using it is gone (on whatever thread drops it).
typedef struct jm_unit jm_unit;
jm_unit *_Nonnull jm_unit_create(AudioUnit _Nonnull unit, int32_t channels, void *_Nullable context,
                                 void (*_Nullable release)(void *_Nullable context));
/// An effect that isn't an Audio Unit (a VST 3 or CLAP plugin held by a helper process).
/// `process` gets planar input and writes planar output, `channels` × `frames` floats each
/// (channel c at c × frames), and returns false when the block wasn't processed; the chain then
/// lets the input through, delayed by the unit's latency so the track stays in time. It is
/// called from the render worker or an offline render, never the device thread, and may block.
/// A processor with a sidechain input: `key` is laid out like `in` and is in step with it (silence when
/// nothing is keyed to the unit).
jm_unit *_Nonnull jm_unit_create_keyed_processor(int32_t channels, void *_Nullable context,
                                                 bool (*_Nonnull process)(void *_Nullable context, const float *_Nonnull in, const float *_Nonnull key,
                                                                          float *_Nonnull out, int32_t channels, int32_t frames),
                                                 void (*_Nullable reset)(void *_Nullable context), void (*_Nullable release)(void *_Nullable context));
/// Lets an Audio Unit pull a key on its second input (the caller has given that input its format before
/// the unit was initialised). False if the unit won't take it. True for a keyed processor.
bool jm_unit_enable_key_input(jm_unit *_Nonnull unit);
jm_unit *_Nonnull jm_unit_create_processor(int32_t channels, void *_Nullable context,
                                           bool (*_Nonnull process)(void *_Nullable context, const float *_Nonnull in, float *_Nonnull out,
                                                                    int32_t channels, int32_t frames),
                                           void (*_Nullable reset)(void *_Nullable context),
                                           void (*_Nullable release)(void *_Nullable context));
/// Gives a processor unit parameters that a lane can set: `control` is called with the unit's context,
/// the parameter's number and its value, before the block the value holds for, on the thread that
/// renders (never the device thread). An Audio Unit needs none: its parameters are set on the unit itself.
void jm_unit_set_control(jm_unit *_Nonnull unit, void (*_Nonnull control)(void *_Nullable context, uint32_t parameter, float value));
void jm_unit_release(jm_unit *_Nullable unit);

typedef struct jm_chain jm_chain;
jm_chain *_Nonnull jm_chain_create(int32_t channels, int64_t preroll);
/// Appends a unit (retained) with its latency in frames.
void jm_chain_add(jm_chain *_Nonnull chain, jm_unit *_Nonnull unit, int64_t latency);
void jm_chain_release(jm_chain *_Nullable chain);
/// The sum of the units' latencies, in frames.
int64_t jm_chain_latency(const jm_chain *_Nonnull chain);
/// The last error a unit returned while rendering (0 if none). A failing unit passes its
/// input through.
OSStatus jm_chain_status(const jm_chain *_Nonnull chain);
/// Runs `track` through `chain` (retained) before its gain. Before finalize.
void jm_plan_set_chain(jm_plan *_Nonnull plan, int32_t track, jm_chain *_Nonnull chain);
/// Runs a bus through `chain` (retained) after its sum and before its fader. A chain on a bus makes what
/// leaves the bus late by the chain's latency; the plan then delays every other path to the longest where
/// signals meet, and renders that far ahead, so the mix still comes out on the sample. Before finalize.
void jm_plan_set_bus_chain(jm_plan *_Nonnull plan, int32_t bus, jm_chain *_Nonnull chain);
/// A sidechain key: the signal of a track or a bus (`from`), after its fader and pan, goes to the key
/// input of unit `unit` (its place in the chain) on a track or a bus (`to`), in step with the audio that
/// unit is working on. With a key in a plan every strip runs in the mixer graph. A key that points at
/// nothing, or that would close a loop, is dropped by finalize; `jm_plan_key_count` says how many are left.
void jm_plan_add_key(jm_plan *_Nonnull plan, bool to_bus, int32_t to, int32_t unit, bool from_bus, int32_t from);
int32_t jm_plan_key_count(const jm_plan *_Nonnull plan);
/// The master: everything summed runs through `chain` (its plugins, or null), is multiplied by `gain`,
/// and then runs through `limiter` (or null), last of all. Both chains are retained. What they add in
/// latency is part of `jm_plan_total_latency` and is hidden like the rest. Before finalize.
void jm_plan_set_master(jm_plan *_Nonnull plan, float gain, jm_chain *_Nullable chain, jm_chain *_Nullable limiter);
/// Automation of a level, added to the fader: `count` points (timeline frame, dB), the frames strictly
/// rising. A straight line in dB between points; the first value before the first, the last after the
/// last. `kind`: 0 a track, 1 a bus (`index` is its index), 2 the master. Read at the strip's own place
/// on the timeline whatever plugins come before it, and applied without steps (see Curve). A send before
/// the fader doesn't have it. A curve whose frames don't rise or whose values aren't numbers is not used
/// at all. Without a curve nothing is different from a plan that never had one. Before finalize.
void jm_plan_set_gain_curve(jm_plan *_Nonnull plan, int32_t kind, int32_t index, const int64_t *_Nonnull frames, const float *_Nonnull db, int32_t count);
/// The same for the other things a strip's automation moves. `what`: 0 the level in dB (as above), 1 a
/// mute as an amplitude from 0 to 1 (straight lines: the caller writes a mute as short ramps, so it never
/// clicks; it silences sends before the fader too, as the mute button does), 2 the pan from −1 to 1 (by
/// the law of a fixed pan; set the strip's fixed pan to the centre when giving one, since this takes its
/// place; stereo plans only). The master has a level only.
/// Automation of a send's level (dB, added to the send's own gain): the send from a track (or a bus, with
/// `fromBus`) to bus `to`, which must have been added. On the timeline of the strip it is taken from.
void jm_plan_set_send_curve(jm_plan *_Nonnull plan, bool fromBus, int32_t from, int32_t to, const int64_t *_Nonnull frames, const float *_Nonnull db, int32_t count);
void jm_plan_set_curve(jm_plan *_Nonnull plan, int32_t kind, int32_t index, int32_t what, const int64_t *_Nonnull frames, const float *_Nonnull values, int32_t count);
int64_t jm_plan_master_latency(const jm_plan *_Nonnull plan);

// MARK: Engine

typedef struct jm_engine jm_engine;

/// `ring_frames` is how far the worker renders ahead (rounded up to a power of two).
jm_engine *_Nonnull jm_engine_create(int32_t channels, double sample_rate, int32_t ring_frames);
void jm_engine_destroy(jm_engine *_Nullable engine);
/// Publishes a finalized plan (retained). The worker uses it from its next block.
void jm_engine_set_plan(jm_engine *_Nonnull engine, jm_plan *_Nullable plan);
/// Starts (or restarts) playback at `frame`. Audio already rendered ahead is discarded.
void jm_engine_play(jm_engine *_Nonnull engine, int64_t frame);
/// Starts (or restarts) playback at `frame` and plays loop_start..<loop_end over and over, with no gap where it goes
/// round, until stopped: each time round is what a render of the range from its start would be (Transport › Loop
/// Selection). The playhead stays inside the range; a `frame` outside it starts at loop_start. An empty range plays
/// as jm_engine_play.
void jm_engine_play_loop(jm_engine *_Nonnull engine, int64_t frame, int64_t loop_start, int64_t loop_end);
void jm_engine_stop(jm_engine *_Nonnull engine);
bool jm_engine_is_playing(const jm_engine *_Nonnull engine);
/// The timeline frame the device has played up to.
int64_t jm_engine_playhead(const jm_engine *_Nonnull engine);
/// Output gain, linear. Applied on the audio thread.
void jm_engine_set_gain(jm_engine *_Nonnull engine, float gain);
/// The highest absolute sample per channel since the last call (then resets).
float jm_engine_take_peak(jm_engine *_Nonnull engine, int32_t channel);
/// Times the device asked for audio the worker hadn't rendered yet.
int64_t jm_engine_underruns(const jm_engine *_Nonnull engine);
/// For test copies of the app. Silent: the device gets zeros, after the meters have seen the audio.
/// The tap counts what is handed to the device before the volume (the sum of squares over every channel,
/// and the device frames), from when it is switched on; switching it on or off starts the count afresh.
void jm_engine_set_silent(jm_engine *_Nonnull engine, bool silent);
/// A level under a hand, while the sound plays. For a strip (`kind` 0 a track, 1 a bus, 2 the master),
/// `db` is put on by the render thread from its next block, ramped within the block: in the place of the
/// strip's level lane when `replaces` (what is then put on can be taken back with jm_engine_take_applied,
/// to be written as the lane), or on top of the lane otherwise (only heard). It holds for the plan with
/// that serial and no other, so the plan that follows, with the fader or the lane the hand left, takes
/// over between two blocks. `plan_serial` 0 takes the trim off. A render that isn't the engine's own
/// playback (an export, a measurement) never has it. With no trim the output is bit for bit what it was.
void jm_engine_set_live_gain(jm_engine *_Nonnull engine, int32_t kind, int32_t index, float db, bool replaces, uint64_t plan_serial);
/// What the render thread has put on since the last call, oldest first: for each entry the strip, the
/// frame of the strip's own timeline, and the level in dB at that frame (it goes straight from one
/// entry to the next). Returns how many were written, at most `max`.
/// Peak meters: each strip's highest sample peak after its fader (before its pan), linear, over the blocks heard in
/// [from, to) on the timeline. kind 0: tracks (count of them), 1: buses, 2: the master (count 1). Main thread, no lock.
void jm_engine_meter_peaks(const jm_engine *_Nonnull engine, int64_t from, int64_t to, int32_t kind, int32_t count, float *_Nonnull out);
/// The same peaks measured over a render of [start, start + frames) of a finalized plan, with no device: what the
/// meters are tested against.
bool jm_render_peaks(const jm_plan *_Nonnull plan, int64_t start, int64_t frames, int32_t kind, int32_t count, float *_Nonnull out);
int32_t jm_engine_take_applied(jm_engine *_Nonnull engine, int32_t *_Nonnull kinds, int32_t *_Nonnull indices, int64_t *_Nonnull frames, float *_Nonnull db, int32_t max);
/// Which plan this is among all that have been made (1, 2, …): what a live trim is tied to.
uint64_t jm_plan_serial(const jm_plan *_Nonnull plan);
/// Marks a track as one a fader may be ridden on while this plan plays (before finalize). It is then
/// worked as a strip of its own also where plain tracks are otherwise summed together; the sound is the same.
void jm_plan_set_track_live(jm_plan *_Nonnull plan, int32_t track, bool live);
/// How far ahead of the playhead the engine renders, in frames at the device's rate. 0 (the default):
/// the whole ring, about a third of a second, which gives the render thread the most room. A small
/// number (about 20 ms' worth) while a hand is on a control: a change to the plan is then heard that
/// soon. Changing it never skips or repeats a frame and touches nothing that makes the sound; what it
/// costs is the render thread's margin against a dropout.
void jm_engine_set_ahead(jm_engine *_Nonnull engine, int32_t frames);
/// How many times a plan given while playing has gone on from the one before it without a reset.
int64_t jm_engine_continued(const jm_engine *_Nonnull engine);
/// Frames rendered and not yet played.
int64_t jm_engine_buffered(const jm_engine *_Nonnull engine);
void jm_engine_tap(jm_engine *_Nonnull engine, bool on);
void jm_engine_tap_read(const jm_engine *_Nonnull engine, double *_Nonnull energy, int64_t *_Nonnull frames);
/// True once the audio thread has taken the latest play request (the seek has happened).
bool jm_engine_seek_settled(const jm_engine *_Nonnull engine);
/// Blocks until the worker has rendered ahead (or `timeout_ms` passes). For tests.
bool jm_engine_wait_primed(jm_engine *_Nonnull engine, int32_t timeout_ms);

/// Audio thread: fills `channels` non-interleaved buffers with `frames` device frames.
void jm_engine_pull(jm_engine *_Nonnull engine, float *_Nonnull const *_Nonnull outs, int32_t channels,
                    int32_t frames) JM_NONBLOCKING;

/// Describes the device. Call while the device isn't running. `device_rate` is the
/// device's sample rate: when it differs from the project's, the render worker
/// resamples (the audio thread never does). Slot i writes engine channel
/// `sources[i]` to interleaved channel `channels[i]` of output buffer `buffers[i]`
/// (both from 0); up to 64 slots. Channels without a slot are silent.
void jm_engine_set_output(jm_engine *_Nonnull engine, double device_rate, const int32_t *_Nonnull buffers,
                          const int32_t *_Nonnull channels, const int32_t *_Nonnull sources,
                          const float *_Nullable gains, int32_t count);
/// The rate the engine is producing for (the project rate until set_output).
double jm_engine_output_rate(const jm_engine *_Nonnull engine);

/// An AudioDeviceIOProc for a HAL device whose output streams are float32
/// (interleaved or not), routed by jm_engine_set_output; client_data is the engine.
OSStatus jm_engine_ioproc(AudioObjectID device, const AudioTimeStamp *_Nonnull now,
                          const AudioBufferList *_Nonnull input_data, const AudioTimeStamp *_Nonnull input_time,
                          AudioBufferList *_Nonnull output_data, const AudioTimeStamp *_Nonnull output_time,
                          void *_Nullable client_data) JM_NONBLOCKING;

/// An AURenderCallback for an output unit fed non-interleaved float32; refCon is the engine.
OSStatus jm_engine_au_render(void *_Nonnull ref_con, AudioUnitRenderActionFlags *_Nonnull flags,
                             const AudioTimeStamp *_Nonnull time_stamp, UInt32 bus, UInt32 frames,
                             AudioBufferList *_Nullable io_data) JM_NONBLOCKING;

// MARK: Capture (recording)
//
// Recording, the realtime half: the input device's IOProc hands each block to the capture, which copies each armed
// track's channels into a lock-free ring of its own and notes their peaks; a writer thread drains the rings into files.
// Nothing allocates, locks or blocks on the device thread. A ring the writer didn't drain in time drops frames and
// counts them, never silently. Started only from the window (the agent API has no way to start it).

typedef struct jm_capture jm_capture;

/// A capture of `tracks` armed tracks from a device with `device_channels` input channels: track t takes `count[t]`
/// channels (1 or 2) from input channel `first[t]` on. Each ring holds `ring_seconds` at `rate`. NULL on bad input.
jm_capture *_Nullable jm_capture_create(int32_t device_channels, int32_t tracks, const int32_t *_Nonnull first,
                                        const int32_t *_Nonnull count, double rate, double ring_seconds);
void jm_capture_release(jm_capture *_Nullable capture);

/// The device thread's part: one block of the device's input, `frames` interleaved over `device_channels`.
void jm_capture_push(jm_capture *_Nonnull capture, const float *_Nonnull interleaved, int32_t frames) JM_NONBLOCKING;

/// The same from a HAL device's input streams (float32, interleaved or not); client_data is the capture.
OSStatus jm_capture_ioproc(AudioObjectID device, const AudioTimeStamp *_Nonnull now,
                           const AudioBufferList *_Nonnull input_data, const AudioTimeStamp *_Nonnull input_time,
                           AudioBufferList *_Nonnull output_data, const AudioTimeStamp *_Nonnull output_time,
                           void *_Nullable client_data) JM_NONBLOCKING;

/// The writer's part: up to `max_frames` of track t's frames (interleaved over its channels) into `out`. Returns them.
int32_t jm_capture_pull(jm_capture *_Nonnull capture, int32_t track, float *_Nonnull out, int32_t max_frames);

/// Frames track t lost because its ring was full when the device pushed (the writer fell behind).
int64_t jm_capture_dropped(const jm_capture *_Nonnull capture, int32_t track);

/// The highest absolute sample of track t's channels since this was last asked, linear (the input meters).
float jm_capture_take_peak(jm_capture *_Nonnull capture, int32_t track);

/// Frames the device has pushed so far (the recording's length).
int64_t jm_capture_frames(const jm_capture *_Nonnull capture);

/// Pushes are taken into the rings only while recording; while armed but not recording only the peaks are noted.
void jm_capture_set_recording(jm_capture *_Nonnull capture, bool recording);

#ifdef __cplusplus
}
#endif

#endif
