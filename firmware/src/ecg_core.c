#include "ecg_core.h"
#include <string.h>
#include <math.h>
 
#define MINDIST   50                    /* round(0.2*fs): findpeaks 'MinPeakDistance'      */
#define RIPE      (2 * MINDIST + 2)     /* samples after a hump before its fate is final   */
#define LEARN_LO  500                   /* detect_qrs: keep = locs > 2*fs   (1-based)       */
#define LEARN_HI  1500                  /* detect_qrs: init = locs < 6*fs   (1-based)       */
#define HOLD      (5 * ECG_FS)          /* alert_status hold, 5 s                          */
 
/* ------------------------------------------------------------------ filter */
void Ecg_Init(EcgCore *c, const float *coeffs, uint8_t stages) {
    memset(c, 0, sizeof(EcgCore));
    c->coeffs = coeffs;
    c->stages = stages > ECG_MAX_STAGES ? ECG_MAX_STAGES : stages;
    c->frac = 0.10f;
    c->cur_state = ECG_STARTING;
    c->initialized = true;
#ifdef ECG_USE_CMSIS
    arm_biquad_casd_df1_init_f32(&c->S, c->stages, (float32_t *)c->coeffs, c->state);
#endif
}
 
void Ecg_SetThresholdFraction(EcgCore *c, float frac) {
    if (frac > 0.0f && frac < 1.0f) c->frac = frac;
}
 
static float apply_biquad(EcgCore *c, float x) {
#ifdef ECG_USE_CMSIS
    float out;
    arm_biquad_casd_df1_f32(&c->S, &x, &out, 1);
    return out;
#else
    float yn = x;
    const float *coef = c->coeffs;
    for (uint8_t i = 0; i < c->stages; i++) {
        float *s = &c->state[i * 4];          /* x[n-1], x[n-2], y[n-1], y[n-2] */
        float w = yn * coef[0] + s[0] * coef[1] + s[1] * coef[2] + s[2] * coef[3] + s[3] * coef[4];
        s[1] = s[0];  s[0] = yn;
        s[3] = s[2];  s[2] = w;
        yn = w;
        coef += 5;
    }
    return yn;
#endif
}
 
/* ------------------------------------------------------------------ small helpers */
static float median_n(const float *a, int n) {
    float t[ECG_BEATS];
    for (int i = 0; i < n; i++) {
        float v = a[i]; int j = i - 1;
        while (j >= 0 && t[j] > v) { t[j + 1] = t[j]; j--; }
        t[j + 1] = v;
    }
    return (n & 1) ? t[n / 2] : 0.5f * (t[n / 2 - 1] + t[n / 2]);
}
 
static EcgBeat *beat_at(EcgCore *c, uint32_t k) { return &c->beats[k % ECG_BEATS]; }
static EcgPeak *pk_at(EcgCore *c, int i)        { return &c->pk[(c->pk_head + i) % ECG_PK]; }
 
/* ------------------------------------------------------------------ beats, rate, events */
 
/* ---- beat_features.m: width of the QRS from the filtered signal around the R peak.
 * width_ms = time between the first and last point in rpk +-200 ms where |slope| > 25 % of the
 * local maximum slope.  Needs 50 samples AFTER the R peak, so it is measured when the hump is
 * decided (>=102 samples later), while those samples are still in the ring buffer. */
static float beat_width_ms(const EcgCore *c, int32_t rpk) {
    const int32_t w = 50;                                   /* round(0.20*fs) */
    int32_t a = rpk - w;  if (a < 0) a = 0;
    int32_t b = rpk + w;  if (b > (int32_t)c->n) b = (int32_t)c->n;   /* newest sample index = n */
    float smax = 0.0f;
    for (int32_t i = a; i < b; i++) {
        float s = fabsf(c->ring[(uint32_t)(i + 1) % ECG_RING] - c->ring[(uint32_t)i % ECG_RING]);
        if (s > smax) smax = s;
    }
    float thr = 0.25f * smax;
    int32_t first = -1, last = -1;
    for (int32_t i = a; i < b; i++) {
        float s = fabsf(c->ring[(uint32_t)(i + 1) % ECG_RING] - c->ring[(uint32_t)i % ECG_RING]);
        if (s > thr) { if (first < 0) first = i; last = i; }
    }
    if (first < 0) return NAN;
    return (float)(last - first) / (float)ECG_FS * 1000.0f;
}
 
