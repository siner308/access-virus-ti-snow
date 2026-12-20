// main.mm - Virus Standalone 앱: 창(원래 Virus Control 화면 + 키보드/시퀀서 패널), 메뉴, 시작/종료 순서
#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import "access_setup.h"
#import "automation_view.h"
#import "control_server.h"
#import "keyboard_view.h"
#import "lang.h"
#import "sequencer_view.h"
#import "skin_patch.h"
#include "audio_output.h"
#include "host.h"
#include "cc/diag.h"
#include "cc/settings.h"
#include "midi_input.h"
#include <algorithm>
#include <cmath>
#include "pluginterfaces/gui/iplugview.h"

using namespace Steinberg;

@class VSAppDelegate;


// 큰 화면: 원본 레이아웃의 여러 페이지를 한 창에 (TI Revive widelayout). 설정 파일의 layout-wide=on
static bool VSWideLayout() { return vti::cc::setting("layout-wide") == "on"; }

@interface VSAppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, VSNoteSink, VSSequencerDelegate, VSAutomationDelegate, NSComboBoxDelegate>
- (BOOL)editorWantsWidth:(int)w height:(int)h;
@end

// 플러그인 에디터가 크기를 바꾸려 할 때 (확대/축소 메뉴 등)
struct VSPlugFrame : IPlugFrame {
    __weak VSAppDelegate *app = nil;
    bool inResize = false;
    tresult PLUGIN_API resizeView(IPlugView *view, ViewRect *r) override
    {
        if (!r || inResize)
            return kResultFalse;
        inResize = true;
        const BOOL ok = [app editorWantsWidth:r->getWidth() height:r->getHeight()];
        if (ok)
            view->onSize(r); // VST3 규칙: 호스트가 창을 바꾼 뒤 onSize로 알려 준다
        inResize = false;
        return ok ? kResultTrue : kResultFalse;
    }
    tresult PLUGIN_API queryInterface(const TUID iid, void **obj) override
    {
        if (FUnknownPrivate::iidEqual(iid, IPlugFrame::iid) || FUnknownPrivate::iidEqual(iid, FUnknown::iid)) {
            *obj = static_cast<IPlugFrame *>(this);
            return kResultOk;
        }
        *obj = nullptr;
        return kNoInterface;
    }
    uint32 PLUGIN_API addRef() override { return 1000; }
    uint32 PLUGIN_API release() override { return 1000; }
};

@interface VSFlipped : NSView
@end
@implementation VSFlipped
- (BOOL)isFlipped { return YES; }
- (BOOL)clipsToBounds { return YES; }
- (void)drawRect:(NSRect)r
{
    // macOS 14 SDK부터 clipsToBounds가 기본 NO라 r이 뷰 밖까지 올 수 있다: 패널이 위의 플러그인 에디터를
    // 덮어 칠하던 원인이라 뷰 안으로 자른다
    [[NSColor colorWithWhite:0.22 alpha:1] setFill];
    NSRectFill(NSIntersectionRect(r, self.bounds));
}
@end

// 창의 내용 뷰 (뒤집지 않음, 아래가 0): 에디터는 맨 위, 패널은 그 아래에 relayout이 y를 계산해 둔다
@interface VSRoot : NSView
@end
@implementation VSRoot
- (void)drawRect:(NSRect)r
{
    [[NSColor colorWithWhite:0.22 alpha:1] setFill];
    NSRectFill(NSIntersectionRect(r, self.bounds));
}
@end

// 플러그인 에디터를 담는 뷰 (그리는 것 없음)
@interface VSEditorHost : NSView
@end
@implementation VSEditorHost
@end

static NSString *const kDefKind = @"pluginKind";       // "snow" | "ti"
static NSString *const kDefOutput = @"outputDeviceUID"; // 비어 있으면 시스템 기본 출력
static NSString *const kDefPanel = @"panelVisible";
static NSString *const kDefPattern = @"pattern";
static NSString *const kDefTempo = @"tempo";
static NSString *const kDefKbLow = @"keyboardLowNote";
static NSString *const kDefGridLow = @"gridLowNote";
static NSString *const kDefHelpLang = @"helpLanguage"; // 컨트롤 설명 언어: app(앱 언어 따름) / ko / en
static NSString *const kDefSnap = @"seqSnap";  // 피아노 롤 격자 (틱)
static NSString *const kDefTool = @"seqTool";  // 피아노 롤 도구

static NSString *supportDir(void)
{
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    NSString *d = [base stringByAppendingPathComponent:@"Virus Standalone"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}

@implementation VSAppDelegate {
    vs::Engine _engine;
    vs::AudioOutput _audio;
    vs::MidiInput _midi;
    vs::SeqPattern _pattern;
    vs::PluginKind _kind;
    IPlugView *_view;
    VSPlugFrame _frame;
    int _editorW, _editorH;
    BOOL _panelVisible;
    int _stepHeld; // 스텝 입력: 지금 눌려 있는 건반 수 (모두 떼면 다음 칸으로)
    int _cursorStep;
    int _ticks;

    NSWindow *_window;
    VSEditorHost *_editorHost;
    VSFlipped *_panel;
    float _level;
    BOOL _duplicate;
    NSString *_accessLoc;      // VSAccessLocation(): 앱 전용 폴더, 또는 @""(시스템 위치)
    NSString *_accessDirInUse; // 플러그인에 준 VTI_ACCESS_DIR (한국어면 한글 패치 사본)
    VSSequencerView *_seqView;
    VSKeyboardView *_kbView;
    NSButton *_playButton, *_stepInput, *_clearButton;
    NSTextField *_bpmField, *_status;
    NSStepper *_bpmStepper;
    NSComboBox *_stepsBox; // 칸 수: 직접 입력하거나 목록에서
    NSStepper *_stepsStepper;
    NSPopUpButton *_channelPopup, *_snapPopup, *_toolPopup;
    NSSlider *_velSlider;
    NSMutableArray<NSArray<NSView *> *> *_groups; // 툴바 줄바꿈 배치 단위
    VSAutomationView *_autoView;  // 피아노 롤 아래의 오토메이션 레인
    NSPopUpButton *_lanePopup;    // 고칠 레인 (1~8)
    NSComboBox *_paramBox;        // 레인에 붙일 파라미터 (지금 채널의 파트 것만, 입력하면 자동 완성)
    NSButton *_laneClear;
    std::array<double, vs::SeqPattern::kMaxLanes> _autoShown; // 재생 중 에디터 화면에 마지막으로 보인 값
    VSControlServer *_control; // control.sock: virus-mcp(Claude Code, Codex)가 앱을 조작한다
    double _ctlBudget;         // 제어 소켓의 파라미터·MIDI 속도 제한 (토큰, 초당 kCtlRate개씩 찬다)
    CFAbsoluteTime _ctlBudgetAt;
    NSTimer *_timer;
}

// MARK: - 시작

- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    // 한 번에 하나만 실행한다: Virus는 한 프로그램만 쓸 수 있어서, 두 번째 인스턴스는 연결을 기다리며 소리가 안 난다
    NSString *myId = NSBundle.mainBundle.bundleIdentifier;
    for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:myId])
        if (a.processIdentifier != NSProcessInfo.processInfo.processIdentifier) {
            [a activateWithOptions:0];
            _duplicate = YES; // 종료할 때 패턴/상태를 저장하지 않는다 (빈 값으로 덮어쓰지 않게)
            [NSApp terminate:nil];
            return;
        }
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    // 앱 안에 든 broker를 쓰게 한다 (TI Revive를 따로 설치하지 않아도 된다)
    setenv("TIREVIVE_BROKER", [bundle stringByAppendingPathComponent:@"Contents/Helpers/tirevive-broker"].UTF8String, 1);
    // 플러그인 안의 제어 소켓(plugin.sock)은 DAW용이다. 이 앱에서는 앱의 control.sock이 맡는다
    setenv("VS_STANDALONE_HOST", "1", 1);
    // 스킨은 TI Revive 설정 파일의 skin-modern으로 고른다 (보기 메뉴, 플러그인 Options 페이지). 기본은 원래 Access 스킨.
    // VTI_SKIN_MODERN 환경변수는 설정보다 앞서므로 앱에서는 정하지 않는다 (정하면 실행 중 전환이 막힌다)
    _frame.app = self;
    _cursorStep = -1;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d registerDefaults:@{kDefKind : @"snow", kDefPanel : @YES, kDefTempo : @120, kDefKbLow : @48, kDefGridLow : @48, kDefSnap : @24, kDefTool : @0}];
    _kind = [[d stringForKey:kDefKind] isEqualToString:@"ti"] ? vs::PluginKind::TI : vs::PluginKind::Snow;
    _panelVisible = [d boolForKey:kDefPanel];
    [self loadPattern];
    _engine.setTempo([d doubleForKey:kDefTempo]);
    [self buildMenu];
    VSQuietPluginPages();
    [self requestMicrophone:^{
      [self ensureAccess:^{
        [self startAll];
      }];
    }];
}

// macOS는 Virus의 USB 오디오를 마이크 권한이 있는 앱에만 준다
- (void)requestMicrophone:(void (^)(void))next
{
    const AVAuthorizationStatus st = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (st == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                                 completionHandler:^(BOOL granted) {
                                   dispatch_async(dispatch_get_main_queue(), next);
                                 }];
        return;
    }
    if (st == AVAuthorizationStatusDenied || st == AVAuthorizationStatusRestricted) {
        NSAlert *a = [NSAlert new];
        a.messageText = L(@"마이크 권한이 꺼져 있습니다", @"Microphone access is off");
        a.informativeText = L(@"Virus의 소리는 macOS에서 입력 장치로 들어옵니다. 시스템 설정 > 개인정보 보호 및 보안 > 마이크에서 "
                              @"Virus Standalone을 켜야 소리가 납니다. (편집과 MIDI는 권한 없이도 됩니다)",
                              @"macOS delivers the Virus' sound as an input device. Turn on Virus Standalone in System Settings > "
                              @"Privacy & Security > Microphone to hear it. (Editing and MIDI work without it.)");
        [a runModal];
    }
    next();
}

