/*
 * Steinberg VST3 macOS Bundle Entry & COM Vtables for LittleBloodBoy
 *
 * Thin C COM vtable wrapper (~95% of logic & 100% of DSP live in Blood `libalterboy_plugin.a`).
 * Implements SingleComponentEffect:
 *   - IPluginFactory / IPluginFactory2 / IPluginFactory3
 *   - FUnknown / IPluginBase / IComponent / IAudioProcessor / IProcessContextRequirements / IEditController
 *   - IPlugView ("NSView") mounting shared vintage Cocoa faceplate (ui_cocoa.m)
 *   - Full macOS arm64 COM_COMPATIBLE=0 ABI (big-endian TUIDs, non-HRESULT tresult)
 */

#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>
#include <stddef.h>

#include "lbb_blood.h"
#include "lbb_ui.h"

/* Host COM trampolines compiled inside vst3_sys */
extern uint32_t vst3_host_unknown_add_ref(void *obj);
extern uint32_t vst3_host_unknown_release(void *obj);
extern int32_t  vst3_host_bstream_read(void *stream, uint8_t *buffer, int32_t num_bytes, int32_t *out_read);
extern int32_t  vst3_host_bstream_write(void *stream, const uint8_t *buffer, int32_t num_bytes, int32_t *out_written);
extern int32_t  vst3_host_param_changes_count(void *changes);
extern void    *vst3_host_param_changes_data(void *changes, int32_t index);
extern uint32_t vst3_host_param_queue_id(void *queue);
extern int32_t  vst3_host_param_queue_count(void *queue);
extern int32_t  vst3_host_param_queue_point(void *queue, int32_t index, int32_t *out_offset, double *out_value);
extern int32_t  vst3_host_event_list_count(void *list);
extern int32_t  vst3_host_event_list_get_note(void *list, int32_t index, int32_t *out_offset, int32_t *out_ch, int32_t *out_pitch, float *out_vel);
extern int32_t  vst3_host_handler_begin_edit(void *handler, uint32_t id);
extern int32_t  vst3_host_handler_perform_edit(void *handler, uint32_t id, double val);
extern int32_t  vst3_host_handler_end_edit(void *handler, uint32_t id);

/* macOS COM_COMPATIBLE=0 tresult codes */
enum {
    kNoInterface      = -1,
    kResultOk         = 0,
    kResultTrue       = 0,
    kResultFalse      = 1,
    kInvalidArgument  = 2,
    kNotImplemented   = 3,
    kInternalError    = 4,
    kNotInitialized   = 5,
    kOutOfMemory      = 6,
};

#define INLINE_UID_BE(l1, l2, l3, l4) { \
    (uint8_t)((l1)>>24), (uint8_t)((l1)>>16), (uint8_t)((l1)>>8), (uint8_t)(l1), \
    (uint8_t)((l2)>>24), (uint8_t)((l2)>>16), (uint8_t)((l2)>>8), (uint8_t)(l2), \
    (uint8_t)((l3)>>24), (uint8_t)((l3)>>16), (uint8_t)((l3)>>8), (uint8_t)(l3), \
    (uint8_t)((l4)>>24), (uint8_t)((l4)>>16), (uint8_t)((l4)>>8), (uint8_t)(l4)  \
}

static const uint8_t IID_FUnknown[16]        = INLINE_UID_BE(0x00000000, 0x00000000, 0xC0000000, 0x00000046);
static const uint8_t IID_IPluginBase[16]     = INLINE_UID_BE(0x22888DDB, 0x156E45AE, 0x8358B348, 0x08190625);
static const uint8_t IID_IPluginFactory[16]  = INLINE_UID_BE(0x7A4D811C, 0x52114A1F, 0xAED9D2EE, 0x0B43BF9F);
static const uint8_t IID_IPluginFactory2[16] = INLINE_UID_BE(0x0007B650, 0xF24B4C0B, 0xA464EDB9, 0xF00B2ABB);
static const uint8_t IID_IPluginFactory3[16] = INLINE_UID_BE(0x4555A2AB, 0xC1234E57, 0x9B122910, 0x36878931);
static const uint8_t IID_IComponent[16]      = INLINE_UID_BE(0xE831FF31, 0xF2D54301, 0x928EBBEE, 0x25697802);
static const uint8_t IID_IAudioProcessor[16] = INLINE_UID_BE(0x42043F99, 0xB7DA453C, 0xA569E79D, 0x9AAEC33D);
static const uint8_t IID_IEditController[16] = INLINE_UID_BE(0xDCD7BBE3, 0x7742448D, 0xA874AACC, 0x979C759E);
static const uint8_t IID_IPlugView[16]       = INLINE_UID_BE(0x5BC32507, 0xD06049EA, 0xA6151B52, 0x2B755B29);
static const uint8_t CID_LittleBloodBoy[16]  = {
    0x42, 0x4C, 0x44, 0x31, 0x41, 0x4C, 0x54, 0x52,
    0x42, 0x4F, 0x59, 0x31, 0x56, 0x53, 0x54, 0x33
};

static inline bool uid_eq(const uint8_t *a, const uint8_t *b) {
    return a && b && memcmp(a, b, 16) == 0;
}

typedef struct {
    uint8_t cid[16];
    int32_t cardinality;
    uint8_t category[32];
    uint8_t name[64];
} PClassInfoC;

typedef struct {
    uint8_t cid[16];
    int32_t cardinality;
    uint8_t category[32];
    uint16_t name[64];
    uint32_t class_flags;
    uint8_t sub_categories[128];
    uint16_t vendor[64];
    uint16_t version[64];
    uint16_t sdk_version[64];
} PClassInfoWC;

