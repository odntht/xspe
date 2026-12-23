# SPDX-License-Identifier: GPL-3.0-or-later
# The command line refuses what it does not take, and says what it runs
# (src/run/cli.lisp, machine.lisp; options.lisp is the machine): an option
# nobody declared (with the declared one it is near), a value that is
# missing, not a number or outside the option's values, a second IMAGE, no
# IMAGE, an option the machine refuses without another, --dump-frames with
# --no-gpu, --control-log without --control and --explore in a build without
# the explore switch; and a setting's file that
# does not open is said (the unix resolute). Each refusal is one line on
# stderr, the only thing the binary writes (no usage text over it), and the
# exit status is 2. --help lists the options in their groups with the
# build's machine and mode; a run's first line says its mode, CPU (no
# recompiler in a binary with no build model, --interp or not), time and
# scheduler, and --log 0 leaves it out; its second line says the network
# (--net: loop by default), and --net lan and host are refused in a build
# without the host's network. A word is its option alone: no KIT_ variable of
# the environment sets one.
# cmake -DCTIL=... -DCC=... -DRT=<resolute dir> -DVKINC=... -DVKLIB=... -DINPUT="files" -DOUT=dir -P options.cmake
# a list keeps its empty elements ("paced||time paced" below): CMP0007, which
# cmake_minimum_required sets
cmake_minimum_required(VERSION 3.28)
# ctil's options from the test (-DCTIL_OPTS=@<file>, tests/CMakeLists.txt): ctil reads no environment variable
if(CTIL_OPTS)
    list(APPEND CTIL ${CTIL_OPTS})
endif()
include(${CMAKE_CURRENT_LIST_DIR}/../caches.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../prefix.cmake)
file(MAKE_DIRECTORY ${OUT})
execute_process(COMMAND ${CTIL} --emit ${OUT}/options.c ${ctil_cache_args} -R unix,vulkan ${ctil_prefix} ${INPUT}
    ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit failed: ${err}")
endif()
set(flags -std=c99 -ffp-contract=off -O2 -Wall -Wextra -Werror -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter
    -Wno-unused-function -Wno-unused-but-set-variable ${cc_prefix})
xspe_cc_build(${OUT}/options
    FLAGS ${flags} -I${RT}/common -I${RT}/unix -I${RT}/vulkan -I${VKINC}
    SOURCES ${OUT}/options.c ${RT}/unix/unix.c ${RT}/unix/media.c ${RT}/unix/oss.c ${RT}/vulkan/vulkan.c
        ${RT}/vulkan/present.c
    LINK ${VKLIB} -lm -pthread)
set(failed "")
set(tail "; kit --help lists the options\n")

# refuse(NAME WANT ARG...): the binary run with ARG... writes nothing on stdout, the one line "kit: WANT; kit
# --help lists the options" on stderr, and exits with 2
function(refuse name want)
    execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=KIT_PRESENT_DUMP --unset=KIT_CONTROL_LOG ${OUT}/options ${ARGN}
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 2 OR NOT out STREQUAL "" OR NOT err STREQUAL "kit: ${want}${tail}")
        set(failed "${failed}\n  ${name} (${ARGN}): exit ${rc} (wanted 2), stdout [${out}] (wanted none), stderr [${err}], wanted [kit: ${want}${tail}]" PARENT_SCOPE)
    endif()
    message("${name}: ${err}")
endfunction()

refuse("an unknown option near one" "unknown option --bioses (did you mean --bios?)" --bioses x image)
refuse("a letter left out" "unknown option --hedless (did you mean --headless?)" --hedless image)
refuse("a letter left out, a long one" "unknown option --detrministic (did you mean --deterministic?)" --detrministic image)
refuse("a start of one" "unknown option --frame (did you mean --frames?)" --frame 3 image)
refuse("an unknown option near none" "unknown option --zzz" --zzz image)
refuse("an unknown option after the image" "unknown option --bogus" image --bogus)
refuse("a single dash" "unknown option -h" -h)
refuse("a shorthand the machine does not take"
    "--hdd (QEMU's shorthand for a hard disk) names nothing this machine has; its shorthands: --hda..--hdc, --bios, --cdrom"
    --hdd d.img image)
refuse("a shorthand of a kind the machine has none of"
    "--vgabios (QEMU's shorthand for the video card's option ROM image, QEMU's romfile=) names nothing this machine has; its shorthands: --hda..--hdc, --bios, --cdrom"
    --vgabios v.bin image)