- (void)ensureAccess:(void (^)(void))next
{
    NSString *loc = VSAccessLocation();
    if (loc) {
        _accessLoc = loc;
        [self applyAccessDir];
        next();
        return;
    }
    // 테스트·자동화용: VS_ACCESS_PKG로 설치 파일 경로를 주면 묻지 않고 꺼낸다
    if (const char *env = getenv("VS_ACCESS_PKG")) {
        NSString *err = nil;
        if (VSInstallAccessFromPkg([NSURL fileURLWithPath:@(env)], &err)) {
            [self ensureAccess:next];
            return;
        }
    }
    NSAlert *a = [NSAlert new];
    a.messageText = L(@"Access 설치 파일이 필요합니다", @"The Access installer is needed");
    a.informativeText = L(@"갖고 계신 \"Virus TI Software Suite ….pkg\"를 선택하세요. 설치는 하지 않고, 화면 이미지·파라미터 정의·ROM "
                          @"뱅크·팩토리 패치만 이 앱의 폴더로 꺼냅니다. (관리자 암호 필요 없음)",
                          @"Choose your \"Virus TI Software Suite ….pkg\". Nothing is installed: only the skin, the parameter "
                          @"definitions, the ROM banks and the factory patches are copied into this app's folder. (No admin "
                          @"password needed.)");
    [a addButtonWithTitle:L(@"설치 파일 선택…", @"Choose Installer…")];
    [a addButtonWithTitle:L(@"종료", @"Quit")];
    if ([a runModal] != NSAlertFirstButtonReturn) {
        [NSApp terminate:nil];
        return;
    }
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.allowedContentTypes = @[ [UTType typeWithFilenameExtension:@"pkg"] ];
    p.message = L(@"Virus TI Software Suite 설치 파일(.pkg)을 선택하세요", @"Choose the Virus TI Software Suite installer (.pkg)");
    if ([p runModal] != NSModalResponseOK || !p.URL) {
        [self ensureAccess:next];
        return;
    }
    NSURL *pkg = p.URL;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *err = nil;
      const BOOL ok = VSInstallAccessFromPkg(pkg, &err);
      dispatch_async(dispatch_get_main_queue(), ^{
        if (!ok) {
            NSAlert *f = [NSAlert new];
            f.messageText = L(@"설치 파일에서 Virus 파일을 꺼내지 못했습니다", @"Could not copy the Virus files from the installer");
            f.informativeText = err ?: @"";
            [f runModal];
        }
        [self ensureAccess:next];
      });
    });
}

// 언어가 한국어면 원본 스킨의 라벨을 한국어로 다시 그린 Access 폴더 사본을, 아니면 원본을 플러그인에 준다
// (플러그인은 Access 파일을 만들어질 때 한 번 읽는다: 바꾸면 reloadPlugin)
- (NSString *)wantedAccessDir
{
    if (VSKorean()) {
        NSString *err = nil;
        if (NSString *ko = VSKoreanAccessDir(_accessLoc, &err))
            return ko;
        NSLog(@"skin_patch: %@", err);
    }
    return _accessLoc ?: @"";
}

- (void)applyAccessDir
{
    NSString *d = [self wantedAccessDir];
    if (d.length)
        setenv("VTI_ACCESS_DIR", d.UTF8String, 1);
    else
        unsetenv("VTI_ACCESS_DIR");
    _accessDirInUse = d;
    [self applyHelpText];
}

// 컨트롤 설명의 언어: 한국어면 번들의 help-ko.tsv (TI Revive helptext가 읽는다), 영어면 TI Revive의 원래 글
- (void)applyHelpText
{
    NSString *ko = [NSBundle.mainBundle pathForResource:@"help-ko" ofType:@"tsv" inDirectory:@"help"];
    NSString *pref = [NSUserDefaults.standardUserDefaults stringForKey:kDefHelpLang] ?: @"app";
    const BOOL wantKo = [pref isEqualToString:@"ko"] || ([pref isEqualToString:@"app"] && VSKorean());
    if (wantKo && ko)
        setenv("VTI_HELP_TEXT", ko.UTF8String, 1);
    else
        unsetenv("VTI_HELP_TEXT");
}

- (void)startAll
{
    NSArray *drivers = VSConflictingDrivers();
    if (drivers.count) {
        NSAlert *a = [NSAlert new];
        a.messageText = L(@"Virus를 붙잡는 다른 드라이버가 설치돼 있습니다", @"Another Virus driver is installed");
        a.informativeText = [NSString
            stringWithFormat:L(@"아래 드라이버가 Virus의 USB를 먼저 잡으면 이 앱이 연결하지 못합니다. 다른 곳으로 옮기고 재시동하세요.\n\n%@",
                               @"If one of these drivers takes the Virus' USB first, this app cannot connect. Move it away and "
                               @"restart the Mac.\n\n%@"),
                             [drivers componentsJoinedByString:@"\n"]];
        [a runModal];
    }
    vs::Engine *engine = &_engine;
    std::string err;
    _midi.open([engine](uint8_t s, uint8_t d1, uint8_t d2) { engine->sendMidi(s, d1, d2); }, err);
    [self loadPlugin];
}

- (NSString *)statePath
{
    return [supportDir() stringByAppendingPathComponent:_kind == vs::PluginKind::Snow ? @"state-snow.vststate"
                                                                                       : @"state-ti.vststate"];
}

- (void)loadPlugin
{
    NSString *vst3 = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/PlugIns/TI Revive.vst3"];
    std::string err;
    if (!_engine.load(vst3.UTF8String, _kind, err)) {
        [self fail:L(@"플러그인을 불러오지 못했습니다", @"Could not load the plug-in") detail:@(err.c_str())];
        return;
    }
    if (NSData *st = [NSData dataWithContentsOfFile:[self statePath]]) {
        std::vector<uint8_t> v((const uint8_t *)st.bytes, (const uint8_t *)st.bytes + st.length);
        _engine.setState(v);
    }
    [self openAudio];
    [self buildWindow];
    _engine.setPattern(_pattern);
}

- (void)openAudio
{
    _audio.close();
    _engine.stop();
    NSString *uid = [NSUserDefaults.standardUserDefaults stringForKey:kDefOutput];
    AudioDeviceID dev = uid.length ? vs::AudioOutput::deviceForUID(uid.UTF8String) : 0;
    vs::Engine *engine = &_engine;
    std::string err;
    if (!_audio.open(dev, [engine](float *l, float *r, int n) { engine->render(l, r, n); }, err)) {
        [self fail:L(@"오디오 출력 장치를 열지 못했습니다", @"Could not open the audio output") detail:@(err.c_str())];
        return;
    }
    if (!_engine.start(_audio.sampleRate(), _audio.bufferFrames(), err)) {
        [self fail:L(@"플러그인을 시작하지 못했습니다", @"Could not start the plug-in") detail:@(err.c_str())];
        return;
    }
    _audio.start();
    [self updateStatus];
}

- (void)fail:(NSString *)msg detail:(NSString *)detail
{
    NSAlert *a = [NSAlert new];
    a.messageText = msg;
    a.informativeText = detail ?: @"";
    [a runModal];
}

// MARK: - 창

- (void)buildWindow
{
    _view = _engine.createEditor();
    if (!_view) {
        [self fail:L(@"플러그인 화면을 만들지 못했습니다", @"Could not create the plug-in editor") detail:nil];
        return;
    }
    ViewRect r;
    _view->getSize(&r);
    _editorW = MAX(200, r.getWidth());
    _editorH = MAX(100, r.getHeight());
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, _editorW, _editorH)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                    NSWindowStyleMaskMiniaturizable
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    _window.title = _kind == vs::PluginKind::Snow ? @"Virus TI Snow" : @"Virus TI";
    VSRoot *content = [[VSRoot alloc] initWithFrame:NSMakeRect(0, 0, _editorW, _editorH)];
    _window.contentView = content;
    _editorHost = [[VSEditorHost alloc] initWithFrame:NSMakeRect(0, 0, _editorW, _editorH)];
    [content addSubview:_editorHost];
    [self buildPanel:content];
    [self relayout];
    _view->setFrame(&_frame);
    if (_view->isPlatformTypeSupported(kPlatformTypeNSView) == kResultTrue)
        _view->attached((__bridge void *)_editorHost, kPlatformTypeNSView);
    if (![_window setFrameUsingName:@"VirusStandaloneMain"])
        [_window center];
    [self relayout]; // 저장된 위치를 쓴 뒤 크기를 현재 에디터에 다시 맞춘다
    _window.frameAutosaveName = @"VirusStandaloneMain";
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [self startControl];
}

- (void)tearDownWindow
{
    [_timer invalidate];
    _timer = nil;
    [_kbView allUp];
    if (_view) {
        _view->setFrame(nullptr);
        _view->removed();
        _view->release();
        _view = nullptr;
    }
    _window.delegate = nil;
    [_window orderOut:nil];
    _window = nil;
}

- (BOOL)editorWantsWidth:(int)w height:(int)h
{
    _editorW = w;
    _editorH = h;
    [self relayout];
    return YES;
}

static NSTextField *makeLabel(NSString *s)
{
    NSTextField *t = [NSTextField labelWithString:s];
    t.font = [NSFont systemFontOfSize:11];
    t.textColor = [NSColor colorWithWhite:0.85 alpha:1];
    [t sizeToFit];
    return t;
}

