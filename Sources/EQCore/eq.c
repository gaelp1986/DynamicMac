#include "EQCore.h"
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

typedef struct { double b0, b1, b2, a1, a2; } Coefficients;
typedef struct { double z1, z2; } State;

struct EQ {
    os_unfair_lock lock; // Guards `pending`. The audio thread only ever tries it, and never waits.
    Coefficients pending[EQ_BANDS];
    bool changed;
    // Used by the audio thread alone.
    Coefficients active[EQ_BANDS];
    State state[EQ_BANDS][2];
    atomic_bool audible, heard;
};

static const double kFrequencies[EQ_BANDS] = {80, 250, 1000, 4000, 10000};

// Robert Bristow-Johnson's audio EQ cookbook: shelves at both ends, peaks between.
static Coefficients design(int band, double rate, double gain) {
    Coefficients flat = {1, 0, 0, 0, 0};
    if (!(rate >= 8000 && rate <= 768000) || !isfinite(gain) || fabs(gain) < 0.01) return flat;
    gain = fmin(fmax(gain, -12), 12);
    double w = 2 * M_PI * fmin(kFrequencies[band], rate * 0.45) / rate;
    double A = pow(10, gain / 40), c = cos(w), s = sin(w);
    double b0, b1, b2, a0, a1, a2;
    if (band == 0 || band == EQ_BANDS - 1) {
        double alpha = s / 2 * M_SQRT2, r = 2 * sqrt(A) * alpha;
        double d = band == 0 ? 1 : -1; // The high shelf mirrors the low one.
        b0 = A * ((A + 1) - d * (A - 1) * c + r);
        b1 = d * 2 * A * ((A - 1) - d * (A + 1) * c);
        b2 = A * ((A + 1) - d * (A - 1) * c - r);
        a0 = (A + 1) + d * (A - 1) * c + r;
        a1 = -d * 2 * ((A - 1) + d * (A + 1) * c);
        a2 = (A + 1) + d * (A - 1) * c - r;
    } else {
        double alpha = s / (2 * 0.9);
        b0 = 1 + alpha * A; b1 = -2 * c; b2 = 1 - alpha * A;
        a0 = 1 + alpha / A; a1 = -2 * c; a2 = 1 - alpha / A;
    }
    return (Coefficients){b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0};
}

EQ *eq_create(void) {
    EQ *eq = calloc(1, sizeof(EQ));
    if (!eq) return NULL;
    eq->lock = OS_UNFAIR_LOCK_INIT;
    for (int i = 0; i < EQ_BANDS; i++) eq->active[i].b0 = eq->pending[i].b0 = 1;
    return eq;
}

void eq_destroy(EQ *eq) { free(eq); }

void eq_set(EQ *eq, double rate, const double *gains) {
    Coefficients next[EQ_BANDS];
    for (int i = 0; i < EQ_BANDS; i++) next[i] = design(i, rate, gains[i]);
    os_unfair_lock_lock(&eq->lock);
    memcpy(eq->pending, next, sizeof next);
    eq->changed = true;
    os_unfair_lock_unlock(&eq->lock);
}

void eq_set_audible(EQ *eq, bool audible) { atomic_store(&eq->audible, audible); }
bool eq_heard(const EQ *eq) { return atomic_load(&eq->heard); }

// Boosted loud passages would clip harshly, so the last bit below full scale bends instead.
static inline float limit(double x) {
    double m = fabs(x);
    if (m <= 0.9) return (float)x;
    return (float)copysign(0.9 + 0.1 * tanh((m - 0.9) / 0.1), x);
}

typedef struct { float *data; UInt32 stride, frames; } Channel;

static Channel channel(const AudioBufferList *list, UInt32 wanted) {
    for (UInt32 i = 0; i < list->mNumberBuffers; i++) {
        const AudioBuffer *b = &list->mBuffers[i];
        if (wanted < b->mNumberChannels) {
            if (!b->mData) break;
            return (Channel){(float *)b->mData + wanted, b->mNumberChannels, b->mDataByteSize / (b->mNumberChannels * 4)};
        }
        wanted -= b->mNumberChannels;
    }
    return (Channel){NULL, 0, 0};
}

