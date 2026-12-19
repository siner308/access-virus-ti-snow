// keyboard_view.mm
#import "keyboard_view.h"

static const BOOL kBlack[12] = {NO, YES, NO, YES, NO, NO, YES, NO, YES, NO, YES, NO};
static const int kWhiteIndex[12] = {0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6}; // 흰 건반 기준 위치

@implementation VSKeyboardView {
    int _mouseNote;          // 마우스로 누른 노트, -1 = 없음
    NSMutableSet<NSNumber *> *_keysDown; // PC 키보드로 누른 노트
    NSMutableDictionary<NSString *, NSNumber *> *_keyNote; // 누른 글쇠 → 노트 (옥타브를 바꿔도 맞게 뗀다)
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _lowNote = 48;
        _octaves = 4;
        _velocity = 100;
        _mouseNote = -1;
        _keysDown = [NSMutableSet set];
        _keyNote = [NSMutableDictionary dictionary];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (BOOL)becomeFirstResponder
{
    [self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)resignFirstResponder
{
    [self allUp];
    [self setNeedsDisplay:YES];
    return YES;
}

- (int)whiteCount { return _octaves * 7 + 1; }

- (CGFloat)whiteWidth { return self.bounds.size.width / [self whiteCount]; }

- (NSRect)rectForNote:(int)note
{
    const int rel = note - _lowNote;
    if (rel < 0 || rel > _octaves * 12)
        return NSZeroRect;
    const int oct = rel / 12, pc = rel % 12;
    const CGFloat ww = [self whiteWidth], h = self.bounds.size.height;
    const CGFloat x = (oct * 7 + kWhiteIndex[pc]) * ww;
    if (!kBlack[pc])
        return NSMakeRect(x, 0, ww, h);
    const CGFloat bw = ww * 0.62;
    return NSMakeRect(x + ww - bw / 2, 0, bw, h * 0.62);
}

- (BOOL)isDown:(int)note { return note == _mouseNote || [_keysDown containsObject:@(note)]; }

- (void)drawRect:(NSRect)dirty
{
    const NSRect b = self.bounds;
    [[NSColor colorWithWhite:0.12 alpha:1] setFill];
    NSRectFill(b);
    const int top = _lowNote + _octaves * 12;
    NSDictionary *label = @{
        NSFontAttributeName : [NSFont systemFontOfSize:9],
        NSForegroundColorAttributeName : [NSColor colorWithWhite:0.35 alpha:1]
    };
    for (int n = _lowNote; n <= top; n++) {
        if (kBlack[n % 12])
            continue;
        NSRect r = NSInsetRect([self rectForNote:n], 0.5, 0);
        [([self isDown:n] ? [NSColor colorWithRed:0.95 green:0.55 blue:0.25 alpha:1] : [NSColor colorWithWhite:0.93 alpha:1]) setFill];
        NSRectFill(r);
        [[NSColor colorWithWhite:0.55 alpha:1] setFill];
        NSRectFill(NSMakeRect(NSMaxX(r), 0, 1, r.size.height));
        if (n % 12 == 0) {
            NSString *s = [NSString stringWithFormat:@"C%d", n / 12 - 1];
            [s drawAtPoint:NSMakePoint(r.origin.x + 3, r.size.height - 13) withAttributes:label];
        }
    }
    for (int n = _lowNote; n <= top; n++) {
        if (!kBlack[n % 12])
            continue;
        NSRect r = [self rectForNote:n];
        [([self isDown:n] ? [NSColor colorWithRed:0.9 green:0.45 blue:0.15 alpha:1] : [NSColor colorWithWhite:0.15 alpha:1]) setFill];
        NSRectFill(r);
    }
    if (self.window.firstResponder == self) { // 포커스 표시: PC 키보드 연주 중
        [[NSColor colorWithRed:0.95 green:0.55 blue:0.25 alpha:1] setStroke];
        NSBezierPath *p = [NSBezierPath bezierPathWithRect:NSInsetRect(b, 1, 1)];
        p.lineWidth = 2;
        [p stroke];
    }
}

- (int)noteAt:(NSPoint)p
{
    const int top = _lowNote + _octaves * 12;
    for (int n = _lowNote; n <= top; n++) // 검은 건반이 위에 있다
        if (kBlack[n % 12] && NSPointInRect(p, [self rectForNote:n]))
            return n;
    for (int n = _lowNote; n <= top; n++)
        if (!kBlack[n % 12] && NSPointInRect(p, [self rectForNote:n]))
            return n;
    return -1;
}

- (void)mouseDown:(NSEvent *)e
{
    [self.window makeFirstResponder:self];
    const int n = [self noteAt:[self convertPoint:e.locationInWindow fromView:nil]];
    if (n < 0)
        return;
    _mouseNote = n;
    [self.sink noteOn:n velocity:_velocity];
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)e
{
    const int n = [self noteAt:[self convertPoint:e.locationInWindow fromView:nil]];
    if (n == _mouseNote)
        return;
    if (_mouseNote >= 0)
        [self.sink noteOff:_mouseNote];
    _mouseNote = n;
    if (n >= 0)
        [self.sink noteOn:n velocity:_velocity];
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)e
{
    if (_mouseNote >= 0)
        [self.sink noteOff:_mouseNote];
    _mouseNote = -1;
    [self setNeedsDisplay:YES];
}

- (int)offsetForKey:(NSString *)k
{
    static NSString *const keys = @"awsedftgyhujkolp;";
    const NSRange r = [keys rangeOfString:k];
    return r.location == NSNotFound ? -1 : (int)r.location;
}

- (void)keyDown:(NSEvent *)e
{
    NSString *k = e.charactersIgnoringModifiers.lowercaseString;
    if (k.length != 1 || (e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) {
        [super keyDown:e];
        return;
    }
    if (e.isARepeat)
        return;
    if ([k isEqualToString:@" "]) {
        [self.sink togglePlay];
        return;
    }
    if ([k isEqualToString:@"z"] || [k isEqualToString:@"x"]) {
        self.lowNote = MAX(0, MIN(_lowNote + ([k isEqualToString:@"z"] ? -12 : 12), 127 - _octaves * 12));
        return;
    }
    if ([k isEqualToString:@"c"] || [k isEqualToString:@"v"]) {
        self.velocity = MAX(1, MIN(_velocity + ([k isEqualToString:@"c"] ? -16 : 16), 127));
        if ([self.sink respondsToSelector:@selector(keyboardVelocityChanged:)])
            [self.sink keyboardVelocityChanged:_velocity];
        return;
    }
    const int off = [self offsetForKey:k];
    if (off < 0) {
        [super keyDown:e];
        return;
    }
    // PC 키보드는 가운데 옥타브(왼쪽에서 두 번째 C)부터 친다
    const int n = _lowNote + 12 + off;
    if (n > 127 || _keyNote[k])
        return;
    _keyNote[k] = @(n);
    [_keysDown addObject:@(n)];
    [self.sink noteOn:n velocity:_velocity];
    [self setNeedsDisplay:YES];
}

- (void)keyUp:(NSEvent *)e
{
    NSString *k = e.charactersIgnoringModifiers.lowercaseString;
    NSNumber *n = k.length == 1 ? _keyNote[k] : nil;
    if (!n) {
        [super keyUp:e];
        return;
    }
    [_keyNote removeObjectForKey:k];
    [_keysDown removeObject:n];
    [self.sink noteOff:n.intValue];
    [self setNeedsDisplay:YES];
}

- (void)setLowNote:(int)lowNote
{
    _lowNote = lowNote;
    [self setNeedsDisplay:YES];
}

- (void)allUp
{
    for (NSNumber *n in _keysDown)
        [self.sink noteOff:n.intValue];
    [_keysDown removeAllObjects];
    [_keyNote removeAllObjects];
    if (_mouseNote >= 0)
        [self.sink noteOff:_mouseNote];
    _mouseNote = -1;
    [self setNeedsDisplay:YES];
}

@end
