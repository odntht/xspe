;;;; state.lisp - Ubicom IP2K architectural state, SPRs, data SRAM, call stack, flags, control.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.ip2k)

(defstruct (ip2k (:conc-name ip2k-))
  (w 0 :type (unsigned-byte 8))
  (status 0 :type (unsigned-byte 8))
  (fr (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
      :type (simple-array (unsigned-byte 8) (256)))
  (ram (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)
       :type (simple-array (unsigned-byte 8) (4096)))
  (stack (make-array 16 :element-type '(unsigned-byte 16) :initial-element 0)
         :type (simple-array (unsigned-byte 16) (16)))
  (sp-hw 0 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (skip 0 :type (unsigned-byte 8))
  (exc 0 :type (unsigned-byte 8))
  (stop 0 :type (unsigned-byte 8)))

;;; SPR addresses (IP2022 manual Table 4-2 & cpu/ip2k.cpu)
(defconstant +spr-addrsel+ #x02)
(defconstant +spr-iph+     #x04)
(defconstant +spr-ipl+     #x05)
(defconstant +spr-sph+     #x06)
(defconstant +spr-spl+     #x07)
(defconstant +spr-pch+     #x08)
(defconstant +spr-pcl+     #x09)
(defconstant +spr-w+       #x0A)
(defconstant +spr-status+  #x0B)
(defconstant +spr-dph+     #x0C)
(defconstant +spr-dpl+     #x0D)
(defconstant +spr-spdreg+  #x0E)
(defconstant +spr-mulh+    #x0F)
(defconstant +spr-addrh+   #x10)
(defconstant +spr-addrl+   #x11)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ip2k-prop (key)
    (model-prop (isa-model 'ip2k) key))
  (defun ip2k-model-has (feature)
    (model-has-all (isa-model 'ip2k) (list feature)))
  (defun ip2k-model-value (key)
    (ip2k-prop key)))

(defregs ip2k
  (w :width 8 :slot ip2k-w)
  (status :width 8 :role :flags :codes (c dc z) :slot ip2k-status
          :fields ((c 0) (dc 1) (z 2) (bo 3) (wd 4) (pa0 5) (pa1 6) (pa2 7))))

(defcontrol ip2k
  :pc (ip2k-pc cpu)
  :npc (ip2k-npc cpu)
  :addr-width 16
  :insn-bytes 2
  :rel-base :pc)

(defexceptions ip2k
  :place (ip2k-exc cpu)
  :exit (return-from ip2k-sem 0)
  :kinds ((:illegal 1) (:break 2) (:breakx 3)))

(defmem ip2k :order :big :addr-width 16)

(defun ip2k-eff-ram-addr (cpu reg)
  "Compute 12-bit SRAM address for indirect (reg=0 -> IPH:IPL) or DP/SP offset (reg>=#x100)."
  (declare (type ip2k cpu) (type (unsigned-byte 16) reg))
  (let ((fr (ip2k-fr cpu)))
    (if (= reg 0)
        (logand (logior (ash (aref fr +spr-iph+) 8) (aref fr +spr-ipl+)) #xFFF)
        (let* ((off (logand reg #xFF))
               (use-sp (/= (logand (aref fr +spr-addrsel+) 1) 0))
               (hi (if use-sp (aref fr +spr-sph+) (aref fr +spr-dph+)))
               (lo (if use-sp (aref fr +spr-spl+) (aref fr +spr-dpl+)))
               (base (logior (ash hi 8) lo)))
          (logand (+ base off) #xFFF)))))

(defun ip2k-read-fr (cpu reg)
  "Read 8-bit file register REG (0 indirect, #x01..#xFF direct, #x100..#x1FF DP/SP+offset)."
  (declare (type ip2k cpu) (type (unsigned-byte 16) reg))
  (let ((r (logand reg #x1FF)))
    (cond
      ((= r #x0A) (ip2k-w cpu))
      ((= r #x0B) (ip2k-status cpu))
      ((= r #x09) (logand (ip2k-pc cpu) #xFF))
      ((= r #x08) (logand (ash (ip2k-pc cpu) -8) #xFF))
      ((or (= r 0) (>= r #x100))
       (aref (ip2k-ram cpu) (ip2k-eff-ram-addr cpu r)))
      (t (aref (ip2k-fr cpu) r)))))

(defun ip2k-write-fr (cpu reg val)
  "Write 8-bit VAL to file register REG."
  (declare (type ip2k cpu) (type (unsigned-byte 16) reg) (type (unsigned-byte 32) val))
  (let ((r (logand reg #x1FF))
        (v (logand val #xFF)))
    (cond
      ((= r #x0A) (setf (ip2k-w cpu) v))
      ((= r #x0B) (setf (ip2k-status cpu) v))
      ((= r #x09)
       (setf (ip2k-npc cpu) (logior (logand (ip2k-npc cpu) #xFF00) v)))
      ((= r #x08)
       (setf (ip2k-npc cpu) (logior (ash v 8) (logand (ip2k-npc cpu) #xFF))))
      ((or (= r 0) (>= r #x100))
       (setf (aref (ip2k-ram cpu) (ip2k-eff-ram-addr cpu r)) v))
      (t (setf (aref (ip2k-fr cpu) r) v)))
    v))

(defun ip2k-lreg-p (reg)
  "True if 9-bit REG is one of 16-bit pointer low bytes (IPL=5, SPL=7, DPL=13, ADDRL=17)."
  (declare (type (unsigned-byte 16) reg))
  (let ((r (logand reg #x1FF)))
    (or (= r 5) (= r 7) (= r 13) (= r 17))))

(defun ip2k-add16-fr (cpu reg delta)
  "Perform 16-bit addition (+ pair delta) when REG is an Lreg, else 8-bit update, returning low 8 bits."
  (declare (type ip2k cpu) (type (unsigned-byte 16) reg) (type (signed-byte 32) delta))
  (let ((r (logand reg #x1FF)))
    (if (ip2k-lreg-p r)
        (let* ((fr (ip2k-fr cpu))
               (hi (aref fr (- r 1)))
               (lo (aref fr r))
               (v16 (logand (+ (logior (ash hi 8) lo) delta) #xFFFF)))
          (setf (aref fr (- r 1)) (logand (ash v16 -8) #xFF)
                (aref fr r) (logand v16 #xFF))
          (logand v16 #xFF))
        (let ((v8 (logand (+ (ip2k-read-fr cpu r) delta) #xFF)))
          (ip2k-write-fr cpu r v8)))))

(defun ip2k-push-pc (cpu addr)
  (declare (type ip2k cpu) (type (unsigned-byte 16) addr))
  (let ((sp (logand (ip2k-sp-hw cpu) #xF)))
    (setf (aref (ip2k-stack cpu) sp) addr
          (ip2k-sp-hw cpu) (logand (+ sp 1) #xF))))

(defun ip2k-pop-pc (cpu)
  (declare (type ip2k cpu))
  (let ((sp (logand (- (ip2k-sp-hw cpu) 1) #xF)))
    (setf (ip2k-sp-hw cpu) sp)
    (aref (ip2k-stack cpu) sp)))

(defun ip2k-push-byte (cpu val)
  (declare (type ip2k cpu) (type (unsigned-byte 8) val))
  (let* ((fr (ip2k-fr cpu))
         (sp (logand (logior (ash (aref fr +spr-sph+) 8) (aref fr +spr-spl+)) #xFFF)))
    (setf (aref (ip2k-ram cpu) sp) val)
    (let ((nsp (logand (- sp 1) #xFFF)))
      (setf (aref fr +spr-sph+) (logand (ash nsp -8) #xFF)
            (aref fr +spr-spl+) (logand nsp #xFF)))))

(defun ip2k-pop-byte (cpu)
  (declare (type ip2k cpu))
  (let* ((fr (ip2k-fr cpu))
         (sp (logand (logior (ash (aref fr +spr-sph+) 8) (aref fr +spr-spl+)) #xFFF))
         (nsp (logand (+ sp 1) #xFFF))
         (v (aref (ip2k-ram cpu) nsp)))
    (setf (aref fr +spr-sph+) (logand (ash nsp -8) #xFF)
          (aref fr +spr-spl+) (logand nsp #xFF))
    v))
