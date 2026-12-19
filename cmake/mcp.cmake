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
