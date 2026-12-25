#include <stdint.h>
#include <stddef.h>

/*
 * Minimal host-owned COM vtable trampolines for Blood 0.0.20.
 * Blood's @export/@c_fn cannot invoke @indirect extern services directly,
 * so these 1-line C helpers dispatch through Steinberg host-owned COM vtables:
 *   FUnknown, IBStream, IParameterChanges, IParamValueQueue, IEventList,
 *   IComponentHandler, IPlugFrame.
 */

typedef int32_t tresult;
typedef uint32_t uint32;
typedef int32_t int32;
typedef int64_t int64;
typedef double ParamValue;
typedef uint32_t ParamID;

/* FUnknown vtable layout */
typedef struct {
    tresult (*queryInterface)(void* self, const uint8_t iid[16], void** obj);
    uint32 (*addRef)(void* self);
    uint32 (*release)(void* self);
} FUnknownVtbl;

typedef struct {
    const FUnknownVtbl* vtbl;
} FUnknownObj;

uint32 vst3_host_unknown_add_ref(void* obj) {
    if (!obj) return 0;
    return ((FUnknownObj*)obj)->vtbl->addRef(obj);
}

uint32 vst3_host_unknown_release(void* obj) {
    if (!obj) return 0;
    return ((FUnknownObj*)obj)->vtbl->release(obj);
}

/* IBStream vtable layout */
typedef struct {
    tresult (*queryInterface)(void* self, const uint8_t iid[16], void** obj);
    uint32 (*addRef)(void* self);
    uint32 (*release)(void* self);
    tresult (*read)(void* self, void* buffer, int32 numBytes, int32* numBytesRead);
    tresult (*write)(void* self, void* buffer, int32 numBytes, int32* numBytesWritten);
    tresult (*seek)(void* self, int64 pos, int32 mode, int64* result);
    tresult (*tell)(void* self, int64* pos);
} IBStreamVtbl;

typedef struct {
    const IBStreamVtbl* vtbl;
} IBStreamObj;

tresult vst3_host_bstream_read(void* stream, uint8_t* buffer, int32 num_bytes, int32* out_read) {
    if (!stream) return 2;
    return ((IBStreamObj*)stream)->vtbl->read(stream, buffer, num_bytes, out_read);
}

tresult vst3_host_bstream_write(void* stream, const uint8_t* buffer, int32 num_bytes, int32* out_written) {
    if (!stream) return 2;
    return ((IBStreamObj*)stream)->vtbl->write(stream, (void*)buffer, num_bytes, out_written);
}

tresult vst3_host_bstream_seek(void* stream, int64 pos, int32 mode, int64* out_pos) {
    if (!stream) return 2;
    return ((IBStreamObj*)stream)->vtbl->seek(stream, pos, mode, out_pos);
}

tresult vst3_host_bstream_tell(void* stream, int64* out_pos) {
    if (!stream) return 2;
    return ((IBStreamObj*)stream)->vtbl->tell(stream, out_pos);
}

/* IParameterChanges & IParamValueQueue */
typedef struct {
    tresult (*queryInterface)(void* self, const uint8_t iid[16], void** obj);
    uint32 (*addRef)(void* self);
    uint32 (*release)(void* self);
    ParamID (*getParameterId)(void* self);
    int32 (*getPointCount)(void* self);
    tresult (*getPoint)(void* self, int32 index, int32* sampleOffset, ParamValue* value);
    tresult (*addPoint)(void* self, int32 sampleOffset, ParamValue value, int32* index);
} IParamValueQueueVtbl;

typedef struct {
    const IParamValueQueueVtbl* vtbl;
} IParamValueQueueObj;

typedef struct {
    tresult (*queryInterface)(void* self, const uint8_t iid[16], void** obj);
    uint32 (*addRef)(void* self);
    uint32 (*release)(void* self);
    int32 (*getParameterCount)(void* self);
    void* (*getParameterData)(void* self, int32 index);
    void* (*addParameterData)(void* self, const ParamID* id, int32* index);
} IParameterChangesVtbl;

typedef struct {
    const IParameterChangesVtbl* vtbl;
} IParameterChangesObj;

int32 vst3_host_param_changes_count(void* changes) {
    if (!changes) return 0;
    return ((IParameterChangesObj*)changes)->vtbl->getParameterCount(changes);
}

void* vst3_host_param_changes_data(void* changes, int32 index) {
    if (!changes) return NULL;
    return ((IParameterChangesObj*)changes)->vtbl->getParameterData(changes, index);
}

ParamID vst3_host_param_queue_id(void* queue) {
    if (!queue) return 0;
    return ((IParamValueQueueObj*)queue)->vtbl->getParameterId(queue);
}

int32 vst3_host_param_queue_count(void* queue) {
    if (!queue) return 0;
    return ((IParamValueQueueObj*)queue)->vtbl->getPointCount(queue);
}

tresult vst3_host_param_queue_point(void* queue, int32 index, int32* out_offset, double* out_value) {
    if (!queue) return 2;
    return ((IParamValueQueueObj*)queue)->vtbl->getPoint(queue, index, out_offset, out_value);
}

