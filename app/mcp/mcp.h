// mcp.h - virus-mcp 헬퍼(Claude Code / Codex용 MCP 서버)의 모듈 사이 인터페이스
// 앱 제어(app_link), 매뉴얼 검색(manuals), 컨트롤 설명(controls)은 서로 모르고 virus_mcp.mm만 이것들을 부른다
#pragma once
#import <Foundation/Foundation.h>

// 앱과 같은 자리: ~/Library/Application Support/Virus Standalone
NSString *VMSupportDir(void);
// stderr로만 로그를 쓴다 (stdout은 JSON-RPC 전용)
void VMLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);

// ---- app_link.mm: 실행 중인 앱의 control.sock에 명령 하나를 보내고 응답을 받는다 ----
// 성공이면 응답의 result(사전), 실패면 nil과 *error (앱이 꺼져 있음, 시간 초과, 앱이 거절한 이유)
NSDictionary *VMAppCommand(NSString *cmd, NSDictionary *args, NSString **error);

// ---- manuals.mm: Manuals/pdf의 Access 매뉴얼 (PDFKit으로 글자를 꺼내 Manuals/cache에 JSON으로 둔다) ----
NSArray<NSDictionary *> *VMManualsList(NSString **error);
NSDictionary *VMManualsSearch(NSString *query, NSInteger limit, NSString **error);
NSString *VMManualsReadPage(NSString *manual, NSInteger page, NSInteger count, NSString **error);

// ---- controls.mm: 앱에 들어 있는 한국어 컨트롤 설명표(help-ko.tsv) 검색 ----
NSDictionary *VMControlsExplain(NSString *query, NSInteger limit, NSString **error);
