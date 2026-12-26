#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#import <math.h>
#import <string.h>
#import "lbb_ui.h"

/*
 * LittleBloodBoy — Model 74 Analog Studio Faceplate (Finalist C)
 * Shared across Steinberg VST3 (IPlugView "NSView") and Apple AUv2 (AUCocoaUIBase).
 *
 * Features:
 *   - Oiled walnut cabinet cheeks with woodgrain & antique brass inner trim
 *   - Matte espresso anodized faceplate with slotted corner chassis screws
 *   - Fraunces/Georgia italic serif nameplate, clickable PROG preset plaque & crimson PILOT jewel
 *   - Twin incandescent cream-parchment backlit analog VU meters with realistic VU ballistics
 *   - Recessed curved-bezel P3 Amber Phosphor CRT with clickable FORMANT / PITCH / SCOPE live modes
 *   - Scalloped fluted bakelite knobs with brushed silver caps & cream-ink radial dial scales
 *   - Chrome bat-handle LINK toggle switch & cream bakelite chicken-head 3-way MODE rotary switch
 *   - Live 60 fps lock-free telemetry polled from Blood's zero-allocation DSP engine
 */

enum {
    PID_PITCH   = 0,
    PID_FORMANT = 1,
    PID_LINK    = 2,
    PID_MODE    = 3,
    PID_DRIVE   = 4,
    PID_MIX     = 5,
    PID_BYPASS  = 6,
};

enum {
    CRT_FORMANT = 0,
    CRT_PITCH   = 1,
    CRT_SCOPE   = 2,
};

#define PITCH_HIST_LEN 64

typedef struct {
    const char *label;
    float norm[LBB_NUM_PARAMS];
} UiPreset;

static const UiPreset g_ui_presets[5] = {
    { "01 · CLEAN",      { 0.50f, 0.50f, 0.0f, 0.0f, 0.00f, 1.00f, 0.0f } },
    { "02 · CHIPMUNK",   { 1.00f, 0.75f, 0.0f, 0.0f, 0.15f, 1.00f, 0.0f } },
    { "03 · MONSTER",    { 0.00f, 0.20f, 0.0f, 0.0f, 0.45f, 1.00f, 0.0f } },
    { "04 · QUANTIZE",   { 0.50f, 0.58f, 0.0f, 0.5f, 0.20f, 1.00f, 0.0f } },
    { "05 · ROBOT",      { 0.50f, 0.42f, 0.0f, 1.0f, 0.55f, 1.00f, 0.0f } },
};

static NSColor *rgbHex(uint32_t hex, CGFloat alpha) {
    return [NSColor colorWithCalibratedRed:((hex >> 16) & 0xFF) / 255.0
                                     green:((hex >> 8) & 0xFF) / 255.0
                                      blue:(hex & 0xFF) / 255.0
                                     alpha:alpha];
}

static NSString *hzToNoteName(float hz) {
    if (hz < 30.0f || hz > 4000.0f || !isfinite(hz)) return @"--";
    static const char *names[12] = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" };
    int midi = (int)lroundf(69.0f + 12.0f * log2f(hz / 440.0f));
    if (midi < 0) midi = 0;
    if (midi > 127) midi = 127;
    int note = midi % 12;
    int oct = (midi / 12) - 1;
    return [NSString stringWithFormat:@"%s%d", names[note], oct];
}

static float au_plain_to_norm(uint32_t pid, float plain) {
    switch (pid) {
        case PID_PITCH:
        case PID_FORMANT: return fminf(1.0f, fmaxf(0.0f, (plain + 12.0f) / 24.0f));
        case PID_LINK:
        case PID_BYPASS:  return plain >= 0.5f ? 1.0f : 0.0f;
        case PID_MODE:    return fminf(1.0f, fmaxf(0.0f, roundf(plain) / 2.0f));
        case PID_DRIVE:
        case PID_MIX:     return fminf(1.0f, fmaxf(0.0f, plain / 100.0f));
        default:          return fminf(1.0f, fmaxf(0.0f, plain));
    }
}

static float au_norm_to_plain(uint32_t pid, float norm) {
    float n = fminf(1.0f, fmaxf(0.0f, norm));
    switch (pid) {
        case PID_PITCH:
        case PID_FORMANT: return -12.0f + n * 24.0f;
        case PID_LINK:
        case PID_BYPASS:  return n >= 0.5f ? 1.0f : 0.0f;
        case PID_MODE:    return roundf(n * 2.0f);
        case PID_DRIVE:
        case PID_MIX:     return n * 100.0f;
        default:          return n;
    }
}

static float default_norm_for(uint32_t pid) {
    switch (pid) {
        case PID_PITCH:   return 0.5f;
        case PID_FORMANT: return 0.5f;
        case PID_LINK:    return 0.0f;
        case PID_MODE:    return 0.0f;
        case PID_DRIVE:   return 0.0f;
        case PID_MIX:     return 1.0f;
        case PID_BYPASS:  return 0.0f;
        default:          return 0.0f;
    }
}

@interface LbbFaceplateView : NSView {
    LbbUiCallbacks _cb;
    AudioUnit _au;
    BOOL _isAU;
    float _vals[LBB_NUM_PARAMS];
    NSTimer *_pollTimer;

    // Live 60 fps telemetry & smooth analog ballistics
    LbbTelemetryC _tele;
    float _vuInSmooth;    // 0..1 normalized meter deflection (-20 dB .. +3 dB)
    float _vuOutSmooth;
    float _pitchHistIn[PITCH_HIST_LEN];
    float _pitchHistOut[PITCH_HIST_LEN];
    int _pitchHistHead;
    BOOL _hasLiveAudio;

    // UI local state
    int _crtMode;         // CRT_FORMANT / CRT_PITCH / CRT_SCOPE
    int _presetIdx;

    // Interaction state
    int _dragParam;
    NSPoint _dragStartPt;
    float _dragStartVal;
    BOOL _dragging;

    // Hit rects (flipped top-left coordinates)
    NSRect _presetRect;
    NSRect _pilotRect;
    NSRect _crtTabRect[3];
    NSRect _knobPitch;
    NSRect _toggleLink;
    NSRect _knobFormant;
    NSRect _modeDialRect;
    NSRect _modeLabelRect[3];
    NSRect _knobDrive;
    NSRect _knobMix;
}
- (instancetype)initWithFrame:(NSRect)frame callbacks:(LbbUiCallbacks)cb;
- (instancetype)initWithFrame:(NSRect)frame audioUnit:(AudioUnit)au;
- (void)stopPolling;
- (void)setCrtModeForSnapshot:(int)mode;
@end

@implementation LbbFaceplateView

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }

- (void)setupLayout {
    _presetRect       = NSMakeRect(508, 17, 148, 28);
    _pilotRect        = NSMakeRect(666, 16, 74, 30);

    _crtTabRect[0]    = NSMakeRect(228, 76, 62, 19);
    _crtTabRect[1]    = NSMakeRect(295, 76, 46, 19);
    _crtTabRect[2]    = NSMakeRect(346, 76, 46, 19);

    _knobPitch        = NSMakeRect(62,  270, 114, 114);
    _toggleLink       = NSMakeRect(190, 290, 54, 84);
    _knobFormant      = NSMakeRect(256, 270, 114, 114);

    _modeDialRect     = NSMakeRect(422, 296, 108, 108);
    _modeLabelRect[0] = NSMakeRect(408, 296, 44, 24);
    _modeLabelRect[1] = NSMakeRect(444, 266, 64, 24);
    _modeLabelRect[2] = NSMakeRect(500, 296, 44, 24);

    _knobDrive        = NSMakeRect(574, 292, 82, 82);
    _knobMix          = NSMakeRect(662, 292, 82, 82);
}

- (void)commonInit {
    [self setupLayout];
    memset(&_tele, 0, sizeof(_tele));
    _tele.pitch_ratio = 1.0f;
    _tele.formant_ratio = 1.0f;
    _vuInSmooth = 0.0f;
    _vuOutSmooth = 0.0f;
    _pitchHistHead = 0;
    _hasLiveAudio = NO;
    _crtMode = CRT_FORMANT;
    _presetIdx = 0;
    _dragParam = -1;
    _dragging = NO;

    for (int i = 0; i < LBB_NUM_PARAMS; i++) _vals[i] = default_norm_for((uint32_t)i);
    for (int i = 0; i < PITCH_HIST_LEN; i++) {
        _pitchHistIn[i] = 57.0f;  // A3
        _pitchHistOut[i] = 57.0f;
    }

    [self pollHostAndTelemetry];
    _pollTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 60.0)
                                                  target:self
                                                selector:@selector(onPollTimer:)
                                                userInfo:nil
                                                 repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_pollTimer forMode:NSRunLoopCommonModes];
}

- (instancetype)initWithFrame:(NSRect)frame callbacks:(LbbUiCallbacks)cb {
    self = [super initWithFrame:frame];
    if (self) { _cb = cb; _isAU = NO; _au = NULL; [self commonInit]; }
    return self;
}

- (instancetype)initWithFrame:(NSRect)frame audioUnit:(AudioUnit)au {
    self = [super initWithFrame:frame];
    if (self) { memset(&_cb, 0, sizeof(_cb)); _isAU = YES; _au = au; [self commonInit]; }
    return self;
}

- (void)setCrtModeForSnapshot:(int)mode {
    _crtMode = mode;
    [self pollHostAndTelemetry];
    [self setNeedsDisplay:YES];
}

- (void)stopPolling {
    if (_pollTimer) { [_pollTimer invalidate]; _pollTimer = nil; }
}

- (void)dealloc { [self stopPolling]; }

