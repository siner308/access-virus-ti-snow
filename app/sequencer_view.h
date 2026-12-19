// sequencer_view.h - 피아노 롤 (가로 = 시간, 세로 = 음높이). Logic의 피아노 롤처럼 노트를 그리고, 옮기고,
// 끝을 끌어 길이를 바꾼다.
//   연필: 빈 곳 클릭 = 새 노트 (끌면 길이), 노트 몸통 끌기 = 이동, 노트 끝 끌기 = 길이, ⌥ 끌기 = 복사
//   포인터: 빈 곳 끌기 = 사각형 선택, 나머지는 연필과 같음 / 지우개: 클릭·끌기로 지움
//   ⌘ 클릭 = 보조 도구 (연필 ↔ 포인터), ⇧ 클릭 = 선택에 더하기, 오른쪽 클릭 = 지우기, 끌면서 ⌃ = 격자 무시
//   스크롤: 위아래 = 음역, ⇧ 스크롤·가로 스와이프 = 시간, ⌥ 스크롤·핀치 = 가로 줌, ⌘ 스크롤 = 세로 줌
//   키: ⌫ 지우기, ⌘A 모두 선택, ←/→ 격자만큼 이동, ↑/↓ 반음 (⇧ 옥타브), ⌥←/→ 길이, ⌘Z / ⇧⌘Z 되돌리기
#pragma once
#import <Cocoa/Cocoa.h>
#include "host.h"

typedef NS_ENUM(NSInteger, VSSeqTool) { VSSeqToolPencil = 0, VSSeqToolPointer = 1, VSSeqToolEraser = 2 };

@protocol VSSequencerDelegate <NSObject>
- (void)sequencerPatternChanged;
- (void)sequencerPreviewNote:(int)note velocity:(int)velocity; // 노트를 찍거나 음높이를 옮길 때 짧게 들려준다
- (void)sequencerSelectionVelocity:(int)velocity;              // 선택한 노트의 세기 (여럿이면 첫 노트), -1 = 선택 없음
- (void)sequencerTogglePlay;
@end

@interface VSSequencerView : NSView
@property(weak) id<VSSequencerDelegate> delegate;
@property(nonatomic) vs::SeqPattern *pattern; // 컨트롤러가 가진 패턴
@property(nonatomic) int lowNote;     // 맨 아래 줄 음높이
@property(nonatomic) int rows;        // 보이는 줄 수
@property(nonatomic) int playStep;    // 재생 중인 칸, -1 = 멈춤
@property(nonatomic) double playTick; // 재생 위치(틱), -1 = 멈춤
@property(nonatomic) int cursorStep;  // 스텝 입력 위치, -1 = 끔
@property(nonatomic) VSSeqTool tool;  // 왼쪽 클릭 도구
@property(nonatomic) int snap;        // 격자 (틱, 1 = 끔)
@property(nonatomic) int newLength;   // 새 노트의 길이 (틱): 마지막으로 만들거나 길이를 바꾼 노트를 따른다
@property(weak) NSView *linkedView;  // 같은 가로 축을 쓰는 뷰 (오토메이션 레인): 스크롤·줌할 때 같이 다시 그린다
- (CGFloat)xOfTick:(double)t;         // 가로 축 (오토메이션 레인이 같이 쓴다)
- (double)tickAtX:(CGFloat)x;
- (CGFloat)labelWidth;                // 왼쪽 음 이름 칸의 폭
- (BOOL)setSelectedVelocity:(int)velocity; // 선택한 노트의 세기를 바꾼다. 선택이 없으면 NO
- (void)patternReplaced;                   // 패턴을 밖에서 바꿨을 때 (지우기, 불러오기): 선택과 되돌리기를 비운다
- (void)pushUndo;                          // 밖에서 패턴을 고치기 전에 (스텝 입력)
@end
