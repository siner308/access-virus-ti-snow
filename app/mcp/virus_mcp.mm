// virus_mcp.mm - virus-mcp: Claude Code / Codex가 Virus Standalone 앱을 다루고 Access 매뉴얼을 찾게 하는 MCP 서버
// 표준 입출력으로 줄 단위 JSON-RPC 2.0을 주고받는다 (MCP stdio 전송). stdout에는 응답만 쓰고 로그는 stderr로.
// 앱 번들의 Contents/Helpers/virus-mcp로 들어가고, 사용자가 직접 등록한다:
//   claude mcp add virus -- "/Applications/Virus Standalone.app/Contents/Helpers/virus-mcp"
// 장비 보호: 패치를 신스 메모리에 저장하거나 SysEx를 보내는 도구는 일부러 두지 않는다
#import "mcp.h"
#include <cmath>
#include <csignal>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>

#ifndef VS_VERSION
#define VS_VERSION "0.0.0"
#endif

static NSString *const kLatestProtocol = @"2025-06-18";

NSString *VMSupportDir(void)
{
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:@"Virus Standalone"];
}

void VMLog(NSString *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    fprintf(stderr, "virus-mcp: %s\n", s.UTF8String);
}

// ---- JSON 도우미 ----

// 실수는 유효숫자 6자리로 줄인다: 0.031496000000000003 같은 꼬리는 모델에게 토큰 낭비일 뿐이다
static id tidy(id v)
{
    if ([v isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:[v count]];
        [v enumerateKeysAndObjectsUsingBlock:^(id k, id x, BOOL *) { d[k] = tidy(x); }];
        return d;
    }
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:[v count]];
        for (id x in v)
            [a addObject:tidy(x)];
        return a;
    }
    // 앱의 JSON을 다시 읽으면 긴 소수는 NSDecimalNumber로 들어오므로 종류를 가리지 않고 정수가 아닌 값만 줄인다
    if ([v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID()) {
        const double d = [v doubleValue];
        if (std::isfinite(d) && d != std::floor(d))
            return [NSDecimalNumber decimalNumberWithString:[NSString stringWithFormat:@"%.6g", d]
                                                     locale:@{NSLocaleDecimalSeparator: @"."}];
    }
    return v;
}

static NSString *pretty(id obj)
{
    obj = tidy(obj);
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj
                                                options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys |
                                                        NSJSONWritingWithoutEscapingSlashes
                                                  error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : [obj description];
}