/* ---- rest of beat_features.m + the rule from classify_beats.m, for beat bi (0-based).
 * Beat numbers below are MATLAB's i = bi+1.  */
static void features_of(EcgCore *c, uint32_t bi) {
    EcgBeat *b = beat_at(c, bi);
    b->ratio = NAN;  b->wratio = NAN;
    /* ratio: this interval / median of the (up to 8) intervals before it; needs i >= 4 */
    if (bi >= 3) {
        int m = (bi - 1 < 8) ? (int)(bi - 1) : 8;
        float prev[8];
        for (int j = 0; j < m; j++)                          /* intervals ending at beats bi-1, bi-2, ... */
            prev[j] = (float)(beat_at(c, bi - 1 - j)->rpk - beat_at(c, bi - 2 - j)->rpk) / (float)ECG_FS;
        b->ratio = b->rr / median_n(prev, m);
    }
    /* wratio: width / lower quartile of the previous (up to 12) widths; needs i >= 6 */
    if (bi >= 5) {
        float past[12]; int np = 0;
        uint32_t lo = (bi >= 12) ? bi - 12 : 0;
        for (uint32_t k = lo; k < bi; k++) {
            float wv = beat_at(c, k)->width;
            if (!isnan(wv)) past[np++] = wv;
        }
        if (np >= 4) {
            for (int i = 1; i < np; i++) {                   /* ascending insertion sort */
                float v = past[i]; int j = i - 1;
                while (j >= 0 && past[j] > v) { past[j + 1] = past[j]; j--; }
                past[j + 1] = v;
            }
            int q = (int)ceilf(0.25f * (float)np);           /* 1-based index */
            b->wratio = b->width / past[q - 1];
        }
    }
}
 
/* Rule C: wide relative to this patient's own beats AND (early OR followed by a long pause). */
static void shape_and_pvc(EcgCore *c, uint32_t bi) {
    EcgBeat *b = beat_at(c, bi);
    float next_ratio = (bi + 1 < c->nbeats) ? beat_at(c, bi + 1)->ratio : NAN;
    bool ok = !isnan(b->ratio) && !isnan(b->wratio);
    b->pvc = (ok && b->wratio > 1.4f && (b->ratio < 0.85f || next_ratio > 1.15f)
              && b->width >= ECG_PVC_MIN_WIDTH_MS) ? 1 : 0;
}
 
static void finalize_beat(EcgCore *c, uint32_t bi) {
    EcgBeat *b = beat_at(c, bi);
    shape_and_pvc(c, bi);
    uint8_t t = 1;
    if (b->pvc)        t = 2;
    if (b->rate == 1)  t = 3;
    if (b->rate == 2)  t = 4;
    if (b->rate == 3)  t = 5;
    if (b->rate == 255) t = 0;
    b->trig = t;
 
    uint8_t st = t;                               /* hold: max trig over the last 5 s, this beat included */
    for (int64_t j = (int64_t)bi - 1; j >= 0 && (int64_t)(bi - j) < ECG_BEATS; j--) {
        const EcgBeat *o = beat_at(c, (uint32_t)j);
        if ((int64_t)o->rpk < (int64_t)b->rpk - HOLD) break;
        if (o->trig > st) st = o->trig;
    }
    EcgEvent *ev = &c->evq[c->ev_w % ECG_EVQ];
    if (c->ev_w - c->ev_r >= ECG_EVQ) { c->ev_dropped++; c->ev_r++; }
    ev->rpk = b->rpk;  ev->state = st;  ev->pvc = b->pvc;  ev->bpm = b->bpm;  ev->emitted_at = c->n;
    c->ev_w++;
    c->cur_state = st;
}
 
static void accept_beat(EcgCore *c, const EcgPeak *p, float width) {
    uint32_t bi = c->nbeats;
    EcgBeat *b = beat_at(c, bi);
    memset(b, 0, sizeof(*b));
    b->rpk = (uint32_t)p->rpk;
    b->width = width;
    b->rate = 255;
    if (bi > 0) b->rr = (float)(b->rpk - beat_at(c, bi - 1)->rpk) / (float)ECG_FS;
    c->nbeats++;
    c->last_accept_n = c->n;
 
    if (c->nbeats >= 9) {                         /* median of the last 8 intervals ending at this beat */
        float rr8[8];
        for (int j = 0; j < 8; j++)
            rr8[j] = (float)(beat_at(c, bi - j)->rpk - beat_at(c, bi - j - 1)->rpk) / (float)ECG_FS;
        float bpm = 60.0f / median_n(rr8, 8);
        b->bpm = bpm;
        b->rate = 0;
        if (bpm < 60.0f)  b->rate = 1;
        if (bpm > 100.0f) b->rate = 2;
        if (bpm > 150.0f) b->rate = 3;
    }
    features_of(c, bi);
    if (bi >= 1) finalize_beat(c, bi - 1);        /* beat bi-1 needs beat bi for its "next interval" */
}
 