- (void)buildPanel:(NSView *)content
{
    _panel = [[VSFlipped alloc] initWithFrame:NSZeroRect];
    [content addSubview:_panel];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    const NSControlSize small = NSControlSizeSmall;
    NSFont *f = [NSFont systemFontOfSize:11];

    _playButton = [NSButton buttonWithTitle:L(@"▶ 재생", @"▶ Play") target:self action:@selector(togglePlay)];
    _playButton.controlSize = small, _playButton.font = f;
    _playButton.frame = NSMakeRect(0, 0, 70, 22);

    _bpmField = [NSTextField textFieldWithString:@""];
    _bpmField.controlSize = small, _bpmField.font = f;
    _bpmField.frame = NSMakeRect(0, 0, 40, 20);
    _bpmField.target = self, _bpmField.action = @selector(bpmEdited:);
    _bpmStepper = [NSStepper new];
    _bpmStepper.controlSize = small;
    _bpmStepper.minValue = 20, _bpmStepper.maxValue = 300, _bpmStepper.increment = 1;
    _bpmStepper.frame = NSMakeRect(0, 0, 15, 22);
    _bpmStepper.target = self, _bpmStepper.action = @selector(bpmStepped:);
    [self showTempo:_engine.tempo()];

    // 칸 수 (16분음표 칸, 16 = 1마디): 아무 수나 입력하거나 자주 쓰는 길이를 고른다
    _stepsBox = [NSComboBox new];
    _stepsBox.controlSize = small, _stepsBox.font = f;
    [_stepsBox addItemsWithObjectValues:@[ @"4", @"8", @"12", @"16", @"24", @"32", @"48", @"64", @"96", @"128", @"256" ]];
    _stepsBox.numberOfVisibleItems = 11;
    _stepsBox.stringValue = [NSString stringWithFormat:@"%d", _pattern.steps];
    _stepsBox.frame = NSMakeRect(0, 0, 58, 22);
    _stepsBox.target = self, _stepsBox.action = @selector(stepsEdited:);
    _stepsBox.delegate = self;
    _stepsBox.toolTip = L(@"패턴 길이: 16분음표 칸 수 (16 = 1마디, 1~1024). 입력하고 Return", @"Pattern length in 16th steps (16 = 1 bar, 1–1024). Type and press Return");
    _stepsStepper = [NSStepper new];
    _stepsStepper.controlSize = small;
    _stepsStepper.minValue = 1, _stepsStepper.maxValue = vs::SeqPattern::kMaxSteps, _stepsStepper.increment = 1;
    _stepsStepper.valueWraps = NO;
    _stepsStepper.integerValue = _pattern.steps;
    _stepsStepper.frame = NSMakeRect(0, 0, 15, 22);
    _stepsStepper.target = self, _stepsStepper.action = @selector(stepsStepped:);

    _channelPopup = [NSPopUpButton new];
    _channelPopup.controlSize = small, _channelPopup.font = f;
    for (int c = 1; c <= 16; c++)
        [_channelPopup addItemWithTitle:[NSString stringWithFormat:@"%d", c]];
    [_channelPopup selectItemAtIndex:_pattern.channel];
    _channelPopup.frame = NSMakeRect(0, 0, 52, 22);
    _channelPopup.target = self, _channelPopup.action = @selector(channelChanged:);

    _velSlider = [NSSlider sliderWithValue:_pattern.velocity minValue:1 maxValue:127 target:self action:@selector(velChanged:)];
    _velSlider.controlSize = small;
    _velSlider.frame = NSMakeRect(0, 0, 70, 20);
    // 피아노 롤: 격자(노트를 맞추는 단위)와 도구 (Logic의 피아노 롤처럼)
    _snapPopup = [NSPopUpButton new];
    _snapPopup.controlSize = small, _snapPopup.font = f;
    const int snapTicks[] = {96, 48, 24, 12, 6, 32, 16, 1};
    NSArray *snapNames = @[ @"1/4", @"1/8", @"1/16", @"1/32", @"1/64", @"1/8T", @"1/16T", L(@"끄기", @"Off") ];
    for (int i = 0; i < 8; i++) {
        [_snapPopup addItemWithTitle:snapNames[(NSUInteger)i]];
        _snapPopup.lastItem.tag = snapTicks[i];
    }
    [_snapPopup selectItemWithTag:[d integerForKey:kDefSnap]];
    if (_snapPopup.indexOfSelectedItem < 0)
        [_snapPopup selectItemWithTag:24];
    _snapPopup.frame = NSMakeRect(0, 0, 64, 22);
    _snapPopup.target = self, _snapPopup.action = @selector(snapChanged:);
    _toolPopup = [NSPopUpButton new];
    _toolPopup.controlSize = small, _toolPopup.font = f;
    [_toolPopup addItemsWithTitles:@[ L(@"✎ 연필", @"✎ Pencil"), L(@"↖ 포인터", @"↖ Pointer"), L(@"⌫ 지우개", @"⌫ Eraser") ]];
    [_toolPopup selectItemAtIndex:MAX(0, MIN((NSInteger)[d integerForKey:kDefTool], 2))];
    _toolPopup.frame = NSMakeRect(0, 0, 84, 22);
    _toolPopup.target = self, _toolPopup.action = @selector(toolChanged:);
    _toolPopup.toolTip = L(@"연필: 빈 곳 클릭 = 노트, 끌면 길이 · 노트 끝 끌기 = 길이 · 몸통 끌기 = 이동 · ⌥끌기 = 복사\n"
                           @"포인터: 빈 곳 끌기 = 선택 · ⌘클릭 = 다른 도구 · 오른쪽 클릭 = 지우기 · ⌃끌기 = 격자 무시\n"
                           @"키: ⌫ 지우기, ⌘A 전체 선택, ←→ 이동, ↑↓ 반음(⇧ 옥타브), ⌥←→ 길이, ⌘Z 되돌리기",
                           @"Pencil: click empty = note, drag = length · drag note end = length · drag body = move · ⌥drag = copy\n"
                           @"Pointer: drag empty = select · ⌘click = other tool · right-click = delete · ⌃drag = ignore grid\n"
                           @"Keys: ⌫ delete, ⌘A select all, ←→ move, ↑↓ semitone (⇧ octave), ⌥←→ length, ⌘Z undo");

    _stepInput = [NSButton checkboxWithTitle:L(@"스텝 입력", @"Step input") target:self action:@selector(stepInputChanged:)];
    _stepInput.controlSize = small, _stepInput.font = f;
    [_stepInput sizeToFit];
    _stepInput.attributedTitle = [[NSAttributedString alloc]
        initWithString:L(@"스텝 입력", @"Step input")
            attributes:@{NSForegroundColorAttributeName : [NSColor colorWithWhite:0.85 alpha:1], NSFontAttributeName : f}];

    _clearButton = [NSButton buttonWithTitle:L(@"지우기", @"Clear") target:self action:@selector(clearPattern:)];
    _clearButton.controlSize = small, _clearButton.font = f;
    _clearButton.frame = NSMakeRect(0, 0, 58, 22);

    // 오토메이션: 레인을 고르고 파라미터를 붙인다 (DAW처럼 재생 중에 그 파라미터가 곡선대로 움직인다)
    _lanePopup = [NSPopUpButton new];
    _lanePopup.controlSize = small, _lanePopup.font = f;
    _lanePopup.frame = NSMakeRect(0, 0, 170, 22);
    _lanePopup.target = self, _lanePopup.action = @selector(laneChanged:);
    _paramBox = [NSComboBox new];
    _paramBox.controlSize = small, _paramBox.font = f;
    _paramBox.completes = YES;
    _paramBox.numberOfVisibleItems = 20;
    _paramBox.frame = NSMakeRect(0, 0, 220, 22);
    _paramBox.target = self, _paramBox.action = @selector(paramChosen:);
    _paramBox.delegate = self;
    _paramBox.placeholderString = L(@"파라미터 (입력하면 찾기)", @"Parameter (type to search)");
    _paramBox.toolTip = L(@"이 레인에 붙일 파라미터. 지금 채널의 파트 것만 나옵니다. 이름을 입력하고 Return",
                          @"Parameter for this lane (the current channel's part). Type a name and press Return");
    _laneClear = [NSButton buttonWithTitle:L(@"레인 비우기", @"Clear Lane") target:self action:@selector(clearLane:)];
    _laneClear.controlSize = small, _laneClear.font = f;
    [_laneClear sizeToFit];

    _groups = [NSMutableArray array];
    [_groups addObject:@[ _playButton ]];
    [_groups addObject:@[ makeLabel(@"BPM"), _bpmField, _bpmStepper ]];
    [_groups addObject:@[ makeLabel(L(@"칸", @"Steps")), _stepsBox, _stepsStepper ]];
    [_groups addObject:@[ makeLabel(L(@"채널", @"Ch")), _channelPopup ]];
    [_groups addObject:@[ makeLabel(L(@"세기", @"Vel")), _velSlider ]];
    [_groups addObject:@[ makeLabel(L(@"격자", @"Grid")), _snapPopup ]];
    [_groups addObject:@[ _toolPopup ]];
    [_groups addObject:@[ _stepInput ]];
    [_groups addObject:@[ _clearButton ]];
    [_groups addObject:@[ makeLabel(L(@"오토메이션", @"Automation")), _lanePopup, _paramBox, _laneClear ]];
    for (NSArray *g in _groups)
        for (NSView *v in g)
            [_panel addSubview:v];

    _seqView = [[VSSequencerView alloc] initWithFrame:NSZeroRect];
    _seqView.delegate = self;
    _seqView.pattern = &_pattern;
    _seqView.lowNote = (int)[d integerForKey:kDefGridLow];
    _seqView.snap = (int)_snapPopup.selectedTag;
    _seqView.tool = (VSSeqTool)_toolPopup.indexOfSelectedItem;
    [_panel addSubview:_seqView];

    _autoView = [[VSAutomationView alloc] initWithFrame:NSZeroRect];
    _autoView.delegate = self;
    _autoView.grid = _seqView;
    _autoView.pattern = &_pattern;
    _seqView.linkedView = _autoView;
    [_panel addSubview:_autoView];
    _autoShown.fill(-1);
    [self refreshLanes];
    [self refreshParamBox];

    _kbView = [[VSKeyboardView alloc] initWithFrame:NSZeroRect];
    _kbView.sink = self;
    _kbView.lowNote = (int)[d integerForKey:kDefKbLow];
    _kbView.velocity = _pattern.velocity;
    [_panel addSubview:_kbView];

    _status = makeLabel(@"");
    _status.font = [NSFont systemFontOfSize:10];
    _status.textColor = [NSColor colorWithWhite:0.6 alpha:1];
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    [_panel addSubview:_status];
    [self updateStatus];
}

// 툴바는 폭에 맞춰 줄바꿈한다. 패널 높이를 돌려준다.
- (CGFloat)layoutPanel:(CGFloat)W
{
    CGFloat x = 8, y = 6, rowH = 24;
    for (NSArray<NSView *> *g in _groups) {
        CGFloat gw = 0;
        for (NSView *v in g)
            gw += v.frame.size.width + 3;
        if (x + gw > W - 8 && x > 8) {
            x = 8;
            y += rowH;
        }
        for (NSView *v in g) {
            NSRect fr = v.frame;
            fr.origin = NSMakePoint(x, y + (rowH - fr.size.height) / 2);
            v.frame = fr;
            x += fr.size.width + 3;
        }
        x += 10;
    }
    y += rowH + 4;
    const CGFloat gridH = 240; // 줄 수는 ⌘스크롤로 바뀌고(세로 줌) 높이는 그대로
    _seqView.frame = NSMakeRect(8, y, W - 16, gridH);
    y += gridH + 2;
    _autoView.frame = NSMakeRect(8, y, W - 16, 80);
    y += 80 + 6;
    _kbView.frame = NSMakeRect(8, y, W - 16, 70);
    y += 70 + 4;
    _status.frame = NSMakeRect(8, y, W - 16, 14);
    return y + 18;
}

