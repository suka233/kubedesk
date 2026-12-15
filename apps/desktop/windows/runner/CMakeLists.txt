cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

set(RUNNER_SOURCES
  "app_file_drop.cpp"
  "accessibility_gate.cpp"
  "accessibility_gate.h"
  "desktop_integration.cpp"
  "desktop_shortcuts.cpp"
  "desktop_toast.cpp"
  "flutter_window.cpp"
  "main.cpp"
  "pointer_lock.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "window_manager.cpp"
  "windows_install.cpp"
)

function(configure_runner TARGET_NAME INSTANCE_NAME)
  apply_standard_settings(${TARGET_NAME})
  # Current C++/WinRT SDK headers require coroutine support.
  target_compile_features(${TARGET_NAME} PRIVATE cxx_std_20)
  target_compile_definitions(${TARGET_NAME} PRIVATE
    "FLUTTER_VERSION=\"${FLUTTER_VERSION}\""
    "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}"
    "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}"
    "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}"
    "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}"
    "KD_PRODUCT_NAME=\"${KD_PRODUCT_NAME}\""
    "KD_COMPANY_NAME=\"${KD_COMPANY_NAME}\""
    "KD_BINARY_NAME=\"${INSTANCE_NAME}\""
    "KD_APPLICATION_ID=\"${KD_APPLICATION_ID}\""
    "NOMINMAX"
  )
  target_link_libraries(${TARGET_NAME} PRIVATE
    flutter flutter_wrapper_app flutter_wrapper_plugin
    "comctl32.lib" "dwmapi.lib" "imm32.lib"
    "advapi32.lib" "ole32.lib" "shell32.lib" "version.lib"
    "bcrypt.lib" "gdiplus.lib" "propsys.lib" "runtimeobject.lib" "shlwapi.lib" "uuid.lib"
  )
  target_include_directories(${TARGET_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
  add_dependencies(${TARGET_NAME} flutter_assemble)
endfunction()

# Keep BINARY_NAME in the top-level CMakeLists.txt in sync with flutter run.
add_executable(${BINARY_NAME} WIN32
  ${RUNNER_SOURCES}
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)
configure_runner(${BINARY_NAME} "${KD_BINARY_NAME}")

# The test provides its own plugin registrant and runs next to the application
# to use its Flutter engine and assets.
add_executable(window_shutdown_test EXCLUDE_FROM_ALL
  ${RUNNER_SOURCES}
  "tests/window_shutdown_test.cpp"
)
set_target_properties(window_shutdown_test PROPERTIES WIN32_EXECUTABLE FALSE)
configure_runner(window_shutdown_test "window_shutdown_test")

add_executable(remote_app_activation_test EXCLUDE_FROM_ALL
  ${RUNNER_SOURCES}
  "tests/remote_app_activation_test.cpp"
)
configure_runner(remote_app_activation_test "remote_app_activation_test")

add_executable(app_file_drop_test EXCLUDE_FROM_ALL
  "tests/app_file_drop_test.cpp"
  "utils.cpp"
)
configure_runner(app_file_drop_test "app_file_drop_test")