/* ------------------------------------------------------------------ detect_qrs threshold loop */
static void process_peak(EcgCore *c, int32_t rpk, float height, float width) {
    float thr = c->NPKI + c->frac * (c->SPKI - c->NPKI);
    if (height > thr) {
        EcgPeak p; p.rpk = rpk; p.height = height;
        c->SPKI = 0.125f * height + 0.875f * c->SPKI;
        accept_beat(c, &p, width);
    } else {
        c->NPKI = 0.125f * height + 0.875f * c->NPKI;
    }
}
 
static void on_decided(EcgCore *c, const EcgPeak *p) {
    if (!p->keep) return;
    if (p->loc + 1 <= LEARN_LO) return;           /* detect_qrs drops the filter start-up wobble */
    float width = beat_width_ms(c, p->rpk);
    if (!c->learned) {
        if (c->ncbuf < ECG_CAND) {
            EcgCand *k = &c->cbuf[c->ncbuf++];
            k->loc = p->loc; k->height = p->height; k->rpk = p->rpk; k->width = width;
        }
    } else {
        process_peak(c, p->rpk, p->height, width);
    }
}
 
static void try_finish_learning(EcgCore *c) {
    if (c->learned || (int32_t)c->n < LEARN_HI - 1 + RIPE) return;   /* every hump before 6 s must be final */
    float mx = -1.0f;
    for (int i = 0; i < c->ncbuf; i++)
        if (c->cbuf[i].loc + 1 < LEARN_HI && c->cbuf[i].height > mx) mx = c->cbuf[i].height;
    if (mx < 0.0f) return;                        /* nothing found yet: keep waiting */
    c->SPKI = 0.5f * mx;
    c->NPKI = 0.1f * c->SPKI;
    c->learned = true;
    c->last_accept_n = c->n;
    for (int i = 0; i < c->ncbuf; i++)
        process_peak(c, c->cbuf[i].rpk, c->cbuf[i].height, c->cbuf[i].width);
    c->ncbuf = 0;
}
 
/* findpeaks 'MinPeakDistance': tallest first, delete everything within MINDIST of a kept peak. */
static void decide_ripe(EcgCore *c) {
    int cnt = c->pk_cnt, first = -1;
    for (int i = 0; i < cnt; i++) if (!pk_at(c, i)->decided) { first = i; break; }
    if (first < 0) return;
    if (pk_at(c, first)->loc + RIPE > (int32_t)c->n) return;
 
    uint8_t order[ECG_PK], del[ECG_PK];
    for (int i = 0; i < cnt; i++) {
        const EcgPeak *p = pk_at(c, i);
        del[i] = (p->decided && !p->keep);
        int j = i - 1;                                   /* stable insertion sort, tallest first */
        while (j >= 0 && pk_at(c, order[j])->height < p->height) { order[j + 1] = order[j]; j--; }
        order[j + 1] = (uint8_t)i;
    }
    for (int k = 0; k < cnt; k++) {
        int o = order[k];
        if (del[o]) continue;
        int32_t lo = pk_at(c, o)->loc;
        for (int q = 0; q < cnt; q++) {
            if (q == o || pk_at(c, q)->decided) continue;
            int32_t d = pk_at(c, q)->loc - lo;
            if (d < 0) d = -d;
            if (d <= MINDIST) del[q] = 1;
        }
    }
    for (int i = 0; i < cnt; i++) {
        EcgPeak *p = pk_at(c, i);
        if (!p->decided && p->loc + RIPE <= (int32_t)c->n) {
            p->decided = 1;
            p->keep = !del[i];
            on_decided(c, p);
        }
    }
    /* forget decided humps that can no longer influence new ones */
    while (c->pk_cnt > 0) {
        const EcgPeak *p = pk_at(c, 0);
        if (p->decided && p->loc + 3 * MINDIST < (int32_t)c->n) { c->pk_head = (c->pk_head + 1) % ECG_PK; c->pk_cnt--; }
        else break;
    }
}
 
