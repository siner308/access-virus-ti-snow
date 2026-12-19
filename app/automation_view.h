// automation_view.h - 피아노 롤 아래의 오토메이션 레인: 파라미터 하나의 값 곡선을 점으로 그린다 (DAW의 오토메이션처럼).
// 가로 축은 피아노 롤과 같다 (grid의 xOfTick). 세로 = 정규화 값 0(아래)..1(위).
//   빈 곳 클릭 = 점 추가 (격자에 맞춤, 끌면 바로 옮김), 점 끌기 = 옮기기, 끌면서 ⌃ = 격자 무시
//   오른쪽 클릭·⌥ 클릭 = 점 지우기. 다른 레인의 곡선은 흐리게 겹쳐 보인다.
#pragma once
#import <Cocoa/Cocoa.h>
#include "host.h"
@class VSSequencerView;

@protocol VSAutomationDelegate <NSObject>
- (void)automationChanged;                                  // 패턴을 고쳤다 (엔진에 넘기고 저장)
- (NSString *)automationValueText:(uint32_t)param value:(double)v; // 점 옆에 보일 값 (예: "64", "Saw")
@end

@interface VSAutomationView : NSView
@property(weak) id<VSAutomationDelegate> delegate;
@property(weak) VSSequencerView *grid;          // 가로 축, 격자, 되돌리기를 같이 쓴다
@property(nonatomic) vs::SeqPattern *pattern;
@property(nonatomic) int lane;                  // 고친 레인 (0..kMaxLanes-1)
@property(nonatomic) double playTick;           // 재생 위치, -1 = 멈춤
@end
