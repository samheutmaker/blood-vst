#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#include <math.h>
#include <stdatomic.h>

/*
 * LittleBloodBoy Live AUv2 Host
 * Loads the REAL installed LittleBloodBoy.component ('aufx'/'LBBf'/'BldA'),
 * renders a rich 3-formant sung-vowel melody loop through the Audio Unit -> DefaultOutput,
 * and opens its real Model 74 Analog Studio Cocoa UI right on your desktop.
 */

static _Atomic int g_playing = 1;
static double g_sampleIdx = 0.0;
static double g_phase = 0.0;

static OSStatus vocalMelodyInputCb(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData
) {
    (void)inRefCon; (void)ioActionFlags; (void)inTimeStamp; (void)inBusNumber;
    const double sr = 48000.0;
    const int playing = atomic_load(&g_playing);

    /* Expressive 8-note vocal-range melody (A3, B3, C4, E4, D4, C4, B3, A3) with natural vibrato */
    static const double notesHz[8] = {
        220.00, 246.94, 261.63, 329.63, 293.66, 261.63, 246.94, 220.00
    };

    for (UInt32 i = 0; i < inNumberFrames; i++) {
        float sample = 0.0f;
        if (playing) {
            double sec = g_sampleIdx / sr;
            int step = ((int)(sec / 0.75)) % 8;
            double notePos = fmod(sec, 0.75) / 0.75;
            /* Gentle vocal breath envelope */
            double env = 1.0;
            if (notePos < 0.08) env = notePos / 0.08;
            else if (notePos > 0.85) env = (1.0 - notePos) / 0.15;
            env = fmax(0.0, fmin(1.0, env));

            /* Subtle 5.2 Hz vocal vibrato + slight pitch drift (great for testing Quantize & Robot!) */
            double f0 = notesHz[step] * (1.0 + 0.012 * sin(2.0 * M_PI * 5.2 * sec));
            g_phase += 2.0 * M_PI * f0 / sr;
            if (g_phase > 2.0 * M_PI * 1000.0) g_phase -= 2.0 * M_PI * 1000.0;

            /* 3-formant synthetic "ah/oo" vocal source (strong F1 ~ 550 Hz, F2 ~ 1300 Hz, F3 ~ 2600 Hz) */
            double s = 0.0;
            for (int h = 1; h <= 14; h++) {
                double fh = f0 * h;
                double d1 = (fh - 550.0) / 190.0;
                double d2 = (fh - 1350.0) / 310.0;
                double d3 = (fh - 2650.0) / 420.0;
                double formantGain = 0.25 + 1.0 * exp(-0.5 * d1 * d1)
                                          + 0.72 * exp(-0.5 * d2 * d2)
                                          + 0.32 * exp(-0.5 * d3 * d3);
                double amp = formantGain / pow((double)h, 0.85);
                s += amp * sin(g_phase * h);
            }
            sample = (float)(s * 0.16 * env);
        }
        for (UInt32 c = 0; c < ioData->mNumberBuffers; c++) {
            ((float *)ioData->mBuffers[c].mData)[i] = sample;
        }
        g_sampleIdx += 1.0;
    }
    return noErr;
}

@interface HostDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate> {
    AUGraph _graph;
    AudioUnit _fxAU;
    NSWindow *_win;
    NSButton *_playBtn;
}
@end

@implementation HostDelegate