typedef struct {
    int32_t media_type;
    int32_t direction;
    int32_t channel_count;
    uint16_t name[128];
    int32_t bus_type;
    uint32_t flags;
} BusInfoC;

typedef struct {
    int32_t media_type;
    int32_t bus_index;
    int32_t channel;
} RoutingInfoC;

typedef struct {
    int32_t process_mode;
    int32_t symbolic_sample_size;
    int32_t max_samples_per_block;
    double sample_rate;
} ProcessSetupC;

typedef struct {
    int32_t left;
    int32_t top;
    int32_t right;
    int32_t bottom;
} ViewRectC;

static void write_utf16_ascii(uint16_t *dst, size_t cap, const char *src) {
    if (!dst || cap == 0) return;
    size_t i = 0;
    if (src) {
        while (src[i] && i + 1 < cap) {
            dst[i] = (uint16_t)(uint8_t)src[i];
            i++;
        }
    }
    while (i < cap) dst[i++] = 0;
}

/* Forward declarations */
typedef struct LbbVst3Plugin LbbVst3Plugin;
typedef struct LbbVst3View LbbVst3View;

/* ---------------------------------------------------------------------------
 * SingleComponentEffect COM Object
 * --------------------------------------------------------------------------- */

struct LbbVst3Plugin {
    const void *comp_vtbl;   /* offset 0: IComponent / IPluginBase / FUnknown */
    const void *proc_vtbl;   /* offset 8: IAudioProcessor */
    const void *ctrl_vtbl;   /* offset 16: IEditController */

    _Atomic uint32_t ref_count;
    uint64_t blood_handle;
    void *component_handler;

    _Atomic uint32_t param_bits[LBB_NUM_PARAMS]; /* IEEE-754 float bits [0, 1] */

    double sample_rate;
    int32_t max_block_size;
    uint64_t in_arr;
    uint64_t out_arr;
    bool audio_in_active;
    bool audio_out_active;
    bool event_in_active;
    bool active;
    bool processing;

    /* Pre-allocated scratch buffers so in-place DAW buffers never alias Blood @export pointers */
    float *in_copy_l;
    float *in_copy_r;
    uint32_t copy_cap;

    /* Lock-free double-buffered 60 fps DSP telemetry */
    alterboy_plugin_LbbTelemetry tele_buf[2];
    _Atomic uint32_t tele_idx;
};

static inline float plugin_get_param(LbbVst3Plugin *p, uint32_t id) {
    if (!p || id >= LBB_NUM_PARAMS) return 0.0f;
    uint32_t bits = atomic_load_explicit(&p->param_bits[id], memory_order_relaxed);
    float f = 0.0f;
    memcpy(&f, &bits, sizeof(float));
    return f;
}

static inline void plugin_set_param(LbbVst3Plugin *p, uint32_t id, float val) {
    if (!p || id >= LBB_NUM_PARAMS) return;
    if (val < 0.0f) val = 0.0f;
    if (val > 1.0f) val = 1.0f;
    uint32_t bits = 0;
    memcpy(&bits, &val, sizeof(float));
    atomic_store_explicit(&p->param_bits[id], bits, memory_order_relaxed);
}

static inline LbbVst3Plugin *from_comp(void *self) { return (LbbVst3Plugin *)self; }
static inline LbbVst3Plugin *from_proc(void *self) {
    return (LbbVst3Plugin *)((uint8_t *)self - offsetof(LbbVst3Plugin, proc_vtbl));
}
static inline LbbVst3Plugin *from_ctrl(void *self) {
    return (LbbVst3Plugin *)((uint8_t *)self - offsetof(LbbVst3Plugin, ctrl_vtbl));
}

static uint32_t plugin_add_ref(LbbVst3Plugin *p) {
    return atomic_fetch_add_explicit(&p->ref_count, 1, memory_order_relaxed) + 1;
}

static uint32_t plugin_release(LbbVst3Plugin *p) {
    uint32_t prev = atomic_fetch_sub_explicit(&p->ref_count, 1, memory_order_acq_rel);
    if (prev == 1) {
        if (p->component_handler) {
            vst3_host_unknown_release(p->component_handler);
            p->component_handler = NULL;
        }
        if (p->blood_handle) {
            lbb_destroy(p->blood_handle);
            p->blood_handle = 0;
        }
        free(p->in_copy_l);
        free(p->in_copy_r);
        free(p);
        return 0;
    }
    return prev - 1;
}

static int32_t plugin_qi(LbbVst3Plugin *p, const uint8_t iid[16], void **obj) {
    if (!obj || !iid) return kInvalidArgument;
    if (uid_eq(iid, IID_FUnknown) || uid_eq(iid, IID_IPluginBase) || uid_eq(iid, IID_IComponent)) {
        plugin_add_ref(p);
        *obj = &p->comp_vtbl;
        return kResultOk;
    }
    if (uid_eq(iid, IID_IAudioProcessor)) {
        plugin_add_ref(p);
        *obj = &p->proc_vtbl;
        return kResultOk;
    }
    if (uid_eq(iid, IID_IEditController)) {
        plugin_add_ref(p);
        *obj = &p->ctrl_vtbl;
        return kResultOk;
    }
    *obj = NULL;
    return kNoInterface;
}

/* ---------------------------------------------------------------------------
 * IPlugView ("NSView") COM Object
 * --------------------------------------------------------------------------- */

