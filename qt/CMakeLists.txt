# OBSBOT Tiny 3 Command Center — Qt 6 / QML build.
#
# Repo-local SDK: links the vendored libdev.so (by default the January 2026 drop
# in ../sdk/old/libdev_v2.1.0_8, the SDK the releases ship) with an rpath
# pointing at that directory. No global SDK install, no sudo. The launcher
# script also exports LD_LIBRARY_PATH as a belt-and-braces fallback.
cmake_minimum_required(VERSION 3.21)

project(obsbot4linux VERSION 0.3.3 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_INCLUDE_CURRENT_DIR ON)

# ---- Vendored OBSBOT SDK (repo-local) --------------------------------------
# Default: the January 2026 build the releases ship, kept in sdk/old/ because
# sdk/libdev_v2.1.0_8/ now holds OBSBOT's May re-release. Another drop is used
# only when chosen with -DSDK_ROOT=… (cmake/ObsbotSdk.cmake explains and checks).
set(OBSBOT_SDK_DEFAULT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../sdk/old/libdev_v2.1.0_8")
set(OBSBOT_SDK_PIN_FILE "${CMAKE_CURRENT_SOURCE_DIR}/packaging/build-appimage.sh")
include(cmake/ObsbotSdk.cmake)

# ---- Qt 6 ------------------------------------------------------------------
# Minimum 6.4, not 6.5: Ubuntu 24.04 LTS (the current LTS) ships Qt 6.4.2, and the
# only two 6.5+ APIs used are version-guarded in src/ (see main.cpp, PreviewEngine.cpp).
find_package(Qt6 6.4 REQUIRED COMPONENTS Core Quick Gui Qml QuickControls2 Multimedia)
qt_standard_project_setup(REQUIRES 6.4)

# QML sources live in the qml/ subdirectory. Opt into the modern qmldir handling
# when the running Qt knows this policy (6.8+); silences QTP0004 and keeps type
# resolution deterministic across Qt 6.8→6.10+. Guarded so 6.5–6.7 still build.
if(QT_KNOWN_POLICY_QTP0004)
    qt_policy(SET QTP0004 NEW)
endif()

qt_add_executable(obsbot4linux
    src/main.cpp
    src/CameraController.cpp
    src/CameraWorker.cpp
    src/PreviewEngine.cpp
    src/Settings.cpp
)

# Theme.qml is a singleton (pragma Singleton).
set_source_files_properties(qml/Theme.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

qt_add_qml_module(obsbot4linux
    URI Obsbot
    VERSION 1.0
    QML_FILES
        qml/Main.qml
        qml/Theme.qml
        qml/GlassPanel.qml
        qml/ActionButton.qml
        qml/ToggleChip.qml
        qml/Segmented.qml
        qml/Stepper.qml
        qml/StatusPill.qml
        qml/NavRail.qml
        qml/RingGlyph.qml
        qml/PtzPad.qml
        qml/Viewfinder.qml
        qml/LogView.qml
        qml/KeyValue.qml
        qml/SectionLabel.qml
        qml/ControlPage.qml
        qml/ImagePage.qml
        qml/TrackingPage.qml
        qml/PresetsPage.qml
        qml/SettingsPage.qml
        qml/LogPage.qml
)

target_include_directories(obsbot4linux PRIVATE ${SDK_INC})
target_compile_options(obsbot4linux PRIVATE -Wall -Wextra)
target_compile_definitions(obsbot4linux PRIVATE APP_VERSION="${PROJECT_VERSION}")

target_link_libraries(obsbot4linux PRIVATE
    Qt6::Quick
    Qt6::QuickControls2
    Qt6::Gui
    Qt6::Qml
    Qt6::Multimedia
    "${SDK_LIB}/libdev.so"
    pthread
)

# Repo-local runtime linking: find the SDK's SONAME (libdev.so.1.0.3 for the
# January build) in the vendored dir.
set_target_properties(obsbot4linux PROPERTIES
    BUILD_WITH_INSTALL_RPATH FALSE
    BUILD_RPATH   "${SDK_LIB}"
    INSTALL_RPATH "${SDK_LIB}"
)

# ---- Install rules (used to assemble the AppImage AppDir) ------------------
include(GNUInstallDirs)
install(TARGETS obsbot4linux
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES packaging/obsbot4linux.desktop
    DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES packaging/icons/obsbot4linux-256.png
    DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/256x256/apps
    RENAME obsbot4linux.png)
install(FILES packaging/icons/obsbot4linux-128.png
    DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/128x128/apps
    RENAME obsbot4linux.png)
install(FILES packaging/icons/obsbot4linux.svg
    DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps)

# ---- Hardware-free tests (no SDK, no camera) -------------------------------
option(BUILD_TESTS "Build hardware-free tests" ON)
if(BUILD_TESTS)
    enable_testing()
    add_executable(settings_roundtrip_test tests/settings_roundtrip_test.cpp src/Settings.cpp)
    target_link_libraries(settings_roundtrip_test PRIVATE Qt6::Core)
    add_test(NAME settings_roundtrip COMMAND settings_roundtrip_test)

    # AppImage packaging scripts (issue #15): glibc ceiling check + AppRun pre-check.
    find_program(BASH_PROGRAM bash REQUIRED)
    add_test(NAME appimage_glibc_ceiling
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/packaging/tests/test-glibc-ceiling.sh)
    add_test(NAME appimage_apprun_preflight
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/packaging/tests/test-apprun.sh)
    add_test(NAME appimage_appdir_lib
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/packaging/tests/test-appdir-lib.sh)
    add_test(NAME sdk_select
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/tests/test-sdk-select.sh ${CMAKE_COMMAND})
    add_test(NAME sdk_pin_refs
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/packaging/tests/test-sdk-pin-refs.sh)
    set_tests_properties(sdk_pin_refs PROPERTIES TIMEOUT 60 SKIP_RETURN_CODE 77)
    add_test(NAME sdk_pin_refs_cases
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/packaging/tests/test-sdk-pin-refs-cases.sh)
    set_tests_properties(sdk_pin_refs_cases PROPERTIES TIMEOUT 60 SKIP_RETURN_CODE 77)
    add_test(NAME appimage_sdk_refusal
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/packaging/tests/test-build-sdk-refusal.sh)
    set_tests_properties(appimage_sdk_refusal PROPERTIES TIMEOUT 60 SKIP_RETURN_CODE 77)
    add_test(NAME appimage_floor_parse
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/packaging/tests/test-floor-check.sh --unit)
    set_tests_properties(appimage_glibc_ceiling appimage_apprun_preflight appimage_appdir_lib
                         appimage_floor_parse sdk_select PROPERTIES TIMEOUT 60)
    # The loader check itself, against Ubuntu 24.04 (packaging/floor/README.md):
    # OBSBOT_FLOOR_ROOT unset → SKIPPED; set but not a directory, or bwrap/X11/GLib
    # development files missing → FAILED.
    add_test(NAME appimage_floor_loader
             COMMAND ${BASH_PROGRAM} ${CMAKE_CURRENT_SOURCE_DIR}/packaging/tests/test-floor-check.sh --floor)
    set_tests_properties(appimage_floor_loader PROPERTIES TIMEOUT 600 SKIP_RETURN_CODE 77)
endif()