- (void)togglePlay:(id)sender {
    (void)sender;
    int next = atomic_load(&g_playing) ? 0 : 1;
    atomic_store(&g_playing, next);
    [_playBtn setTitle:(next ? @"⏸ Pause Vocal Loop" : @"▶ Play Vocal Loop")];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;

    // 1. Build real Apple AUGraph: [Vocal Melody Callback] -> [LittleBloodBoy.component] -> [DefaultOutput]
    NewAUGraph(&_graph);

    AudioComponentDescription fxDesc = { 'aufx', 'LBBf', 'BldA', 0, 0 };
    AudioComponentDescription outDesc = {
        kAudioUnitType_Output, kAudioUnitSubType_DefaultOutput, kAudioUnitManufacturer_Apple, 0, 0
    };

    AUNode fxNode = 0, outNode = 0;
    AUGraphAddNode(_graph, &fxDesc, &fxNode);
    AUGraphAddNode(_graph, &outDesc, &outNode);
    AUGraphConnectNodeInput(_graph, fxNode, 0, outNode, 0);
    AUGraphOpen(_graph);

    AUGraphNodeInfo(_graph, fxNode, NULL, &_fxAU);

    // Match 48 kHz float32 non-interleaved stereo
    AudioStreamBasicDescription asbd = {0};
    asbd.mSampleRate = 48000.0;
    asbd.mFormatID = kAudioFormatLinearPCM;
    asbd.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    asbd.mBytesPerPacket = sizeof(float);
    asbd.mFramesPerPacket = 1;
    asbd.mBytesPerFrame = sizeof(float);
    asbd.mChannelsPerFrame = 2;
    asbd.mBitsPerChannel = 32;
    AudioUnitSetProperty(_fxAU, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &asbd, sizeof(asbd));
    AudioUnitSetProperty(_fxAU, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &asbd, sizeof(asbd));

    AURenderCallbackStruct cb = { vocalMelodyInputCb, NULL };
    AUGraphSetNodeInputCallback(_graph, fxNode, 0, &cb);

    // Start with a fun expressive default: Pitch +5 st, Formant -2 st, Quantize mode, Drive 35%, Mix 100%
    AudioUnitSetParameter(_fxAU, 0, kAudioUnitScope_Global, 0, 5.0f, 0);
    AudioUnitSetParameter(_fxAU, 1, kAudioUnitScope_Global, 0, -2.0f, 0);
    AudioUnitSetParameter(_fxAU, 2, kAudioUnitScope_Global, 0, 0.0f, 0);
    AudioUnitSetParameter(_fxAU, 3, kAudioUnitScope_Global, 0, 1.0f, 0);
    AudioUnitSetParameter(_fxAU, 4, kAudioUnitScope_Global, 0, 35.0f, 0);
    AudioUnitSetParameter(_fxAU, 5, kAudioUnitScope_Global, 0, 100.0f, 0);

    AUGraphInitialize(_graph);
    AUGraphStart(_graph);

    // 2. Load the REAL AUCocoaUIBase NSView from LittleBloodBoy.component
    AudioUnitCocoaViewInfo uiInfo;
    UInt32 sz = sizeof(uiInfo);
    AudioUnitGetProperty(_fxAU, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &uiInfo, &sz);
    NSURL *bundleURL = (__bridge_transfer NSURL *)uiInfo.mCocoaAUViewBundleLocation;
    NSString *clsName = (__bridge_transfer NSString *)uiInfo.mCocoaAUViewClass[0];
    NSBundle *bundle = [NSBundle bundleWithURL:bundleURL];
    [bundle load];
    Class factoryCls = [bundle classNamed:clsName];
    id<AUCocoaUIBase> factory = [[factoryCls alloc] init];
    NSView *auView = [factory uiViewForAudioUnit:_fxAU withSize:NSMakeSize(800, 450)];

    // 3. Present in a clean macOS desktop window with a slim top transport bar
    CGFloat barH = 36.0;
    NSRect winRect = NSMakeRect(0, 0, 800, 450 + barH);
    _win = [[NSWindow alloc] initWithContentRect:winRect
                                       styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable)
                                         backing:NSBackingStoreBuffered
                                           defer:NO];
    [_win setTitle:@"LittleBloodBoy — Live AUv2 Host (Blood DSP)"];
    [_win setDelegate:self];
    [_win setBackgroundColor:[NSColor colorWithCalibratedRed:0.08 green:0.07 blue:0.06 alpha:1.0]];

    NSView *root = [[NSView alloc] initWithFrame:winRect];
    [_win setContentView:root];

    [auView setFrame:NSMakeRect(0, 0, 800, 450)];
    [root addSubview:auView];

    _playBtn = [[NSButton alloc] initWithFrame:NSMakeRect(16, 455, 160, 26)];
    [_playBtn setTitle:@"⏸ Pause Vocal Loop"];
    [_playBtn setBezelStyle:NSBezelStyleRounded];
    [_playBtn setTarget:self];
    [_playBtn setAction:@selector(togglePlay:)];
    [root addSubview:_playBtn];

    NSTextField *hint = [NSTextField labelWithString:@"Live AUv2: BloodAudio LittleBloodBoy.component  •  Drag knobs, flip LINK, click FORMANT / PITCH / SCOPE"];
    [hint setFrame:NSMakeRect(190, 459, 596, 18)];
    [hint setTextColor:[NSColor colorWithCalibratedWhite:0.75 alpha:1.0]];
    [hint setFont:[NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium]];
    [root addSubview:hint];

    [_win center];
    [_win makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)windowWillClose:(NSNotification *)note {
    (void)note;
    if (_graph) {
        AUGraphStop(_graph);
        AUGraphUninitialize(_graph);
        AUGraphClose(_graph);
        DisposeAUGraph(_graph);
        _graph = NULL;
    }
    [NSApp terminate:nil];
}

@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        HostDelegate *del = [[HostDelegate alloc] init];
        [app setDelegate:del];
        [app run];
    }
    return 0;
}