// automation_view.mm - see automation_view.h
#import "automation_view.h"
#import "sequencer_view.h"
#import "lang.h"
#include <algorithm>
#include <cmath>

static const int TPS = vs::SeqPattern::kTicksPerStep;
static const CGFloat kPad = 5; // 위아래 여백: 0과 1의 점도 잡히게

@implementation VSAutomationView {
    int _drag;      // 끄는 점, -1 = 없음
    BOOL _undoPushed;
    NSTrackingArea *_tracking;
    NSPoint _hover;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _drag = -1;
        _playTick = -1;
        _hover = NSMakePoint(-1, -1);
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (vs::AutoLane *)cur { return _pattern ? &_pattern->lanes[(size_t)MAX(0, MIN(_lane, vs::SeqPattern::kMaxLanes - 1))] : nullptr; }
- (CGFloat)yOf:(double)v { return kPad + (1 - v) * (self.bounds.size.height - 2 * kPad); }
- (double)valueAtY:(CGFloat)y { return MAX(0, MIN(1, 1 - (y - kPad) / (self.bounds.size.height - 2 * kPad))); }
- (int)totalTicks { return _pattern ? _pattern->ticks() : 16 * TPS; }

- (void)drawCurve:(const vs::AutoLane &)l color:(NSColor *)c width:(CGFloat)w points:(BOOL)pts
{
    if (l.count <= 0)
        return;
    const int total = [self totalTicks];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint([_grid xOfTick:0], [self yOf:l.pts[0].value])];
    for (int i = 0; i < l.count; i++)
        [p lineToPoint:NSMakePoint([_grid xOfTick:l.pts[(size_t)i].tick], [self yOf:l.pts[(size_t)i].value])];
    [p lineToPoint:NSMakePoint([_grid xOfTick:total], [self yOf:l.pts[(size_t)l.count - 1].value])];
    p.lineWidth = w;
    [c setStroke];
    [p stroke];
    if (!pts)
        return;
    for (int i = 0; i < l.count; i++) {
        const NSPoint q = NSMakePoint([_grid xOfTick:l.pts[(size_t)i].tick], [self yOf:l.pts[(size_t)i].value]);
        NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(q.x - 3.5, q.y - 3.5, 7, 7)];
        [(i == _drag ? NSColor.whiteColor : c) setFill];
        [dot fill];
    }
}

