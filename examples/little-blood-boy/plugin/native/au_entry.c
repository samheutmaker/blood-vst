/*
 * Native macOS AUv2 (AudioComponentPlugInInterface) Adapter for LittleBloodBoy
 *
 * Zero CMake / zero Xcode / zero Steinberg C++ SDK — links directly against
 * macOS AudioToolbox + CoreFoundation + AppKit + Blood `libalterboy_plugin.a`.
 *
 * Exports TWO factory functions inside one `.component` bundle:
 *   1. LittleBloodBoyAUFactory     -> 'aufx' 'LBBf' 'BldA' (Audio Effect — vocal/audio tracks in Logic Pro)
 *   2. LittleBloodBoyAUMidiFactory -> 'aumf' 'LBBm' 'BldA' (MIDI-Controlled Effect — MIDI Robot melodies in Logic Pro)
 */

#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>
#include <math.h>

#include "lbb_blood.h"
#include "lbb_ui.h"

#define LBB_AU_VERSION 0x00010000
#define LBB_MAX_LISTENERS 32
#define LBB_MAX_NOTIFIES  16
#define LBB_NUM_PRESETS   5

typedef struct {
    AudioUnitPropertyID prop_id;
    AudioUnitPropertyListenerProc proc;
    void *user_data;
} PropListener;

typedef struct {
    AURenderCallback proc;
    void *user_data;
} RenderNotify;

typedef struct {
    const char *name;
    float norm[LBB_NUM_PARAMS]; /* Pitch, Formant, Link, Mode, Drive, Mix, Bypass */
} FactoryPresetSpec;

static const FactoryPresetSpec g_presets[LBB_NUM_PRESETS] = {
    { "Default (Clean)",     { 0.50f, 0.50f, 0.0f, 0.0f, 0.00f, 1.00f, 0.0f } },
    { "Octave Up Chipmunk",  { 1.00f, 0.75f, 0.0f, 0.0f, 0.15f, 1.00f, 0.0f } },
    { "Deep Monster",        { 0.00f, 0.20f, 0.0f, 0.0f, 0.45f, 1.00f, 0.0f } },
    { "Hard Auto-Tune",      { 0.50f, 0.58f, 0.0f, 0.5f, 0.20f, 1.00f, 0.0f } },
    { "Robot Vocoder",       { 0.50f, 0.42f, 0.0f, 1.0f, 0.55f, 1.00f, 0.0f } },
};

typedef struct LbbAuInstance {
    AudioComponentPlugInInterface iface; /* MUST be first field for AUv2 ABI */
    AudioComponentInstance comp_inst;
    OSType comp_type;     /* 'aufx' or 'aumf' */
    OSType comp_subtype;  /* 'LBBf' or 'LBBm' */
    OSType comp_manu;     /* 'BldA' */

    uint64_t blood_handle;
    bool initialized;
    bool has_midi;

    AudioStreamBasicDescription in_fmt;
    AudioStreamBasicDescription out_fmt;
    UInt32 max_frames;
    UInt32 bypass_prop;
    UInt32 should_allocate_buf;
    UInt32 render_quality;
    UInt32 offline_render;
    UInt32 in_place;
    HostCallbackInfo host_cb;

    SInt32 current_preset_num;
    char current_preset_name[128];

    bool has_render_cb;
    AURenderCallbackStruct render_cb;
    bool has_conn;
    AudioUnitConnection conn;

    _Atomic uint32_t param_bits[LBB_NUM_PARAMS];

    /* Pre-allocated render buffers (for pull input & shouldAllocateBuffer output) */
    float *in_buf[2];
    float *out_buf[2];
    UInt32 buf_cap;

    /* Lock-free double-buffered 60 fps DSP telemetry */
    alterboy_plugin_LbbTelemetry tele_buf[2];
    _Atomic uint32_t tele_idx;

    PropListener listeners[LBB_MAX_LISTENERS];
    int num_listeners;
    RenderNotify notifies[LBB_MAX_NOTIFIES];
    int num_notifies;
} LbbAuInstance;

static inline float au_get_norm(LbbAuInstance *inst, uint32_t id) {
    if (!inst || id >= LBB_NUM_PARAMS) return 0.0f;
    uint32_t bits = atomic_load_explicit(&inst->param_bits[id], memory_order_relaxed);
    float v = 0.0f;
    memcpy(&v, &bits, sizeof(float));
    return v;
}

static inline void au_set_norm(LbbAuInstance *inst, uint32_t id, float val) {
    if (!inst || id >= LBB_NUM_PARAMS) return;
    if (val < 0.0f) val = 0.0f;
    if (val > 1.0f) val = 1.0f;
    uint32_t bits = 0;
    memcpy(&bits, &val, sizeof(float));
    atomic_store_explicit(&inst->param_bits[id], bits, memory_order_relaxed);
}

static void notify_prop(LbbAuInstance *inst, AudioUnitPropertyID prop, AudioUnitScope scope, AudioUnitElement elem) {
    for (int i = 0; i < inst->num_listeners; i++) {
        if (inst->listeners[i].prop_id == prop && inst->listeners[i].proc) {
            inst->listeners[i].proc(inst->listeners[i].user_data, (AudioUnit)inst->comp_inst, prop, scope, elem);
        }
    }
}

static AudioStreamBasicDescription default_asbd(double sr, UInt32 channels) {
    AudioStreamBasicDescription fmt;
    memset(&fmt, 0, sizeof(fmt));
    fmt.mSampleRate = sr;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    fmt.mBytesPerPacket = sizeof(float);
    fmt.mFramesPerPacket = 1;
    fmt.mBytesPerFrame = sizeof(float);
    fmt.mChannelsPerFrame = channels;
    fmt.mBitsPerChannel = 32;
    return fmt;
}