static void pk_push(EcgCore *c, int32_t loc, float h, int32_t rpk) {
    if (c->pk_cnt == ECG_PK) {                    /* full: lose the oldest */
        if (!pk_at(c, 0)->decided) c->pk_forced++;
        c->pk_head = (c->pk_head + 1) % ECG_PK; c->pk_cnt--; c->pk_lost++;
    }
    EcgPeak *p = &c->pk[(c->pk_head + c->pk_cnt) % ECG_PK];
    p->loc = loc; p->height = h; p->rpk = rpk; p->decided = 0; p->keep = 0;
    c->pk_cnt++;
    if (c->pk_cnt > c->pk_peak) c->pk_peak = c->pk_cnt;
}
 
/* ------------------------------------------------------------------ public */
void Ecg_Push(EcgCore *c, float mv) {
    if (!c->initialized) return;
    uint32_t n = c->n;
 
    float y = apply_biquad(c, mv);
    c->ring[n % ECG_RING] = y;
    float slope = (n == 0) ? 0.0f : (y - c->last_y);   /* [0; diff(ecgf)] */
    c->prev_y = c->last_y;
    c->last_y = y;
 
    c->sq[n % ECG_INTEG_N] = slope * slope;
    float sum = 0.0f;
    for (int i = 0; i < ECG_INTEG_N; i++) sum += c->sq[i];
    float integ = sum / (float)((n + 1 < ECG_INTEG_N) ? (n + 1) : ECG_INTEG_N);   /* movmean, shrinking at the start */
 
    if (n >= 2 && c->i1 > c->i0 && c->i1 >= integ) {   /* hump at n-1 */
        int32_t k = (int32_t)n - 1;
        int32_t a = k - (ECG_INTEG_N - 1); if (a < 0) a = 0;
        int32_t best = a; float bv = -1.0f;
        for (int32_t i = a; i <= k; i++) {
            float v = fabsf(c->ring[(uint32_t)i % ECG_RING]);
            if (v > bv) { bv = v; best = i; }
        }
        pk_push(c, k, c->i1, best);
    }
    c->i0 = c->i1;
    c->i1 = integ;
 
    decide_ripe(c);
    try_finish_learning(c);
 
#if ECG_RECOVER_SAMPLES > 0
    if (c->learned && (n - c->last_accept_n) > ECG_RECOVER_SAMPLES && (n - c->last_recover_n) > ECG_RECOVER_SAMPLES) {
        c->SPKI = c->NPKI + 0.5f * (c->SPKI - c->NPKI);
        c->last_recover_n = n;
    }
#endif
    c->n++;
}
 
bool Ecg_PopEvent(EcgCore *c, EcgEvent *ev) {
    if (c->ev_r == c->ev_w) return false;
    *ev = c->evq[c->ev_r % ECG_EVQ];
    c->ev_r++;
    return true;
}
 
float    Ecg_LastFiltered(const EcgCore *c) { return c->last_y; }
EcgState Ecg_CurrentState(const EcgCore *c) { return (EcgState)c->cur_state; }
uint32_t Ecg_NumBeats(const EcgCore *c)     { return c->nbeats; }
 
bool Ecg_LastBeat(const EcgCore *c, EcgBeat *out) {
    if (c->nbeats == 0) return false;
    *out = c->beats[(c->nbeats - 1) % ECG_BEATS];
    return true;
}
 
uint32_t Ecg_SamplesSinceBeat(const EcgCore *c) {
    if (c->nbeats == 0) return 0;
    return c->n - c->beats[(c->nbeats - 1) % ECG_BEATS].rpk;
}
 
/* display-only rate: median of up to the last 8 intervals, from the 3rd beat on */
float Ecg_LiveBpm(const EcgCore *c) {
    if (c->nbeats < 3) return 0.0f;
    int m = (c->nbeats - 1 < 8) ? (int)(c->nbeats - 1) : 8;
    float rr[8];
    for (int j = 0; j < m; j++) {
        uint32_t b = c->nbeats - 1 - j;
        rr[j] = (float)(c->beats[b % ECG_BEATS].rpk - c->beats[(b - 1) % ECG_BEATS].rpk) / (float)ECG_FS;
    }
    return 60.0f / median_n(rr, m);
}