- (float)readHostParam:(uint32_t)pid {
    if (_isAU && _au) {
        AudioUnitParameterValue v = 0.0f;
        if (AudioUnitGetParameter(_au, pid, kAudioUnitScope_Global, 0, &v) == noErr) {
            return au_plain_to_norm(pid, v);
        }
        return _vals[pid];
    } else if (_cb.get_param_norm) {
        return _cb.get_param_norm(_cb.ctx, pid);
    }
    return _vals[pid];
}

- (void)beginHostEdit:(uint32_t)pid {
    if (!_isAU && _cb.begin_edit) _cb.begin_edit(_cb.ctx, pid);
}

- (void)writeHostParam:(uint32_t)pid norm:(float)norm {
    float clamped = fminf(1.0f, fmaxf(0.0f, norm));
    _vals[pid] = clamped;
    if (_isAU && _au) {
        AudioUnitParameterValue plain = au_norm_to_plain(pid, clamped);
        AudioUnitSetParameter(_au, pid, kAudioUnitScope_Global, 0, plain, 0);
        AudioUnitParameter p = { _au, pid, kAudioUnitScope_Global, 0 };
        AUParameterListenerNotify(NULL, NULL, &p);
    } else if (_cb.perform_edit) {
        _cb.perform_edit(_cb.ctx, pid, clamped);
    }
}

- (void)endHostEdit:(uint32_t)pid {
    if (!_isAU && _cb.end_edit) _cb.end_edit(_cb.ctx, pid);
}

static float rmsToVuDeflection(float rms) {
    if (rms <= 1.0e-5f) return 0.0f;
    float db = 20.0f * log10f(rms) + 3.0f; /* 0 VU ~ -3 dBFS RMS */
    /* Map -20 dB .. +3 dB into 0.0 .. 1.0 */
    return fminf(1.0f, fmaxf(0.0f, (db + 20.0f) / 23.0f));
}

- (void)pollHostAndTelemetry {
    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) {
        if (_dragging && (int)i == _dragParam) continue;
        _vals[i] = [self readHostParam:i];
    }

    LbbTelemetryC fresh;
    memset(&fresh, 0, sizeof(fresh));
    BOOL gotTele = NO;
    if (_isAU && _au) {
        UInt32 sz = sizeof(fresh);
        if (AudioUnitGetProperty(_au, LBB_AU_PROP_TELEMETRY, kAudioUnitScope_Global, 0, &fresh, &sz) == noErr) {
            gotTele = YES;
        }
    } else if (_cb.get_telemetry) {
        _cb.get_telemetry(_cb.ctx, &fresh);
        gotTele = YES;
    }

    if (gotTele) {
        _tele = fresh;
        float targetIn = rmsToVuDeflection(fresh.in_rms);
        float targetOut = rmsToVuDeflection(fresh.out_rms);
        if (fresh.in_rms > 1.0e-4f || fresh.out_rms > 1.0e-4f) _hasLiveAudio = YES;

        // Authentic analog VU needle ballistics (faster rise, warm damped fall)
        float kIn  = (targetIn  > _vuInSmooth)  ? 0.28f : 0.10f;
        float kOut = (targetOut > _vuOutSmooth) ? 0.28f : 0.10f;
        _vuInSmooth  += kIn  * (targetIn  - _vuInSmooth);
        _vuOutSmooth += kOut * (targetOut - _vuOutSmooth);

        if (fresh.voiced && fresh.detected_hz > 40.0f) {
            float mIn  = 69.0f + 12.0f * log2f(fresh.detected_hz / 440.0f);
            float mOut = 69.0f + 12.0f * log2f(fmaxf(20.0f, fresh.target_hz) / 440.0f);
            _pitchHistIn[_pitchHistHead] = mIn;
            _pitchHistOut[_pitchHistHead] = mOut;
            _pitchHistHead = (_pitchHistHead + 1) % PITCH_HIST_LEN;
        }
    }
    [self setNeedsDisplay:YES];
}

- (void)onPollTimer:(NSTimer *)t { (void)t; [self pollHostAndTelemetry]; }

// ---------------------------------------------------------------------------
// Hardware Drawing Primitives (Finalist C — 1974 Analog Studio)
// ---------------------------------------------------------------------------

- (void)drawWalnutCheek:(NSRect)r isRight:(BOOL)isRight {
    NSGradient *wood = [[NSGradient alloc] initWithColorsAndLocations:
        rgbHex(isRight ? 0x211007 : 0x2A160A, 1.0), 0.0,
        rgbHex(isRight ? 0x4B2B15 : 0x633B20, 1.0), 0.45,
        rgbHex(isRight ? 0x633B20 : 0x4B2B15, 1.0), 0.80,
        rgbHex(isRight ? 0x2A160A : 0x211007, 1.0), 1.0,
        nil];
    [wood drawInRect:r angle:0];

    // Subtle organic woodgrain streaks
    CGFloat x0 = r.origin.x;
    NSBezierPath *g1 = [NSBezierPath bezierPath];
    [g1 moveToPoint:NSMakePoint(x0 + 5, 0)];
    [g1 curveToPoint:NSMakePoint(x0 + 6, r.size.height)
       controlPoint1:NSMakePoint(x0 + 8, r.size.height * 0.3)
       controlPoint2:NSMakePoint(x0 + 3, r.size.height * 0.7)];
    [rgbHex(0x1E0F06, 0.48) setStroke];
    [g1 setLineWidth:1.6];
    [g1 stroke];

    NSBezierPath *g2 = [NSBezierPath bezierPath];
    [g2 moveToPoint:NSMakePoint(x0 + 12, 0)];
    [g2 curveToPoint:NSMakePoint(x0 + 13, r.size.height)
       controlPoint1:NSMakePoint(x0 + 15, r.size.height * 0.35)
       controlPoint2:NSMakePoint(x0 + 9, r.size.height * 0.72)];
    [rgbHex(0x855331, 0.36) setStroke];
    [g2 setLineWidth:2.1];
    [g2 stroke];

    NSBezierPath *g3 = [NSBezierPath bezierPath];
    [g3 moveToPoint:NSMakePoint(x0 + 18, 0)];
    [g3 curveToPoint:NSMakePoint(x0 + 17, r.size.height)
       controlPoint1:NSMakePoint(x0 + 16, r.size.height * 0.4)
       controlPoint2:NSMakePoint(x0 + 20, r.size.height * 0.75)];
    [rgbHex(0x1A0D05, 0.42) setStroke];
    [g3 setLineWidth:1.3];
    [g3 stroke];

    // Chamfered 2pt antique brass inner trim
    CGFloat trimX = isRight ? r.origin.x : NSMaxX(r) - 2.0;
    [rgbHex(0x8A6B43, 1.0) setFill];
    NSRectFill(NSMakeRect(trimX, 0, 2.0, r.size.height));
}

- (void)drawSlottedScrewAt:(NSPoint)c angleDeg:(CGFloat)deg {
    CGFloat r = 6.5;
    NSBezierPath *outer = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - r, c.y - r, r * 2, r * 2)];
    [rgbHex(0x4A4136, 1.0) setFill];
    [outer fill];
    [rgbHex(0x1A1510, 1.0) setStroke];
    [outer setLineWidth:1.0];
    [outer stroke];

    NSBezierPath *head = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 4.8, c.y - 4.8, 9.6, 9.6)];
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:rgbHex(0x857560, 1.0) endingColor:rgbHex(0x4A4034, 1.0)];
    [g drawInBezierPath:head angle:135];

    CGFloat rad = deg * M_PI / 180.0;
    NSBezierPath *slot = [NSBezierPath bezierPath];
    [slot moveToPoint:NSMakePoint(c.x - cos(rad) * 3.8, c.y - sin(rad) * 3.8)];
    [slot lineToPoint:NSMakePoint(c.x + cos(rad) * 3.8, c.y + sin(rad) * 3.8)];
    [rgbHex(0x1B1611, 1.0) setStroke];
    [slot setLineWidth:1.6];
    [slot setLineCapStyle:NSLineCapStyleRound];
    [slot stroke];
}

- (void)drawPilotJewelAt:(NSPoint)c active:(BOOL)active {
    // Brass bezel collar
    NSBezierPath *rim = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 9.5, c.y - 9.5, 19, 19)];
    [rgbHex(0x5A4B3A, 1.0) setFill];
    [rim fill];
    [rgbHex(0x1E1710, 1.0) setStroke];
    [rim setLineWidth:1.2];
    [rim stroke];

    // Warm outer halo when active
    if (active) {
        NSBezierPath *halo = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 13, c.y - 13, 26, 26)];
        [rgbHex(0xFF451C, 0.22) setFill];
        [halo fill];
    }

    NSBezierPath *gem = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - 7.0, c.y - 7.0, 14, 14)];
    NSGradient *g = active
        ? [[NSGradient alloc] initWithColorsAndLocations:
            rgbHex(0xFFE6B8, 1.0), 0.0,
            rgbHex(0xFF592B, 1.0), 0.35,
            rgbHex(0xB81D13, 1.0), 0.78,
            rgbHex(0x4A0905, 1.0), 1.0, nil]
        : [[NSGradient alloc] initWithColorsAndLocations:
            rgbHex(0x6E2C24, 1.0), 0.0,
            rgbHex(0x3D1511, 1.0), 0.6,
            rgbHex(0x1C0806, 1.0), 1.0, nil];
    [g drawInBezierPath:gem relativeCenterPosition:NSMakePoint(-0.22, -0.22)];

    // Diamond glass facet glint
    NSBezierPath *facet = [NSBezierPath bezierPath];
    [facet moveToPoint:NSMakePoint(c.x, c.y - 5.2)];
    [facet lineToPoint:NSMakePoint(c.x + 3.8, c.y)];
    [facet lineToPoint:NSMakePoint(c.x, c.y + 5.2)];
    [facet lineToPoint:NSMakePoint(c.x - 3.8, c.y)];
    [facet closePath];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:(active ? 0.22 : 0.07)] setFill];
    [facet fill];
}