refuse("an unknown option near only a refused shorthand" "unknown option --fdc" --fdc x image)
refuse("a shorthand with no path" "--hdb needs a value (FILE), and the command line ends after it" image --hdb)
refuse("not a number" "--frames needs a number, and was given 'abc'" --frames abc image)
refuse("a number with a wrong suffix" "--insns needs a number, and was given '5Q'" --insns 5Q image)
refuse("no number" "--frames needs a number, and the command line ends after it" image --frames)
refuse("no path" "--bios needs a value (FILE), and the command line ends after it" image --bios)
refuse("no value of one that repeats" "--root needs a value (DIR), and the command line ends after it" --root a image --root)
refuse("a value that the program refuses" "--root is taken twice at most, and was given again" --root a --root b --root c image)
refuse("no setting" "--fs-root needs a value (DIR), and the command line ends after it" image --fs-root)
refuse("no value of a platform setting's option" "--vk-device needs a value (N), and the command line ends after it"
    image --vk-device)
refuse("a platform setting's option near one" "unknown option --vk-devise (did you mean --vk-device?)" --vk-devise 1 image)
refuse("under a range" "--cpi takes 1 to 64, and was given 0" --cpi 0 image)
refuse("over a range" "--cpi takes 1 to 64, and was given 65" --cpi 65 image)
refuse("not of a list" "--rdram takes 4 or 8, and was given 5" --rdram 5 image)
refuse("a second image" "a second IMAGE, 'two', after 'one': one IMAGE is taken, and an option's value goes right after the option"
    --alpha one two)
refuse("no image" "no IMAGE given (kit [options] IMAGE)" --alpha)
refuse("no argument" "no IMAGE given (kit [options] IMAGE)")
refuse("the machine's own refusal" "--check compares what --alpha makes, and --alpha is not given" --check 3 image)
refuse("frames to dump and no presenter"
    "--dump-frames writes the frames the presenter shows, and --no-gpu opens none: no frame would be written"
    --no-gpu --dump-frames ${OUT}/frames image)
refuse("a word not among its words" "--shape takes round or square (default round), and was given 'oval'"
    --shape oval image)
refuse("a disk in place at the end" "--hda-rw needs a value (FILE), and the command line ends after it" image --hda-rw)
refuse("a word option at the end" "--shape needs round or square, and the command line ends after it" image --shape)
refuse("the shared --video-aspect, a word not this machine's" "--video-aspect takes 4:3 or 16:9 (default 4:3), and was given 'full'"
    --video-aspect full image)
refuse("--video-out, not auto" "--video-out takes auto (default auto), and was given '720p'" --video-out 720p image)
refuse("full screen headless" "--fullscreen fills the screen with the presenter's window, and --headless opens it offscreen"
    --fullscreen --headless image)
refuse("full screen and no presenter" "--fullscreen fills the screen with the presenter's window, and --no-gpu opens none"
    --fullscreen --no-gpu image)
refuse("--net, a word not among its words" "--net takes loop, off, lan or host (default loop), and was given 'wifi'"
    --net wifi image)
refuse("--net host in a build without the host's network"
    "--net host is the host's network, and this build has none (-DXSPE_NET_HOST=auto puts it in a build): loop or off"
    --no-gpu --net host image)
refuse("--net lan in a build without the host's network"
    "--net lan is the host's network, and this build has none (-DXSPE_NET_HOST=auto puts it in a build): loop or off"
    --no-gpu --net lan image)
# --explore in a build without the explore switch (this binary has no build model): refused with the switch, and
# --help does not name it (below), which is what the GUI's Explore tab reads
refuse("--explore in a build without it"
    "this kit was built without --explore (-DXSPE_WITH_EXPLORE=ON puts it in a build)" --explore prog.s)
refuse("a control log and no control mode"
    "--control-log logs the control mode's pad commands, and --control is not given: nothing would be logged"
    --no-gpu --control-log ${OUT}/control.log image)

# the values at a range's ends, and of a list, are taken
execute_process(COMMAND ${OUT}/options --no-gpu --frames 1 --cpi 64 --rdram 4 image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT out MATCHES "boot: cpi 64 rdram 4 shape 0 aspect 0 video-out 0 hd 0 0 0 rw 0 0 0 commit 0 0 cdrom 0\n" OR NOT err STREQUAL "")
    string(APPEND failed "\n  --cpi 64 --rdram 4: exit ${rc}, stderr [${err}]:\n${out}")
endif()

# shorthands: each of a run its element, one its variable (the arguments' indices); one the machine does not
# take refused by name, with what it is and the ones it takes, and never the option an unknown one is near
execute_process(COMMAND ${OUT}/options --no-gpu --frames 1 --hdc c.img --cdrom d.iso --hda a.img image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT out MATCHES "hd 8 0 4 rw 0 0 0 commit 0 0 cdrom 6\n")
    string(APPEND failed "\n  --hdc --cdrom --hda: exit ${rc}, stderr [${err}]:\n${out}")