static bool valid_asbd(const AudioStreamBasicDescription *f) {
    if (!f) return false;
    if (f->mFormatID != kAudioFormatLinearPCM) return false;
    if (!(f->mFormatFlags & kAudioFormatFlagIsFloat)) return false;
    if (!(f->mFormatFlags & kAudioFormatFlagIsNonInterleaved)) return false;
    if (f->mBitsPerChannel != 32) return false;
    if (f->mChannelsPerFrame < 1 || f->mChannelsPerFrame > 2) return false;
    if (f->mSampleRate < 8000.0 || f->mSampleRate > 384000.0) return false;
    return true;
}

static void ensure_buffers(LbbAuInstance *inst, UInt32 frames) {
    if (frames <= inst->buf_cap && inst->in_buf[0] && inst->out_buf[0]) return;
    UInt32 cap = frames > 4096 ? frames : 4096;
    for (int c = 0; c < 2; c++) {
        free(inst->in_buf[c]);
        free(inst->out_buf[c]);
        inst->in_buf[c] = (float *)calloc(cap, sizeof(float));
        inst->out_buf[c] = (float *)calloc(cap, sizeof(float));
    }
    inst->buf_cap = cap;
}

static void apply_factory_preset(LbbAuInstance *inst, SInt32 preset_idx) {
    if (preset_idx < 0 || preset_idx >= LBB_NUM_PRESETS) return;
    inst->current_preset_num = preset_idx;
    strncpy(inst->current_preset_name, g_presets[preset_idx].name, sizeof(inst->current_preset_name) - 1);
    inst->current_preset_name[sizeof(inst->current_preset_name) - 1] = '\0';
    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) {
        au_set_norm(inst, i, g_presets[preset_idx].norm[i]);
    }
    inst->bypass_prop = (g_presets[preset_idx].norm[6] >= 0.5f) ? 1 : 0;
    notify_prop(inst, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0);
}

/* ---------------------------------------------------------------------------
 * AUv2 Selector Implementations
 * --------------------------------------------------------------------------- */

static OSStatus au_initialize(void *self) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (inst->in_fmt.mChannelsPerFrame != inst->out_fmt.mChannelsPerFrame) {
        return kAudioUnitErr_FormatNotSupported;
    }
    ensure_buffers(inst, inst->max_frames);
    if (!inst->blood_handle) {
        inst->blood_handle = lbb_create(inst->out_fmt.mSampleRate);
    }
    if (!inst->blood_handle) return kAudioUnitErr_FailedInitialization;
    lbb_prepare(inst->blood_handle, inst->out_fmt.mSampleRate, inst->max_frames, inst->out_fmt.mChannelsPerFrame);
    inst->initialized = true;
    return noErr;
}

static OSStatus au_uninitialize(void *self) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    inst->initialized = false;
    return noErr;
}

static OSStatus au_reset(void *self, AudioUnitScope scope, AudioUnitElement elem) {
    (void)scope; (void)elem;
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (inst->blood_handle) lbb_reset(inst->blood_handle);
    return noErr;
}

static OSStatus au_get_param(void *self, AudioUnitParameterID pid, AudioUnitScope scope, AudioUnitElement elem, AudioUnitParameterValue *out_val) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (!out_val) return kAudio_ParamError;
    if (scope != kAudioUnitScope_Global || elem != 0 || pid >= LBB_NUM_PARAMS) {
        return kAudioUnitErr_InvalidParameter;
    }
    float norm = au_get_norm(inst, pid);
    *out_val = (AudioUnitParameterValue)lbb_param_norm_to_plain((int32_t)pid, (double)norm);
    return noErr;
}

static OSStatus au_set_param(void *self, AudioUnitParameterID pid, AudioUnitScope scope, AudioUnitElement elem, AudioUnitParameterValue val, UInt32 offset) {
    (void)offset;
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (scope != kAudioUnitScope_Global || elem != 0 || pid >= LBB_NUM_PARAMS) {
        return kAudioUnitErr_InvalidParameter;
    }
    float norm = (float)lbb_param_plain_to_norm((int32_t)pid, (double)val);
    au_set_norm(inst, pid, norm);
    if (pid == 6) inst->bypass_prop = (norm >= 0.5f) ? 1 : 0;
    return noErr;
}

static OSStatus au_schedule_params(void *self, const AudioUnitParameterEvent *events, UInt32 num_events) {
    if (!events && num_events > 0) return kAudio_ParamError;
    for (UInt32 i = 0; i < num_events; i++) {
        const AudioUnitParameterEvent *e = &events[i];
        if (e->eventType == kParameterEvent_Immediate) {
            au_set_param(self, e->parameter, e->scope, e->element, e->eventValues.immediate.value, 0);
        } else if (e->eventType == kParameterEvent_Ramped) {
            au_set_param(self, e->parameter, e->scope, e->element, e->eventValues.ramp.endValue, 0);
        }
    }
    return noErr;
}

/* ---------------------------------------------------------------------------
 * AUv2 Properties (GetPropertyInfo, GetProperty, SetProperty)
 * --------------------------------------------------------------------------- */

#define REQUIRE_GLOBAL_ELEM0(scope, elem) \
    do { \
        if ((scope) != kAudioUnitScope_Global) return kAudioUnitErr_InvalidScope; \
        if ((elem) != 0) return kAudioUnitErr_InvalidElement; \
    } while (0)

