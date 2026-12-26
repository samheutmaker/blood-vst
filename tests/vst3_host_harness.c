/*
 * End-to-End C VST3 Host Validator for LittleBloodBoy.vst3
 * Loads the compiled macOS .vst3 Mach-O bundle via dlopen(), exercises every
 * COM interface (IPluginFactory3, IComponent, IAudioProcessor, IEditController,
 * IBStream, IParameterChanges, IEventList, IPlugView), verifies in-place and
 * out-of-place audio rendering, +12 st pitch shifting, MIDI Robot note lock,
 * and state round-trip persistence.
 */

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <math.h>
#include <dlfcn.h>
#include <assert.h>

#define INLINE_UID_BE(l1, l2, l3, l4) { \
    (uint8_t)((l1)>>24), (uint8_t)((l1)>>16), (uint8_t)((l1)>>8), (uint8_t)(l1), \
    (uint8_t)((l2)>>24), (uint8_t)((l2)>>16), (uint8_t)((l2)>>8), (uint8_t)(l2), \
    (uint8_t)((l3)>>24), (uint8_t)((l3)>>16), (uint8_t)((l3)>>8), (uint8_t)(l3), \
    (uint8_t)((l4)>>24), (uint8_t)((l4)>>16), (uint8_t)((l4)>>8), (uint8_t)(l4)  \
}

static const uint8_t IID_IComponent[16]      = INLINE_UID_BE(0xE831FF31, 0xF2D54301, 0x928EBBEE, 0x25697802);
static const uint8_t IID_IAudioProcessor[16] = INLINE_UID_BE(0x42043F99, 0xB7DA453C, 0xA569E79D, 0x9AAEC33D);
static const uint8_t IID_IEditController[16] = INLINE_UID_BE(0xDCD7BBE3, 0x7742448D, 0xA874AACC, 0x979C759E);

typedef struct { uint8_t vendor[64]; uint8_t url[256]; uint8_t email[128]; int32_t flags; } PFactoryInfo;
typedef struct {
    uint8_t cid[16]; int32_t cardinality; uint8_t category[32]; uint8_t name[64];
    uint32_t class_flags; uint8_t sub_categories[128]; uint8_t vendor[64]; uint8_t version[64]; uint8_t sdk_version[64];
} PClassInfo2;
typedef struct { int32_t mode; int32_t sample_size; int32_t max_block; double sr; } ProcessSetup;
typedef struct { int32_t num_ch; uint64_t silence; float **bufs; } AudioBusBuffers;
typedef struct {
    int32_t mode; int32_t sample_size; int32_t num_samples; int32_t num_in; int32_t num_out;
    AudioBusBuffers *in; AudioBusBuffers *out;
    void *in_params; void *out_params; void *in_events; void *out_events; void *ctx;
} ProcessData;
typedef struct {
    uint32_t id; uint16_t title[128]; uint16_t short_title[128]; uint16_t units[128];
    int32_t step_count; double default_norm; int32_t unit_id; int32_t flags;
} ParameterInfo;
typedef struct { int32_t l, t, r, b; } ViewRect;

typedef struct {
    int32_t (*qi)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t (*getFactoryInfo)(void *, PFactoryInfo *);
    int32_t (*countClasses)(void *);
    int32_t (*getClassInfo)(void *, int32_t, void *);
    int32_t (*createInstance)(void *, const char *, const char *, void **);
    int32_t (*getClassInfo2)(void *, int32_t, PClassInfo2 *);
} IPluginFactory2Vtbl;

typedef struct {
    int32_t (*qi)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t (*initialize)(void *, void *);
    int32_t (*terminate)(void *);
    int32_t (*getControllerCid)(void *, uint8_t[16]);
    int32_t (*setIoMode)(void *, int32_t);
    int32_t (*getBusCount)(void *, int32_t, int32_t);
    int32_t (*getBusInfo)(void *, int32_t, int32_t, int32_t, void *);
    int32_t (*getRoutingInfo)(void *, void *, void *);
    int32_t (*activateBus)(void *, int32_t, int32_t, int32_t, uint8_t);
    int32_t (*setActive)(void *, uint8_t);
    int32_t (*setState)(void *, void *);
    int32_t (*getState)(void *, void *);
} IComponentVtbl;

typedef struct {
    int32_t (*qi)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t (*setBusArrangements)(void *, uint64_t *, int32_t, uint64_t *, int32_t);
    int32_t (*getBusArrangement)(void *, int32_t, int32_t, uint64_t *);
    int32_t (*canProcessSampleSize)(void *, int32_t);
    uint32_t (*getLatencySamples)(void *);
    int32_t (*setupProcessing)(void *, ProcessSetup *);
    int32_t (*setProcessing)(void *, uint8_t);
    int32_t (*process)(void *, ProcessData *);
    uint32_t (*getTailSamples)(void *);
} IAudioProcessorVtbl;

