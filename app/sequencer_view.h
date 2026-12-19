// sequencer_view.h - 스텝 시퀀서 그리드 (가로 = 16분음표 칸, 세로 = 음높이). 클릭/드래그로 노트를 찍는다.
#pragma once
#import <Cocoa/Cocoa.h>
#include "host.h"

@protocol VSSequencerDelegate <NSObject>
- (void)sequencerPatternChanged;
- (void)sequencerPreviewNote:(int)note; // 칸을 켤 때 짧게 들려준다
@end

@interface VSSequencerView : NSView
@property(weak) id<VSSequencerDelegate> delegate;
@property(nonatomic) vs::SeqPattern *pattern; // 컨트롤러가 가진 패턴
@property(nonatomic) int lowNote;    // 맨 아래 줄 음높이
@property(nonatomic) int rows;       // 보이는 줄 수
@property(nonatomic) int playStep;   // 재생 중인 칸, -1 = 멈춤
@property(nonatomic) int cursorStep; // 스텝 입력 위치, -1 = 끔
@end