- (void)drawCreamVuMeterInRect:(NSRect)r level01:(float)level caption:(NSString *)caption {
    // Outer recessed dark bakelite frame
    NSBezierPath *frame = [NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6];
    [rgbHex(0x120E0A, 1.0) setFill];
    [frame fill];
    [rgbHex(0x4A3D2E, 1.0) setStroke];
    [frame setLineWidth:1.8];
    [frame stroke];

    // Inner incandescent warm cream-parchment meter window
    NSRect face = NSMakeRect(r.origin.x + 7, r.origin.y + 7, r.size.width - 14, r.size.height - 36);
    NSBezierPath *facePath = [NSBezierPath bezierPathWithRoundedRect:face xRadius:4 yRadius:4];
    NSGradient *cream = [[NSGradient alloc] initWithColorsAndLocations:
        rgbHex(0xFFF2CC, 1.0), 0.0,
        rgbHex(0xEBC888, 1.0), 0.54,
        rgbHex(0xA8783C, 1.0), 1.0, nil];
    [cream drawInBezierPath:facePath relativeCenterPosition:NSMakePoint(0.0, -0.58)];
    [rgbHex(0x2A1F14, 1.0) setStroke];
    [facePath setLineWidth:1.4];
    [facePath stroke];

    // Subtle top interior housing lip shadow
    NSBezierPath *lip = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(face.origin.x + 1, face.origin.y + 1, face.size.width - 2, 12) xRadius:3 yRadius:3];
    [rgbHex(0x4A2C0A, 0.16) setFill];
    [lip fill];

    // Arc geometry centered below bottom of meter face (pivot)
    NSPoint pivot = NSMakePoint(NSMidX(face), NSMaxY(face) + 12.0);
    CGFloat arcR = 84.0;
    // Angles in flipped coordinates: 270 deg = straight UP! Range: 226 deg (-20 dB) .. 314 deg (+3 dB), 0 VU at 292 deg
    CGFloat startDeg = 228.0;
    CGFloat zeroDeg  = 291.0;
    CGFloat endDeg   = 312.0;

    // Black ink scale arc (-20 .. 0)
    NSBezierPath *blkArc = [NSBezierPath bezierPath];
    [blkArc appendBezierPathWithArcWithCenter:pivot radius:arcR startAngle:startDeg endAngle:zeroDeg clockwise:NO];
    [rgbHex(0x1E1710, 1.0) setStroke];
    [blkArc setLineWidth:2.1];
    [blkArc setLineCapStyle:NSLineCapStyleRound];
    [blkArc stroke];

    // Crimson overload arc (0 .. +3)
    NSBezierPath *redArc = [NSBezierPath bezierPath];
    [redArc appendBezierPathWithArcWithCenter:pivot radius:arcR startAngle:zeroDeg endAngle:endDeg clockwise:NO];
    [rgbHex(0xB81D13, 1.0) setStroke];
    [redArc setLineWidth:3.1];
    [redArc setLineCapStyle:NSLineCapStyleRound];
    [redArc stroke];

    // Printed tick marks & scale labels
    static const CGFloat tickDegs[6] = { 228.0, 245.0, 262.0, 276.0, 291.0, 309.0 };
    NSArray<NSString *> *tickLabels = @[ @"-20", @"-10", @"-5", @"-2", @"0", @"+3" ];
    NSFont *tickFont = [NSFont fontWithName:@"AvenirNextCondensed-Bold" size:10.0] ?: [NSFont boldSystemFontOfSize:9.0];

    for (int i = 0; i < 6; i++) {
        CGFloat rad = tickDegs[i] * M_PI / 180.0;
        BOOL isRed = (i >= 4);
        NSPoint p0 = NSMakePoint(pivot.x + cos(rad) * (arcR - 7.5), pivot.y + sin(rad) * (arcR - 7.5));
        NSPoint p1 = NSMakePoint(pivot.x + cos(rad) * (arcR + 1.0), pivot.y + sin(rad) * (arcR + 1.0));
        NSBezierPath *tk = [NSBezierPath bezierPath];
        [tk moveToPoint:p0]; [tk lineToPoint:p1];
        [(isRed ? rgbHex(0xB81D13, 1.0) : rgbHex(0x1E1710, 1.0)) setStroke];
        [tk setLineWidth:(isRed ? 1.7 : 1.3)];
        [tk stroke];

        NSPoint lp = NSMakePoint(pivot.x + cos(rad) * (arcR + 12.0), pivot.y + sin(rad) * (arcR + 12.0));
        NSDictionary *la = @{
            NSFontAttributeName: tickFont,
            NSForegroundColorAttributeName: isRed ? rgbHex(0xB81D13, 1.0) : rgbHex(0x1E1710, 1.0),
        };
        NSSize lsz = [tickLabels[i] sizeWithAttributes:la];
        [tickLabels[i] drawAtPoint:NSMakePoint(lp.x - lsz.width * 0.5, lp.y - lsz.height * 0.5) withAttributes:la];
    }

    // Classic serif "VU" stamp
    NSFont *vuFont = [NSFont fontWithName:@"Georgia-Bold" size:15.0] ?: [NSFont boldSystemFontOfSize:14.0];
    NSDictionary *vuAttrs = @{ NSFontAttributeName: vuFont, NSForegroundColorAttributeName: rgbHex(0x2A2016, 1.0) };
    NSSize vsz = [@"VU" sizeWithAttributes:vuAttrs];
    [@"VU" drawAtPoint:NSMakePoint(NSMidX(face) - vsz.width * 0.5, face.origin.y + 62) withAttributes:vuAttrs];

    // Swinging dark steel needle (clipped strictly inside cream meter face!)
    [NSGraphicsContext saveGraphicsState];
    [facePath addClip];
    CGFloat clamped = fminf(1.0f, fmaxf(0.0f, level));
    CGFloat needleDeg = startDeg + clamped * (endDeg - startDeg);
    CGFloat nRad = needleDeg * M_PI / 180.0;
    NSPoint tip = NSMakePoint(pivot.x + cos(nRad) * (arcR + 2.0), pivot.y + sin(nRad) * (arcR + 2.0));

    // Cast shadow
    NSBezierPath *nSh = [NSBezierPath bezierPath];
    [nSh moveToPoint:NSMakePoint(pivot.x + 2.5, pivot.y)];
    [nSh lineToPoint:NSMakePoint(tip.x + 2.5, tip.y + 1.0)];
    [rgbHex(0x3B250C, 0.30) setStroke];
    [nSh setLineWidth:2.6];
    [nSh stroke];

    // Steel needle
    NSBezierPath *nLine = [NSBezierPath bezierPath];
    [nLine moveToPoint:pivot];
    [nLine lineToPoint:tip];
    [rgbHex(0x18120C, 1.0) setStroke];
    [nLine setLineWidth:1.9];
    [nLine setLineCapStyle:NSLineCapStyleRound];
    [nLine stroke];

    // Lower black bakelite meter cap
    NSBezierPath *cap = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(face) - 22, NSMaxY(face) - 13, 44, 30)];
    [rgbHex(0x1C1712, 1.0) setFill];
    [cap fill];
    [NSGraphicsContext restoreGraphicsState];

    // Engraved caption below meter glass
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    [ps setAlignment:NSTextAlignmentCenter];
    NSFont *capFont = [NSFont fontWithName:@"AvenirNextCondensed-DemiBold" size:11.0] ?: [NSFont boldSystemFontOfSize:10.0];
    NSDictionary *capAttrs = @{
        NSFontAttributeName: capFont,
        NSForegroundColorAttributeName: rgbHex(0xE2CFAF, 1.0),
        NSKernAttributeName: @1.1,
        NSParagraphStyleAttributeName: ps,
    };
    [caption drawInRect:NSMakeRect(r.origin.x + 4, NSMaxY(face) + 6, r.size.width - 8, 16) withAttributes:capAttrs];
}

