cmake_minimum_required(VERSION 3.25)
project(RE2Metal C CXX OBJC OBJCXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_C_STANDARD 17)
set(CMAKE_OSX_DEPLOYMENT_TARGET 27.0)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE RelWithDebInfo)
endif()

# Code generated from the user's own executables (tools/convert.py creates it).
foreach(game leon claire)
  file(GLOB GEN CONFIGURE_DEPENDS generated/${game}/*.c)
  add_library(${game} STATIC ${GEN})
  target_include_directories(${game} PUBLIC runtime/include)
  target_compile_options(${game} PRIVATE -O2 -w)
endforeach()

file(GLOB RT CONFIGURE_DEPENDS runtime/src/*.cpp runtime/src/*.mm)
add_library(runtime STATIC ${RT})
target_include_directories(runtime PUBLIC runtime/include runtime/src)
target_compile_options(runtime PRIVATE -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
target_link_libraries(runtime PUBLIC "-framework Foundation" "-framework AVFoundation" "-framework AVFAudio" "-framework CoreMedia"
  "-framework CoreVideo" "-framework CoreGraphics" "-framework CoreText" "-framework Metal" "-framework QuartzCore" "-framework GameController" iconv)

# Shaders: Metal 4.1, compiled to one library that the harness loads by path.
add_custom_command(OUTPUT ${CMAKE_BINARY_DIR}/game.metallib
  COMMAND xcrun -sdk macosx metal -std=metal4.1 -Wall -Wextra -frecord-sources -gline-tables-only -I shaders shaders/game.metal -o ${CMAKE_BINARY_DIR}/game.metallib
  DEPENDS shaders/game.metal shaders/shared.h WORKING_DIRECTORY ${CMAKE_SOURCE_DIR} VERBATIM)
add_custom_target(shaders DEPENDS ${CMAKE_BINARY_DIR}/game.metallib)

add_executable(re2cli tests/cli.mm)
add_dependencies(re2cli shaders)
target_compile_options(re2cli PRIVATE -fobjc-arc)
target_link_libraries(re2cli "$<LINK_LIBRARY:WHOLE_ARCHIVE,runtime>" leon claire "-framework ImageIO" "-framework IOSurface")
