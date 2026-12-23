;;;; dev.lisp - the GameCube's devices on hand-made cases: PI, VI's timing and interrupts, EXI's IPL device, SI, the DSP's interface and ARAM, AI, DI.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case drives the registers through the physical map (gc-read32,
;;;; gc-write32: src/sys/gc/bus.lisp) as a program would, the machine's
;;;; events run by hand where time passes, and prints what the registers
;;;; give; each value is checked by hand in the comment beside the case
;;;; (the registers' fields: the files of src/sys/gc).

(in-package :sys.gc)

(defun w32 (pa v) (gc-write32 pa v))
(defun r32 (pa) (gc-read32 pa))
(defun w16 (pa v) (gc-write16 pa v))
(defun r16 (pa) (gc-read16 pa))

;; pass N core cycles, the events due run
(defun pass (n)
  (setq *now* (+ *now* n))
  (when (>= *now* *next-event*) (run-events)))

(gc-reset)

;; PI after the IPL: the reset switch's state (not pressed) and VI's cause; a write of the
;; cause clears what it names but the switch's state; the Flipper's revision
(format t "pi: cause ~8,'0X mask ~8,'0X rev ~8,'0X" (r32 #x0C003000) (r32 #x0C003004) (r32 #x0C00302C))
(w32 #x0C003000 #xFFFFFFFF)
(format t ", cause after a write of all ones ~8,'0X~%" (r32 #x0C003000))

;; VI after the IPL (NTSC, 54 MHz): 525 half-lines a field, a half-line 18 x 429 = 7722 cycles;
;; the 27 MHz clock doubles it; the beam's line after 10 half-lines is 1 + 10 / 2 = 6
(format t "vi: half-lines ~D + ~D, ~D cycles each" (vi-half-lines-odd) (vi-half-lines-even) (vi-ticks-per-half-line))
(w16 #x0C00206C 0)
(format t ", at 27 MHz ~D~%" (vi-ticks-per-half-line))
(dotimes (i 10) (pass (vi-ticks-per-half-line)))
(format t "vi: after 10 half-lines the beam's line ~D, half-line ~D~%" (r16 #x0C00202C) *vi-half-line*)

;; DI1 at line 8 with its mask: its status set when the count reaches half-line 14 (1 + 14 / 2 = 8,
;; HCT 1 <= HLW: the line's first half); the VI's cause in PI; cleared by writing the status 0
(w32 #x0C002034 (logior #x10000000 (ash 8 16) 1))
(w32 #x0C002030 0)
(dotimes (i 4) (pass (vi-ticks-per-half-line)))
(format t "vi: DI1 ~8,'0X at half-line ~D, PI cause ~8,'0X" (r32 #x0C002034) *vi-half-line* (r32 #x0C003000))
(w16 #x0C002034 (logand (r16 #x0C002034) #x7FFF))
(format t "; cleared: DI1 ~8,'0X PI cause ~8,'0X~%" (r32 #x0C002034) (r32 #x0C003000))

;; the fields: a picture's registers set (640 x 480 interlaced, like libogc's NTSC 480i): ACV 240,
;; EQU 6, odd PRB 24 PSB 3, even PRB 25 PSB 2: 18 + 24 + 480 + 3 = 525 and 18 + 25 + 480 + 2 = 525
;; half-lines; WPL 40 (640 pixels), STD 80 (a field's lines 2560 bytes apart), the XFB at 100000h
(w16 #x0C002000 (logior (ash 240 4) 6))
(w32 #x0C00200C (logior (ash 3 16) 24))
(w32 #x0C002010 (logior (ash 2 16) 25))
(w32 #x0C00201C (logior #x10000000 (ash #x100000 -5)))
(w32 #x0C002024 (ash (+ #x100000 1280) -5))
(w16 #x0C002048 (logior (ash 40 8) 80))
(setq *frames* 0)
(dotimes (i 1050) (pass (vi-ticks-per-half-line)))
(format t "vi: 1050 half-lines: ~D fields; picture ~D x ~D, interlaced ~A, XFB ~8,'0X and ~8,'0X~%"
        *frames* (logand (xfb-picture-size) #xFFFF) (ash (xfb-picture-size) -16) (if (vi-interlaced-p) "yes" "no")
        (vi-xfb-address 0) (vi-xfb-address 1))

;; the XFB's pixels: white, red, green and blue (Y Cb Y Cr) worked out by hand from the 8-bit
;; BT.601 inverse (present.lisp): white FFFFFFFF, red FF0000FF, green 00FF01FF, blue 0000FFFF; the
;; second line is the bottom field's first (BFBL)
(mem-write 32 #x100000 #xEB80EB80)
(mem-write 32 #x100004 #x515A51F0)
(mem-write 32 #x100008 #x91369122)
(mem-write 32 #x10000C #x29F0296E)
(mem-write 32 (+ #x100000 1280) #x515A51F0)
(format t "xfb: ~8,'0X ~8,'0X ~8,'0X ~8,'0X ~8,'0X, line 1 ~8,'0X~%" (xfb-pixel 0 0) (xfb-pixel 1 0)
        (xfb-pixel 2 0) (xfb-pixel 4 0) (xfb-pixel 6 0) (xfb-pixel 0 1))

;; EXI: the IPL device (channel 0, CS bit 8). The SRAM's first word, its checksums: 002C and FFD0;
;; the RTC at time 0 reads 2026-01-01, 30E87580h s after 2000; TCINT set, its line with TCINTMASK; the UART prints a line
(defun exi-imm (data len rw)
  "an immediate transfer on channel 0 -> DATA after it"
  (w32 #x0C006810 data)
  (w32 #x0C00680C (logior 1 (ash rw 2) (ash (- len 1) 4)))
  (r32 #x0C006810))
(gc-reset)
(w32 #x0C006800 (logior #x100 4))                     ; CS device 1, TCINTMASK
(exi-imm #x20000100 4 1)
(format t "exi: SRAM ~8,'0X" (exi-imm 0 4 0))
(w32 #x0C006800 4)
(w32 #x0C006800 (logior #x100 4))
(exi-imm #x20000000 4 1)
(format t ", RTC ~8,'0X, CSR ~8,'0X, PI cause ~8,'0X~%" (exi-imm 0 4 0) (r32 #x0C006800) (r32 #x0C003000))
(w32 #x0C006800 (logior 8 4))                         ; TCINT cleared, deselected
(w32 #x0C006800 (logior #x100 4))
(exi-imm #xA0010000 4 1)
(exi-imm #x68690A00 3 1)                              ; "hi\n"
(w32 #x0C006800 0)
(format t "exi: after the UART, CSR ~8,'0X, slot A's EXT ~D, UART bytes ~D~%" (r32 #x0C006800)
        (ldb (byte 1 12) (r32 #x0C006800)) *uart-bytes*)
;; the UART's bytes are one stream: "one " in a transfer and "line\n" in the next, each with its
;; command, are one line ("exi uart: one line"), 12 bytes in all
(w32 #x0C006800 (logior #x100 4))
(exi-imm #xA0010000 4 1)
(exi-imm #x6F6E6520 4 1)                              ; "one "
(w32 #x0C006800 0)
(w32 #x0C006800 (logior #x100 4))
(exi-imm #xA0010000 4 1)
(exi-imm #x6C696E65 4 1)                              ; "line"
(exi-imm #x0A000000 1 1)                              ; "\n"
(w32 #x0C006800 0)
(format t "exi: two transfers, UART bytes ~D~%" *uart-bytes*)
;; a line of 256 bytes (A to P, sixteen times over) is said in two: its first 255 bytes, then the
;; last "P" with the newline; none lost, 12 + 257 = 269 bytes in all
(w32 #x0C006800 (logior #x100 4))
(exi-imm #xA0010000 4 1)
(dotimes (i 64) (exi-imm (+ #x41424344 (* #x04040404 (mod i 4))) 4 1))
(exi-imm #x0A000000 1 1)
(w32 #x0C006800 0)
(format t "exi: a long line, UART bytes ~D~%" *uart-bytes*)
;; "a" CR LF, LF, "b" CR: three lines, the second empty (CR LF ends one line), 269 + 6 = 275 bytes
(w32 #x0C006800 (logior #x100 4))
(exi-imm #xA0010000 4 1)
(exi-imm #x610D0A0A 4 1)
(exi-imm #x620D0000 2 1)
(w32 #x0C006800 0)
(format t "exi: line ends, UART bytes ~D~%" *uart-bytes*)

;; SI: the type of channel 0's controller (09 00 00), channel 1 has none (COMERR, NOREP1); the
;; poll with EN0 at a field's end: RDST0, INBUFH buttons 0 with PAD_USE_ORIGIN, the stick centred
;; (00 80 80 80), a read clears RDST0
(gc-reset)
(w32 #x0C006480 #x00000000)
(w32 #x0C006434 (logior 1 (ash 3 8) (ash 1 16)))      ; channel 0, out 1 byte, in 3
(format t "si: type ~8,'0X, CSR ~8,'0X" (r32 #x0C006480) (r32 #x0C006434))
(w32 #x0C006434 (logior 1 2 (ash 3 8) (ash 1 16) (ash 1 31)))
(format t "; channel 1: CSR ~8,'0X SR ~8,'0X~%" (r32 #x0C006434) (r32 #x0C006438))
(w32 #x0C006400 #x00400300)
(w32 #x0C006430 #x80)
(vi-field-done 0)
(format t "si: SR ~8,'0X, INBUF ~8,'0X ~8,'0X, SR after the read ~8,'0X~%" (r32 #x0C006438) (r32 #x0C006404)
        (r32 #x0C006408) (r32 #x0C006438))

;; the DSP's interface: DSPInit cleared with HALT set gives DSPInitCode (bit 10) for 130 time base
;; ticks; HALT cleared, the init microcode's mail 80544348 (bit 15 of the high half: there); its
;; low half's read takes it
(gc-reset)
(w16 #x0C00500A (logior 4 0))
(format t "dsp: control ~4,'0X" (r16 #x0C00500A))
(pass (* 12 131))
(format t ", 131 ticks later ~4,'0X" (r16 #x0C00500A))
(w16 #x0C00500A 0)
(format t "; mail ~4,'0X ~4,'0X, then ~4,'0X~%" (r16 #x0C005004) (r16 #x0C005006) (r16 #x0C005004))

;; ARAM's mode register reads its ready bit (0) set after power on: 0001
(format t "aram: mode ~4,'0X~%" (r16 #x0C005016))
;; ARAM: 64 bytes from MEM1 at 1000h to ARAM 400h and back to 2000h: the same bytes; the DMA busy
;; (bit 9) until its end, then ARINT (bit 5), with ARINTMASK the DSP's cause in PI
(dotimes (i 16) (mem-write 32 (+ #x1000 (* 4 i)) (* #x01010101 (+ i 1))))
(w16 #x0C00500A #x40)
(w32 #x0C005020 #x1000) (w32 #x0C005024 #x400) (w32 #x0C005028 64)
(format t "aram: control ~4,'0X" (r16 #x0C00500A))
(pass 64)
(format t ", 64 cycles later ~4,'0X, PI cause ~8,'0X" (r16 #x0C00500A) (r32 #x0C003000))
(w16 #x0C00500A #x60)
(w32 #x0C005020 #x2000) (w32 #x0C005024 #x400) (w32 #x0C005028 (logior #x80000000 64))
(pass 64)
(format t "; back: ~8,'0X ~8,'0X ~8,'0X~%" (r32 #x2000) (r32 #x2004) (r32 #x203C))

;; AI: the stream at 48 kHz for a second of the machine counts 48000 samples; AIIT at 4800 raises
;; AIINT (bit 3) a tenth of a second in
(gc-reset)
(w32 #x0C006C0C 4800)
(w32 #x0C006C00 (logior 1 2 4))
(pass (floor +cpu-hz+ 10))
(format t "ai: control ~8,'0X after 0.1 s" (r32 #x0C006C00))
(pass (- +cpu-hz+ (floor +cpu-hz+ 10)))
(format t ", count ~D after 1 s~%" (r32 #x0C006C08))

;; DI: the cover open, no disc
(format t "di: cover ~8,'0X~%" (r32 #x0C006004))

;; what no device describes: said once, it reads 0
(format t "unknown: ~8,'0X ~8,'0X, unmapped ~D~%" (r32 #x0C007000) (r32 #x0C007000) *gc-unmapped*)
