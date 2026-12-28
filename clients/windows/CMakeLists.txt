cmake_minimum_required(VERSION 3.25)
project(AgentTermWindows LANGUAGES C CXX RC)

set(AGENTTERM_CHANNEL "dev" CACHE STRING "dev, or release for the released app's name, port and data")
set(AGENTTERM_VERSION "dev" CACHE STRING "The release this is built from")
if(NOT AGENTTERM_CHANNEL MATCHES "^(dev|release)$")
  message(FATAL_ERROR "AGENTTERM_CHANNEL is dev or release, not ${AGENTTERM_CHANNEL}")
endif()

string(REGEX MATCH "^([0-9]+)\\.([0-9]+)\\.([0-9]+)" MATCHED "${AGENTTERM_VERSION}")
if(MATCHED)
  set(VERSION_NUMBERS "${CMAKE_MATCH_1},${CMAKE_MATCH_2},${CMAKE_MATCH_3},0")
else()
  set(VERSION_NUMBERS "0,0,0,0")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
# The C++ runtime inside: nothing to install beside the app.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
# In the object files: a .pdb of its own stays held by the compiler's server for a while after a build.
set(CMAKE_MSVC_DEBUG_INFORMATION_FORMAT "$<$<CONFIG:Debug,RelWithDebInfo>:Embedded>")
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")

option(AGENTTERM_REPORTS "A released build that asks whether it may report, and reports: ours, not one made from the source" OFF)
option(AGENTTERM_SANITIZE "Stop at memory used wrongly (AddressSanitizer), for the tests" OFF)
if(AGENTTERM_SANITIZE)
  add_compile_options($<$<COMPILE_LANGUAGE:C,CXX>:/fsanitize=address>)
  add_link_options(/INCREMENTAL:NO)
endif()

set(NATIVE "${CMAKE_CURRENT_SOURCE_DIR}/.native")
if(NOT EXISTS "${NATIVE}/ghostty-vt/include" OR NOT EXISTS "${NATIVE}/conpty/runtimes")
  message(FATAL_ERROR "Run clients/windows/scripts/fetch-native.ps1 first.")
endif()

add_library(thirdparty STATIC
  third_party/monocypher/monocypher.c
  third_party/qrcode/QrCode.cpp)
target_include_directories(thirdparty SYSTEM PUBLIC
  third_party third_party/monocypher third_party/qrcode "${NATIVE}/ghostty-vt/include")

add_compile_definitions(UNICODE _UNICODE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00 _CRT_SECURE_NO_WARNINGS
  AGENTTERM_VERSION="${AGENTTERM_VERSION}" AGENTTERM_VERSION_NUMBERS=${VERSION_NUMBERS})
if(AGENTTERM_CHANNEL STREQUAL "release")
  add_compile_definitions(AGENTTERM_RELEASE)
  if(AGENTTERM_REPORTS)
    add_compile_definitions(AGENTTERM_REPORTS)
  endif()
endif()

file(GLOB CORE_SOURCES CONFIGURE_DEPENDS core/*.cpp)
add_library(core STATIC ${CORE_SOURCES})
target_include_directories(core PUBLIC core)
target_compile_options(core PUBLIC $<$<COMPILE_LANGUAGE:CXX>:/W4 /WX /utf-8 /permissive- /EHsc>)
target_link_libraries(core PUBLIC thirdparty "${NATIVE}/ghostty-vt/lib/ghostty-vt.lib"
  ws2_32 bcrypt iphlpapi userenv shell32 shlwapi ole32 oleaut32 advapi32 user32 winhttp)

file(GLOB HOST_SOURCES CONFIGURE_DEPENDS host/*.cpp)
list(FILTER HOST_SOURCES EXCLUDE REGEX "Main\\.cpp$")
add_library(hostlib STATIC ${HOST_SOURCES})
target_include_directories(hostlib PUBLIC host)
target_link_libraries(hostlib PUBLIC core winsqlite3)

add_executable(agenttermd WIN32 host/Main.cpp host/host.rc app/app.manifest)
target_link_libraries(agenttermd PRIVATE hostlib)

# What the agents run: their hooks, and Claude Code's status line.
add_executable(agenttermd-cli tool/Main.cpp tool/PairingLink.cpp tool/tool.rc app/app.manifest)
target_link_libraries(agenttermd-cli PRIVATE hostlib)
add_dependencies(agenttermd agenttermd-cli)

file(GLOB APP_SOURCES CONFIGURE_DEPENDS app/*.cpp)
add_executable(AgentTerm WIN32 ${APP_SOURCES} app/app.rc app/app.manifest)
target_link_libraries(AgentTerm PRIVATE core crypt32 gdi32 d3d11 dxgi d2d1 dwrite dwmapi imm32 comctl32 uuid runtimeobject uiautomationcore oleacc sapi elscore)
target_include_directories(AgentTerm PRIVATE app)

# What the programs need beside them.
add_custom_target(beside ALL
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${NATIVE}/ghostty-vt/bin/ghostty-vt.dll"
    "${NATIVE}/conpty/runtimes/win-x64/native/conpty.dll"
    "${NATIVE}/conpty/build/native/runtimes/x64/OpenConsole.exe"
    "${CMAKE_BINARY_DIR}/bin")
if(AGENTTERM_SANITIZE)
  get_filename_component(COMPILER_FOLDER "${CMAKE_CXX_COMPILER}" DIRECTORY)
  add_custom_command(TARGET beside POST_BUILD COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${COMPILER_FOLDER}/clang_rt.asan_dynamic-x86_64.dll" "${CMAKE_BINARY_DIR}/bin")
endif()

enable_testing()
file(GLOB TEST_SOURCES CONFIGURE_DEPENDS tests/*.cpp)
add_executable(agentterm-tests ${TEST_SOURCES} app/Terminal.cpp app/HostLink.cpp app/HostKeeper.cpp app/PairedHosts.cpp
  app/Reports.cpp app/CrashNote.cpp)
target_link_libraries(agentterm-tests PRIVATE hostlib crypt32)
target_include_directories(agentterm-tests PRIVATE app)
add_dependencies(agentterm-tests beside agenttermd agenttermd-cli AgentTerm)
add_test(NAME unit COMMAND agentterm-tests)
find_program(NODE node)
if(NODE)
  file(GLOB NODE_TESTS CONFIGURE_DEPENDS tests/*.test.mjs)
  foreach(FILE ${NODE_TESTS})
    get_filename_component(NAME ${FILE} NAME_WE)
    add_test(NAME ${NAME} COMMAND ${NODE} --test ${FILE})
    set_tests_properties(${NAME} PROPERTIES ENVIRONMENT "AGENTTERMD=${CMAKE_BINARY_DIR}/bin/agenttermd.exe" TIMEOUT 120)
  endforeach()
endif()
