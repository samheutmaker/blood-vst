/* Instantiates the installed LittleBloodBoy AUv2 via AudioToolbox, renders real 220 Hz
   vocal-harmonic audio through the Blood DSP engine so live VU meters, YIN pitch tracking,
   and 32-band cepstral formant envelopes populate, then snaps the 800x450 @2x Cocoa UI! */
#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#include <stdio.h>
#include <math.h>

static double g_phase = 0.0;

static OSStatus vocalHarmonicInputCb(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData
) {
    (void)inRefCon; (void)ioActionFlags; (void)inTimeStamp; (void)inBusNumber;
    const double sr = 48000.0;
    for (UInt32 i = 0; i < inNumberFrames; i++) {
        double t = g_phase / sr;
        // Rich synthetic vowel ("ah" @ A3 = 220 Hz with F1 ~ 440Hz, F2 ~ 1320Hz, F3 ~ 2640Hz)
        double s = 0.14 * sin(2.0 * M_PI * 220.0 * t)
                 + 0.38 * sin(2.0 * M_PI * 440.0 * t)
                 + 0.14 * sin(2.0 * M_PI * 660.0 * t)
                 + 0.05 * sin(2.0 * M_PI * 880.0 * t)
                 + 0.16 * sin(2.0 * M_PI * 1100.0 * t)
                 + 0.30 * sin(2.0 * M_PI * 1320.0 * t)
                 + 0.14 * sin(2.0 * M_PI * 1540.0 * t)
                 + 0.04 * sin(2.0 * M_PI * 1980.0 * t)
                 + 0.14 * sin(2.0 * M_PI * 2640.0 * t)
                 + 0.06 * sin(2.0 * M_PI * 3080.0 * t);
        for (UInt32 c = 0; c < ioData->mNumberBuffers; c++) {
            ((float *)ioData->mBuffers[c].mData)[i] = (float)s;
        }
        g_phase += 1.0;
    }
    return noErr;
}

int main(int argc, char **argv) {
    const char *outPath = (argc > 1) ? argv[1] : "docs/little-blood-boy-ui.png";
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

        AURenderCallbackStruct cb = { vocalHarmonicInputCb, NULL };
        AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof(cb));
        AudioUnitInitialize(au);

        // Render 24 blocks of 512 frames (~256 ms) through Blood's DSP so VU/YIN/Formant telemetry settles!
        float outL[512], outR[512];
        struct { UInt32 n; AudioBuffer b[2]; } abl;
        abl.n = 2;
        abl.b[0].mNumberChannels = 1; abl.b[0].mDataByteSize = sizeof(outL); abl.b[0].mData = outL;
        abl.b[1].mNumberChannels = 1; abl.b[1].mDataByteSize = sizeof(outR); abl.b[1].mData = outR;
        AudioTimeStamp ts; memset(&ts, 0, sizeof(ts));
        ts.mFlags = kAudioTimeStampSampleTimeValid;
        for (int blk = 0; blk < 24; blk++) {
            AudioUnitRenderActionFlags flags = 0;
            ts.mSampleTime = blk * 512.0;
            AudioUnitRender(au, &flags, &ts, 0, 512, (AudioBufferList *)&abl);
        }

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
        id<AUCocoaUIBase> factory = [[factoryCls alloc] init];
        NSView *view = [factory uiViewForAudioUnit:au withSize:NSMakeSize(800, 450)];

        // Pump 10 poll cycles so VU analog ballistics settle cleanly onto live signal level!
        SEL pollSel = NSSelectorFromString(@"pollHostAndTelemetry");
        if ([view respondsToSelector:pollSel]) {
            for (int k = 0; k < 14; k++) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                [view performSelector:pollSel];
#pragma clang diagnostic pop
            }
        }

        NSRect bounds = view.bounds;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL
                          pixelsWide:(NSInteger)(bounds.size.width * 2)
                          pixelsHigh:(NSInteger)(bounds.size.height * 2)
                       bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                      colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        rep.size = bounds.size;

        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [NSGraphicsContext setCurrentContext:ctx];
        [view displayRectIgnoringOpacity:bounds inContext:ctx];
        [NSGraphicsContext restoreGraphicsState];

        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        [png writeToFile:[NSString stringWithUTF8String:outPath] atomically:YES];

        AudioUnitUninitialize(au);
        AudioComponentInstanceDispose(au);
        printf("Rendered LIVE audio-driven Model 74 Cocoa UI (%dx%d @2x) -> %s\n", (int)bounds.size.width, (int)bounds.size.height, outPath);
        return 0;
    }
}