/* IEventList (Steinberg::Vst::Event) */
typedef struct {
    int16_t channel;
    int16_t pitch;
    float tuning;
    float velocity;
    int32_t length;
    int32_t noteId;
} VstNoteOnEvent;

typedef struct {
    int16_t channel;
    int16_t pitch;
    float velocity;
    int32_t noteId;
    float tuning;
} VstNoteOffEvent;

typedef struct {
    uint32_t size;
    uint32_t type;
    const uint8_t* bytes;
} VstDataEvent;

typedef struct {
    int32_t busIndex;
    int32_t sampleOffset;
    double ppqPosition;
    uint16_t flags;
    uint16_t type;
    union {
        VstNoteOnEvent noteOn;
        VstNoteOffEvent noteOff;
        VstDataEvent data;
        uint8_t raw[24];
    };
} VstEventC;

typedef struct {
    tresult (*queryInterface)(void* self, const uint8_t iid[16], void** obj);
    uint32 (*addRef)(void* self);
    uint32 (*release)(void* self);
    int32 (*getEventCount)(void* self);
    tresult (*getEvent)(void* self, int32 index, VstEventC* e);
    tresult (*addEvent)(void* self, VstEventC* e);
} IEventListVtbl;

typedef struct {
    const IEventListVtbl* vtbl;
} IEventListObj;

int32 vst3_host_event_list_count(void* list) {
    if (!list) return 0;
    return ((IEventListObj*)list)->vtbl->getEventCount(list);
}

/*
 * Reads event `index` and unpacks NoteOn (type=0) or NoteOff (type=1).
 * Returns event type (0 = NoteOn, 1 = NoteOff), or -1 for other/error.
 */
int32 vst3_host_event_list_get_note(
    void* list,
    int32 index,
    int32* out_sample_offset,
    int32* out_channel,
    int32* out_pitch,
    float* out_velocity
) {
    if (!list) return -1;
    VstEventC ev;
    ev.type = 0xFFFF;
    tresult r = ((IEventListObj*)list)->vtbl->getEvent(list, index, &ev);
    if (r != 0) return -1;
    if (out_sample_offset) *out_sample_offset = ev.sampleOffset;
    if (ev.type == 0) {
        if (out_channel) *out_channel = ev.noteOn.channel;
        if (out_pitch) *out_pitch = ev.noteOn.pitch;
        if (out_velocity) *out_velocity = ev.noteOn.velocity;
        return 0;
    } else if (ev.type == 1) {
        if (out_channel) *out_channel = ev.noteOff.channel;
        if (out_pitch) *out_pitch = ev.noteOff.pitch;
        if (out_velocity) *out_velocity = ev.noteOff.velocity;
        return 1;
    }
    return -1;
}

/* IComponentHandler */
typedef struct {
    tresult (*queryInterface)(void* self, const uint8_t iid[16], void** obj);
    uint32 (*addRef)(void* self);
    uint32 (*release)(void* self);
    tresult (*beginEdit)(void* self, ParamID id);
    tresult (*performEdit)(void* self, ParamID id, ParamValue valueNormalized);
    tresult (*endEdit)(void* self, ParamID id);
    tresult (*restartComponent)(void* self, int32 flags);
} IComponentHandlerVtbl;

typedef struct {
    const IComponentHandlerVtbl* vtbl;
} IComponentHandlerObj;

tresult vst3_host_handler_begin_edit(void* handler, ParamID id) {
    if (!handler) return 0;
    return ((IComponentHandlerObj*)handler)->vtbl->beginEdit(handler, id);
}

tresult vst3_host_handler_perform_edit(void* handler, ParamID id, double value_norm) {
    if (!handler) return 0;
    return ((IComponentHandlerObj*)handler)->vtbl->performEdit(handler, id, value_norm);
}

tresult vst3_host_handler_end_edit(void* handler, ParamID id) {
    if (!handler) return 0;
    return ((IComponentHandlerObj*)handler)->vtbl->endEdit(handler, id);
}

tresult vst3_host_handler_restart(void* handler, int32 flags) {
    if (!handler) return 0;
    return ((IComponentHandlerObj*)handler)->vtbl->restartComponent(handler, flags);
}

/* IPlugFrame */
typedef struct {
    int32_t left;
    int32_t top;
    int32_t right;
    int32_t bottom;
} ViewRectC;

typedef struct {
    tresult (*queryInterface)(void* self, const uint8_t iid[16], void** obj);
    uint32 (*addRef)(void* self);
    uint32 (*release)(void* self);
    tresult (*resizeView)(void* self, void* view, ViewRectC* newSize);
} IPlugFrameVtbl;

typedef struct {
    const IPlugFrameVtbl* vtbl;
} IPlugFrameObj;

tresult vst3_host_frame_resize(void* frame, void* view, int32 left, int32 top, int32 right, int32 bottom) {
    if (!frame) return 0;
    ViewRectC r = { left, top, right, bottom };
    return ((IPlugFrameObj*)frame)->vtbl->resizeView(frame, view, &r);
}