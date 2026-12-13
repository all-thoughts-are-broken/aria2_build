cmake_minimum_required(VERSION 3.20)
project(aria2_consumer CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(POLICY CMP0091)
  cmake_policy(SET CMP0091 NEW)
endif()

# Windows 包是 /MT 编的，消费方必须一致，否则 LNK2038
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

find_package(Aria2 REQUIRED)
message(STATUS "found Aria2 ${Aria2_VERSION}")

add_executable(aria2_smoke smoke.cpp)
target_link_libraries(aria2_smoke PRIVATE Aria2::aria2)

# 把可执行文件放到固定位置，方便脚本取用
set_target_properties(aria2_smoke PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin"
  RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CMAKE_BINARY_DIR}/bin"
  RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_BINARY_DIR}/bin"
  RUNTIME_OUTPUT_DIRECTORY_RELWITHDEBINFO "${CMAKE_BINARY_DIR}/bin"
  RUNTIME_OUTPUT_DIRECTORY_MINSIZEREL "${CMAKE_BINARY_DIR}/bin")