- (void)relayout
{
    if (!_window)
        return;
    const CGFloat W = MAX(_editorW, 600);
    CGFloat ph = 0;
    if (_panelVisible)
        ph = [self layoutPanel:W];
    _panel.hidden = !_panelVisible;
    const NSRect old = _window.frame;
    NSRect nf = [_window frameRectForContentRect:NSMakeRect(0, 0, W, _editorH + ph)];
    nf.origin.x = old.origin.x;
    nf.origin.y = NSMaxY(old) - nf.size.height; // 위쪽 가장자리를 고정
    [_window setFrame:nf display:NO];
    // 창 크기를 바꾼 뒤에 자리를 잡는다: 내용 뷰가 뒤집혀 있지 않아 아래가 0이고, 에디터는 맨 위, 패널은 그 아래
    _editorHost.frame = NSMakeRect(floor((W - _editorW) / 2), ph, _editorW, _editorH);
    _panel.frame = NSMakeRect(0, 0, W, ph);
    [_window.contentView setNeedsDisplay:YES];
    [_window display];
}


- (void)tick
{
    const int s = _engine.playStep();
    _seqView.playStep = s;
    _seqView.playTick = _engine.playTick();
    _autoView.playTick = _engine.playTick();
    [self showAutomation];
    _playButton.title = _engine.playing() ? L(@"■ 정지", @"■ Stop") : L(@"▶ 재생", @"▶ Play");
    // 출력 레벨: 30 Hz로 최댓값을 받아 천천히 떨어뜨린다
    _level = std::max(_level * 0.85f, _engine.takeOutputPeak());
    if (++_ticks % 6 == 0)
        [self updateStatus];
}

- (void)updateStatus
{
    if (!_status)
        return;
    std::string dev = vs::AudioOutput::deviceName(_audio.device());
    NSMutableArray *ins = [NSMutableArray array];
    for (auto &n : _midi.connected())
        [ins addObject:@(n.c_str())];
    NSString *lvl = _level > 0.00001f ? [NSString stringWithFormat:@"%.0f dB", 20 * std::log10(_level)] : L(@"무음", @"silent");
    _status.stringValue = [NSString
        stringWithFormat:L(@"출력: %@ · %.1f kHz · 레벨 %@   MIDI 입력: %@   건반: 클릭 후 A~K로 연주, Z/X 옥타브, Space 재생",
                           @"Output: %@ · %.1f kHz · level %@   MIDI in: %@   Keys: click, then A–K to play, Z/X octave, Space play"),
                         dev.empty() ? L(@"없음", @"none") : @(dev.c_str()), _audio.sampleRate() / 1000.0, lvl,
                         ins.count ? [ins componentsJoinedByString:@", "] : L(@"없음", @"none")];
    if (const char *f = getenv("VS_LEVEL_LOG"))
        if (FILE *o = fopen(f, "a")) {
            fprintf(o, "%ld %s\n", (long)time(nullptr), lvl.UTF8String);
            fclose(o);
        }
}

// MARK: - 키보드 / 시퀀서

- (void)noteOn:(int)note velocity:(int)velocity
{
    _engine.sendMidi((uint8_t)(0x90 | _pattern.channel), (uint8_t)note, (uint8_t)velocity);
    if (_cursorStep >= 0) { // 스텝 입력: 지금 칸에 찍는다 (동시에 누르면 화음)
        if (_stepHeld == 0)
            [_seqView pushUndo]; // 화음은 한 번에 되돌린다
        if (_pattern.count < vs::SeqPattern::kMaxNotes) {
            vs::SeqNote n;
            n.start = (uint16_t)(_cursorStep * vs::SeqPattern::kTicksPerStep);
            n.len = (uint16_t)MAX(1, MIN(_seqView.newLength, _pattern.ticks() - n.start));
            n.pitch = (uint8_t)note;
            n.vel = (uint8_t)MAX(1, MIN(velocity, 127));
            _pattern.notes[(size_t)_pattern.count++] = n;
        }
        _stepHeld++;
        [self sequencerPatternChanged];
        _seqView.needsDisplay = YES;
    }
}

- (void)noteOff:(int)note
{
    _engine.sendMidi((uint8_t)(0x80 | _pattern.channel), (uint8_t)note, 0);
    if (_cursorStep >= 0 && _stepHeld > 0 && --_stepHeld == 0) {
        // 노트 길이만큼 (16분 칸 단위로 올림) 다음 칸으로
        const int adv = MAX(1, (_seqView.newLength + vs::SeqPattern::kTicksPerStep - 1) / vs::SeqPattern::kTicksPerStep);
        _cursorStep = (_cursorStep + adv) % _pattern.steps;
        _seqView.cursorStep = _cursorStep;
    }
}

- (void)keyboardVelocityChanged:(int)velocity
{
    _pattern.velocity = (uint8_t)velocity;
    _velSlider.intValue = velocity;
    [self sequencerPatternChanged];
}

- (void)togglePlay
{
    _engine.setPlaying(!_engine.playing());
    [self tick];
}

- (void)sequencerPatternChanged
{
    _engine.setPattern(_pattern);
    [self savePattern];
}

- (void)sequencerTogglePlay { [self togglePlay]; }

- (void)sequencerSelectionVelocity:(int)velocity
{
    _velSlider.intValue = velocity >= 0 ? velocity : _pattern.velocity; // 선택이 있으면 그 노트의 세기
}

- (void)sequencerPreviewNote:(int)note velocity:(int)velocity
{
    if (_engine.playing())
        return;
    const uint8_t ch = (uint8_t)_pattern.channel;
    _engine.sendMidi((uint8_t)(0x90 | ch), (uint8_t)note, (uint8_t)MAX(1, MIN(velocity, 127)));
    vs::Engine *e = &_engine;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      e->sendMidi((uint8_t)(0x80 | ch), (uint8_t)note, 0);
    });
}

- (void)showTempo:(double)bpm
{
    _bpmField.stringValue = [NSString stringWithFormat:@"%.0f", bpm];
    _bpmStepper.doubleValue = bpm;
}

- (void)bpmEdited:(NSTextField *)f
{
    const double v = MAX(20, MIN(f.doubleValue, 300));
    _engine.setTempo(v);
    [self showTempo:v];
    [NSUserDefaults.standardUserDefaults setDouble:v forKey:kDefTempo];
}

- (void)bpmStepped:(NSStepper *)s
{
    _engine.setTempo(s.doubleValue);
    [self showTempo:s.doubleValue];
    [NSUserDefaults.standardUserDefaults setDouble:s.doubleValue forKey:kDefTempo];
}

- (void)stepsEdited:(NSComboBox *)b { [self setSteps:b.intValue]; }
- (void)stepsStepped:(NSStepper *)s { [self setSteps:(int)s.integerValue]; }
- (void)comboBoxSelectionDidChange:(NSNotification *)n // 목록에서 고른 값 (stringValue는 아직 이전 값)
{
    if (n.object == _stepsBox && _stepsBox.indexOfSelectedItem >= 0)
        [self setSteps:[_stepsBox.objectValueOfSelectedItem intValue]];
    if (n.object == _paramBox && _paramBox.indexOfSelectedItem >= 0) {
        _paramBox.stringValue = _paramBox.objectValueOfSelectedItem;
        [self paramChosen:_paramBox];
    }
}

// 칸 수를 바꾼다. 줄이면 뒤쪽 노트는 지우지 않고 숨긴다 (다시 늘리면 돌아온다)
- (void)setSteps:(int)v
{
    v = MAX(1, MIN(v, vs::SeqPattern::kMaxSteps));
    _stepsBox.stringValue = [NSString stringWithFormat:@"%d", v];
    _stepsStepper.integerValue = v;
    if (v == _pattern.steps)
        return;
    _pattern.steps = v;
    if (_cursorStep >= _pattern.steps)
        _cursorStep = 0, _seqView.cursorStep = 0;
    [_seqView patternReplaced];
    [self sequencerPatternChanged];
    _seqView.needsDisplay = YES;
}

- (void)channelChanged:(NSPopUpButton *)p
{
    [_kbView allUp];
    _pattern.channel = (int)p.indexOfSelectedItem;
    [self sequencerPatternChanged];
    [self refreshParamBox];
}

// MARK: - 제어 소켓 (virus-mcp)

// Virus에 가는 메시지 수를 묶는다 (TI Revive: 파라미터를 너무 빨리 보내면 Virus 오디오가 멈출 수 있다)
static const double kCtlRate = 60;  // 초당
static const double kCtlBurst = 120; // 한꺼번에

- (void)startControl
{
    if (_control)
        return;
    _ctlBudget = kCtlBurst, _ctlBudgetAt = CFAbsoluteTimeGetCurrent();
    __weak VSAppDelegate *weak = self;
    _control = [[VSControlServer alloc] initWithPath:[supportDir() stringByAppendingPathComponent:@"control.sock"]
                                             handler:^NSDictionary *(NSDictionary *req, NSString **err) {
                                                 VSAppDelegate *me = weak;
                                                 if (!me) {
                                                     *err = @"app is closing";
                                                     return nil;
                                                 }
                                                 return [me control:req error:err];
                                             }];
    NSString *e = nil;
    if (![_control start:&e])
        NSLog(@"control socket: %@", e), _control = nil;
}

- (BOOL)spend:(double)n error:(NSString **)err
{
    const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    _ctlBudget = MIN(kCtlBurst, _ctlBudget + (now - _ctlBudgetAt) * kCtlRate);
    _ctlBudgetAt = now;
    if (_ctlBudget < n) {
        *err = [NSString stringWithFormat:@"rate limited: at most %.0f parameter/MIDI changes per second, try again shortly", kCtlRate];
        return NO;
    }
    _ctlBudget -= n;
    return YES;
}

static int intArg(NSDictionary *r, NSString *k, int def)
{
    id v = r[k];
    return [v isKindOfClass:NSNumber.class] ? [v intValue] : def;
}

- (NSDictionary *)paramDict:(const vs::ParamInfo &)p
{
    const double v = _engine.paramValue(p.id);
    return @{
        @"id" : @(p.id),
        @"title" : @(p.title.c_str()),
        @"units" : @(p.units.c_str()),
        @"steps" : @(p.steps),
        @"value" : @(v),
        @"text" : @(_engine.paramText(p.id, v).c_str())
    };
}

