cmake_minimum_required(VERSION 3.20)
project(LoggerSmoke CXX)

set(LOGGER_SMOKE_MODE "find" CACHE STRING "find (installed package) or subdir (add_subdirectory)")
set(LOGGER_SOURCE_DIR "" CACHE PATH "Logger source dir for subdir mode")
option(SMOKE_DEFINE_DEBUG "Define DEBUG for the consumer (it is the consumer's decision)" OFF)

if(LOGGER_SMOKE_MODE STREQUAL "subdir")
    add_subdirectory("${LOGGER_SOURCE_DIR}" logger-build)
else()
    find_package(Logger CONFIG REQUIRED)
endif()

add_executable(smoke main.cpp)
target_link_libraries(smoke PRIVATE Logger::logger)
if(SMOKE_DEFINE_DEBUG)
    target_compile_definitions(smoke PRIVATE DEBUG)
endif()

# Which library file was really selected, and where the executable is (read by run.sh).
file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/linked-$<CONFIG>.txt" CONTENT "$<TARGET_FILE:Logger::logger>")
file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/exe-$<CONFIG>.txt" CONTENT "$<TARGET_FILE:smoke>")
