# virus-mcp: Claude Code / Codex에서 앱을 다루고 Access 매뉴얼을 찾는 MCP 서버 (stdio).
# 앱 번들의 Contents/Helpers/virus-mcp로 들어간다. Foundation과 PDFKit만 쓴다.
add_executable(vs_mcp
    app/mcp/virus_mcp.mm
    app/mcp/app_link.mm
    app/mcp/manuals.mm
    app/mcp/controls.mm)
target_include_directories(vs_mcp PRIVATE app/mcp)
target_compile_options(vs_mcp PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc> -Wall)
target_compile_definitions(vs_mcp PRIVATE VS_VERSION="${PROJECT_VERSION}")
target_link_libraries(vs_mcp PRIVATE "-framework Foundation" "-framework PDFKit")
set_target_properties(vs_mcp PROPERTIES OUTPUT_NAME virus-mcp)
set(VS_MCP $<TARGET_FILE:vs_mcp>)

# au-mcp: 이 Mac의 Audio Unit(Sylenth1, Drumazon, Apple 이펙트 등)을 창 없이 띄워 파라미터를 바꾸고
# 노트를 WAV로 렌더하고 .aupreset을 저장하는 MCP 서버. Intel 전용 플러그인을 위한 작업 프로세스를
# arch -x86_64로 같은 실행 파일에서 띄우므로 항상 arm64+x86_64로 빌드한다.
add_executable(vs_au_mcp app/au-mcp/au_mcp.mm)
target_compile_options(vs_au_mcp PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc> -Wall)
target_compile_definitions(vs_au_mcp PRIVATE VS_VERSION="${PROJECT_VERSION}")
target_link_libraries(vs_au_mcp PRIVATE "-framework Foundation" "-framework AppKit" "-framework AudioToolbox" "-framework CoreAudio")
set_target_properties(vs_au_mcp PROPERTIES OUTPUT_NAME au-mcp OSX_ARCHITECTURES "arm64;x86_64")
set(VS_AU_MCP $<TARGET_FILE:vs_au_mcp>)
