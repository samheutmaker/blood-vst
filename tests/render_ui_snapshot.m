/* Instantiates the installed LittleBloodBoy AUv2 via AudioToolbox, fetches its
   kAudioUnitProperty_CocoaUI NSView via AUCocoaUIBase (exact Logic Pro path),
   sets realistic demo parameters, and renders a 2x Retina PNG snapshot. */
#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#include <stdio.h>

int main(int argc, char **argv) {
    const char *outPath = (argc > 1) ? argv[1] : "/private/var/folders/vw/1g_pms550ws9gq21jd679fd40000gn/T/opencode/lbb-ui-preview.png";
    @autoreleasepool {
        [NSApplication sharedApplication];

        AudioComponentDescription desc = { 'aufx', 'LBBf', 'BldA', 0, 0 };
        AudioComponent comp = AudioComponentFindNext(NULL, &desc);
        if (!comp) { fprintf(stderr, "AudioComponent not found\n"); return 1; }

        AudioUnit au = NULL;
        if (AudioComponentInstanceNew(comp, &au) != noErr) { fprintf(stderr, "InstanceNew failed\n"); return 2; }

        // Set expressive demo params: Pitch +7 st, Formant -3 st, Quantize mode, Drive 45%, Mix 85%
        AudioUnitSetParameter(au, 0, kAudioUnitScope_Global, 0, 7.0f, 0);
        AudioUnitSetParameter(au, 1, kAudioUnitScope_Global, 0, -3.0f, 0);
        AudioUnitSetParameter(au, 2, kAudioUnitScope_Global, 0, 0.0f, 0);
        AudioUnitSetParameter(au, 3, kAudioUnitScope_Global, 0, 1.0f, 0);
        AudioUnitSetParameter(au, 4, kAudioUnitScope_Global, 0, 45.0f, 0);
        AudioUnitSetParameter(au, 5, kAudioUnitScope_Global, 0, 85.0f, 0);

        AudioUnitCocoaViewInfo info;
        UInt32 sz = sizeof(info);
        if (AudioUnitGetProperty(au, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &info, &sz) != noErr) {
            fprintf(stderr, "GetProperty(CocoaUI) failed\n"); return 3;
        }

        NSURL *bundleURL = (__bridge_transfer NSURL *)info.mCocoaAUViewBundleLocation;
        NSString *clsName = (__bridge_transfer NSString *)info.mCocoaAUViewClass[0];
        NSBundle *bundle = [NSBundle bundleWithURL:bundleURL];
        [bundle load];
        Class factoryCls = [bundle classNamed:clsName];
        if (!factoryCls) { fprintf(stderr, "Factory class %s not found\n", clsName.UTF8String); return 4; }

        id<AUCocoaUIBase> factory = [[factoryCls alloc] init];
        NSView *view = [factory uiViewForAudioUnit:au withSize:NSMakeSize(640, 268)];
        if (!view) { fprintf(stderr, "uiViewForAudioUnit returned nil\n"); return 5; }

        NSRect bounds = view.bounds;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL
                          pixelsWide:(NSInteger)(bounds.size.width * 2)
                          pixelsHigh:(NSInteger)(bounds.size.height * 2)
                       bitsPerSample:8
                     samplesPerPixel:4
                            hasAlpha:YES
                            isPlanar:NO
                      colorSpaceName:NSCalibratedRGBColorSpace
                         bytesPerRow:0
                        bitsPerPixel:0];
        rep.size = bounds.size;

        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [NSGraphicsContext setCurrentContext:ctx];
        [view displayRectIgnoringOpacity:bounds inContext:ctx];
        [NSGraphicsContext restoreGraphicsState];

        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        [png writeToFile:[NSString stringWithUTF8String:outPath] atomically:YES];

        AudioComponentInstanceDispose(au);
        printf("Rendered Cocoa UI (%dx%d @2x) -> %s\n", (int)bounds.size.width, (int)bounds.size.height, outPath);
        return 0;
    }
}