struct LbbVst3View {
    const void *vtbl;
    _Atomic uint32_t ref_count;
    LbbVst3Plugin *plugin;
    void *nsview;
    void *frame;
    ViewRectC rect;
};

static float ui_cb_get_param(void *ctx, uint32_t id) {
    return plugin_get_param((LbbVst3Plugin *)ctx, id);
}

static void ui_cb_begin_edit(void *ctx, uint32_t id) {
    LbbVst3Plugin *p = (LbbVst3Plugin *)ctx;
    if (p && p->component_handler) vst3_host_handler_begin_edit(p->component_handler, id);
}

static void ui_cb_perform_edit(void *ctx, uint32_t id, float norm) {
    LbbVst3Plugin *p = (LbbVst3Plugin *)ctx;
    if (!p) return;
    plugin_set_param(p, id, norm);
    if (p->component_handler) vst3_host_handler_perform_edit(p->component_handler, id, (double)norm);
}

static void ui_cb_end_edit(void *ctx, uint32_t id) {
    LbbVst3Plugin *p = (LbbVst3Plugin *)ctx;
    if (p && p->component_handler) vst3_host_handler_end_edit(p->component_handler, id);
}

static void ui_cb_get_telemetry(void *ctx, LbbTelemetryC *out_tele) {
    LbbVst3Plugin *p = (LbbVst3Plugin *)ctx;
    if (!p || !out_tele) return;
    uint32_t idx = atomic_load_explicit(&p->tele_idx, memory_order_acquire) & 1u;
    memcpy(out_tele, &p->tele_buf[idx], sizeof(LbbTelemetryC));
}

static int32_t view_qi(void *self, const uint8_t iid[16], void **obj) {
    LbbVst3View *v = (LbbVst3View *)self;
    if (!obj || !iid) return kInvalidArgument;
    if (uid_eq(iid, IID_FUnknown) || uid_eq(iid, IID_IPlugView)) {
        atomic_fetch_add_explicit(&v->ref_count, 1, memory_order_relaxed);
        *obj = v;
        return kResultOk;
    }
    *obj = NULL;
    return kNoInterface;
}

static uint32_t view_add_ref(void *self) {
    LbbVst3View *v = (LbbVst3View *)self;
    return atomic_fetch_add_explicit(&v->ref_count, 1, memory_order_relaxed) + 1;
}

static uint32_t view_release(void *self) {
    LbbVst3View *v = (LbbVst3View *)self;
    uint32_t prev = atomic_fetch_sub_explicit(&v->ref_count, 1, memory_order_acq_rel);
    if (prev == 1) {
        if (v->nsview) { lbb_ui_detach_view(v->nsview); v->nsview = NULL; }
        if (v->plugin) { plugin_release(v->plugin); v->plugin = NULL; }
        free(v);
        return 0;
    }
    return prev - 1;
}

static int32_t view_is_platform_supported(void *self, const char *type) {
    (void)self;
    return (type && strcmp(type, "NSView") == 0) ? kResultTrue : kResultFalse;
}

static int32_t view_attached(void *self, void *parent, const char *type) {
    LbbVst3View *v = (LbbVst3View *)self;
    if (!parent || !type || strcmp(type, "NSView") != 0) return kInvalidArgument;
    if (v->nsview) { lbb_ui_detach_view(v->nsview); v->nsview = NULL; }
    LbbUiCallbacks cb = {
        .ctx = v->plugin,
        .get_param_norm = ui_cb_get_param,
        .begin_edit = ui_cb_begin_edit,
        .perform_edit = ui_cb_perform_edit,
        .end_edit = ui_cb_end_edit,
        .get_telemetry = ui_cb_get_telemetry,
    };
    v->nsview = lbb_ui_attach_to_nsview(parent, cb);
    return v->nsview ? kResultOk : kInternalError;
}

static int32_t view_removed(void *self) {
    LbbVst3View *v = (LbbVst3View *)self;
    if (v->nsview) {
        lbb_ui_detach_view(v->nsview);
        v->nsview = NULL;
    }
    return kResultOk;
}

static int32_t view_on_wheel(void *self, float dist) { (void)self; (void)dist; return kResultFalse; }
static int32_t view_on_key_down(void *self, uint16_t k, int16_t kc, int16_t m) { (void)self;(void)k;(void)kc;(void)m; return kResultFalse; }
static int32_t view_on_key_up(void *self, uint16_t k, int16_t kc, int16_t m) { (void)self;(void)k;(void)kc;(void)m; return kResultFalse; }

static int32_t view_get_size(void *self, ViewRectC *size) {
    LbbVst3View *v = (LbbVst3View *)self;
    if (!size) return kInvalidArgument;
    *size = v->rect;
    return kResultOk;
}

static int32_t view_on_size(void *self, ViewRectC *new_size) {
    LbbVst3View *v = (LbbVst3View *)self;
    if (!new_size) return kInvalidArgument;
    v->rect = *new_size;
    if (v->nsview) {
        lbb_ui_resize_view(v->nsview, new_size->right - new_size->left, new_size->bottom - new_size->top);
    }
    return kResultOk;
}

static int32_t view_on_focus(void *self, uint8_t state) { (void)self; (void)state; return kResultOk; }
static int32_t view_set_frame(void *self, void *frame) { ((LbbVst3View *)self)->frame = frame; return kResultOk; }
static int32_t view_can_resize(void *self) { (void)self; return kResultFalse; }
static int32_t view_check_size_constraint(void *self, ViewRectC *rect) {
    (void)self;
    if (!rect) return kInvalidArgument;
    rect->right = rect->left + LBB_UI_WIDTH;
    rect->bottom = rect->top + LBB_UI_HEIGHT;
    return kResultOk;
}

