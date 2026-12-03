# Selects the OBSBOT SDK drop for builds from source. Sets SDK_ROOT (cached),
# SDK_INC and SDK_LIB.
#
# Inputs:
#   OBSBOT_SDK_DEFAULT_ROOT  the January 2026 drop, the SDK the releases ship
#   OBSBOT_SDK_PIN_FILE      the script holding APPROVED_SDK_SHA256
#                            (qt/packaging/build-appimage.sh: the one place the
#                            checksum is written down)
#
# The default is the January build. Another drop (for instance OBSBOT's May
# 2026 re-release in sdk/libdev_v2.1.0_8/) is used only when chosen explicitly
# with -DSDK_ROOT=..., and the configure output then says it is not the
# release SDK. See docs/dev/SDK_REDROP_2026-05.md §9 for the decision.

set(SDK_ROOT "${OBSBOT_SDK_DEFAULT_ROOT}" CACHE PATH
    "OBSBOT SDK root (contains include/ and linux/x86_64-release/). Default: the January 2026 drop the releases ship")
set(SDK_INC "${SDK_ROOT}/include")
set(SDK_LIB "${SDK_ROOT}/linux/x86_64-release")

file(STRINGS "${OBSBOT_SDK_PIN_FILE}" _obsbot_pin REGEX "^APPROVED_SDK_SHA256=[0-9a-f]+$")
string(REGEX REPLACE "^APPROVED_SDK_SHA256=" "" _obsbot_pin "${_obsbot_pin}")
string(LENGTH "${_obsbot_pin}" _obsbot_pin_len)
if(NOT _obsbot_pin MATCHES "^[0-9a-f]+$" OR NOT _obsbot_pin_len EQUAL 64)
    message(FATAL_ERROR "Cannot read the approved SDK checksum (APPROVED_SDK_SHA256=<64 hex digits>) from ${OBSBOT_SDK_PIN_FILE}.")
endif()

get_filename_component(_obsbot_root "${SDK_ROOT}" ABSOLUTE)
get_filename_component(_obsbot_default "${OBSBOT_SDK_DEFAULT_ROOT}" ABSOLUTE)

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

file(SHA256 "${SDK_LIB}/libdev.so" _obsbot_sha)
if(_obsbot_sha STREQUAL _obsbot_pin)
    message(STATUS "OBSBOT SDK: the January 2026 build the releases ship (${_obsbot_root})")
elseif(_obsbot_root STREQUAL _obsbot_default)
    message(FATAL_ERROR
        "${_obsbot_default}/linux/x86_64-release/libdev.so is not the January 2026 build.\n"
        "  expected sha256 ${_obsbot_pin}\n"
        "  found    sha256 ${_obsbot_sha}\n"
        "This location must hold the January drop. To build against another drop, pass\n"
        "-DSDK_ROOT=/absolute/path/to/it explicitly.")
else()
    message(WARNING
        "OBSBOT SDK at ${_obsbot_root} is not the January 2026 build the releases ship "
        "(sha256 ${_obsbot_sha}). That is fine for a deliberate developer build. If you did "
        "not choose it (a build folder configured before v0.3.2 remembers the old default, "
        "sdk/libdev_v2.1.0_8, which now holds OBSBOT's May 2026 re-release), reconfigure with "
        "-DSDK_ROOT=${_obsbot_default} or delete the build folder.")
endif()
