#ifndef ECG_CORE_H
#define ECG_CORE_H
/* Causal C port of the MATLAB pipeline: apply_sos -> detect_qrs -> beat_features ->
 * classify_beats -> alert_status.  Same results as demo_expected.csv (see tools/replay_demo.c). */
 
#include <stdint.h>
#include <stdbool.h>
#ifdef ECG_USE_CMSIS
#include "arm_math.h"
#endif
 
#define ECG_FS          250
#define ECG_MAX_STAGES  4
#define ECG_RING        512     /* filtered-sample history (power of 2) */
#define ECG_BEATS       64      /* beat history (power of 2)            */
#define ECG_CAND        32      /* candidates buffered during learning  */
#define ECG_PK          128     /* recent local maxima kept for height-ordered pruning */
#define ECG_EVQ         32      /* event queue (power of 2)             */
#define ECG_INTEG_N     38      /* 150 ms window                        */
 
/* Live-signal safety net (NOT in the MATLAB reference): if no beat was accepted for this many
 * samples, SPKI is halved toward NPKI so a bad start cannot lock the detector out forever.
 * Never triggers on demo_ecg (longest gap 402 samples).  Set to 0 for a bit-exact port. */
#ifndef ECG_RECOVER_SAMPLES
#define ECG_RECOVER_SAMPLES 750
#endif
 
/* Live-signal guard on Rule C (NOT in the MATLAB reference): a beat can only be called ectopic if its
 * measured width is at least this many ms.  Normal beats on the live AD8232 signal measure 40-76 ms
 * but jitter enough to pass the relative test (wratio > 1.4); real ectopic beats in MIT-BIH 207 measure
 * >= 148 ms.  Set to 0 for the bit-exact MATLAB rule. */
#ifndef ECG_PVC_MIN_WIDTH_MS
#define ECG_PVC_MIN_WIDTH_MS 100.0f
#endif
 
typedef enum {
    ECG_STARTING = 0,
    ECG_NORMAL   = 1,   /* "no alert" */
    ECG_ECTOPIC  = 2,
    ECG_SLOW     = 3,   /* < 60 bpm   */
    ECG_FAST     = 4,   /* 100-150    */
    ECG_RAPID    = 5    /* > 150      */
} EcgState;
 
typedef struct {
    uint32_t rpk;         /* R-peak sample index (0-based) of the beat this event is about */
    uint8_t  state;       /* EcgState for that beat, including the 5 s hold                */
    uint8_t  pvc;         /* 1 if that beat met Rule C                                     */
    float    bpm;         /* median-of-8 rate at that beat, 0 if not yet available          */
    uint32_t emitted_at;  /* sample index at which the core produced this event             */
} EcgEvent;
 
typedef struct {
    uint32_t rpk;
    float rr, width, ratio, wratio, bpm;
    uint8_t rate;         /* 0: 60-100, 1: <60, 2: 100-150, 3: >150, 255: not available */
    uint8_t pvc;
    uint8_t trig;
} EcgBeat;
 
typedef struct { int32_t loc; float height; int32_t rpk; float width; } EcgCand;
typedef struct { int32_t loc; float height; int32_t rpk; uint8_t decided, keep; } EcgPeak;
 
typedef struct {
    const float *coeffs;                 /* CMSIS order: b0 b1 b2 -a1 -a2 per stage */
    uint8_t stages;
    float   state[4 * ECG_MAX_STAGES];
#ifdef ECG_USE_CMSIS
    arm_biquad_casd_df1_inst_f32 S;
#endif
    uint32_t n;                          /* samples processed */
    float ring[ECG_RING];
    float prev_y, last_y;
    float sq[ECG_INTEG_N];
    int i_index;
    float i0, i1;                        /* integrator output at n-2, n-1 */
    EcgPeak  pk[ECG_PK];  uint8_t pk_head, pk_cnt;    /* ring of recent humps */
    uint32_t pk_lost, pk_forced;
    uint8_t  pk_peak;              /* high-water mark of the hump ring (capacity ECG_PK) */
    EcgCand cbuf[ECG_CAND];  uint8_t ncbuf;
    bool initialized;
    bool learned;
    float SPKI, NPKI, frac;
    uint32_t last_accept_n, last_recover_n;
    EcgBeat  beats[ECG_BEATS];
    uint32_t nbeats;
    EcgEvent evq[ECG_EVQ];
    uint32_t ev_r, ev_w, ev_dropped;
    uint8_t  cur_state;
} EcgCore;
 
void     Ecg_Init(EcgCore *c, const float *coeffs, uint8_t stages);
void     Ecg_SetThresholdFraction(EcgCore *c, float frac);         /* default 0.10; call AFTER Ecg_Init */
void     Ecg_Push(EcgCore *c, float mv);                         /* one sample at 250 Hz */
bool     Ecg_PopEvent(EcgCore *c, EcgEvent *ev);                 /* drain after each Push */
EcgState Ecg_CurrentState(const EcgCore *c);                     /* state of last finalized beat */
float    Ecg_LiveBpm(const EcgCore *c);                          /* display only, available after 3 beats */
uint32_t Ecg_SamplesSinceBeat(const EcgCore *c);
float    Ecg_LastFiltered(const EcgCore *c);
uint32_t Ecg_NumBeats(const EcgCore *c);                         /* beats accepted so far */
bool     Ecg_LastBeat(const EcgCore *c, EcgBeat *out);           /* most recently accepted beat */
 
#endif