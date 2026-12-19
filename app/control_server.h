// control_server.h - 로컬 제어 소켓: 같은 Mac의 도구(virus-mcp → Claude Code, Codex)가 앱을 조작한다.
// ~/Library/Application Support/Virus Standalone/control.sock (Unix 도메인 소켓, 이 사용자만 읽고 쓰기)
// 한 줄에 JSON 하나: 요청 {"id":1,"cmd":"status",...} → 응답 {"id":1,"ok":true,"result":{...}} 또는 {"ok":false,"error":"..."}
// 요청은 메인 스레드에서 handler가 처리한다 (플러그인 컨트롤러와 화면은 메인 스레드에서만 만진다)
#pragma once
#import <Foundation/Foundation.h>

typedef NSDictionary * (^VSControlHandler)(NSDictionary *request, NSString **error);

@interface VSControlServer : NSObject
- (instancetype)initWithPath:(NSString *)path handler:(VSControlHandler)handler;
- (BOOL)start:(NSString **)error;
- (void)stop;
@end