- (void)drawAmberCrtInRect:(NSRect)r {
    // Deeply recessed curved-bezel vintage amber CRT
    NSBezierPath *crt = [NSBezierPath bezierPathWithRoundedRect:r xRadius:12 yRadius:12];
    [rgbHex(0x0B0805, 1.0) setFill];
    [crt fill];

    // Subtle warm phosphor vignette glow
    NSGradient *crtGlow = [[NSGradient alloc] initWithColorsAndLocations:
        rgbHex(0xFFB84D, 0.11), 0.0,
        rgbHex(0x0B0805, 0.0),  1.0, nil];
    [crtGlow drawInBezierPath:crt relativeCenterPosition:NSMakePoint(0, 0)];

    [rgbHex(0x3C3226, 1.0) setStroke];
    [crt setLineWidth:2.6];
    [crt stroke];

    // Top CRT Mode Tabs (FORMANT / PITCH / SCOPE) + Live Pitch Readout
    NSArray<NSString *> *tabs = @[ @"FORMANT", @"PITCH", @"SCOPE" ];
    NSFont *monoBold = [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightBold];
    NSMutableParagraphStyle *cps = [[NSMutableParagraphStyle alloc] init];
    [cps setAlignment:NSTextAlignmentCenter];

    for (int i = 0; i < 3; i++) {
        NSRect tr = _crtTabRect[i];
        BOOL sel = (i == _crtMode);
        if (sel) {
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tr xRadius:2.5 yRadius:2.5];
            [rgbHex(0xFFB84D, 1.0) setFill];
            [tp fill];
        }
        NSDictionary *ta = @{
            NSFontAttributeName: monoBold,
            NSForegroundColorAttributeName: sel ? rgbHex(0x120C06, 1.0) : rgbHex(0x8A6D43, 1.0),
            NSParagraphStyleAttributeName: cps,
        };
        [tabs[i] drawInRect:NSMakeRect(tr.origin.x, tr.origin.y + 3, tr.size.width, 14) withAttributes:ta];
    }

    // Live Pitch Delta Telemetry top-right
    float pitchSt = -12.0f + _vals[PID_PITCH] * 24.0f;
    NSString *pitchStatus;
    if (_hasLiveAudio && _tele.voiced && _tele.detected_hz > 40.0f) {
        NSString *nIn  = hzToNoteName(_tele.detected_hz);
        NSString *nOut = hzToNoteName(_tele.target_hz);
        pitchStatus = [NSString stringWithFormat:@"%@ → %@ (%+.1f ST)", nIn, nOut, pitchSt];
    } else {
        float ratio = powf(2.0f, pitchSt / 12.0f);
        pitchStatus = [NSString stringWithFormat:@"RATIO %.2f× (%+.1f ST)", ratio, pitchSt];
    }
    NSMutableParagraphStyle *rps = [[NSMutableParagraphStyle alloc] init];
    [rps setAlignment:NSTextAlignmentRight];
    NSDictionary *stAttrs = @{
        NSFontAttributeName: [NSFont monospacedSystemFontOfSize:10.0 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: rgbHex(0xFFB84D, 1.0),
        NSParagraphStyleAttributeName: rps,
    };
    [pitchStatus drawInRect:NSMakeRect(NSMaxX(_crtTabRect[2]) + 4, r.origin.y + 12, NSMaxX(r) - NSMaxX(_crtTabRect[2]) - 18, 16) withAttributes:stAttrs];

    // Inner Plot Region (clipped cleanly inside CRT!)
    NSRect plot = NSMakeRect(r.origin.x + 14, r.origin.y + 34, r.size.width - 28, r.size.height - 54);
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRect:plot] addClip];

    // Etched CRT Graticule (4×4 grid)
    for (int i = 1; i <= 3; i++) {
        CGFloat gy = plot.origin.y + plot.size.height * (i / 4.0);
        NSBezierPath *hl = [NSBezierPath bezierPath];
        [hl moveToPoint:NSMakePoint(plot.origin.x, gy)];
        [hl lineToPoint:NSMakePoint(NSMaxX(plot), gy)];
        [(i == 2 ? rgbHex(0x3B2C1B, 1.0) : rgbHex(0x241B10, 1.0)) setStroke];
        [hl setLineWidth:1.0];
        [hl stroke];

        CGFloat gx = plot.origin.x + plot.size.width * (i / 4.0);
        NSBezierPath *vl = [NSBezierPath bezierPath];
        [vl moveToPoint:NSMakePoint(gx, plot.origin.y)];
        [vl lineToPoint:NSMakePoint(gx, NSMaxY(plot))];
        [(i == 2 ? rgbHex(0x3B2C1B, 1.0) : rgbHex(0x241B10, 1.0)) setStroke];
        [vl setLineWidth:1.0];
        [vl stroke];
    }

    if (_crtMode == CRT_FORMANT) {
        // Live 32-band Dual Formant Envelope (or expressive parametric preview when idle!)
        float formSt = (_vals[PID_LINK] >= 0.5f) ? pitchSt : (-12.0f + _vals[PID_FORMANT] * 24.0f);
        float shiftFrac = (formSt / 12.0f) * 0.14f; // Visual horizontal shift on log axis

        NSBezierPath *inPath = [NSBezierPath bezierPath];
        NSBezierPath *outPath = [NSBezierPath bezierPath];
        int peak1Idx = 6, peak2Idx = 16;
        float peak1Val = -1.0f, peak2Val = -1.0f;

        NSPoint ptsIn[32], ptsOut[32];
        for (int b = 0; b < 32; b++) {
            float u = (float)b / 31.0f;
            float vIn, vOut;
            if (_hasLiveAudio) {
                vIn = _tele.env_in[b];
                vOut = _tele.env_out[b];
            } else {
                float g1 = expf(-powf((u - 0.22f) / 0.09f, 2.0f)) * 0.72f;
                float g2 = expf(-powf((u - 0.52f) / 0.11f, 2.0f)) * 0.85f;
                float g3 = expf(-powf((u - 0.76f) / 0.10f, 2.0f)) * 0.42f;
                vIn = fminf(1.0f, g1 + g2 + g3);
                float us = u - shiftFrac;
                float s1 = expf(-powf((us - 0.22f) / 0.09f, 2.0f)) * 0.72f;
                float s2 = expf(-powf((us - 0.52f) / 0.11f, 2.0f)) * 0.85f;
                float s3 = expf(-powf((us - 0.76f) / 0.10f, 2.0f)) * 0.42f;
                vOut = fminf(1.0f, s1 + s2 + s3);
            }
            if (b >= 2 && b <= 12 && vOut > peak1Val) { peak1Val = vOut; peak1Idx = b; }
            if (b >= 13 && b <= 24 && vOut > peak2Val) { peak2Val = vOut; peak2Idx = b; }

            CGFloat px = plot.origin.x + u * plot.size.width;
            ptsIn[b]  = NSMakePoint(px, NSMaxY(plot) - 4.0 - vIn  * (plot.size.height - 12.0));
            ptsOut[b] = NSMakePoint(px, NSMaxY(plot) - 4.0 - vOut * (plot.size.height - 12.0));

            // Subtle vertical warm amber harmonic bars under the live envelope
            CGFloat barH = NSMaxY(plot) - ptsOut[b].y;
            if (barH > 4.0) {
                [rgbHex(0xB87324, 0.16) setFill];
                NSRectFill(NSMakeRect(px - 1.5, ptsOut[b].y + 3.0, 3.0, barH - 3.0));
            }
        }

        // Smooth midpoint quadratic spline for silky analog CRT curves
        [inPath moveToPoint:ptsIn[0]];
        [outPath moveToPoint:ptsOut[0]];
        for (int b = 1; b < 31; b++) {
            NSPoint midIn  = NSMakePoint((ptsIn[b].x + ptsIn[b+1].x) * 0.5,  (ptsIn[b].y + ptsIn[b+1].y) * 0.5);
            NSPoint midOut = NSMakePoint((ptsOut[b].x + ptsOut[b+1].x) * 0.5, (ptsOut[b].y + ptsOut[b+1].y) * 0.5);
            [inPath curveToPoint:midIn controlPoint1:ptsIn[b] controlPoint2:ptsIn[b]];
            [outPath curveToPoint:midOut controlPoint1:ptsOut[b] controlPoint2:ptsOut[b]];
        }
        [inPath lineToPoint:ptsIn[31]];
        [outPath lineToPoint:ptsOut[31]];

        // Soft warm amber phosphor fill gradient beneath outPath
        NSBezierPath *fillP = [outPath copy];
        [fillP lineToPoint:NSMakePoint(NSMaxX(plot), NSMaxY(plot))];
        [fillP lineToPoint:NSMakePoint(plot.origin.x, NSMaxY(plot))];
        [fillP closePath];
        NSGradient *fg = [[NSGradient alloc] initWithStartingColor:rgbHex(0xFFB84D, 0.20) endingColor:rgbHex(0x0B0805, 0.0)];
        [fg drawInBezierPath:fillP angle:90];

        // Ghost input envelope (dashed warm sepia)
        CGFloat dash[2] = { 3.5, 3.5 };
        [inPath setLineDash:dash count:2 phase:0];
        [rgbHex(0x9E7640, 0.55) setStroke];
        [inPath setLineWidth:1.3];
        [inPath stroke];

        // Multi-pass P3 amber phosphor bloom + bright electron core
        [rgbHex(0xFF9E2C, 0.28) setStroke];
        [outPath setLineWidth:7.5];
        [outPath setLineJoinStyle:NSLineJoinStyleRound];
        [outPath setLineCapStyle:NSLineCapStyleRound];
        [outPath stroke];

        [rgbHex(0xFFD68A, 1.0) setStroke];
        [outPath setLineWidth:2.2];
        [outPath stroke];

        // Luminous F1 & F2 peak markers
        int pks[2] = { peak1Idx, peak2Idx };
        float pvs[2] = { peak1Val, peak2Val };
        for (int k = 0; k < 2; k++) {
            if (pvs[k] > 0.15f) {
                CGFloat px = plot.origin.x + ((float)pks[k] / 31.0f) * plot.size.width;
                CGFloat py = NSMaxY(plot) - 4.0 - pvs[k] * (plot.size.height - 12.0);
                NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(px - 3.0, py - 3.0, 6.0, 6.0)];
                [rgbHex(0xFFF4D6, 1.0) setFill];
                [dot fill];
            }
        }
    } else if (_crtMode == CRT_PITCH) {
        // Scrolling Pitch Ribbon (raw input dashed vs shifted/quantized/robot glowing P3 amber!)
        NSBezierPath *rawPath = [NSBezierPath bezierPath];
        NSBezierPath *outPath = [NSBezierPath bezierPath];
        int mode = (int)roundf(_vals[PID_MODE] * 2.0f);

        for (int i = 0; i < PITCH_HIST_LEN; i++) {
            float u = (float)i / (float)(PITCH_HIST_LEN - 1);
            float mIn, mOut;
            if (_hasLiveAudio) {
                int idx = (_pitchHistHead + i) % PITCH_HIST_LEN;
                mIn = _pitchHistIn[idx];
                mOut = _pitchHistOut[idx];
            } else {
                // Expressive live mode preview when idle
                mIn = 57.0f + 2.6f * sinf(u * 9.0f) + 1.2f * cosf(u * 4.0f);
                if (mode == 0)      mOut = mIn + pitchSt;
                else if (mode == 1) mOut = roundf(mIn) + pitchSt;
                else                mOut = 60.0f + pitchSt;
            }
            float yNormIn  = fminf(1.0f, fmaxf(0.0f, (mIn  - 42.0f) / 36.0f));
            float yNormOut = fminf(1.0f, fmaxf(0.0f, (mOut - 42.0f) / 36.0f));
            CGFloat px = plot.origin.x + u * plot.size.width;
            CGFloat pyIn  = NSMaxY(plot) - 4.0 - yNormIn  * (plot.size.height - 8.0);
            CGFloat pyOut = NSMaxY(plot) - 4.0 - yNormOut * (plot.size.height - 8.0);
            if (i == 0) {
                [rawPath moveToPoint:NSMakePoint(px, pyIn)];
                [outPath moveToPoint:NSMakePoint(px, pyOut)];
            } else {
                [rawPath lineToPoint:NSMakePoint(px, pyIn)];
                [outPath lineToPoint:NSMakePoint(px, pyOut)];
            }
        }
        CGFloat dash[2] = { 3.0, 3.0 };
        [rawPath setLineDash:dash count:2 phase:0];
        [rgbHex(0x9E7640, 0.55) setStroke];
        [rawPath setLineWidth:1.3];
        [rawPath stroke];

        [rgbHex(0xFF9E2C, 0.28) setStroke];
        [outPath setLineWidth:7.0];
        [outPath setLineJoinStyle:NSLineJoinStyleRound];
        [outPath stroke];

        [rgbHex(0xFFD68A, 1.0) setStroke];
        [outPath setLineWidth:2.2];
        [outPath stroke];
    } else {
        // Pitch/Zero-Crossing Synced Oscilloscope + Tube Saturation Preview
        NSBezierPath *dryPath = [NSBezierPath bezierPath];
        NSBezierPath *wetPath = [NSBezierPath bezierPath];
        float drive = _vals[PID_DRIVE];
        float gain = 1.0f + drive * 4.5f;
        float ratio = powf(2.0f, pitchSt / 12.0f);

        for (int i = 0; i < 128; i++) {
            float u = (float)i / 127.0f;
            float sDry, sWet;
            if (_hasLiveAudio) {
                sDry = _tele.scope_dry[i];
                sWet = _tele.scope_wet[i];
            } else {
                sDry = 0.65f * sinf(u * 2.0f * (float)M_PI * 2.0f);
                float raw = 0.65f * sinf(u * 2.0f * (float)M_PI * 2.0f * fminf(2.5f, fmaxf(0.5f, ratio)));
                sWet = (drive > 0.01f) ? (tanhf(raw * gain + 0.18f * drive) - tanhf(0.18f * drive)) * 0.85f : raw;
            }
            CGFloat px = plot.origin.x + u * plot.size.width;
            CGFloat midY = NSMidY(plot);
            CGFloat amp = plot.size.height * 0.44;
            CGFloat pyDry = midY - fminf(1.0f, fmaxf(-1.0f, sDry)) * amp;
            CGFloat pyWet = midY - fminf(1.0f, fmaxf(-1.0f, sWet)) * amp;
            if (i == 0) {
                [dryPath moveToPoint:NSMakePoint(px, pyDry)];
                [wetPath moveToPoint:NSMakePoint(px, pyWet)];
            } else {
                [dryPath lineToPoint:NSMakePoint(px, pyDry)];
                [wetPath lineToPoint:NSMakePoint(px, pyWet)];
            }
        }
        CGFloat dash[2] = { 3.0, 3.0 };
        [dryPath setLineDash:dash count:2 phase:0];
        [rgbHex(0x9E7640, 0.45) setStroke];
        [dryPath setLineWidth:1.2];
        [dryPath stroke];

        [rgbHex(0xFF9E2C, 0.28) setStroke];
        [wetPath setLineWidth:7.0];
        [wetPath setLineJoinStyle:NSLineJoinStyleRound];
        [wetPath stroke];

        [rgbHex(0xFFD68A, 1.0) setStroke];
        [wetPath setLineWidth:2.1];
        [wetPath stroke];
    }

    [NSGraphicsContext restoreGraphicsState];

    // Bottom CRT scale legends
    NSDictionary *scAttrs = @{
        NSFontAttributeName: [NSFont monospacedSystemFontOfSize:8.5 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: rgbHex(0x8A6D43, 1.0),
    };
    CGFloat sy = NSMaxY(r) - 17;
    if (_crtMode == CRT_FORMANT) {
        [@"100 Hz"      drawAtPoint:NSMakePoint(r.origin.x + 14, sy) withAttributes:scAttrs];
        [@"F1 · 400 Hz" drawAtPoint:NSMakePoint(r.origin.x + 102, sy) withAttributes:scAttrs];
        [@"F2 · 1.2 kHz" drawAtPoint:NSMakePoint(r.origin.x + 206, sy) withAttributes:scAttrs];
        [@"10 kHz"      drawAtPoint:NSMakePoint(NSMaxX(r) - 48, sy) withAttributes:scAttrs];
    } else if (_crtMode == CRT_PITCH) {
        [@"YIN PITCH TRACKER · CHROMATIC RIBBON" drawAtPoint:NSMakePoint(r.origin.x + 14, sy) withAttributes:scAttrs];
        [@"42.7 ms" drawAtPoint:NSMakePoint(NSMaxX(r) - 52, sy) withAttributes:scAttrs];
    } else {
        [@"TRIG: ZERO-CROSS · DRY (DASH) / WET (AMBER)" drawAtPoint:NSMakePoint(r.origin.x + 14, sy) withAttributes:scAttrs];
        [@"2× TUBE" drawAtPoint:NSMakePoint(NSMaxX(r) - 52, sy) withAttributes:scAttrs];
    }
}

