// sfx: one long-lived sound player for ULTRAPROMPT (see lua/up/sound.lua).
//
// afplay is a whole process per sound: ~35 ms of CPU and ~0.9 s alive for a
// 45 ms tick. This keeps the effects in memory and mixes them itself.
//
//   stdin   play <id> <volume> <path>     a 16-bit mono 22050 Hz WAV
//   stdout  done <id>    it finished
//           fail <id>    it could not be played (the app uses afplay then)
//
// It ends when stdin closes, so it can't outlive the app, crash or not. The
// default-output unit follows you from speakers to headphones. After LINGER
// quiet seconds the audio device is let go, and nothing runs until the next
// sound.
#include <AudioToolbox/AudioToolbox.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define RATE 22050
#define VOICES 32
#define SOUNDS 256
#define LINGER 4.0
#define MAX_FILE (16 << 20)

typedef struct { char *path; float *data; int n; } Sound;
typedef struct {
  const Sound *s;
  float gain;
  long id;
  atomic_int pos;  // frames played
  atomic_int live; // owned by the audio thread while 1
  int used;        // main thread: waiting for its "done"
} Voice;

static Sound sounds[SOUNDS];
static int nsounds;
static Voice voices[VOICES];
static AudioUnit unit;
static int running;

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

// the audio thread: no locks, no allocation, no I/O
static OSStatus render(void *ctx, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                       UInt32 frames, AudioBufferList *io) {
  (void)ctx; (void)ts; (void)bus;
  float *out = io->mBuffers[0].mData;
  memset(out, 0, frames * sizeof(float));
  int any = 0;
  for (int v = 0; v < VOICES; v++) {
    Voice *x = &voices[v];
    if (!atomic_load_explicit(&x->live, memory_order_acquire)) continue;
    any = 1;
    int pos = atomic_load_explicit(&x->pos, memory_order_relaxed), left = x->s->n - pos;
    int n = left < (int)frames ? left : (int)frames;
    const float *in = x->s->data + pos;
    for (int i = 0; i < n; i++) out[i] += in[i] * x->gain;
    atomic_store_explicit(&x->pos, pos + n, memory_order_relaxed);
    if (pos + n >= x->s->n) atomic_store_explicit(&x->live, 0, memory_order_release);
  }
  if (!any) *flags |= kAudioUnitRenderAction_OutputIsSilence;
  return noErr;
}

static int open_unit(void) {
  AudioComponentDescription d = { kAudioUnitType_Output, kAudioUnitSubType_DefaultOutput, kAudioUnitManufacturer_Apple, 0, 0 };
  AudioComponent c = AudioComponentFindNext(NULL, &d);
  if (!c || AudioComponentInstanceNew(c, &unit)) { unit = NULL; return 0; }
  AudioStreamBasicDescription f = { RATE, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4, 1, 4, 1, 32, 0 };
  AURenderCallbackStruct cb = { render, NULL };
  if (AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f)
      || AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb)
      || AudioUnitInitialize(unit)) {
    AudioComponentInstanceDispose(unit);
    unit = NULL;
    return 0;
  }
  return 1;
}

static int start(void) {
  if (running) return 1;
  if (!unit && !open_unit()) return 0;
  if (AudioOutputUnitStart(unit)) { // e.g. the device went away: a new unit next time
    AudioComponentInstanceDispose(unit);
    unit = NULL;
    return 0;
  }
  return running = 1;
}

// give the device back entirely, not just pause it
static void stop(void) {
  if (unit) {
    AudioOutputUnitStop(unit);
    AudioUnitUninitialize(unit);
    AudioComponentInstanceDispose(unit);
  }
  unit = NULL;
  running = 0;
}

static unsigned le(const unsigned char *p, int n) {
  unsigned v = 0;
  while (n--) v = v << 8 | p[n];
  return v;
}