- (NSDictionary *)patternDict
{
    NSMutableArray *notes = [NSMutableArray array];
    for (int i = 0; i < _pattern.count; i++) {
        const vs::SeqNote &n = _pattern.notes[(size_t)i];
        [notes addObject:@{@"start" : @(n.start), @"len" : @(n.len), @"pitch" : @(n.pitch), @"vel" : @(n.vel)}];
    }
    NSMutableArray *autos = [NSMutableArray array];
    for (int l = 0; l < vs::SeqPattern::kMaxLanes; l++) {
        const vs::AutoLane &lane = _pattern.lanes[(size_t)l];
        if (lane.id == vs::AutoLane::kNone)
            continue;
        NSMutableArray *pts = [NSMutableArray array];
        for (int i = 0; i < lane.count; i++)
            [pts addObject:@{@"tick" : @(lane.pts[(size_t)i].tick), @"value" : @(lane.pts[(size_t)i].value)}];
        [autos addObject:@{@"lane" : @(l + 1), @"id" : @(lane.id), @"title" : paramTitle(_engine, lane.id), @"points" : pts}];
    }
    return @{
        @"steps" : @(_pattern.steps),
        @"channel" : @(_pattern.channel + 1),
        @"tempo" : @(_engine.tempo()),
        @"ticksPerStep" : @(vs::SeqPattern::kTicksPerStep),
        @"notes" : notes,
        @"automation" : autos
    };
}

- (BOOL)resolveParam:(id)idOrTitle into:(uint32_t *)out error:(NSString **)err
{
    if ([idOrTitle isKindOfClass:NSNumber.class]) {
        if (!_engine.paramInfo([idOrTitle unsignedIntValue])) {
            *err = [NSString stringWithFormat:@"no parameter with id %@", idOrTitle];
            return NO;
        }
        *out = [idOrTitle unsignedIntValue];
        return YES;
    }
    if ([idOrTitle isKindOfClass:NSString.class])
        for (const vs::ParamInfo &p : _engine.parameters())
            if ([idOrTitle caseInsensitiveCompare:@(p.title.c_str())] == NSOrderedSame) {
                *out = p.id;
                return YES;
            }
    *err = [NSString stringWithFormat:@"unknown parameter %@ (use params to look up ids or exact titles)", idOrTitle];
    return NO;
}

- (NSDictionary *)control:(NSDictionary *)r error:(NSString **)err
{
    NSString *cmd = [r[@"cmd"] isKindOfClass:NSString.class] ? r[@"cmd"] : @"";
    if (!_engine.loaded() && ![cmd isEqualToString:@"status"]) {
        *err = @"the plug-in is not loaded yet";
        return nil;
    }
    if ([cmd isEqualToString:@"status"]) {
        const std::string dev = vs::AudioOutput::deviceName(_audio.device());
        return @{
            @"loaded" : @(_engine.loaded()),
            @"model" : _kind == vs::PluginKind::Snow ? @"Snow" : @"TI",
            @"parts" : @(_kind == vs::PluginKind::Snow ? 4 : 16),
            @"tempo" : @(_engine.tempo()),
            @"playing" : @(_engine.playing()),
            @"playTick" : @(_engine.playTick()),
            @"steps" : @(_pattern.steps),
            @"channel" : @(_pattern.channel + 1),
            @"outputDevice" : @(dev.c_str()),
            @"sampleRate" : @(_audio.sampleRate())
        };
    }
    if ([cmd isEqualToString:@"params"]) {
        NSString *filter = [r[@"filter"] isKindOfClass:NSString.class] ? r[@"filter"] : @"";
        const int part = intArg(r, @"part", 0), limit = MAX(1, intArg(r, @"limit", 200));
        NSString *prefix = part > 0 ? [NSString stringWithFormat:@"[%d] ", part] : nil;
        NSMutableArray *out = [NSMutableArray array];
        int total = 0;
        for (const vs::ParamInfo &p : _engine.parameters()) {
            NSString *t = @(p.title.c_str());
            if (prefix && ![t hasPrefix:prefix])
                continue;
            if (filter.length && [t rangeOfString:filter options:NSCaseInsensitiveSearch].location == NSNotFound)
                continue;
            if (total++ < limit)
                [out addObject:[self paramDict:p]];
        }
        return @{@"params" : out, @"total" : @(total)};
    }
    if ([cmd isEqualToString:@"get_param"] || [cmd isEqualToString:@"set_param"]) {
        uint32_t pid = 0;
        // "id"는 요청 번호라서 파라미터는 "param"(번호) 또는 "title"(정확한 이름)로 받는다
        if (![self resolveParam:r[@"param"] ?: r[@"title"] into:&pid error:err])
            return nil;
        if ([cmd isEqualToString:@"set_param"]) {
            double v = 0;
            if ([r[@"text"] isKindOfClass:NSString.class]) {
                if (!_engine.paramFromText(pid, [r[@"text"] UTF8String], v)) {
                    *err = [NSString stringWithFormat:@"the plug-in does not understand the value \"%@\" for this parameter", r[@"text"]];
                    return nil;
                }
            } else if ([r[@"value"] isKindOfClass:NSNumber.class]) {
                v = [r[@"value"] doubleValue];
            } else {
                *err = @"give value (0..1) or text";
                return nil;
            }
            if (![self spend:1 error:err])
                return nil;
            _engine.setParam(pid, v);
        }
        return [self paramDict:*_engine.paramInfo(pid)];
    }
    if ([cmd isEqualToString:@"midi"]) {
        const int st = intArg(r, @"status", 0), d1 = intArg(r, @"d1", 0), d2 = intArg(r, @"d2", 0);
        const int type = st & 0xF0;
        if (st < 0x80 || st > 0xEF || (type != 0x80 && type != 0x90 && type != 0xA0 && type != 0xB0 && type != 0xD0 && type != 0xE0)) {
            *err = @"only note off/on, poly pressure, control change, channel pressure and pitch bend are allowed";
            return nil;
        }
        if (![self spend:1 error:err])
            return nil;
        _engine.sendMidi((uint8_t)st, (uint8_t)(d1 & 127), (uint8_t)(d2 & 127));
        return @{};
    }
    if ([cmd isEqualToString:@"notes"]) {
        const int ch = MAX(1, MIN(intArg(r, @"channel", _pattern.channel + 1), 16)) - 1;
        NSArray *notes = [r[@"notes"] isKindOfClass:NSArray.class] ? r[@"notes"] : @[];
        if (notes.count > 256) {
            *err = @"at most 256 notes per call";
            return nil;
        }
        if (![self spend:notes.count error:err])
            return nil;
        vs::Engine *e = &_engine;
        int scheduled = 0;
        for (NSDictionary *n in notes) {
            if (![n isKindOfClass:NSDictionary.class])
                continue;
            const int pitch = intArg(n, @"pitch", -1), vel = MAX(1, MIN(intArg(n, @"velocity", 100), 127));
            if (pitch < 0 || pitch > 127)
                continue;
            const double start = MAX(0, MIN([n[@"start_ms"] doubleValue], 60000)) / 1000.0;
            const double dur = MAX(10, MIN(n[@"duration_ms"] ? [n[@"duration_ms"] doubleValue] : 400, 30000)) / 1000.0;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(start * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                e->sendMidi((uint8_t)(0x90 | ch), (uint8_t)pitch, (uint8_t)vel);
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((start + dur) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                e->sendMidi((uint8_t)(0x80 | ch), (uint8_t)pitch, 0);
            });
            scheduled++;
        }
        return @{@"scheduled" : @(scheduled)};
    }
    if ([cmd isEqualToString:@"all_notes_off"]) {
        const int ch = intArg(r, @"channel", 0);
        for (int c = 0; c < 16; c++)
            if (ch == 0 || ch == c + 1)
                _engine.allNotesOff(c);
        return @{};
    }
    if ([cmd isEqualToString:@"get_pattern"])
        return [self patternDict];
    if ([cmd isEqualToString:@"set_pattern"])
        return [self setPatternFrom:r error:err];
    if ([cmd isEqualToString:@"transport"]) {
        if ([r[@"tempo"] isKindOfClass:NSNumber.class]) {
            _engine.setTempo([r[@"tempo"] doubleValue]);
            [self showTempo:_engine.tempo()];
            [NSUserDefaults.standardUserDefaults setDouble:_engine.tempo() forKey:kDefTempo];
        }
        if ([r[@"play"] isKindOfClass:NSNumber.class] && [r[@"play"] boolValue] != _engine.playing())
            [self togglePlay];
        return @{@"playing" : @(_engine.playing()), @"tempo" : @(_engine.tempo())};
    }
    *err = [NSString stringWithFormat:@"unknown command %@", cmd];
    return nil;
}