static OSStatus au_get_prop_info(void *self, AudioUnitPropertyID prop, AudioUnitScope scope, AudioUnitElement elem, UInt32 *out_size, Boolean *out_writable) {
    (void)self;
    UInt32 sz = 0;
    Boolean wr = false;

    switch (prop) {
        case kAudioUnitProperty_ClassInfo:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(CFPropertyListRef); wr = true; break;
        case kAudioUnitProperty_MakeConnection:
            if (scope != kAudioUnitScope_Input) return kAudioUnitErr_InvalidScope;
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            sz = sizeof(AudioUnitConnection); wr = true; break;
        case kAudioUnitProperty_SetRenderCallback:
            if (scope != kAudioUnitScope_Input) return kAudioUnitErr_InvalidScope;
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            sz = sizeof(AURenderCallbackStruct); wr = true; break;
        case kAudioUnitProperty_SampleRate:
            if (scope != kAudioUnitScope_Global && scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Output)
                return kAudioUnitErr_InvalidScope;
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            sz = sizeof(Float64); wr = true; break;
        case kAudioUnitProperty_StreamFormat:
            if (scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Output) return kAudioUnitErr_InvalidScope;
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            sz = sizeof(AudioStreamBasicDescription); wr = true; break;
        case kAudioUnitProperty_ElementCount:
            if (scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Output && scope != kAudioUnitScope_Global)
                return kAudioUnitErr_InvalidScope;
            sz = sizeof(UInt32); wr = false; break;
        case kAudioUnitProperty_MaximumFramesPerSlice:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(UInt32); wr = true; break;
        case kAudioUnitProperty_SupportedNumChannels:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = 2 * sizeof(AUChannelInfo); wr = false; break;
        case kAudioUnitProperty_Latency:
        case kAudioUnitProperty_TailTime:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(Float64); wr = false; break;
        case kAudioUnitProperty_BypassEffect:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(UInt32); wr = true; break;
        case kAudioUnitProperty_InPlaceProcessing:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(UInt32); wr = false; break;
        case kAudioUnitProperty_ShouldAllocateBuffer:
        case kAudioUnitProperty_RenderQuality:
        case kAudioUnitProperty_OfflineRender:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(UInt32); wr = true; break;
        case kAudioUnitProperty_HostCallbacks:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(HostCallbackInfo); wr = true; break;
        case kAudioUnitProperty_ParameterList:
            if (scope == kAudioUnitScope_Global) {
                sz = LBB_NUM_PARAMS * sizeof(AudioUnitParameterID); wr = false; break;
            }
            if (scope == kAudioUnitScope_Input || scope == kAudioUnitScope_Output) {
                sz = 0; wr = false; break;
            }
            return kAudioUnitErr_InvalidScope;
        case kAudioUnitProperty_ParameterInfo:
            if (scope != kAudioUnitScope_Global) return kAudioUnitErr_InvalidScope;
            if (elem >= LBB_NUM_PARAMS) return kAudioUnitErr_InvalidParameter;
            sz = sizeof(AudioUnitParameterInfo); wr = false; break;
        case kAudioUnitProperty_ParameterValueStrings:
            if (scope != kAudioUnitScope_Global) return kAudioUnitErr_InvalidScope;
            if (elem == 3) { sz = sizeof(CFArrayRef); wr = false; break; }
            return kAudioUnitErr_InvalidProperty;
        case kAudioUnitProperty_FactoryPresets:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(CFArrayRef); wr = false; break;
        case kAudioUnitProperty_PresentPreset:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(AUPreset); wr = true; break;
        case kAudioUnitProperty_CocoaUI:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(AudioUnitCocoaViewInfo); wr = false; break;
        case kAudioUnitProperty_SupportsMPE:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(UInt32); wr = false; break;
        case kAudioUnitProperty_CPULoad:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(Float32); wr = false; break;
        case LBB_AU_PROP_TELEMETRY:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            sz = sizeof(LbbTelemetryC); wr = false; break;
        default:
            return kAudioUnitErr_InvalidProperty;
    }

    if (out_size) *out_size = sz;
    if (out_writable) *out_writable = wr;
    return noErr;
}

