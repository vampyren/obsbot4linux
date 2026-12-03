# Selects the OBSBOT SDK drop for builds from source. Sets SDK_ROOT (cached),
# SDK_INC and SDK_LIB.
#
# Inputs:
#   OBSBOT_SDK_DEFAULT_ROOT  the January 2026 drop, the SDK the releases ship
#   OBSBOT_SDK_PIN_FILE      the script holding APPROVED_SDK_SONAME and
#                            APPROVED_SDK_SHA256 (qt/packaging/build-appimage.sh:
#                            the one place they are written down)
#
# The pinned file is the one the program loads at run time (its SONAME, e.g.
# libdev.so.1.0.3); libdev.so, which the build links, must have the same bytes.
#
# The default is the January build. Another drop (for instance OBSBOT's May
# 2026 re-release in sdk/libdev_v2.1.0_8/) is used only when chosen explicitly
# with -DSDK_ROOT=..., and the configure output then says it is not the
# release SDK. See docs/dev/SDK_REDROP_2026-05.md §9 for the decision.
#
# The check runs when the build folder is configured (and again when the pin
# file or the SDK files get a newer date). It does not notice SDK files
# replaced in place with older dates: after replacing SDK files, use a fresh
# build folder (docs/INSTALL.md, section 1).

set(_obsbot_sdk_help "OBSBOT SDK root (contains include/ and linux/x86_64-release/). Default: the January 2026 drop the releases ship")
# A relative -DSDK_ROOT is read against this source folder (qt/), whatever its
# type. (Left to set(CACHE PATH), an untyped one would be read against the
# folder cmake was started from, a typed one against qt/.)
if(DEFINED CACHE{SDK_ROOT} AND "$CACHE{SDK_ROOT}" STREQUAL "")
    # -DSDK_ROOT= (empty) means the default.
    set(SDK_ROOT "${OBSBOT_SDK_DEFAULT_ROOT}" CACHE PATH "${_obsbot_sdk_help}" FORCE)
elseif(DEFINED CACHE{SDK_ROOT} AND NOT IS_ABSOLUTE "$CACHE{SDK_ROOT}")
    get_filename_component(_obsbot_given "$CACHE{SDK_ROOT}" ABSOLUTE BASE_DIR "${CMAKE_CURRENT_SOURCE_DIR}")
    set(SDK_ROOT "${_obsbot_given}" CACHE PATH "${_obsbot_sdk_help}" FORCE)
endif()
set(SDK_ROOT "${OBSBOT_SDK_DEFAULT_ROOT}" CACHE PATH "${_obsbot_sdk_help}")
# One absolute path for CMake and the launcher alike (a relative value would
# otherwise be read against qt/ here and against the repo root there).
get_filename_component(_obsbot_root "${SDK_ROOT}" ABSOLUTE)
get_filename_component(_obsbot_default "${OBSBOT_SDK_DEFAULT_ROOT}" ABSOLUTE)
if(NOT SDK_ROOT STREQUAL _obsbot_root)
    set(SDK_ROOT "${_obsbot_root}" CACHE PATH "${_obsbot_sdk_help}" FORCE)
endif()
set(SDK_INC "${SDK_ROOT}/include")
set(SDK_LIB "${SDK_ROOT}/linux/x86_64-release")

file(STRINGS "${OBSBOT_SDK_PIN_FILE}" _obsbot_pin REGEX "^APPROVED_SDK_SHA256=[0-9a-f]+$")
string(REGEX REPLACE "^APPROVED_SDK_SHA256=" "" _obsbot_pin "${_obsbot_pin}")
file(STRINGS "${OBSBOT_SDK_PIN_FILE}" _obsbot_soname REGEX "^APPROVED_SDK_SONAME=libdev[.]so[.0-9]+$")
string(REGEX REPLACE "^APPROVED_SDK_SONAME=" "" _obsbot_soname "${_obsbot_soname}")
if(NOT _obsbot_soname MATCHES "^libdev[.]so[.0-9]+$")
    message(FATAL_ERROR "Cannot read the approved SDK file name (APPROVED_SDK_SONAME=libdev.so...) from ${OBSBOT_SDK_PIN_FILE}.")
endif()
string(LENGTH "${_obsbot_pin}" _obsbot_pin_len)
if(NOT _obsbot_pin MATCHES "^[0-9a-f]+$" OR NOT _obsbot_pin_len EQUAL 64)
    message(FATAL_ERROR "Cannot read the approved SDK checksum (APPROVED_SDK_SHA256=<64 hex digits>) from ${OBSBOT_SDK_PIN_FILE}.")
endif()

if(NOT EXISTS "${SDK_LIB}/libdev.so")
    if(_obsbot_root STREQUAL _obsbot_default)
        message(FATAL_ERROR
            "The January 2026 OBSBOT SDK (the one the releases ship) was not found.\n"
            "  Expected: ${_obsbot_default}/linux/x86_64-release/libdev.so\n"
            "Place that drop there (docs/INSTALL.md, section 1). To build deliberately against\n"
            "another drop, such as OBSBOT's May 2026 re-release, select it explicitly:\n"
            "  cmake -S qt -B qt/build -DSDK_ROOT=/absolute/path/to/libdev_v2.1.0_8")
    endif()
    message(FATAL_ERROR "libdev.so not found at ${SDK_LIB} (SDK_ROOT=${SDK_ROOT}).")
endif()

# Re-run this check when the pin file or the SDK files get a newer date.
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    "${OBSBOT_SDK_PIN_FILE}" "${SDK_LIB}/libdev.so")
file(SHA256 "${SDK_LIB}/libdev.so" _obsbot_sha)
set(_obsbot_loaded_sha "(missing)")
if(EXISTS "${SDK_LIB}/${_obsbot_soname}")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${SDK_LIB}/${_obsbot_soname}")
    file(SHA256 "${SDK_LIB}/${_obsbot_soname}" _obsbot_loaded_sha)
endif()
if(_obsbot_loaded_sha STREQUAL _obsbot_pin AND _obsbot_sha STREQUAL _obsbot_pin)
    message(STATUS "OBSBOT SDK: the January 2026 build the releases ship (${_obsbot_root})")
elseif(_obsbot_root STREQUAL _obsbot_default)
    message(FATAL_ERROR
        "${_obsbot_default}/linux/x86_64-release does not hold the January 2026 build.\n"
        "  expected ${_obsbot_soname} and libdev.so with sha256 ${_obsbot_pin}\n"
        "  found    libdev.so sha256 ${_obsbot_sha}, ${_obsbot_soname} sha256 ${_obsbot_loaded_sha}\n"
        "This location must hold the January drop. To build against another drop, pass\n"
        "-DSDK_ROOT=/absolute/path/to/it explicitly.")
else()
    message(WARNING
        "OBSBOT SDK at ${_obsbot_root} is not the January 2026 build the releases ship "
        "(libdev.so sha256 ${_obsbot_sha}, ${_obsbot_soname} sha256 ${_obsbot_loaded_sha}). "
        "That is fine for a deliberate developer build. "
        "If you did not choose it, reconfigure with -DSDK_ROOT=${_obsbot_default} or delete "
        "the build folder.")
endif()