// 주어진 것만 바꾼다: steps, channel, notes(전부 교체), automation(주어진 레인만 교체, 빈 points = 레인 비우기)
- (NSDictionary *)setPatternFrom:(NSDictionary *)r error:(NSString **)err
{
    vs::SeqPattern np = _pattern;
    const int TPS = vs::SeqPattern::kTicksPerStep;
    if ([r[@"steps"] isKindOfClass:NSNumber.class])
        np.steps = MAX(1, MIN([r[@"steps"] intValue], vs::SeqPattern::kMaxSteps));
    if ([r[@"channel"] isKindOfClass:NSNumber.class])
        np.channel = MAX(1, MIN([r[@"channel"] intValue], 16)) - 1;
    const int maxTick = vs::SeqPattern::kMaxSteps * TPS;
    if ([r[@"notes"] isKindOfClass:NSArray.class]) {
        NSArray *notes = r[@"notes"];
        if (notes.count > vs::SeqPattern::kMaxNotes) {
            *err = [NSString stringWithFormat:@"at most %d notes", vs::SeqPattern::kMaxNotes];
            return nil;
        }
        np.count = 0;
        for (NSDictionary *n in notes) {
            if (![n isKindOfClass:NSDictionary.class])
                continue;
            vs::SeqNote x;
            const int start = intArg(n, @"start", -1), len = intArg(n, @"len", TPS), pitch = intArg(n, @"pitch", -1);
            if (start < 0 || start >= maxTick || pitch < 0 || pitch > 127 || len <= 0)
                continue;
            x.start = (uint16_t)start, x.len = (uint16_t)MIN(len, maxTick - start), x.pitch = (uint8_t)pitch;
            x.vel = (uint8_t)MAX(1, MIN(intArg(n, @"vel", intArg(n, @"velocity", np.velocity)), 127));
            np.notes[(size_t)np.count++] = x;
        }
    }
    if ([r[@"automation"] isKindOfClass:NSArray.class]) {
        for (NSDictionary *a in r[@"automation"]) {
            if (![a isKindOfClass:NSDictionary.class])
                continue;
            int lane = intArg(a, @"lane", 0) - 1;
            uint32_t pid = 0;
            if (![self resolveParam:a[@"id"] ?: a[@"title"] into:&pid error:err])
                return nil;
            if (lane < 0) // 레인을 안 주면: 이미 그 파라미터를 쓰는 레인, 없으면 빈 레인
                for (int l = 0; l < vs::SeqPattern::kMaxLanes && lane < 0; l++)
                    if (np.lanes[(size_t)l].id == pid)
                        lane = l;
            if (lane < 0)
                for (int l = 0; l < vs::SeqPattern::kMaxLanes && lane < 0; l++)
                    if (np.lanes[(size_t)l].id == vs::AutoLane::kNone)
                        lane = l;
            if (lane < 0 || lane >= vs::SeqPattern::kMaxLanes) {
                *err = @"no free automation lane (8 lanes); give lane 1..8 to replace one";
                return nil;
            }
            NSArray *pts = [a[@"points"] isKindOfClass:NSArray.class] ? a[@"points"] : @[];
            vs::AutoLane l;
            if (pts.count == 0) {
                np.lanes[(size_t)lane] = l; // 비우기
                continue;
            }
            l.id = pid;
            for (NSDictionary *p in pts) {
                if (![p isKindOfClass:NSDictionary.class] || l.count >= vs::AutoLane::kMaxPoints)
                    continue;
                const int tick = MAX(0, MIN(intArg(p, @"tick", 0), maxTick - 1));
                double v = [p[@"value"] isKindOfClass:NSNumber.class] ? [p[@"value"] doubleValue] : 0;
                if ([p[@"text"] isKindOfClass:NSString.class] && !_engine.paramFromText(pid, [p[@"text"] UTF8String], v)) {
                    *err = [NSString stringWithFormat:@"the plug-in does not understand the value \"%@\"", p[@"text"]];
                    return nil;
                }
                l.pts[(size_t)l.count++] = {(uint16_t)tick, (float)MAX(0, MIN(v, 1))};
            }
            std::stable_sort(l.pts.begin(), l.pts.begin() + l.count, [](const vs::AutoPoint &x, const vs::AutoPoint &y) { return x.tick < y.tick; });
            np.lanes[(size_t)lane] = l;
        }
    }
    [_seqView pushUndo]; // ⌘Z로 되돌릴 수 있다
    _pattern = np;
    [_seqView patternReplaced];
    [_channelPopup selectItemAtIndex:_pattern.channel];
    _stepsBox.stringValue = [NSString stringWithFormat:@"%d", _pattern.steps];
    _stepsStepper.integerValue = _pattern.steps;
    [self refreshLanes];
    [self refreshParamBox];
    [self sequencerPatternChanged];
    _seqView.needsDisplay = YES;
    _autoView.needsDisplay = YES;
    return [self patternDict];
}

// MARK: - 오토메이션

// 재생 중: 레인 값을 에디터 화면에도 보여 준다 (소리는 오디오 스레드가 이미 바꿨다)
- (void)showAutomation
{
    const double t = _engine.playTick();
    for (int l = 0; l < vs::SeqPattern::kMaxLanes; l++) {
        const vs::AutoLane &lane = _pattern.lanes[(size_t)l];
        if (t < 0 || !lane.used()) {
            _autoShown[(size_t)l] = -1;
            continue;
        }
        const double v = lane.valueAt(t);
        if (std::fabs(v - _autoShown[(size_t)l]) >= 1.0 / 254.0) {
            _engine.showParam(lane.id, v);
            _autoShown[(size_t)l] = v;
        }
    }
}

static NSString *paramTitle(vs::Engine &e, uint32_t id)
{
    const vs::ParamInfo *pi = e.paramInfo(id);
    return pi ? @(pi->title.c_str()) : [NSString stringWithFormat:@"#%u", id];
}

- (void)refreshLanes
{
    const NSInteger sel = MAX(0, _lanePopup.indexOfSelectedItem);
    [_lanePopup removeAllItems];
    for (int l = 0; l < vs::SeqPattern::kMaxLanes; l++) {
        const vs::AutoLane &lane = _pattern.lanes[(size_t)l];
        NSString *name = lane.id == vs::AutoLane::kNone ? L(@"(비어 있음)", @"(empty)") : paramTitle(_engine, lane.id);
        [_lanePopup addItemWithTitle:[NSString stringWithFormat:@"%d: %@", l + 1, name]];
    }
    [_lanePopup selectItemAtIndex:sel];
    _autoView.lane = (int)sel;
    const vs::AutoLane &cur = _pattern.lanes[(size_t)sel];
    _paramBox.stringValue = cur.id == vs::AutoLane::kNone ? @"" : paramTitle(_engine, cur.id);
}

// 지금 채널의 파트 파라미터만 ("[2] ..." = 파트 2). TI는 파트가 16개라 목록이 너무 길어진다
- (void)refreshParamBox
{
    [_paramBox removeAllItems];
    NSString *prefix = [NSString stringWithFormat:@"[%d] ", _pattern.channel + 1];
    NSMutableArray *items = [NSMutableArray array];
    for (const vs::ParamInfo &p : _engine.parameters()) {
        NSString *t = @(p.title.c_str());
        if ([t hasPrefix:prefix] || ![t hasPrefix:@"["])
            [items addObject:t];
    }
    [_paramBox addItemsWithObjectValues:items];
}

- (void)laneChanged:(NSPopUpButton *)p { [self refreshLanes]; }

- (void)paramChosen:(NSComboBox *)b
{
    NSString *want = b.stringValue;
    for (const vs::ParamInfo &p : _engine.parameters())
        if ([want isEqualToString:@(p.title.c_str())]) {
            [self assignLaneParam:p.id];
            return;
        }
}

- (void)assignLaneParam:(uint32_t)paramId
{
    const int l = (int)MAX(0, _lanePopup.indexOfSelectedItem);
    vs::AutoLane &lane = _pattern.lanes[(size_t)l];
    if (lane.id == paramId)
        return;
    [_seqView pushUndo];
    lane.id = paramId;
    // 지금 값으로 평평한 선을 하나 그어 둔다: 점을 끌어 바로 모양을 만들 수 있게
    const float v = (float)_engine.paramValue(paramId);
    lane.count = 2;
    lane.pts[0] = {0, v};
    lane.pts[1] = {(uint16_t)MAX(0, _pattern.ticks() - 1), v};
    [self refreshLanes];
    [self automationChanged];
}

- (void)clearLane:(id)sender
{
    const int l = (int)MAX(0, _lanePopup.indexOfSelectedItem);
    [_seqView pushUndo];
    _pattern.lanes[(size_t)l] = vs::AutoLane{};
    [self refreshLanes];
    [self automationChanged];
}

- (void)automationChanged
{
    [self sequencerPatternChanged];
    _autoView.needsDisplay = YES;
}

- (NSString *)automationValueText:(uint32_t)param value:(double)v
{
    const std::string t = _engine.paramText(param, v);
    return t.empty() ? [NSString stringWithFormat:@"%.0f%%", v * 100] : @(t.c_str());
}

- (void)velChanged:(NSSlider *)s
{
    if ([_seqView setSelectedVelocity:s.intValue]) // 노트를 골라 두었으면 그 노트들의 세기 (Logic의 인스펙터처럼)
        return;
    _pattern.velocity = (uint8_t)s.intValue;
    _kbView.velocity = s.intValue;
    [self sequencerPatternChanged];
}

- (void)snapChanged:(NSPopUpButton *)p
{
    _seqView.snap = (int)p.selectedTag;
    [NSUserDefaults.standardUserDefaults setInteger:p.selectedTag forKey:kDefSnap];
}

- (void)toolChanged:(NSPopUpButton *)p
{
    _seqView.tool = (VSSeqTool)p.indexOfSelectedItem;
    [NSUserDefaults.standardUserDefaults setInteger:p.indexOfSelectedItem forKey:kDefTool];
    [_window makeFirstResponder:_seqView];
}

- (void)stepInputChanged:(NSButton *)b
{
    _cursorStep = b.state == NSControlStateValueOn ? 0 : -1;
    _stepHeld = 0;
    _seqView.cursorStep = _cursorStep;
    if (_cursorStep >= 0)
        [_window makeFirstResponder:_kbView];
}

- (void)clearPattern:(id)sender
{
    [_seqView pushUndo]; // ⌘Z로 되살릴 수 있다
    _pattern.count = 0;
    [_seqView patternReplaced];
    if (_cursorStep >= 0)
        _cursorStep = 0, _seqView.cursorStep = 0;
    [self sequencerPatternChanged];
    _seqView.needsDisplay = YES;
}

// 형식 4: 형식 3 + 레인 수 + 레인마다 [id(4), count(2)] + 점마다 [tick(2), value×65535(2)] (오토메이션)
// 패턴 저장 형식 3: [3, steps(2바이트), channel, velocity, count(2바이트)] + 노트마다 [start(2), len(2), pitch, vel] (리틀 엔디언)
// 형식 2: [2, steps, channel, velocity, count(2)] + 노트 (칸 수가 1바이트였다)
// 형식 1(이전 판): [1, steps, channel, velocity, gate*100] + 64칸 × 128비트. 읽을 때 노트로 바꾼다
- (void)savePattern
{
    NSMutableData *m = [NSMutableData data];
    const int count = MAX(0, MIN(_pattern.count, vs::SeqPattern::kMaxNotes));
    const uint8_t head[7] = {4, (uint8_t)(_pattern.steps & 0xFF), (uint8_t)(_pattern.steps >> 8), (uint8_t)_pattern.channel,
                             _pattern.velocity, (uint8_t)(count & 0xFF), (uint8_t)(count >> 8)};
    [m appendBytes:head length:7];
    for (int i = 0; i < count; i++) {
        const vs::SeqNote &n = _pattern.notes[(size_t)i];
        const uint8_t b[6] = {(uint8_t)(n.start & 0xFF), (uint8_t)(n.start >> 8), (uint8_t)(n.len & 0xFF), (uint8_t)(n.len >> 8),
                              n.pitch, n.vel};
        [m appendBytes:b length:6];
    }
    const uint8_t lanes = vs::SeqPattern::kMaxLanes;
    [m appendBytes:&lanes length:1];
    for (const vs::AutoLane &l : _pattern.lanes) {
        const int c = MAX(0, MIN(l.count, vs::AutoLane::kMaxPoints));
        const uint8_t h[6] = {(uint8_t)(l.id & 0xFF), (uint8_t)(l.id >> 8), (uint8_t)(l.id >> 16), (uint8_t)(l.id >> 24),
                              (uint8_t)(c & 0xFF), (uint8_t)(c >> 8)};
        [m appendBytes:h length:6];
        for (int i = 0; i < c; i++) {
            const uint16_t v = (uint16_t)std::lround(MAX(0, MIN(1, l.pts[(size_t)i].value)) * 65535);
            const uint8_t b[4] = {(uint8_t)(l.pts[(size_t)i].tick & 0xFF), (uint8_t)(l.pts[(size_t)i].tick >> 8), (uint8_t)(v & 0xFF),
                                  (uint8_t)(v >> 8)};
            [m appendBytes:b length:4];
        }
    }
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:m forKey:kDefPattern];
    if (_kbView && _seqView) { // 창을 만들기 전(설정 취소 등)에는 음역을 덮어쓰지 않는다
        [d setInteger:_kbView.lowNote forKey:kDefKbLow];
        [d setInteger:_seqView.lowNote forKey:kDefGridLow];
    }
}

