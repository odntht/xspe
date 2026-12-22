# SPDX-License-Identifier: GPL-3.0-or-later
# The HLE firmware, in load order; dispatch.lisp must stay last. The thread
# machinery (src/core/sched) comes first, in XSPE_LV2 with LV2's own files.
include(${CMAKE_CURRENT_LIST_DIR}/../../../core/sched/files.cmake)
# LV2's calls as a kit that runs on LV2 has them too
include(${CMAKE_CURRENT_LIST_DIR}/../../../os/lv2/files.cmake)
# the PS3's start state first (../start.lisp): thread.lisp's PPU-START-VALUE reads it as it expands
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/../start.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nid.lisp
    ${CMAKE_CURRENT_LIST_DIR}/abi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/error.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/alloc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/lv2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/thread.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sync.lisp
    ${CMAKE_CURRENT_LIST_DIR}/event.lisp
    ${CMAKE_CURRENT_LIST_DIR}/timer.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mmapper.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pgfault.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prx4user.lisp
    ${CMAKE_CURRENT_LIST_DIR}/timeline.lisp
    ${CMAKE_CURRENT_LIST_DIR}/watch.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sysutil.lisp
    ${CMAKE_CURRENT_LIST_DIR}/msgdlg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vidout.lisp
    ${CMAKE_CURRENT_LIST_DIR}/osk.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pad.lisp
    ${CMAKE_CURRENT_LIST_DIR}/kbmouse.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gcmsys.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fsdir.lisp
    ${XSPE_PS3_FONT_LISP}
    ${CMAKE_CURRENT_LIST_DIR}/flash.lisp
    ${CMAKE_CURRENT_LIST_DIR}/game.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audio.lisp
    ${CMAKE_CURRENT_LIST_DIR}/avconf.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sync2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/savedata.lisp
    ${CMAKE_CURRENT_LIST_DIR}/trophy.lisp
    ${CMAKE_CURRENT_LIST_DIR}/imgdec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pngdec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/jpgdec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rtc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/net.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nodevice.lisp
    ${CMAKE_CURRENT_LIST_DIR}/np.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/codec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spurs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spurswkl.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spursjob.lisp
    ${CMAKE_CURRENT_LIST_DIR}/csync.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prx.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sputhr.lisp
    ${CMAKE_CURRENT_LIST_DIR}/linelog.lisp
    ${CMAKE_CURRENT_LIST_DIR}/proc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/plat.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sail.lisp
    ${CMAKE_CURRENT_LIST_DIR}/font.lisp
    ${CMAKE_CURRENT_LIST_DIR}/resc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vsh.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dispatch.lisp)
