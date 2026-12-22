;;;; src/isa/i4004/state.lisp - Intel 4004 architectural state, registers, stack, and MCS-4 RAM/I/O.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.i4004)

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)

(defstruct (i4004 (:conc-name i4004-))
  (a 0 :type (unsigned-byte 8))
  (cy 0 :type (unsigned-byte 8))
  (r (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
     :type (simple-array (unsigned-byte 8) (16)))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (stack (make-array 3 :element-type '(unsigned-byte 16) :initial-element 0)
     :type (simple-array (unsigned-byte 16) (3)))
  (sp 0 :type (unsigned-byte 8))
  (ram-main (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0)
     :type (simple-array (unsigned-byte 8) (2048)))
  (ram-stat (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
     :type (simple-array (unsigned-byte 8) (512)))
  (ram-out (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
     :type (simple-array (unsigned-byte 8) (32)))
  (rom-port (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
     :type (simple-array (unsigned-byte 8) (16)))
  (src 0 :type (unsigned-byte 8))
  (bank 0 :type (unsigned-byte 8))
  (test-pin 1 :type (unsigned-byte 8))
  (wpm-hi 0 :type (unsigned-byte 8))
  (wpm-latch 0 :type (unsigned-byte 8))
  (cycles 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (stop 0 :type (unsigned-byte 8)))

(defexceptions i4004
  :place (i4004-exc cpu)
  :kinds ((:illegal +exc-illegal+)))

(defregs i4004
  (a :width 4 :storage 8 :role :gpr :slot i4004-a)
  (cy :width 1 :storage 8 :role :flags :codes t :slot i4004-cy :fields ((c 0)))
  (gpr :count 16 :width 4 :storage 8 :role :gpr :slot i4004-r))

(defcontrol i4004
  :pc (i4004-pc cpu)
  :npc (i4004-npc cpu)
  :addr-width 12
  :insn-bytes :variable
  :rel-base :pc)

(defmem i4004 :order :little :addr-width 12)

;;; ---- PC, immediate byte fetch, stack, and MCS-4 RAM helpers ----

(defun i4004-next-u8 (cpu)
  "Fetch the second byte of a 2-byte instruction at NPC and advance NPC (mod 4096)."
  (declare (type i4004 cpu))
  (let* ((npc (logand (i4004-npc cpu) #xFFF))
         (b (with-isa (i4004) (mem 8 npc))))
    (declare (type (unsigned-byte 16) npc)
             (type (unsigned-byte 8) b))
    (setf (i4004-npc cpu) (logand (+ npc 1) #xFFF))
    (setf (i4004-cycles cpu) (+ (i4004-cycles cpu) 1))
    b))

(defun i4004-push-pc (cpu addr)
  "Push 12-bit return address onto the 3-level hardware return stack."
  (declare (type i4004 cpu) (type (unsigned-byte 16) addr))
  (let ((sp (i4004-sp cpu)))
    (declare (type (unsigned-byte 8) sp))
    (setf (aref (i4004-stack cpu) sp) (logand addr #xFFF))
    (setf (i4004-sp cpu) (if (= sp 2) 0 (+ sp 1))))
  0)

(defun i4004-pop-pc (cpu)
  "Pop 12-bit return address from the 3-level hardware return stack."
  (declare (type i4004 cpu))
  (let* ((sp (i4004-sp cpu))
         (prev (if (= sp 0) 2 (- sp 1))))
    (declare (type (unsigned-byte 8) sp prev))
    (setf (i4004-sp cpu) prev)
    (logand (aref (i4004-stack cpu) prev) #xFFF)))

(defun i4004-ram-main-idx (cpu)
  (declare (type i4004 cpu))
  (logior (ash (logand (i4004-bank cpu) 7) 8)
          (logand (i4004-src cpu) #xFF)))

(defun i4004-ram-stat-idx (cpu ch)
  (declare (type i4004 cpu) (type (unsigned-byte 8) ch))
  (logior (ash (logand (i4004-bank cpu) 7) 6)
          (ash (ash (logand (i4004-src cpu) #xFF) -4) 2)
          (logand ch 3)))

(defun i4004-ram-out-idx (cpu)
  (declare (type i4004 cpu))
  (logior (ash (logand (i4004-bank cpu) 7) 2)
          (logand (ash (i4004-src cpu) -6) 3)))

(defun i4004-kbp (a)
  "Convert 1-of-4 keyboard code in A to 1..4; 0->0; multiple bits->15."
  (declare (type (unsigned-byte 8) a))
  (let ((x (logand a #xF)))
    (cond ((= x 0) 0)
          ((= x 1) 1)
          ((= x 2) 2)
          ((= x 4) 3)
          ((= x 8) 4)
          (t 15))))

(defun i4004-jcn-p (cpu cn)
  "Evaluate JCN 4-bit condition CN (bit3=invert, bit2=A==0, bit1=CY==1, bit0=TEST==0)."
  (declare (type i4004 cpu) (type (unsigned-byte 8) cn))
  (let* ((c0 (logbitp 0 cn))
         (c1 (logbitp 1 cn))
         (c2 (logbitp 2 cn))
         (inv (logbitp 3 cn))
         (hit (or (and c2 (= (logand (i4004-a cpu) #xF) 0))
                  (and c1 (/= (i4004-cy cpu) 0))
                  (and c0 (= (i4004-test-pin cpu) 0)))))
    (if inv (not hit) hit)))