- (void)drawSectionFrame:(NSRect)r title:(NSString *)title {
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:r xRadius:5 yRadius:5];
    [rgbHex(0x4A3E31, 1.0) setStroke];
    [box setLineWidth:1.0];
    [box stroke];

    NSFont *f = [NSFont fontWithName:@"AvenirNextCondensed-Bold" size:10.5] ?: [NSFont boldSystemFontOfSize:10.0];
    NSDictionary *a = @{
        NSFontAttributeName: f,
        NSForegroundColorAttributeName: rgbHex(0xC4B093, 1.0),
        NSKernAttributeName: @1.8,
    };
    NSSize sz = [title sizeWithAttributes:a];
    CGFloat cx = NSMidX(r);
    CGFloat y  = r.origin.y + 11.0;

    NSBezierPath *hlL = [NSBezierPath bezierPath];
    [hlL moveToPoint:NSMakePoint(r.origin.x + 12, y + 6)];
    [hlL lineToPoint:NSMakePoint(cx - sz.width * 0.5 - 8, y + 6)];
    [rgbHex(0x3D3328, 1.0) setStroke];
    [hlL setLineWidth:1.0];
    [hlL stroke];

    NSBezierPath *hlR = [NSBezierPath bezierPath];
    [hlR moveToPoint:NSMakePoint(cx + sz.width * 0.5 + 8, y + 6)];
    [hlR lineToPoint:NSMakePoint(NSMaxX(r) - 12, y + 6)];
    [hlR stroke];

    [title drawAtPoint:NSMakePoint(cx - sz.width * 0.5, y) withAttributes:a];
}

