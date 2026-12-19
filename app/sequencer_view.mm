// sequencer_view.mm
#import "sequencer_view.h"

static const CGFloat kLabelW = 34;
static const BOOL kBlack[12] = {NO, YES, NO, YES, NO, NO, YES, NO, YES, NO, YES, NO};

@implementation VSSequencerView {
    BOOL _paintOn;  // 드래그 중 칠하는 값
    int _lastStep, _lastNote;
    CGFloat _scrollAccum;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _lowNote = 48;
        _rows = 24;
        _playStep = -1;
        _cursorStep = -1;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (CGFloat)rowH { return self.bounds.size.height / _rows; }
- (CGFloat)colW { return (self.bounds.size.width - kLabelW) / MAX(1, _pattern ? _pattern->steps : 16); }

- (void)drawRect:(NSRect)dirty
{
    const NSRect b = self.bounds;
    const int steps = _pattern ? _pattern->steps : 16;
    const CGFloat rh = [self rowH], cw = [self colW];
    [[NSColor colorWithWhite:0.16 alpha:1] setFill];
    NSRectFill(b);
    NSDictionary *label = @{
        NSFontAttributeName : [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular],
        NSForegroundColorAttributeName : [NSColor colorWithWhite:0.75 alpha:1]
    };
    static NSString *const names[12] = {@"C", @"C#", @"D", @"D#", @"E", @"F", @"F#", @"G", @"G#", @"A", @"A#", @"B"};
    for (int r = 0; r < _rows; r++) {
        const int note = _lowNote + (_rows - 1 - r);
        const CGFloat y = r * rh;
        const BOOL black = kBlack[note % 12];
        [[NSColor colorWithWhite:black ? 0.13 : 0.2 alpha:1] setFill];
        NSRectFill(NSMakeRect(kLabelW, y, b.size.width - kLabelW, rh));
        [[NSColor colorWithWhite:black ? 0.25 : 0.85 alpha:1] setFill];
        NSRectFill(NSMakeRect(0, y, kLabelW - 2, rh));
        if (note % 12 == 0 || rh >= 11) {
            NSString *s = [NSString stringWithFormat:@"%@%d", names[note % 12], note / 12 - 1];
            NSDictionary *a = black ? label : @{
                NSFontAttributeName : label[NSFontAttributeName],
                NSForegroundColorAttributeName : [NSColor colorWithWhite:0.15 alpha:1]
            };
            [s drawAtPoint:NSMakePoint(3, y + (rh - 11) / 2) withAttributes:a];
        }
        if (note % 12 == 0) { // 옥타브 경계
            [[NSColor colorWithWhite:0.4 alpha:1] setFill];
            NSRectFill(NSMakeRect(kLabelW, y + rh - 1, b.size.width - kLabelW, 1));
        }
    }
    for (int s = 0; s <= steps; s++) { // 박 경계는 진하게
        [[NSColor colorWithWhite:s % 4 == 0 ? 0.45 : 0.27 alpha:1] setFill];
        NSRectFill(NSMakeRect(kLabelW + s * cw, 0, s % 4 == 0 ? 1.5 : 1, b.size.height));
    }
    if (_playStep >= 0 && _playStep < steps) {
        [[NSColor colorWithRed:1 green:1 blue:1 alpha:0.10] setFill];
        NSRectFillUsingOperation(NSMakeRect(kLabelW + _playStep * cw, 0, cw, b.size.height), NSCompositingOperationSourceOver);
    }
    if (_cursorStep >= 0 && _cursorStep < steps) {
        [[NSColor colorWithRed:0.4 green:0.75 blue:1 alpha:0.9] setStroke];
        NSBezierPath *p = [NSBezierPath bezierPathWithRect:NSMakeRect(kLabelW + _cursorStep * cw + 1, 1, cw - 2, b.size.height - 2)];
        p.lineWidth = 1.5;
        [p stroke];
    }
    if (!_pattern)
        return;
    for (int s = 0; s < steps; s++)
        for (int r = 0; r < _rows; r++) {
            const int note = _lowNote + (_rows - 1 - r);
            if (note < 0 || note > 127 || !_pattern->on[(size_t)s][(size_t)note])
                continue;
            const BOOL hot = s == _playStep;
            [(hot ? [NSColor colorWithRed:1 green:0.75 blue:0.45 alpha:1] : [NSColor colorWithRed:0.95 green:0.5 blue:0.2 alpha:1]) setFill];
            NSRect cell = NSMakeRect(kLabelW + s * cw + 1.5, r * rh + 1, cw - 3, rh - 2);
            [[NSBezierPath bezierPathWithRoundedRect:cell xRadius:2 yRadius:2] fill];
        }
    // 보이는 범위 밖에 있는 노트 표시 (위/아래 가장자리에 점)
    for (int s = 0; s < steps; s++) {
        BOOL above = NO, below = NO;
        for (int n = 0; n < 128; n++)
            if (_pattern->on[(size_t)s][(size_t)n]) {
                above |= n >= _lowNote + _rows;
                below |= n < _lowNote;
            }
        [[NSColor colorWithRed:0.95 green:0.5 blue:0.2 alpha:0.8] setFill];
        if (above)
            NSRectFill(NSMakeRect(kLabelW + s * cw + cw / 2 - 3, 0, 6, 2));
        if (below)
            NSRectFill(NSMakeRect(kLabelW + s * cw + cw / 2 - 3, b.size.height - 2, 6, 2));
    }
}

- (BOOL)cellAt:(NSPoint)p step:(int *)step note:(int *)note
{
    if (!_pattern || p.x < kLabelW)
        return NO;
    const int s = (int)((p.x - kLabelW) / [self colW]);
    const int r = (int)(p.y / [self rowH]);
    if (s < 0 || s >= _pattern->steps || r < 0 || r >= _rows)
        return NO;
    *step = s;
    *note = _lowNote + (_rows - 1 - r);
    return *note >= 0 && *note <= 127;
}

- (void)mouseDown:(NSEvent *)e
{
    int s, n;
    if (![self cellAt:[self convertPoint:e.locationInWindow fromView:nil] step:&s note:&n])
        return;
    _paintOn = !_pattern->on[(size_t)s][(size_t)n];
    _pattern->on[(size_t)s][(size_t)n] = _paintOn;
    _lastStep = s, _lastNote = n;
    if (_paintOn)
        [self.delegate sequencerPreviewNote:n];
    [self.delegate sequencerPatternChanged];
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)e
{
    int s, n;
    if (![self cellAt:[self convertPoint:e.locationInWindow fromView:nil] step:&s note:&n])
        return;
    if (s == _lastStep && n == _lastNote)
        return;
    _lastStep = s, _lastNote = n;
    if (_pattern->on[(size_t)s][(size_t)n] == _paintOn)
        return;
    _pattern->on[(size_t)s][(size_t)n] = _paintOn;
    [self.delegate sequencerPatternChanged];
    [self setNeedsDisplay:YES];
}

- (void)scrollWheel:(NSEvent *)e // 위아래로 음역 이동
{
    _scrollAccum += e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.1 : 1);
    int d = (int)_scrollAccum;
    if (!d)
        return;
    _scrollAccum -= d;
    self.lowNote = MAX(0, MIN(_lowNote + d, 128 - _rows));
}

- (void)setLowNote:(int)v { _lowNote = v; [self setNeedsDisplay:YES]; }
- (void)setPlayStep:(int)v
{
    if (v == _playStep)
        return;
    _playStep = v;
    [self setNeedsDisplay:YES];
}
- (void)setCursorStep:(int)v { _cursorStep = v; [self setNeedsDisplay:YES]; }
- (void)setPattern:(vs::SeqPattern *)p { _pattern = p; [self setNeedsDisplay:YES]; }

@end
