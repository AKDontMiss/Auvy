# This file is a part of media_kit (https://github.com/media-kit/media-kit).
#
# Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
# All rights reserved.
# Use of this source code is governed by MIT license that can be found in the LICENSE file.
#
# Patched for Auvy (see ../AUVY_PATCH.md): a current libmpv instead of the
# 2023 audio-only build media-kit stopped publishing, pinned by SHA-256 and
# kept in a cache outside the build folder, plus the Vulkan loader it imports.

# file(ARCHIVE_EXTRACT) needs 3.18; Flutter builds with Visual Studio's CMake.
cmake_minimum_required(VERSION 3.18)

# This option is read by the other packages which are part of package:media_kit.
option(MEDIA_KIT_LIBS_AVAILABLE "package:media_kit libraries are available." ON)

set(PROJECT_NAME "media_kit_libs_windows_audio")
project(${PROJECT_NAME} LANGUAGES CXX)

# ------------------------------------------------------------------------------
# The pins. To refresh (the builders keep about a month of releases): take the
# newest LGPL x86_64 (not -v3) "mpv-dev-lgpl" archive, put its name, URL and
# SHA-256 here, and check it as AUVY_PATCH.md describes. Never a "latest" link.

set(LIBMPV_ARCHIVE "mpv-dev-lgpl-x86_64-20261104-git-fba63421a8.7z")
set(LIBMPV_URL "https://github.com/zhongfly/mpv-winbuild/releases/download/2026-11-04-fba63421a8/${LIBMPV_ARCHIVE}")
set(LIBMPV_SHA256 "c346985595b02278e0f7ff83a49382178523f9297dd4fe4a90bfca3aedba4404")

# libmpv-2.dll imports vulkan-1.dll. Graphics drivers install it, but a PC
# without one (a virtual machine, old graphics) could not load the audio engine
# at all; Auvy never uses Vulkan, only the loader has to be present.
set(VULKAN_VERSION "1.4.328.1")
set(VULKAN_ARCHIVE "VulkanRT-X64-${VULKAN_VERSION}-Components.zip")
set(VULKAN_URL "https://sdk.lunarg.com/sdk/download/${VULKAN_VERSION}/windows/${VULKAN_ARCHIVE}")
set(VULKAN_SHA256 "293efbb2c11e60429df7770f40e3c5c811a7fa42af81de0cc41e8718ddb2b373")

# Outside build\ and the repository, so a clean build (and release_windows.ps1's
# clean worktree) reuses the archives after their release pages are gone.
if(DEFINED ENV{AUVY_BUILD_CACHE})
  set(AUVY_CACHE "$ENV{AUVY_BUILD_CACHE}/libmpv")
else()
  set(AUVY_CACHE "$ENV{LOCALAPPDATA}/Auvy/build-cache/libmpv")
endif()
file(TO_CMAKE_PATH "${AUVY_CACHE}" AUVY_CACHE)

# Puts the pinned archive in the cache (or finds it there) and checks it.
# Refuses rather than falling back to anything else.
function(auvy_fetch_pinned name url sha256 out_path)
  set(path "${AUVY_CACHE}/${name}")
  if(EXISTS "${path}")
    file(SHA256 "${path}" have)
    if(NOT "${have}" STREQUAL "${sha256}")
      message(STATUS "${name}: the cached copy is not the pinned one; fetching it again")
      file(REMOVE "${path}")
    endif()
  endif()
  if(NOT EXISTS "${path}")
    file(MAKE_DIRECTORY "${AUVY_CACHE}")
    message(STATUS "Downloading ${url}")
    file(DOWNLOAD "${url}" "${path}.part" TLS_VERIFY ON STATUS status)
    list(GET status 0 code)
    if(NOT code EQUAL 0)
      file(REMOVE "${path}.part")
      message(FATAL_ERROR
        "${name} is not in ${AUVY_CACHE} and could not be downloaded (${status}). "
        "Its release has probably been removed: pin a current one in "
        "third_party/media_kit_libs_windows_audio/windows/CMakeLists.txt "
        "(see AUVY_PATCH.md), or copy the archive into that folder.")
    endif()
    file(SHA256 "${path}.part" got)
    if(NOT "${got}" STREQUAL "${sha256}")
      file(REMOVE "${path}.part")
      message(FATAL_ERROR "${name}: downloaded SHA-256 ${got} is not the pinned ${sha256}. Refusing it.")
    endif()
    file(RENAME "${path}.part" "${path}")
  endif()
  set(${out_path} "${path}" PARENT_SCOPE)
endfunction()

auvy_fetch_pinned("${LIBMPV_ARCHIVE}" "${LIBMPV_URL}" "${LIBMPV_SHA256}" LIBMPV_ARCHIVE_PATH)
auvy_fetch_pinned("${VULKAN_ARCHIVE}" "${VULKAN_URL}" "${VULKAN_SHA256}" VULKAN_ARCHIVE_PATH)

# Unpacked into a folder named after the pin, so a new pin can never be served
# the previous DLL from a folder that already exists.
string(SUBSTRING "${LIBMPV_SHA256}" 0 12 LIBMPV_ID)
set(LIBMPV_SRC "${CMAKE_BINARY_DIR}/libmpv-${LIBMPV_ID}")
if(NOT EXISTS "${LIBMPV_SRC}/libmpv-2.dll")
  file(ARCHIVE_EXTRACT INPUT "${LIBMPV_ARCHIVE_PATH}" DESTINATION "${LIBMPV_SRC}" PATTERNS "libmpv-2.dll")
endif()

string(SUBSTRING "${VULKAN_SHA256}" 0 12 VULKAN_ID)
set(VULKAN_SRC "${CMAKE_BINARY_DIR}/vulkanrt-${VULKAN_ID}")
set(VULKAN_DLL "${VULKAN_SRC}/VulkanRT-X64-${VULKAN_VERSION}-Components/x64/vulkan-1.dll")
if(NOT EXISTS "${VULKAN_DLL}")
  file(ARCHIVE_EXTRACT INPUT "${VULKAN_ARCHIVE_PATH}" DESTINATION "${VULKAN_SRC}")
endif()

foreach(lib "${LIBMPV_SRC}/libmpv-2.dll" "${VULKAN_DLL}")
  if(NOT EXISTS "${lib}")
    message(FATAL_ERROR "${lib} is missing after unpacking; the archive's layout has changed.")
  endif()
endforeach()

# ------------------------------------------------------------------------------
set(PLUGIN_NAME "media_kit_libs_windows_audio_plugin")

add_library(
  ${PLUGIN_NAME} SHARED
  "include/media_kit_libs_windows_audio/media_kit_libs_windows_audio_plugin_c_api.h"
  "media_kit_libs_windows_audio_plugin_c_api.cpp"
)

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(
  ${PLUGIN_NAME}
  PROPERTIES
  CXX_VISIBILITY_PRESET
  hidden
)
target_compile_definitions(
  ${PLUGIN_NAME}
  PRIVATE
  FLUTTER_PLUGIN_IMPL
)

target_include_directories(
  ${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include"
)
target_link_libraries(
  ${PLUGIN_NAME}
  PRIVATE
  flutter
  flutter_wrapper_plugin
)

set(
  media_kit_libs_windows_audio_bundled_libraries
  "${LIBMPV_SRC}/libmpv-2.dll"
  "${VULKAN_DLL}"
  PARENT_SCOPE
)