- (void)drawBakeliteKnobInRect:(NSRect)r
                          norm:(float)norm
                         label:(NSString *)label
                      scaleMin:(NSString *)sMin
                      scaleMid:(NSString *)sMid
                      scaleMax:(NSString *)sMax
                       isLarge:(BOOL)isLarge
                    hotPointer:(BOOL)hotPointer
                        dimmed:(BOOL)dimmed {
    CGFloat cx = NSMidX(r);
    CGFloat cy = NSMidY(r);
    CGFloat outerR = isLarge ? 33.0 : 23.0;
    CGFloat tickR  = isLarge ? 42.0 : 30.5;
    CGFloat capR   = isLarge ? 20.0 : 13.8;

    // 1. Cream-ink silkscreen radial dial ticks (11 ticks across 270 deg — NO modern neon arc!)
    CGFloat startDeg = 135.0;
    CGFloat sweepDeg = 270.0;
    for (int i = 0; i <= 12; i++) {
        CGFloat deg = startDeg + sweepDeg * ((CGFloat)i / 12.0);
        CGFloat rad = deg * M_PI / 180.0;
        BOOL major = (i % 3 == 0);
        CGFloat len = major ? 5.5 : 3.0;
        NSBezierPath *tk = [NSBezierPath bezierPath];
        [tk moveToPoint:NSMakePoint(cx + cos(rad) * (tickR - 1.5), cy + sin(rad) * (tickR - 1.5))];
        [tk lineToPoint:NSMakePoint(cx + cos(rad) * (tickR + len), cy + sin(rad) * (tickR + len))];
        [rgbHex(0xC9B79A, major ? 0.72 : 0.38) setStroke];
        [tk setLineWidth:(major ? 1.4 : 1.0)];
        [tk stroke];
    }

    // Silkscreen printed scale numerals (min / mid / max)
    NSFont *scFont = [NSFont monospacedSystemFontOfSize:(isLarge ? 8.5 : 8.0) weight:NSFontWeightBold];
    NSDictionary *scA = @{ NSFontAttributeName: scFont, NSForegroundColorAttributeName: rgbHex(0xC9B79A, 0.85) };
    NSDictionary *scHot = @{ NSFontAttributeName: scFont, NSForegroundColorAttributeName: rgbHex(0xE84A27, 1.0) };

    NSSize mSz = [sMid sizeWithAttributes:scA];
    [sMid drawAtPoint:NSMakePoint(cx - mSz.width * 0.5, cy - tickR - 14.0) withAttributes:scA];
    [sMin drawAtPoint:NSMakePoint(cx - tickR - (isLarge ? 10 : 7), cy + tickR * 0.78) withAttributes:scA];
    NSSize xSz = [sMax sizeWithAttributes:(hotPointer ? scHot : scA)];
    [sMax drawAtPoint:NSMakePoint(cx + tickR + (isLarge ? 10 : 7) - xSz.width, cy + tickR * 0.78)
       withAttributes:(hotPointer ? scHot : scA)];

    if (isLarge) {
        NSDictionary *scSub = @{ NSFontAttributeName: [NSFont monospacedSystemFontOfSize:8.0 weight:NSFontWeightMedium],
                                 NSForegroundColorAttributeName: rgbHex(0x9E8B70, 0.85) };
        [@"-6" drawAtPoint:NSMakePoint(cx - tickR - 14, cy - 15) withAttributes:scSub];
        [@"+6" drawAtPoint:NSMakePoint(cx + tickR + 3,  cy - 15) withAttributes:scSub];
    }

    // 2. Heavy directional cast drop shadow
    NSBezierPath *sh = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - outerR + 3.5, cy - outerR + 6.0, outerR * 2, outerR * 2)];
    [[NSColor colorWithCalibratedWhite:0.0 alpha:0.68] setFill];
    [sh fill];

    // 3. Scalloped fluted dark bakelite skirt
    NSBezierPath *flute = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - outerR, cy - outerR, outerR * 2, outerR * 2)];
    [rgbHex(0x181411, 1.0) setFill];
    [flute fill];
    CGFloat fDash[2] = { isLarge ? 5.8 : 4.6, isLarge ? 3.8 : 3.0 };
    [flute setLineDash:fDash count:2 phase:0];
    [rgbHex(0x362D24, 1.0) setStroke];
    [flute setLineWidth:(isLarge ? 4.8 : 3.8)];
    [flute stroke];

    NSBezierPath *body = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - outerR + 2, cy - outerR + 2, (outerR - 2) * 2, (outerR - 2) * 2)];
    [rgbHex(0x1A1612, 1.0) setFill];
    [body fill];
    [rgbHex(0x453A2E, 1.0) setStroke];
    [body setLineWidth:1.0];
    [body stroke];

    // 4. Directional-lit brushed silver top cap (Neve / Ampex / Moog style!)
    NSBezierPath *cap = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - capR, cy - capR, capR * 2, capR * 2)];
    NSGradient *silv = [[NSGradient alloc] initWithColorsAndLocations:
        rgbHex(dimmed ? 0x9C9283 : 0xF5EFE2, 1.0), 0.0,
        rgbHex(dimmed ? 0x70675B : 0xC4B69F, 1.0), 0.56,
        rgbHex(dimmed ? 0x453F37 : 0x7D705E, 1.0), 1.0, nil];
    [silv drawInBezierPath:cap relativeCenterPosition:NSMakePoint(-0.28, -0.30)];
    [rgbHex(0x3D3329, 1.0) setStroke];
    [cap setLineWidth:1.0];
    [cap stroke];

    // 5. High-contrast painted pointer stripe
    CGFloat valRad = (startDeg + sweepDeg * norm) * M_PI / 180.0;
    NSBezierPath *ptr = [NSBezierPath bezierPath];
    [ptr moveToPoint:NSMakePoint(cx + cos(valRad) * (capR * 0.35), cy + sin(valRad) * (capR * 0.35))];
    [ptr lineToPoint:NSMakePoint(cx + cos(valRad) * (outerR - 1.5), cy + sin(valRad) * (outerR - 1.5))];
    [(hotPointer ? rgbHex(0xE84A27, 1.0) : rgbHex(dimmed ? 0xB8AA96 : 0xFFF4DC, 1.0)) setStroke];
    [ptr setLineWidth:(isLarge ? 3.3 : 2.7)];
    [ptr setLineCapStyle:NSLineCapStyleRound];
    [ptr stroke];

    // 6. Silkscreen label below knob
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    [ps setAlignment:NSTextAlignmentCenter];
    NSFont *lf = [NSFont fontWithName:@"AvenirNextCondensed-Bold" size:(isLarge ? 12.5 : 11.5)] ?: [NSFont boldSystemFontOfSize:11.0];
    NSDictionary *la = @{
        NSFontAttributeName: lf,
        NSForegroundColorAttributeName: rgbHex(0xEFE3CE, 1.0),
        NSKernAttributeName: @1.5,
        NSParagraphStyleAttributeName: ps,
    };
    [label drawInRect:NSMakeRect(r.origin.x - 12, NSMaxY(r) + (isLarge ? 6 : 12), r.size.width + 24, 18) withAttributes:la];
}

- (void)drawChromeBatToggleInRect:(NSRect)r isOn:(BOOL)isOn {
    CGFloat cx = NSMidX(r);
    CGFloat cy = NSMidY(r);

    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    [ps setAlignment:NSTextAlignmentCenter];
    NSFont *tf = [NSFont fontWithName:@"AvenirNextCondensed-Bold" size:10.5] ?: [NSFont boldSystemFontOfSize:10.0];
    [@"LINK" drawInRect:NSMakeRect(r.origin.x, r.origin.y - 12, r.size.width, 14)
         withAttributes:@{ NSFontAttributeName: tf, NSForegroundColorAttributeName: rgbHex(0xC9B79A, 1.0), NSKernAttributeName: @1.4, NSParagraphStyleAttributeName: ps }];

    // Outer washer & hex nut
    NSBezierPath *washer = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 15, cy - 15, 30, 30)];
    [rgbHex(0x3B332B, 1.0) setFill];
    [washer fill];
    [rgbHex(0x786A59, 1.0) setStroke];
    [washer setLineWidth:1.5];
    [washer stroke];

    NSBezierPath *hex = [NSBezierPath bezierPath];
    for (int i = 0; i < 6; i++) {
        CGFloat a = (i * 60.0 - 90.0) * M_PI / 180.0;
        NSPoint pt = NSMakePoint(cx + cos(a) * 12.5, cy + sin(a) * 12.5);
        if (i == 0) [hex moveToPoint:pt]; else [hex lineToPoint:pt];
    }
    [hex closePath];
    NSGradient *nutG = [[NSGradient alloc] initWithStartingColor:rgbHex(0xB8ADA0, 1.0) endingColor:rgbHex(0x6E6458, 1.0)];
    [nutG drawInBezierPath:hex angle:135];
    [rgbHex(0x29221B, 1.0) setStroke];
    [hex setLineWidth:1.2];
    [hex stroke];

    NSBezierPath *bore = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 7.5, cy - 7.5, 15, 15)];
    [rgbHex(0x181411, 1.0) setFill];
    [bore fill];

    // Specular-lit tapered chrome bat pointing UP (ON) or DOWN (OFF)
    CGFloat dir = isOn ? -1.0 : 1.0;
    NSBezierPath *batSh = [NSBezierPath bezierPath];
    [batSh moveToPoint:NSMakePoint(cx - 2.5, cy + dir * 2)];
    [batSh lineToPoint:NSMakePoint(cx - 5.0, cy + dir * 27)];
    [batSh curveToPoint:NSMakePoint(cx + 8.0, cy + dir * 27)
          controlPoint1:NSMakePoint(cx - 5.0, cy + dir * 32)
          controlPoint2:NSMakePoint(cx + 8.0, cy + dir * 32)];
    [batSh lineToPoint:NSMakePoint(cx + 5.0, cy + dir * 2)];
    [batSh closePath];
    [[NSColor colorWithCalibratedWhite:0.0 alpha:0.55] setFill];
    [batSh fill];

    NSBezierPath *bat = [NSBezierPath bezierPath];
    [bat moveToPoint:NSMakePoint(cx - 3.5, cy)];
    [bat lineToPoint:NSMakePoint(cx - 6.0, cy + dir * 23)];
    [bat curveToPoint:NSMakePoint(cx + 6.0, cy + dir * 23)
        controlPoint1:NSMakePoint(cx - 6.0, cy + dir * 29)
        controlPoint2:NSMakePoint(cx + 6.0, cy + dir * 29)];
    [bat lineToPoint:NSMakePoint(cx + 3.5, cy)];
    [bat closePath];
    NSGradient *chrome = [[NSGradient alloc] initWithColorsAndLocations:
        rgbHex(0x6B655D, 1.0), 0.0,
        rgbHex(0xF7F2E8, 1.0), 0.35,
        rgbHex(0xB8AEA0, 1.0), 0.65,
        rgbHex(0x4A443C, 1.0), 1.0, nil];
    [chrome drawInBezierPath:bat angle:0];
    [rgbHex(0x3D362E, 1.0) setStroke];
    [bat setLineWidth:0.8];
    [bat stroke];

    NSString *st = isOn ? @"ON" : @"OFF";
    NSDictionary *sa = @{
        NSFontAttributeName: [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: isOn ? rgbHex(0xFFB84D, 1.0) : rgbHex(0x8A7860, 1.0),
        NSParagraphStyleAttributeName: ps,
    };
    [st drawInRect:NSMakeRect(r.origin.x, NSMaxY(r) + 2, r.size.width, 14) withAttributes:sa];
}

