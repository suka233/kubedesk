cmake_minimum_required(VERSION 3.16)
project(kd_texture LANGUAGES CXX)

add_library(kd_texture_plugin SHARED kd_texture_plugin.cc)
apply_standard_settings(kd_texture_plugin)
set_target_properties(kd_texture_plugin PROPERTIES
  CXX_VISIBILITY_PRESET hidden
  BUILD_WITH_INSTALL_RPATH TRUE
  INSTALL_RPATH "$ORIGIN"
)
target_include_directories(kd_texture_plugin INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(kd_texture_plugin PRIVATE flutter PkgConfig::GTK ${CMAKE_DL_LIBS})
set(kd_texture_bundled_libraries "" PARENT_SCOPE)
