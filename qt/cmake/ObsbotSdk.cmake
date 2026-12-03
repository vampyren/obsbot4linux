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
# A build folder stays with the SDK library bytes it was first configured with:
# - obsbot_sdk_guard(<target>) makes every build of <target> first re-hash
#   libdev.so, the run-time file and the pin (this file run with cmake -P) and
#   stop if any differs from what the configure checked;
# - a later configure of the same folder with the same SDK_ROOT stops if the
#   library bytes differ from the ones it first recorded.
# File dates play no part, so a drop copied over another with its original
# dates is caught at the next build or configure. The way back is a clean build
# (delete the build folder), so no object compiled against the old drop's
# headers survives. Choosing another SDK_ROOT is fine: the include path
# changes, so everything is recompiled anyway.
# Not covered: the headers alone replaced in place with older dates than the
# objects (the libraries unchanged); the compiler's own date-based tracking
# handles every ordinary header change.

if(CMAKE_SCRIPT_MODE_FILE)
    # Build-time guard: inputs are passed with -D by obsbot_sdk_guard().
    file(STRINGS "${OBSBOT_SDK_PIN_FILE}" _pin REGEX "^APPROVED_SDK_SHA256=[0-9a-f]+$")
    string(REGEX REPLACE "^APPROVED_SDK_SHA256=" "" _pin "${_pin}")
    set(_sha "(missing)")
    if(EXISTS "${OBSBOT_SDK_GUARD_LIB}/libdev.so")
        file(SHA256 "${OBSBOT_SDK_GUARD_LIB}/libdev.so" _sha)
    endif()
    set(_loaded "(missing)")
    if(EXISTS "${OBSBOT_SDK_GUARD_LIB}/${OBSBOT_SDK_GUARD_SONAME}")
        file(SHA256 "${OBSBOT_SDK_GUARD_LIB}/${OBSBOT_SDK_GUARD_SONAME}" _loaded)
    endif()
    if(NOT _pin STREQUAL OBSBOT_SDK_GUARD_PIN OR NOT _sha STREQUAL OBSBOT_SDK_GUARD_SHA
       OR NOT _loaded STREQUAL OBSBOT_SDK_GUARD_LOADED)
        message(FATAL_ERROR
            "The OBSBOT SDK in ${OBSBOT_SDK_GUARD_LIB}, or the approved checksum, changed since "
            "this build folder was configured, so the configure check no longer holds.\n"
            "  libdev.so sha256 ${OBSBOT_SDK_GUARD_SHA} -> ${_sha}\n"
            "  ${OBSBOT_SDK_GUARD_SONAME} sha256 ${OBSBOT_SDK_GUARD_LOADED} -> ${_loaded}\n"
            "  approved sha256 ${OBSBOT_SDK_GUARD_PIN} -> ${_pin}\n"
            "Delete the build folder and build again: a clean build checks the SDK now in place "
            "and compiles everything against it.")
    endif()
    return()
endif()
set(_obsbot_sdk_module "${CMAKE_CURRENT_LIST_FILE}")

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

# Re-run this check when the pin or the SDK's files change (a dependency on a
# file that does not exist yet re-runs it once the file appears).
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    "${OBSBOT_SDK_PIN_FILE}" "${SDK_LIB}/libdev.so" "${SDK_LIB}/${_obsbot_soname}")
file(SHA256 "${SDK_LIB}/libdev.so" _obsbot_sha)
set(_obsbot_loaded_sha "(missing)")
if(EXISTS "${SDK_LIB}/${_obsbot_soname}")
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

# The same SDK_ROOT must still hold the library bytes this folder was first
# configured with (see the top of this file).
set(_obsbot_seen "${_obsbot_root}|${_obsbot_sha}|${_obsbot_loaded_sha}")
if(DEFINED CACHE{OBSBOT_SDK_CONFIGURED})
    string(REPLACE "|" ";" _obsbot_before "$CACHE{OBSBOT_SDK_CONFIGURED}")
    list(GET _obsbot_before 0 _obsbot_before_root)
    if(_obsbot_before_root STREQUAL _obsbot_root AND NOT "$CACHE{OBSBOT_SDK_CONFIGURED}" STREQUAL _obsbot_seen)
        list(GET _obsbot_before 1 _obsbot_before_sha)
        list(GET _obsbot_before 2 _obsbot_before_loaded)
        message(FATAL_ERROR
            "The OBSBOT SDK in ${SDK_LIB} changed since this build folder was configured.\n"
            "  libdev.so sha256 ${_obsbot_before_sha} -> ${_obsbot_sha}\n"
            "  ${_obsbot_soname} sha256 ${_obsbot_before_loaded} -> ${_obsbot_loaded_sha}\n"
            "Delete the build folder and build again: a clean build checks the SDK now in place "
            "and compiles everything against it.")
    endif()
endif()
set(OBSBOT_SDK_CONFIGURED "${_obsbot_seen}" CACHE INTERNAL "SDK_ROOT and library checksums this folder was configured with")

# obsbot_sdk_guard(<target>): every build of <target> first confirms that the
# SDK files and the pin are still the ones this configure checked.
function(obsbot_sdk_guard target)
    add_custom_target(${target}_sdk_guard ALL
        COMMAND "${CMAKE_COMMAND}"
            "-DOBSBOT_SDK_PIN_FILE=${OBSBOT_SDK_PIN_FILE}"
            "-DOBSBOT_SDK_GUARD_LIB=${SDK_LIB}"
            "-DOBSBOT_SDK_GUARD_SONAME=${_obsbot_soname}"
            "-DOBSBOT_SDK_GUARD_PIN=${_obsbot_pin}"
            "-DOBSBOT_SDK_GUARD_SHA=${_obsbot_sha}"
            "-DOBSBOT_SDK_GUARD_LOADED=${_obsbot_loaded_sha}"
            -P "${_obsbot_sdk_module}"
        COMMENT "Checking the OBSBOT SDK is the one configured"
        VERBATIM)
    add_dependencies(${target} ${target}_sdk_guard)
endfunction()
