# TI Revive USB broker(tirevive-broker)를 libusb 정적 링크로 빌드한다.
# libusb 버전과 SHA-256은 TI Revive의 scripts/libusb.sh와 같은 값을 쓴다 (한 곳에서 고정).
include(ExternalProject)

set(_tr ${CMAKE_CURRENT_SOURCE_DIR}/external/ti-revive)
file(STRINGS ${_tr}/scripts/libusb.sh _ver REGEX "^LIBUSB_VER=")
file(STRINGS ${_tr}/scripts/libusb.sh _sha REGEX "^LIBUSB_SHA256=")
string(REPLACE "LIBUSB_VER=" "" VS_LIBUSB_VER "${_ver}")
string(REPLACE "LIBUSB_SHA256=" "" VS_LIBUSB_SHA256 "${_sha}")

if(CMAKE_OSX_ARCHITECTURES)
    list(GET CMAKE_OSX_ARCHITECTURES 0 _arch)
else()
    set(_arch ${CMAKE_HOST_SYSTEM_PROCESSOR})
endif()
if(_arch STREQUAL "arm64")
    set(_host aarch64-apple-darwin)
else()
    set(_host x86_64-apple-darwin)
endif()

set(VS_LIBUSB_PREFIX ${CMAKE_BINARY_DIR}/libusb)
ExternalProject_Add(vs_libusb
    URL https://github.com/libusb/libusb/releases/download/v${VS_LIBUSB_VER}/libusb-${VS_LIBUSB_VER}.tar.bz2
    URL_HASH SHA256=${VS_LIBUSB_SHA256}
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE
    PREFIX ${CMAKE_BINARY_DIR}/libusb-build
    INSTALL_DIR ${VS_LIBUSB_PREFIX}
    CONFIGURE_COMMAND <SOURCE_DIR>/configure -q --disable-shared --enable-static --prefix=<INSTALL_DIR> --host=${_host}
        "CFLAGS=-arch ${_arch} -O2 -mmacosx-version-min=${CMAKE_OSX_DEPLOYMENT_TARGET}"
    BUILD_COMMAND make -s -j4
    INSTALL_COMMAND make -s install
    BUILD_BYPRODUCTS ${VS_LIBUSB_PREFIX}/lib/libusb-1.0.a)

set(VS_BROKER_OUT ${CMAKE_BINARY_DIR}/broker)
set(VS_BROKER ${VS_BROKER_OUT}/mac/tirevive-broker)
file(GLOB _broker_src ${_tr}/src/broker/*.c ${_tr}/src/broker/*.h)
add_custom_command(OUTPUT ${VS_BROKER}
    COMMAND make -s -C ${_tr}/src/broker mac-static OUT=${VS_BROKER_OUT} LIBUSB_PREFIX=${VS_LIBUSB_PREFIX}
        "MAC_ARCH_FLAGS=-arch ${_arch} -mmacosx-version-min=${CMAKE_OSX_DEPLOYMENT_TARGET}"
        VERSION=${PROJECT_VERSION}-vs
    DEPENDS vs_libusb ${_broker_src}
    COMMENT "tirevive-broker (libusb ${VS_LIBUSB_VER} 정적 링크)"
    VERBATIM)
add_custom_target(vs_broker DEPENDS ${VS_BROKER})