static OSStatus au_get_prop(void *self, AudioUnitPropertyID prop, AudioUnitScope scope, AudioUnitElement elem, void *out_data, UInt32 *io_size) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (!out_data || !io_size) return kAudio_ParamError;

    switch (prop) {
        case kAudioUnitProperty_ClassInfo: {
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (*io_size < sizeof(CFPropertyListRef)) return kAudio_ParamError;
            CFMutableDictionaryRef dict = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            SInt32 v_type = (SInt32)inst->comp_type;
            SInt32 v_sub  = (SInt32)inst->comp_subtype;
            SInt32 v_manu = (SInt32)inst->comp_manu;
            SInt32 v_ver  = LBB_AU_VERSION;
            CFNumberRef n_type = CFNumberCreate(NULL, kCFNumberSInt32Type, &v_type);
            CFNumberRef n_sub  = CFNumberCreate(NULL, kCFNumberSInt32Type, &v_sub);
            CFNumberRef n_manu = CFNumberCreate(NULL, kCFNumberSInt32Type, &v_manu);
            CFNumberRef n_ver  = CFNumberCreate(NULL, kCFNumberSInt32Type, &v_ver);
            CFDictionarySetValue(dict, CFSTR(kAUPresetTypeKey), n_type);
            CFDictionarySetValue(dict, CFSTR(kAUPresetSubtypeKey), n_sub);
            CFDictionarySetValue(dict, CFSTR(kAUPresetManufacturerKey), n_manu);
            CFDictionarySetValue(dict, CFSTR(kAUPresetVersionKey), n_ver);
            CFRelease(n_type); CFRelease(n_sub); CFRelease(n_manu); CFRelease(n_ver);

            CFStringRef s_name = CFStringCreateWithCString(NULL, inst->current_preset_name, kCFStringEncodingUTF8);
            CFDictionarySetValue(dict, CFSTR(kAUPresetNameKey), s_name);
            CFRelease(s_name);

            float vals[LBB_NUM_PARAMS];
            for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) vals[i] = au_get_norm(inst, i);
            uint8_t state_buf[256];
            uint32_t state_len = lbb_encode_state(vals, LBB_NUM_PARAMS, state_buf, sizeof(state_buf));
            CFDataRef d_state = CFDataCreate(NULL, state_buf, (CFIndex)state_len);
            CFDictionarySetValue(dict, CFSTR(kAUPresetDataKey), d_state);
            CFRelease(d_state);

            *(CFPropertyListRef *)out_data = dict;
            *io_size = sizeof(CFPropertyListRef);
            return noErr;
        }
        case kAudioUnitProperty_SampleRate:
            if (scope != kAudioUnitScope_Global && scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Output)
                return kAudioUnitErr_InvalidScope;
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            *(Float64 *)out_data = (scope == kAudioUnitScope_Input) ? inst->in_fmt.mSampleRate : inst->out_fmt.mSampleRate;
            *io_size = sizeof(Float64);
            return noErr;
        case kAudioUnitProperty_StreamFormat:
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            if (scope == kAudioUnitScope_Input) {
                *(AudioStreamBasicDescription *)out_data = inst->in_fmt;
            } else if (scope == kAudioUnitScope_Output) {
                *(AudioStreamBasicDescription *)out_data = inst->out_fmt;
            } else {
                return kAudioUnitErr_InvalidScope;
            }
            *io_size = sizeof(AudioStreamBasicDescription);
            return noErr;
        case kAudioUnitProperty_ElementCount:
            if (scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Output && scope != kAudioUnitScope_Global)
                return kAudioUnitErr_InvalidScope;
            *(UInt32 *)out_data = 1;
            *io_size = sizeof(UInt32);
            return noErr;
        case kAudioUnitProperty_MaximumFramesPerSlice:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(UInt32 *)out_data = inst->max_frames;
            *io_size = sizeof(UInt32);
            return noErr;
        case kAudioUnitProperty_SupportedNumChannels: {
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            AUChannelInfo *ch = (AUChannelInfo *)out_data;
            ch[0].inChannels = 1; ch[0].outChannels = 1;
            ch[1].inChannels = 2; ch[1].outChannels = 2;
            *io_size = 2 * sizeof(AUChannelInfo);
            return noErr;
        }
        case kAudioUnitProperty_Latency:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(Float64 *)out_data = (Float64)lbb_latency_samples() / inst->out_fmt.mSampleRate;
            *io_size = sizeof(Float64);
            return noErr;
        case kAudioUnitProperty_TailTime:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(Float64 *)out_data = 0.0;
            *io_size = sizeof(Float64);
            return noErr;
        case kAudioUnitProperty_BypassEffect:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(UInt32 *)out_data = inst->bypass_prop;
            *io_size = sizeof(UInt32);
            return noErr;
        case kAudioUnitProperty_InPlaceProcessing:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(UInt32 *)out_data = inst->in_place;
            *io_size = sizeof(UInt32);
            return noErr;
        case kAudioUnitProperty_ShouldAllocateBuffer:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(UInt32 *)out_data = inst->should_allocate_buf;
            *io_size = sizeof(UInt32);
            return noErr;
        case kAudioUnitProperty_RenderQuality:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(UInt32 *)out_data = inst->render_quality;
            *io_size = sizeof(UInt32);
            return noErr;
        case kAudioUnitProperty_OfflineRender:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(UInt32 *)out_data = inst->offline_render;
            *io_size = sizeof(UInt32);
            return noErr;
        case kAudioUnitProperty_HostCallbacks:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(HostCallbackInfo *)out_data = inst->host_cb;
            *io_size = sizeof(HostCallbackInfo);
            return noErr;
        case kAudioUnitProperty_SupportsMPE:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(UInt32 *)out_data = 0;
            *io_size = sizeof(UInt32);
            return noErr;
        case kAudioUnitProperty_CPULoad:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            *(Float32 *)out_data = 0.02f;
            *io_size = sizeof(Float32);
            return noErr;
        case LBB_AU_PROP_TELEMETRY: {
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (*io_size < sizeof(LbbTelemetryC)) return kAudio_ParamError;
            uint32_t idx = atomic_load_explicit(&inst->tele_idx, memory_order_acquire) & 1u;
            memcpy(out_data, &inst->tele_buf[idx], sizeof(LbbTelemetryC));
            *io_size = sizeof(LbbTelemetryC);
            return noErr;
        }
        case kAudioUnitProperty_ParameterList: {
            if (scope == kAudioUnitScope_Input || scope == kAudioUnitScope_Output) {
                *io_size = 0; return noErr;
            }
            if (scope != kAudioUnitScope_Global) return kAudioUnitErr_InvalidScope;
            AudioUnitParameterID *list = (AudioUnitParameterID *)out_data;
            for (UInt32 i = 0; i < LBB_NUM_PARAMS; i++) list[i] = i;
            *io_size = LBB_NUM_PARAMS * sizeof(AudioUnitParameterID);
            return noErr;
        }
        case kAudioUnitProperty_ParameterInfo: {
            if (scope != kAudioUnitScope_Global) return kAudioUnitErr_InvalidScope;
            if (elem >= LBB_NUM_PARAMS) return kAudioUnitErr_InvalidParameter;
            AudioUnitParameterInfo *pi = (AudioUnitParameterInfo *)out_data;
            memset(pi, 0, sizeof(*pi));
            static const char *names[LBB_NUM_PARAMS] = {
                "Pitch", "Formant", "Link", "Mode", "Drive", "Mix", "Bypass"
            };
            static const float mins[LBB_NUM_PARAMS] = { -12.0f, -12.0f, 0.0f, 0.0f,   0.0f,   0.0f, 0.0f };
            static const float maxs[LBB_NUM_PARAMS] = {  12.0f,  12.0f, 1.0f, 2.0f, 100.0f, 100.0f, 1.0f };
            static const float defs[LBB_NUM_PARAMS] = {   0.0f,   0.0f, 0.0f, 0.0f,   0.0f, 100.0f, 0.0f };
            static const AudioUnitParameterUnit units[LBB_NUM_PARAMS] = {
                kAudioUnitParameterUnit_RelativeSemiTones,
                kAudioUnitParameterUnit_RelativeSemiTones,
                kAudioUnitParameterUnit_Boolean,
                kAudioUnitParameterUnit_Indexed,
                kAudioUnitParameterUnit_Percent,
                kAudioUnitParameterUnit_Percent,
                kAudioUnitParameterUnit_Boolean,
            };
            strncpy(pi->name, names[elem], sizeof(pi->name) - 1);
            pi->cfNameString = CFStringCreateWithCString(NULL, names[elem], kCFStringEncodingUTF8);
            pi->unit = units[elem];
            pi->minValue = mins[elem];
            pi->maxValue = maxs[elem];
            pi->defaultValue = defs[elem];
            pi->flags = kAudioUnitParameterFlag_IsWritable | kAudioUnitParameterFlag_IsReadable
                      | kAudioUnitParameterFlag_HasCFNameString | kAudioUnitParameterFlag_CFNameRelease;
            *io_size = sizeof(AudioUnitParameterInfo);
            return noErr;
        }
        case kAudioUnitProperty_ParameterValueStrings: {
            if (scope != kAudioUnitScope_Global || elem != 3) return kAudioUnitErr_InvalidProperty;
            CFStringRef strs[3] = { CFSTR("Transpose"), CFSTR("Quantize"), CFSTR("Robot") };
            *(CFArrayRef *)out_data = CFArrayCreate(NULL, (const void **)strs, 3, &kCFTypeArrayCallBacks);
            *io_size = sizeof(CFArrayRef);
            return noErr;
        }
        case kAudioUnitProperty_FactoryPresets: {
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            CFMutableArrayRef arr = CFArrayCreateMutable(NULL, LBB_NUM_PRESETS, NULL);
            static AUPreset s_presets[LBB_NUM_PRESETS];
            static bool s_init = false;
            if (!s_init) {
                for (int i = 0; i < LBB_NUM_PRESETS; i++) {
                    s_presets[i].presetNumber = i;
                    s_presets[i].presetName = CFStringCreateWithCString(NULL, g_presets[i].name, kCFStringEncodingUTF8);
                }
                s_init = true;
            }
            for (int i = 0; i < LBB_NUM_PRESETS; i++) CFArrayAppendValue(arr, &s_presets[i]);
            *(CFArrayRef *)out_data = arr;
            *io_size = sizeof(CFArrayRef);
            return noErr;
        }
        case kAudioUnitProperty_PresentPreset: {
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            AUPreset *pr = (AUPreset *)out_data;
            pr->presetNumber = inst->current_preset_num;
            pr->presetName = CFStringCreateWithCString(NULL, inst->current_preset_name, kCFStringEncodingUTF8);
            *io_size = sizeof(AUPreset);
            return noErr;
        }
        case kAudioUnitProperty_CocoaUI: {
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (*io_size < sizeof(AudioUnitCocoaViewInfo)) return kAudio_ParamError;
            if (lbb_au_fill_cocoa_ui_info(out_data) != 0) return kAudioUnitErr_InvalidProperty;
            *io_size = sizeof(AudioUnitCocoaViewInfo);
            return noErr;
        }
        default:
            return kAudioUnitErr_InvalidProperty;
    }
}