void eq_process(EQ *eq, const AudioBufferList *input, AudioBufferList *output) {
    for (UInt32 i = 0; i < output->mNumberBuffers; i++) {
        if (output->mBuffers[i].mData) memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
    }
    if (!input) return;
    UInt32 total = 0;
    for (UInt32 i = 0; i < input->mNumberBuffers; i++) total += input->mBuffers[i].mNumberChannels;
    if (total < 2) return;
    // The tap comes after the output device's own inputs, if it has any.
    Channel in[2] = {channel(input, total - 2), channel(input, total - 1)};
    if (!in[0].data || !in[1].data) return;
    UInt32 frames = in[0].frames < in[1].frames ? in[0].frames : in[1].frames;

    if (!atomic_load_explicit(&eq->heard, memory_order_relaxed)) {
        for (UInt32 n = 0; n < frames; n++) {
            if (in[0].data[n * in[0].stride] != 0 || in[1].data[n * in[1].stride] != 0) { atomic_store(&eq->heard, true); break; }
        }
    }
    if (!atomic_load_explicit(&eq->audible, memory_order_relaxed)) return;

    if (os_unfair_lock_trylock(&eq->lock)) {
        if (eq->changed) { memcpy(eq->active, eq->pending, sizeof eq->active); eq->changed = false; }
        os_unfair_lock_unlock(&eq->lock);
    }
    Channel out[2] = {channel(output, 0), channel(output, 1)};
    if (!out[0].data) return;
    if (out[0].frames < frames) frames = out[0].frames;
    if (out[1].data && out[1].frames < frames) frames = out[1].frames;
    for (UInt32 n = 0; n < frames; n++) {
        double y[2];
        for (int ch = 0; ch < 2; ch++) {
            double x = in[ch].data[n * in[ch].stride];
            for (int k = 0; k < EQ_BANDS; k++) {
                const Coefficients *q = &eq->active[k];
                State *z = &eq->state[k][ch];
                double v = q->b0 * x + z->z1;
                z->z1 = q->b1 * x - q->a1 * v + z->z2;
                z->z2 = q->b2 * x - q->a2 * v;
                x = v;
            }
            y[ch] = x;
        }
        // One bad sample would otherwise stay in the filters for good.
        if (!isfinite(y[0]) || !isfinite(y[1])) { memset(eq->state, 0, sizeof eq->state); y[0] = y[1] = 0; }
        if (out[1].data) {
            out[0].data[n * out[0].stride] = limit(y[0]);
            out[1].data[n * out[1].stride] = limit(y[1]);
        } else {
            out[0].data[n * out[0].stride] = limit((y[0] + y[1]) / 2);
        }
    }
}

OSStatus eq_ioproc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                   AudioBufferList *output, const AudioTimeStamp *outputTime, void *clientData) {
    (void)device; (void)now; (void)inputTime; (void)outputTime;
    if (clientData) eq_process(clientData, input, output);
    return noErr;
}

OSStatus eq_use_last_input_only(AudioObjectID device, AudioDeviceIOProcID proc) {
    AudioObjectPropertyAddress streams = {kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(device, &streams, 0, NULL, &size);
    UInt32 count = size / sizeof(AudioStreamID);
    if (status || count < 2) return status; // Only the tap: nothing to turn off.
    UInt32 bytes = (UInt32)(offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn) + count * sizeof(UInt32));
    AudioHardwareIOProcStreamUsage *usage = calloc(1, bytes);
    if (!usage) return kAudioHardwareUnspecifiedError;
    usage->mIOProc = (void *)proc;
    usage->mNumberStreams = count;
    usage->mStreamIsOn[count - 1] = 1;
    AudioObjectPropertyAddress address = {kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
    status = AudioObjectSetPropertyData(device, &address, 0, NULL, bytes, usage);
    free(usage);
    return status;
}
