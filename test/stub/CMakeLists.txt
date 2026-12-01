cmake_minimum_required(VERSION 3.16)
project(quickshellstub LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_INCLUDE_CURRENT_DIR ON)

find_package(Qt6 REQUIRED COMPONENTS Qml Quick Gui Core)

add_library(quickshellstub SHARED src/stub.cpp)
target_link_libraries(quickshellstub PRIVATE Qt6::Qml Qt6::Quick Qt6::Gui Qt6::Core)

# The plugin .so must sit in every module dir that has `plugin quickshellstub`.
set(STUB_QML_DIRS
    ${CMAKE_CURRENT_SOURCE_DIR}/qml/Quickshell
    ${CMAKE_CURRENT_SOURCE_DIR}/qml/Quickshell/Io
    ${CMAKE_CURRENT_SOURCE_DIR}/qml/Quickshell/Wayland
)
add_custom_command(TARGET quickshellstub POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
        $<TARGET_FILE:quickshellstub> ${CMAKE_CURRENT_SOURCE_DIR}/qml/Quickshell/libquickshellstub${CMAKE_SHARED_LIBRARY_SUFFIX}
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
        $<TARGET_FILE:quickshellstub> ${CMAKE_CURRENT_SOURCE_DIR}/qml/Quickshell/Io/libquickshellstub${CMAKE_SHARED_LIBRARY_SUFFIX}
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
        $<TARGET_FILE:quickshellstub> ${CMAKE_CURRENT_SOURCE_DIR}/qml/Quickshell/Wayland/libquickshellstub${CMAKE_SHARED_LIBRARY_SUFFIX}
)