typedef struct {
    int32_t  (*queryInterface)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t  (*isPlatformTypeSupported)(void *, const char *);
    int32_t  (*attached)(void *, void *, const char *);
    int32_t  (*removed)(void *);
    int32_t  (*onWheel)(void *, float);
    int32_t  (*onKeyDown)(void *, uint16_t, int16_t, int16_t);
    int32_t  (*onKeyUp)(void *, uint16_t, int16_t, int16_t);
    int32_t  (*getSize)(void *, ViewRectC *);
    int32_t  (*onSize)(void *, ViewRectC *);
    int32_t  (*onFocus)(void *, uint8_t);
    int32_t  (*setFrame)(void *, void *);
    int32_t  (*canResize)(void *);
    int32_t  (*checkSizeConstraint)(void *, ViewRectC *);
} IPlugViewVtbl;

static const IPlugViewVtbl g_view_vtbl = {
    view_qi, view_add_ref, view_release,
    view_is_platform_supported, view_attached, view_removed,
    view_on_wheel, view_on_key_down, view_on_key_up,
    view_get_size, view_on_size, view_on_focus,
    view_set_frame, view_can_resize, view_check_size_constraint,
};

/* ---------------------------------------------------------------------------
 * IComponent Vtable Implementation
 * --------------------------------------------------------------------------- */

static int32_t  comp_qi(void *s, const uint8_t iid[16], void **o) { return plugin_qi(from_comp(s), iid, o); }
static uint32_t comp_add_ref(void *s) { return plugin_add_ref(from_comp(s)); }
static uint32_t comp_release(void *s) { return plugin_release(from_comp(s)); }

static int32_t comp_initialize(void *s, void *ctx) {
    (void)ctx;
    LbbVst3Plugin *p = from_comp(s);
    if (!p->blood_handle) {
        p->blood_handle = lbb_create(p->sample_rate);
    }
    return p->blood_handle ? kResultOk : kOutOfMemory;
}

static int32_t comp_terminate(void *s) {
    LbbVst3Plugin *p = from_comp(s);
    if (p->component_handler) {
        vst3_host_unknown_release(p->component_handler);
        p->component_handler = NULL;
    }
    return kResultOk;
}

static int32_t comp_get_controller_cid(void *s, uint8_t cid[16]) {
    (void)s;
    if (!cid) return kInvalidArgument;
    memcpy(cid, CID_LittleBloodBoy, 16);
    return kResultOk;
}

static int32_t comp_set_io_mode(void *s, int32_t mode) { (void)s; (void)mode; return kResultOk; }

static int32_t comp_get_bus_count(void *s, int32_t media_type, int32_t dir) {
    (void)s;
    if (media_type == 0) return 1;              /* 1 Audio Input, 1 Audio Output */
    if (media_type == 1 && dir == 0) return 1;  /* 1 MIDI Event Input */
    return 0;
}

static int32_t comp_get_bus_info(void *s, int32_t media_type, int32_t dir, int32_t idx, BusInfoC *info) {
    LbbVst3Plugin *p = from_comp(s);
    if (!info || idx != 0) return kInvalidArgument;
    memset(info, 0, sizeof(*info));
    if (media_type == 0) {
        info->media_type = 0;
        info->direction = dir;
        uint64_t arr = (dir == 0) ? p->in_arr : p->out_arr;
        info->channel_count = (arr == (1ULL << 19)) ? 1 : 2;
        write_utf16_ascii(info->name, 128, dir == 0 ? "Audio Input" : "Audio Output");
        info->bus_type = 0;
        info->flags = 1; /* kDefaultActive */
        return kResultOk;
    }
    if (media_type == 1 && dir == 0) {
        info->media_type = 1;
        info->direction = 0;
        info->channel_count = 16;
        write_utf16_ascii(info->name, 128, "MIDI In");
        info->bus_type = 0;
        info->flags = 1;
        return kResultOk;
    }
    return kInvalidArgument;
}

static int32_t comp_get_routing_info(void *s, RoutingInfoC *in_info, RoutingInfoC *out_info) {
    (void)s;
    if (!in_info || !out_info) return kInvalidArgument;
    *out_info = *in_info;
    return kResultOk;
}

static int32_t comp_activate_bus(void *s, int32_t media_type, int32_t dir, int32_t idx, uint8_t state) {
    LbbVst3Plugin *p = from_comp(s);
    if (idx != 0) return kInvalidArgument;
    if (media_type == 0 && dir == 0) p->audio_in_active = (state != 0);
    else if (media_type == 0 && dir == 1) p->audio_out_active = (state != 0);
    else if (media_type == 1 && dir == 0) p->event_in_active = (state != 0);
    else return kInvalidArgument;
    return kResultOk;
}

static int32_t comp_set_active(void *s, uint8_t state) {
    LbbVst3Plugin *p = from_comp(s);
    p->active = (state != 0);
    if (p->active && p->blood_handle) {
        lbb_reset(p->blood_handle);
    }
    return kResultOk;
}

static int32_t plugin_save_state(LbbVst3Plugin *p, void *stream) {
    if (!stream) return kInvalidArgument;
    float vals[LBB_NUM_PARAMS];
    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) vals[i] = plugin_get_param(p, i);
    uint8_t buf[256];
    uint32_t len = lbb_encode_state(vals, LBB_NUM_PARAMS, buf, sizeof(buf));
    if (len == 0) return kInternalError;
    int32_t written = 0;
    int32_t r = vst3_host_bstream_write(stream, buf, (int32_t)len, &written);
    return (r == kResultOk && written == (int32_t)len) ? kResultOk : kInternalError;
}

