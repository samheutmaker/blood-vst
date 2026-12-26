#ifndef LBB_UI_H
#define LBB_UI_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LBB_UI_WIDTH  800
#define LBB_UI_HEIGHT 450
#define LBB_NUM_PARAMS 7

/* Custom AUv2 global property ID for lock-free 60 fps DSP telemetry snapshots */
#define LBB_AU_PROP_TELEMETRY 64000

/* Mirrors alterboy_plugin_LbbTelemetry emitted by Blood --emit-header */
typedef struct LbbTelemetryC {
    float in_rms;
    float out_rms;
    float detected_hz;
    float target_hz;
    uint32_t voiced;
    float pitch_ratio;
    float formant_ratio;
    float env_in[32];
    float env_out[32];
    float scope_dry[128];
    float scope_wet[128];
} LbbTelemetryC;

typedef struct LbbUiCallbacks {
    void *ctx;
    float (*get_param_norm)(void *ctx, uint32_t param_id);
    void (*begin_edit)(void *ctx, uint32_t param_id);
    void (*perform_edit)(void *ctx, uint32_t param_id, float norm_value);
    void (*end_edit)(void *ctx, uint32_t param_id);
    void (*get_telemetry)(void *ctx, LbbTelemetryC *out_tele);
} LbbUiCallbacks;

void *lbb_ui_attach_to_nsview(void *parent_nsview, LbbUiCallbacks cb);
void  lbb_ui_detach_view(void *view_ptr);
void  lbb_ui_resize_view(void *view_ptr, int32_t width, int32_t height);
int32_t lbb_au_fill_cocoa_ui_info(void *out_info_ptr);

#ifdef __cplusplus
}
#endif

#endif /* LBB_UI_H */