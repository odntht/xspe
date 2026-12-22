;;;; state.lisp - the MME's state: 8 registers, the carry, the method address, the pc with a delay slot.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; Ported from ScarletNX's src/nx/gpu/maxwell/mme.c and gpu.h (GpuMme;
;;;; [SCARLETNX]), which are ported from Eden (src/video_core/macro.cpp,
;;;; src/video_core/macro.h):
;;;; SPDX-FileCopyrightText: Copyright 2026 Eden Emulator Project
;;;; SPDX-FileCopyrightText: Copyright 2020 yuzu Emulator Project
;;;; (Eden's code is GPL-2.0-or-later.)
;;;;
;;;; The macro unit of the Maxwell 3D engine runs small programs, the
;;;; macros, that a pushbuffer calls with parameters. Its state:
;;;;
;;;;   * 8 registers of 32 bits; r0 reads 0 and a write to it is dropped
;;;;   * the carry of the ALU's add and subtract
;;;;   * the method address: the method a send goes to (bits 11:0) and the
;;;;     amount it moves after each send (bits 17:12)
;;;;   * the pc, as a word index into the macro code: every branch has a
;;;;     delay slot (an annulled branch has none), so the state has the
;;;;     next two words (npc, nnpc) as src/core/flow.lisp has them
;;;;   * the exit: an instruction with bit 7 set ends the macro after its
;;;;     delay slot (EXITING: the next instruction is that slot)
;;;;
;;;; The code, the parameters and the 3D engine's registers are outside the
;;;; unit: (mme-fetch pc), (mme-param), (mme-send method value) and
;;;; (mme-read method) reach them, and the engine defines them again
;;;; (src/dev/gpu/nvgpu/m3d.lisp). This file's definitions are for a build
;;;; with no engine: they count nothing and give 0.

(in-package :isa.nvmme)

(defisa nvmme :width 32 :endian :little :state mme
  :doc "the Maxwell 3D engine's macro unit (src/isa/nvmme/README.md)")

(defstruct (mme (:conc-name mme-))
  (r (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (flags 0 :type (unsigned-byte 8))     ; the carry, bit 0
  (maddr 0 :type (unsigned-byte 32))    ; the method address: method 11:0, its increment 17:12
  (pc 0 :type (unsigned-byte 32))       ; the instruction being executed (a word index)
  (npc 0 :type (unsigned-byte 32))      ; the next one
  (nnpc 0 :type (unsigned-byte 32))     ; the one after it (a taken branch writes it)
  (slot 0 :type (unsigned-byte 8))      ; 1: this step took a branch with a delay slot
  (took 0 :type (unsigned-byte 8))      ; 1: this step took a branch, with or without a delay slot
  (exiting 0 :type (unsigned-byte 8))   ; 1: the next instruction is the delay slot of an exit
  (running 0 :type (unsigned-byte 8))   ; 1: a macro runs
  (paused 0 :type (unsigned-byte 8))    ; UNVERIFIED: 1: paused between steps (ScarletNX ch->park)
  (exc 0 :type (unsigned-byte 8)))      ; a pending exception, polled by the step

(defconstant +mme-exc-none+ 0)
(defconstant +mme-exc-illegal+ 1)       ; no instruction has this encoding
;; the instructions one macro call may run: ScarletNX's MME_STEPS, past which the call never ends
(defconstant +mme-steps+ 5000000)

(defexceptions mme :place (mme-exc cpu) :kinds ((:illegal +mme-exc-illegal+)))
(defregs mme
  (gpr :count 8 :width 32 :zero 0 :role :gpr :slot mme-r)
  (flags :width 8 :role :flags :codes t :slot mme-flags :fields ((carry 0)))
  (maddr :width 32 :slot mme-maddr :fields ((method 0 12) (incr 12 6))))
(defcontrol mme :pc (mme-pc cpu) :npc (mme-npc cpu) :nnpc (mme-nnpc cpu) :taken (mme-slot cpu) :delay 1
  :addr-width 32 :insn-bytes 1 :rel-base :pc)

;;; ---- what a macro reaches outside the unit -----------------------------------------------------------------

(declaim (notinline mme-fetch mme-param mme-send mme-read))

(defun mme-fetch (pc)
  "the code word at PC: the engine defines it again"
  (declare (type (unsigned-byte 32) pc) (ignorable pc))
  0)

(defun mme-param ()
  "the call's next parameter, 0 past the last: the engine defines it again"
  0)

(defun mme-send (method value)
  "VALUE to the 3D engine's METHOD: the engine defines it again"
  (declare (type (unsigned-byte 32) method value) (ignorable method value))
  nil)

(defun mme-read (method)
  "the 3D engine's register METHOD: the engine defines it again"
  (declare (type (unsigned-byte 32) method) (ignorable method))
  0)
