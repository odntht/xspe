;;;; state.lisp - Infineon TriCore architected state, flags, immediates, CSFR and CSA helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Architected state:
;;;;   d[0..15]    16 x 32-bit general-purpose data registers (E0..E14 are even/odd 64-bit pairs)
;;;;   a[0..15]    16 x 32-bit general-purpose address registers (A10=SP, A11=RA, A15=implicit base)
;;;;   psw         32-bit Program Status Word: C(31), V(30), SV(29), AV(28), SAV(27), IO(11..10), IS(9),
;;;;               PRS(8..7), CDE(6), CDC(5..0)
;;;;   pcxi/fcx/lcx Context Save Area (CSA) link registers
;;;;   csfr        Core Special Function Registers (word-indexed by offset >> 2, 16384 slots)
;;;;   pc, npc     32-bit program counter and next PC

(in-package :isa.tricore)

(defstruct (tricore (:conc-name tricore-))
  (d (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (a (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (psw #x00000B80 :type (unsigned-byte 32)) ; Supervisor mode (IO=2), IS=1, PRS=3
  (pcxi 0 :type (unsigned-byte 32))
  (fcx 0 :type (unsigned-byte 32))
  (lcx 0 :type (unsigned-byte 32))
  (csfr (make-array 16384 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16384)))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 8))
  (tin 0 :type (unsigned-byte 8))
  (stop 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

;;; TriCore trap classes (1..7) plus internal control codes
(defconstant +exc-none+ 0)
(defconstant +exc-mmu+ 1)
(defconstant +exc-prot+ 2)
(defconstant +exc-inst+ 3)
(defconstant +exc-ctx+ 4)
(defconstant +exc-bus+ 5)
(defconstant +exc-assert+ 6)
(defconstant +exc-syscall+ 7)
(defconstant +exc-nmi+ 8)
(defconstant +exc-refused+ 16)
(defconstant +refused-undescribed+ 1)

(defregs tricore
  (d :count 16 :width 32 :role :gpr :slot tricore-d)
  (a :count 16 :width 32 :slot tricore-a)
  (psw :width 32 :role :flags :codes (sav av sv v c) :slot tricore-psw
       :fields ((cdc 0 6) (cde 6) (prs 7 2) (is 9) (io 10 2)
                (sav 27) (av 28) (sv 29) (v 30) (c 31))))

(defcontrol tricore :pc (tricore-pc cpu) :npc (tricore-npc cpu) :addr-width 32 :insn-bytes :variable :rel-base :pc)
(defmem tricore :order :le :addr-width 32)

(defexceptions tricore :place (tricore-exc cpu)
  :exit (return-from tc-sem 0)
  :kinds ((:page-fault +exc-mmu+)
          (:protection +exc-prot+)
          (:illegal +exc-inst+)
          (:context +exc-ctx+)
          (:bus-error +exc-bus+)
          (:overflow +exc-assert+)
          (:syscall +exc-syscall+)
          (:nmi +exc-nmi+)
          (:not-described +exc-refused+)))

(defmacro refuse (what)
  `(progn (setf (tricore-refused cpu) ,what) (raise :not-described)))

(defmacro tc-load (n a) `(with-isa (tricore) (mem ,n ,a)))
(defmacro tc-store (n a v) `(with-isa (tricore) (set-mem ,n ,a ,v)))

;;; ---- Register accessors (32-bit D/A and 64-bit E pairs) --------------------

(defmacro gd (r) `(reg d ,r))
(defmacro gds (r) `(sext 32 (reg d ,r)))
(defmacro set-d (r v) `(set-reg d ,r (wrap 32 ,v)))

(defmacro ga (r) `(reg a ,r))
(defmacro set-a (r v) `(set-reg a ,r (wrap 32 ,v)))

;; 64-bit extended data register E[r] = (D[r+1] << 32) | D[r] (r even)
(defmacro ge (r)
  (let ((rv (gensym "R")))
    `(let ((,rv (logand ,r 14)))
       (logior (ash (reg d (logior ,rv 1)) 32) (reg d ,rv)))))
(defmacro set-e (r v)
  (let ((rv (gensym "R")) (vv (gensym "V")))
    `(let ((,rv (logand ,r 14)) (,vv (wrap 64 ,v)))
       (set-reg d ,rv (wrap 32 ,vv))
       (set-reg d (logior ,rv 1) (bit-field ,vv 32 32)))))

;;; ---- Split-immediate reconstruction helpers --------------------------------

;; ABS / ABSB 18-bit address: seg = off18[17:14] = off183, low 14 = off182:off181:off180
(defmacro tc-abs18 ()
  `(logior (ash off183 28) (ash off182 10) (ash off181 6) off180))

;; BO signed 10-bit offset: off101[3:0] << 6 | off100[5:0]
(defmacro tc-off10 ()
  `(sext 10 (logior (ash off101 6) off100)))

;; BOL signed 16-bit offset: off162[5:0] << 10 | off161[3:0] << 6 | off160[5:0]
(defmacro tc-off16 ()
  `(sext 16 (logior (ash off162 10) (ash off161 6) off160)))

;; B signed 24-bit halfword displacement: disp241[7:0] << 16 | disp240[15:0]
(defmacro tc-disp24 ()
  `(sext 24 (logior (ash disp241 16) disp240)))

;; B absolute 24-bit target (JA/JLA/CALLA/FCALLA): seg in bits 23..20 -> 31..28, low 20 << 1
(defmacro tc-abs24 ()
  `(let ((d (logior (ash disp241 16) disp240)))
     (logior (ash (bit-field d 20 4) 28) (ash (bit-field d 0 20) 1))))

;; BRN 5-bit bit position: (n1 << 4) | n0
(defmacro tc-brn-n () `(logior (ash n1 4) n0))

;;; ---- PSW arithmetic flag helpers -------------------------------------------

(defun tc-update-v-av (cpu v-bit av-bit)
  "Update PSW V, SV (sticky), AV, SAV (sticky)."
  (declare (type tricore cpu) (type (unsigned-byte 1) v-bit av-bit))
  (let* ((p (tricore-psw cpu))
         (sv (logior (bit-at p 29) v-bit))
         (sav (logior (bit-at p 27) av-bit)))
    (setf (tricore-psw cpu)
          (logior (logand p #x87FFFFFF)
                  (ash v-bit 30) (ash sv 29) (ash av-bit 28) (ash sav 27))))
  0)

(defun tc-update-c-v-av (cpu c-bit v-bit av-bit)
  "Update PSW C, V, SV, AV, SAV."
  (declare (type tricore cpu) (type (unsigned-byte 1) c-bit v-bit av-bit))
  (let* ((p (tricore-psw cpu))
         (sv (logior (bit-at p 29) v-bit))
         (sav (logior (bit-at p 27) av-bit)))
    (setf (tricore-psw cpu)
          (logior (logand p #x07FFFFFF)
                  (ash c-bit 31) (ash v-bit 30) (ash sv 29) (ash av-bit 28) (ash sav 27))))
  0)

(defun tc-av-of (res)
  "TriCore Advance Overflow bit: bit 31 XOR bit 30 of RES."
  (declare (type (unsigned-byte 32) res))
  (logxor (bit-at res 31) (bit-at res 30)))

(defun tc-sat32s (val)
  (declare (type (signed-byte 64) val))
  (cond ((> val 2147483647) 2147483647)
        ((< val -2147483648) #x80000000)
        (t (wrap 32 val))))

(defun tc-sat32u (val)
  (declare (type (signed-byte 64) val))
  (cond ((> val #xFFFFFFFF) #xFFFFFFFF)
        ((< val 0) 0)
        (t (wrap 32 val))))

;;; ---- CSFR read/write -------------------------------------------------------

(defun tc-csfr-read (cpu off)
  (declare (type tricore cpu) (type (unsigned-byte 16) off))
  (case off
    (#xFE00 (tricore-pcxi cpu))
    (#xFE04 (tricore-psw cpu))
    (#xFE08 (tricore-pc cpu))
    (#xFE38 (tricore-fcx cpu))
    (#xFE3C (tricore-lcx cpu))
    (t (aref (tricore-csfr cpu) (ash off -2)))))

(defun tc-csfr-write (cpu off val)
  (declare (type tricore cpu) (type (unsigned-byte 16) off) (type (unsigned-byte 32) val))
  (case off
    (#xFE00 (setf (tricore-pcxi cpu) val))
    (#xFE04 (setf (tricore-psw cpu) val))
    (#xFE38 (setf (tricore-fcx cpu) val))
    (#xFE3C (setf (tricore-lcx cpu) val))
    (t (setf (aref (tricore-csfr cpu) (ash off -2)) val)))
  0)

;;; ---- Context Save Area (CSA) upper-context save/restore --------------------

(defun tc-csa-ea (link)
  "Effective memory address of a CSA entry from a PCXI/FCX link word: seg[19:16]<<28 | off[15:0]<<6."
  (declare (type (unsigned-byte 32) link))
  (logior (ash (bit-field link 16 4) 28) (ash (bit-field link 0 16) 6)))

(defun tc-save-upper-ctx (cpu)
  "Save TriCore upper context (PCXI, PSW, A10, A11, D8..D11, A12..A15, D12..D15) to FCX CSA when FCX != 0."
  (declare (type tricore cpu))
  (let ((fcx (tricore-fcx cpu)))
    (when (/= fcx 0)
      (let* ((ea (tc-csa-ea fcx))
             (next-fcx (with-isa (tricore) (mem 32 ea))))
        (with-isa (tricore)
          (set-mem 32 ea (tricore-pcxi cpu))
          (set-mem 32 (wrap 32 (+ ea 4)) (tricore-psw cpu))
          (set-mem 32 (wrap 32 (+ ea 8)) (reg a 10))
          (set-mem 32 (wrap 32 (+ ea 12)) (reg a 11))
          (set-mem 32 (wrap 32 (+ ea 16)) (reg d 8))
          (set-mem 32 (wrap 32 (+ ea 20)) (reg d 9))
          (set-mem 32 (wrap 32 (+ ea 24)) (reg d 10))
          (set-mem 32 (wrap 32 (+ ea 28)) (reg d 11))
          (set-mem 32 (wrap 32 (+ ea 32)) (reg a 12))
          (set-mem 32 (wrap 32 (+ ea 36)) (reg a 13))
          (set-mem 32 (wrap 32 (+ ea 40)) (reg a 14))
          (set-mem 32 (wrap 32 (+ ea 44)) (reg a 15))
          (set-mem 32 (wrap 32 (+ ea 48)) (reg d 12))
          (set-mem 32 (wrap 32 (+ ea 52)) (reg d 13))
          (set-mem 32 (wrap 32 (+ ea 56)) (reg d 14))
          (set-mem 32 (wrap 32 (+ ea 60)) (reg d 15)))
        ;; PCXI.UL = 1 (bit 20: upper context), link = old FCX
        (setf (tricore-pcxi cpu) (logior (logand fcx #x000FFFFF) #x00100000)
              (tricore-fcx cpu) next-fcx))))
  0)

(defun tc-restore-upper-ctx (cpu)
  "Restore TriCore upper context from PCXI CSA when PCXI != 0."
  (declare (type tricore cpu))
  (let ((pcxi (tricore-pcxi cpu)))
    (when (/= pcxi 0)
      (let* ((ea (tc-csa-ea pcxi))
             (prev-pcxi (with-isa (tricore) (mem 32 ea))))
        (with-isa (tricore)
          (setf (tricore-psw cpu) (mem 32 (wrap 32 (+ ea 4))))
          (set-reg a 10 (mem 32 (wrap 32 (+ ea 8))))
          (set-reg a 11 (mem 32 (wrap 32 (+ ea 12))))
          (set-reg d 8  (mem 32 (wrap 32 (+ ea 16))))
          (set-reg d 9  (mem 32 (wrap 32 (+ ea 20))))
          (set-reg d 10 (mem 32 (wrap 32 (+ ea 24))))
          (set-reg d 11 (mem 32 (wrap 32 (+ ea 28))))
          (set-reg a 12 (mem 32 (wrap 32 (+ ea 32))))
          (set-reg a 13 (mem 32 (wrap 32 (+ ea 36))))
          (set-reg a 14 (mem 32 (wrap 32 (+ ea 40))))
          (set-reg a 15 (mem 32 (wrap 32 (+ ea 44))))
          (set-reg d 12 (mem 32 (wrap 32 (+ ea 48))))
          (set-reg d 13 (mem 32 (wrap 32 (+ ea 52))))
          (set-reg d 14 (mem 32 (wrap 32 (+ ea 56))))
          (set-reg d 15 (mem 32 (wrap 32 (+ ea 60))))
          (set-mem 32 ea (tricore-fcx cpu)))
        (setf (tricore-fcx cpu) (logand pcxi #x000FFFFF)
              (tricore-pcxi cpu) prev-pcxi))))
  0)