static OSStatus au_set_prop(void *self, AudioUnitPropertyID prop, AudioUnitScope scope, AudioUnitElement elem, const void *in_data, UInt32 in_size) {
    LbbAuInstance *inst = (LbbAuInstance *)self;

    switch (prop) {
        case kAudioUnitProperty_ClassInfo: {
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (!in_data || in_size < sizeof(CFPropertyListRef)) return kAudio_ParamError;
            CFPropertyListRef plist = *(const CFPropertyListRef *)in_data;
            if (!plist || CFGetTypeID(plist) != CFDictionaryGetTypeID()) return kAudioUnitErr_InvalidPropertyValue;
            CFDictionaryRef dict = (CFDictionaryRef)plist;

            CFStringRef s_name = (CFStringRef)CFDictionaryGetValue(dict, CFSTR(kAUPresetNameKey));
            if (s_name && CFGetTypeID(s_name) == CFStringGetTypeID()) {
                CFStringGetCString(s_name, inst->current_preset_name, sizeof(inst->current_preset_name), kCFStringEncodingUTF8);
            }

            CFDataRef d = (CFDataRef)CFDictionaryGetValue(dict, CFSTR(kAUPresetDataKey));
            if (d && CFGetTypeID(d) == CFDataGetTypeID()) {
                const uint8_t *bytes = CFDataGetBytePtr(d);
                CFIndex len = CFDataGetLength(d);
                float vals[LBB_NUM_PARAMS];
                for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) vals[i] = au_get_norm(inst, i);
                if (len >= 12 && lbb_decode_state(bytes, (uint32_t)len, vals, LBB_NUM_PARAMS)) {
                    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) au_set_norm(inst, i, vals[i]);
                    inst->bypass_prop = (vals[6] >= 0.5f) ? 1 : 0;
                }
            }
            notify_prop(inst, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0);
            notify_prop(inst, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0);
            return noErr;
        }
        case kAudioUnitProperty_MakeConnection: {
            if (scope != kAudioUnitScope_Input) return kAudioUnitErr_InvalidScope;
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            if (!in_data || in_size < sizeof(AudioUnitConnection)) return kAudio_ParamError;
            inst->conn = *(const AudioUnitConnection *)in_data;
            inst->has_conn = (inst->conn.sourceAudioUnit != NULL);
            if (inst->has_conn) inst->has_render_cb = false;
            return noErr;
        }
        case kAudioUnitProperty_SetRenderCallback: {
            if (scope != kAudioUnitScope_Input) return kAudioUnitErr_InvalidScope;
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            if (!in_data || in_size < sizeof(AURenderCallbackStruct)) return kAudio_ParamError;
            inst->render_cb = *(const AURenderCallbackStruct *)in_data;
            inst->has_render_cb = (inst->render_cb.inputProc != NULL);
            if (inst->has_render_cb) inst->has_conn = false;
            return noErr;
        }
        case kAudioUnitProperty_SampleRate: {
            if (inst->initialized) return kAudioUnitErr_Initialized;
            if (!in_data || in_size < sizeof(Float64)) return kAudio_ParamError;
            Float64 sr = *(const Float64 *)in_data;
            if (sr < 8000.0 || sr > 384000.0) return kAudioUnitErr_FormatNotSupported;
            inst->in_fmt.mSampleRate = sr;
            inst->out_fmt.mSampleRate = sr;
            notify_prop(inst, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0);
            notify_prop(inst, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0);
            return noErr;
        }
        case kAudioUnitProperty_StreamFormat: {
            if (inst->initialized) return kAudioUnitErr_Initialized;
            if (scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Output) return kAudioUnitErr_InvalidScope;
            if (elem != 0) return kAudioUnitErr_InvalidElement;
            if (!in_data || in_size < sizeof(AudioStreamBasicDescription)) return kAudio_ParamError;
            const AudioStreamBasicDescription *fmt = (const AudioStreamBasicDescription *)in_data;
            if (!valid_asbd(fmt)) return kAudioUnitErr_FormatNotSupported;
            if (scope == kAudioUnitScope_Input) inst->in_fmt = *fmt;
            else inst->out_fmt = *fmt;
            notify_prop(inst, kAudioUnitProperty_StreamFormat, scope, elem);
            return noErr;
        }
        case kAudioUnitProperty_MaximumFramesPerSlice:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (inst->initialized) return kAudioUnitErr_Initialized;
            if (!in_data || in_size < sizeof(UInt32)) return kAudio_ParamError;
            inst->max_frames = *(const UInt32 *)in_data;
            notify_prop(inst, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0);
            return noErr;
        case kAudioUnitProperty_BypassEffect:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (!in_data || in_size < sizeof(UInt32)) return kAudio_ParamError;
            inst->bypass_prop = (*(const UInt32 *)in_data) ? 1 : 0;
            au_set_norm(inst, 6, inst->bypass_prop ? 1.0f : 0.0f);
            notify_prop(inst, kAudioUnitProperty_BypassEffect, kAudioUnitScope_Global, 0);
            return noErr;
        case kAudioUnitProperty_ShouldAllocateBuffer:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (!in_data || in_size < sizeof(UInt32)) return kAudio_ParamError;
            inst->should_allocate_buf = *(const UInt32 *)in_data;
            return noErr;
        case kAudioUnitProperty_RenderQuality:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (!in_data || in_size < sizeof(UInt32)) return kAudio_ParamError;
            inst->render_quality = *(const UInt32 *)in_data;
            return noErr;
        case kAudioUnitProperty_OfflineRender:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (!in_data || in_size < sizeof(UInt32)) return kAudio_ParamError;
            inst->offline_render = *(const UInt32 *)in_data;
            return noErr;
        case kAudioUnitProperty_HostCallbacks:
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (!in_data || in_size < sizeof(HostCallbackInfo)) return kAudio_ParamError;
            inst->host_cb = *(const HostCallbackInfo *)in_data;
            return noErr;
        case kAudioUnitProperty_PresentPreset: {
            REQUIRE_GLOBAL_ELEM0(scope, elem);
            if (!in_data || in_size < sizeof(AUPreset)) return kAudio_ParamError;
            const AUPreset *pr = (const AUPreset *)in_data;
            if (pr->presetNumber >= 0 && pr->presetNumber < LBB_NUM_PRESETS) {
                apply_factory_preset(inst, pr->presetNumber);
                return noErr;
            }
            if (pr->presetNumber < 0) {
                inst->current_preset_num = pr->presetNumber;
                if (pr->presetName) {
                    CFStringGetCString(pr->presetName, inst->current_preset_name, sizeof(inst->current_preset_name), kCFStringEncodingUTF8);
                } else {
                    strncpy(inst->current_preset_name, "User", sizeof(inst->current_preset_name) - 1);
                }
                notify_prop(inst, kAudioUnitProperty_PresentPreset, kAudioUnitScope_Global, 0);
                return noErr;
            }
            return kAudioUnitErr_InvalidPropertyValue;
        }
        default:
            return kAudioUnitErr_InvalidProperty;
    }
}

