;;;; package.lisp - the ISA.GS package: the PS2's Graphics Synthesizer, its registers as an ISA, GIF packets, local memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.gs
  (:use :cl :core)
  (:export
    ;; the machine (state.lisp)
    #:gsm #:make-gsm #:gsm-mem #:gsm-reg #:gsm-priv #:gsm-gfx #:gsm-csr #:gsm-imr #:gsm-draws #:gsm-pixels
    #:gsm-prims #:gsm-xfers #:gsm-events #:gsm-unknown #:gs-reset #:gsf #:+gs-words+
    #:gs-written #:gs-transfer-begun #:gs-transfer-word #:gs-reading #:gs-drawn-elsewhere #:gs-traced #:gsm-clut
    #:gs-clut-loaded-elsewhere #:gs-clut-wanted #:gs-clut-back
    #:+psmct32+ #:+psmct24+ #:+psmct16+ #:+psmct16s+ #:+psmt8+ #:+psmt4+ #:+psmt8h+ #:+psmt4hl+
    #:+psmt4hh+ #:+psmz32+ #:+psmz24+ #:+psmz16+ #:+psmz16s+
    ;; local memory (lmem.lisp)
    #:gs-read-pixel #:gs-write-pixel #:gs-psm-bits
    #:gs-mem-read8 #:gs-mem-write8 #:gs-color32
    #:gs-page-h #:gs-pages-of #:gs-page-mark #:gs-pages-clear #:gs-absdiff
    ;; registers (regs.lisp): the ISA
    #:defgsreg #:gs-write #:gs-reg-name #:gs-reg-addresses #:gs-reg-fields
    ;; drawing (draw.lisp)
    #:gs-kick #:gs-draw-prim
    #:gs-psm-of #:gs-compare-code #:gs-wrap-code #:gs-written-bits
    #:gs-clamp-texel #:gs-texel-wrap #:gs-texel-floor16 #:gs-texel-set
    #:gs-prim-box #:gs-band-pages-meet-p
    ;; transfers (xfer.lisp)
    #:gs-hwreg #:gs-xfer-read #:gsm-xfer-dir #:gsm-xfer-there
    #:gs-span-alone-p #:gs-xfer-alone-p
    ;; GIF packets (gif.lisp)
    #:gif #:make-gif #:gif-qword #:gif-reset #:gif-idle-p #:gif-eop #:gif-tags
    ;; privileged registers, the display (priv.lisp)
    #:gs-priv-write #:gs-priv-read #:gs-vsync #:gs-interrupt-p #:gs-display-size #:gs-display-pixel
    #:gs-display-halves #:gs-display-field #:gs-display-row
    #:+gs-csr-signal+ #:+gs-csr-finish+ #:+gs-csr-vsint+))