endif()
# a disk written in place (:rw): NAME-rw sets the same element and its rw element; the plain name given after it
# takes the overlay again. --commit's NAME is the argument after it, left out before an option
execute_process(COMMAND ${OUT}/options --no-gpu --frames 1 --hdb-rw b.img --commit hdb --hdc-rw c.img --hdc c2.img image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT out MATCHES "hd 0 4 10 rw 0 1 0 commit 1 6 cdrom 0\n")
    string(APPEND failed "\n  --hdb-rw --commit hdb --hdc-rw --hdc: exit ${rc}, stderr [${err}]:\n${out}")
endif()
execute_process(COMMAND ${OUT}/options --no-gpu --frames 1 --commit --hda a.img image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT out MATCHES "hd 5 0 0 rw 0 0 0 commit 1 0 cdrom 0\n")
    string(APPEND failed "\n  --commit --hda: exit ${rc}, stderr [${err}]:\n${out}")
endif()
# an option that repeats: its function gets each value's index, in order, and other options may stand between
execute_process(COMMAND ${OUT}/options --no-gpu --frames 1 --root a --cpi 4 --root b image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT out MATCHES "\nroots 2 4 8\n")
    string(APPEND failed "\n  --root twice: exit ${rc}, stderr [${err}]:\n${out}")
