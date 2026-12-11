cmake_minimum_required(VERSION 3.20)

project(Logger
    VERSION 0.1.0
    DESCRIPTION "Thread-safe C++20 logging library"
    HOMEPAGE_URL "https://github.com/noukutech/Logger"
    LANGUAGES CXX)

if(POLICY CMP0177)
    cmake_policy(SET CMP0177 NEW)   # normalise install() destinations (e.g. CMAKE_INSTALL_LIBDIR=.)
endif()

# PROJECT_IS_TOP_LEVEL needs 3.21; the floor is 3.20.
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
    set(LOGGER_IS_TOP_LEVEL ON)
else()
    set(LOGGER_IS_TOP_LEVEL OFF)
endif()

option(LOGGER_BUILD_TESTS "Build the GoogleTest suite (needs GTest)" OFF)
option(LOGGER_WARNINGS_AS_ERRORS "Treat warnings in Logger's own code as errors" OFF)
option(LOGGER_NATIVE_PACKAGE "Build a native .deb/.rpm (static, Release, CMAKE_INSTALL_PREFIX=/usr)" OFF)
option(LOGGER_FILE_LOGGING "Log to a file instead of the console (compiled into the library)" OFF)
set(LOGGER_FILE_SIZE "" CACHE STRING "Max log file size, e.g. 4096, 10MB, 1G (file logging only)")
set(LOGGER_LOG_FILE_PATH "" CACHE STRING "Existing directory for the log file (file logging only)")
set(LOGGER_LOG_FILE_NAME "" CACHE STRING "Log file name; required when LOGGER_FILE_LOGGING=ON")
set(LOGGER_LOG_FILE_EXTN "" CACHE STRING "Log file extension (file logging only)")

# A configuration-less single-config build would get no named configuration in the
# export and no logger.pc, so default to Release.
if(LOGGER_IS_TOP_LEVEL AND NOT CMAKE_CONFIGURATION_TYPES AND NOT CMAKE_BUILD_TYPE)
    message(STATUS "Logger: CMAKE_BUILD_TYPE not set, using Release")
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

include(GNUInstallDirs)
include(CMakePackageConfigHelpers)

# Install destinations are validated and normalised once, here, before anything uses them
# (the include interface below, install rules, export and the .pc all see the same value).
if(LOGGER_IS_TOP_LEVEL)
    foreach(var CMAKE_INSTALL_LIBDIR CMAKE_INSTALL_INCLUDEDIR CMAKE_INSTALL_BINDIR CMAKE_INSTALL_DATAROOTDIR)
        cmake_path(SET _dest NORMALIZE "${${var}}")
        if(IS_ABSOLUTE "${_dest}")
            message(FATAL_ERROR "Logger: ${var} must be relative to the prefix (got '${${var}}') "
                                "so the installed package stays relocatable")
        endif()
        # a relative path that climbs out of the prefix (../lib) would install files beside it
        if(_dest STREQUAL ".." OR _dest MATCHES "^\\.\\./")
            message(FATAL_ERROR "Logger: ${var} must stay inside the install prefix (got '${${var}}')")
        endif()
        # use the validated, normalised value everywhere below (install rules, export, .pc)
        set(${var} "${_dest}")
    endforeach()
endif()
include(cmake/LoggerEnvVars.cmake)

# Only a preference; never changes what a consumer sets.
if(NOT DEFINED THREADS_PREFER_PTHREAD_FLAG)
    set(THREADS_PREFER_PTHREAD_FLAG ON)
endif()
find_package(Threads REQUIRED)

# Generated private config header; it shadows the tracked include/ENV_VARS.hpp because
# its directory is searched first and only src/Logger.cpp includes that name.
logger_build_env_defines(LOGGER_ENV_DEFINES)
set(LOGGER_GEN_DIR "${CMAKE_CURRENT_BINARY_DIR}/generated")
configure_file(cmake/ENV_VARS.hpp.in "${LOGGER_GEN_DIR}/ENV_VARS.hpp" @ONLY)