static int32_t plugin_load_state(LbbVst3Plugin *p, void *stream) {
    if (!stream) return kInvalidArgument;
    uint8_t buf[256];
    int32_t num_read = 0;
    int32_t r = vst3_host_bstream_read(stream, buf, sizeof(buf), &num_read);
    if (r != kResultOk || num_read < 12) return kResultFalse;
    float vals[LBB_NUM_PARAMS];
    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) vals[i] = plugin_get_param(p, i);
    if (!lbb_decode_state(buf, (uint32_t)num_read, vals, LBB_NUM_PARAMS)) {
        return kResultFalse;
    }
    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) plugin_set_param(p, i, vals[i]);
    return kResultOk;
}

static int32_t comp_set_state(void *s, void *stream) { return plugin_load_state(from_comp(s), stream); }
static int32_t comp_get_state(void *s, void *stream) { return plugin_save_state(from_comp(s), stream); }

typedef struct {
    int32_t  (*queryInterface)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t  (*initialize)(void *, void *);
    int32_t  (*terminate)(void *);
    int32_t  (*getControllerClassId)(void *, uint8_t[16]);
    int32_t  (*setIoMode)(void *, int32_t);
    int32_t  (*getBusCount)(void *, int32_t, int32_t);
    int32_t  (*getBusInfo)(void *, int32_t, int32_t, int32_t, BusInfoC *);
    int32_t  (*getRoutingInfo)(void *, RoutingInfoC *, RoutingInfoC *);
    int32_t  (*activateBus)(void *, int32_t, int32_t, int32_t, uint8_t);
    int32_t  (*setActive)(void *, uint8_t);
    int32_t  (*setState)(void *, void *);
    int32_t  (*getState)(void *, void *);
} IComponentVtbl;

static const IComponentVtbl g_comp_vtbl = {
    comp_qi, comp_add_ref, comp_release,
    comp_initialize, comp_terminate,
    comp_get_controller_cid, comp_set_io_mode,
    comp_get_bus_count, comp_get_bus_info, comp_get_routing_info,
    comp_activate_bus, comp_set_active, comp_set_state, comp_get_state,
};

/* ---------------------------------------------------------------------------
 * IAudioProcessor Vtable Implementation
 * --------------------------------------------------------------------------- */

static int32_t  proc_qi(void *s, const uint8_t iid[16], void **o) { return plugin_qi(from_proc(s), iid, o); }
static uint32_t proc_add_ref(void *s) { return plugin_add_ref(from_proc(s)); }
static uint32_t proc_release(void *s) { return plugin_release(from_proc(s)); }

static int32_t proc_set_bus_arrangements(void *s, uint64_t *ins, int32_t num_ins, uint64_t *outs, int32_t num_outs) {
    LbbVst3Plugin *p = from_proc(s);
    if (num_ins != 1 || num_outs != 1 || !ins || !outs) return kResultFalse;
    uint64_t ia = ins[0], oa = outs[0];
    bool mono_ok = (ia == (1ULL << 19) && oa == (1ULL << 19));
    bool stereo_ok = (ia == 0x03ULL && oa == 0x03ULL);
    if (!mono_ok && !stereo_ok) return kResultFalse;
    p->in_arr = ia;
    p->out_arr = oa;
    return kResultOk;
}

static int32_t proc_get_bus_arrangement(void *s, int32_t dir, int32_t idx, uint64_t *arr) {
    LbbVst3Plugin *p = from_proc(s);
    if (!arr || idx != 0) return kInvalidArgument;
    *arr = (dir == 0) ? p->in_arr : p->out_arr;
    return kResultOk;
}

static int32_t proc_can_process_sample_size(void *s, int32_t size) {
    (void)s;
    return (size == 0) ? kResultTrue : kResultFalse; /* kSample32 */
}

static uint32_t proc_get_latency_samples(void *s) {
    (void)s;
    return lbb_latency_samples();
}

static int32_t proc_setup_processing(void *s, ProcessSetupC *setup) {
    LbbVst3Plugin *p = from_proc(s);
    if (!setup) return kInvalidArgument;
    p->sample_rate = setup->sample_rate > 8000.0 ? setup->sample_rate : 48000.0;
    p->max_block_size = setup->max_samples_per_block > 0 ? setup->max_samples_per_block : 512;
    if ((uint32_t)p->max_block_size > p->copy_cap) {
        uint32_t new_cap = (uint32_t)p->max_block_size;
        free(p->in_copy_l);
        free(p->in_copy_r);
        p->in_copy_l = (float *)calloc(new_cap, sizeof(float));
        p->in_copy_r = (float *)calloc(new_cap, sizeof(float));
        p->copy_cap = (p->in_copy_l && p->in_copy_r) ? new_cap : 0;
    }
    if (p->blood_handle) {
        uint32_t ch = (p->out_arr == (1ULL << 19)) ? 1 : 2;
        lbb_prepare(p->blood_handle, p->sample_rate, (uint32_t)p->max_block_size, ch);
    }
    return kResultOk;
}

static int32_t proc_set_processing(void *s, uint8_t state) {
    LbbVst3Plugin *p = from_proc(s);
    p->processing = (state != 0);
    if (!p->processing && p->blood_handle) {
        lbb_reset(p->blood_handle);
    }
    return kResultOk;
}

