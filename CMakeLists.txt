# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the test, and puts everything dhejavu.sh needs into the build directory.
cmake_minimum_required(VERSION 3.13)
project(dhejavu C ASM)

if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux" OR NOT CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64)$")
  message(FATAL_ERROR "This test is for x86-64 Linux only")
endif()

option(DHEJAVU_STATIC "Link statically, for the USB image" OFF)

add_compile_options(-O2 -Wall)
if(DHEJAVU_STATIC)
  add_link_options(-static)
endif()

add_executable(dhejavu dhejavu.c loops.S work.S)
target_compile_options(dhejavu PRIVATE -pthread)
target_link_options(dhejavu PRIVATE -pthread -no-pie)   # loops.S uses 32-bit absolute addresses
if(DHEJAVU_STATIC)
  target_link_options(dhejavu PRIVATE -s)
endif()
add_executable(hwinfo image/hwinfo.c)
add_executable(pin0 image/pin0.c)

configure_file(dhejavu.sh dhejavu.sh COPYONLY)
add_custom_target(commit ALL
  COMMAND "${CMAKE_CURRENT_SOURCE_DIR}/commit.sh" > "${CMAKE_CURRENT_BINARY_DIR}/commit"
  VERBATIM)
