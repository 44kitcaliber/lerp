cmake_minimum_required(VERSION 3.21)
project(LerpDev VERSION 1.0.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

find_package(Qt6 6.4 REQUIRED COMPONENTS Core Gui Network)

option(LERPDEV_BUILD_TESTS "Build the lerp-dev QtTest suite" ON)

add_library(lerp_dev_core STATIC
    io.cpp
    io.h
    jsonutil.cpp
    jsonutil.h
    socket.cpp
    socket.h
    util.cpp
    util.h
)
target_include_directories(lerp_dev_core PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(lerp_dev_core PUBLIC Qt6::Core Qt6::Gui Qt6::Network)

add_executable(lerp-dev main.cpp)
target_link_libraries(lerp-dev PRIVATE lerp_dev_core)

install(TARGETS lerp-dev RUNTIME DESTINATION libexec/lerp)