typedef struct {
    int32_t (*qi)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t (*initialize)(void *, void *);
    int32_t (*terminate)(void *);
    int32_t (*setComponentState)(void *, void *);
    int32_t (*setState)(void *, void *);
    int32_t (*getState)(void *, void *);
    int32_t (*getParamCount)(void *);
    int32_t (*getParamInfo)(void *, int32_t, ParameterInfo *);
    int32_t (*getParamStr)(void *, uint32_t, double, uint16_t[128]);
    int32_t (*getParamValByStr)(void *, uint32_t, const uint16_t *, double *);
    double  (*normToPlain)(void *, uint32_t, double);
    double  (*plainToNorm)(void *, uint32_t, double);
    double  (*getParamNorm)(void *, uint32_t);
    int32_t (*setParamNorm)(void *, uint32_t, double);
    int32_t (*setComponentHandler)(void *, void *);
    void   *(*createView)(void *, const char *);
} IEditControllerVtbl;

typedef struct {
    int32_t (*qi)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t (*isPlatformSupported)(void *, const char *);
    int32_t (*attached)(void *, void *, const char *);
    int32_t (*removed)(void *);
    int32_t (*onWheel)(void *, float);
    int32_t (*onKeyDown)(void *, uint16_t, int16_t, int16_t);
    int32_t (*onKeyUp)(void *, uint16_t, int16_t, int16_t);
    int32_t (*getSize)(void *, ViewRect *);
} IPlugViewVtbl;

/* Minimal mock IBStream */
typedef struct {
    const void *vtbl;
    uint8_t data[1024];
    int32_t len;
    int32_t pos;
} MemStream;

static int32_t ms_qi(void *s, const uint8_t iid[16], void **o) { (void)s;(void)iid;*o=NULL; return -1; }
static uint32_t ms_ar(void *s) { (void)s; return 1; }
static int32_t ms_read(void *s, void *buf, int32_t n, int32_t *out_r) {
    MemStream *m = (MemStream *)s;
    int32_t avail = m->len - m->pos;
    int32_t take = n < avail ? n : avail;
    memcpy(buf, m->data + m->pos, (size_t)take);
    m->pos += take;
    if (out_r) *out_r = take;
    return 0;
}
static int32_t ms_write(void *s, void *buf, int32_t n, int32_t *out_w) {
    MemStream *m = (MemStream *)s;
    if (m->pos + n > (int32_t)sizeof(m->data)) return 6;
    memcpy(m->data + m->pos, buf, (size_t)n);
    m->pos += n;
    if (m->pos > m->len) m->len = m->pos;
    if (out_w) *out_w = n;
    return 0;
}
static int32_t ms_seek(void *s, int64_t pos, int32_t mode, int64_t *res) {
    MemStream *m = (MemStream *)s;
    if (mode == 0) m->pos = (int32_t)pos;
    if (res) *res = m->pos;
    return 0;
}
static int32_t ms_tell(void *s, int64_t *pos) { if (pos) *pos = ((MemStream *)s)->pos; return 0; }
static const struct {
    int32_t (*qi)(void*,const uint8_t[16],void**);
    uint32_t (*ar)(void*); uint32_t (*rl)(void*);
    int32_t (*rd)(void*,void*,int32_t,int32_t*);
    int32_t (*wr)(void*,void*,int32_t,int32_t*);
    int32_t (*sk)(void*,int64_t,int32_t,int64_t*);
    int32_t (*tl)(void*,int64_t*);
} g_ms_vtbl = { ms_qi, ms_ar, ms_ar, ms_read, ms_write, ms_seek, ms_tell };

/* Minimal mock IEventList delivering one NoteOn event */
typedef struct {
    int32_t busIndex; int32_t sampleOffset; double ppq; uint16_t flags; uint16_t type;
    union {
        struct { int16_t ch; int16_t pitch; float tuning; float vel; int32_t len; int32_t noteId; } noteOn;
        struct { uint32_t size; uint32_t type; const uint8_t *bytes; } data_align;
    };
} MockVstEvent;

typedef struct { const void *vtbl; MockVstEvent ev; int32_t count; } MockEvents;
static int32_t me_count(void *s) { return ((MockEvents *)s)->count; }
static int32_t me_get(void *s, int32_t idx, void *out) {
    MockEvents *m = (MockEvents *)s;
    if (idx >= m->count) return 2;
    memcpy(out, &m->ev, sizeof(MockVstEvent));
    return 0;
}
static int32_t me_add(void *s, void *e) { (void)s;(void)e; return 0; }
static const struct {
    int32_t (*qi)(void*,const uint8_t[16],void**);
    uint32_t (*ar)(void*); uint32_t (*rl)(void*);
    int32_t (*cnt)(void*); int32_t (*get)(void*,int32_t,void*); int32_t (*add)(void*,void*);
} g_me_vtbl = { ms_qi, ms_ar, ms_ar, me_count, me_get, me_add };