static const Sound *load(const char *path) {
  for (int i = 0; i < nsounds; i++) if (!strcmp(sounds[i].path, path)) return &sounds[i];
  if (nsounds == SOUNDS) return NULL;
  FILE *f = fopen(path, "rb");
  if (!f) return NULL;
  fseek(f, 0, SEEK_END);
  long size = ftell(f);
  rewind(f);
  unsigned char *b = size > 12 && size <= MAX_FILE ? malloc(size) : NULL;
  int ok = b && fread(b, 1, size, f) == (size_t)size && !memcmp(b, "RIFF", 4) && !memcmp(b + 8, "WAVE", 4);
  fclose(f);
  Sound s = { 0 };
  int fmt = 0;
  for (long at = 12; ok && at + 8 <= size;) {
    unsigned n = le(b + at + 4, 4);
    if (n > size - at - 8) break; // cut short
    const unsigned char *c = b + at + 8;
    if (!memcmp(b + at, "fmt ", 4) && n >= 16)
      fmt = le(c, 2) == 1 && le(c + 2, 2) == 1 && le(c + 4, 4) == RATE && le(c + 14, 2) == 16;
    if (!memcmp(b + at, "data", 4)) {
      if (fmt && n >= 2 && (s.data = malloc(n / 2 * sizeof(float)))) {
        s.n = n / 2;
        for (int i = 0; i < s.n; i++) s.data[i] = (short)le(c + 2 * i, 2) / 32768.0f;
      }
      break;
    }
    at += 8 + (long)n + (n & 1);
  }
  free(b);
  if (!s.data || !(s.path = strdup(path))) { free(s.data); return NULL; }
  sounds[nsounds] = s;
  return &sounds[nsounds++];
}

static void say(const char *what, long id) { printf("%s %ld\n", what, id); }

static void command(char *line) {
  long id;
  float gain;
  int at = 0;
  if (sscanf(line, "play %ld %f %n", &id, &gain, &at) < 2 || !at || !line[at]) return;
  const Sound *s = load(line + at);
  Voice *v = NULL;
  for (int i = 0; i < VOICES && !v; i++) if (!voices[i].used) v = &voices[i];
  if (!s || !v || !start()) { say("fail", id); return; }
  v->s = s;
  v->gain = gain;
  v->id = id;
  v->used = 1;
  atomic_store_explicit(&v->pos, 0, memory_order_relaxed);
  atomic_store_explicit(&v->live, 1, memory_order_release);
}

#ifndef SFX_NO_MAIN
int main(void) {
  signal(SIGPIPE, SIG_IGN);
  setvbuf(stdout, NULL, _IOLBF, 0);
  fcntl(0, F_SETFL, O_NONBLOCK);
  char buf[8192];
  size_t len = 0;
  double quiet = now();
  for (;;) {
    // sleep until a command comes, a sound should have ended, or it's time to
    // let the device go; with nothing going on, until a command comes
    int wait = -1, busy = 0;
    for (int i = 0; i < VOICES; i++) {
      if (!voices[i].used) continue;
      busy = 1;
      int ms = (voices[i].s->n - atomic_load_explicit(&voices[i].pos, memory_order_relaxed)) * 1000L / RATE + 10;
      if (wait < 0 || ms < wait) wait = ms;
    }
    if (!busy && running) {
      double left = quiet + LINGER - now();
      if (left <= 0) stop();
      else wait = left * 1000 + 1;
    }
    struct pollfd p = { 0, POLLIN, 0 };
    if (poll(&p, 1, wait) < 0 && errno != EINTR) return 1;
    if (p.revents) {
      ssize_t n = read(0, buf + len, sizeof buf - 1 - len);
      if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) return 0; // the app is gone
      if (n > 0) len += n;
      buf[len] = 0;
      char *line = buf, *nl;
      while ((nl = strchr(line, '\n'))) { *nl = 0; command(line); line = nl + 1; }
      len -= line - buf;
      memmove(buf, line, len);
      if (len == sizeof buf - 1) len = 0; // not a command of ours
    }
    for (int i = 0; i < VOICES; i++) {
      if (voices[i].used && !atomic_load_explicit(&voices[i].live, memory_order_acquire)) {
        voices[i].used = 0;
        quiet = now();
        say("done", voices[i].id);
      }
    }
    if (ferror(stdout)) return 0;
  }
}
#endif
