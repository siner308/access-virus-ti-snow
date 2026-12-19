// sequencer_view.mm - see sequencer_view.h
#import "sequencer_view.h"
#include <algorithm>
#include <climits>
#include <cmath>
#include <vector>

static const CGFloat kLabelW = 34;
static const BOOL kBlack[12] = {NO, YES, NO, YES, NO, NO, YES, NO, YES, NO, YES, NO};
static const int TPS = vs::SeqPattern::kTicksPerStep;

typedef NS_ENUM(NSInteger, VSDrag) { VSDragNone, VSDragCreate, VSDragMove, VSDragEnd, VSDragStart, VSDragBand, VSDragErase };

@implementation VSSequencerView {
    std::vector<bool> _sel;                   // 선택 (노트 번호별)
    std::vector<vs::SeqPattern> _undo, _redo; // 되돌리기
    VSDrag _drag;
    NSPoint _down;              // 누른 자리 (뷰 좌표)
    int _downTick, _downNote;   // 누른 자리의 틱과 음높이
    int _hit;                   // 누른 노트
    std::vector<vs::SeqNote> _orig; // 끌기 시작 때의 노트들
    BOOL _moved, _undoPushed;
    int _copyBase;              // ⌥ 끌기 복사 전의 노트 수, -1 = 복사 아님
    int _lastPreviewNote;
    NSRect _band;
    std::vector<bool> _bandBase; // 사각형 선택 전의 선택 (⇧)
    CGFloat _scrollAccum;
    double _viewStart;   // 보이는 첫 틱 (가로 스크롤)
    double _visible;     // 보이는 틱 수 (가로 줌), 0 = 패턴 전체
    NSTrackingArea *_tracking;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _lowNote = 48;
        _rows = 24;
        _playStep = -1;
        _playTick = -1;
        _cursorStep = -1;
        _snap = TPS;
        _newLength = TPS;
        _hit = -1;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

// MARK: - 좌표

- (int)totalTicks { return _pattern ? _pattern->ticks() : 16 * TPS; }
- (CGFloat)rowH { return self.bounds.size.height / _rows; }
- (double)visibleTicks
{
    const double total = MAX(1, [self totalTicks]);
    return _visible > 0 ? MIN(_visible, total) : total;
}
- (CGFloat)tickW { return (self.bounds.size.width - kLabelW) / [self visibleTicks]; }
- (CGFloat)labelWidth { return kLabelW; }
- (CGFloat)xOfTick:(double)t { return kLabelW + (t - _viewStart) * [self tickW]; }
- (double)tickAtX:(CGFloat)x { return _viewStart + (x - kLabelW) / [self tickW]; }
- (void)clampView
{
    const double total = MAX(1, [self totalTicks]);
    if (_visible > 0)
        _visible = MAX(TPS, MIN(_visible, total)); // 16분 한 칸 ~ 패턴 전체
    if (_visible >= total)
        _visible = 0;
    _viewStart = MAX(0, MIN(_viewStart, total - [self visibleTicks]));
}
// 가로 줌: 마우스 아래 시점을 그대로 둔 채로
- (void)zoomX:(double)factor at:(CGFloat)x
{
    const double anchor = [self tickAtX:MAX(kLabelW, x)];
    const double frac = (MAX(kLabelW, x) - kLabelW) / MAX(1, self.bounds.size.width - kLabelW);
    _visible = [self visibleTicks] / factor;
    [self clampView];
    _viewStart = anchor - frac * [self visibleTicks];
    [self clampView];
    [self setNeedsDisplay:YES];
}
- (CGFloat)yOfNote:(int)n { return (_lowNote + _rows - 1 - n) * [self rowH]; }
- (int)noteAtY:(CGFloat)y { return _lowNote + _rows - 1 - (int)std::floor(y / [self rowH]); }
- (NSRect)rectOf:(const vs::SeqNote &)n
{
    const CGFloat x0 = [self xOfTick:n.start], x1 = [self xOfTick:n.start + n.len];
    return NSMakeRect(x0, [self yOfNote:n.pitch], MAX(3, x1 - x0), [self rowH]);
}
- (int)snapDown:(double)t { return _snap <= 1 ? (int)std::floor(t) : (int)std::floor(t / _snap) * _snap; }
- (int)snapRound:(double)t { return _snap <= 1 ? (int)std::lround(t) : (int)std::lround(t / _snap) * _snap; }
- (int)gridStep:(NSEvent *)e { return (e.modifierFlags & NSEventModifierFlagControl) || _snap <= 1 ? 1 : _snap; }

// MARK: - 그리기

// Logic처럼 세기를 색으로: 약하면 파랑·초록, 세면 주황·빨강
static NSColor *velColor(int v, BOOL sel)
{
    const double t = MAX(0, MIN(1, (v - 1) / 126.0));
    const double hue = 0.55 - 0.55 * t; // 0.55(청록) → 0(빨강)
    return [NSColor colorWithHue:hue saturation:sel ? 0.55 : 0.8 brightness:sel ? 1.0 : 0.88 alpha:1];
}

- (void)drawRect:(NSRect)dirty
{
    [_linkedView setNeedsDisplay:YES]; // 가로 스크롤·줌·되돌리기가 레인에도 보이게
    const NSRect b = self.bounds;
    const CGFloat rh = [self rowH], tw = [self tickW];
    const int total = [self totalTicks];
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
    // 세로선: 격자(가늘게), 16분 칸, 박(진하게), 마디(가장 진하게)
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(kLabelW, 0, b.size.width - kLabelW, b.size.height)); // 건반 이름 칸 위로 넘치지 않게
    int fine = _snap > 1 && _snap < TPS && _snap * tw >= 4 ? _snap : TPS;
    while (fine * tw < 3 && fine < 16 * TPS) // 많이 줄였을 때: 선이 뭉치지 않게 굵은 단위만
        fine *= 2;
    for (int t = 0; t <= total; t += fine) {
        double w = 1, c = 0.22;
        if (t % (16 * TPS) == 0)
            w = 2, c = 0.55;
        else if (t % (4 * TPS) == 0)
            w = 1.5, c = 0.42;
        else if (t % TPS == 0)
            c = 0.28;
        [[NSColor colorWithWhite:c alpha:1] setFill];
        NSRectFill(NSMakeRect([self xOfTick:t], 0, w, b.size.height));
    }
    if (_cursorStep >= 0 && _cursorStep * TPS < total) {
        [[NSColor colorWithRed:0.4 green:0.75 blue:1 alpha:0.9] setStroke];
        NSBezierPath *p = [NSBezierPath
            bezierPathWithRect:NSMakeRect([self xOfTick:_cursorStep * TPS] + 1, 1, TPS * tw - 2, b.size.height - 2)];
        p.lineWidth = 1.5;
        [p stroke];
    }
    if (!_pattern) {
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    [self fixSelection];
    NSDictionary *inNote = @{
        NSFontAttributeName : [NSFont systemFontOfSize:8 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : [NSColor colorWithWhite:0.08 alpha:0.85]
    };
    std::vector<int> above(total + 1, 0), below(total + 1, 0);
    for (int i = 0; i < _pattern->count; i++) {
        const vs::SeqNote &n = _pattern->notes[(size_t)i];
        if (n.start >= total)
            continue;
        if (n.pitch >= _lowNote + _rows) {
            above[n.start] = 1;
            continue;
        }
        if (n.pitch < _lowNote) {
            below[n.start] = 1;
            continue;
        }
        const BOOL sel = _sel[(size_t)i];
        const BOOL playing = _playTick >= n.start && _playTick < n.start + n.len;
        NSRect r = NSInsetRect([self rectOf:n], 0.5, 1);
        r.size.width = MIN(r.size.width, [self xOfTick:total] - r.origin.x);
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:2 yRadius:2];
        [(playing ? [velColor(n.vel, sel) blendedColorWithFraction:0.35 ofColor:NSColor.whiteColor] : velColor(n.vel, sel)) setFill];
        [p fill];
        [(sel ? NSColor.whiteColor : [NSColor colorWithWhite:0 alpha:0.45]) setStroke];
        p.lineWidth = sel ? 1.5 : 1;
        [p stroke];
        if (r.size.width > 26 && rh >= 9) {
            NSString *s = [NSString stringWithFormat:@"%@%d", names[n.pitch % 12], n.pitch / 12 - 1];
            [s drawAtPoint:NSMakePoint(r.origin.x + 3, r.origin.y + (r.size.height - 10) / 2) withAttributes:inNote];
        }
    }
    // 보이는 범위 밖의 노트 (위/아래 가장자리에 점)
    [[NSColor colorWithRed:0.95 green:0.5 blue:0.2 alpha:0.8] setFill];
    for (int t = 0; t < total; t++) {
        if (above[t])
            NSRectFill(NSMakeRect([self xOfTick:t], 0, MAX(4, TPS * tw / 2), 2));
        if (below[t])
            NSRectFill(NSMakeRect([self xOfTick:t], b.size.height - 2, MAX(4, TPS * tw / 2), 2));
    }
    if (_drag == VSDragBand) {
        [[NSColor colorWithRed:0.5 green:0.7 blue:1 alpha:0.15] setFill];
        NSRectFillUsingOperation(_band, NSCompositingOperationSourceOver);
        [[NSColor colorWithRed:0.6 green:0.8 blue:1 alpha:0.8] setStroke];
        [NSBezierPath strokeRect:_band];
    }
    if (_playTick >= 0) { // 재생 위치
        [[NSColor colorWithWhite:1 alpha:0.85] setFill];
        NSRectFill(NSMakeRect([self xOfTick:_playTick], 0, 1, b.size.height));
    }
    if (_visible > 0) { // 확대했을 때: 아래에 지금 보는 구간
        const CGFloat w = b.size.width - kLabelW;
        [[NSColor colorWithWhite:1 alpha:0.12] setFill];
        NSRectFillUsingOperation(NSMakeRect(kLabelW, b.size.height - 4, w, 4), NSCompositingOperationSourceOver);
        [[NSColor colorWithWhite:1 alpha:0.5] setFill];
        NSRectFillUsingOperation(NSMakeRect(kLabelW + w * _viewStart / total, b.size.height - 4, MAX(8, w * [self visibleTicks] / total), 4),
                                 NSCompositingOperationSourceOver);
    }
    [NSGraphicsContext restoreGraphicsState];
}

// MARK: - 노트 찾기와 편집

- (void)fixSelection
{
    if (_pattern && _sel.size() != (size_t)_pattern->count)
        _sel.resize((size_t)_pattern->count, false);
}

typedef NS_ENUM(NSInteger, VSZone) { VSZoneBody, VSZoneStart, VSZoneEnd };

// 맨 위(나중에 그린) 노트부터 찾는다
- (int)noteAt:(NSPoint)p zone:(VSZone *)zone
{
    if (!_pattern)
        return -1;
    for (int i = _pattern->count - 1; i >= 0; i--) {
        const vs::SeqNote &n = _pattern->notes[(size_t)i];
        if (n.start >= [self totalTicks])
            continue;
        const NSRect r = [self rectOf:n];
        if (!NSPointInRect(p, r))
            continue;
        const CGFloat edge = MIN(6, MAX(3, r.size.width / 4));
        if (zone)
            *zone = p.x >= NSMaxX(r) - edge ? VSZoneEnd : (r.size.width >= 14 && p.x <= r.origin.x + edge ? VSZoneStart : VSZoneBody);
        return i;
    }
    return -1;
}

- (void)pushUndo
{
    if (!_pattern)
        return;
    _undo.push_back(*_pattern);
    if (_undo.size() > 100)
        _undo.erase(_undo.begin());
    _redo.clear();
}

- (void)changed
{
    [self fixSelection];
    [self.delegate sequencerPatternChanged];
    [self setNeedsDisplay:YES];
}

- (void)reportSelection
{
    [self fixSelection];
    for (size_t i = 0; i < _sel.size(); i++)
        if (_sel[i]) {
            [self.delegate sequencerSelectionVelocity:_pattern->notes[i].vel];
            return;
        }
    [self.delegate sequencerSelectionVelocity:-1];
}

- (void)selectOnly:(int)i
{
    std::fill(_sel.begin(), _sel.end(), false);
    if (i >= 0 && i < (int)_sel.size())
        _sel[(size_t)i] = true;
}

- (int)addNote:(vs::SeqNote)n
{
    if (_pattern->count >= vs::SeqPattern::kMaxNotes)
        return -1;
    _pattern->notes[(size_t)_pattern->count] = n;
    _sel.push_back(false);
    return _pattern->count++;
}

- (void)deleteWhere:(bool (^)(int i))pred
{
    int w = 0;
    std::vector<bool> keep;
    for (int i = 0; i < _pattern->count; i++)
        if (!pred(i)) {
            _pattern->notes[(size_t)w++] = _pattern->notes[(size_t)i];
            keep.push_back(_sel[(size_t)i]);
        }
    _pattern->count = w;
    _sel = keep;
}

- (BOOL)anySelected
{
    return std::find(_sel.begin(), _sel.end(), true) != _sel.end();
}

- (void)preview:(int)note velocity:(int)v
{
    _lastPreviewNote = note;
    [self.delegate sequencerPreviewNote:note velocity:v];
}

// MARK: - 마우스

- (VSSeqTool)toolFor:(NSEvent *)e
{
    if (e.modifierFlags & NSEventModifierFlagCommand) // 보조 도구 (Logic의 ⌘ 클릭 도구)
        return _tool == VSSeqToolPencil ? VSSeqToolPointer : VSSeqToolPencil;
    return _tool;
}

- (void)mouseDown:(NSEvent *)e
{
    [self.window makeFirstResponder:self];
    if (!_pattern)
        return;
    [self fixSelection];
    const NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (p.x < kLabelW)
        return;
    _down = p;
    _downTick = (int)std::floor([self tickAtX:p.x]);
    _downNote = [self noteAtY:p.y];
    _moved = NO, _undoPushed = NO;
    _copyBase = -1;
    _drag = VSDragNone;
    VSZone zone = VSZoneBody;
    const int hit = [self noteAt:p zone:&zone];
    const VSSeqTool tool = [self toolFor:e];
    const BOOL shift = (e.modifierFlags & NSEventModifierFlagShift) != 0;

    if (tool == VSSeqToolEraser) {
        _drag = VSDragErase;
        if (hit >= 0) {
            [self pushUndo], _undoPushed = YES;
            [self deleteWhere:^bool(int i) { return i == hit; }];
            [self changed];
        }
        return;
    }
    if (hit >= 0) {
        if (shift && zone == VSZoneBody) { // ⇧ 클릭: 선택에 더하거나 빼기
            _sel[(size_t)hit] = !_sel[(size_t)hit];
            [self reportSelection];
            [self setNeedsDisplay:YES];
            return;
        }
        if (!_sel[(size_t)hit])
            [self selectOnly:hit];
        if (e.modifierFlags & NSEventModifierFlagOption && zone == VSZoneBody) { // ⌥ 끌기: 복사본을 옮긴다
            [self pushUndo], _undoPushed = YES;
            const int n = _pattern->count;
            _copyBase = n;
            std::vector<int> picked;
            for (int i = 0; i < n; i++)
                if (_sel[(size_t)i])
                    picked.push_back(i);
            std::fill(_sel.begin(), _sel.end(), false);
            int newHit = hit;
            for (int i : picked) {
                const int j = [self addNote:_pattern->notes[(size_t)i]];
                if (j < 0)
                    break;
                _sel[(size_t)j] = true;
                if (i == hit)
                    newHit = j;
            }
            _hit = newHit;
        } else
            _hit = hit;
        _drag = zone == VSZoneEnd ? VSDragEnd : zone == VSZoneStart ? VSDragStart : VSDragMove;
        _orig.assign(_pattern->notes.begin(), _pattern->notes.begin() + _pattern->count);
        const vs::SeqNote &n = _pattern->notes[(size_t)_hit];
        if (_drag == VSDragMove)
            [self preview:n.pitch velocity:n.vel];
        [self reportSelection];
        [self setNeedsDisplay:YES];
        return;
    }
    if (tool == VSSeqToolPointer) { // 빈 곳: 사각형 선택
        _drag = VSDragBand;
        if (!shift)
            std::fill(_sel.begin(), _sel.end(), false);
        _bandBase = _sel;
        _band = NSMakeRect(p.x, p.y, 0, 0);
        [self reportSelection];
        [self setNeedsDisplay:YES];
        return;
    }
    // 연필로 빈 곳: 새 노트 (마지막 길이), 끌면 길이
    if (_downNote < 0 || _downNote > 127 || _downTick >= [self totalTicks])
        return;
    [self pushUndo], _undoPushed = YES;
    vs::SeqNote n;
    n.start = (uint16_t)MAX(0, [self snapDown:[self tickAtX:p.x]]);
    if (e.modifierFlags & NSEventModifierFlagControl)
        n.start = (uint16_t)MAX(0, _downTick);
    n.len = (uint16_t)MAX(1, MIN(_newLength, [self totalTicks] - n.start));
    n.pitch = (uint8_t)_downNote;
    n.vel = _pattern->velocity;
    const int i = [self addNote:n];
    if (i < 0)
        return;
    [self selectOnly:i];
    _hit = i;
    _drag = VSDragCreate;
    _orig.assign(_pattern->notes.begin(), _pattern->notes.begin() + _pattern->count);
    [self preview:n.pitch velocity:n.vel];
    [self reportSelection];
    [self changed];
}

- (void)mouseDragged:(NSEvent *)e
{
    if (!_pattern || _drag == VSDragNone)
        return;
    const NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    const int total = [self totalTicks];
    const int g = [self gridStep:e];
    if (!_moved && std::hypot(p.x - _down.x, p.y - _down.y) < 3)
        return;
    _moved = YES;
    switch (_drag) {
    case VSDragErase: {
        const int hit = [self noteAt:p zone:nullptr];
        if (hit >= 0) {
            if (!_undoPushed)
                [self pushUndo], _undoPushed = YES;
            [self deleteWhere:^bool(int i) { return i == hit; }];
            [self changed];
        }
        return;
    }
    case VSDragBand: {
        _band = NSMakeRect(MIN(p.x, _down.x), MIN(p.y, _down.y), std::fabs(p.x - _down.x), std::fabs(p.y - _down.y));
        for (int i = 0; i < _pattern->count; i++)
            _sel[(size_t)i] = _bandBase[(size_t)i] || NSIntersectsRect(_band, [self rectOf:_pattern->notes[(size_t)i]]);
        [self reportSelection];
        [self setNeedsDisplay:YES];
        return;
    }
    default:
        break;
    }
    if (!_undoPushed)
        [self pushUndo], _undoPushed = YES;
    const vs::SeqNote &h0 = _orig[(size_t)_hit];
    const double t = [self tickAtX:p.x];
    if (_drag == VSDragCreate || _drag == VSDragEnd) { // 끝을 끈다: 잡은 노트의 길이 차이를 선택 전체에
        const int end = g > 1 ? (int)std::lround(t / g) * g : (int)std::lround(t);
        const int d = std::max(end, h0.start + g) - (h0.start + h0.len);
        for (int i = 0; i < _pattern->count; i++)
            if (_sel[(size_t)i] && (size_t)i < _orig.size()) {
                const vs::SeqNote &o = _orig[(size_t)i];
                _pattern->notes[(size_t)i].len = (uint16_t)std::max(1, std::min(o.len + d, total - o.start));
            }
        _newLength = _pattern->notes[(size_t)_hit].len;
    } else if (_drag == VSDragStart) { // 앞을 끈다: 끝은 그대로
        const int st = g > 1 ? (int)std::lround(t / g) * g : (int)std::lround(t);
        const int d = std::min(st, h0.start + h0.len - 1) - h0.start;
        for (int i = 0; i < _pattern->count; i++)
            if (_sel[(size_t)i] && (size_t)i < _orig.size()) {
                const vs::SeqNote &o = _orig[(size_t)i];
                const int ns = std::max(0, std::min(o.start + d, o.start + o.len - 1));
                _pattern->notes[(size_t)i].start = (uint16_t)ns;
                _pattern->notes[(size_t)i].len = (uint16_t)(o.start + o.len - ns);
            }
        _newLength = _pattern->notes[(size_t)_hit].len;
    } else if (_drag == VSDragMove) { // 옮기기: 시간은 격자만큼, 음높이는 줄만큼
        int dt = (int)std::lround((p.x - _down.x) / [self tickW]);
        if (g > 1) // 잡은 노트의 시작을 격자에 맞춘다
            dt = (int)std::lround((h0.start + dt) / (double)g) * g - h0.start;
        int dn = [self noteAtY:p.y] - _downNote;
        int minS = INT_MAX, maxE = 0, minP = 127, maxP = 0;
        for (int i = 0; i < _pattern->count; i++)
            if (_sel[(size_t)i] && (size_t)i < _orig.size()) {
                const vs::SeqNote &o = _orig[(size_t)i];
                minS = std::min(minS, (int)o.start), maxE = std::max(maxE, o.start + 1);
                minP = std::min(minP, (int)o.pitch), maxP = std::max(maxP, (int)o.pitch);
            }
        dt = std::max(dt, -minS), dt = std::min(dt, total - maxE); // 패턴 안에서
        dn = std::max(dn, -minP), dn = std::min(dn, 127 - maxP);
        for (int i = 0; i < _pattern->count; i++)
            if (_sel[(size_t)i] && (size_t)i < _orig.size()) {
                const vs::SeqNote &o = _orig[(size_t)i];
                _pattern->notes[(size_t)i].start = (uint16_t)(o.start + dt);
                _pattern->notes[(size_t)i].pitch = (uint8_t)(o.pitch + dn);
                _pattern->notes[(size_t)i].len = (uint16_t)std::max(1, std::min((int)o.len, total - (o.start + dt)));
            }
        const vs::SeqNote &h = _pattern->notes[(size_t)_hit];
        if (h.pitch != _lastPreviewNote)
            [self preview:h.pitch velocity:h.vel];
    }
    [self changed];
}

- (void)mouseUp:(NSEvent *)e
{
    if (_drag == VSDragBand) {
        _drag = VSDragNone;
        [self setNeedsDisplay:YES];
        return;
    }
    if (_drag == VSDragMove && !_moved && _hit >= 0 && !(e.modifierFlags & NSEventModifierFlagShift)) {
        [self selectOnly:_hit]; // 선택된 여럿 중 하나를 그냥 클릭: 그것만 선택
        [self reportSelection];
    }
    if (_drag == VSDragMove && !_moved && _copyBase >= 0) { // ⌥ 클릭만 하고 끌지 않음: 복사 취소
        _pattern->count = _copyBase;
        _sel.assign((size_t)_copyBase, false);
        if (!_undo.empty())
            _undo.pop_back();
        [self changed];
    }
    _drag = VSDragNone;
    _hit = -1;
    [self setNeedsDisplay:YES];
}

- (void)rightMouseDown:(NSEvent *)e // 오른쪽 클릭: 그 노트를 지운다
{
    const NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    const int hit = [self noteAt:p zone:nullptr];
    if (hit < 0)
        return;
    [self pushUndo];
    [self deleteWhere:^bool(int i) { return i == hit; }];
    [self reportSelection];
    [self changed];
}

// 커서: 노트 끝은 ↔, 지우개는 십자
- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (_tracking)
        [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseMoved:(NSEvent *)e
{
    const NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    VSZone zone = VSZoneBody;
    const int hit = [self noteAt:p zone:&zone];
    if ([self toolFor:e] == VSSeqToolEraser)
        [NSCursor.crosshairCursor set];
    else if (hit >= 0 && zone != VSZoneBody)
        [NSCursor.resizeLeftRightCursor set];
    else
        [NSCursor.arrowCursor set];
}

- (void)mouseExited:(NSEvent *)e { [NSCursor.arrowCursor set]; }

// 스크롤 (Logic처럼): 위아래 = 음역, ⇧ 또는 가로 스와이프 = 시간, ⌥ = 가로 줌, ⌘ = 세로 줌
- (void)scrollWheel:(NSEvent *)e
{
    const NSEventModifierFlags m = e.modifierFlags;
    const BOOL precise = e.hasPreciseScrollingDeltas;
    const NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    double dy = e.scrollingDeltaY, dx = e.scrollingDeltaX;
    if (m & NSEventModifierFlagOption) { // 가로 줌
        const double d = precise ? dy * 0.01 : dy * 0.1;
        [self zoomX:std::exp(d) at:p.x];
        return;
    }
    if (m & NSEventModifierFlagCommand) { // 세로 줌: 보이는 줄 수
        _scrollAccum += dy * (precise ? 0.1 : 1);
        const int d = (int)_scrollAccum;
        if (!d)
            return;
        _scrollAccum -= d;
        const int mid = _lowNote + _rows / 2;
        _rows = MAX(12, MIN(_rows - d, 60));
        self.lowNote = MAX(0, MIN(mid - _rows / 2, 128 - _rows));
        return;
    }
    if (m & NSEventModifierFlagShift) { // ⇧: 마우스 휠의 위아래를 가로로
        if (std::fabs(dx) < std::fabs(dy))
            dx = dy;
        dy = 0;
    }
    if (std::fabs(dx) > std::fabs(dy)) { // 가로 스크롤
        if (_visible <= 0)
            return;
        const double px = precise ? dx : dx * 12;
        _viewStart -= px / [self tickW];
        [self clampView];
        [self setNeedsDisplay:YES];
        return;
    }
    _scrollAccum += dy * (precise ? 0.1 : 1);
    int d = (int)_scrollAccum;
    if (!d)
        return;
    _scrollAccum -= d;
    self.lowNote = MAX(0, MIN(_lowNote + d, 128 - _rows));
}

- (void)magnifyWithEvent:(NSEvent *)e // 트랙패드 핀치: 가로 줌
{
    [self zoomX:1 + e.magnification at:[self convertPoint:e.locationInWindow fromView:nil].x];
}

// MARK: - 키

- (void)undo
{
    if (_undo.empty())
        return;
    _redo.push_back(*_pattern);
    *_pattern = _undo.back();
    _undo.pop_back();
    _sel.assign((size_t)_pattern->count, false);
    [self reportSelection];
    [self changed];
}

- (void)redo
{
    if (_redo.empty())
        return;
    _undo.push_back(*_pattern);
    *_pattern = _redo.back();
    _redo.pop_back();
    _sel.assign((size_t)_pattern->count, false);
    [self reportSelection];
    [self changed];
}

- (BOOL)performKeyEquivalent:(NSEvent *)e
{
    if (self.window.firstResponder != self || !_pattern)
        return [super performKeyEquivalent:e];
    const NSEventModifierFlags m = e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    NSString *k = e.charactersIgnoringModifiers.lowercaseString;
    if ((m & NSEventModifierFlagCommand) && [k isEqualToString:@"z"]) {
        if (m & NSEventModifierFlagShift)
            [self redo];
        else
            [self undo];
        return YES;
    }
    if ((m & NSEventModifierFlagCommand) && [k isEqualToString:@"a"]) {
        [self fixSelection];
        std::fill(_sel.begin(), _sel.end(), true);
        [self reportSelection];
        [self setNeedsDisplay:YES];
        return YES;
    }
    return [super performKeyEquivalent:e];
}

- (void)keyDown:(NSEvent *)e
{
    if (!_pattern)
        return;
    [self fixSelection];
    NSString *c = e.charactersIgnoringModifiers;
    if (c.length == 0)
        return;
    const unichar ch = [c characterAtIndex:0];
    const BOOL shift = (e.modifierFlags & NSEventModifierFlagShift) != 0, opt = (e.modifierFlags & NSEventModifierFlagOption) != 0;
    const int g = MAX(1, _snap), total = [self totalTicks];
    if (ch == ' ') {
        [self.delegate sequencerTogglePlay];
        return;
    }
    if (ch == 27) { // Esc: 선택 해제
        std::fill(_sel.begin(), _sel.end(), false);
        [self reportSelection];
        [self setNeedsDisplay:YES];
        return;
    }
    if (![self anySelected]) {
        [super keyDown:e];
        return;
    }
    if (ch == NSDeleteCharacter || ch == NSBackspaceCharacter || ch == NSDeleteFunctionKey) {
        [self pushUndo];
        std::vector<bool> sel = _sel;
        [self deleteWhere:^bool(int i) { return sel[(size_t)i]; }];
        [self reportSelection];
        [self changed];
        return;
    }
    int dt = 0, dn = 0, dl = 0;
    if (ch == NSLeftArrowFunctionKey)
        (opt ? dl : dt) = -g;
    else if (ch == NSRightArrowFunctionKey)
        (opt ? dl : dt) = g;
    else if (ch == NSUpArrowFunctionKey)
        dn = shift ? 12 : 1;
    else if (ch == NSDownArrowFunctionKey)
        dn = shift ? -12 : -1;
    else {
        [super keyDown:e];
        return;
    }
    [self pushUndo];
    int last = -1;
    for (int i = 0; i < _pattern->count; i++)
        if (_sel[(size_t)i]) {
            vs::SeqNote &n = _pattern->notes[(size_t)i];
            n.start = (uint16_t)std::max(0, std::min(n.start + dt, total - 1));
            n.pitch = (uint8_t)std::max(0, std::min(n.pitch + dn, 127));
            n.len = (uint16_t)std::max(1, std::min(n.len + dl, total - n.start));
            last = i;
        }
    if (last >= 0 && dn)
        [self preview:_pattern->notes[(size_t)last].pitch velocity:_pattern->notes[(size_t)last].vel];
    if (last >= 0 && dl)
        _newLength = _pattern->notes[(size_t)last].len;
    [self changed];
}

// MARK: - 밖에서

- (BOOL)setSelectedVelocity:(int)velocity
{
    if (!_pattern || ![self anySelected])
        return NO;
    [self pushUndo];
    for (int i = 0; i < _pattern->count; i++)
        if (_sel[(size_t)i])
            _pattern->notes[(size_t)i].vel = (uint8_t)MAX(1, MIN(velocity, 127));
    [self changed];
    return YES;
}

- (void)patternReplaced
{
    [self clampView]; // 칸 수가 바뀌었을 수 있다
    _sel.assign(_pattern ? (size_t)_pattern->count : 0, false);
    [self reportSelection];
    [self setNeedsDisplay:YES];
}

- (void)setLowNote:(int)v { _lowNote = v; [self setNeedsDisplay:YES]; }
- (void)setPlayStep:(int)v { _playStep = v; }
- (void)setPlayTick:(double)v
{
    if (v == _playTick)
        return;
    _playTick = v;
    if (v >= 0 && _visible > 0 && _drag == VSDragNone && (v < _viewStart || v > _viewStart + [self visibleTicks])) {
        _viewStart = v; // 재생 위치가 화면 밖으로 나가면 따라간다 (Logic의 Catch)
        [self clampView];
    }
    [self setNeedsDisplay:YES];
}
- (void)setCursorStep:(int)v { _cursorStep = v; [self setNeedsDisplay:YES]; }
- (void)setSnap:(int)v { _snap = MAX(1, v); [self setNeedsDisplay:YES]; }
- (void)setTool:(VSSeqTool)t { _tool = t; }
- (void)setPattern:(vs::SeqPattern *)p
{
    _pattern = p;
    [self clampView];
    [self patternReplaced];
}

@end