/* ---------------------------------------------------------------------------
 * Listeners, Render Notify, MIDI, and Real-Time Render
 * --------------------------------------------------------------------------- */

static OSStatus au_add_prop_listener(void *self, AudioUnitPropertyID prop, AudioUnitPropertyListenerProc proc, void *ud) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (!proc) return kAudio_ParamError;
    if (inst->num_listeners < LBB_MAX_LISTENERS) {
        inst->listeners[inst->num_listeners++] = (PropListener){ prop, proc, ud };
    }
    return noErr;
}

static OSStatus au_remove_prop_listener(void *self, AudioUnitPropertyID prop, AudioUnitPropertyListenerProc proc) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    int w = 0;
    for (int i = 0; i < inst->num_listeners; i++) {
        if (!(inst->listeners[i].prop_id == prop && inst->listeners[i].proc == proc)) {
            inst->listeners[w++] = inst->listeners[i];
        }
    }
    inst->num_listeners = w;
    return noErr;
}

static OSStatus au_remove_prop_listener_ud(void *self, AudioUnitPropertyID prop, AudioUnitPropertyListenerProc proc, void *ud) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    int w = 0;
    for (int i = 0; i < inst->num_listeners; i++) {
        if (!(inst->listeners[i].prop_id == prop && inst->listeners[i].proc == proc && inst->listeners[i].user_data == ud)) {
            inst->listeners[w++] = inst->listeners[i];
        }
    }
    inst->num_listeners = w;
    return noErr;
}

static OSStatus au_add_render_notify(void *self, AURenderCallback proc, void *ud) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (!proc) return kAudio_ParamError;
    if (inst->num_notifies < LBB_MAX_NOTIFIES) {
        inst->notifies[inst->num_notifies++] = (RenderNotify){ proc, ud };
    }
    return noErr;
}

static OSStatus au_remove_render_notify(void *self, AURenderCallback proc, void *ud) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    int w = 0;
    for (int i = 0; i < inst->num_notifies; i++) {
        if (!(inst->notifies[i].proc == proc && inst->notifies[i].user_data == ud)) {
            inst->notifies[w++] = inst->notifies[i];
        }
    }
    inst->num_notifies = w;
    return noErr;
}

