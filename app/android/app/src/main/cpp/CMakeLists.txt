cmake_minimum_required(VERSION 3.22.1)
project(pokezero_mobile LANGUAGES CXX)

add_library(pokezero_mobile SHARED
    pokezero_mobile.cpp
)

target_include_directories(pokezero_mobile PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../../train/cpp"
)

target_compile_features(pokezero_mobile PRIVATE cxx_std_17)
target_compile_options(pokezero_mobile PRIVATE
    -O3
    -Wall
    -Wextra
    -Werror
    -fvisibility=hidden
)

target_link_libraries(pokezero_mobile PRIVATE m)