static int32_t proc_process(void *s, vst3_sys_ProcessData *data) {
    LbbVst3Plugin *p = from_proc(s);
    if (!data) return kInvalidArgument;

    /* 1. Drain VST3 inputParameterChanges into lock-free atomic slots */
    if (data->input_param_changes) {
        int32_t count = vst3_host_param_changes_count(data->input_param_changes);
        for (int32_t i = 0; i < count; i++) {
            void *q = vst3_host_param_changes_data(data->input_param_changes, i);
            if (!q) continue;
            uint32_t pid = vst3_host_param_queue_id(q);
            int32_t pts = vst3_host_param_queue_count(q);
            if (pid < LBB_NUM_PARAMS && pts > 0) {
                int32_t off = 0;
                double val = 0.0;
                if (vst3_host_param_queue_point(q, pts - 1, &off, &val) == kResultOk) {
                    plugin_set_param(p, pid, (float)val);
                }
            }
        }
    }

    /* 2. Drain VST3 input MIDI events into Blood YIN/Robot pitch tracker */
    if (data->input_events && p->blood_handle) {
        int32_t ev_count = vst3_host_event_list_count(data->input_events);
        for (int32_t i = 0; i < ev_count; i++) {
            int32_t off = 0, ch = 0, pitch = 0;
            float vel = 0.0f;
            int32_t kind = vst3_host_event_list_get_note(data->input_events, i, &off, &ch, &pitch, &vel);
            if (kind == 0 || kind == 1) {
                lbb_midi_note(p->blood_handle, (uint32_t)off, (uint8_t)ch, (uint8_t)pitch, vel, kind == 0 ? 1u : 0u);
            }
        }
    }

    /* 3. Render audio (handles flush-only blocks with num_samples == 0 cleanly!) */
    if (data->num_samples <= 0 || data->num_outputs <= 0 || !data->outputs || !p->blood_handle) {
        return kResultOk;
    }

    vst3_sys_AudioBusBuffers *out_bus = &data->outputs[0];
    if (out_bus->num_channels <= 0 || !out_bus->channel_buffers) return kResultOk;

    float *out_l = out_bus->channel_buffers[0];
    float *out_r = (out_bus->num_channels >= 2) ? out_bus->channel_buffers[1] : NULL;

    const float *in_l = NULL;
    const float *in_r = NULL;
    if (data->num_inputs > 0 && data->inputs && data->inputs[0].num_channels > 0 && data->inputs[0].channel_buffers) {
        in_l = data->inputs[0].channel_buffers[0];
        if (data->inputs[0].num_channels >= 2) {
            in_r = data->inputs[0].channel_buffers[1];
        }
    }

    /* Guarantee zero pointer overlap across Blood @export FFI boundary for in-place DAW buffers */
    uint32_t n = (uint32_t)data->num_samples;
    if (in_l && (in_l == out_l || in_l == out_r) && n <= p->copy_cap) {
        memcpy(p->in_copy_l, in_l, n * sizeof(float));
        in_l = p->in_copy_l;
    }
    if (in_r && (in_r == out_l || in_r == out_r) && n <= p->copy_cap) {
        memcpy(p->in_copy_r, in_r, n * sizeof(float));
        in_r = p->in_copy_r;
    }

    uint32_t next_tele = (atomic_load_explicit(&p->tele_idx, memory_order_relaxed) ^ 1u) & 1u;
    lbb_process_stereo_tele(
        p->blood_handle,
        in_l, in_r, out_l, out_r, n,
        plugin_get_param(p, 0),
        plugin_get_param(p, 1),
        plugin_get_param(p, 2),
        plugin_get_param(p, 3),
        plugin_get_param(p, 4),
        plugin_get_param(p, 5),
        plugin_get_param(p, 6),
        &p->tele_buf[next_tele]
    );
    atomic_store_explicit(&p->tele_idx, next_tele, memory_order_release);
    out_bus->silence_flags = 0;
    return kResultOk;
}

static uint32_t proc_get_tail_samples(void *s) { (void)s; return 0; }

typedef struct {
    int32_t  (*queryInterface)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t  (*setBusArrangements)(void *, uint64_t *, int32_t, uint64_t *, int32_t);
    int32_t  (*getBusArrangement)(void *, int32_t, int32_t, uint64_t *);
    int32_t  (*canProcessSampleSize)(void *, int32_t);
    uint32_t (*getLatencySamples)(void *);
    int32_t  (*setupProcessing)(void *, ProcessSetupC *);
    int32_t  (*setProcessing)(void *, uint8_t);
    int32_t  (*process)(void *, vst3_sys_ProcessData *);
    uint32_t (*getTailSamples)(void *);
} IAudioProcessorVtbl;

static const IAudioProcessorVtbl g_proc_vtbl = {
    proc_qi, proc_add_ref, proc_release,
    proc_set_bus_arrangements, proc_get_bus_arrangement, proc_can_process_sample_size,
    proc_get_latency_samples, proc_setup_processing, proc_set_processing,
    proc_process, proc_get_tail_samples,
};

/* ---------------------------------------------------------------------------
 * IEditController Vtable Implementation
 * --------------------------------------------------------------------------- */

