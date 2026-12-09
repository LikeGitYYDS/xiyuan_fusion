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
  "network_adapter.cpp"
  "ocs_desktop_host.cpp"
  "tray_manager.cpp"
  "user_verification.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# 源码含 UTF-8 中文注释。按 UTF-8 编译，避免 MSVC 在 GBK 代码页下报 C4819（本项目开启 /WX，会直接失败）。
target_compile_options(${BINARY_NAME} PRIVATE /utf-8)

# Windows Hello（UserConsentVerifier）需要 C++/WinRT 头文件与 windowsapp.lib。
file(GLOB WINSDK_INCLUDE_DIRS LIST_DIRECTORIES true "C:/Program Files (x86)/Windows Kits/10/Include/*")
list(SORT WINSDK_INCLUDE_DIRS COMPARE NATURAL ORDER DESCENDING)
foreach(WINSDK_DIR ${WINSDK_INCLUDE_DIRS})
  if(EXISTS "${WINSDK_DIR}/cppwinrt/winrt/base.h")
    target_include_directories(${BINARY_NAME} PRIVATE "${WINSDK_DIR}/cppwinrt")
    target_link_libraries(${BINARY_NAME} PRIVATE "windowsapp.lib")
    break()
  endif()
endforeach()

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
# 系统托盘（Shell_NotifyIcon）与注册表（开机自启动）
target_link_libraries(${BINARY_NAME} PRIVATE "shell32.lib" "advapi32.lib")
# OCS 组件完整性校验（BCrypt SHA256）与可执行文件版本读取
target_link_libraries(${BINARY_NAME} PRIVATE "bcrypt.lib" "version.lib")
# 网络适配器枚举（GetAdaptersAddresses）与 inet_ntop
target_link_libraries(${BINARY_NAME} PRIVATE "iphlpapi.lib" "ws2_32.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# 校园网 Rust 核心：构建后把 campus_network_ffi.dll 拷到 exe 同目录。
# Dart 侧 dart:ffi 按「exe 所在目录」加载（见 lib/services/campus_network/campus_network_bridge.dart），
# 所以只需保证 DLL 与 xiyuan_pocket.exe 同级即可。
set(CAMPUS_NETWORK_DLL "${CMAKE_CURRENT_SOURCE_DIR}/../../rust/target/release/campus_network_ffi.dll")
if(EXISTS "${CAMPUS_NETWORK_DLL}")
  add_custom_command(TARGET ${BINARY_NAME} POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${CAMPUS_NETWORK_DLL}"
            "$<TARGET_FILE_DIR:${BINARY_NAME}>/campus_network_ffi.dll"
    COMMENT "Copying campus_network_ffi.dll"
  )
else()
  message(WARNING "campus_network_ffi.dll 不存在：先运行 scripts/build_rust_windows.ps1；否则校园网功能降级为 Dart 兼容模式。")
endif()