# Stage public headers as <build>/include/logger/*.hpp so <logger/X.hpp> works in-tree.
set(LOGGER_PUBLIC_HEADERS
    Clock.hpp ConsoleOps.hpp FileOps.hpp LOGGER_MACROS.hpp LogHelper.hpp Logger.hpp LoggingOps.hpp)
set(LOGGER_STAGE_DIR "${CMAKE_CURRENT_BINARY_DIR}/stage")
foreach(h IN LISTS LOGGER_PUBLIC_HEADERS)
    configure_file("include/${h}" "${LOGGER_STAGE_DIR}/include/logger/${h}" COPYONLY)
    list(APPEND LOGGER_INSTALL_HEADERS "include/${h}")
endforeach()

set(LOGGER_LIB_TYPE "")
if(WIN32 AND BUILD_SHARED_LIBS)
    # No export macros (and no dllimport) in the public headers, so a Windows DLL is not supported.
    if(LOGGER_IS_TOP_LEVEL)
        message(FATAL_ERROR "Logger: shared libraries on Windows are not supported; use static")
    endif()
    message(WARNING "Logger: shared libraries on Windows are not supported; building static")
    set(LOGGER_LIB_TYPE STATIC)
endif()

add_library(logger ${LOGGER_LIB_TYPE}
    src/Clock.cpp src/ConsoleOps.cpp src/FileOps.cpp src/Logger.cpp src/LoggingOps.cpp)
add_library(Logger::logger ALIAS logger)

