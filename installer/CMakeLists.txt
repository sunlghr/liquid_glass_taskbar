cmake_minimum_required(VERSION 3.16)
project(liquid_glass_bar_setup LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Static MSVC runtime (/MT) so the single-file setup exe runs cleanly on any
# Windows 10/11 x64 machine without requiring VC++ Redistributable.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded")

add_executable(sfx_bootstrapper WIN32
  "sfx_bootstrapper.cpp"
  "Setup.rc"
  "../windows/runner/runner.exe.manifest"
)
target_compile_definitions(sfx_bootstrapper PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(sfx_bootstrapper PRIVATE /W4 /WX /utf-8 /O2)
target_link_libraries(sfx_bootstrapper PRIVATE cabinet.lib)

add_executable(pack_installer
  "pack_installer.cpp"
)
target_compile_definitions(pack_installer PRIVATE UNICODE _UNICODE NOMINMAX)
target_compile_options(pack_installer PRIVATE /W4 /WX /utf-8 /O2)
target_link_libraries(pack_installer PRIVATE cabinet.lib)
