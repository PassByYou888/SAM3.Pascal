# ============================================================================
#  sam3_service_lf - LingoFuse IPC service hosting the SAM3 pipeline.
#
#  Drop this directory into a sam3cpp checkout and let the root CMakeLists pick
#  it up with add_subdirectory(sam3_service_lf). It deliberately uses nothing
#  outside that tree:
#
#    ../include                    sam3 + vendored ggml headers
#    ../LF                         LingoFuse runtime, json.hpp, lf_io.hpp,
#                                  sam3_api.hpp (the wire contract)
#    ../third_party/ggml/examples  stb_image.h / stb_image_write.h
#    sam3cpp_static, LingoFuse     targets created by the root CMakeLists
#
#  No absolute paths, no CUDA requirement and no prebuilt .lib: the executable
#  is a plain host around whatever backends the sam3cpp_static build carries, so
#  the same folder builds identically on every machine that can build sam3cpp.
# ============================================================================

cmake_minimum_required(VERSION 3.20)

set(SAM3_SERVICE_LF_TARGET sam3_service)

if (NOT TARGET sam3cpp_static)
    message(FATAL_ERROR
        "sam3_service_lf must be added from the sam3cpp root CMakeLists "
        "(add_subdirectory(sam3_service_lf)). Configuring this folder alone "
        "cannot work because the model library does not exist yet.")
endif()

add_executable(${SAM3_SERVICE_LF_TARGET} src/sam3_service.cpp)

target_compile_features(${SAM3_SERVICE_LF_TARGET} PRIVATE cxx_std_17)

target_include_directories(${SAM3_SERVICE_LF_TARGET} PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${PROJECT_SOURCE_DIR}/include
    ${PROJECT_SOURCE_DIR}/LF
    ${PROJECT_SOURCE_DIR}/third_party/ggml/examples
)

# sam3cpp_static already propagates ggml and ZLIB::ZLIB as PUBLIC deps.
target_link_libraries(${SAM3_SERVICE_LF_TARGET} PRIVATE sam3cpp_static)

if (TARGET LingoFuse)
    target_link_libraries(${SAM3_SERVICE_LF_TARGET} PRIVATE LingoFuse)
else()
    # Stripped checkout without the static LingoFuse target: build the single C
    # translation unit straight into the service instead.
    message(STATUS "sam3_service_lf: LingoFuse target missing, compiling ../LF/LingoFuse.c directly")
    target_sources(${SAM3_SERVICE_LF_TARGET} PRIVATE ${PROJECT_SOURCE_DIR}/LF/LingoFuse.c)
    set_source_files_properties(${PROJECT_SOURCE_DIR}/LF/LingoFuse.c
        PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED ON)
endif()

if (WIN32)
    # Winsock for the IPC transport, the rest for shell/registry helpers used by
    # the runtime environment probes.
    target_link_libraries(${SAM3_SERVICE_LF_TARGET} PRIVATE
        ws2_32 user32 advapi32 shell32 ole32)
endif()

if (MSVC)
    target_compile_options(${SAM3_SERVICE_LF_TARGET} PRIVATE /W3 /EHsc)
    target_compile_definitions(${SAM3_SERVICE_LF_TARGET} PRIVATE
        _CRT_SECURE_NO_WARNINGS NOMINMAX)
endif()

# Keep the binary name stable: the Pascal client looks for sam3_service.exe and
# every deployment script copies the same file name.
set_target_properties(${SAM3_SERVICE_LF_TARGET} PROPERTIES
    OUTPUT_NAME sam3_service
)