static OSStatus au_midi_event(void *self, UInt32 status, UInt32 data1, UInt32 data2, UInt32 offset) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (!inst->blood_handle) return noErr;
    UInt32 cmd = status & 0xF0;
    uint8_t ch = (uint8_t)(status & 0x0F);
    uint8_t note = (uint8_t)(data1 & 0x7F);
    float vel = (float)(data2 & 0x7F) / 127.0f;
    if (cmd == 0x90 && data2 > 0) {
        lbb_midi_note(inst->blood_handle, offset, ch, note, vel, 1);
    } else if (cmd == 0x80 || (cmd == 0x90 && data2 == 0)) {
        lbb_midi_note(inst->blood_handle, offset, ch, note, 0.0f, 0);
    }
    return noErr;
}

static OSStatus au_sysex(void *self, const UInt8 *in_data, UInt32 in_len) {
    (void)self; (void)in_data; (void)in_len;
    return noErr;
}

static OSStatus au_start_note(void *self, MusicDeviceInstrumentID in_inst, MusicDeviceGroupID in_grp, NoteInstanceID *out_id, UInt32 offset, const MusicDeviceNoteParams *params) {
    (void)in_inst; (void)in_grp;
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (!params) return kAudio_ParamError;
    uint8_t note = (uint8_t)lroundf(params->mPitch);
    if (out_id) *out_id = note;
    if (inst->blood_handle) {
        lbb_midi_note(inst->blood_handle, offset, 0, note, params->mVelocity / 127.0f, 1);
    }
    return noErr;
}

static OSStatus au_stop_note(void *self, MusicDeviceGroupID in_grp, NoteInstanceID note_id, UInt32 offset) {
    (void)in_grp;
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (inst->blood_handle) {
        lbb_midi_note(inst->blood_handle, offset, 0, (uint8_t)(note_id & 0x7F), 0.0f, 0);
    }
    return noErr;
}

static OSStatus au_render(
    void *self,
    AudioUnitRenderActionFlags *io_flags,
    const AudioTimeStamp *in_ts,
    UInt32 in_bus,
    UInt32 in_frames,
    AudioBufferList *io_data
) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (!inst->initialized) return kAudioUnitErr_Uninitialized;
    if (in_bus != 0) return kAudioUnitErr_InvalidElement;
    if (!io_data || in_frames == 0) return kAudio_ParamError;
    if (in_frames > inst->max_frames) return kAudioUnitErr_TooManyFramesToProcess;

    UInt32 ch = inst->out_fmt.mChannelsPerFrame;
    if (io_data->mNumberBuffers < ch) return kAudio_ParamError;

    /* Pre-render notify */
    if (inst->num_notifies > 0) {
        AudioUnitRenderActionFlags pre = (io_flags ? *io_flags : 0) | kAudioUnitRenderAction_PreRender;
        for (int i = 0; i < inst->num_notifies; i++) {
            inst->notifies[i].proc(inst->notifies[i].user_data, &pre, in_ts, in_bus, in_frames, io_data);
        }
    }

    /* Pull input into pre-allocated inst->in_buf[] (out-of-place, zero pointer aliasing) */
    struct {
        UInt32 mNumberBuffers;
        AudioBuffer mBuffers[2];
    } in_abl;
    in_abl.mNumberBuffers = ch;
    for (UInt32 c = 0; c < ch; c++) {
        in_abl.mBuffers[c].mNumberChannels = 1;
        in_abl.mBuffers[c].mDataByteSize = in_frames * sizeof(float);
        in_abl.mBuffers[c].mData = inst->in_buf[c];
        memset(inst->in_buf[c], 0, in_frames * sizeof(float));
    }

    AudioUnitRenderActionFlags pull_flags = 0;
    OSStatus err = noErr;
    if (inst->has_render_cb && inst->render_cb.inputProc) {
        err = inst->render_cb.inputProc(
            inst->render_cb.inputProcRefCon, &pull_flags, in_ts, 0, in_frames, (AudioBufferList *)&in_abl);
    } else if (inst->has_conn && inst->conn.sourceAudioUnit) {
        err = AudioUnitRender(
            inst->conn.sourceAudioUnit, &pull_flags, in_ts, inst->conn.sourceOutputNumber, in_frames, (AudioBufferList *)&in_abl);
    } else {
        return kAudioUnitErr_NoConnection;
    }
    if (err != noErr) return err;

    /* Handle host pull-allocate mode when io_data->mBuffers[c].mData == NULL */
    for (UInt32 c = 0; c < ch; c++) {
        if (!io_data->mBuffers[c].mData) {
            io_data->mBuffers[c].mData = inst->out_buf[c];
        }
        io_data->mBuffers[c].mDataByteSize = in_frames * sizeof(float);
    }

    const float *in_l = (const float *)in_abl.mBuffers[0].mData;
    const float *in_r = (ch >= 2) ? (const float *)in_abl.mBuffers[1].mData : NULL;
    float *out_l = (float *)io_data->mBuffers[0].mData;
    float *out_r = (ch >= 2) ? (float *)io_data->mBuffers[1].mData : NULL;

    /* Extra guard if upstream callback redirected mData to alias io_data */
    if (in_l == out_l || in_l == out_r) {
        memcpy(inst->in_buf[0], in_l, in_frames * sizeof(float));
        in_l = inst->in_buf[0];
    }
    if (in_r && (in_r == out_l || in_r == out_r)) {
        memcpy(inst->in_buf[1], in_r, in_frames * sizeof(float));
        in_r = inst->in_buf[1];
    }

    float bp = inst->bypass_prop ? 1.0f : au_get_norm(inst, 6);
    uint32_t next_tele = (atomic_load_explicit(&inst->tele_idx, memory_order_relaxed) ^ 1u) & 1u;
    lbb_process_stereo_tele(
        inst->blood_handle,
        in_l, in_r, out_l, out_r, in_frames,
        au_get_norm(inst, 0),
        au_get_norm(inst, 1),
        au_get_norm(inst, 2),
        au_get_norm(inst, 3),
        au_get_norm(inst, 4),
        au_get_norm(inst, 5),
        bp,
        &inst->tele_buf[next_tele]
    );
    atomic_store_explicit(&inst->tele_idx, next_tele, memory_order_release);

    if (io_flags) *io_flags &= ~kAudioUnitRenderAction_OutputIsSilence;

    /* Post-render notify */
    if (inst->num_notifies > 0) {
        AudioUnitRenderActionFlags post = (io_flags ? *io_flags : 0) | kAudioUnitRenderAction_PostRender;
        for (int i = 0; i < inst->num_notifies; i++) {
            inst->notifies[i].proc(inst->notifies[i].user_data, &post, in_ts, in_bus, in_frames, io_data);
        }
    }
    return noErr;
}

