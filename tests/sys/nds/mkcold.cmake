# SPDX-License-Identifier: GPL-3.0-or-later
# nds_cold_boot's images, made from this directory's assembly (nothing of a console's): the two BIOSes bios9.s
# (ARMv5TE) and bios7.s (ARMv4T) and the firmware firm.s, each its text section at the size of the console's.
# The firmware's user settings carry a CRC-16 (mkcard.cmake's) over their first 70h bytes: firm.s is assembled with
# CRCs 0, they are worked out here, then again with them. firm.bin's second copy is newer with a broken CRC,
# firm2.bin's first copy is erased, firm0.bin has no right CRC.
# -DMC= -DOBJCOPY= -DSRC= -DOUT=: OUT/bios9.bin, OUT/bios7.bin, OUT/firm.bin, OUT/firm2.bin, OUT/firm0.bin,
# OUT/fwset.bin, OUT/fwoff.bin.
cmake_minimum_required(VERSION 3.28)
function(run)
    execute_process(COMMAND ${ARGN} RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN}: ${rc}\n${out}${err}")
    endif()
endfunction()
file(MAKE_DIRECTORY ${OUT})
function(firm name newer crc0 crc1)
    run(${MC} --triple=armv4t-none-eabi -filetype=obj --defsym=NEWER=${newer} --defsym=CRC0=${crc0}
        --defsym=CRC1=${crc1} -o ${OUT}/${name}.o ${SRC}/firm.s)
    run(${OBJCOPY} -O binary --only-section=.text ${OUT}/${name}.o ${OUT}/${name}.bin)
endfunction()
function(crc_of var name at)
    math(EXPR at "${at}")     # file(READ) takes no hexadecimal
    file(READ ${OUT}/${name}.bin hex OFFSET ${at} LIMIT 112 HEX)
    set(crc 65535)
    foreach(i RANGE 0 222 2)
        string(SUBSTRING "${hex}" ${i} 2 b)
        math(EXPR crc "${crc} ^ 0x${b}")
        foreach(bit RANGE 7)
            math(EXPR low "${crc} & 1")
            math(EXPR crc "${crc} >> 1")
            if(low)
                math(EXPR crc "${crc} ^ 0xA001")
            endif()
        endforeach()
    endforeach()
    set(${var} ${crc} PARENT_SCOPE)
endfunction()
firm(firm0 0 0 0)
crc_of(good firm0 0x3FE00)
crc_of(broken firm0 0x3FF00)
math(EXPR broken "${broken} ^ 1")
firm(firm 0 ${good} ${broken})
firm(firm2 1 0 0)
crc_of(good firm2 0x3FF00)
firm(firm2 1 0 ${good})

foreach(p bios9:armv5te bios7:armv4t)
    string(REPLACE ":" ";" p ${p})
    list(GET p 0 src)
    list(GET p 1 arch)
    run(${MC} --triple=${arch}-none-eabi -filetype=obj -o ${OUT}/${src}.o ${SRC}/${src}.s)
    run(${OBJCOPY} -O binary --only-section=.text ${OUT}/${src}.o ${OUT}/${src}.bin)
endforeach()
# nds_cold_settings' ARM7 BIOS (fwset7.s): fwoff turns the power off at its end, fwset does not
foreach(p fwset:0 fwoff:1)
    string(REPLACE ":" ";" p ${p})
    list(GET p 0 name)
    list(GET p 1 off)
    run(${MC} --triple=armv4t-none-eabi -filetype=obj --defsym=OFF=${off} -o ${OUT}/${name}.o ${SRC}/fwset7.s)
    run(${OBJCOPY} -O binary --only-section=.text ${OUT}/${name}.o ${OUT}/${name}.bin)
endforeach()
file(WRITE ${OUT}/short.nds "no card\n\n")
