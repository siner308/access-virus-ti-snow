// keyboard_view.h - 화면 건반. 마우스로 누르거나, 클릭해서 포커스를 준 뒤 PC 키보드로 연주한다.
//   A W S E D F T G Y H U J K O L P ;  = C부터 반음씩 (한 옥타브 반)
//   Z / X = 옥타브 내림 / 올림, C / V = 벨로시티 내림 / 올림, Space = 시퀀서 재생/정지
#pragma once
#import <Cocoa/Cocoa.h>

@protocol VSNoteSink <NSObject>
- (void)noteOn:(int)note velocity:(int)velocity;
- (void)noteOff:(int)note;
- (void)togglePlay;
@optional
- (void)keyboardVelocityChanged:(int)velocity;
@end

@interface VSKeyboardView : NSView
@property(weak) id<VSNoteSink> sink;
@property(nonatomic) int lowNote;  // 맨 왼쪽 C (기본 48 = C3)
@property(nonatomic) int octaves;  // 기본 4
@property(nonatomic) int velocity; // 1..127
- (void)allUp;
@end