- (void)drawChickenHeadModeInRect:(NSRect)r activeMode:(int)mode {
    CGFloat cx = NSMidX(r);
    CGFloat cy = NSMidY(r) + 8.0;

    // 3 detent labels + glowing amber active detent dot
    NSArray<NSString *> *labels = @[ @"TRANS", @"QUANTIZE", @"ROBOT" ];
    CGFloat angDeg[3] = { -48.0, 0.0, 48.0 };
    NSPoint dotPos[3] = {
        NSMakePoint(cx - 32, cy - 26),
        NSMakePoint(cx,      cy - 44),
        NSMakePoint(cx + 32, cy - 26),
    };
    NSFont *mf = [NSFont fontWithName:@"AvenirNextCondensed-Bold" size:10.5] ?: [NSFont boldSystemFontOfSize:10.0];
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    [ps setAlignment:NSTextAlignmentCenter];

    for (int i = 0; i < 3; i++) {
        BOOL sel = (i == mode);
        NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(dotPos[i].x - (sel ? 3.2 : 2.3), dotPos[i].y - (sel ? 3.2 : 2.3), sel ? 6.4 : 4.6, sel ? 6.4 : 4.6)];
        [(sel ? rgbHex(0xFFB84D, 1.0) : rgbHex(0x7D6B54, 1.0)) setFill];
        [dot fill];

        NSDictionary *la = @{
            NSFontAttributeName: mf,
            NSForegroundColorAttributeName: sel ? rgbHex(0xFFB84D, 1.0) : rgbHex(0x9E8B70, 1.0),
            NSKernAttributeName: @0.9,
            NSParagraphStyleAttributeName: ps,
        };
        [_modeLabelRect[i].size.width > 0 ? labels[i] : @"" drawInRect:_modeLabelRect[i] withAttributes:la];
    }

    // Cast shadow + circular mounting collar
    NSBezierPath *sh = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 21, cy - 18, 46, 46)];
    [[NSColor colorWithCalibratedWhite:0.0 alpha:0.65] setFill];
    [sh fill];

    NSBezierPath *collar = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 22, cy - 22, 44, 44)];
    [rgbHex(0x2A231C, 1.0) setFill];
    [collar fill];
    [rgbHex(0x5E4E3D, 1.0) setStroke];
    [collar setLineWidth:1.5];
    [collar stroke];

    // Rotate canvas around (cx, cy) for the Cream Bakelite Chicken-Head Pointer!
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *xf = [NSAffineTransform transform];
    [xf translateXBy:cx yBy:cy];
    [xf rotateByDegrees:angDeg[mode]];
    [xf concat];

    NSBezierPath *ch = [NSBezierPath bezierPath];
    [ch moveToPoint:NSMakePoint(0, -35)];
    [ch lineToPoint:NSMakePoint(10, -8)];
    [ch lineToPoint:NSMakePoint(15, 14)];
    [ch curveToPoint:NSMakePoint(-15, 14) controlPoint1:NSMakePoint(15, 22) controlPoint2:NSMakePoint(-15, 22)];
    [ch lineToPoint:NSMakePoint(-10, -8)];
    [ch closePath];

    NSGradient *cream = [[NSGradient alloc] initWithColorsAndLocations:
        rgbHex(0xFFF5DF, 1.0), 0.0,
        rgbHex(0xDFC89E, 1.0), 0.55,
        rgbHex(0x967E59, 1.0), 1.0, nil];
    [cream drawInBezierPath:ch angle:120];
    [rgbHex(0x4A3A26, 1.0) setStroke];
    [ch setLineWidth:1.2];
    [ch stroke];

    // Raised dark center spine
    NSBezierPath *spine = [NSBezierPath bezierPath];
    [spine moveToPoint:NSMakePoint(0, -31)];
    [spine lineToPoint:NSMakePoint(0, 15)];
    [rgbHex(0x5C4A32, 1.0) setStroke];
    [spine setLineWidth:2.0];
    [spine setLineCapStyle:NSLineCapStyleRound];
    [spine stroke];

    NSBezierPath *centerPin = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(-5, -5, 10, 10)];
    [rgbHex(0x2B2219, 1.0) setFill];
    [centerPin fill];

    [NSGraphicsContext restoreGraphicsState];
}

// ---------------------------------------------------------------------------
// Main Draw
// ---------------------------------------------------------------------------

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;

    // 1. Matte Espresso Anodized Metal Faceplate
    NSGradient *bg = [[NSGradient alloc] initWithColorsAndLocations:
        rgbHex(0x221D18, 1.0), 0.0,
        rgbHex(0x191511, 1.0), 0.55,
        rgbHex(0x14110E, 1.0), 1.0, nil];
    [bg drawInRect:b angle:90];

    // Subtle horizontal brushed-metal micro-grain
    [rgbHex(0xFFF2D6, 0.015) setStroke];
    NSBezierPath *grain = [NSBezierPath bezierPath];
    for (CGFloat y = 2; y < b.size.height; y += 3) {
        [grain moveToPoint:NSMakePoint(24, y)];
        [grain lineToPoint:NSMakePoint(b.size.width - 24, y)];
    }
    [grain setLineWidth:1.0];
    [grain stroke];

    // 2. Left & Right Oiled Walnut Cabinet Cheeks
    [self drawWalnutCheek:NSMakeRect(0, 0, 24, b.size.height) isRight:NO];
    [self drawWalnutCheek:NSMakeRect(b.size.width - 24, 0, 24, b.size.height) isRight:YES];

    // 3. Vintage Nameplate Header
    [self drawSlottedScrewAt:NSMakePoint(44, 31) angleDeg:26];
    [self drawSlottedScrewAt:NSMakePoint(b.size.width - 44, 31) angleDeg:-34];

    NSFont *brandFont = [NSFont fontWithName:@"Georgia-BoldItalic" size:22.0] ?: [NSFont boldSystemFontOfSize:20.0];
    [@"Little Blood Boy" drawAtPoint:NSMakePoint(62, 16)
                      withAttributes:@{ NSFontAttributeName: brandFont, NSForegroundColorAttributeName: rgbHex(0xF2D8A7, 1.0) }];

    NSFont *subFont = [NSFont fontWithName:@"AvenirNextCondensed-DemiBold" size:11.5] ?: [NSFont systemFontOfSize:10.5];
    [@"MODEL 74 · VOCAL HARMONIZER" drawAtPoint:NSMakePoint(254, 24)
                                 withAttributes:@{ NSFontAttributeName: subFont, NSForegroundColorAttributeName: rgbHex(0x9E8A6E, 1.0), NSKernAttributeName: @1.8 }];

    // Clickable Engraved PROG Preset Plaque
    NSBezierPath *prPath = [NSBezierPath bezierPathWithRoundedRect:_presetRect xRadius:3.5 yRadius:3.5];
    [rgbHex(0x120E0B, 1.0) setFill];
    [prPath fill];
    [rgbHex(0x4A3D2E, 1.0) setStroke];
    [prPath setLineWidth:1.0];
    [prPath stroke];

    [@"PROG" drawAtPoint:NSMakePoint(_presetRect.origin.x + 9, _presetRect.origin.y + 7)
          withAttributes:@{ NSFontAttributeName: [NSFont monospacedSystemFontOfSize:9.5 weight:NSFontWeightBold],
                            NSForegroundColorAttributeName: rgbHex(0x9C8565, 1.0) }];
    NSString *pName = [NSString stringWithUTF8String:g_ui_presets[_presetIdx].label];
    [pName drawAtPoint:NSMakePoint(_presetRect.origin.x + 42, _presetRect.origin.y + 7)
        withAttributes:@{ NSFontAttributeName: [NSFont monospacedSystemFontOfSize:10.0 weight:NSFontWeightBold],
                          NSForegroundColorAttributeName: rgbHex(0xF2D8A7, 1.0) }];

    // Faceted Glowing Red Pilot Jewel + Label
    BOOL active = (_vals[PID_BYPASS] < 0.5f);
    [self drawPilotJewelAt:NSMakePoint(680, 31) active:active];
    [(active ? @"PILOT" : @"BYPASS") drawAtPoint:NSMakePoint(696, 24)
                                  withAttributes:@{ NSFontAttributeName: subFont,
                                                    NSForegroundColorAttributeName: active ? rgbHex(0xD6C4A5, 1.0) : rgbHex(0x7D6E5D, 1.0),
                                                    NSKernAttributeName: @1.5 }];

    // Header divider hairline
    NSBezierPath *hdiv = [NSBezierPath bezierPath];
    [hdiv moveToPoint:NSMakePoint(44, 54)];
    [hdiv lineToPoint:NSMakePoint(b.size.width - 44, 54)];
    [rgbHex(0x3B3126, 1.0) setStroke];
    [hdiv setLineWidth:1.0];
    [hdiv stroke];

    // 4. Instrument Bay: Left Cream VU + Center Amber CRT + Right Cream VU
    NSString *inCap = (_hasLiveAudio && _tele.voiced && _tele.detected_hz > 40.0f)
        ? [NSString stringWithFormat:@"INPUT · %@ %.0fHz", hzToNoteName(_tele.detected_hz), _tele.detected_hz]
        : @"INPUT · READY";
    float driveDb = _vals[PID_DRIVE] * 12.0f;
    NSString *outCap = (driveDb > 0.2f)
        ? [NSString stringWithFormat:@"OUTPUT · TUBE +%.0fdB", driveDb]
        : @"OUTPUT · CLEAN";

    [self drawCreamVuMeterInRect:NSMakeRect(46, 66, 156, 152) level01:_vuInSmooth  caption:inCap];
    [self drawAmberCrtInRect:NSMakeRect(216, 66, 368, 152)];
    [self drawCreamVuMeterInRect:NSMakeRect(598, 66, 156, 152) level01:_vuOutSmooth caption:outCap];

    // 5. Lower Hardware Deck — 3 Silkscreen-Framed Zones
    [self drawSectionFrame:NSMakeRect(46,  234, 342, 194) title:@"VOICE SHAPER"];
    [self drawSectionFrame:NSMakeRect(402, 234, 148, 194) title:@"MODE"];
    [self drawSectionFrame:NSMakeRect(564, 234, 190, 194) title:@"TUBE STAGE"];

    float pitchSt = -12.0f + _vals[PID_PITCH] * 24.0f;
    BOOL linkOn = (_vals[PID_LINK] >= 0.5f);
    float formNorm = linkOn ? _vals[PID_PITCH] : _vals[PID_FORMANT];
    float formSt = -12.0f + formNorm * 24.0f;

    [self drawBakeliteKnobInRect:_knobPitch
                            norm:_vals[PID_PITCH]
                           label:[NSString stringWithFormat:@"PITCH (%+.1f)", pitchSt]
                        scaleMin:@"-12" scaleMid:@"0" scaleMax:@"+12"
                         isLarge:YES hotPointer:NO dimmed:NO];

    [self drawChromeBatToggleInRect:_toggleLink isOn:linkOn];

    [self drawBakeliteKnobInRect:_knobFormant
                            norm:formNorm
                           label:[NSString stringWithFormat:@"FORMANT (%+.1f)", formSt]
                        scaleMin:@"-12" scaleMid:@"0" scaleMax:@"+12"
                         isLarge:YES hotPointer:NO dimmed:linkOn];

    int activeMode = (int)roundf(_vals[PID_MODE] * 2.0f);
    [self drawChickenHeadModeInRect:_modeDialRect activeMode:activeMode];

    [self drawBakeliteKnobInRect:_knobDrive
                            norm:_vals[PID_DRIVE]
                           label:[NSString stringWithFormat:@"DRIVE %.0f%%", _vals[PID_DRIVE] * 100.0f]
                        scaleMin:@"0" scaleMid:@"5" scaleMax:@"10"
                         isLarge:NO hotPointer:YES dimmed:NO];

    [self drawBakeliteKnobInRect:_knobMix
                            norm:_vals[PID_MIX]
                           label:[NSString stringWithFormat:@"MIX %.0f%%", _vals[PID_MIX] * 100.0f]
                        scaleMin:@"DRY" scaleMid:@"50" scaleMax:@"WET"
                         isLarge:NO hotPointer:NO dimmed:NO];
}

