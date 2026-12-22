#ifndef EQCORE_H
#define EQCORE_H

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>

#define EQ_BANDS 5

/// A five-band stereo equalizer that can run as a CoreAudio IOProc.
typedef struct EQ EQ;

EQ *_Nullable eq_create(void);
void eq_destroy(EQ *_Nonnull eq);

/// Gains in dB. Safe to call while the sound runs.
void eq_set(EQ *_Nonnull eq, double sampleRate, const double *_Nonnull gains);

/// Whether the result is played. Off, it only listens (see eq_heard) and outputs silence.
void eq_set_audible(EQ *_Nonnull eq, bool audible);

/// True once any sound came in. Without the permission macOS hands over pure silence.
bool eq_heard(const EQ *_Nonnull eq);

/// Reads the last stereo input and writes to the first two output channels.
void eq_process(EQ *_Nonnull eq, const AudioBufferList *_Nullable input, AudioBufferList *_Nonnull output);

/// eq_process as an IOProc; clientData is the EQ.
OSStatus eq_ioproc(AudioObjectID device, const AudioTimeStamp *_Nonnull now, const AudioBufferList *_Nonnull input,
                   const AudioTimeStamp *_Nonnull inputTime, AudioBufferList *_Nonnull output,
                   const AudioTimeStamp *_Nonnull outputTime, void *_Nullable clientData);

/// Reads only the device's last input stream (the tap), so a microphone in the same device is never switched on.
OSStatus eq_use_last_input_only(AudioObjectID device, AudioDeviceIOProcID _Nonnull proc);

#endif
