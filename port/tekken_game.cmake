# Tekken 3 (SLUS-00402) game target on psxrecomp. Modelled on Hercules' hercules_game.cmake.
set(PSX_RECOMP_UI OFF CACHE BOOL "No recomp-ui in this project" FORCE)
include("${PSXRECOMP_ROOT}/runtime/runtime.cmake")

set(T3_GAME_DIR "${CMAKE_CURRENT_SOURCE_DIR}")
set(T3_BOOT_EXE "SLUS_004.02")
set(T3_GAME_ID "SLUS-00402")

set(PSX_PRELOADED_MODS "${T3_ROOT}/mods/preloaded")
if(NOT IS_DIRECTORY "${PSX_PRELOADED_MODS}")
    set(PSX_PRELOADED_MODS "NONE")
endif()

set(_t3_overlay_args)
if(EXISTS "${T3_GAME_DIR}/generated/overlays_static.c")
    list(APPEND _t3_overlay_args GAME_OVERLAY_STATIC_C "${T3_GAME_DIR}/generated/overlays_static.c")
endif()

psxrecomp_add_game_runtime(psx-runtime
    PRELOADED_MODS_DIR "${PSX_PRELOADED_MODS}"
    ${_t3_overlay_args}
    WINDOW_TITLE "Tekken 3 HD"
    DEFAULT_GAME_CONFIG_PATH "game.toml"
    MAX_PLAYERS 2
    APP_ICON "${PSXRECOMP_ROOT}/assets/psxrecomp.ico"
    GEN_MARKER "${T3_GAME_DIR}/generated/${T3_BOOT_EXE}_dispatch.c"
    GEN_FULL_GLOB "${T3_GAME_DIR}/generated/${T3_BOOT_EXE}_full_*.c"
)

foreach(_cfg game.toml game_options.toml)
    if(EXISTS "${T3_GAME_DIR}/${_cfg}")
        add_custom_command(TARGET psx-runtime POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_if_different "${T3_GAME_DIR}/${_cfg}"
                    "$<TARGET_FILE_DIR:psx-runtime>/${_cfg}" VERBATIM)
    endif()
endforeach()

# Tekken 3 mods / host code (determinism, state hash, lockstep, texture pipeline).
file(GLOB _t3_mod_sources CONFIGURE_DEPENDS "${T3_ROOT}/mods/src/*.c" "${T3_ROOT}/mods/src/*.cpp")
if(_t3_mod_sources)
    target_sources(psx-runtime PRIVATE ${_t3_mod_sources})
    target_include_directories(psx-runtime PRIVATE "${T3_ROOT}/mods/src" "${PSXRECOMP_ROOT}/runtime/third_party")
endif()
target_compile_definitions(psx-runtime PRIVATE TEKKEN3_GAME_ID="SLUS-00402")

if(CMAKE_SYSTEM_NAME STREQUAL "iOS")
    include("${T3_ROOT}/ios/ios.cmake")
endif()