- (void)drawRect:(NSRect)dirty
{
    const NSRect b = self.bounds;
    [[NSColor colorWithWhite:0.13 alpha:1] setFill];
    NSRectFill(b);
    if (!_grid || !_pattern)
        return;
    const CGFloat lw = [_grid labelWidth];
    [[NSColor colorWithWhite:0.2 alpha:1] setFill];
    NSRectFill(NSMakeRect(0, 0, lw - 2, b.size.height));
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(lw, 0, b.size.width - lw, b.size.height));
    const int total = [self totalTicks];
    for (int t = 0; t <= total; t += TPS) { // 박과 마디 (피아노 롤과 같은 자리)
        if (t % (4 * TPS) != 0)
            continue;
        [[NSColor colorWithWhite:t % (16 * TPS) == 0 ? 0.42 : 0.26 alpha:1] setFill];
        NSRectFill(NSMakeRect([_grid xOfTick:t], 0, 1, b.size.height));
    }
    [[NSColor colorWithWhite:0.24 alpha:1] setFill]; // 가운데(0.5) 선
    NSRectFill(NSMakeRect(lw, floor([self yOf:0.5]), b.size.width - lw, 1));
    for (int l = 0; l < vs::SeqPattern::kMaxLanes; l++)
        if (l != _lane && _pattern->lanes[(size_t)l].used())
            [self drawCurve:_pattern->lanes[(size_t)l] color:[NSColor colorWithWhite:0.6 alpha:0.35] width:1 points:NO];
    vs::AutoLane *c = [self cur];
    NSColor *accent = [NSColor colorWithRed:1 green:0.62 blue:0.2 alpha:1];
    if (c && c->id != vs::AutoLane::kNone)
        [self drawCurve:*c color:accent width:1.5 points:YES];
    if (_playTick >= 0) {
        [[NSColor colorWithWhite:1 alpha:0.85] setFill];
        NSRectFill(NSMakeRect([_grid xOfTick:_playTick], 0, 1, b.size.height));
    }
    // 끌거나 가리키는 점의 값
    int show = _drag;
    if (show < 0 && c && _hover.x >= 0)
        show = [self pointAt:_hover];
    if (c && show >= 0 && show < c->count && self.delegate) {
        const vs::AutoPoint &pt = c->pts[(size_t)show];
        NSString *s = [self.delegate automationValueText:c->id value:pt.value];
        if (s.length) {
            NSDictionary *a = @{NSFontAttributeName : [NSFont systemFontOfSize:10], NSForegroundColorAttributeName : NSColor.whiteColor};
            const NSPoint q = NSMakePoint([_grid xOfTick:pt.tick] + 6, MAX(0, [self yOf:pt.value] - 14));
            [s drawAtPoint:q withAttributes:a];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
    if (!c || c->id == vs::AutoLane::kNone) {
        NSDictionary *a = @{NSFontAttributeName : [NSFont systemFontOfSize:10], NSForegroundColorAttributeName : [NSColor colorWithWhite:0.55 alpha:1]};
        [L(@"위 목록에서 파라미터를 고르면 이 레인에 오토메이션을 그릴 수 있습니다 (클릭 = 점, 끌기 = 옮기기, 오른쪽 클릭 = 지우기)", @"Pick a parameter above to draw its automation here (click = point, drag = move, right-click = delete)") drawAtPoint:NSMakePoint(lw + 8, b.size.height / 2 - 7) withAttributes:a];
    }
}

// MARK: - 편집

- (int)pointAt:(NSPoint)p
{
    vs::AutoLane *c = [self cur];
    if (!c)
        return -1;
    int best = -1;
    CGFloat bd = 7 * 7;
    for (int i = 0; i < c->count; i++) {
        const CGFloat dx = [_grid xOfTick:c->pts[(size_t)i].tick] - p.x, dy = [self yOf:c->pts[(size_t)i].value] - p.y;
        if (dx * dx + dy * dy <= bd)
            bd = dx * dx + dy * dy, best = i;
    }
    return best;
}

- (int)tickFor:(CGFloat)x event:(NSEvent *)e
{
    const double t = [_grid tickAtX:x];
    const int snap = (e.modifierFlags & NSEventModifierFlagControl) || _grid.snap <= 1 ? 1 : _grid.snap;
    const int q = snap <= 1 ? (int)std::lround(t) : (int)std::lround(t / snap) * snap;
    return MAX(0, MIN(q, [self totalTicks] - 1));
}

// 점을 tick 순서로 다시 놓는다. 끌던 점의 새 번호를 돌려준다
- (int)sortKeeping:(int)idx
{
    vs::AutoLane *c = [self cur];
    const vs::AutoPoint keep = c->pts[(size_t)idx];
    std::stable_sort(c->pts.begin(), c->pts.begin() + c->count, [](const vs::AutoPoint &a, const vs::AutoPoint &b) { return a.tick < b.tick; });
    for (int i = 0; i < c->count; i++)
        if (c->pts[(size_t)i].tick == keep.tick && c->pts[(size_t)i].value == keep.value)
            return i;
    return idx;
}

- (void)undoPoint
{
    if (!_undoPushed) {
        [_grid pushUndo];
        _undoPushed = YES;
    }
}

- (void)removePoint:(int)i
{
    vs::AutoLane *c = [self cur];
    if (!c || i < 0 || i >= c->count)
        return;
    [self undoPoint];
    std::copy(c->pts.begin() + i + 1, c->pts.begin() + c->count, c->pts.begin() + i);
    c->count--;
    [self.delegate automationChanged];
}

- (void)mouseDown:(NSEvent *)e
{
    vs::AutoLane *c = [self cur];
    if (!c || c->id == vs::AutoLane::kNone)
        return;
    _undoPushed = NO;
    const NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    int hit = [self pointAt:p];
    if (e.modifierFlags & NSEventModifierFlagOption) {
        [self removePoint:hit];
        _undoPushed = NO;
        [self setNeedsDisplay:YES];
        return;
    }
    if (hit < 0) {
        if (c->count >= vs::AutoLane::kMaxPoints)
            return;
        [self undoPoint];
        c->pts[(size_t)c->count++] = {(uint16_t)[self tickFor:p.x event:e], (float)[self valueAtY:p.y]};
        hit = [self sortKeeping:c->count - 1];
        [self.delegate automationChanged];
    }
    _drag = hit;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)e
{
    vs::AutoLane *c = [self cur];
    if (!c || _drag < 0 || _drag >= c->count)
        return;
    [self undoPoint];
    const NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    c->pts[(size_t)_drag] = {(uint16_t)[self tickFor:p.x event:e], (float)[self valueAtY:p.y]};
    _drag = [self sortKeeping:_drag];
    [self.delegate automationChanged];
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)e
{
    _drag = -1;
    _undoPushed = NO;
    [self setNeedsDisplay:YES];
}

- (void)rightMouseDown:(NSEvent *)e
{
    _undoPushed = NO;
    [self removePoint:[self pointAt:[self convertPoint:e.locationInWindow fromView:nil]]];
    _undoPushed = NO;
    [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas
{
    if (_tracking)
        [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
    [super updateTrackingAreas];
}

- (void)mouseMoved:(NSEvent *)e
{
    _hover = [self convertPoint:e.locationInWindow fromView:nil];
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)e
{
    _hover = NSMakePoint(-1, -1);
    [self setNeedsDisplay:YES];
}

- (void)setLane:(int)v { _lane = MAX(0, MIN(v, vs::SeqPattern::kMaxLanes - 1)); [self setNeedsDisplay:YES]; }
- (void)setPattern:(vs::SeqPattern *)p { _pattern = p; [self setNeedsDisplay:YES]; }
- (void)setPlayTick:(double)v
{
    if (v != _playTick) {
        _playTick = v;
        [self setNeedsDisplay:YES];
    }
}

@end
