;;;; state.lisp - the UNIVAC 1219's state: AU and AL, P, the ICR and the SR, the designators, the console keys, the time; main memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A word is 18 bits, one's complement, bit 17 the sign ([PX3943] Table
;;;; 1.2-1). The state ([PX3943] 1.1, Table 1.2-1; [PX5010] "Control
;;;; Memory"):
;;;;
;;;;   al au    the accumulator: AL and AU, 18 bits each, linked as the
;;;;            36-bit A (the view A, AU in the upper half)
;;;;   pc npc   P, the 16-bit address of the instruction, and the next P
;;;;   icr      the index control register (3 bits): B is the word at
;;;;            address ICR, and at 010 when the ICR is 0 ([PX5010],
;;;;            "Programming considerations" 5: "B Register 0 is at address
;;;;            00010")
;;;;   sr       the special register (5 bits): bit 3 makes it active, bits
;;;;            4 and 2-0 the bank of a u_SR address (Table 1.2-1)
;;;;   des      the designators: the comparison designator's three stages
;;;;            (compare, equals, less than: 1.2-4d.4c, Table 1.2-8), the
;;;;            overflow and the borrow designators (Table 1.2-9, 1.2-12),
;;;;            the interrupt lockout and the external interrupt lockout
;;;;            (Table 1.2-14). The bits of this slot are *our layout*
;;;;   stopkeys skipkeys  the console's stop keys and skip keys 0-4 (Tables
;;;;            1.2-13 and 1.2-15)
;;;;   stop     +STOP-RUN+, or +STOP-KEY+ after a STOP that stopped the
;;;;            computer; stopped the k bits that did (bit 5: unconditional)
;;;;   us       the time in microseconds: each instruction's execution time
;;;;            of [PX3943] (exec.lisp)
;;;;   exc refused bad  an exception for the caller, its reason (a refusal)
;;;;            and the word of the instruction
;;;;   wait     1 after WTFI: no instruction runs until an interrupt
;;;;   intp     the special interrupts waiting (+INT-FAULT+ ...); eip omp imp,
;;;;            one bit for each channel, the external interrupts, the output
;;;;            (and external function) monitors, the input monitors waiting
;;;;   rtcen    1 after RTC (50:14): the RTC monitor enabled; rtcn the clock's
;;;;            ticks counted; ictd the intercomputer time-out designator
;;;;   inam outam efam  one bit for each channel: input, output, external
;;;;            function active (1.5-5)
;;;;   resume   the resume designator of each channel group (bit g, io.lisp)
;;;;   oreg ofull oefm  an intercomputer channel's output register: the word
;;;;            held until the other computer acknowledges, and whether it is
;;;;            an external function
;;;;   the console: autorec (AUTO RECOVERY: the fault to 0500), rtcdisc (RTC
;;;;            DISC), syncdisc (EXT SYNC DISC), icmask (the channels with
;;;;            the intercomputer switch on), icbit (the RTC bit wired to the
;;;;            resume circuit)
;;;;   mbase    the computer's first word in core's memory: two computers in
;;;;            one run keep their memories apart (*our layout*)
;;;;   ttym inq inhd intl tape tphd tptl  the teletype on channel 0 and its
;;;;            paper tape reader (io.lisp)
;;;;
;;;; Main memory: word a is the 4 bytes at 4a of core's flat memory, little
;;;; endian, the low 18 bits the word: *our layout*. The addresses 0 to 0177
;;;; are the control memory ([PX5010]: "the shadow of the main memory"):
;;;; the index registers at 1 to 010, the clock and the interrupt entrance
;;;; registers at 011 to 016, the scale factor count at 017, the buffer
;;;; control words at 020 to 077. Here they are words of the one memory.

(in-package :isa.u1219)

(defstruct (u1219 (:conc-name u1219-))
  (al 0 :type (unsigned-byte 32))
  (au 0 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (icr 0 :type (unsigned-byte 8))
  (sr 0 :type (unsigned-byte 8))
  (des 0 :type (unsigned-byte 32))
  (stopkeys 0 :type (unsigned-byte 8))
  (skipkeys 0 :type (unsigned-byte 8))
  (stop 0 :type (unsigned-byte 8))
  (stopped 0 :type (unsigned-byte 8))
  (us 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8))
  (bad 0 :type (unsigned-byte 32))
  ;; the interrupts (exec.lisp, io.lisp)
  (wait 0 :type (unsigned-byte 8))
  (intp 0 :type (unsigned-byte 8))
  (eip 0 :type (unsigned-byte 32))
  (omp 0 :type (unsigned-byte 32))
  (imp 0 :type (unsigned-byte 32))
  (rtcen 0 :type (unsigned-byte 8))
  (rtcn 0 :type (unsigned-byte 64))
  (ictd 0 :type (unsigned-byte 8))
  ;; the channels (io.lisp)
  (inam 0 :type (unsigned-byte 32))
  (outam 0 :type (unsigned-byte 32))
  (efam 0 :type (unsigned-byte 32))
  (resume 15 :type (unsigned-byte 8))
  (oreg (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (ofull 0 :type (unsigned-byte 32))
  (oefm 0 :type (unsigned-byte 32))
  ;; the console's switches
  (autorec 0 :type (unsigned-byte 8))
  (rtcdisc 0 :type (unsigned-byte 8))
  (syncdisc 0 :type (unsigned-byte 8))
  (icmask 0 :type (unsigned-byte 32))
  (icbit 10 :type (unsigned-byte 8))
  (mbase 0 :type (unsigned-byte 32))
  ;; the teletype (io.lisp): its mode (0 output, 1 keyboard input, 2 the paper tape reader), the keys typed and
  ;; not yet taken (a ring of 256), the tape's frames not yet read (a ring of 4096)
  (ttym 0 :type (unsigned-byte 8))
  (inq (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (256)))
  (inhd 0 :type (unsigned-byte 32))
  (intl 0 :type (unsigned-byte 32))
  (tape (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4096)))
  (tphd 0 :type (unsigned-byte 32))
  (tptl 0 :type (unsigned-byte 32)))

(defconstant +stop-run+ 0)
(defconstant +stop-key+ 1)               ; a STOP whose key was set, or STOP with k bit 5

(defconstant +exc-none+ 0)
(defconstant +exc-refused+ 2)            ; refused: the reason in u1219-refused (README.md, "Refused")

(defconstant +refused-channel+ 4)        ; I/O on a channel that the model does not have (k >= its :channels)
(defconstant +refused-function+ 7)       ; an external function word that the teletype does not know

;; the special interrupts (intp), in the order of [PX3943] 1.6c.3
(defconstant +int-fault+ 1)
(defconstant +int-ictime+ 2)
(defconstant +int-rtcmon+ 4)
(defconstant +int-rtcovf+ 8)
(defconstant +int-sync+ 16)

;; the designators' bits (des)
(defconstant +des-cmp+ 1)
(defconstant +des-eq+ 2)
(defconstant +des-lt+ 4)
(defconstant +des-ov+ 8)
(defconstant +des-bo+ 16)
(defconstant +des-il+ 32)
(defconstant +des-xl+ 64)

(defexceptions u1219 :place (u1219-exc cpu)
  :record ((:address (u1219-bad cpu) 32) (:unit (u1219-refused cpu) 8))
  :exit (return-from u12-sem 0)
  :kinds ((:refused +exc-refused+)))

(defregs u1219
  (al :width 18 :storage 32 :slot u1219-al :doc "AL, the lower accumulator")
  (au :width 18 :storage 32 :slot u1219-au :doc "AU, the upper accumulator")
  (a :width 36 :join (al au) :doc "A: AU and AL linked, AU the upper half")
  (icr :width 3 :storage 8 :slot u1219-icr :doc "the index control register")
  (sr :width 5 :storage 8 :slot u1219-sr :doc "the special register")
  (des :width 32 :role :flags :codes (cmp eq lt ov bo) :slot u1219-des
       :fields ((cmp 0) (eq 1) (lt 2) (ov 3) (bo 4) (il 5) (xl 6))
       :doc "the designators"))

(defcontrol u1219 :pc (u1219-pc cpu) :npc (u1219-npc cpu) :addr-width 16 :insn-bytes 1 :rel-base :npc)
(defmem u1219 :order :le :addr-width 32)

(defmacro with-u1219 (&body body)
  `(with-isa (,(u1219-model-isa (first (u1219-models)))) ,@body))

(defconstant +m18+ #o777777)
(defconstant +m36+ #o777777777777)

(defun u1219-word (cpu a)
  "the word at address A (16 bits)"
  (declare (type u1219 cpu) (type (unsigned-byte 32) a))
  (with-u1219 (the (unsigned-byte 32) (wrap 18 (mem 32 (* 4 (+ (u1219-mbase cpu) (wrap 16 a))))))))

(defun u1219-set-word (cpu a v)
  "V's 18 bits to the word at address A"
  (declare (type u1219 cpu) (type (unsigned-byte 32) a v))
  (with-u1219 (set-mem 32 (* 4 (+ (u1219-mbase cpu) (wrap 16 a))) (wrap 18 v)))
  nil)
