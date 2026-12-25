#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#import <math.h>
#import "lbb_ui.h"

/*
 * LittleBloodBoy — Vintage Hardware Rack Cocoa NSView
 * Shared across Steinberg VST3 (IPlugView "NSView") and Apple AUv2 (AUCocoaUIBase).
 * Inspired by Soundtoys Little AlterBoy: brushed aluminum faceplate, crimson Blood accents,
 * glowing LED readouts, Pitch & Formant knobs, Link switch, 3-way Mode toggle, Drive & Mix.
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

typedef enum {
    CTRL_NONE = -1,
    CTRL_PITCH = 0,
    CTRL_FORMANT = 1,
    CTRL_DRIVE = 4,
    CTRL_MIX = 5,
} ActiveKnob;

@interface LbbFaceplateView : NSView {
    LbbUiCallbacks _cb;
    AudioUnit _au;
    BOOL _isAU;
    float _vals[LBB_NUM_PARAMS];
    NSTimer *_pollTimer;

    // Drag state
    int _dragParam;
    NSPoint _dragStartPt;
    float _dragStartVal;
    BOOL _dragging;

    // Layout rects (flipped coordinates: origin top-left)
    NSRect _knobPitch;
    NSRect _knobFormant;
    NSRect _btnLink;
    NSRect _modeSeg[3];
    NSRect _knobDrive;
    NSRect _knobMix;
    NSRect _btnBypass;
}
- (instancetype)initWithFrame:(NSRect)frame callbacks:(LbbUiCallbacks)cb;
- (instancetype)initWithFrame:(NSRect)frame audioUnit:(AudioUnit)au;
- (void)stopPolling;
@end

static float au_plain_to_norm(uint32_t pid, float plain) {
    switch (pid) {
        case PID_PITCH:
        case PID_FORMANT:
            return fminf(1.0f, fmaxf(0.0f, (plain + 12.0f) / 24.0f));
        case PID_LINK:
        case PID_BYPASS:
            return plain >= 0.5f ? 1.0f : 0.0f;
        case PID_MODE:
            return fminf(1.0f, fmaxf(0.0f, roundf(plain) / 2.0f));
        case PID_DRIVE:
        case PID_MIX:
            return fminf(1.0f, fmaxf(0.0f, plain / 100.0f));
        default:
            return fminf(1.0f, fmaxf(0.0f, plain));
    }
}

static float au_norm_to_plain(uint32_t pid, float norm) {
    float n = fminf(1.0f, fmaxf(0.0f, norm));
    switch (pid) {
        case PID_PITCH:
        case PID_FORMANT:
            return -12.0f + n * 24.0f;
        case PID_LINK:
        case PID_BYPASS:
            return n >= 0.5f ? 1.0f : 0.0f;
        case PID_MODE:
            return roundf(n * 2.0f);
        case PID_DRIVE:
        case PID_MIX:
            return n * 100.0f;
        default:
            return n;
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

@implementation LbbFaceplateView

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }

- (void)setupLayout {
    _knobPitch   = NSMakeRect(42,  74, 102, 102);
    _btnLink     = NSMakeRect(160, 106, 52, 34);
    _knobFormant = NSMakeRect(228, 74, 102, 102);

    _modeSeg[0]  = NSMakeRect(354, 82, 104, 28);
    _modeSeg[1]  = NSMakeRect(354, 116, 104, 28);
    _modeSeg[2]  = NSMakeRect(354, 150, 104, 28);

    _knobDrive   = NSMakeRect(480, 76, 66, 66);
    _knobMix     = NSMakeRect(558, 76, 66, 66);
    _btnBypass   = NSMakeRect(496, 178, 112, 28);
}

- (void)commonInit {
    [self setupLayout];
    _dragParam = CTRL_NONE;
    _dragging = NO;
    for (int i = 0; i < LBB_NUM_PARAMS; i++) {
        _vals[i] = default_norm_for((uint32_t)i);
    }
    [self pullFromHost];
    _pollTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 30.0)
                                                  target:self
                                                selector:@selector(onPollTimer:)
                                                userInfo:nil
                                                 repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_pollTimer forMode:NSRunLoopCommonModes];
}

- (instancetype)initWithFrame:(NSRect)frame callbacks:(LbbUiCallbacks)cb {
    self = [super initWithFrame:frame];
    if (self) {
        _cb = cb;
        _isAU = NO;
        _au = NULL;
        [self commonInit];
    }
    return self;
}

- (instancetype)initWithFrame:(NSRect)frame audioUnit:(AudioUnit)au {
    self = [super initWithFrame:frame];
    if (self) {
        memset(&_cb, 0, sizeof(_cb));
        _isAU = YES;
        _au = au;
        [self commonInit];
    }
    return self;
}

- (void)stopPolling {
    if (_pollTimer) {
        [_pollTimer invalidate];
        _pollTimer = nil;
    }
}

- (void)dealloc {
    [self stopPolling];
#if !__has_feature(objc_arc)
    [super dealloc];
#endif
}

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
    if (!_isAU && _cb.begin_edit) {
        _cb.begin_edit(_cb.ctx, pid);
    }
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
    if (!_isAU && _cb.end_edit) {
        _cb.end_edit(_cb.ctx, pid);
    }
}

- (void)pullFromHost {
    BOOL changed = NO;
    for (uint32_t i = 0; i < LBB_NUM_PARAMS; i++) {
        if (_dragging && (int)i == _dragParam) continue;
        float v = [self readHostParam:i];
        if (fabsf(v - _vals[i]) > 0.0005f) {
            _vals[i] = v;
            changed = YES;
        }
    }
    if (changed) {
        [self setNeedsDisplay:YES];
    }
}

- (void)onPollTimer:(NSTimer *)t {
    (void)t;
    [self pullFromHost];
}

// ---------------------------------------------------------------------------
// Drawing Helpers
// ---------------------------------------------------------------------------

- (void)drawScrewAt:(NSPoint)c radius:(CGFloat)r {
    NSBezierPath *outer = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - r, c.y - r, r * 2, r * 2)];
    [[NSColor colorWithCalibratedWhite:0.12 alpha:1.0] setFill];
    [outer fill];

    NSBezierPath *head = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(c.x - r + 1.2, c.y - r + 1.2, (r - 1.2) * 2, (r - 1.2) * 2)];
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithCalibratedWhite:0.48 alpha:1.0]
                                                  endingColor:[NSColor colorWithCalibratedWhite:0.22 alpha:1.0]];
    [g drawInBezierPath:head angle:135];
#if !__has_feature(objc_arc)
    [g release];
#endif

    NSBezierPath *slot = [NSBezierPath bezierPath];
    [slot moveToPoint:NSMakePoint(c.x - r * 0.55, c.y - r * 0.35)];
    [slot lineToPoint:NSMakePoint(c.x + r * 0.55, c.y + r * 0.35)];
    [[NSColor colorWithCalibratedWhite:0.10 alpha:0.9] setStroke];
    [slot setLineWidth:1.6];
    [slot stroke];
}

- (void)drawLedDisplay:(NSRect)r text:(NSString *)txt active:(BOOL)active {
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4];
    [[NSColor colorWithCalibratedRed:0.06 green:0.04 blue:0.04 alpha:1.0] setFill];
    [bg fill];
    [[NSColor colorWithCalibratedWhite:0.28 alpha:0.8] setStroke];
    [bg setLineWidth:1.0];
    [bg stroke];

    NSColor *col = active
        ? [NSColor colorWithCalibratedRed:1.0 green:0.32 blue:0.18 alpha:1.0]
        : [NSColor colorWithCalibratedRed:0.45 green:0.18 blue:0.14 alpha:0.75];

    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    [ps setAlignment:NSTextAlignmentCenter];
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: col,
        NSParagraphStyleAttributeName: ps,
    };
    NSRect tr = NSMakeRect(r.origin.x, r.origin.y + 3, r.size.width, r.size.height - 4);
    [txt drawInRect:tr withAttributes:attrs];
#if !__has_feature(objc_arc)
    [ps release];
#endif
}

- (void)drawKnobInRect:(NSRect)r
                 title:(NSString *)title
             valueText:(NSString *)valText
                  norm:(float)norm
                accent:(NSColor *)accent
               bipolar:(BOOL)bipolar
                dimmed:(BOOL)dimmed {
    CGFloat cx = NSMidX(r);
    CGFloat cy = NSMidY(r);
    CGFloat rad = r.size.width * 0.42;

    // Angles in flipped coords (0 = right, +90 = down, 135 = bottom-left, 405 = bottom-right)
    CGFloat startDeg = 135.0;
    CGFloat sweepDeg = 270.0;
    CGFloat valDeg = startDeg + sweepDeg * norm;

    // Background track arc
    NSBezierPath *track = [NSBezierPath bezierPath];
    [track appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy)
                                      radius:rad + 6.5
                                  startAngle:startDeg
                                    endAngle:startDeg + sweepDeg
                                   clockwise:NO];
    [[NSColor colorWithCalibratedWhite:0.13 alpha:0.9] setStroke];
    [track setLineWidth:4.5];
    [track setLineCapStyle:NSLineCapStyleRound];
    [track stroke];

    // Active value arc
    NSBezierPath *arc = [NSBezierPath bezierPath];
    if (bipolar) {
        CGFloat midDeg = startDeg + sweepDeg * 0.5;
        if (valDeg >= midDeg) {
            [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:rad + 6.5 startAngle:midDeg endAngle:valDeg clockwise:NO];
        } else {
            [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:rad + 6.5 startAngle:valDeg endAngle:midDeg clockwise:NO];
        }
    } else {
        [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:rad + 6.5 startAngle:startDeg endAngle:valDeg clockwise:NO];
    }
    [(dimmed ? [accent colorWithAlphaComponent:0.35] : accent) setStroke];
    [arc setLineWidth:4.5];
    [arc setLineCapStyle:NSLineCapStyleRound];
    [arc stroke];

    // Outer metallic skirt + drop shadow
    NSBezierPath *shadow = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - rad + 1, cy - rad + 3, rad * 2, rad * 2)];
    [[NSColor colorWithCalibratedWhite:0.0 alpha:0.45] setFill];
    [shadow fill];

    NSBezierPath *skirt = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - rad, cy - rad, rad * 2, rad * 2)];
    NSGradient *skirtGrad = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithCalibratedWhite:0.34 alpha:1.0]
                                                          endingColor:[NSColor colorWithCalibratedWhite:0.12 alpha:1.0]];
    [skirtGrad drawInBezierPath:skirt angle:90];
#if !__has_feature(objc_arc)
    [skirtGrad release];
#endif

    // Inner bakelite cap
    CGFloat capR = rad * 0.78;
    NSBezierPath *cap = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - capR, cy - capR, capR * 2, capR * 2)];
    NSGradient *capGrad = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithCalibratedWhite:0.20 alpha:1.0]
                                                        endingColor:[NSColor colorWithCalibratedWhite:0.08 alpha:1.0]];
    [capGrad drawInBezierPath:cap angle:90];
#if !__has_feature(objc_arc)
    [capGrad release];
#endif
    [[NSColor colorWithCalibratedWhite:0.42 alpha:0.35] setStroke];
    [cap setLineWidth:1.0];
    [cap stroke];

    // Pointer indicator line
    CGFloat radAngle = valDeg * M_PI / 180.0;
    NSPoint p0 = NSMakePoint(cx + cos(radAngle) * (capR * 0.28), cy + sin(radAngle) * (capR * 0.28));
    NSPoint p1 = NSMakePoint(cx + cos(radAngle) * (capR * 0.88), cy + sin(radAngle) * (capR * 0.88));
    NSBezierPath *ptr = [NSBezierPath bezierPath];
    [ptr moveToPoint:p0];
    [ptr lineToPoint:p1];
    [(dimmed ? [NSColor colorWithCalibratedWhite:0.5 alpha:0.6] : [NSColor colorWithCalibratedWhite:0.96 alpha:1.0]) setStroke];
    [ptr setLineWidth:2.6];
    [ptr setLineCapStyle:NSLineCapStyleRound];
    [ptr stroke];

    // Title label above knob
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    [ps setAlignment:NSTextAlignmentCenter];
    NSDictionary *titleAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.86 alpha:1.0],
        NSParagraphStyleAttributeName: ps,
    };
    [title drawInRect:NSMakeRect(r.origin.x - 10, r.origin.y - 22, r.size.width + 20, 16) withAttributes:titleAttrs];

    // Value readout below knob
    if (r.size.width >= 90) {
        [self drawLedDisplay:NSMakeRect(cx - 38, r.origin.y + r.size.height + 12, 76, 24)
                        text:valText
                      active:!dimmed];
    } else {
        NSDictionary *valAttrs = @{
            NSFontAttributeName: [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: accent,
            NSParagraphStyleAttributeName: ps,
        };
        [valText drawInRect:NSMakeRect(r.origin.x - 8, r.origin.y + r.size.height + 8, r.size.width + 16, 16)
             withAttributes:valAttrs];
    }
#if !__has_feature(objc_arc)
    [ps release];
#endif
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;

    // 1. Vintage brushed dark gunmetal / warm aluminum faceplate
    NSGradient *bg = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithCalibratedRed:0.17 green:0.175 blue:0.185 alpha:1.0]
                                                   endingColor:[NSColor colorWithCalibratedRed:0.11 green:0.115 blue:0.125 alpha:1.0]];
    [bg drawInRect:b angle:90];
#if !__has_feature(objc_arc)
    [bg release];
#endif

    // Subtle horizontal brushed grain lines
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.018] setStroke];
    NSBezierPath *grain = [NSBezierPath bezierPath];
    for (CGFloat y = 2; y < b.size.height; y += 3) {
        [grain moveToPoint:NSMakePoint(0, y)];
        [grain lineToPoint:NSMakePoint(b.size.width, y)];
    }
    [grain setLineWidth:1.0];
    [grain stroke];

    // Inner recessed chassis border
    NSBezierPath *frame = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 7, 7) xRadius:8 yRadius:8];
    [[NSColor colorWithCalibratedWhite:0.35 alpha:0.35] setStroke];
    [frame setLineWidth:1.2];
    [frame stroke];

    // 4 corner rack screws
    [self drawScrewAt:NSMakePoint(19, 19) radius:6];
    [self drawScrewAt:NSMakePoint(b.size.width - 19, 19) radius:6];
    [self drawScrewAt:NSMakePoint(19, b.size.height - 19) radius:6];
    [self drawScrewAt:NSMakePoint(b.size.width - 19, b.size.height - 19) radius:6];

    // 2. Top Header Bar — Brand Badge + Subtitle
    NSBezierPath *badge = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(36, 14, 18, 18) xRadius:4 yRadius:4];
    [[NSColor colorWithCalibratedRed:0.86 green:0.16 blue:0.14 alpha:1.0] setFill];
    [badge fill];
    NSBezierPath *drop = [NSBezierPath bezierPath];
    [drop moveToPoint:NSMakePoint(45, 17)];
    [drop curveToPoint:NSMakePoint(45, 29) controlPoint1:NSMakePoint(50.5, 23) controlPoint2:NSMakePoint(49.5, 29)];
    [drop curveToPoint:NSMakePoint(45, 17) controlPoint1:NSMakePoint(40.5, 29) controlPoint2:NSMakePoint(39.5, 23)];
    [[NSColor whiteColor] setFill];
    [drop fill];

    NSDictionary *brandAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:15 weight:NSFontWeightHeavy],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.95 alpha:1.0],
    };
    [@"LITTLE BLOOD BOY" drawAtPoint:NSMakePoint(62, 13) withAttributes:brandAttrs];

    NSDictionary *subAttrs = @{
        NSFontAttributeName: [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedRed:0.88 green:0.34 blue:0.26 alpha:0.9],
    };
    [@"BLOOD LANG DSP  •  PITCH / FORMANT / TUBE" drawAtPoint:NSMakePoint(234, 16) withAttributes:subAttrs];

    // Hairline divider under header
    NSBezierPath *div = [NSBezierPath bezierPath];
    [div moveToPoint:NSMakePoint(28, 42)];
    [div lineToPoint:NSMakePoint(b.size.width - 28, 42)];
    [[NSColor colorWithCalibratedWhite:0.32 alpha:0.55] setStroke];
    [div setLineWidth:1.0];
    [div stroke];

    // Section dividers
    NSBezierPath *sdiv = [NSBezierPath bezierPath];
    [sdiv moveToPoint:NSMakePoint(342, 54)];
    [sdiv lineToPoint:NSMakePoint(342, b.size.height - 34)];
    [sdiv moveToPoint:NSMakePoint(470, 54)];
    [sdiv lineToPoint:NSMakePoint(470, b.size.height - 34)];
    [[NSColor colorWithCalibratedWhite:0.28 alpha:0.45] setStroke];
    [sdiv setLineWidth:1.0];
    [sdiv stroke];

    // 3. Pitch & Formant Knobs
    float pitchSt = -12.0f + _vals[PID_PITCH] * 24.0f;
    BOOL linkOn = _vals[PID_LINK] >= 0.5f;
    float formantNorm = linkOn ? _vals[PID_PITCH] : _vals[PID_FORMANT];
    float formantSt = -12.0f + formantNorm * 24.0f;

    NSColor *crimson = [NSColor colorWithCalibratedRed:0.96 green:0.28 blue:0.18 alpha:1.0];
    NSColor *amber   = [NSColor colorWithCalibratedRed:0.98 green:0.64 blue:0.16 alpha:1.0];
    NSColor *cyan    = [NSColor colorWithCalibratedRed:0.26 green:0.78 blue:0.94 alpha:1.0];

    [self drawKnobInRect:_knobPitch
                   title:@"PITCH"
               valueText:[NSString stringWithFormat:@"%+.1f st", pitchSt]
                    norm:_vals[PID_PITCH]
                  accent:crimson
                 bipolar:YES
                  dimmed:NO];

    [self drawKnobInRect:_knobFormant
                   title:@"FORMANT"
               valueText:[NSString stringWithFormat:@"%+.1f st", formantSt]
                    norm:formantNorm
                  accent:crimson
                 bipolar:YES
                  dimmed:linkOn];

    // 4. LINK Illuminated Pill Button
    NSBezierPath *linkPath = [NSBezierPath bezierPathWithRoundedRect:_btnLink xRadius:6 yRadius:6];
    if (linkOn) {
        [[NSColor colorWithCalibratedRed:0.86 green:0.24 blue:0.16 alpha:1.0] setFill];
    } else {
        [[NSColor colorWithCalibratedWhite:0.16 alpha:1.0] setFill];
    }
    [linkPath fill];
    [[NSColor colorWithCalibratedWhite:(linkOn ? 0.95 : 0.35) alpha:0.8] setStroke];
    [linkPath setLineWidth:1.2];
    [linkPath stroke];

    NSMutableParagraphStyle *cps = [[NSMutableParagraphStyle alloc] init];
    [cps setAlignment:NSTextAlignmentCenter];
    NSDictionary *linkAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:10 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: linkOn ? [NSColor whiteColor] : [NSColor colorWithCalibratedWhite:0.68 alpha:1.0],
        NSParagraphStyleAttributeName: cps,
    };
    [@"LINK" drawInRect:NSMakeRect(_btnLink.origin.x, _btnLink.origin.y + 10, _btnLink.size.width, 16) withAttributes:linkAttrs];

    // 5. 3-Way Mode Selector (TRANSPOSE / QUANTIZE / ROBOT)
    NSDictionary *modeTitleAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.86 alpha:1.0],
        NSParagraphStyleAttributeName: cps,
    };
    [@"MODE" drawInRect:NSMakeRect(354, 52, 104, 16) withAttributes:modeTitleAttrs];

    int activeMode = (int)roundf(_vals[PID_MODE] * 2.0f);
    NSArray<NSString *> *modeNames = @[@"TRANSPOSE", @"QUANTIZE", @"ROBOT"];
    for (int m = 0; m < 3; m++) {
        NSRect mr = _modeSeg[m];
        BOOL sel = (m == activeMode);
        NSBezierPath *mp = [NSBezierPath bezierPathWithRoundedRect:mr xRadius:5 yRadius:5];
        if (sel) {
            [[NSColor colorWithCalibratedRed:0.24 green:0.10 blue:0.09 alpha:1.0] setFill];
        } else {
            [[NSColor colorWithCalibratedWhite:0.14 alpha:1.0] setFill];
        }
        [mp fill];
        [(sel ? crimson : [NSColor colorWithCalibratedWhite:0.30 alpha:0.7]) setStroke];
        [mp setLineWidth:(sel ? 1.5 : 1.0)];
        [mp stroke];

        // Status LED dot
        NSRect dot = NSMakeRect(mr.origin.x + 8, NSMidY(mr) - 3.5, 7, 7);
        NSBezierPath *dp = [NSBezierPath bezierPathWithOvalInRect:dot];
        [(sel ? crimson : [NSColor colorWithCalibratedWhite:0.24 alpha:1.0]) setFill];
        [dp fill];

        NSDictionary *ma = @{
            NSFontAttributeName: [NSFont systemFontOfSize:10 weight:NSFontWeightBold],
            NSForegroundColorAttributeName: sel ? [NSColor whiteColor] : [NSColor colorWithCalibratedWhite:0.65 alpha:1.0],
        };
        [modeNames[m] drawAtPoint:NSMakePoint(mr.origin.x + 21, mr.origin.y + 7) withAttributes:ma];
    }

    // 6. DRIVE & MIX Knobs + BYPASS Switch
    [self drawKnobInRect:_knobDrive
                   title:@"DRIVE"
               valueText:[NSString stringWithFormat:@"%.0f%%", _vals[PID_DRIVE] * 100.0f]
                    norm:_vals[PID_DRIVE]
                  accent:amber
                 bipolar:NO
                  dimmed:NO];

    [self drawKnobInRect:_knobMix
                   title:@"MIX"
               valueText:[NSString stringWithFormat:@"%.0f%%", _vals[PID_MIX] * 100.0f]
                    norm:_vals[PID_MIX]
                  accent:cyan
                 bipolar:NO
                  dimmed:NO];

    BOOL bypassed = _vals[PID_BYPASS] >= 0.5f;
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:_btnBypass xRadius:6 yRadius:6];
    [(bypassed ? [NSColor colorWithCalibratedWhite:0.22 alpha:1.0]
               : [NSColor colorWithCalibratedRed:0.12 green:0.24 blue:0.16 alpha:1.0]) setFill];
    [bp fill];
    [(bypassed ? [NSColor colorWithCalibratedWhite:0.45 alpha:1.0]
               : [NSColor colorWithCalibratedRed:0.28 green:0.86 blue:0.46 alpha:0.9]) setStroke];
    [bp setLineWidth:1.3];
    [bp stroke];

    NSDictionary *bpAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:10 weight:NSFontWeightBold],
        NSForegroundColorAttributeName: bypassed ? [NSColor colorWithCalibratedWhite:0.75 alpha:1.0]
                                                 : [NSColor colorWithCalibratedRed:0.42 green:0.98 blue:0.58 alpha:1.0],
        NSParagraphStyleAttributeName: cps,
    };
    [(bypassed ? @"BYPASSED" : @"ACTIVE") drawInRect:NSMakeRect(_btnBypass.origin.x, _btnBypass.origin.y + 7, _btnBypass.size.width, 16)
                                      withAttributes:bpAttrs];

    // Footer hint
    NSDictionary *hintAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:9.5 weight:NSFontWeightRegular],
        NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.50 alpha:1.0],
    };
    [@"Drag knobs vertically  •  Shift-drag for fine 0.1 st  •  Double-click to reset"
        drawAtPoint:NSMakePoint(36, b.size.height - 23) withAttributes:hintAttrs];

#if !__has_feature(objc_arc)
    [cps release];
#endif
}

// ---------------------------------------------------------------------------
// Mouse Interaction
// ---------------------------------------------------------------------------

- (int)hitKnobAt:(NSPoint)pt {
    if (NSPointInRect(pt, NSInsetRect(_knobPitch, -8, -8)))   return PID_PITCH;
    if (NSPointInRect(pt, NSInsetRect(_knobFormant, -8, -8))) return PID_FORMANT;
    if (NSPointInRect(pt, NSInsetRect(_knobDrive, -8, -8)))   return PID_DRIVE;
    if (NSPointInRect(pt, NSInsetRect(_knobMix, -8, -8)))     return PID_MIX;
    return CTRL_NONE;
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];

    // Toggle LINK
    if (NSPointInRect(pt, _btnLink)) {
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

    // Mode 3-way switch
    for (int m = 0; m < 3; m++) {
        if (NSPointInRect(pt, _modeSeg[m])) {
            [self beginHostEdit:PID_MODE];
            [self writeHostParam:PID_MODE norm:(float)m / 2.0f];
            [self endHostEdit:PID_MODE];
            [self setNeedsDisplay:YES];
            return;
        }
    }

    // Bypass toggle
    if (NSPointInRect(pt, _btnBypass)) {
        float next = (_vals[PID_BYPASS] >= 0.5f) ? 0.0f : 1.0f;
        [self beginHostEdit:PID_BYPASS];
        [self writeHostParam:PID_BYPASS norm:next];
        [self endHostEdit:PID_BYPASS];
        [self setNeedsDisplay:YES];
        return;
    }

    // Knobs
    int pid = [self hitKnobAt:pt];
    if (pid != CTRL_NONE) {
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
    if (!_dragging || _dragParam == CTRL_NONE) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BOOL fine = (event.modifierFlags & NSEventModifierFlagShift) != 0;
    // In flipped coordinates, dragging UP decreases pt.y
    CGFloat dy = _dragStartPt.y - pt.y;
    float sens = fine ? 0.0012f : 0.0055f;
    float next = fminf(1.0f, fmaxf(0.0f, _dragStartVal + (float)dy * sens));

    // Semitone snap on Pitch & Formant when Shift is NOT held (just like Little AlterBoy!)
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
    if (_dragging && _dragParam != CTRL_NONE) {
        [self endHostEdit:(uint32_t)_dragParam];
    }
    _dragging = NO;
    _dragParam = CTRL_NONE;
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
// Apple AUv2 AUCocoaUIBase Factory Class (used by Logic Pro & GarageBand!)
// ---------------------------------------------------------------------------

@interface LittleBloodBoyCocoaViewFactory : NSObject <AUCocoaUIBase>
@end

@implementation LittleBloodBoyCocoaViewFactory

- (unsigned)interfaceVersion {
    return 0;
}

- (NSString *)description {
    return @"LittleBloodBoy Vintage Faceplate";
}

- (NSView *)uiViewForAudioUnit:(AudioUnit)inAudioUnit withSize:(NSSize)inPreferredSize {
    (void)inPreferredSize;
    LbbFaceplateView *v = [[LbbFaceplateView alloc]
        initWithFrame:NSMakeRect(0, 0, LBB_UI_WIDTH, LBB_UI_HEIGHT)
            audioUnit:inAudioUnit];
#if !__has_feature(objc_arc)
    return [v autorelease];
#else
    return v;
#endif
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