static int32_t  ctrl_qi(void *s, const uint8_t iid[16], void **o) { return plugin_qi(from_ctrl(s), iid, o); }
static uint32_t ctrl_add_ref(void *s) { return plugin_add_ref(from_ctrl(s)); }
static uint32_t ctrl_release(void *s) { return plugin_release(from_ctrl(s)); }
static int32_t  ctrl_initialize(void *s, void *ctx) { (void)s; (void)ctx; return kResultOk; }
static int32_t  ctrl_terminate(void *s) { return comp_terminate(from_ctrl(s)); }
static int32_t  ctrl_set_component_state(void *s, void *stream) { return plugin_load_state(from_ctrl(s), stream); }
static int32_t  ctrl_set_state(void *s, void *stream) { (void)s; (void)stream; return kResultOk; }
static int32_t  ctrl_get_state(void *s, void *stream) { (void)s; (void)stream; return kResultOk; }
static int32_t  ctrl_get_param_count(void *s) { (void)s; return lbb_param_count(); }

static int32_t ctrl_get_param_info(void *s, int32_t idx, vst3_sys_ParameterInfo *info) {
    (void)s;
    return lbb_vst3_param_info(idx, info);
}

static int32_t ctrl_get_param_str(void *s, uint32_t id, double norm, uint16_t str128[128]) {
    (void)s;
    return lbb_param_format_utf16((int32_t)id, norm, str128, 128);
}

static int32_t ctrl_get_param_val_by_str(void *s, uint32_t id, const uint16_t *str, double *out_norm) {
    (void)s;
    return lbb_param_parse_utf16((int32_t)id, str, out_norm);
}

static double ctrl_norm_to_plain(void *s, uint32_t id, double norm) {
    (void)s;
    return lbb_param_norm_to_plain((int32_t)id, norm);
}

static double ctrl_plain_to_norm(void *s, uint32_t id, double plain) {
    (void)s;
    return lbb_param_plain_to_norm((int32_t)id, plain);
}

static double ctrl_get_param_norm(void *s, uint32_t id) {
    return (double)plugin_get_param(from_ctrl(s), id);
}

static int32_t ctrl_set_param_norm(void *s, uint32_t id, double val) {
    if (id >= LBB_NUM_PARAMS) return kInvalidArgument;
    plugin_set_param(from_ctrl(s), id, (float)val);
    return kResultOk;
}

static int32_t ctrl_set_component_handler(void *s, void *handler) {
    LbbVst3Plugin *p = from_ctrl(s);
    if (p->component_handler) {
        vst3_host_unknown_release(p->component_handler);
    }
    p->component_handler = handler;
    if (p->component_handler) {
        vst3_host_unknown_add_ref(p->component_handler);
    }
    return kResultOk;
}

static void *ctrl_create_view(void *s, const char *name) {
    LbbVst3Plugin *p = from_ctrl(s);
    if (!name || strcmp(name, "editor") != 0) return NULL;
    LbbVst3View *v = (LbbVst3View *)calloc(1, sizeof(LbbVst3View));
    if (!v) return NULL;
    v->vtbl = &g_view_vtbl;
    atomic_init(&v->ref_count, 1);
    plugin_add_ref(p);
    v->plugin = p;
    v->rect = (ViewRectC){ 0, 0, LBB_UI_WIDTH, LBB_UI_HEIGHT };
    return v;
}

typedef struct {
    int32_t  (*queryInterface)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t  (*initialize)(void *, void *);
    int32_t  (*terminate)(void *);
    int32_t  (*setComponentState)(void *, void *);
    int32_t  (*setState)(void *, void *);
    int32_t  (*getState)(void *, void *);
    int32_t  (*getParameterCount)(void *);
    int32_t  (*getParameterInfo)(void *, int32_t, vst3_sys_ParameterInfo *);
    int32_t  (*getParamStringByValue)(void *, uint32_t, double, uint16_t[128]);
    int32_t  (*getParamValueByString)(void *, uint32_t, const uint16_t *, double *);
    double   (*normalizedParamToPlain)(void *, uint32_t, double);
    double   (*plainParamToNormalized)(void *, uint32_t, double);
    double   (*getParamNormalized)(void *, uint32_t);
    int32_t  (*setParamNormalized)(void *, uint32_t, double);
    int32_t  (*setComponentHandler)(void *, void *);
    void    *(*createView)(void *, const char *);
} IEditControllerVtbl;

static const IEditControllerVtbl g_ctrl_vtbl = {
    ctrl_qi, ctrl_add_ref, ctrl_release,
    ctrl_initialize, ctrl_terminate,
    ctrl_set_component_state, ctrl_set_state, ctrl_get_state,
    ctrl_get_param_count, ctrl_get_param_info,
    ctrl_get_param_str, ctrl_get_param_val_by_str,
    ctrl_norm_to_plain, ctrl_plain_to_norm,
    ctrl_get_param_norm, ctrl_set_param_norm,
    ctrl_set_component_handler, ctrl_create_view,
};

/* ---------------------------------------------------------------------------
 * IPluginFactory3 Singleton Implementation
 * --------------------------------------------------------------------------- */

typedef struct {
    const void *vtbl;
    _Atomic uint32_t ref_count;
} LbbFactory;

static int32_t factory_qi(void *self, const uint8_t iid[16], void **obj) {
    LbbFactory *f = (LbbFactory *)self;
    if (!obj || !iid) return kInvalidArgument;
    if (uid_eq(iid, IID_FUnknown) || uid_eq(iid, IID_IPluginFactory) ||
        uid_eq(iid, IID_IPluginFactory2) || uid_eq(iid, IID_IPluginFactory3)) {
        atomic_fetch_add_explicit(&f->ref_count, 1, memory_order_relaxed);
        *obj = f;
        return kResultOk;
    }
    *obj = NULL;
    return kNoInterface;
}

static uint32_t factory_add_ref(void *self) {
    LbbFactory *f = (LbbFactory *)self;
    return atomic_fetch_add_explicit(&f->ref_count, 1, memory_order_relaxed) + 1;
}