endif()
# key commands in a pad script: host-key-event's events in order, the usage, bit 16 a press, the modifiers held in
# bits 24-31; type presses Shift where a US keyboard takes it
file(WRITE ${OUT}/keys.pad "0 type aB!\n1 keydown lctrl\n1 key c\n1 keyup lctrl\n")
execute_process(COMMAND ${CMAKE_COMMAND} -E env ${OUT}/options --no-gpu --frames 3 --pad-script ${OUT}/keys.pad image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
string(REGEX MATCHALL "key [0-9A-F]+" keys "${out}")
string(REPLACE ";" " " keys "${keys}")
set(want "key 00010004 key 00000004 key 020100E1 key 02010005 key 02000005 key 000000E1 key 020100E1 key 0201001E key 0200001E key 000000E1 key 010100E0 key 01010006 key 01000006 key 000000E0")
if(NOT rc EQUAL 0 OR NOT keys STREQUAL want)
    string(APPEND failed "\n  key commands: exit ${rc}, stderr [${err}], keys [${keys}], wanted [${want}]")
endif()

# a word: given, or its default; the environment's KIT_OPTTEST_SHAPE, KIT_VIDEO_ASPECT and KIT_NET set nothing
execute_process(COMMAND ${OUT}/options --no-gpu --frames 1 --shape square --video-aspect 16:9 --video-out auto image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT out MATCHES "shape 1 aspect 1 video-out 0 hd")
    string(APPEND failed "\n  --shape square --video-aspect 16:9: exit ${rc}, stderr [${err}]:\n${out}")
endif()
execute_process(COMMAND ${CMAKE_COMMAND} -E env KIT_OPTTEST_SHAPE=oval KIT_VIDEO_ASPECT=16:9 KIT_NET=host
    ${OUT}/options --no-gpu --frames 2 image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT out MATCHES "shape 0 aspect 0 video-out 0 hd" OR NOT out MATCHES "\nrun: network loop,")
    string(APPEND failed "\n  KIT_OPTTEST_SHAPE=oval KIT_VIDEO_ASPECT=16:9 KIT_NET=host, the defaults: exit ${rc}, stderr [${err}]:\n${out}")
endif()

# a setting's file that does not open is said, with the path, why, and what the run does without it
file(WRITE ${OUT}/pad.txt "press cross\nquit\n")
execute_process(COMMAND ${OUT}/options --no-gpu --control --control-log ${OUT}/no-such-folder/control.log image
    INPUT_FILE ${OUT}/pad.txt OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
set(want "kit: --control-log ${OUT}/no-such-folder/control.log: cannot open it (No such file or directory): the pad commands are not logged\n")
if(NOT rc EQUAL 0 OR NOT err STREQUAL "${want}")
    string(APPEND failed "\n  a control log that does not open: exit ${rc}, stderr [${err}], wanted [${want}]:\n${out}")
endif()
message("a control log that does not open: ${err}")

# --help: exit 0, on stdout, the build's line, the groups, a setting's variable beside its option
execute_process(COMMAND ${OUT}/options --help OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
foreach(want
        "^usage: kit [[]options[]] IMAGE\nthis build: machine none, mode none [(]the build's, -DXSPE_MODE; the machine's modes: none[)]\n"
        "\na run's first line says them, its CPU, its time and its scheduler: run: machine none, mode none; cpu interpreted [(]no recompiler in this build[)]; time paced; guest threads on the deterministic scheduler\n"
        "\n  mode: hle hooks [^\n]*, mle answers [^\n]*, lle runs [^\n]*\n  cpu: recompiled[^\n]*--interp[^\n]*\n  time: paced [(]the default[)][^\n]*deterministic [(]--deterministic[)][^\n]*\n  guest threads: "
        "\noptions of every machine:\n  --headless "
        "\n  --dump-frames DIR +headless: write each frame shown as DIR/frame-NNNNN.ppm [(]default: none written[)] [[]KIT_PRESENT_DUMP[]]\n"
        "\noptions of this machine:\n  --alpha +a flag\n  --cpi N +a number of a range [(]default 2[)]\n"
        "\n  --root DIR +one that repeats [(]repeatable[)]\n"
        "\n  --shape S +a word, round or square [(]default round[)]\n"
        "\n  --video-out MODE +the video modes the console offers the game[^\n]*[)]\n"
        "\n  --record FILE +a setting of this machine [(]default: none[)] [[]KIT_OPTTEST_RECORD[]]\n"
        "\noptions of the platform [(]settings its resolutes read[)]:\n"
        "\n  --vk-device N +the Vulkan physical device by index[^\n]* [[]KIT_VK_DEVICE[]]\n")
    if(NOT out MATCHES "${want}")
        string(APPEND failed "\n  --help has no match of [${want}]")
    endif()
endforeach()
foreach(dead "KIT_INPUT " "KIT_DX12_ADAPTER" "KIT_MTL_DEVICE" "KIT_AMDGPU_DEVICE" "KIT_ASIO_DRIVER" "KIT_WL_LEASE" "KIT_JOY ")
    if(out MATCHES "${dead}")
        string(APPEND failed "\n  --help lists inactive/dead setting [${dead}]")
    endif()
endforeach()
if(NOT rc EQUAL 0 OR NOT err STREQUAL "")
    string(APPEND failed "\n  --help: exit ${rc} (wanted 0), stderr [${err}]")
endif()
if(out MATCHES "--explore")
    string(APPEND failed "\n  --help names --explore, and this build has no explore switch")
endif()
if(failed)
    string(APPEND failed "\n  --help said:\n${out}")
endif()

# a run's first line: the build's machine and mode, its CPU, the run's time and scheduler; none at --log 0
foreach(case "paced||time paced" "deterministic|--deterministic|time deterministic" "interp|--interp|time paced")
    string(REPLACE "|" ";" parts "${case}")
    list(GET parts 0 name)
    list(GET parts 1 arg)
    list(GET parts 2 time)
    execute_process(COMMAND ${OUT}/options --no-gpu --frames 2 ${arg} image
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    set(line "run: machine none, mode none; cpu interpreted (no recompiler in this build); ${time}; guest threads on the deterministic scheduler\n")
    string(FIND "${out}" "${line}" at)
    if(NOT rc EQUAL 0 OR NOT at EQUAL 0)
        string(APPEND failed "\n  ${name}: exit ${rc}; the output does not start with [${line}]:\n${out}${err}")
    endif()
    message("${name}: ${out}")
endforeach()
# a run's second line: the network the console has, loop by default, off by --net
foreach(case "loop||" "off|--net,off|")
    string(REPLACE "|" ";" parts "${case}")
    list(GET parts 0 name)
    list(GET parts 1 arg)
    string(REPLACE "," ";" arg "${arg}")
    if(name MATCHES "^off")
        set(line "\nrun: network off, no socket opens (--net: loop, off)\n")
    else()
        set(line "\nrun: network loop, the console's loopback alone (--net: loop, off)\n")
    endif()
    execute_process(COMMAND ${OUT}/options --no-gpu --frames 2 ${arg} image
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    string(FIND "${out}" "${line}" at)
    string(FIND "${out}" "\n" first)
    if(NOT rc EQUAL 0 OR NOT at EQUAL first)
        string(APPEND failed "\n  the network, ${name}: exit ${rc}; the second line is not [${line}]:\n${out}${err}")
    endif()
    message("the network, ${name}: ${line}")
endforeach()
execute_process(COMMAND ${OUT}/options --no-gpu --frames 2 --log 0 image
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR out MATCHES "run: machine")
    string(APPEND failed "\n  --log 0: exit ${rc}, and the mode line is there:\n${out}${err}")
endif()
if(failed)
    message(FATAL_ERROR "the command line:${failed}")
endif()
message("the command line: 40 refusals, the words with no setting of the environment, --help and the mode line as wanted")
