// access_setup.h - 사용자의 Access "Virus TI Software Suite" .pkg에서 플러그인이 읽을 파일만 꺼낸다.
// Access 소프트웨어는 설치하지 않고(관리자 암호 불필요), 앱 전용 폴더에 압축만 푼다:
//   ~/Library/Application Support/Virus Standalone/Access/{Virus Control.bundle, firmware.bin}
//   팩토리 패치 라이브러리 → ~/Documents/Access Music/Virus TI/Patches (없는 파일만)
#pragma once
#import <Foundation/Foundation.h>

NSString *VSAccessDir(void);
// 앱 전용 폴더에 준비돼 있으면 그 경로, 시스템 위치(TI Revive 설치 등)에 있으면 @"", 둘 다 없으면 nil
NSString *VSAccessLocation(void);
BOOL VSInstallAccessFromPkg(NSURL *pkg, NSString **error);
// Virus를 붙잡아 broker가 열지 못하게 하는 다른 드라이버 (Access 구 드라이버, AURA 드라이버)
// 팩토리 패치를 두는 곳: ~/Library/Application Support/Access Music/Virus TI/Patches (iCloud 밖)
NSString *VSFactoryPatchDir(void);
NSArray<NSString *> *VSConflictingDrivers(void);
// 첫 실행에 TI Revive 환영/새 소식 페이지가 뜨지 않게 한다 (이미 정한 값은 건드리지 않는다)
void VSQuietPluginPages(void);
