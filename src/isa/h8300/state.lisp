;;;; state.lisp - the H8/300 family state: ER0-ER7, CCR, EXR, MACH/MACL, VBR/SBR, control flow, memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.h8300)

(defstruct (h8-cpu (:conc-name h8-))
  (er (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (ccr #x80 :type (unsigned-byte 8))
  (exr #x07 :type (unsigned-byte 8))
  (mach 0 :type (unsigned-byte 32))
  (macl 0 :type (unsigned-byte 32))
  (vbr 0 :type (unsigned-byte 32))
  (sbr #xFFFFFF00 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 16))
  (stop 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8))
  (irq 0 :type (unsigned-byte 8))
  (ivec 0 :type (unsigned-byte 8)))

;;; pending exceptions (h8-exc)
(defconstant +exc-illegal+ 1)
(defconstant +exc-trapa0+ 2)
(defconstant +exc-trapa1+ 3)
(defconstant +exc-trapa2+ 4)
(defconstant +exc-trapa3+ 5)
(defconstant +exc-bpt+ 6)
(defconstant +exc-refused+ #xFF)

(defconstant +refused-undescribed+ 1)

(defregs h8-cpu
  (er :count 8 :width 32 :role :gpr :slot h8-er)
  (ccr :width 8 :role :flags :codes (c v z n h) :slot h8-ccr
       :fields ((c 0) (v 1) (z 2) (n 3) (u 4) (h 5) (ui 6) (i 7)))
  (exr :width 8 :slot h8-exr
       :fields ((imask 0 3) (tr 7)))
  (mach :width 32 :slot h8-mach)
  (macl :width 32 :slot h8-macl)
  (vbr :width 32 :slot h8-vbr)
  (sbr :width 32 :slot h8-sbr))

(defcontrol h8-cpu :pc (h8-pc cpu) :npc (h8-npc cpu) :addr-width 32 :insn-bytes :variable :rel-base :pc)

(defexceptions h8-cpu :place (h8-exc cpu)
  :exit (return-from h8-sem 0)
  :kinds ((:illegal +exc-illegal+)
          (:trapa0 +exc-trapa0+)
          (:trapa1 +exc-trapa1+)
          (:trapa2 +exc-trapa2+)
          (:trapa3 +exc-trapa3+)
          (:bpt +exc-bpt+)
          (:refused +exc-refused+)))

(defmem h8-cpu :order :be :addr-width 32)

(defmacro refuse (code)
  `(progn (setf (h8-refused cpu) ,code) (raise :refused)))

(defmacro addr-mask (a)
  `(logand (the (unsigned-byte 32) ,a)
           (prop-case :addr-bits (16 #xFFFF) (24 #xFFFFFF) (t #xFFFFFFFF))))

;;; ---- Register view helpers (ER0..ER7, R0..R7 / E0..E7, R0H..R7H / R0L..R7L)

(defh8fn (r8 (unsigned-byte 8)) ((idx (unsigned-byte 32)))
  (let ((n (logand idx 7))
        (w (reg er (logand idx 7))))
    (declare (ignorable n))
    (if (< idx 8)
        (ldb (byte 8 8) w)
        (ldb (byte 8 0) w))))

(defh8fn set-r8 ((idx (unsigned-byte 32)) (val (unsigned-byte 8)))
  (let* ((n (logand idx 7))
         (w (reg er n))
         (nw (if (< idx 8)
                 (logior (logand w #xFFFF00FF) (ash (the (unsigned-byte 32) val) 8))
                 (logior (logand w #xFFFFFF00) (the (unsigned-byte 32) val)))))
    (set-reg er n nw)
    0))

(defh8fn (r16 (unsigned-byte 16)) ((idx (unsigned-byte 32)))
  (let ((w (reg er (logand idx 7))))
    (if (< idx 8)
        (ldb (byte 16 0) w)
        (ldb (byte 16 16) w))))

(defh8fn set-r16 ((idx (unsigned-byte 32)) (val (unsigned-byte 16)))
  (let* ((n (logand idx 7))
         (w (reg er n))
         (nw (if (< idx 8)
                 (logior (logand w #xFFFF0000) (the (unsigned-byte 32) val))
                 (logior (logand w #x0000FFFF) (ash (the (unsigned-byte 32) val) 16)))))
    (set-reg er n nw)
    0))

(defh8fn (r32 (unsigned-byte 32)) ((idx (unsigned-byte 32)))
  (reg er (logand idx 7)))

(defh8fn set-r32 ((idx (unsigned-byte 32)) (val (unsigned-byte 32)))
  (set-reg er (logand idx 7) val)
  0)

(defh8fn (rp (unsigned-byte 32)) ((idx (unsigned-byte 32)))
  (prop-case :reg-bits
    (16 (mcall r16 (logand idx 7)))
    (t (mcall r32 (logand idx 7)))))

(defh8fn set-rp ((idx (unsigned-byte 32)) (val (unsigned-byte 32)))
  (prop-case :reg-bits
    (16 (mcall set-r16 (logand idx 7) (ldb (byte 16 0) val)))
    (t (mcall set-r32 (logand idx 7) val)))
  0)

;;; ---- Memory and instruction stream fetch helpers

(defh8fn (rd8 (unsigned-byte 8)) ((a (unsigned-byte 32)))
  (mem 8 (addr-mask a)))

(defh8fn (rd16 (unsigned-byte 16)) ((a (unsigned-byte 32)))
  (mem 16 (addr-mask a)))

(defh8fn (rd32 (unsigned-byte 32)) ((a (unsigned-byte 32)))
  (mem 32 (addr-mask a)))

(defh8fn wr8 ((a (unsigned-byte 32)) (v (unsigned-byte 8)))
  (set-mem 8 (addr-mask a) v)
  0)

(defh8fn wr16 ((a (unsigned-byte 32)) (v (unsigned-byte 16)))
  (set-mem 16 (addr-mask a) v)
  0)

(defh8fn wr32 ((a (unsigned-byte 32)) (v (unsigned-byte 32)))
  (set-mem 32 (addr-mask a) v)
  0)

(defh8fn (fetch16 (unsigned-byte 16)) ()
  (let* ((a (h8-npc cpu))
         (v (mcall rd16 a)))
    (setf (h8-npc cpu) (addr-mask (+ a 2)))
    v))

(defh8fn (fetch32 (unsigned-byte 32)) ()
  (let* ((a (h8-npc cpu))
         (v (mcall rd32 a)))
    (setf (h8-npc cpu) (addr-mask (+ a 4)))
    v))

(defh8fn (abs8-addr (unsigned-byte 32)) ((a8 (unsigned-byte 32)))
  (prop-case :level
    (1 (logior #xFF00 (logand a8 #xFF)))
    ((2 3) (logior #xFFFF00 (logand a8 #xFF)))
    (t (logior (logand (h8-sbr cpu) #xFFFFFF00) (logand a8 #xFF)))))

(defh8fn (abs16-addr (unsigned-byte 32)) ((a16 (unsigned-byte 32)))
  (addr-mask (wrap 32 (sext 16 (logand a16 #xFFFF)))))

(defh8fn push16 ((v (unsigned-byte 16)))
  (let ((sp (addr-mask (wrap 32 (- (mcall rp 7) 2)))))
    (mcall set-rp 7 sp)
    (mcall wr16 sp v)
    0))

(defh8fn (pop16 (unsigned-byte 16)) ()
  (let* ((sp (mcall rp 7))
         (v (mcall rd16 sp)))
    (mcall set-rp 7 (addr-mask (wrap 32 (+ sp 2))))
    v))

(defh8fn push32 ((v (unsigned-byte 32)))
  (let ((sp (addr-mask (wrap 32 (- (mcall rp 7) 4)))))
    (mcall set-rp 7 sp)
    (mcall wr32 sp v)
    0))

(defh8fn (pop32 (unsigned-byte 32)) ()
  (let* ((sp (mcall rp 7))
         (v (mcall rd32 sp)))
    (mcall set-rp 7 (addr-mask (wrap 32 (+ sp 4))))
    v))

;;; ---- CCR flag helpers

(defmacro set-nzv0 (bits val)
  `(let ((v ,val))
     (set-reg-field ccr n (bit-at v ,(1- bits)))
     (set-reg-field ccr z (if (= v 0) 1 0))
     (set-reg-field ccr v 0)))

(defmacro set-add-flags (bits a b cin res preserve-z)
  (let ((top (1- bits))
        (hbit (ecase bits (8 4) (16 12) (32 28))))
    `(let* ((sa (bit-at ,a ,top))
            (sb (bit-at ,b ,top))
            (sr (bit-at ,res ,top))
            (ha (ldb (byte ,hbit 0) ,a))
            (hb (ldb (byte ,hbit 0) ,b))
            (hcarry (if (>= (+ ha hb ,cin) ,(ash 1 hbit)) 1 0))
            (full (+ (the (unsigned-byte 64) ,a) (the (unsigned-byte 64) ,b) (the (unsigned-byte 64) ,cin)))
            (carry (if (>= full ,(ash 1 bits)) 1 0))
            (ovf (if (and (= sa sb) (/= sa sr)) 1 0)))
       (set-reg-field ccr h hcarry)
       (set-reg-field ccr n sr)
       ,(if preserve-z
            `(when (/= ,res 0) (set-reg-field ccr z 0))
            `(set-reg-field ccr z (if (= ,res 0) 1 0)))
       (set-reg-field ccr v ovf)
       (set-reg-field ccr c carry))))

(defmacro set-sub-flags (bits a b bin res preserve-z)
  (let ((top (1- bits))
        (hbit (ecase bits (8 4) (16 12) (32 28))))
    `(let* ((sa (bit-at ,a ,top))
            (sb (bit-at ,b ,top))
            (sr (bit-at ,res ,top))
            (ha (ldb (byte ,hbit 0) ,a))
            (hb (ldb (byte ,hbit 0) ,b))
            (hborrow (if (< ha (+ hb ,bin)) 1 0))
            (borrow (if (< (the (unsigned-byte 64) ,a)
                           (+ (the (unsigned-byte 64) ,b) (the (unsigned-byte 64) ,bin))) 1 0))
            (ovf (if (and (/= sa sb) (/= sa sr)) 1 0)))
       (set-reg-field ccr h hborrow)
       (set-reg-field ccr n sr)
       ,(if preserve-z
            `(when (/= ,res 0) (set-reg-field ccr z 0))
            `(set-reg-field ccr z (if (= ,res 0) 1 0)))
       (set-reg-field ccr v ovf)
       (set-reg-field ccr c borrow))))
