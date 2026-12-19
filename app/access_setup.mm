// access_setup.mm
#import "access_setup.h"
#import "lang.h"
#include "cc/settings.h"

static NSString *const kSystemCommon = @"/Library/Application Support/Access Music/Virus TI/Common";

NSString *VSAccessDir(void)
{
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [[base stringByAppendingPathComponent:@"Virus Standalone"] stringByAppendingPathComponent:@"Access"];
}

static BOOL ready(NSString *dir)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    return [fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"Virus Control.bundle/Contents/Resources/editor.xml"]] &&
           [fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"firmware.bin"]];
}

NSString *VSAccessLocation(void)
{
    if (ready(VSAccessDir()))
        return VSAccessDir();
    if (ready(kSystemCommon))
        return @"";
    return nil;
}

static BOOL copyReplacing(NSString *from, NSString *to, NSString **error)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *e = nil;
    if ([fm fileExistsAtPath:to] && ![fm removeItemAtPath:to error:&e]) {
        if (error)
            *error = e.localizedDescription;
        return NO;
    }
    if (![fm copyItemAtPath:from toPath:to error:&e]) {
        if (error)
            *error = e.localizedDescription;
        return NO;
    }
    return YES;
}

BOOL VSInstallAccessFromPkg(NSURL *pkg, NSString **error)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *x = [work stringByAppendingPathComponent:@"x"];
    [fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:nil];
    // pkgutil --expand-full은 설치 스크립트를 실행하지 않고 내용만 푼다
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/pkgutil"];
    t.arguments = @[ @"--expand-full", pkg.path, x ];
    t.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    NSError *e = nil;
    if (![t launchAndReturnError:&e]) {
        if (error)
            *error = e.localizedDescription;
        [fm removeItemAtPath:work error:nil];
        return NO;
    }
    [t waitUntilExit];
    NSString *common = [x stringByAppendingPathComponent:
                              @"Core_components.pkg/Payload/Library/Application Support/Access Music/Virus TI/Common"];
    NSString *bundle = [common stringByAppendingPathComponent:@"Virus Control.bundle"];
    NSString *fw = [common stringByAppendingPathComponent:@"firmware.bin"];
    if (t.terminationStatus != 0 || ![fm fileExistsAtPath:bundle] || ![fm fileExistsAtPath:fw]) {
        if (error)
            *error = L(@"Virus TI Software Suite 설치 파일이 아니거나 구조가 예상과 다릅니다 (Virus Control.bundle / firmware.bin 없음).",
                       @"This is not a Virus TI Software Suite installer, or its layout is unexpected (no Virus Control.bundle / firmware.bin).");
        [fm removeItemAtPath:work error:nil];
        return NO;
    }
    NSString *dest = VSAccessDir();
    [fm createDirectoryAtPath:dest withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL ok = copyReplacing(bundle, [dest stringByAppendingPathComponent:@"Virus Control.bundle"], error) &&
              copyReplacing(fw, [dest stringByAppendingPathComponent:@"firmware.bin"], error);
    // 팩토리 패치 라이브러리: Access 설치 프로그램은 /Library/Application Support/... 에 두는데, 관리자 권한 없이
    // 사용자 쪽 같은 경로(~/Library/Application Support/...)에 둔다. TI Revive가 두 곳 다 읽는다.
    // ~/Documents에 두지 않는 이유: iCloud "저장 공간 최적화"가 파일을 내려 두면 플러그인이 시작할 때 파일마다
    // 다운로드를 기다려 앱이 몇 분씩 멈춘다. 사용자 파일은 덮어쓰지 않는다
    NSString *lib = [x stringByAppendingPathComponent:
                           @"Additional_items.pkg/Payload/Library/Application Support/Access Music/Virus TI/Patches"];
    NSString *mine = VSFactoryPatchDir();
    if (ok && [fm fileExistsAtPath:lib]) {
        NSDirectoryEnumerator *en = [fm enumeratorAtPath:lib];
        for (NSString *rel in en) {
            BOOL dir = NO;
            NSString *src = [lib stringByAppendingPathComponent:rel];
            if (![fm fileExistsAtPath:src isDirectory:&dir] || dir)
                continue;
            NSString *dst = [mine stringByAppendingPathComponent:rel];
            if ([fm fileExistsAtPath:dst])
                continue;
            [fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent withIntermediateDirectories:YES
                           attributes:nil error:nil];
            [fm copyItemAtPath:src toPath:dst error:nil];
        }
    }
    [fm removeItemAtPath:work error:nil];
    return ok;
}

NSString *VSFactoryPatchDir(void)
{
    NSString *sup = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [sup stringByAppendingPathComponent:@"Access Music/Virus TI/Patches"];
}

NSArray<NSString *> *VSConflictingDrivers(void)
{
    NSArray *paths = @[
        @"/Library/Audio/MIDI Drivers/Virus TI MIDI Driver.plugin",
        @"/Library/Audio/Plug-Ins/HAL/de.access-music.virus_ti.plugin",
        @"/Library/Audio/Plug-Ins/HAL/de.access-music.virus_ti.driver",
        @"/Library/Extensions/AccessVirusTI.kext",
        @"/Library/Audio/MIDI Drivers/AURA Plugins Virus TI USB Midi.plugin",
    ];
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *p in paths)
        if ([NSFileManager.defaultManager fileExistsAtPath:p])
            [found addObject:p];
    return found;
}

void VSQuietPluginPages(void)
{
    vti::cc::Settings want;
    if (vti::cc::setting("welcome").empty())
        want["welcome"] = "off";
    if (vti::cc::setting("whats-new").empty())
        want["whats-new"] = "off";
    if (vti::cc::setting("log-notice").empty())
        want["log-notice"] = "seen";
    if (!want.empty()) {
        std::string err;
        vti::cc::set_settings(want, err);
    }
}
