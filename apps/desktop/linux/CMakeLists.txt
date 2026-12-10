cmake_minimum_required(VERSION 3.16)
project(kubedesk_desktop LANGUAGES CXX)

set(BINARY_NAME "kubedesk-desktop")
include(brand.cmake)
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")
set(CMAKE_BUILD_RPATH_USE_ORIGIN TRUE)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS "Debug" "Profile" "Release")
endif()

function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

add_executable(${BINARY_NAME}
  runner/main.cc
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)
apply_standard_settings(${BINARY_NAME})
target_link_libraries(${BINARY_NAME} PRIVATE flutter PkgConfig::GTK)
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}" "${CMAKE_CURRENT_BINARY_DIR}")
configure_file(runner/brand.h.in brand.h @ONLY)
add_dependencies(${BINARY_NAME} flutter_assemble)
set_target_properties(${BINARY_NAME} PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)
include(flutter/generated_plugins.cmake)

set(KD_FLUTTER_SO "$ENV{KD_FLUTTER_SO}")
if(NOT KD_FLUTTER_SO)
  find_program(CARGO_EXECUTABLE cargo REQUIRED)
  get_filename_component(KD_TARGET_DIR "$ENV{CARGO_TARGET_DIR}" ABSOLUTE BASE_DIR "${KD_REPO_ROOT}")
  if("$ENV{CARGO_TARGET_DIR}" STREQUAL "")
    set(KD_TARGET_DIR "${KD_REPO_ROOT}/target")
  endif()
  set(KD_CARGO_TARGET_ARGS "")
  set(KD_CARGO_OUTPUT "${KD_TARGET_DIR}")
  if(CMAKE_CROSSCOMPILING)
    set(KD_RUST_TARGET "${CMAKE_SYSTEM_PROCESSOR}-unknown-linux-gnu")
    set(KD_CARGO_TARGET_ARGS --target "${KD_RUST_TARGET}")
    string(APPEND KD_CARGO_OUTPUT "/${KD_RUST_TARGET}")
  endif()
  set(KD_FLUTTER_SO "${KD_CARGO_OUTPUT}/release/libkd_flutter.so")
  # Cargo owns dependency tracking, including Rust source and the brand input.
  add_custom_target(kd_flutter_sdk
    COMMAND ${CMAKE_COMMAND} -E env "KD_BRAND_FILE=${KD_BRAND_FILE}"
      "${CARGO_EXECUTABLE}" build --locked --release -p kd-flutter
      --target-dir "${KD_TARGET_DIR}" ${KD_CARGO_TARGET_ARGS}
    WORKING_DIRECTORY "${KD_REPO_ROOT}"
    BYPRODUCTS "${KD_FLUTTER_SO}"
    USES_TERMINAL VERBATIM
  )
  add_dependencies(${BINARY_NAME} kd_flutter_sdk)
endif()

set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "Flutter bundle" FORCE)
endif()
install(CODE "file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}\")" COMPONENT Runtime)
install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION . COMPONENT Runtime)
install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION data COMPONENT Runtime)
install(FILES "${FLUTTER_LIBRARY}" ${PLUGIN_BUNDLED_LIBRARIES} DESTINATION lib COMPONENT Runtime)
install(FILES "${KD_FLUTTER_SO}" DESTINATION lib RENAME libkd_flutter.so COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}native_assets/linux/" DESTINATION lib COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}flutter_assets" DESTINATION data COMPONENT Runtime)
install(FILES "${AOT_LIBRARY}" DESTINATION lib CONFIGURATIONS Profile Release COMPONENT Runtime)
