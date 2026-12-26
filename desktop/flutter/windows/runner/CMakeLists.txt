cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

function(configure_webdesk_target target)
  apply_standard_settings(${target})
  target_compile_options(${target} PRIVATE /utf-8)
  target_compile_definitions(${target} PRIVATE NOMINMAX
    "FLUTTER_VERSION=\"${FLUTTER_VERSION}\""
    "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}"
    "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}"
    "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}"
    "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")
endfunction()

configure_webdesk_target(${BINARY_NAME})
get_directory_property(WEBDESK_FLUTTER_ENV DIRECTORY "${FLUTTER_MANAGED_DIR}" DEFINITION FLUTTER_TOOL_ENVIRONMENT)
if("${WEBDESK_FLUTTER_ENV}" MATCHES "FLUTTER_TARGET=[^;]*(audio_loopback|media_benchmark|idle_smoke|file_selection_smoke)[.]dart(;|$)")
  # Isolated regressions have no privileged service or input operations.
  target_compile_definitions(${BINARY_NAME} PRIVATE WEBDESK_AUDIO_TEST)
  if("${WEBDESK_FLUTTER_ENV}" MATCHES "FLUTTER_TARGET=[^;]*file_selection_smoke[.]dart(;|$)")
    target_compile_definitions(${BINARY_NAME} PRIVATE WEBDESK_FILE_SELECTION_TEST)
  endif()
  target_link_options(${BINARY_NAME} PRIVATE "/MANIFESTUAC:level='asInvoker' uiAccess='false'")
else()
  target_link_options(${BINARY_NAME} PRIVATE "/MANIFESTUAC:level='requireAdministrator' uiAccess='false'")
endif()

# Compile the resident Socket.IO client without linking a Flutter engine.
# Keep standalone media and file-picker drivers on their own entrypoints.
if("${WEBDESK_FLUTTER_ENV}" MATCHES "FLUTTER_TARGET=[^;]*(main|idle_smoke)[.]dart(;|$)")
  add_executable(WebDeskLogin WIN32 login.cpp Runner.rc)
  configure_webdesk_target(WebDeskLogin)
  target_compile_definitions(WebDeskLogin PRIVATE WEBDESK_LOGIN)
  target_link_libraries(WebDeskLogin PRIVATE ole32.lib shell32.lib)
  target_link_options(WebDeskLogin PRIVATE "/MANIFESTUAC:level='asInvoker' uiAccess='false'")
  add_dependencies(${BINARY_NAME} WebDeskLogin)
  get_directory_property(SDK DIRECTORY "${FLUTTER_MANAGED_DIR}" DEFINITION FLUTTER_ROOT)
  set(HOST_ENTRY "lib/standby.dart")
  if("${WEBDESK_FLUTTER_ENV}" MATCHES "idle_smoke[.]dart")
    set(HOST_ENTRY "test_driver/idle_host.dart")
    target_compile_definitions(${BINARY_NAME} PRIVATE WEBDESK_IDLE_TEST)
    target_compile_definitions(WebDeskLogin PRIVATE WEBDESK_IDLE_TEST)
  endif()
  target_compile_definitions(${BINARY_NAME} PRIVATE WEBDESK_STANDBY)
  target_sources(${BINARY_NAME} PRIVATE standby.cpp)
  target_link_libraries(${BINARY_NAME} PRIVATE delayimp)
  foreach(lib flutter_windows flutter_webrtc_plugin screen_retriever_windows_plugin window_manager_plugin)
    target_link_options(${BINARY_NAME} PRIVATE "/DELAYLOAD:${lib}.dll")
  endforeach()
  add_custom_target(webdesk_host
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>"
    COMMAND "${SDK}/bin/cache/dart-sdk/bin/dart.exe" compile exe "${HOST_ENTRY}"
            -o "${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/WebDeskHost.exe"
    WORKING_DIRECTORY "${CMAKE_SOURCE_DIR}/.."
    VERBATIM)
  add_dependencies(${BINARY_NAME} webdesk_host)
endif()

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib" "ole32.lib" "uuid.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