// ---------------------------------------------------------------------------
// Mouse Interaction
// ---------------------------------------------------------------------------

- (int)hitKnobAt:(NSPoint)pt {
    if (NSPointInRect(pt, NSInsetRect(_knobPitch,   -6, -6))) return PID_PITCH;
    if (NSPointInRect(pt, NSInsetRect(_knobFormant, -6, -6))) return PID_FORMANT;
    if (NSPointInRect(pt, NSInsetRect(_knobDrive,   -6, -6))) return PID_DRIVE;
    if (NSPointInRect(pt, NSInsetRect(_knobMix,     -6, -6))) return PID_MIX;
    return -1;
}

- (void)applyPresetIndex:(int)idx {
    _presetIdx = idx % 5;
    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) {
        [self beginHostEdit:i];
        [self writeHostParam:i norm:g_ui_presets[_presetIdx].norm[i]];
        [self endHostEdit:i];
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];

    // Click PROG preset plaque -> cycle factory presets
    if (NSPointInRect(pt, _presetRect)) {
        [self applyPresetIndex:(_presetIdx + 1) % 5];
        return;
    }

    // Click PILOT jewel -> toggle Active/Bypass
    if (NSPointInRect(pt, _pilotRect)) {
        float next = (_vals[PID_BYPASS] >= 0.5f) ? 0.0f : 1.0f;
        [self beginHostEdit:PID_BYPASS];
        [self writeHostParam:PID_BYPASS norm:next];
        [self endHostEdit:PID_BYPASS];
        [self setNeedsDisplay:YES];
        return;
    }

    // Click Amber CRT mode tabs (FORMANT / PITCH / SCOPE)
    for (int i = 0; i < 3; i++) {
        if (NSPointInRect(pt, _crtTabRect[i])) {
            _crtMode = i;
            [self setNeedsDisplay:YES];
            return;
        }
    }

    // Click Chrome Bat LINK Toggle
    if (NSPointInRect(pt, _toggleLink)) {
        float next = (_vals[PID_LINK] >= 0.5f) ? 0.0f : 1.0f;
        [self beginHostEdit:PID_LINK];
        [self writeHostParam:PID_LINK norm:next];
        [self endHostEdit:PID_LINK];
        if (next >= 0.5f) {
            [self beginHostEdit:PID_FORMANT];
            [self writeHostParam:PID_FORMANT norm:_vals[PID_PITCH]];
            [self endHostEdit:PID_FORMANT];
        }
        [self setNeedsDisplay:YES];
        return;
    }

    // Click Mode labels directly or click Chicken-Head dial to step through 3 detents
    for (int m = 0; m < 3; m++) {
        if (NSPointInRect(pt, _modeLabelRect[m])) {
            [self beginHostEdit:PID_MODE];
            [self writeHostParam:PID_MODE norm:(float)m / 2.0f];
            [self endHostEdit:PID_MODE];
            [self setNeedsDisplay:YES];
            return;
        }
    }
    if (NSPointInRect(pt, _modeDialRect)) {
        int nextMode = ((int)roundf(_vals[PID_MODE] * 2.0f) + 1) % 3;
        [self beginHostEdit:PID_MODE];
        [self writeHostParam:PID_MODE norm:(float)nextMode / 2.0f];
        [self endHostEdit:PID_MODE];
        [self setNeedsDisplay:YES];
        return;
    }

    // Rotary Knobs (vertical drag, Shift = 0.1 st fine control, double-click = reset)
    int pid = [self hitKnobAt:pt];
    if (pid >= 0) {
        if (event.clickCount >= 2) {
            float def = default_norm_for((uint32_t)pid);
            [self beginHostEdit:(uint32_t)pid];
            [self writeHostParam:(uint32_t)pid norm:def];
            [self endHostEdit:(uint32_t)pid];
            if (pid == PID_PITCH && _vals[PID_LINK] >= 0.5f) {
                [self beginHostEdit:PID_FORMANT];
                [self writeHostParam:PID_FORMANT norm:def];
                [self endHostEdit:PID_FORMANT];
            }
            [self setNeedsDisplay:YES];
            return;
        }
        _dragParam = pid;
        _dragStartPt = pt;
        _dragStartVal = _vals[pid];
        _dragging = YES;
        [self beginHostEdit:(uint32_t)pid];
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_dragging || _dragParam < 0) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BOOL fine = (event.modifierFlags & NSEventModifierFlagShift) != 0;
    CGFloat dy = _dragStartPt.y - pt.y;
    float sens = fine ? 0.0012f : 0.0052f;
    float next = fminf(1.0f, fmaxf(0.0f, _dragStartVal + (float)dy * sens));

    if (!fine && (_dragParam == PID_PITCH || _dragParam == PID_FORMANT)) {
        float st = roundf(-12.0f + next * 24.0f);
        next = (st + 12.0f) / 24.0f;
    }

    [self writeHostParam:(uint32_t)_dragParam norm:next];
    if (_dragParam == PID_PITCH && _vals[PID_LINK] >= 0.5f) {
        [self writeHostParam:PID_FORMANT norm:next];
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    (void)event;
    if (_dragging && _dragParam >= 0) [self endHostEdit:(uint32_t)_dragParam];
    _dragging = NO;
    _dragParam = -1;
}

@end

// ---------------------------------------------------------------------------
// VST3 IPlugView ("NSView") C Entry Points
// ---------------------------------------------------------------------------

void *lbb_ui_attach_to_nsview(void *parent_nsview, LbbUiCallbacks cb) {
    @autoreleasepool {
        NSView *parent = (__bridge NSView *)parent_nsview;
        if (!parent) return NULL;
        LbbFaceplateView *view = [[LbbFaceplateView alloc]
            initWithFrame:NSMakeRect(0, 0, LBB_UI_WIDTH, LBB_UI_HEIGHT)
                callbacks:cb];
        [parent addSubview:view];
        return (__bridge_retained void *)view;
    }
}

void lbb_ui_detach_view(void *view_ptr) {
    if (!view_ptr) return;
    @autoreleasepool {
        LbbFaceplateView *view = (__bridge_transfer LbbFaceplateView *)view_ptr;
        [view stopPolling];
        [view removeFromSuperview];
        (void)view;
    }
}

void lbb_ui_resize_view(void *view_ptr, int32_t width, int32_t height) {
    if (!view_ptr) return;
    @autoreleasepool {
        LbbFaceplateView *view = (__bridge LbbFaceplateView *)view_ptr;
        [view setFrameSize:NSMakeSize((CGFloat)width, (CGFloat)height)];
    }
}

// ---------------------------------------------------------------------------
// Apple AUv2 AUCocoaUIBase Factory Class (Logic Pro & GarageBand!)
// ---------------------------------------------------------------------------

@interface LittleBloodBoyCocoaViewFactory : NSObject <AUCocoaUIBase>
@end

@implementation LittleBloodBoyCocoaViewFactory

- (unsigned)interfaceVersion { return 0; }
- (NSString *)description { return @"LittleBloodBoy Model 74 Analog Studio Faceplate"; }

- (NSView *)uiViewForAudioUnit:(AudioUnit)inAudioUnit withSize:(NSSize)inPreferredSize {
    (void)inPreferredSize;
    return [[LbbFaceplateView alloc]
        initWithFrame:NSMakeRect(0, 0, LBB_UI_WIDTH, LBB_UI_HEIGHT)
            audioUnit:inAudioUnit];
}

@end

int32_t lbb_au_fill_cocoa_ui_info(void *out_info_ptr) {
    if (!out_info_ptr) return -50;
    @autoreleasepool {
        NSBundle *bundle = [NSBundle bundleForClass:[LittleBloodBoyCocoaViewFactory class]];
        if (!bundle) return -1;
        NSURL *url = [bundle bundleURL];
        if (!url) return -1;

        AudioUnitCocoaViewInfo *info = (AudioUnitCocoaViewInfo *)out_info_ptr;
        info->mCocoaAUViewBundleLocation = (__bridge_retained CFURLRef)url;
        info->mCocoaAUViewClass[0] = (__bridge_retained CFStringRef)@"LittleBloodBoyCocoaViewFactory";
        return 0;
    }
}