static uint32_t factory_release(void *self) {
    LbbFactory *f = (LbbFactory *)self;
    uint32_t prev = atomic_fetch_sub_explicit(&f->ref_count, 1, memory_order_acq_rel);
    return prev > 0 ? prev - 1 : 0;
}

static int32_t factory_get_info(void *self, vst3_sys_PFactoryInfo *info) {
    (void)self;
    return lbb_vst3_factory_info(info);
}

static int32_t factory_count_classes(void *self) { (void)self; return 1; }

static int32_t factory_get_class_info(void *self, int32_t idx, PClassInfoC *info) {
    (void)self;
    if (idx != 0 || !info) return kInvalidArgument;
    vst3_sys_PClassInfo2 c2;
    lbb_vst3_class_info2(&c2);
    memcpy(info->cid, c2.cid, 16);
    info->cardinality = c2.cardinality;
    memcpy(info->category, c2.category, 32);
    memcpy(info->name, c2.name, 64);
    return kResultOk;
}

static int32_t factory_create_instance(void *self, const char *cid, const char *iid, void **obj) {
    (void)self;
    if (!cid || !iid || !obj) return kInvalidArgument;
    if (!uid_eq((const uint8_t *)cid, CID_LittleBloodBoy)) {
        *obj = NULL;
        return kNoInterface;
    }
    LbbVst3Plugin *p = (LbbVst3Plugin *)calloc(1, sizeof(LbbVst3Plugin));
    if (!p) { *obj = NULL; return kOutOfMemory; }

    p->comp_vtbl = &g_comp_vtbl;
    p->proc_vtbl = &g_proc_vtbl;
    p->ctrl_vtbl = &g_ctrl_vtbl;
    atomic_init(&p->ref_count, 1);
    p->sample_rate = 48000.0;
    p->max_block_size = 512;
    p->in_arr = 0x03ULL;  /* Stereo default */
    p->out_arr = 0x03ULL;
    p->audio_in_active = true;
    p->audio_out_active = true;
    p->event_in_active = true;
    p->copy_cap = 4096;
    p->in_copy_l = (float *)calloc(p->copy_cap, sizeof(float));
    p->in_copy_r = (float *)calloc(p->copy_cap, sizeof(float));

    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) {
        plugin_set_param(p, i, (float)lbb_param_default_norm((int32_t)i));
    }

    int32_t r = plugin_qi(p, (const uint8_t *)iid, obj);
    plugin_release(p); /* drop initial ref so caller holds refcount = 1 */
    return r;
}

static int32_t factory_get_class_info2(void *self, int32_t idx, vst3_sys_PClassInfo2 *info) {
    (void)self;
    if (idx != 0 || !info) return kInvalidArgument;
    return lbb_vst3_class_info2(info);
}

static int32_t factory_get_class_info_w(void *self, int32_t idx, PClassInfoWC *info) {
    (void)self;
    if (idx != 0 || !info) return kInvalidArgument;
    vst3_sys_PClassInfo2 c2;
    lbb_vst3_class_info2(&c2);
    memset(info, 0, sizeof(*info));
    memcpy(info->cid, c2.cid, 16);
    info->cardinality = c2.cardinality;
    memcpy(info->category, c2.category, 32);
    write_utf16_ascii(info->name, 64, (const char *)c2.name);
    info->class_flags = c2.class_flags;
    memcpy(info->sub_categories, c2.sub_categories, 128);
    write_utf16_ascii(info->vendor, 64, (const char *)c2.vendor);
    write_utf16_ascii(info->version, 64, (const char *)c2.version);
    write_utf16_ascii(info->sdk_version, 64, (const char *)c2.sdk_version);
    return kResultOk;
}

static int32_t factory_set_host_context(void *self, void *ctx) { (void)self; (void)ctx; return kResultOk; }

typedef struct {
    int32_t  (*queryInterface)(void *, const uint8_t[16], void **);
    uint32_t (*addRef)(void *);
    uint32_t (*release)(void *);
    int32_t  (*getFactoryInfo)(void *, vst3_sys_PFactoryInfo *);
    int32_t  (*countClasses)(void *);
    int32_t  (*getClassInfo)(void *, int32_t, PClassInfoC *);
    int32_t  (*createInstance)(void *, const char *, const char *, void **);
    int32_t  (*getClassInfo2)(void *, int32_t, vst3_sys_PClassInfo2 *);
    int32_t  (*getClassInfoUnicode)(void *, int32_t, PClassInfoWC *);
    int32_t  (*setHostContext)(void *, void *);
} IPluginFactory3Vtbl;

static const IPluginFactory3Vtbl g_factory_vtbl = {
    factory_qi, factory_add_ref, factory_release,
    factory_get_info, factory_count_classes, factory_get_class_info,
    factory_create_instance, factory_get_class_info2, factory_get_class_info_w,
    factory_set_host_context,
};

static LbbFactory g_factory = { &g_factory_vtbl, 0 };

/* ---------------------------------------------------------------------------
 * Exported macOS VST3 Bundle Entry Points
 * --------------------------------------------------------------------------- */

__attribute__((visibility("default")))
bool bundleEntry(void *bundle_ref) {
    (void)bundle_ref;
    return true;
}

__attribute__((visibility("default")))
bool bundleExit(void) {
    return true;
}

__attribute__((visibility("default")))
void *GetPluginFactory(void) {
    atomic_fetch_add_explicit(&g_factory.ref_count, 1, memory_order_relaxed);
    return &g_factory;
}