- (void)loadPattern
{
    NSData *m = [NSUserDefaults.standardUserDefaults dataForKey:kDefPattern];
    const uint8_t *p = (const uint8_t *)m.bytes;
    const int TPS = vs::SeqPattern::kTicksPerStep;
    if (m.length == 5 + 16 * 64 && p[0] == 1) { // 형식 1은 64칸 고정
        _pattern.steps = MAX(1, MIN((int)p[1], 64));
        _pattern.channel = p[2] & 15;
        _pattern.velocity = MAX(1, MIN((int)p[3], 127));
        const int len = MAX(1, (int)lround(MAX(5, MIN((int)p[4], 98)) / 100.0 * TPS)); // 예전 gate 비율
        _pattern.count = 0;
        for (int s = 0; s < 64; s++)
            for (int n = 0; n < 128; n++)
                if ((p[5 + s * 16 + n / 8] >> (n % 8)) & 1 && _pattern.count < vs::SeqPattern::kMaxNotes) {
                    vs::SeqNote &x = _pattern.notes[(size_t)_pattern.count++];
                    x.start = (uint16_t)(s * TPS), x.len = (uint16_t)len, x.pitch = (uint8_t)n, x.vel = _pattern.velocity;
                }
        return;
    }
    if (m.length < 6 || (p[0] != 2 && p[0] != 3 && p[0] != 4))
        return;
    const bool v3 = p[0] >= 3;
    const NSUInteger hl = v3 ? 7 : 6; // 머리 길이
    if (m.length < hl)
        return;
    const int steps = v3 ? (p[1] | (p[2] << 8)) : p[1];
    const uint8_t *q = p + (v3 ? 3 : 2); // channel부터
    const int count = MIN(q[2] | (q[3] << 8), vs::SeqPattern::kMaxNotes);
    if (m.length < hl + (NSUInteger)count * 6)
        return;
    _pattern.steps = MAX(1, MIN(steps, vs::SeqPattern::kMaxSteps));
    _pattern.channel = q[0] & 15;
    _pattern.velocity = MAX(1, MIN((int)q[1], 127));
    _pattern.count = 0;
    for (int i = 0; i < count; i++) {
        const uint8_t *b = p + hl + i * 6;
        vs::SeqNote n;
        n.start = (uint16_t)(b[0] | (b[1] << 8)), n.len = (uint16_t)(b[2] | (b[3] << 8));
        n.pitch = b[4] & 127, n.vel = (uint8_t)MAX(1, MIN((int)b[5], 127));
        if (n.len == 0 || n.start >= vs::SeqPattern::kMaxSteps * TPS)
            continue;
        _pattern.notes[(size_t)_pattern.count++] = n;
    }
    if (p[0] < 4)
        return;
    NSUInteger at = hl + (NSUInteger)count * 6;
    if (at >= m.length)
        return;
    const int lanes = MIN((int)p[at++], vs::SeqPattern::kMaxLanes);
    for (int l = 0; l < lanes && at + 6 <= m.length; l++) {
        vs::AutoLane &lane = _pattern.lanes[(size_t)l];
        lane.id = (uint32_t)p[at] | ((uint32_t)p[at + 1] << 8) | ((uint32_t)p[at + 2] << 16) | ((uint32_t)p[at + 3] << 24);
        const int c = MIN(p[at + 4] | (p[at + 5] << 8), vs::AutoLane::kMaxPoints);
        at += 6;
        lane.count = 0;
        for (int i = 0; i < c && at + 4 <= m.length; i++, at += 4)
            lane.pts[(size_t)lane.count++] = {(uint16_t)(p[at] | (p[at + 1] << 8)), (p[at + 2] | (p[at + 3] << 8)) / 65535.0f};
    }
}

// MARK: - 메뉴

