cmake_minimum_required(VERSION 3.22.1)
project(invizent_spektr LANGUAGES CXX)

set(SPEKTR_DIR "${CMAKE_CURRENT_LIST_DIR}/../../../../../shared/spektr")
add_library(invizent_spektr SHARED Bridge.cpp "${SPEKTR_DIR}/Invizent.cpp")
target_include_directories(invizent_spektr PRIVATE "${SPEKTR_DIR}")
target_compile_features(invizent_spektr PRIVATE cxx_std_17)
target_compile_options(invizent_spektr PRIVATE -O3 -fexceptions -fwrapv -ffp-contract=off -fvisibility=hidden)
target_link_options(invizent_spektr PRIVATE -Wl,-z,max-page-size=16384)
