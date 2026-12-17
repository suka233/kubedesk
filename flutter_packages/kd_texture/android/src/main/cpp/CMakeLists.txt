cmake_minimum_required(VERSION 3.22)
project(kd_texture LANGUAGES CXX)
add_library(kd_texture SHARED texture.cpp host.cpp)
target_link_libraries(kd_texture android log dl mediandk)