target_compile_features(logger PUBLIC cxx_std_20)
target_include_directories(logger
    PUBLIC
        "$<BUILD_INTERFACE:${LOGGER_STAGE_DIR}/include>"
        "$<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}>"
    PRIVATE
        "${LOGGER_GEN_DIR}"                  # must stay before include/ (ENV_VARS.hpp shadowing)
        "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(logger PUBLIC Threads::Threads)
set_target_properties(logger PROPERTIES OUTPUT_NAME logger DEBUG_POSTFIX _d)

function(logger_set_warnings target)
    if(MSVC)
        target_compile_options(${target} PRIVATE /W4)
        if(LOGGER_WARNINGS_AS_ERRORS)
            target_compile_options(${target} PRIVATE /WX)
        endif()
    else()
        target_compile_options(${target} PRIVATE -Wall -Wextra -Wpedantic -Wno-unused-function)
        if(LOGGER_WARNINGS_AS_ERRORS)
            target_compile_options(${target} PRIVATE -Werror)
        endif()
    endif()
endfunction()
logger_set_warnings(logger)

# Seen in CI: with MinGW GCC 16.2, -Os leaves std::string's move constructor undefined in the library's
# own objects (consumer link fails). Build the library at -O2 for MinSizeRel on that toolchain instead
# (generator expression: covers every generator and every spelling of the configuration).
if(MINGW AND CMAKE_CXX_COMPILER_ID STREQUAL "GNU" AND CMAKE_CXX_COMPILER_VERSION VERSION_GREATER_EQUAL 16)
    target_compile_options(logger PRIVATE $<$<CONFIG:MinSizeRel>:-O2>)
endif()

if(LOGGER_BUILD_TESTS)
    enable_testing()
    find_package(GTest REQUIRED)
    file(GLOB LOGGER_TEST_SOURCES CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/tests/*.cpp")
    add_executable(logger_tests ${LOGGER_TEST_SOURCES})
    # Tests include headers by bare name, so they get include/ and tests/ directly.
    target_include_directories(logger_tests PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/include" "${CMAKE_CURRENT_SOURCE_DIR}/tests")
    # Same as the makefile: the Debug test build defines DEBUG (several tests need it).
    target_compile_definitions(logger_tests PRIVATE $<$<CONFIG:Debug>:DEBUG>)
    target_link_libraries(logger_tests PRIVATE logger GTest::gtest Threads::Threads)
    logger_set_warnings(logger_tests)
    add_test(NAME logger_tests COMMAND logger_tests)
endif()

if(NOT LOGGER_IS_TOP_LEVEL)
    return()
endif()

# ---- install / export / pkg-config (top-level only) -------------------------------------

set(LOGGER_CMAKE_DIR "${CMAKE_INSTALL_LIBDIR}/cmake/Logger")

install(TARGETS logger EXPORT LoggerTargets
    ARCHIVE DESTINATION "${CMAKE_INSTALL_LIBDIR}"
    LIBRARY DESTINATION "${CMAKE_INSTALL_LIBDIR}"
    RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
install(FILES ${LOGGER_INSTALL_HEADERS} DESTINATION "${CMAKE_INSTALL_INCLUDEDIR}/logger")
install(FILES LICENSE DESTINATION "${CMAKE_INSTALL_DATAROOTDIR}/doc/logger")
install(EXPORT LoggerTargets NAMESPACE Logger:: DESTINATION "${LOGGER_CMAKE_DIR}")

configure_package_config_file(cmake/LoggerConfig.cmake.in
    "${CMAKE_CURRENT_BINARY_DIR}/LoggerConfig.cmake"
    INSTALL_DESTINATION "${LOGGER_CMAKE_DIR}")
# 0.x minors may break; switch to SameMajorVersion at 1.0.
write_basic_package_version_file("${CMAKE_CURRENT_BINARY_DIR}/LoggerConfigVersion.cmake"
    VERSION ${PROJECT_VERSION} COMPATIBILITY SameMinorVersion)
install(FILES
    "${CMAKE_CURRENT_BINARY_DIR}/LoggerConfig.cmake"
    "${CMAKE_CURRENT_BINARY_DIR}/LoggerConfigVersion.cmake"
    DESTINATION "${LOGGER_CMAKE_DIR}")

# pkg-config describes the Release library only (-llogger), so it is not installed for Debug.
# prefix is derived from the libdir depth (lib/x86_64-linux-gnu/pkgconfig is 3 levels deep).
cmake_path(SET _libdir NORMALIZE "${CMAKE_INSTALL_LIBDIR}")   # "." and "lib/./x" must not add components
string(REGEX REPLACE "/+$" "" _libdir "${_libdir}")            # "lib/" must not add an empty component
if(_libdir STREQUAL "." OR _libdir STREQUAL "")
    set(_libdir_depth 0)
else()
    string(REPLACE "/" ";" _libdir_parts "${_libdir}")
    list(LENGTH _libdir_parts _libdir_depth)
endif()
math(EXPR _pc_depth "${_libdir_depth} + 1")
set(LOGGER_PC_PREFIX_REL "")
foreach(_i RANGE 1 ${_pc_depth})
    string(APPEND LOGGER_PC_PREFIX_REL "../")
endforeach()
string(REGEX REPLACE "/$" "" LOGGER_PC_PREFIX_REL "${LOGGER_PC_PREFIX_REL}")
configure_file(cmake/logger.pc.in "${CMAKE_CURRENT_BINARY_DIR}/logger.pc" @ONLY)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/logger.pc"
    DESTINATION "${CMAKE_INSTALL_LIBDIR}/pkgconfig"
    CONFIGURATIONS Release RelWithDebInfo MinSizeRel)

# ---- CPack -------------------------------------------------------------------------------
set(CPACK_PACKAGE_NAME "logger")
set(CPACK_PACKAGE_VENDOR "Nouku Technologies")
set(CPACK_PACKAGE_CONTACT "cto@noukutech.com")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "${PROJECT_DESCRIPTION}")
set(CPACK_RESOURCE_FILE_LICENSE "${CMAKE_CURRENT_SOURCE_DIR}/LICENSE")
set(CPACK_GENERATOR "TGZ;ZIP")
# Binary packages are Release-only (D14) and CPack source packages are blocked (see the script).
get_property(LOGGER_GENERATOR_IS_MULTI_CONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(NOT LOGGER_GENERATOR_IS_MULTI_CONFIG)
    set(LOGGER_GENERATOR_IS_MULTI_CONFIG FALSE)
endif()
configure_file(cmake/CPackProjectConfig.cmake.in "${CMAKE_CURRENT_BINARY_DIR}/CPackProjectConfig.cmake" @ONLY)
set(CPACK_PROJECT_CONFIG_FILE "${CMAKE_CURRENT_BINARY_DIR}/CPackProjectConfig.cmake")   # read before CPack stages files

# Source package: only files tracked by git at HEAD, so untracked local state can never leak in
# (CPack's own source generator packs the working tree with a denylist).
find_package(Git QUIET)
if(GIT_FOUND AND EXISTS "${CMAKE_SOURCE_DIR}/.git")
    set(_src_name "logger-${PROJECT_VERSION}-Source")
    add_custom_target(source_archive
        COMMAND "${GIT_EXECUTABLE}" -C "${CMAKE_SOURCE_DIR}" archive --format=tar.gz
                --prefix=${_src_name}/ -o "${CMAKE_BINARY_DIR}/${_src_name}.tar.gz" HEAD
        COMMENT "Writing ${_src_name}.tar.gz (tracked files at HEAD)"
        VERBATIM)
endif()

if(LOGGER_NATIVE_PACKAGE)
    if(BUILD_SHARED_LIBS)
        message(FATAL_ERROR "Logger: LOGGER_NATIVE_PACKAGE ships the static library only")
    endif()
    if(NOT CMAKE_BUILD_TYPE STREQUAL "Release")
        message(FATAL_ERROR "Logger: LOGGER_NATIVE_PACKAGE needs -DCMAKE_BUILD_TYPE=Release")
    endif()
    # GNUInstallDirs fixed the libdir at configure time, so the prefix must already be /usr.
    if(NOT CMAKE_INSTALL_PREFIX STREQUAL "/usr")
        message(FATAL_ERROR "Logger: LOGGER_NATIVE_PACKAGE needs -DCMAKE_INSTALL_PREFIX=/usr")
    endif()
    if(EXISTS /etc/debian_version)
        set(CPACK_GENERATOR "DEB")
    elseif(EXISTS /etc/redhat-release OR EXISTS /etc/fedora-release)
        set(CPACK_GENERATOR "RPM")
    else()
        message(FATAL_ERROR "Logger: LOGGER_NATIVE_PACKAGE supports Debian/Ubuntu and Fedora/RHEL hosts only")
    endif()
    set(CPACK_PACKAGING_INSTALL_PREFIX "/usr")
    # Static dev package: nothing to scan or depend on (a compiler is not a package dependency).
    set(CPACK_DEBIAN_PACKAGE_NAME "logger-dev")
    set(CPACK_DEBIAN_PACKAGE_MAINTAINER "NoukuTech <cto@noukutech.com>")
    set(CPACK_DEBIAN_PACKAGE_SECTION "libdevel")
    set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS OFF)
    set(CPACK_DEBIAN_FILE_NAME DEB-DEFAULT)
    set(CPACK_DEBIAN_PACKAGE_DESCRIPTION
        "${PROJECT_DESCRIPTION} (static, built with ${CMAKE_CXX_COMPILER_ID} ${CMAKE_CXX_COMPILER_VERSION})")
    set(CPACK_RPM_PACKAGE_NAME "logger-devel")
    set(CPACK_RPM_PACKAGE_LICENSE "MIT")
    set(CPACK_RPM_PACKAGE_AUTOREQ OFF)
    set(CPACK_RPM_FILE_NAME RPM-DEFAULT)
    set(CPACK_RPM_PACKAGE_DESCRIPTION
        "${PROJECT_DESCRIPTION} (static, built with ${CMAKE_CXX_COMPILER_ID} ${CMAKE_CXX_COMPILER_VERSION})")
endif()
include(CPack)
