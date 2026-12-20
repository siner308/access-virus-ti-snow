# Virus Standalone: Access Virus TI / TI2 / Snow를 DAW 없이 쓰는 macOS 독립 실행 앱.
# 플러그인 코어(UI, 장비 모델)와 USB broker는 TI Revive(external/ti-revive, MIT)를 그대로 쓰고,
# 이 레포는 그것을 띄우는 호스트(창, CoreAudio 출력, CoreMIDI 입력, Access 파일 준비)만 담당한다.
cmake_minimum_required(VERSION 3.25)
# OBJC/OBJCXX를 최상위에서 켠다: CMake 4.x + Ninja에서 VST3 SDK가 하위 디렉터리에서 늦게 켜면
# CMAKE_OBJCXX_COMPILE_OBJECT가 비어 빌드가 깨진다
project(virus-standalone VERSION 0.1.0 LANGUAGES C CXX OBJC OBJCXX)

if(NOT APPLE)
    message(FATAL_ERROR "Virus Standalone은 macOS 전용입니다")
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()
if(NOT CMAKE_OSX_DEPLOYMENT_TARGET)
    set(CMAKE_OSX_DEPLOYMENT_TARGET 14.4 CACHE STRING "" FORCE) # TI Revive 릴리스와 같은 최소 버전
endif()

# ---- TI Revive (플러그인 VST3 + vticore) ----
# Audio Unit: 앱에는 필요 없고, Logic·GarageBand에서 쓸 때만 scripts/install-au.sh가 켠다
option(VS_BUILD_AU "TI Revive Audio Unit도 빌드 (Logic, GarageBand)" OFF)
set(VTI_NATIVE_AU ${VS_BUILD_AU} CACHE BOOL "" FORCE)
set(SMTG_BUILD_UNIVERSAL_BINARY OFF CACHE BOOL "" FORCE) # CMAKE_OSX_ARCHITECTURES를 따르게
add_subdirectory(external/ti-revive/native tirevive EXCLUDE_FROM_ALL)
get_target_property(VS_VST3_PACKAGE VirusTINative SMTG_PLUGIN_PACKAGE_PATH)
if(NOT TARGET sdk_hosting)
    smtg_create_public_sdk_hosting_target()
endif()

# ---- USB broker (libusb 정적 링크) ----
include(cmake/broker.cmake)
include(cmake/mcp.cmake)

# ---- 앱 ----
set(VS_APP_NAME "Virus Standalone")
# 앱 아이콘(.icns): 개인용 빌드에서만 쓴다. 레포에는 아이콘이 없다 (scripts/build.sh가 local/AppIcon.icns를 넘긴다)
set(VS_APP_ICON "" CACHE FILEPATH "app icon (.icns), empty = none")
set(VS_ICON_PLIST "")
if(VS_APP_ICON)
    configure_file("${VS_APP_ICON}" ${CMAKE_CURRENT_BINARY_DIR}/AppIcon.icns COPYONLY)
    set(VS_ICON_PLIST "<key>CFBundleIconFile</key>\n    <string>AppIcon</string>")
endif()
configure_file(app/Info.plist.in ${CMAKE_CURRENT_BINARY_DIR}/Info.plist @ONLY)
set(VS_VST3SDK ${CMAKE_CURRENT_SOURCE_DIR}/external/ti-revive/native/external/vst3sdk)
set(_h ${VS_VST3SDK}/public.sdk/source)
add_executable(VirusStandalone MACOSX_BUNDLE
    app/main.mm
    app/host.cpp
    app/audio_output.mm
    app/midi_input.mm
    app/access_setup.mm
    app/sequencer_view.mm
    app/automation_view.mm
    app/control_server.mm
    app/keyboard_view.mm app/lang.mm app/skin_patch.mm
    ${_h}/vst/hosting/module_mac.mm # Module::create의 macOS 구현 (sdk_hosting에는 없다)
    ${_h}/common/memorystream.cpp) # eventlist / parameterchanges / processdata는 sdk_hosting에 들어 있다
target_include_directories(VirusStandalone PRIVATE app ${VS_VST3SDK})
target_compile_options(VirusStandalone PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc> -Wall)
# vticore: TI Revive의 설정 파일(환영 페이지 끄기 등)을 앱에서 읽고 쓰는 데만 쓴다
target_link_libraries(VirusStandalone PRIVATE sdk_hosting vticore
    "-framework Cocoa" "-framework CoreAudio" "-framework AudioToolbox" "-framework CoreMIDI"
    "-framework AVFoundation" "-framework UniformTypeIdentifiers" "-framework CoreText" "-framework ImageIO")
set_target_properties(VirusStandalone PROPERTIES
    OUTPUT_NAME "${VS_APP_NAME}"
    MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_BINARY_DIR}/Info.plist)
add_dependencies(VirusStandalone VirusTINative vs_broker vs_mcp vs_au_mcp)
# 마이크 권한 문구의 언어별 번역 (macOS 시스템 언어를 따른다)
foreach(_lang en ko)
    target_sources(VirusStandalone PRIVATE app/${_lang}.lproj/InfoPlist.strings)
    set_source_files_properties(app/${_lang}.lproj/InfoPlist.strings PROPERTIES
        MACOSX_PACKAGE_LOCATION Resources/${_lang}.lproj)