static void send(NSDictionary *msg)
{
    NSError *err = nil;
    NSData *d = [NSJSONSerialization dataWithJSONObject:msg options:NSJSONWritingWithoutEscapingSlashes error:&err];
    if (!d) {
        VMLog(@"cannot encode response: %@", err.localizedDescription);
        return;
    }
    fwrite(d.bytes, 1, d.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void reply(id reqId, id result) { send(@{@"jsonrpc": @"2.0", @"id": reqId, @"result": result}); }

static void replyError(id reqId, int code, NSString *message)
{
    send(@{@"jsonrpc": @"2.0", @"id": reqId ?: NSNull.null, @"error": @{@"code": @(code), @"message": message}});
}

// 모델이 숫자를 문자열로 보내는 일이 있어 둘 다 받는다
static BOOL numArg(NSDictionary *a, NSString *key, double *out)
{
    id v = a[key];
    if ([v isKindOfClass:NSNumber.class]) {
        *out = [v doubleValue];
        return YES;
    }
    if ([v isKindOfClass:NSString.class]) {
        NSScanner *sc = [NSScanner scannerWithString:v];
        double d;
        if ([sc scanDouble:&d] && sc.isAtEnd) {
            *out = d;
            return YES;
        }
    }
    return NO;
}

static NSInteger intArg(NSDictionary *a, NSString *key, NSInteger def)
{
    double d;
    return numArg(a, key, &d) ? (NSInteger)d : def;
}

// ---- 도구 정의 ----

static NSDictionary *obj(NSDictionary *props, NSArray *required)
{
    NSMutableDictionary *s = [@{@"type": @"object", @"properties": props ?: @{}} mutableCopy];
    if (required.count)
        s[@"required"] = required;
    return s;
}

static NSDictionary *tool(NSString *name, NSString *title, NSString *desc, NSDictionary *schema, BOOL readOnly)
{
    return @{@"name": name, @"title": title, @"description": desc, @"inputSchema": schema,
             @"annotations": @{@"title": title, @"readOnlyHint": @(readOnly), @"destructiveHint": @NO,
                               @"openWorldHint": @NO}};
}

static NSString *const kNeedsApp = @" Needs the Virus Standalone app running, or the TI Revive (Snow) plug-in open in a DAW (Logic, GarageBand; installed by scripts/install-au.sh). In a DAW the plug-in answers status, parameters and notes; the pattern and transport are the DAW's, so use the DAW's own tools for tracks, regions and playback there.";
static NSString *const kParts = @" Snow parts 1-4 = MIDI channels 1-4 (TI/TI2: 16 parts on channels 1-16).";

static NSArray *toolList(void)
{
    static NSArray *list;
    if (list)
        return list;
    NSDictionary *channel = @{@"type": @"integer", @"minimum": @1, @"maximum": @16,
                              @"description": @"MIDI channel 1-16 (Snow part n = channel n)."};
    NSDictionary *paramId = @{@"type": @"integer", @"description": @"Parameter id from virus_list_parameters."};
    NSDictionary *byte = @{@"type": @"integer", @"minimum": @0, @"maximum": @127};
    list = @[
        tool(@"virus_status", @"Virus status",
             [@"State of the running Virus Standalone app: loaded (plugin ready), model (TI/TI2/Snow), parts, "
              @"sequencer tempo (BPM), playing, playTick, steps (pattern length in 16th steps), channel (MIDI channel "
              @"the on-screen keyboard and sequencer use), outputDevice. Call this first to check the app is up."
              stringByAppendingFormat:@"%@%@", kParts, kNeedsApp],
             obj(nil, nil), YES),
        tool(@"virus_list_parameters", @"List Virus parameters",
             [@"List the synth's parameters with current values. Titles look like \"[1] Filter1 Cutoff\" where [n] is "
              @"the part number. Each item: id (use with get/set), title, units, steps (number of discrete values; 0 = "
              @"continuous), value (normalized 0..1), text (display value). Narrow with filter (case-insensitive "
              @"substring of the title, e.g. \"cutoff\", \"arp\", \"lfo1\", \"osc2\") and part; at most limit items "
              @"come back (default 200), total is the full match count. The parameter names follow the Access "
              @"manuals, so manuals_search can explain what one does."
              stringByAppendingFormat:@"%@%@", kParts, kNeedsApp],
             obj(@{@"filter": @{@"type": @"string", @"description": @"Case-insensitive substring of the title."},
                   @"part": @{@"type": @"integer", @"minimum": @1, @"maximum": @16, @"description": @"Only this part."},
                   @"limit": @{@"type": @"integer", @"minimum": @1, @"description": @"Max items (default 200)."}},
                 nil),
             YES),
        tool(@"virus_get_parameter", @"Get Virus parameter",
             [@"Read one parameter: id, title, value (normalized 0..1), text (display value)." stringByAppendingString:kNeedsApp],
             obj(@{@"id": paramId}, @[@"id"]), YES),
        tool(@"virus_set_parameter", @"Set Virus parameter",
             [@"Set one parameter by id. Give either value (normalized 0..1) or text (a display value in the same form "
              @"as the parameter's text, e.g. \"Saw\" or \"64\"; the app parses it). Returns what was applied. The sound "
              @"on the hardware changes immediately, so set values with care and one at a time: the app rate-limits "
              @"parameter changes, so do not sweep a value in a fast loop (for movement over time use automation in "
              @"virus_set_pattern). Edits live in the current patch only; there is intentionally no tool to store "
              @"patches to the synth's memory or to send raw SysEx (hardware safety)."
              stringByAppendingString:kNeedsApp],
             obj(@{@"id": paramId,
                   @"value": @{@"type": @"number", @"minimum": @0, @"maximum": @1, @"description": @"Normalized 0..1."},
                   @"text": @{@"type": @"string", @"description": @"Display value, instead of value."}},
                 @[@"id"]),
             NO),
        tool(@"virus_list_named", @"List all Virus parameters by path",
             @"Every patch parameter of a part by its path (\"Oscillator 1/Model\", \"Unison/Mode\", \"Delay/Clock\"), "
             @"including page B and the menus that virus_list_parameters (the host's automation list) leaves out. "
             @"Each item: path, scope, min, max, value (raw), text; with a filter also options (the value list's texts). "
             @"Globals and the multi's routing are not listed. Only while the plug-in runs in a DAW (TI Revive AU/VST3 "
             @"with the Virus Standalone patches), not in the Virus Standalone app.",
             obj(@{@"part": @{@"type": @"integer", @"minimum": @1, @"maximum": @16, @"description": @"Part (default 1)."},
                   @"filter": @{@"type": @"string", @"description": @"Case-insensitive substring of the path."},
                   @"limit": @{@"type": @"integer", @"minimum": @1, @"description": @"Max items (default 300)."}},
                 nil),
             YES),
        tool(@"virus_set_named", @"Set a Virus parameter by path",
             @"Set one patch parameter of a part by path (see virus_list_named), as the editor would: give value (raw, "
             @"min..max) or text (one of its options, e.g. \"HyperSaw\"). Refuses globals and routing. Edits the "
             @"current patch only, rate-limited like virus_set_parameter; nothing is stored to the synth. Only while "
             @"the plug-in runs in a DAW.",
             obj(@{@"path": @{@"type": @"string", @"description": @"Parameter path, e.g. \"Unison/Mode\"."},
                   @"part": @{@"type": @"integer", @"minimum": @1, @"maximum": @16, @"description": @"Part (default 1)."},
                   @"value": @{@"type": @"integer", @"description": @"Raw value in min..max."},
                   @"text": @{@"type": @"string", @"description": @"An option text, instead of value."}},
                 @[@"path"]),
             NO),
        tool(@"virus_play_notes", @"Play notes",
             [@"Play notes now on one MIDI channel, e.g. to audition a sound or a short phrase. Each note: pitch (MIDI "
              @"0-127, 60 = middle C), velocity (1-127, default 100), start_ms (offset from now, default 0), "
              @"duration_ms. For loops write a pattern with virus_set_pattern instead."
              stringByAppendingFormat:@"%@%@", kParts, kNeedsApp],
             obj(@{@"channel": channel,
                   @"notes": @{@"type": @"array", @"minItems": @1, @"maxItems": @256,
                               @"items": obj(@{@"pitch": byte,
                                               @"velocity": @{@"type": @"integer", @"minimum": @1, @"maximum": @127},
                                               @"start_ms": @{@"type": @"number", @"minimum": @0},
                                               @"duration_ms": @{@"type": @"number", @"minimum": @1}},
                                             @[@"pitch", @"duration_ms"])}},
                 @[@"channel", @"notes"]),
             NO),
        tool(@"virus_send_midi", @"Send MIDI message",
             [@"Send one MIDI channel message: note off 0x80, note on 0x90, poly pressure 0xA0, control change 0xB0, "
              @"channel pressure 0xD0, pitch bend 0xE0; the low nibble of status is the channel (0 = channel 1), so "
              @"status 144 = note on channel 1, 176 = CC channel 1. d1/d2 are data bytes 0-127 (pitch bend: d1 = LSB, "
              @"d2 = MSB, center d1=0 d2=64). Program change, SysEx and system messages are rejected by design "
              @"(hardware safety). Prefer virus_set_parameter over CCs for sound edits."
              stringByAppendingFormat:@"%@%@", kParts, kNeedsApp],
             obj(@{@"status": @{@"type": @"integer", @"minimum": @128, @"maximum": @239,
                                @"description": @"Status byte incl. channel (decimal)."},
                   @"d1": byte, @"d2": byte},
                 @[@"status", @"d1"]),
             NO),
        tool(@"virus_all_notes_off", @"All notes off",
             [@"Stop hanging notes: all notes off on one channel, or on every channel if channel is omitted."
              stringByAppendingString:kNeedsApp],
             obj(@{@"channel": channel}, nil), NO),
        tool(@"virus_get_pattern", @"Get sequencer pattern",
             [@"Read the app's step sequencer pattern: steps (length in 16th steps; 16 steps = 1 bar), channel, tempo "
              @"(BPM), ticksPerStep (24), notes [{start, len, pitch, vel}] with start/len in ticks, automation "
              @"[{id, title, points:[{tick, value}]}] with value normalized 0..1."
              stringByAppendingString:kNeedsApp],
             obj(nil, nil), YES),
        tool(@"virus_set_pattern", @"Set sequencer pattern",
             [@"Replace parts of the step sequencer pattern; only the fields given are replaced (give only notes to "
              @"keep the automation, etc.). Timing is in ticks: 24 ticks per 16th-note step, 96 per quarter note, "
              @"16 steps = 384 ticks = 1 bar. steps = pattern length in 16th steps (1-1024). channel = MIDI channel "
              @"the sequencer plays. notes = [{start, len, pitch 0-127, vel 1-127}] (start/len in ticks). automation "
              @"= up to 8 lanes, each {id: parameter id from virus_list_parameters, points: [{tick, value}]} with "
              @"value normalized 0..1 and at most 256 points per lane; the parameter follows the points while the "
              @"pattern plays (automation is the safe way to move a parameter over time). Start playback with "
              @"virus_transport {play: true}."
              stringByAppendingFormat:@"%@%@", kParts, kNeedsApp],
             obj(@{@"steps": @{@"type": @"integer", @"minimum": @1, @"maximum": @1024},
                   @"channel": channel,
                   @"notes": @{@"type": @"array",
                               @"items": obj(@{@"start": @{@"type": @"integer", @"minimum": @0},
                                               @"len": @{@"type": @"integer", @"minimum": @1},
                                               @"pitch": byte,
                                               @"vel": @{@"type": @"integer", @"minimum": @1, @"maximum": @127}},
                                             @[@"start", @"len", @"pitch"])},
                   @"automation": @{@"type": @"array", @"maxItems": @8,
                                    @"items": obj(@{@"id": paramId,
                                                    @"points": @{@"type": @"array", @"maxItems": @256,
                                                                 @"items": obj(@{@"tick": @{@"type": @"integer", @"minimum": @0},
                                                                                 @"value": @{@"type": @"number", @"minimum": @0, @"maximum": @1}},
                                                                               @[@"tick", @"value"])}},
                                                  @[@"id", @"points"])}},
                 nil),
             NO),
        tool(@"virus_transport", @"Sequencer transport",
             [@"Start or stop the step sequencer (play: true/false) and/or set its tempo in BPM. The Virus "
              @"arpeggiator and LFO clock sync follow this tempo." stringByAppendingString:kNeedsApp],
             obj(@{@"play": @{@"type": @"boolean"},
                   @"tempo": @{@"type": @"number", @"minimum": @20, @"maximum": @300, @"description": @"BPM."}},
                 nil),
             NO),
        tool(@"manuals_list", @"List Access manuals",
             @"List the Access Virus manuals (PDF) available for search: name and page count. Includes the Virus TI "
             @"Reference, User Manual, Snow/TI Quickstart, TI2 addendum, Atomizer, Virus Control tutorial and others. "
             @"Does not need the app to be running. The first call after a manual changes extracts its text (a few "
             @"seconds); later calls use a cache.",
             obj(nil, nil), YES),
        tool(@"manuals_search", @"Search Access manuals",
             @"Full-text search over the Access Virus manuals. The manuals are in English, so search with English synth "
             @"terms (translate the user's question first, e.g. 필터 포화 -> \"filter saturation\", 아르페지에이터 패턴 길이 "
             @"-> \"arpeggiator pattern length\"). Pages containing all query words are ranked by term frequency, "
             @"with a bonus when the words appear together as a phrase. Returns [{manual, page (1-based), score, "
             @"snippet}]; then read promising pages in full with manuals_read_page. Does not need the app.",
             obj(@{@"query": @{@"type": @"string", @"description": @"English search words."},
                   @"limit": @{@"type": @"integer", @"minimum": @1, @"maximum": @50, @"description": @"Max results (default 8)."}},
                 @[@"query"]),
             YES),
        tool(@"manuals_read_page", @"Read manual page",
             @"Return the full text of manual pages (1-based page numbers as returned by manuals_search). manual is "
             @"the name from manuals_list (case-insensitive; a unique part of the name also works). count = number of "
             @"consecutive pages, 1-5 (default 1). Does not need the app.",
             obj(@{@"manual": @{@"type": @"string"},
                   @"page": @{@"type": @"integer", @"minimum": @1},
                   @"count": @{@"type": @"integer", @"minimum": @1, @"maximum": @5}},
                 @[@"manual", @"page"]),
             YES),
        tool(@"controls_explain", @"Explain a control (Korean)",
             @"Search the app's Korean explanations of the on-screen Virus controls (what a knob or menu does and how "
             @"it sounds when turned up or down, written for players). Query with the parameter or control name in "
             @"English (e.g. \"cutoff\", \"Filter1 Cutoff\", \"Saturation\", \"Arp\") or with Korean words. Returns "
             @"[{key (\"Section/Control\"), title, text}]. Good for answering Korean users in Korean; use "
             @"manuals_search for deeper detail. Does not need the app.",
             obj(@{@"query": @{@"type": @"string"},
                   @"limit": @{@"type": @"integer", @"minimum": @1, @"maximum": @30, @"description": @"Max results (default 10)."}},
                 @[@"query"]),
             YES),
    ];
    return list;
}

// ---- 도구 실행 ----

// 앱 명령 이름 (MCP 도구 이름 → control.sock의 cmd)
static NSDictionary<NSString *, NSString *> *appCommands(void)
{
    return @{@"virus_status": @"status", @"virus_list_parameters": @"params", @"virus_get_parameter": @"get_param",
             @"virus_set_parameter": @"set_param", @"virus_play_notes": @"notes", @"virus_send_midi": @"midi",
             @"virus_all_notes_off": @"all_notes_off", @"virus_get_pattern": @"get_pattern",
             @"virus_set_pattern": @"set_pattern", @"virus_transport": @"transport",
             @"virus_list_named": @"named_params", @"virus_set_named": @"set_named"};
}

// 앱도 같은 검사를 하지만, 앱까지 가기 전에 모델이 고칠 수 있게 분명한 이유를 돌려준다
static NSString *checkAppArgs(NSString *name, NSDictionary *a)
{
    double d;
    if ([name isEqualToString:@"virus_get_parameter"] || [name isEqualToString:@"virus_set_parameter"]) {
        if (!a[@"id"])
            return @"id is required (see virus_list_parameters).";
    }
    if ([name isEqualToString:@"virus_set_parameter"]) {
        const BOOL hasValue = a[@"value"] != nil, hasText = a[@"text"] != nil;
        if (hasValue == hasText)
            return @"Give exactly one of value (normalized 0..1) or text.";
        if (hasValue && (!numArg(a, @"value", &d) || d < 0 || d > 1))
            return @"value must be a number from 0 to 1 (normalized).";
    }
    if ([name isEqualToString:@"virus_send_midi"]) {
        if (!numArg(a, @"status", &d))
            return @"status is required.";
        const int type = (int)d & 0xF0;
        if (d < 0x80 || d > 0xEF || type == 0xC0)
            return @"Only note off/on, poly pressure, control change, channel pressure and pitch bend are allowed "
                   @"(status 0x80-0xBF or 0xD0-0xEF). Program change, SysEx and system messages are blocked.";
        for (NSString *k in @[@"d1", @"d2"])
            if (a[k] && (!numArg(a, k, &d) || d < 0 || d > 127))
                return [NSString stringWithFormat:@"%@ must be 0-127.", k];
    }
    if ([name isEqualToString:@"virus_play_notes"]) {
        if (!numArg(a, @"channel", &d) || d < 1 || d > 16)
            return @"channel must be 1-16.";
        if (![a[@"notes"] isKindOfClass:NSArray.class] || [a[@"notes"] count] == 0)
            return @"notes must be a non-empty array of {pitch, velocity?, start_ms?, duration_ms}.";
    }
    if (a[@"channel"] && (!numArg(a, @"channel", &d) || d < 1 || d > 16))
        return @"channel must be 1-16.";
    return nil;
}

static NSDictionary *toolResult(NSString *text, BOOL isError)
{
    return @{@"content": @[@{@"type": @"text", @"text": text ?: @""}], @"isError": @(isError)};
}

static NSDictionary *callTool(NSString *name, NSDictionary *args)
{
    // 선택 인자를 null로 보내는 클라이언트가 있어 빼고 넘긴다
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    [args enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *) {
        if (v != NSNull.null)
            a[k] = v;
    }];
    NSString *err = nil;

    if (NSString *cmd = appCommands()[name]) {
        if (NSString *bad = checkAppArgs(name, a))
            return toolResult(bad, YES);
        // 소켓에서 "id"는 요청 번호라 파라미터 id는 "param"으로 보낸다 (도구 인자 이름은 모델에게 익숙한 id로 둔다)
        if ([cmd isEqualToString:@"get_param"] || [cmd isEqualToString:@"set_param"]) {
            a[@"param"] = a[@"id"];
            [a removeObjectForKey:@"id"];
        }
        NSDictionary *r = VMAppCommand(cmd, a, &err);
        return r ? toolResult(pretty(r), NO) : toolResult(err, YES);
    }
    if ([name isEqualToString:@"manuals_list"]) {
        NSArray *r = VMManualsList(&err);
        return r ? toolResult(pretty(@{@"manuals": r}), NO) : toolResult(err, YES);
    }
    if ([name isEqualToString:@"manuals_search"]) {
        NSString *q = [a[@"query"] isKindOfClass:NSString.class] ? a[@"query"] : nil;
        if (!q.length)
            return toolResult(@"query is required (English words).", YES);
        NSDictionary *r = VMManualsSearch(q, intArg(a, @"limit", 8), &err);
        return r ? toolResult(pretty(r), NO) : toolResult(err, YES);
    }
    if ([name isEqualToString:@"manuals_read_page"]) {
        NSString *m = [a[@"manual"] isKindOfClass:NSString.class] ? a[@"manual"] : nil;
        const NSInteger page = intArg(a, @"page", 0);
        if (!m.length || page < 1)
            return toolResult(@"manual and page (1-based) are required.", YES);
        NSString *r = VMManualsReadPage(m, page, intArg(a, @"count", 1), &err);
        return r ? toolResult(r, NO) : toolResult(err, YES);
    }
    if ([name isEqualToString:@"controls_explain"]) {
        NSString *q = [a[@"query"] isKindOfClass:NSString.class] ? a[@"query"] : nil;
        if (!q.length)
            return toolResult(@"query is required.", YES);
        NSDictionary *r = VMControlsExplain(q, intArg(a, @"limit", 10), &err);
        return r ? toolResult(pretty(r), NO) : toolResult(err, YES);
    }
    return nil; // 모르는 도구: 호출한 쪽에서 JSON-RPC 오류로 답한다
}

// ---- JSON-RPC ----

static void handle(NSDictionary *msg)
{
    NSString *method = [msg[@"method"] isKindOfClass:NSString.class] ? msg[@"method"] : nil;
    id reqId = msg[@"id"];
    if (!method)
        return; // 클라이언트의 응답: 이 서버는 요청을 보내지 않으므로 버린다
    if (!reqId)
        return; // 알림 (notifications/initialized, notifications/cancelled 등): 답하지 않는다
    NSDictionary *params = [msg[@"params"] isKindOfClass:NSDictionary.class] ? msg[@"params"] : @{};

    if ([method isEqualToString:@"initialize"]) {
        // 클라이언트가 아는 버전 중 우리도 아는 것이면 그대로, 아니면 우리 최신 버전을 제안한다
        NSString *asked = params[@"protocolVersion"];
        NSArray *known = @[kLatestProtocol, @"2025-03-26", @"2024-11-05"];
        NSString *version = [known containsObject:asked] ? asked : kLatestProtocol;
        reply(reqId, @{
            @"protocolVersion": version,
            @"capabilities": @{@"tools": @{@"listChanged": @NO}},
            @"serverInfo": @{@"name": @"virus-standalone", @"title": @"Virus Standalone", @"version": @VS_VERSION},
            @"instructions":
                @"Controls the Access Virus TI/TI2/Snow hardware synth on this Mac and searches the Access Virus "
                @"manuals. virus_* tools talk to the Virus Standalone app, or, when the app is not running, to the "
                @"TI Revive plug-in open in a DAW such as Logic (virus_status says which: host \"plugin\"); in a DAW "
                @"only status, parameters and notes work here, the DAW's own tools handle tracks, regions and "
                @"playback, and a parameter set here reaches the DAW like a knob move. manuals_* and "
                @"controls_explain work without it. Manuals are English: translate questions to English synth terms "
                @"before manuals_search. controls_explain returns Korean explanations of on-screen controls. Snow "
                @"parts 1-4 = MIDI channels 1-4. Change parameters sparingly (the app rate-limits them); there is "
                @"deliberately no way to store patches to the synth or send SysEx.",
        });
        return;
    }
    if ([method isEqualToString:@"ping"]) {
        reply(reqId, @{});
        return;
    }
    if ([method isEqualToString:@"tools/list"]) {
        reply(reqId, @{@"tools": toolList()});
        return;
    }
    if ([method isEqualToString:@"tools/call"]) {
        NSString *name = [params[@"name"] isKindOfClass:NSString.class] ? params[@"name"] : nil;
        NSDictionary *args = [params[@"arguments"] isKindOfClass:NSDictionary.class] ? params[@"arguments"] : @{};
        if (!name) {
            replyError(reqId, -32602, @"tools/call needs params.name");
            return;
        }
        NSDictionary *r = callTool(name, args);
        if (!r) {
            replyError(reqId, -32602, [NSString stringWithFormat:@"Unknown tool: %@", name]);
            return;
        }
        reply(reqId, r);
        return;
    }
    // 도구만 제공한다: resources/prompts 목록은 빈 것으로 답해 두면 묻는 클라이언트가 오류를 띄우지 않는다
    if ([method isEqualToString:@"resources/list"]) {
        reply(reqId, @{@"resources": @[]});
        return;
    }
    if ([method isEqualToString:@"prompts/list"]) {
        reply(reqId, @{@"prompts": @[]});
        return;
    }
    replyError(reqId, -32601, [NSString stringWithFormat:@"Method not found: %@", method]);
}

int main(int, char **)
{
    signal(SIGPIPE, SIG_IGN); // 앱 소켓이나 stdout이 닫혀도 죽지 않고 오류로 처리한다
    VMLog(@"started (version %s)", VS_VERSION);
    char *line = nullptr;
    size_t cap = 0;
    ssize_t n;
    while ((n = getline(&line, &cap, stdin)) >= 0) {
        @autoreleasepool {
            while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r'))
                n--;
            if (n == 0)
                continue;
            NSData *d = [NSData dataWithBytesNoCopy:line length:(NSUInteger)n freeWhenDone:NO];
            NSError *err = nil;
            id msg = [NSJSONSerialization JSONObjectWithData:d options:0 error:&err];
            if (!msg) {
                replyError(nil, -32700, @"Parse error");
                continue;
            }
            if (![msg isKindOfClass:NSDictionary.class]) {
                replyError(nil, -32600, @"Invalid request (batches are not supported)");
                continue;
            }
            handle(msg);
        }
    }
    free(line);
    VMLog(@"stdin closed, exiting");
    return 0;
}
