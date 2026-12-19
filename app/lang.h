// lang.h - 앱 문구의 언어(한국어/영어). 한 화면에 두 언어가 섞이지 않게 모든 문구를 L(한국어, 영어)로 고른다.
// 설정 키 "language": "auto"(macOS 첫 선호 언어가 한국어면 한국어, 아니면 영어), "ko", "en"
// Access 플러그인 화면 자체는 원래 영어뿐이라 이 설정과 관계없다
#pragma once
#import <Foundation/Foundation.h>

NSString *VSLanguageSetting(void);          // "auto" | "ko" | "en"
void VSSetLanguageSetting(NSString *value); // 저장하고 바로 적용
BOOL VSKorean(void);                        // 지금 쓰는 언어가 한국어인가

static inline NSString *L(NSString *ko, NSString *en) { return VSKorean() ? ko : en; }