- (void)buildMenu
{
    NSMenu *bar = [NSMenu new];
    NSMenuItem *appItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu *app = [NSMenu new];
    [app addItemWithTitle:L(@"Virus Standalone 정보", @"About Virus Standalone") action:@selector(about:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:L(@"Virus Standalone 가리기", @"Hide Virus Standalone") action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:L(@"Virus Standalone 종료", @"Quit Virus Standalone") action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = app;

    NSMenuItem *editItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu *edit = [[NSMenu alloc] initWithTitle:L(@"편집", @"Edit")];
    [edit addItemWithTitle:L(@"실행 취소", @"Undo") action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:L(@"오려두기", @"Cut") action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:L(@"복사하기", @"Copy") action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:L(@"붙여넣기", @"Paste") action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:L(@"전체 선택", @"Select All") action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = edit;

    NSMenuItem *virusItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu *virus = [[NSMenu alloc] initWithTitle:@"Virus"];
    NSMenuItem *out = [virus addItemWithTitle:L(@"출력 장치", @"Output Device") action:nil keyEquivalent:@""];
    NSMenu *outs = [[NSMenu alloc] initWithTitle:L(@"출력 장치", @"Output Device")];
    outs.delegate = self; // 열 때마다 장치 목록을 다시 채운다
    out.submenu = outs;
    [virus addItem:NSMenuItem.separatorItem];
    [virus addItemWithTitle:L(@"화면: Virus TI Snow (4파트)", @"Editor: Virus TI Snow (4 parts)") action:@selector(useSnow:) keyEquivalent:@""];
    [virus addItemWithTitle:L(@"화면: Virus TI (16파트)", @"Editor: Virus TI (16 parts)") action:@selector(useTI:) keyEquivalent:@""];
    [virus addItem:NSMenuItem.separatorItem];
    [virus addItemWithTitle:L(@"MIDI 입력 다시 찾기", @"Rescan MIDI Inputs") action:@selector(rescanMidi:) keyEquivalent:@""];
    [virus addItemWithTitle:L(@"Access 설치 파일 다시 불러오기…", @"Re-import Access Installer…") action:@selector(reimportAccess:) keyEquivalent:@""];
    [virus addItem:NSMenuItem.separatorItem];
    NSMenuItem *langItem = [virus addItemWithTitle:L(@"언어", @"Language") action:nil keyEquivalent:@""];
    NSMenu *langs = [[NSMenu alloc] initWithTitle:L(@"언어", @"Language")];
    // 언어 이름은 관례대로 각 언어로 적는다
    NSArray *choices = @[ @[ @"auto", L(@"자동 (macOS 설정)", @"Automatic (macOS setting)") ], @[ @"ko", @"한국어" ],
                          @[ @"en", @"English" ] ];
    for (NSArray *c in choices) {
        NSMenuItem *it = [langs addItemWithTitle:c[1] action:@selector(pickLanguage:) keyEquivalent:@""];
        it.representedObject = c[0];
        it.state = [VSLanguageSetting() isEqualToString:c[0]] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    langItem.submenu = langs;
    // 컨트롤 설명(안내판, ? 도움말)의 언어는 따로 고를 수 있다: 앱과 스킨은 영어, 설명만 한국어로도
    NSMenuItem *helpItem = [virus addItemWithTitle:L(@"설명 언어", @"Explanation Language") action:nil keyEquivalent:@""];
    NSMenu *helps = [[NSMenu alloc] initWithTitle:L(@"설명 언어", @"Explanation Language")];
    NSString *helpPref = [NSUserDefaults.standardUserDefaults stringForKey:kDefHelpLang] ?: @"app";
    NSArray *helpChoices = @[ @[ @"app", L(@"앱 언어 따름", @"Same as App Language") ], @[ @"ko", @"한국어" ], @[ @"en", @"English" ] ];
    for (NSArray *c in helpChoices) {
        NSMenuItem *it = [helps addItemWithTitle:c[1] action:@selector(pickHelpLanguage:) keyEquivalent:@""];
        it.representedObject = c[0];
        it.state = [helpPref isEqualToString:c[0]] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    helpItem.submenu = helps;
    virusItem.submenu = virus;

    NSMenuItem *viewItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu *view = [[NSMenu alloc] initWithTitle:L(@"보기", @"View")];
    [view addItemWithTitle:L(@"키보드·시퀀서 보이기", @"Show Keyboard & Sequencer") action:@selector(togglePanel:) keyEquivalent:@"k"];
    [view addItemWithTitle:L(@"시퀀서 재생/정지", @"Play/Stop Sequencer") action:@selector(togglePlayMenu:) keyEquivalent:@"r"];
    [view addItem:NSMenuItem.separatorItem];
    [view addItemWithTitle:L(@"스킨: Access 원본", @"Skin: Original Access") action:@selector(useOriginalSkin:) keyEquivalent:@""];
    [view addItemWithTitle:L(@"스킨: Modern", @"Skin: Modern") action:@selector(useModernSkin:) keyEquivalent:@""];
    [view addItem:NSMenuItem.separatorItem];
    // 화면 배치: 원래 Access 화면(탭으로 한 페이지씩)과 큰 화면(여러 페이지 한꺼번에) 중 하나
    [view addItemWithTitle:L(@"화면: Access 원본 (한 페이지씩)", @"Layout: Original Access (One Page at a Time)") action:@selector(useOriginalLayout:) keyEquivalent:@"1"];
    [view addItemWithTitle:L(@"화면: 큰 화면 (여러 페이지 한꺼번에)", @"Layout: Big Screen (Several Pages at Once)") action:@selector(useWideLayout:) keyEquivalent:@"2"];
    viewItem.submenu = view;

    NSMenuItem *winItem = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu *win = [[NSMenu alloc] initWithTitle:L(@"윈도우", @"Window")];
    [win addItemWithTitle:L(@"최소화", @"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    winItem.submenu = win;
    NSApp.windowsMenu = win;
    NSApp.mainMenu = bar;
}

- (void)menuNeedsUpdate:(NSMenu *)menu
{
    [menu removeAllItems];
    NSString *cur = [NSUserDefaults.standardUserDefaults stringForKey:kDefOutput] ?: @"";
    NSMenuItem *def = [menu addItemWithTitle:L(@"시스템 기본 출력", @"System Default Output") action:@selector(pickOutput:) keyEquivalent:@""];
    def.representedObject = @"";
    def.state = cur.length == 0 ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:NSMenuItem.separatorItem];
    for (auto &d : vs::AudioOutput::outputDevices()) {
        NSString *uid = @(d.uid.c_str());
        NSMenuItem *it = [menu addItemWithTitle:@(d.name.c_str()) action:@selector(pickOutput:) keyEquivalent:@""];
        it.representedObject = uid;
        it.state = [uid isEqualToString:cur] ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    if (item.action == @selector(useSnow:))
        item.state = _kind == vs::PluginKind::Snow ? NSControlStateValueOn : NSControlStateValueOff;
    else if (item.action == @selector(useTI:))
        item.state = _kind == vs::PluginKind::TI ? NSControlStateValueOn : NSControlStateValueOff;
    else if (item.action == @selector(togglePanel:))
        item.state = _panelVisible ? NSControlStateValueOn : NSControlStateValueOff;
    else if (item.action == @selector(useOriginalSkin:) || item.action == @selector(useModernSkin:)) {
        const bool modern = vti::cc::skin_modern(); // 플러그인 Options 페이지에서 바꾼 것도 따른다
        item.state = (item.action == @selector(useModernSkin:)) == modern ? NSControlStateValueOn : NSControlStateValueOff;
        return _view != nullptr;
    } else if (item.action == @selector(useOriginalLayout:) || item.action == @selector(useWideLayout:)) {
        const bool wide = VSWideLayout(); // 두 스킨 모두 큰 화면이 있다
        item.state = (item.action == @selector(useWideLayout:)) == wide ? NSControlStateValueOn : NSControlStateValueOff;
        return _view != nullptr;
    }
    return YES;
}

- (void)pickOutput:(NSMenuItem *)item
{
    [NSUserDefaults.standardUserDefaults setObject:item.representedObject forKey:kDefOutput];
    [self openAudio];
}

- (void)switchKind:(vs::PluginKind)k
{
    if (k == _kind || !_engine.loaded())
        return;
    [self reloadPlugin:^{
      self->_kind = k; // 상태는 내리기 전에 이전 모델의 파일로 저장됐다
      [NSUserDefaults.standardUserDefaults setObject:k == vs::PluginKind::Snow ? @"snow" : @"ti" forKey:kDefKind];
    }];
}

// 플러그인을 상태를 지닌 채 새로 만든다 (모델 전환, Access 폴더 전환). between: 내린 다음, 다시 올리기 전에
- (void)reloadPlugin:(void (^)(void))between
{
    [self saveState];
    [self savePattern];
    [self tearDownWindow];
    _audio.close();
    _engine.unload();
    between();
    [self loadPlugin];
}

- (void)useSnow:(id)s { [self switchKind:vs::PluginKind::Snow]; }
- (void)useTI:(id)s { [self switchKind:vs::PluginKind::TI]; }

- (void)rescanMidi:(id)s
{
    _midi.rescan();
    [self updateStatus];
}

- (void)reimportAccess:(id)s
{
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.allowedContentTypes = @[ [UTType typeWithFilenameExtension:@"pkg"] ];
    p.message = L(@"Virus TI Software Suite 설치 파일(.pkg)을 선택하세요 (다음 실행부터 적용)", @"Choose the Virus TI Software Suite installer (.pkg) (used from the next launch)");
    if ([p runModal] != NSModalResponseOK || !p.URL)
        return;
    NSString *err = nil;
    if (!VSInstallAccessFromPkg(p.URL, &err))
        [self fail:L(@"설치 파일에서 Virus 파일을 꺼내지 못했습니다", @"Could not copy the Virus files from the installer") detail:err];
}

- (void)togglePanel:(id)s
{
    _panelVisible = !_panelVisible;
    [NSUserDefaults.standardUserDefaults setBool:_panelVisible forKey:kDefPanel];
    if (!_panelVisible)
        [_kbView allUp];
    [self relayout];
}

- (void)togglePlayMenu:(id)s { [self togglePlay]; }

// 스킨 전환: 설정 파일에 쓰고 플러그인 화면만 닫았다 다시 연다 (플러그인은 화면을 열 때 스킨을 읽는다)
- (void)useOriginalSkin:(id)s { [self switchSkin:NO]; }
- (void)useModernSkin:(id)s { [self switchSkin:YES]; }
- (void)switchSkin:(BOOL)modern
{
    if (modern == vti::cc::skin_modern())
        return;
    std::string err;
    if (!vti::cc::set_skin_modern(modern, err)) {
        [self fail:L(@"스킨 설정을 저장하지 못했습니다", @"Could not save the skin setting") detail:@(err.c_str())];
        return;
    }
    [self reopenEditor];
}

- (void)useOriginalLayout:(id)s { [self switchLayout:NO]; }
- (void)useWideLayout:(id)s { [self switchLayout:YES]; }
- (void)switchLayout:(BOOL)wide
{
    if (wide == VSWideLayout())
        return;
    std::string err;
    if (!vti::cc::set_settings({{"layout-wide", wide ? "on" : ""}}, err)) {
        [self fail:L(@"화면 설정을 저장하지 못했습니다", @"Could not save the layout setting") detail:@(err.c_str())];
        return;
    }
    [self reopenEditor];
}

- (void)reopenEditor
{
    if (!_view || !_window)
        return;
    _view->setFrame(nullptr);
    _view->removed();
    _view->release();
    _view = _engine.createEditor();
    if (!_view) {
        [self fail:L(@"플러그인 화면을 만들지 못했습니다", @"Could not create the plug-in editor") detail:nil];
        return;
    }
    ViewRect r;
    _view->getSize(&r);
    _editorW = MAX(200, r.getWidth());
    _editorH = MAX(100, r.getHeight());
    [self relayout];
    _view->setFrame(&_frame);
    if (_view->isPlatformTypeSupported(kPlatformTypeNSView) == kResultTrue)
        _view->attached((__bridge void *)_editorHost, kPlatformTypeNSView);
}

// 언어를 바꾸면 메뉴와 키보드·시퀀서 패널을 새 문구로 다시 만든다 (플러그인 화면은 그대로)
- (void)pickHelpLanguage:(NSMenuItem *)item
{
    [NSUserDefaults.standardUserDefaults setObject:item.representedObject forKey:kDefHelpLang];
    [self applyHelpText]; // TI Revive는 다음에 설명을 찾을 때 새 파일을 읽는다
    [self buildMenu];
    if (_view) // 안내판에 떠 있는 설명도 바로 바꾼다
        [self reopenEditor];
}

- (void)pickLanguage:(NSMenuItem *)item
{
    VSSetLanguageSetting(item.representedObject);
    [self buildMenu];
    [self applyHelpText]; // 설명은 다음에 가리킬 때부터 새 언어로
    // 원본 스킨의 글자도 언어를 따른다: Access 폴더가 바뀌면 플러그인을 새로 만든다 (창과 패널도 새로)
    if (_engine.loaded() && ![[self wantedAccessDir] isEqualToString:_accessDirInUse ?: @""]) {
        [self reloadPlugin:^{
          [self applyAccessDir];
        }];
        return;
    }
    if (!_panel)
        return;
    [self savePattern]; // 건반·격자 음역을 새 패널로 넘긴다
    const BOOL stepOn = _stepInput.state == NSControlStateValueOn;
    NSView *content = _panel.superview;
    [_kbView allUp];
    [_panel removeFromSuperview];
    _panel = nil, _seqView = nil, _kbView = nil, _status = nil;
    [self buildPanel:content];
    _stepInput.state = stepOn ? NSControlStateValueOn : NSControlStateValueOff;
    _seqView.cursorStep = _cursorStep;
    [self relayout];
}

- (void)about:(id)s
{
    NSString *credits = L(
        @"Access Virus TI / TI2 / Snow를 DAW 없이 쓰는 독립 실행 앱입니다.\n\n"
        @"장비 모델·편집 화면·USB broker: TI Revive (github.com/derpsn/ti-revive, MIT 라이선스)\n"
        @"화면 이미지와 ROM은 사용자의 Access 설치 파일에서 실행할 때 읽으며, 앱에는 들어 있지 않습니다.\n\n"
        @"Access, Virus는 Access Music Electronics GmbH의 상표입니다. 이 앱은 Access Music 또는 Kemper와 관계가 없습니다.",
        @"A standalone app for the Access Virus TI / TI2 / Snow, no DAW needed.\n\n"
        @"Device model, editor and USB broker: TI Revive (github.com/derpsn/ti-revive, MIT license)\n"
        @"The skin and ROM are read from your own Access installer at runtime; the app does not contain them.\n\n"
        @"Access and Virus are trademarks of Access Music Electronics GmbH. This app is not affiliated with Access "
        @"Music or Kemper.");
    [NSApp orderFrontStandardAboutPanelWithOptions:@{
        NSAboutPanelOptionCredits : [[NSAttributedString alloc]
            initWithString:credits
                attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:11],
                             NSForegroundColorAttributeName : NSColor.labelColor}]
    }];
}

// MARK: - 종료

- (void)saveState
{
    if (!_engine.loaded())
        return;
    std::vector<uint8_t> st = _engine.state();
    if (!st.empty())
        [[NSData dataWithBytes:st.data() length:st.size()] writeToFile:[self statePath] atomically:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }

- (void)applicationWillTerminate:(NSNotification *)n
{
    if (_duplicate)
        return;
    [_control stop];
    [self savePattern];
    _engine.setPlaying(false);
    [self saveState];
    [self tearDownWindow];
    _midi.close();
    _audio.close(); // 렌더 콜백이 멈춘 뒤에
    _engine.stop(); // 플러그인을 끈다
    _engine.unload();
}

@end

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        VSAppDelegate *delegate = [VSAppDelegate new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
