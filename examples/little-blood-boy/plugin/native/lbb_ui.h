#ifndef LBB_UI_H
#define LBB_UI_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LBB_UI_WIDTH  640
#define LBB_UI_HEIGHT 268
#define LBB_NUM_PARAMS 7

typedef struct LbbUiCallbacks {
    void *ctx;
    float (*get_param_norm)(void *ctx, uint32_t param_id);
    void (*begin_edit)(void *ctx, uint32_t param_id);
    void (*perform_edit)(void *ctx, uint32_t param_id, float norm_value);
    void (*end_edit)(void *ctx, uint32_t param_id);
} LbbUiCallbacks;

/* Creates an embedded NSView* (retained) for VST3 IPlugView and attaches it to parent_nsview. */
void *lbb_ui_attach_to_nsview(void *parent_nsview, LbbUiCallbacks cb);

/* Detaches and releases a view created by lbb_ui_attach_to_nsview. */
void lbb_ui_detach_view(void *view_ptr);

/* Updates view frame size (for IPlugView::onSize). */
void lbb_ui_resize_view(void *view_ptr, int32_t width, int32_t height);

/* Helper used by AUv2 kAudioUnitProperty_CocoaUI to return bundle URL + factory class name. */
int32_t lbb_au_fill_cocoa_ui_info(void *out_info_ptr);

#ifdef __cplusplus
}
#endif

#endif /* LBB_UI_H */