endforeach()
# 원본 스킨 한글 패치의 표 (app/skin_patch.mm이 읽는다)
target_sources(VirusStandalone PRIVATE app/skin/labels-ko.tsv)
set_source_files_properties(app/skin/labels-ko.tsv PROPERTIES MACOSX_PACKAGE_LOCATION Resources/skin)
# 컨트롤 설명(한국어): TI Revive가 VTI_HELP_TEXT로 읽는다 (도움말 모드, 큰 화면의 안내판)
target_sources(VirusStandalone PRIVATE app/help/help-ko.tsv)
set_source_files_properties(app/help/help-ko.tsv PROPERTIES MACOSX_PACKAGE_LOCATION Resources/help)
if(VS_APP_ICON)
    target_sources(VirusStandalone PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/AppIcon.icns)
    set_source_files_properties(${CMAKE_CURRENT_BINARY_DIR}/AppIcon.icns PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
    set_property(TARGET VirusStandalone APPEND PROPERTY LINK_DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/AppIcon.icns)
endif()
# Info.plist나 번역 파일만 바뀌어도 다시 링크해 POST_BUILD 서명이 다시 돌게 한다 (아니면 서명이 깨져 실행이 안 된다)
set_property(TARGET VirusStandalone APPEND PROPERTY LINK_DEPENDS
    ${CMAKE_CURRENT_BINARY_DIR}/Info.plist
    ${CMAKE_CURRENT_SOURCE_DIR}/app/en.lproj/InfoPlist.strings
    ${CMAKE_CURRENT_SOURCE_DIR}/app/ko.lproj/InfoPlist.strings
    ${CMAKE_CURRENT_SOURCE_DIR}/app/skin/labels-ko.tsv
    ${CMAKE_CURRENT_SOURCE_DIR}/app/help/help-ko.tsv
    # 헬퍼만 바뀌어도 다시 링크해 번들 안의 사본을 바꾼다 (POST_BUILD는 앱이 링크될 때만 돈다)
    ${VS_BROKER}
    $<TARGET_FILE:vs_mcp>
    $<TARGET_FILE:vs_au_mcp>)

# 플러그인과 broker를 앱 번들 안에 넣고 서명한다. VS_CODESIGN_IDENTITY가 "-"면 ad-hoc 서명:
# ad-hoc은 빌드마다 서명이 바뀌어 macOS가 마이크 권한을 매번 다시 묻는다 (scripts/build.sh가 개발 인증서를 찾아 넘긴다)
set(VS_CODESIGN_IDENTITY "-" CACHE STRING "codesign identity (- = ad-hoc)")
set(_app "$<TARGET_BUNDLE_DIR:VirusStandalone>")
set(_tirevive "${CMAKE_CURRENT_SOURCE_DIR}/external/ti-revive")
add_custom_command(TARGET VirusStandalone POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${_app}/Contents/PlugIns" "${_app}/Contents/Helpers"
    COMMAND ${CMAKE_COMMAND} -E rm -rf "${_app}/Contents/PlugIns/TI Revive.vst3"
    COMMAND ${CMAKE_COMMAND} -E copy_directory "${VS_VST3_PACKAGE}" "${_app}/Contents/PlugIns/TI Revive.vst3"
    COMMAND ${CMAKE_COMMAND} -E copy "${VS_BROKER}" "${_app}/Contents/Helpers/tirevive-broker"
    COMMAND ${CMAKE_COMMAND} -E copy "${VS_MCP}" "${_app}/Contents/Helpers/virus-mcp"
    COMMAND ${CMAKE_COMMAND} -E copy "${VS_AU_MCP}" "${_app}/Contents/Helpers/au-mcp"
    # 함께 배포하는 것들의 라이선스 (Resources/Licenses)
    COMMAND ${CMAKE_COMMAND} -E make_directory "${_app}/Contents/Resources/Licenses"
    COMMAND ${CMAKE_COMMAND} -E copy "${CMAKE_CURRENT_SOURCE_DIR}/app/THIRD-PARTY-NOTICES.txt" "${_app}/Contents/Resources/Licenses/THIRD-PARTY-NOTICES.txt"
    COMMAND ${CMAKE_COMMAND} -E copy "${CMAKE_CURRENT_SOURCE_DIR}/LICENSE" "${_app}/Contents/Resources/Licenses/Virus-Standalone-LICENSE.txt"
    COMMAND ${CMAKE_COMMAND} -E copy "${_tirevive}/LICENSE" "${_app}/Contents/Resources/Licenses/TI-Revive-LICENSE.txt"
    COMMAND ${CMAKE_COMMAND} -E copy "${_tirevive}/native/external/vst3sdk/LICENSE.txt" "${_app}/Contents/Resources/Licenses/VST3-SDK-LICENSE.txt"
    COMMAND ${CMAKE_COMMAND} -E copy "${_tirevive}/native/external/vst3sdk/vstgui4/LICENSE" "${_app}/Contents/Resources/Licenses/VSTGUI-LICENSE.txt"
    COMMAND codesign --force --sign ${VS_CODESIGN_IDENTITY} "${_app}/Contents/Helpers/tirevive-broker"
    COMMAND codesign --force --sign ${VS_CODESIGN_IDENTITY} "${_app}/Contents/Helpers/virus-mcp"
    COMMAND codesign --force --sign ${VS_CODESIGN_IDENTITY} "${_app}/Contents/Helpers/au-mcp"
    COMMAND codesign --force --deep --sign ${VS_CODESIGN_IDENTITY} "${_app}/Contents/PlugIns/TI Revive.vst3"
    COMMAND codesign --force --sign ${VS_CODESIGN_IDENTITY} "${_app}"
    VERBATIM)
