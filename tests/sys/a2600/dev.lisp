;;;; dev.lisp - the Atari 2600's hardware on hand-made cases: the decode and its mirrors, the floating bus, the RIOT, the input ports, WSYNC and the frame.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case is a small program assembled by the description's own assembler
;;;; (src/isa/m6502/asm.lisp) into a cartridge image this file makes, or the
;;;; machine's bus cycles made straight from here: no game, no cartridge of one
;;;; (docs/tests.md). Each line says "ok" or what it got and expected: the
;;;; golden file tests/golden/a2600_dev.out is every line "ok".
;;;;
;;;; The values the checks hold are the sources' own worked examples ([SPG],
;;;; [MCS6532], [VCSFACTS] riot.md, tia.md and bus.md) where they give them,
;;;; and this description's choices (src/sys/a2600/README.md, "Choices") where
;;;; they do not.

(in-package :sys.a2600)

(defparameter *fails* 0)

(defun check (what got expected)
  (if (eql got expected)
      (format t "~A: ok~%" what)
      (progn (setq *fails* (+ *fails* 1))
             (format t "~A: BAD, got ~X expected ~X~%" what got expected))))

;;; ---- the programs and their images (compile-time Common Lisp, docs/lisp.md) ---------------------

(defconstant +img-max+ 64 "the bytes of a hand-made image the cases put on a board")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun asm-image (program)
    "PROGRAM for the 6507 at $1000, as an image of +IMG-MAX+ bytes padded with zeros"
    (let ((b (m6502-assemble :mos6507 program #x1000)))
      (let ((a (make-array +img-max+ :element-type '(unsigned-byte 8) :initial-element 0)))
        (dotimes (i (min +img-max+ (length b)))
          (setf (aref a i) (nth i b)))
        a)))

  (defparameter *prog-boot* '((lda :abs #x1234) (sta :abs #x00A0) spin (jmp :abs spin)))
  (defparameter *prog-2k* '((lda :imm #x99) (sta :abs #x00B0) spin (jmp :abs spin)))
  (defparameter *prog-spin* '((jmp :abs #x1000)))
  (defparameter *prog-vsync* '((lda :imm #x02) (sta :abs #x0000) (lda :imm #x00) (sta :abs #x0000)
                               spin (jmp :abs spin)))
  ;; the stack page's mirror: a push with a low stack pointer writes a TIA register (the
  ;; suite's cpu/stack-aliases-tia; CLEAN_START strokes RSYNC through these mirrors)
  (defparameter *prog-push* '((lda :imm #x5A) (ldx :imm #x20) (txs :imp) (pha :imp)
                             (ldx :imm #xA0) (txs :imp) (pha :imp)
                             spin (jmp :abs spin)))

  (defparameter *prog-button*
    '((lda :imm #x40) (sta :abs #x0001)        ; VBLANK D6: the latches on
      loop (lda :abs #x000C) (sta :abs #x0080) ; INPT4 -> $0080
      (jmp :abs loop)))
  (defparameter *img-button* (asm-image *prog-button*))

  (defun sync-prog (n form)
    "a program that arms TIM1T, strokes WSYNC N times with FORM (a quoted symbol, sta or inc)
     and reads the timer's count into $0080: each strobe costs one line, so the count falls
     76 for each one (the suite's cpu/rmw-wsync way)"
    (let ((p '((lda :imm #x01) (sta :abs #x0294))))
      (dotimes (i n)
        (setq p (append p (list (if (eq form 'inc) '(inc :abs #x0002) '(sta :abs #x0002))))))
      (append p (list '(lda :abs #x0284) '(sta :abs #x0080) 'spin '(jmp :abs spin)))))

  (defparameter *img-boot* (asm-image *prog-boot*))
  (defparameter *img-2k* (asm-image *prog-2k*))
  (defparameter *img-spin* (asm-image *prog-spin*))
  (defparameter *img-vsync* (asm-image *prog-vsync*))
  (defparameter *img-push* (asm-image *prog-push*))
  (defparameter *img-sync-sta-1* (asm-image (sync-prog 1 'sta)))
  (defparameter *img-sync-sta-2* (asm-image (sync-prog 2 'sta)))
  (defparameter *img-sync-sta-3* (asm-image (sync-prog 3 'sta)))
  (defparameter *img-sync-inc-1* (asm-image (sync-prog 1 'inc)))
  (defparameter *img-sync-inc-2* (asm-image (sync-prog 2 'inc))))

(declaim (type (simple-array (unsigned-byte 8) (64)) *img-button* *img-boot* *img-2k*
                *img-spin* *img-vsync* *img-push* *img-sync-sta-1* *img-sync-sta-2*
                *img-sync-sta-3* *img-sync-inc-1* *img-sync-inc-2*))

;;; ---- the machine and its images -------------------------------------------------------------------

(defconstant +img-2k+ 2048)
(defconstant +img-4k+ 4096)

(defun put-image (kind bytes entry)
  "a board of KIND (1 a 2 KiB board, 2 a 4 KiB one) with IMAGE at the window's first byte and
   ENTRY as the image's reset vector, in guest memory at +CART-BASE+"
  (declare (type u8 kind) (type (simple-array (unsigned-byte 8) (64)) bytes) (type u32 entry))
  (let ((n (if (= kind +cart-2k+) +img-2k+ +img-4k+)))
    (declare (type u32 n))
    (host-mem-zero +cart-base+ n)
    (dotimes (i +img-max+) (mem-write 8 (+ +cart-base+ i) (aref bytes i)))
    (mem-write 8 (+ +cart-base+ (- n 4)) (logand entry #xFF))
    (mem-write 8 (+ +cart-base+ (- n 3)) (logand (ash entry -8) #xFF)))
  nil)

(defun boot-image (kind image)
  "put IMAGE on a board of KIND, power on and boot it: the machine's cycles after the reset
   sequence's seven"
  (declare (type u8 kind) (type (simple-array (unsigned-byte 8) (64)) image))
  (put-image kind image #x1000)
  (a2600-power-on)
  (setq *cart-kind* kind)
  (a2600-reset)
  (a2600-step *cpu*)
  *cycles*)

(defun read-cycle (a)
  "a read cycle at the 13-bit bus address A, with the bus residue as it stands"
  (declare (type u16 a))
  (m6502-bus-read8 a))

(defun step-frames (n)
  "run the machine until N frames have ended (the frame count from here)"
  (declare (type u32 n))
  (let ((to (+ *frames* n)) (cpu *cpu*))
    (declare (type u64 to) (type m6502 cpu))
    (loop until (>= *frames* to) do (a2600-step cpu)))
  nil)

(defun advance-cycles (n)
  "the machine's clock N CPU cycles on"
  (declare (type u32 n))
  (dotimes (i n) (a2600-cycle))
  nil)

;;; ---- the decode and its mirrors ----------------------------------------------------------------------

(defun test-cart-boards ()
  "the boards: a plain 2 KiB board answers twice, and a CV board's RAM answers through its
   split ports"
  (let ((img (asm-image *prog-2k*)))
    (declare (type (simple-array (unsigned-byte 8) (64)) img))
    ;; a plain 2 KiB board: A11 does not reach the ROM, so the window answers twice
    (put-image +cart-2k+ img #x1000)
    (a2600-power-on)
    (setq *cart-kind* +cart-2k+)
    (check "a 2 KiB board: the window's first byte and the upper half's are one"
           (cart-byte #x1000) (cart-byte #x1800))
    ;; the CV board: its ROM is the window's upper half, and its RAM its lower half
    (put-image +cart-cv+ img #x1800)
    (a2600-power-on)
    (setq *cart-kind* +cart-cv+)
    (check "the CV board: the window's upper half is the image"
           (cart-byte #x1800) (aref img 0))
    (check "the CV board: the lower half starts zeroed"
           (cart-byte #x1000) 0)
    ;; the write port's store and the read port's load reach the same cell
    (cart-write #x1400 #xA5)                 ; write port, cell 0
    (cart-write #x1401 #x3C)                 ; write port, cell 1
    (check "the CV board: a write port's store reads back at the read port"
           (cart-byte #x1000) #xA5)
    (check "the CV board: the offset is the same on both ports"
           (cart-byte #x1001) #x3C)
    (check "the CV board: the last cell is the window's top"
           (progn (cart-write #x17FF #x5A) (cart-byte #x13FF)) #x5A)
    ;; a load of the write port takes the access for a store of the bus residue
    (setq *residue* #xF4)
    (cart-byte #x1400)                      ; a load of the write port: a store of $F4
    (check "the CV board: a load of the write port latches the bus residue"
           (cart-byte #x1000) #xF4)
    (setq *residue* #x3C)
    (check "the CV board: the residue is what the destructive load returns"
           (cart-byte #x1400) #x3C)
    ;; a destructive load above cell 255 reaches its own cell (not truncated to 8 bits)
    (setq *residue* #x9B)
    (cart-byte #x17FF)
    (check "the CV board: a destructive load at $17FF latches cell 1023"
           (cart-byte #x13FF) #x9B)
    ;; a write to the read port does nothing
    (cart-write #x1000 #xEE)
    (check "the CV board: a write to the read port leaves the cell"
           (cart-byte #x1000) #x3C)
    (setq *cart-kind* +cart-none+)))

(defun test-decode ()
  (let ((n (boot-image +cart-4k+ *img-boot*)))
    (check "4 KiB boot: at the reset vector" (m6502-pc *cpu*) #x1000)
    (check "4 KiB boot: the reset's seven cycles" n 7)
    (check "the window's first byte is the image's" (cart-byte #x1000) (mem-read 8 +cart-base+))
    ;; the TIA's write registers use A0 to A5, so $40 to $7F is the same register
    (m6502-bus-write8 #x0142 #x00)               ; VBLANK through the mirror
    (check "a TIA write at $0142 is VBLANK at $01" (aref *tia-r* 1) #x00)
    (m6502-bus-write8 #x0041 #x80)               ; VBLANK at $01, dumping the paddle ports
    (advance-cycles 1)                          ; the VBLANK register commits a clock later
    (check "a TIA write at $0041 is VBLANK at $01" (aref *tia-r* 1) #x80)
    (m6502-bus-write8 #x0141 #x00)
    ;; the RIOT's RAM: $0080 and $0180 are the same 128 bytes (the stack page's word)
    (m6502-bus-write8 #x0080 #x5A)
    (check "a write at $0080 reads back at $0180" (read-cycle #x0180) #x5A)
    (m6502-bus-write8 #x0181 #xA5)
    (check "a write at $0181 reads back at $0081" (read-cycle #x0081) #xA5)
    (m6502-bus-write8 #x0482 #x3C)
    (check "a write at $0482 reads back at $0082" (read-cycle #x0082) #x3C)
    (m6502-bus-write8 #x0D83 #x99)
    (check "a write at $0D83 reads back at $0083" (read-cycle #x0083) #x99)
    ;; the RIOT's registers: A8 is decoded by nothing, and A5 and A6 are not the chip's
    (m6502-bus-write8 #x0281 #xFF)               ; SWACNT: port A all outputs
    (m6502-bus-write8 #x0280 #x00)               ; SWCHA
    (check "SWCHA at $0380 (A8 ignored)" (read-cycle #x0380) #x00)
    (m6502-bus-write8 #x0280 #xF0)
    (check "SWCHA at $02A0 (A5 not the chip's)" (read-cycle #x02A0) #xF0)
    (m6502-bus-write8 #x0296 #x63)               ; TIM64T
    (check "INTIM at $02B6 (A5 not the chip's)" (read-cycle #x02B6) (read-cycle #x0284))
    (m6502-bus-write8 #x0297 #x7F)               ; T1024T
    (check "a read at $0296 (TIM64T's address) is the timer read (A0 0)"
           (read-cycle #x0296) 126)
  (check "a read at $0297 (T1024T's address) is TIMINT (A0 1)"
           (logand (read-cycle #x0297) #x80) (logand (read-cycle #x0285) #x80))
    (check "TIMINT at $0295" (logand (read-cycle #x0295) #x80) (logand (read-cycle #x0285) #x80))
    ;; the TIA's read registers use A0 to A3 only, so each answers at every $10 step
    (setq *residue* #x70)
    (check "a TIA read at $0030 is CXM0P at $00" (read-cycle #x0030) #x30)
    (check "a TIA read at $0070 is the same register" (read-cycle #x0070) #x30)
    ;; a 2 KiB board: A11 does not reach the image
    (boot-image +cart-2k+ *img-2k*)
    (check "2 KiB boot: at the reset vector" (m6502-pc *cpu*) #x1000)
    (check "2 KiB: $1800 answers the image's first byte" (cart-byte #x1800) (cart-byte #x1000))
    (check "2 KiB: the reset vector at $1FFC is the image's last byte but three"
           (cart-byte #x1FFC) (mem-read 8 (+ +cart-base+ (- +img-2k+ 4))))
    ;; the stack page mirrors the TIA: a push at $0120 is a write to HMP0's register
    (boot-image +cart-4k+ *img-push*)
    (let ((cpu *cpu*))
      (declare (type m6502 cpu))
      (dotimes (i 7) (a2600-step cpu)))       ; lda, ldx, txs, pha, ldx, txs, pha
    (check "a push at $0120 writes HMP0 (the stack page's mirror)" (aref *tia-r* #x20) #x5A)
    (check "a push at $01A0 writes the RAM at $00A0" (read-cycle #x00A0) #x5A)
    nil))

;;; ---- the floating bus --------------------------------------------------------------------------------

(defun test-bus ()
  (m6502-bus-write8 #x0142 #x77)              ; a TIA write leaves its byte on the data lines
  (check "the write's byte is the residue" *residue* #x77)
  (a2600-power-on)                            ; the console's power switch clears it
  (check "the power-on residue is zero" *residue* 0)
  (boot-image +cart-4k+ *img-spin*)
  (setq *residue* #x2E)
  (check "a read at $002E drives nothing: the residue" (read-cycle #x002E) #x2E)
  (setq *residue* #x2F)
  (check "a read at $002F drives nothing: the residue" (read-cycle #x002F) #x2F)
  (m6502-bus-write8 #x0085 #x3C)
  (check "the RAM write's byte is the residue" *residue* #x3C)
  ;; a cartridge read puts its byte on the lines: the byte before a read is the residue (the
  ;; suite's open-bus check $06, lda $013E)
  (check "a cart read's byte is the residue"
         (progn (read-cycle #x1000) (read-cycle #x002E)) #x4C)
  ;; a collision register drives D7 and D6, the rest is the byte before it: the suite's
  ;; open-bus checks $05 and $06
  (setq *residue* #x70)
  (check "CXM0P at $70 over the residue" (read-cycle #x0070) #x30)
  (setq *residue* #x09)
  (check "CXM0P at $0970 over its operand's byte" (read-cycle #x0970) #x09)
  ;; INPT4 drives D7 only: the suite's partial-drive check $03
  (setq *residue* #x3C)
  (check "INPT4 at $3C with the fire up" (read-cycle #x003C) #xBC)
  (check "INPT4 at $1C is the same port" (read-cycle #x001C) #xBC)
  nil)

;;; ---- the RIOT: RAM, ports, timer ----------------------------------------------------------------------

(defun tim-at (cycles)
  "the machine CYCLES-1 clock cycles on, then INTIM read in a cycle of its own: the read's
   access lands on cycle CYCLES, as the data sheet's figure counts them from the write"
  (declare (type u32 cycles))
  (dotimes (i (- cycles 1)) (a2600-cycle))
  (read-cycle #x0284))

(defun tim-write (addr v)
  "write V to the interval at ADDR, after a full line so the phases are plain"
  (declare (type u16 addr) (type u8 v))
  (dotimes (i 76) (a2600-cycle))
  (m6502-bus-write8 addr v)
  nil)

(defun test-riot ()
  (boot-image +cart-4k+ *img-spin*)
  ;; port A as the data sheet's worked example (MCS6532's output register, no joystick in)
  (m6502-bus-write8 #x0281 #x00)                ; SWACNT: every pin an input
  (m6502-bus-write8 #x0280 #x55)                ; SWCHA's output register
  (check "port A all inputs reads the pull-ups" (read-cycle #x0280) #xFF)
  (m6502-bus-write8 #x0281 #x0F)                ; the low nibble outputs
  (check "port A with a low nibble of outputs" (read-cycle #x0280) #xF5)
  (m6502-bus-write8 #x0280 #xAA)
  (check "port A's outputs read their register" (read-cycle #x0280) #xFA)
  (m6502-bus-write8 #x0281 #xFF)
  (check "port A all outputs" (read-cycle #x0280) #xAA)
  (m6502-bus-write8 #x0281 #x00)
  (check "port A back to inputs" (read-cycle #x0280) #xFF)
  ;; port B: the console switches at rest, and the unconnected PB2, PB4 and PB5 read 1
  (check "SWCHB at rest, both difficulties at B" (read-cycle #x0282) #x3F)
  (setq *sw-difficulty-p0* 1)
  (check "SWCHB with player 0 at A" (read-cycle #x0282) #x7F)
  (setq *sw-difficulty-p0* 0 *sw-difficulty-p1* 1)
  (check "SWCHB with player 1 at A" (read-cycle #x0282) #xBF)
  (setq *sw-difficulty-p1* 0 *sw-colour* 0)
  (check "SWCHB at black and white" (read-cycle #x0282) #x37)
  (setq *sw-colour* 1)
  (setq *sw-select* 0)
  (check "SWCHB with game select held" (read-cycle #x0282) #x3D)
  (setq *sw-select* 1 *sw-reset* 0)
  (check "SWCHB with game reset held" (read-cycle #x0282) #x3E)
  (setq *sw-reset* 1)
  ;; port B's output bits: a game uses PB2, PB4 and PB5 as its own storage (the sheet's
  ;; worked example 3)
  (m6502-bus-write8 #x0283 #x34)                ; SWBCNT: PB2, PB4, PB5 outputs
  (m6502-bus-write8 #x0282 #x00)
  (check "port B's outputs read its register" (read-cycle #x0282) #x0B)
  (m6502-bus-write8 #x0282 #x34)
  (check "port B with its three bits set" (read-cycle #x0282) #x3F)
  ;; the timer: the data sheet's own case, 52 to TIM8T (MCS6532; 6532 1977 Figure 5)
  (tim-write #x0295 52)
  (check "TIM8T 52: 25 on cycle 213" (tim-at 213) 25)
  (check "TIM8T 52: 0 on cycle 415" (tim-at 202) 0)
  (check "TIM8T 52: $FF on cycle 417" (tim-at 2) #xFF)
  (check "the read on the underflow's cycle left the flag set"
         (logand (read-cycle #x0285) #x80) #x80)
  (check "the free run: $AB on cycle 501" (tim-at 83) #xAB)
  (check "the read at 501 cleared the flag" (logand (read-cycle #x0285) #x80) 0)
  ;; a read that clears the flag ends the free run: the next drop is a divider's cycles later
  (check "the read re-arms the divider: $AA nine cycles later" (tim-at 8) #xAA)
  ;; TIM1T 3, cycle by cycle (the sheet's worked example 4)
  (tim-write #x0294 3)
  (check "TIM1T 3: 2 on cycle 1" (tim-at 1) 2)
  (check "TIM1T 3: 1 on cycle 2" (tim-at 1) 1)
  (check "TIM1T 3: 0 on cycle 3" (tim-at 1) 0)
  (check "TIM1T 3: $FF on cycle 4" (tim-at 1) #xFF)
  (check "the free run: $FE on cycle 5" (tim-at 1) #xFE)
  (check "the free run: $FD on cycle 6" (tim-at 1) #xFD)
  ;; the flags: a TIMINT read leaves the timer's flag, an INTIM read clears it
  (tim-write #x0294 3)
  (tim-at 3)                                    ; cycle 3: the count is 0
  (check "TIMINT on cycle 4: the flag set" (logand (read-cycle #x0285) #x80) #x80)
  (check "TIMINT on cycle 5 leaves it set" (logand (read-cycle #x0285) #x80) #x80)
  (check "INTIM on cycle 6 clears the flag" (read-cycle #x0284) #xFD)
  (check "TIMINT on cycle 7: the flag clear" (logand (read-cycle #x0285) #x80) 0)
  ;; a write of 0 underflows at once (2K6SPECS) and any write clears the flag
  (tim-write #x0294 0)
  (check "TIM1T 0: $FF on the next cycle" (tim-at 1) #xFF)
  (check "TIM1T 0: the flag set" (logand (read-cycle #x0285) #x80) #x80)
  (tim-write #x0294 100)
  (check "a timer write clears the flag" (logand (read-cycle #x0285) #x80) 0)
  ;; the slow divider: 1 at cycle 1024, 0 at 2048, $FF at 2049
  (tim-write #x0297 2)
  (check "T1024T 2: 1 on cycle 1024" (tim-at 1024) 1)
  (check "T1024T 2: 0 on cycle 2048" (tim-at 1024) 0)
  (check "T1024T 2: $FF on cycle 2049" (tim-at 1) #xFF)
  ;; the timer counts through a WSYNC halt (the suite's riot/timer code $02)
  (tim-write #x0294 40)
  (setq *hclk* 60)                              ; the line's colour clock, to make the hold plain
  (m6502-bus-write8 #x0002 #x00)                ; WSYNC, written on the line's clock 63: RDY low
  (loop while (= (m6502-rdy *cpu*) 0) do (read-cycle #x0294))   ; the 55 cycles the 6502 holds its read
  (read-cycle #x0294)                           ; then the read's own
  (check "INTIM through the halt: 17 cycles of free run" (read-cycle #x0284) #xEE)
  nil)

;;; ---- the input ports --------------------------------------------------------------------------------

(defun inpt-read (a)
  "an INPT read with $0C as the byte before it on the bus, as the suite's lda $0C has"
  (declare (type u16 a))
  (setq *residue* #x0C)
  (read-cycle a))

(defun test-input ()
  (boot-image +cart-4k+ *img-spin*)
  (setf (aref *fire-pin* 0) 1 (aref *fire-pin* 1) 1 *latch0* 1 *latch1* 1)
  (setf (aref *tia-r* 1) 0)
  ;; the fire latches: the sheet's worked example, step by step (tia.md 20.2)
  (check "INPT4, latches off, button up" (inpt-read #x000C) #x8C)
  (setf (aref *fire-pin* 0) 0) (tia-pins-update)
  (check "INPT4, latches off, button held" (inpt-read #x000C) #x0C)
  (setf (aref *fire-pin* 0) 1) (tia-pins-update)
  (check "INPT4, latches off, button up again" (inpt-read #x000C) #x8C)
  (m6502-bus-write8 #x0001 #x40)                ; VBLANK D6: the latches on
  (check "INPT4, latches on, button up" (inpt-read #x000C) #x8C)
  (setf (aref *fire-pin* 0) 0) (tia-pins-update)
  (check "INPT4, latches on, button held" (inpt-read #x000C) #x0C)
  (setf (aref *fire-pin* 0) 1) (tia-pins-update)
  (check "INPT4, latched after the release" (inpt-read #x000C) #x0C)
  (m6502-bus-write8 #x0001 #x00)                ; the latches off: reset to true
  (check "INPT4, latches off again" (inpt-read #x000C) #x8C)
  (setf (aref *fire-pin* 0) 0) (tia-pins-update)
  (check "INPT4, latches off, button held" (inpt-read #x000C) #x0C)
  (m6502-bus-write8 #x0001 #x40)                ; enabled while held: cleared at once
  (check "INPT4, enabled while held" (inpt-read #x000C) #x0C)
  (m6502-bus-write8 #x0001 #x00)
  (check "INPT5 is the other port's button" (logand (inpt-read #x000D) #x80) #x80)
  ;; the joystick's directions on port A (the left port's pins, SPG PIA 5.3)
  (m6502-bus-write8 #x0281 #x00)                ; SWACNT: every pin an input
  (setf (aref *joy-port* 0) 0)
  (setq *ctrl-p0* +ctrl-joy+)
  (tia-pins-update)
  (check "SWCHA with no direction pressed" (read-cycle #x0280) #xFF)
  (setf (aref *joy-port* 0) +joy-up+) (tia-pins-update)
  (check "SWCHA with up pressed (PA4)" (logand (read-cycle #x0280) #x10) 0)
  (setf (aref *joy-port* 0) (logior +joy-down+ +joy-left+)) (tia-pins-update)
  (check "SWCHA with down and left pressed" (logand (read-cycle #x0280) #x60) 0)
  (setf (aref *joy-port* 0) +joy-right+) (tia-pins-update)
  (check "SWCHA with right pressed (PA7)" (logand (read-cycle #x0280) #x80) 0)
  (setf (aref *joy-port* 0) 0) (tia-pins-update)
  ;; the dumped ports: VBLANK D7 grounds them, and the charge starts when the dump ends
  (setf (aref *paddle-pos* 0) 255)              ; the slow end of the pot: the full scale
  (m6502-bus-write8 #x0001 #x80)                ; the dump on
  (check "INPT0 dumped reads 0" (logand (read-cycle #x0008) #x80) 0)
  (m6502-bus-write8 #x0001 #x00)                ; the dump ends: the charge starts
  (advance-cycles 28932)                        ; 86799 colour clocks: one short of the full scale
  (check "INPT0 one colour clock short of full scale" (logand (read-cycle #x0008) #x80) 0)
  (advance-cycles 1)
  (check "INPT0 at the full scale's charge" (logand (read-cycle #x0008) #x80) #x80)
  (setf (aref *paddle-pos* 0) 128)              ; the pot's centre: half the full scale
  (m6502-bus-write8 #x0001 #x80)
  (m6502-bus-write8 #x0001 #x00)
  (advance-cycles 14522)
  (check "INPT0 one colour clock short of the centre" (logand (read-cycle #x0008) #x80) 0)
  (advance-cycles 1)
  (check "INPT0 at the centre's charge" (logand (read-cycle #x0008) #x80) #x80)
  (setf (aref *paddle-pos* 0) 0)                ; the fast end: no resistance, charged at once
  (m6502-bus-write8 #x0001 #x80)
  (m6502-bus-write8 #x0001 #x00)
  (check "INPT0 at the fast end reads 1 at once" (logand (read-cycle #x0008) #x80) #x80)
  (m6502-bus-write8 #x0001 #x80)                ; dumped again: grounded
  (check "INPT0 dumped again reads 0" (logand (read-cycle #x0008) #x80) 0)
  nil)

;;; ---- WSYNC and the halt ---------------------------------------------------------------------------------

(defun hold-cost (h)
  "the CPU cycles one read costs after a WSYNC written by the cycle that starts at the line's
   colour clock H (the held cycles plus the read's own): the next instruction's (the spin's JMP,
   3 cycles) with the hold, less its 2 other cycles; the hold is the 6502's RDY (src/isa/m6502)"
  (declare (type u16 h))
  (setq *hclk* h)
  (m6502-bus-write8 #x0002 #x00)                ; the WSYNC write: never held
  (let ((c0 *cycles*))
    (declare (type u64 c0))
    (a2600-step *cpu*)                          ; its opcode read held, then its two operand reads
    (- *cycles* c0 2)))

(defun sync-marker (image)
  "boot IMAGE, run past the marker write and read $0080: the timer's count at the read, one
   line's cycles less for each WSYNC strobe"
  (declare (type (simple-array (unsigned-byte 8) (64)) image))
  (boot-image +cart-4k+ image)
  (let ((cpu *cpu*))
    (declare (type m6502 cpu))
    (dotimes (i 24) (a2600-step cpu)))
  (read-cycle #x0080))

(defun test-wsync ()
  (boot-image +cart-4k+ *img-spin*)
  (a2600-step *cpu*)                            ; the reset sequence: the spin's JMP is next
  ;; the halt's length from where in the line the write lands (the sheet's worked examples)
  (check "a WSYNC on the line's cycle 76 costs nothing" (hold-cost 225) 1)
  (check "a WSYNC on the line's cycle 75 holds one cycle" (hold-cost 222) 2)
  (check "a WSYNC on the line's cycle 74 holds two" (hold-cost 219) 3)
  (check "a WSYNC on the line's cycle 73 holds three" (hold-cost 216) 4)
  (check "a WSYNC early in the line holds to its end" (hold-cost 60) 56)
  ;; each strobe costs a whole line, and a read-modify-write's two writes cost one line, not two
  (check "two WSYNCs cost one line more than one"
         (- (sync-marker *img-sync-sta-1*) (sync-marker *img-sync-sta-2*)) 76)
  (check "three WSYNCs cost one line more than two"
         (- (sync-marker *img-sync-sta-2*) (sync-marker *img-sync-sta-3*)) 76)
  (check "two INC WSYNCs cost one line more than one"
         (- (sync-marker *img-sync-inc-1*) (sync-marker *img-sync-inc-2*)) 76)
  (check "one WSYNC's timer reading" (sync-marker *img-sync-sta-1*) #xBE)
  nil)

;;; ---- the input wired ------------------------------------------------------------------------------------

(defun test-button ()
  "the fire button through the VBLANK latch: the button up, held, and a latched press after the
   release, as the suite's riot/pa7-edge walks it"
  (let ((cpu *cpu*))
    (declare (type m6502 cpu))
    (boot-image +cart-4k+ *img-button*)
    (dotimes (i 30) (a2600-step cpu))
    (setf (aref *fire-pin* 0) 1)
    (setq *latch0* 1)
    (tia-pins-update)
    (dotimes (i 12) (a2600-step cpu))
    (check "INPT4 with the button up" (logand (read-cycle #x0080) #x80) #x80)
    (setf (aref *fire-pin* 0) 0)
    (tia-pins-update)
    (dotimes (i 12) (a2600-step cpu))
    (check "INPT4 with the button held" (logand (read-cycle #x0080) #x80) 0)
    (setf (aref *fire-pin* 0) 1)
    (tia-pins-update)
    (dotimes (i 12) (a2600-step cpu))
    (check "INPT4 latched after the release" (logand (read-cycle #x0080) #x80) 0)
    nil))

;;; ---- the frame's edges ----------------------------------------------------------------------------------

(defun test-frame ()
  ;; VSYNC: the frame ends where the program ends vertical sync
  (boot-image +cart-4k+ *img-vsync*)
  (step-frames 1)
  (check "VSYNC's end is a frame's end" *frames* 1)
  (check "VSYNC's frame is the program's own cycles" *cycles* 19)
  ;; the guard: a program that never strobes VSYNC still ends a frame at 400 lines
  (boot-image +cart-4k+ *img-spin*)
  (step-frames 1)
  (check "the 400-line guard ends a frame" *frames* 1)
  (check "a guard frame is 400 lines of 76 cycles" *cycles* 30400)
  ;; RSYNC restarts the line, and a frame is still the program's
  (boot-image +cart-4k+ *img-spin*)
  (setq *hclk* 100)
  (m6502-bus-write8 #x0003 #x00)                ; RSYNC, written on the line's clock 103
  (let ((c0 *cycles*))
    (declare (type u64 c0))
    (advance-cycles 1)
    (check "RSYNC restarts the line three colour clocks after its write" *hclk* 0)
    (check "RSYNC's line start counts a line" *frame-lines* 1)
    (check "RSYNC's restart is one cycle after its write" (- *cycles* c0) 1))
  nil)

;;; ---- the picture ----------------------------------------------------------------------------------------

(defun test-picture ()
  "the write-commit grid, the priority encoder with the score mode, and the playfield's cells"
  (boot-image +cart-4k+ *img-spin*)
  ;; the write-commit grid: a colour register lands on its write's clock, CTRLPF one
  ;; colour clock later and the playfield two clocks later [VCSFACTS tia.md, section 4]
  (m6502-bus-write8 #x0006 #x44)                 ; COLUP0
  (check "a colour register commits on its write's clock" (aref *tia-r* #x06) #x44)
  (m6502-bus-write8 #x000A #x30)                 ; CTRLPF
  (check "CTRLPF waits one clock" (aref *tia-r* #x0A) 0)
  (tia-tick)
  (check "CTRLPF waits two clocks" (aref *tia-r* #x0A) 0)
  (tia-tick)
  (check "CTRLPF takes its byte two clocks after its write" (aref *tia-r* #x0A) #x30)
  (m6502-bus-write8 #x000D #xF0)                 ; PF0
  (tia-tick)
  (check "PF0 waits its second clock" (aref *tia-r* #x0D) 0)
  (tia-tick)
  (check "PF0 waits its third clock" (aref *tia-r* #x0D) 0)
  (tia-tick)
  (check "PF0 takes its byte three clocks after its write" (aref *tia-r* #x0D) #xF0)
  ;; the playfield's cells: PF0's high nibble reversed over the left half's first four,
  ;; and the same four cells again over the right half [SPG 5.0]
  (setf (aref *tia-r* #x0E) 0 (aref *tia-r* #x0F) 0)
  (tia-pf-latch)
  (check "PF0's cell 0 lights pixel 0" (tia-pf-pixel 0) 1)
  (check "PF0's cell 3 lights pixel 12" (tia-pf-pixel 12) 1)
  (check "the right half repeats PF0's cells: pixel 88 is lit" (tia-pf-pixel 88) 1)
  (check "PF1's cell leaves pixel 16 dark" (tia-pf-pixel 16) 0)
  (check "PF1's cell leaves pixel 96 dark" (tia-pf-pixel 96) 0)
  ;; the priority encoder, with the colours on hand [SPG TIA 1A 8.5C and 9B]
  (setf (aref *tia-r* #x06) #x11                 ; COLUP0
        (aref *tia-r* #x07) #x22                 ; COLUP1
        (aref *tia-r* #x08) #x33                 ; COLUPF
        (aref *tia-r* #x09) #x00)                ; COLUBK
  (m6502-bus-write8 #x000A #x04)                 ; CTRLPF D2: the playfield and the ball in front
  (tia-tick)
  (tia-tick)
  (check "the playfield in front, no score mode: COLUPF on the left half"
         (tia-pixel 0 0 0 0 0 1 10) #x33)
  (check "the playfield in front, no score mode: COLUPF on the right half"
         (tia-pixel 0 0 0 0 0 1 90) #x33)
  (m6502-bus-write8 #x000A #x00)                 ; no priority: the players win
  (tia-tick)
  (tia-tick)
  (check "no priority: player 0 takes COLUP0 over the playfield"
         (tia-pixel 1 0 0 0 0 1 10) #x11)
  (check "no priority: player 1 takes COLUP1 over the playfield"
         (tia-pixel 0 1 0 0 0 1 10) #x22)
  (check "no priority: the ball takes COLUPF over the playfield"
         (tia-pixel 0 0 0 0 1 1 10) #x33)
  (m6502-bus-write8 #x000A #x06)                 ; D2 and D1: priority and the score mode
  (tia-tick)
  (tia-tick)
  (check "the playfield in front, score mode: COLUP0 on the left half"
         (tia-pixel 0 0 0 0 0 1 10) #x11)
  (check "the playfield in front, score mode: COLUP1 on the right half"
         (tia-pixel 0 0 0 0 0 1 90) #x22)
  (check "the ball in front, score mode: the ball keeps COLUPF on the left"
         (tia-pixel 0 0 0 0 1 0 10) #x33)
  (check "the ball in front, score mode: the ball keeps COLUPF on the right"
         (tia-pixel 0 0 0 0 1 0 90) #x33)
  ;; a wrap that a strobe's level holds: neither the count nor the latch moves
  ;; [MISSINGNO counter.rs]
  (setq *hclk* 100)
  (setf (aref *pcnt* 0) 39 (aref *cph* 0) 3 (aref *cpending* 0) 0)
  (tia-reset-write 0 1)                          ; a strobe's level rises (RESP0)
  (tia-tick)                                      ; the wrap lands on this MOTCK edge, held
  (check "a wrap held by a strobe's level does not count" (aref *pcnt* 0) 39)
  (check "a wrap held by a strobe's level does not retime the latch" (aref *cpending* 0) 0)
  (tia-tick)                                      ; the release: the strobe plants the counter
  (check "a strobe's release plants the count at zero" (aref *pcnt* 0) 0)
  ;; the grip: the strobe's level rose on the write's bus cycle, so a START that
  ;; the wrap before the write delivered is taken back, and no scan runs
  (setq *hclk* 100)
  (setf (aref *pcnt* 0) 39 (aref *cph* 0) 3 (aref *cpending* 0) 1)
  (tia-tick)                                      ; the wrap delivers, and a scan starts
  (check "the wrap's START started a scan" (aref *pscn* 0) 1)
  (tia-reset-write 0 1)                           ; the strobe's grip takes it back
  (check "a START delivered on the write's own clock is taken back"
         (aref *cpending* 0) 1)
  (check "the scan that START started does not run" (aref *pscn* 0) 0)
  ;; the ball has no grip: RESBL's write itself starts a fresh ball scan
  (setq *hclk* 100)
  (setf (aref *pcnt* 4) 39 (aref *cph* 4) 3 (aref *cpending* 4) 1)
  (tia-tick)                                      ; the ball's wrap delivers its START
  (check "the ball's wrap delivers a START" (aref *cpending* 4) 1)
  (check "the ball's gate opens on that START" (aref *gleft* 4) 1)
  (tia-reset-write 4 1)                           ; RESBL: no grip takes it back
  (check "the ball's START is not taken back" (aref *cpending* 4) 1)
  (check "the ball's gate stays open" (aref *gleft* 4) 1)
  nil)

;;; ---- the cases -------------------------------------------------------------------------------------------

(defun dev-main ()
  (a2600-power-on)
  (test-cart-boards)
  (test-decode)
  (test-bus)
  (test-riot)
  (test-input)
  (test-button)
  (test-picture)
  (test-wsync)
  (test-frame)
  (format t "failures: ~D~%" *fails*))

(dev-main)
