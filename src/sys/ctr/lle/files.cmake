# SPDX-License-Identifier: GPL-3.0-or-later

foreach(_f package.lisp state.lisp cfg.lisp irq.lisp pxi.lisp crypto.lisp dsp.lisp tmio.lisp io.lisp bus.lisp openrom.lisp boot.lisp loop.lisp)
  list(APPEND XSPE_LISP "${CMAKE_CURRENT_LIST_DIR}/${_f}")
endforeach()