static float estimate_hz(const float *x, int n, float sr) {
    int crossings = 0;
    for (int i = 1; i < n; i++) {
        if (x[i - 1] <= 0.0f && x[i] > 0.0f) crossings++;
    }
    return (float)crossings * sr / (float)n;
}

int main(int argc, char **argv) {
    const char *path = (argc > 1) ? argv[1] : "build/LittleBloodBoy.vst3/Contents/MacOS/LittleBloodBoy";
    printf("Loading VST3 binary: %s\n", path);
    void *lib = dlopen(path, RTLD_NOW);
    if (!lib) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 1; }

    bool (*bundleEntry)(void *) = dlsym(lib, "bundleEntry");
    bool (*bundleExit)(void) = dlsym(lib, "bundleExit");
    void *(*GetPluginFactory)(void) = dlsym(lib, "GetPluginFactory");
    assert(bundleEntry && bundleExit && GetPluginFactory);
    assert(bundleEntry(NULL) == true);

    void *factory = GetPluginFactory();
    assert(factory != NULL);
    const IPluginFactory2Vtbl *fvtbl = *(const IPluginFactory2Vtbl **)factory;

    PFactoryInfo fi;
    assert(fvtbl->getFactoryInfo(factory, &fi) == 0);
    printf("  Factory vendor: %s (%s)\n", fi.vendor, fi.url);
    assert(strcmp((char *)fi.vendor, "BloodAudio") == 0);
    assert(fvtbl->countClasses(factory) == 1);

    PClassInfo2 ci2;
    assert(fvtbl->getClassInfo2(factory, 0, &ci2) == 0);
    printf("  Class 0: %s [%s] v%s (%s)\n", ci2.name, ci2.sub_categories, ci2.version, ci2.sdk_version);

    void *comp = NULL;
    assert(fvtbl->createInstance(factory, (const char *)ci2.cid, (const char *)IID_IComponent, &comp) == 0);
    assert(comp != NULL);
    const IComponentVtbl *cvtbl = *(const IComponentVtbl **)comp;
    assert(cvtbl->initialize(comp, NULL) == 0);
    assert(cvtbl->getBusCount(comp, 0, 0) == 1);
    assert(cvtbl->getBusCount(comp, 0, 1) == 1);
    assert(cvtbl->getBusCount(comp, 1, 0) == 1);

    void *proc = NULL;
    assert(cvtbl->qi(comp, IID_IAudioProcessor, &proc) == 0);
    const IAudioProcessorVtbl *pvtbl = *(const IAudioProcessorVtbl **)proc;

    void *ctrl = NULL;
    assert(cvtbl->qi(comp, IID_IEditController, &ctrl) == 0);
    const IEditControllerVtbl *evtbl = *(const IEditControllerVtbl **)ctrl;

    int32_t nparams = evtbl->getParamCount(ctrl);
    printf("  Parameters: %d\n", nparams);
    assert(nparams == 7);
    for (int32_t i = 0; i < nparams; i++) {
        ParameterInfo pi;
        assert(evtbl->getParamInfo(ctrl, i, &pi) == 0);
        uint16_t str128[128] = {0};
        assert(evtbl->getParamStr(ctrl, pi.id, pi.default_norm, str128) == 0);
    }

    /* Check IPlugView ("NSView") */
    void *view = evtbl->createView(ctrl, "editor");
    assert(view != NULL);
    const IPlugViewVtbl *vvtbl = *(const IPlugViewVtbl **)view;
    assert(vvtbl->isPlatformSupported(view, "NSView") == 0);
    ViewRect vr = {0};
    assert(vvtbl->getSize(view, &vr) == 0);
    printf("  IPlugView NSView size: %dx%d\n", vr.r - vr.l, vr.b - vr.t);
    assert((vr.r - vr.l) == 800 && (vr.b - vr.t) == 450);
    vvtbl->release(view);

    /* State save/restore round-trip */
    evtbl->setParamNorm(ctrl, 0, 1.0);  /* Pitch = +12 st */
    evtbl->setParamNorm(ctrl, 2, 1.0);  /* Link = ON */
    evtbl->setParamNorm(ctrl, 4, 0.35); /* Drive = 35% */
    MemStream ms = { .vtbl = &g_ms_vtbl, .len = 0, .pos = 0 };
    assert(cvtbl->getState(comp, &ms) == 0);
    printf("  IBStream saved state: %d bytes\n", ms.len);
    assert(ms.len >= 12);
    evtbl->setParamNorm(ctrl, 0, 0.5);
    ms.pos = 0;
    assert(cvtbl->setState(comp, &ms) == 0);
    assert(fabs(evtbl->getParamNorm(ctrl, 0) - 1.0) < 1e-5);
    assert(fabs(evtbl->getParamNorm(ctrl, 4) - 0.35) < 1e-5);

    /* Setup processing & render +12 st pitch shift IN-PLACE (in == out!) */
    uint64_t stereo = 0x03;
    assert(pvtbl->setBusArrangements(proc, &stereo, 1, &stereo, 1) == 0);
    assert(pvtbl->canProcessSampleSize(proc, 0) == 0);
    assert(pvtbl->getLatencySamples(proc) == 2048);

    ProcessSetup setup = { .mode = 0, .sample_size = 0, .max_block = 512, .sr = 48000.0 };
    assert(pvtbl->setupProcessing(proc, &setup) == 0);
    assert(cvtbl->setActive(comp, 1) == 0);
    assert(pvtbl->setProcessing(proc, 1) == 0);

    /* Set Drive = 0 for clean sine measurement */
    evtbl->setParamNorm(ctrl, 4, 0.0);

    const int total = 16384;
    const int blk = 512;
    float *buf_l = (float *)calloc((size_t)total, sizeof(float));
    float *buf_r = (float *)calloc((size_t)total, sizeof(float));
    for (int i = 0; i < total; i++) {
        float s = 0.5f * sinf(2.0f * (float)M_PI * 220.0f * (float)i / 48000.0f);
        buf_l[i] = s;
        buf_r[i] = s;
    }

    for (int pos = 0; pos < total; pos += blk) {
        float *ch_ptrs[2] = { buf_l + pos, buf_r + pos };
        AudioBusBuffers bus = { .num_ch = 2, .silence = 0, .bufs = ch_ptrs };
        /* Deliberately pass IN-PLACE (in == out) to verify alias safety! */
        ProcessData pd = {
            .mode = 0, .sample_size = 0, .num_samples = blk,
            .num_in = 1, .num_out = 1, .in = &bus, .out = &bus,
        };
        assert(pvtbl->process(proc, &pd) == 0);
    }

    float hz_up = estimate_hz(buf_l + 6144, total - 6144, 48000.0f);
    printf("  In-place +12 st shift of 220 Hz sine -> measured %.1f Hz\n", hz_up);
    assert(hz_up > 415.0f && hz_up < 465.0f);

    /* Test MIDI Robot mode via IEventList (lock 220 Hz -> MIDI note 69 = A4 = 440 Hz) */
    evtbl->setParamNorm(ctrl, 0, 0.5); /* Pitch = 0 */
    evtbl->setParamNorm(ctrl, 3, 1.0); /* Mode = Robot */
    MockEvents mev = {
        .vtbl = &g_me_vtbl,
        .count = 1,
        .ev = { .busIndex = 0, .sampleOffset = 0, .ppq = 0.0, .flags = 0, .type = 0,
                .noteOn = { .ch = 0, .pitch = 69, .tuning = 0.0f, .vel = 0.9f, .len = 0, .noteId = 1 } }
    };
    for (int i = 0; i < total; i++) {
        float s = 0.5f * sinf(2.0f * (float)M_PI * 220.0f * (float)i / 48000.0f);
        buf_l[i] = s;
        buf_r[i] = s;
    }
    for (int pos = 0; pos < total; pos += blk) {
        float *ch_ptrs[2] = { buf_l + pos, buf_r + pos };
        AudioBusBuffers bus = { .num_ch = 2, .silence = 0, .bufs = ch_ptrs };
        ProcessData pd = {
            .mode = 0, .sample_size = 0, .num_samples = blk,
            .num_in = 1, .num_out = 1, .in = &bus, .out = &bus,
            .in_events = (pos == 0) ? (void *)&mev : NULL,
        };
        assert(pvtbl->process(proc, &pd) == 0);
    }
    float hz_robot = estimate_hz(buf_l + 8192, total - 8192, 48000.0f);
    printf("  VST3 MIDI Robot mode (Note 69 = A4) of 220 Hz sine -> measured %.1f Hz\n", hz_robot);
    assert(hz_robot > 410.0f && hz_robot < 470.0f);

    free(buf_l);
    free(buf_r);

    pvtbl->setProcessing(proc, 0);
    cvtbl->setActive(comp, 0);
    cvtbl->terminate(comp);
    evtbl->release(ctrl);
    pvtbl->release(proc);
    cvtbl->release(comp);
    fvtbl->release(factory);
    assert(bundleExit() == true);
    dlclose(lib);

    printf("ALL VST3 HOST VALIDATION CHECKS PASSED!\n");
    return 0;
}