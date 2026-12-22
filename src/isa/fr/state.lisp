;;;; src/isa/fr/state.lisp - Fujitsu FR / FR60 architectural state, PS/stack/flag helpers,
;;;;                        and core register/control/memory declarations.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.fr)

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-halt+ 2)
(defconstant +exc-undescribed+ 3)

(defstruct (fr (:conc-name fr-))
  (r (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
     :type (simple-array (unsigned-byte 32) (16)))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (ps #x000F0000 :type (unsigned-byte 32))
  (tbr #x000FFC00 :type (unsigned-byte 32))
  (rp 0 :type (unsigned-byte 32))
  (ssp 0 :type (unsigned-byte 32))
  (usp 0 :type (unsigned-byte 32))
  (mdh 0 :type (unsigned-byte 32))
  (mdl 0 :type (unsigned-byte 32))
  (ds-active 0 :type (unsigned-byte 8))
  (ds-target 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 8))
  (stop 0 :type (unsigned-byte 8)))

(defexceptions fr
  :place (fr-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:breakpoint +exc-halt+) (:undescribed +exc-undescribed+)))

(defregs fr
  (gpr :count 16 :width 32 :role :gpr :slot fr-r)
  (ps :width 32 :role :flags :codes (c v z n d0 d1) :slot fr-ps
      :fields ((c 0) (v 1) (z 2) (n 3) (i 4) (s 5) (sv 6) (t-flag 8) (d0 9) (d1 10))))

(defcontrol fr
  :pc (fr-pc cpu)
  :npc (fr-npc cpu)
  :addr-width 32
  :insn-bytes 2
  :rel-base :pc)

(defmem fr :order :big :addr-width 32)

;;; ---- PS / CCR / ILM / Dedicated register helpers ----

(defun fr-ps-ccr (cpu)
  (declare (type fr cpu))
  (logand (fr-ps cpu) #x7F))

(defun fr-ps-ilm (cpu)
  (declare (type fr cpu))
  (ldb (byte 5 16) (fr-ps cpu)))

(defun fr-set-ps (cpu new-ps)
  "Write PS (preserving reserved bits) and swap R15 between SSP (S=0) and USP (S=1)."
  (declare (type fr cpu) (type (unsigned-byte 32) new-ps))
  (let* ((old-ps (fr-ps cpu))
         (masked (logand new-ps #x001F077F))
         (old-s (logbitp 5 old-ps))
         (new-s (logbitp 5 masked)))
    (unless (eq old-s new-s)
      (if old-s
          (setf (fr-usp cpu) (aref (fr-r cpu) 15))
          (setf (fr-ssp cpu) (aref (fr-r cpu) 15)))
      (setf (aref (fr-r cpu) 15)
            (if new-s (fr-usp cpu) (fr-ssp cpu))))
    (setf (fr-ps cpu) masked))
  0)

(defun fr-set-ccr (cpu new-ccr)
  (declare (type fr cpu) (type (unsigned-byte 32) new-ccr))
  (fr-set-ps cpu (logior (logand (fr-ps cpu) (lognot #x7F))
                         (logand new-ccr #x7F))))

(defun fr-set-ilm (cpu new-ilm)
  "Update ILM per FR60 rule: if current ILM >= 16 and new < 16, sets new + 16."
  (declare (type fr cpu) (type (unsigned-byte 32) new-ilm))
  (let* ((old (fr-ps-ilm cpu))
         (v (logand new-ilm #x1F))
         (eff (if (and (>= old 16) (< v 16)) (+ v 16) v)))
    (setf (fr-ps cpu) (logior (logand (fr-ps cpu) (lognot #x001F0000))
                              (ash eff 16))))
  0)

(defun fr-get-rs (cpu rs)
  "Read dedicated register RS: 0=TBR, 1=RP, 2=SSP, 3=USP, 4=MDH, 5=MDL."
  (declare (type fr cpu) (type (unsigned-byte 32) rs))
  (case rs
    (0 (fr-tbr cpu))
    (1 (fr-rp cpu))
    (2 (if (logbitp 5 (fr-ps cpu)) (fr-ssp cpu) (aref (fr-r cpu) 15)))
    (3 (if (logbitp 5 (fr-ps cpu)) (aref (fr-r cpu) 15) (fr-usp cpu)))
    (4 (fr-mdh cpu))
    (5 (fr-mdl cpu))
    (t 0)))

(defun fr-set-rs (cpu rs val)
  "Write dedicated register RS: 0=TBR, 1=RP, 2=SSP, 3=USP, 4=MDH, 5=MDL."
  (declare (type fr cpu) (type (unsigned-byte 32) rs val))
  (let ((w (wrap 32 val)))
    (case rs
      (0 (setf (fr-tbr cpu) w))
      (1 (setf (fr-rp cpu) w))
      (2 (setf (fr-ssp cpu) w)
         (when (not (logbitp 5 (fr-ps cpu)))
           (setf (aref (fr-r cpu) 15) w)))
      (3 (setf (fr-usp cpu) w)
         (when (logbitp 5 (fr-ps cpu))
           (setf (aref (fr-r cpu) 15) w)))
      (4 (setf (fr-mdh cpu) w))
      (5 (setf (fr-mdl cpu) w))))
  0)

(defun fr-push-ssp (cpu val)
  (declare (type fr cpu) (type (unsigned-byte 32) val))
  (let ((sp (wrap 32 (- (fr-get-rs cpu 2) 4))))
    (fr-set-rs cpu 2 sp)
    (mem-write 32 sp (wrap 32 val) :big))
  0)

(defun fr-pop-ssp (cpu)
  (declare (type fr cpu))
  (let* ((sp (fr-get-rs cpu 2))
         (v (mem-read 32 sp :big)))
    (fr-set-rs cpu 2 (wrap 32 (+ sp 4)))
    v))

;;; ---- Condition flags & branches ----

(defun fr-set-nz (cpu r)
  (declare (type fr cpu) (type (unsigned-byte 32) r))
  (let* ((u (wrap 32 r))
         (n (if (logbitp 31 u) 8 0))
         (z (if (= u 0) 4 0)))
    (setf (fr-ps cpu) (logior (logand (fr-ps cpu) (lognot #xC)) n z)))
  0)

(defun fr-set-nzv-bits (cpu r v-p)
  (declare (type fr cpu) (type (unsigned-byte 32) r))
  (let* ((u (wrap 32 r))
         (n (if (logbitp 31 u) 8 0))
         (z (if (= u 0) 4 0))
         (v (if v-p 2 0)))
    (setf (fr-ps cpu) (logior (logand (fr-ps cpu) (lognot #xE)) n z v)))
  0)

(defun fr-set-nzvc-add (cpu a b cin)
  "Compute A + B + CIN, updating N, Z, V, C and returning 32-bit result."
  (declare (type fr cpu) (type (unsigned-byte 32) a b cin))
  (let* ((sum64 (+ (the (unsigned-byte 64) a) b cin))
         (res (wrap 32 sum64))
         (sa (logbitp 31 a))
         (sb (logbitp 31 b))
         (sr (logbitp 31 res))
         (v-p (and (eq sa sb) (not (eq sa sr))))
         (c-p (/= (ash sum64 -32) 0))
         (n (if sr 8 0))
         (z (if (= res 0) 4 0))
         (v (if v-p 2 0))
         (c (if c-p 1 0)))
    (setf (fr-ps cpu) (logior (logand (fr-ps cpu) (lognot #xF)) n z v c))
    res))

(defun fr-set-nzvc-sub (cpu a b cin)
  "Compute A - B - CIN (borrow flag C=1 when borrow occurs), returning 32-bit result."
  (declare (type fr cpu) (type (unsigned-byte 32) a b cin))
  (let* ((sub (+ (the (unsigned-byte 64) b) cin))
         (diff (wrap 32 (- a sub)))
         (sa (logbitp 31 a))
         (sb (logbitp 31 b))
         (sr (logbitp 31 diff))
         (v-p (and (not (eq sa sb)) (not (eq sa sr))))
         (c-p (< a sub))
         (n (if sr 8 0))
         (z (if (= diff 0) 4 0))
         (v (if v-p 2 0))
         (c (if c-p 1 0)))
    (setf (fr-ps cpu) (logior (logand (fr-ps cpu) (lognot #xF)) n z v c))
    diff))

(defun fr-cond-p (cpu cc)
  "Evaluate FR branch condition code CC (0..15)."
  (declare (type fr cpu) (type (unsigned-byte 32) cc))
  (let* ((ps (fr-ps cpu))
         (n (logbitp 3 ps))
         (z (logbitp 2 ps))
         (v (logbitp 1 ps))
         (c (logbitp 0 ps)))
    (case cc
      (0  t)                             ; BRA
      (1  nil)                           ; BNO
      (2  z)                             ; BEQ
      (3  (not z))                       ; BNE
      (4  c)                             ; BC
      (5  (not c))                       ; BNC
      (6  n)                             ; BN
      (7  (not n))                       ; BP
      (8  v)                             ; BV
      (9  (not v))                       ; BNV
      (10 (not (eq v n)))                ; BLT: V^N == 1
      (11 (eq v n))                      ; BGE: V^N == 0
      (12 (or (not (eq v n)) z))         ; BLE: (V^N)|Z == 1
      (13 (and (eq v n) (not z)))        ; BGT: (V^N)|Z == 0
      (14 (or c z))                      ; BLS: C|Z == 1
      (15 (and (not c) (not z)))         ; BHI: C|Z == 0
      (t nil))))

(defun fr-next-u16 (cpu)
  (declare (type fr cpu))
  (let* ((npc (fr-npc cpu))
         (w (with-isa (fr) (mem 16 npc))))
    (setf (fr-npc cpu) (wrap 32 (+ npc 2)))
    w))

(defun fr-next-u32 (cpu)
  (declare (type fr cpu))
  (let* ((npc (fr-npc cpu))
         (w (with-isa (fr) (mem 32 npc))))
    (setf (fr-npc cpu) (wrap 32 (+ npc 4)))
    w))