/* ---------------------------------------------------------------------------
 * AudioComponentPlugInInterface Open / Close / Lookup & Exported Factories
 * --------------------------------------------------------------------------- */

static OSStatus au_open(void *self, AudioComponentInstance ci) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    inst->comp_inst = ci;
    inst->blood_handle = lbb_create(48000.0);
    return inst->blood_handle ? noErr : kAudioUnitErr_FailedInitialization;
}

static OSStatus au_close(void *self) {
    LbbAuInstance *inst = (LbbAuInstance *)self;
    if (inst->blood_handle) {
        lbb_destroy(inst->blood_handle);
        inst->blood_handle = 0;
    }
    for (int c = 0; c < 2; c++) {
        free(inst->in_buf[c]);
        free(inst->out_buf[c]);
    }
    free(inst);
    return noErr;
}

static AudioComponentMethod au_lookup_common(SInt16 selector, bool with_midi) {
    switch (selector) {
        case kAudioUnitInitializeSelect:                         return (AudioComponentMethod)au_initialize;
        case kAudioUnitUninitializeSelect:                       return (AudioComponentMethod)au_uninitialize;
        case kAudioUnitGetPropertyInfoSelect:                    return (AudioComponentMethod)au_get_prop_info;
        case kAudioUnitGetPropertySelect:                        return (AudioComponentMethod)au_get_prop;
        case kAudioUnitSetPropertySelect:                        return (AudioComponentMethod)au_set_prop;
        case kAudioUnitAddPropertyListenerSelect:                return (AudioComponentMethod)au_add_prop_listener;
        case kAudioUnitRemovePropertyListenerSelect:             return (AudioComponentMethod)au_remove_prop_listener;
        case kAudioUnitRemovePropertyListenerWithUserDataSelect: return (AudioComponentMethod)au_remove_prop_listener_ud;
        case kAudioUnitAddRenderNotifySelect:                    return (AudioComponentMethod)au_add_render_notify;
        case kAudioUnitRemoveRenderNotifySelect:                 return (AudioComponentMethod)au_remove_render_notify;
        case kAudioUnitGetParameterSelect:                       return (AudioComponentMethod)au_get_param;
        case kAudioUnitSetParameterSelect:                       return (AudioComponentMethod)au_set_param;
        case kAudioUnitScheduleParametersSelect:                 return (AudioComponentMethod)au_schedule_params;
        case kAudioUnitRenderSelect:                             return (AudioComponentMethod)au_render;
        case kAudioUnitResetSelect:                              return (AudioComponentMethod)au_reset;
        case kMusicDeviceMIDIEventSelect:                        return with_midi ? (AudioComponentMethod)au_midi_event : NULL;
        case kMusicDeviceSysExSelect:                            return with_midi ? (AudioComponentMethod)au_sysex : NULL;
        case kMusicDeviceStartNoteSelect:                        return with_midi ? (AudioComponentMethod)au_start_note : NULL;
        case kMusicDeviceStopNoteSelect:                         return with_midi ? (AudioComponentMethod)au_stop_note : NULL;
        default:                                                 return NULL;
    }
}

static AudioComponentMethod au_lookup_fx(SInt16 selector)   { return au_lookup_common(selector, false); }
static AudioComponentMethod au_lookup_midi(SInt16 selector) { return au_lookup_common(selector, true); }

static AudioComponentPlugInInterface *create_au_instance(const AudioComponentDescription *desc, bool with_midi) {
    LbbAuInstance *inst = (LbbAuInstance *)calloc(1, sizeof(LbbAuInstance));
    if (!inst) return NULL;
    inst->iface.Open = au_open;
    inst->iface.Close = au_close;
    inst->iface.Lookup = with_midi ? au_lookup_midi : au_lookup_fx;
    inst->iface.reserved = NULL;
    inst->has_midi = with_midi;
    inst->comp_type = desc ? desc->componentType : (with_midi ? 'aumf' : 'aufx');
    inst->comp_subtype = desc ? desc->componentSubType : (with_midi ? 'LBBm' : 'LBBf');
    inst->comp_manu = desc ? desc->componentManufacturer : 'BldA';
    inst->in_fmt = default_asbd(48000.0, 2);
    inst->out_fmt = default_asbd(48000.0, 2);
    inst->max_frames = 4096;
    inst->should_allocate_buf = 1;
    inst->render_quality = 127;
    inst->in_place = 0; /* Out-of-place rendering (zero buffer aliasing) */
    inst->current_preset_num = 0;
    strncpy(inst->current_preset_name, g_presets[0].name, sizeof(inst->current_preset_name) - 1);

    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) {
        au_set_norm(inst, i, (float)lbb_param_default_norm((int32_t)i));
    }
    ensure_buffers(inst, inst->max_frames);
    return &inst->iface;
}

__attribute__((visibility("default")))
AudioComponentPlugInInterface *LittleBloodBoyAUFactory(const AudioComponentDescription *desc) {
    return create_au_instance(desc, false);
}

__attribute__((visibility("default")))
AudioComponentPlugInInterface *LittleBloodBoyAUMidiFactory(const AudioComponentDescription *desc) {
    return create_au_instance(desc, true);
}