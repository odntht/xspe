# SPDX-License-Identifier: GPL-3.0-or-later
# hostrow.cmake: does a host row's platform build here? The rows of a host option (XSPE_AUDIO_HOST, XSPE_INPUT_HOST,
# XSPE_WINDOW_HOST: cmake/switch.cmake) name their platforms as tokens, comma separated:
#   <platform>                     XSPE_PLATFORM is it (unix, dos, android, win32, lv2)
#   <platform>:<system>            and CMAKE_SYSTEM_NAME is <system> (unix:Linux, unix:FreeBSD, unix:Windows)
#   android>=<api>                 an Android build at API level <api> or later (XSPE_ANDROID_API)
#   win32>=<version>               a Windows build for <version> or later (XSPE_WIN32_OS's version, major * 100 +
#                                  minor: 410 Windows 98, 500 Windows 2000, 501 XP, 600 Vista; cmake/win32plat.cmake)
#   android+root, android+app      an Android build for a rooted device (an executable run by adb shell as root,
#                                  XSPE_ANDROID_ROOTED=ON), or for an app (an APK, XSPE_ANDROID_ROOTED=OFF)
#   android>=<api>+root, ...       both
# A function of its arguments alone, so that tests/android/hostrow.cmake runs it in script mode.
include_guard(GLOBAL)

# xspe_host_platform_ok(<token> <platform> <system> <api> <rooted> <ok var> <why var>): <ok var> ON when <token>
# names this build; else OFF, and <why var> says what the token needs that the build is not (empty when the token
# is of another platform, which says nothing). <api> is the platform's level: XSPE_ANDROID_API on android, the
# Windows version on win32
function(xspe_host_platform_ok tok platform system api rooted ok_var why_var)
    set(ok OFF)
    set(why "")
    if(tok MATCHES "^([a-z0-9]+)(>=([0-9]+))?(\\+(root|app))?$")
        set(plat ${CMAKE_MATCH_1})
        set(min "${CMAKE_MATCH_3}")
        set(need "${CMAKE_MATCH_5}")
        if(plat STREQUAL platform)
            set(ok ON)
            if(NOT min STREQUAL "" AND api LESS min)
                set(ok OFF)
                if(plat STREQUAL "win32")
                    list(APPEND why "Windows ${min} or later (XSPE_WIN32_OS is Windows ${api})")
                else()
                    list(APPEND why "Android API ${min} or later (XSPE_ANDROID_API=${api})")
                endif()
            endif()
            if(need STREQUAL "root" AND NOT rooted)
                set(ok OFF)
                list(APPEND why "a rooted device (XSPE_ANDROID_ROOTED=ON: an executable run as root by adb shell)")
            elseif(need STREQUAL "app" AND rooted)
                set(ok OFF)
                list(APPEND why "an app (XSPE_ANDROID_ROOTED=OFF: an APK, Android 5.0, API 21, or later)")
            endif()
        endif()
    elseif(tok MATCHES "^([a-z0-9]+):(.+)$")
        if(CMAKE_MATCH_1 STREQUAL platform AND CMAKE_MATCH_2 STREQUAL system)
            set(ok ON)
        endif()
    else()
        message(FATAL_ERROR "a host row's platform token \"${tok}\" is not <platform>[>=<api>][+root|+app] or "
            "<platform>:<system> (cmake/hostrow.cmake)")
    endif()
    string(REPLACE ";" " and " why "${why}")
    set(${ok_var} ${ok} PARENT_SCOPE)
    set(${why_var} "${why}" PARENT_SCOPE)
endfunction()

# xspe_host_row_ok(<tokens list> <platform> <system> <api> <rooted> <ok var> <why var>): ON when one token names
# this build; else the reasons of the tokens of this platform, "or" between them
function(xspe_host_row_ok toks platform system api rooted ok_var why_var)
    set(ok OFF)
    set(whys "")
    foreach(t ${toks})
        xspe_host_platform_ok("${t}" "${platform}" "${system}" "${api}" "${rooted}" o w)
        if(o)
            set(ok ON)
        elseif(NOT w STREQUAL "")
            list(APPEND whys "${w}")
        endif()
    endforeach()
    if(ok)
        set(whys "")
    endif()
    string(REPLACE ";" ", or " whys "${whys}")
    set(${ok_var} ${ok} PARENT_SCOPE)
    set(${why_var} "${whys}" PARENT_SCOPE)
endfunction()
