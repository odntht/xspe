;;;; state.lisp - Microchip PIC architectural state, banked RAM, INDF/FSR, stack, and flags.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.pic)

(defstruct (pic (:conc-name pic-))
  (w 0 :type (unsigned-byte 8))
  ;; STATUS bits: 7=IRP, 6:5=RP1:RP0, 4=nTO, 3=nPD, 2=Z, 1=DC, 0=C (#x18 = TO|PD)
  (status #x18 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (pclath 0 :type (unsigned-byte 8))
  (fsr 0 :type (unsigned-byte 8))
  (bsr 0 :type (unsigned-byte 8))
  (intcon 0 :type (unsigned-byte 8))
  (ram (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
       :type (simple-array (unsigned-byte 8) (512)))
  (stack (make-array 16 :element-type '(unsigned-byte 16) :initial-element 0)
         :type (simple-array (unsigned-byte 16) (16)))
  (sp 0 :type (unsigned-byte 8))
  (skip 0 :type (unsigned-byte 8))
  (exc 0 :type (unsigned-byte 8))
  (stop 0 :type (unsigned-byte 8)))

(defregs pic
  (w :width 8 :slot pic-w)
  (status :width 8 :role :flags :codes (c dc z) :slot pic-status
          :fields ((c 0) (dc 1) (z 2) (pd 3) (to 4) (rp0 5) (rp1 6) (irp 7))))

(defcontrol pic
  :pc (pic-pc cpu)
  :npc (pic-npc cpu)
  :addr-width 16
  :insn-bytes 2
  :rel-base :pc)

(defexceptions pic
  :place (pic-exc cpu)
  :exit (return-from pic-sem 0)
  :kinds ((:illegal 1)))

(defmem pic :order :little :addr-width 16)

(defun pic-set-z (cpu v)
  "Update STATUS.Z from 8-bit value V and return (logand V #xFF)."
  (declare (type pic cpu) (type (unsigned-byte 16) v))
  (let ((r (logand v #xFF)))
    (declare (type (unsigned-byte 8) r))
    (setf (pic-status cpu)
          (if (= r 0)
              (logior (pic-status cpu) #x04)
              (logand (pic-status cpu) #xFB)))
    r))

(defun pic-set-c (cpu c)
  "Set STATUS.C to bit C (0 or 1)."
  (declare (type pic cpu) (type (unsigned-byte 8) c))
  (setf (pic-status cpu)
        (if (/= c 0)
            (logior (pic-status cpu) #x01)
            (logand (pic-status cpu) #xFE)))
  c)

(defun pic-set-dc (cpu dc)
  "Set STATUS.DC to bit DC (0 or 1)."
  (declare (type pic cpu) (type (unsigned-byte 8) dc))
  (setf (pic-status cpu)
        (if (/= dc 0)
            (logior (pic-status cpu) #x02)
            (logand (pic-status cpu) #xFD)))
  dc)

(defun pic-set-cz (cpu c v)
  "Set STATUS.C to C and STATUS.Z from low 8 bits of V."
  (declare (type pic cpu) (type (unsigned-byte 8) c) (type (unsigned-byte 16) v))
  (pic-set-c cpu c)
  (pic-set-z cpu v))

(defun pic-set-cdcz (cpu c dc v)
  "Set STATUS.C, STATUS.DC, and STATUS.Z from V."
  (declare (type pic cpu) (type (unsigned-byte 8) c dc) (type (unsigned-byte 16) v))
  (pic-set-c cpu c)
  (pic-set-dc cpu dc)
  (pic-set-z cpu v))

(defun pic-push (cpu addr)
  "Push 15-bit return address ADDR onto the 16-level hardware stack."
  (declare (type pic cpu) (type (unsigned-byte 16) addr))
  (let ((idx (logand (pic-sp cpu) 15)))
    (declare (type (unsigned-byte 8) idx))
    (setf (aref (pic-stack cpu) idx) (logand addr #x7FFF)
          (pic-sp cpu) (logand (1+ idx) 15)))
  0)

(defun pic-pop (cpu)
  "Pop 15-bit return address from the hardware stack."
  (declare (type pic cpu))
  (let ((idx (logand (1- (pic-sp cpu)) 15)))
    (declare (type (unsigned-byte 8) idx))
    (setf (pic-sp cpu) idx)
    (aref (pic-stack cpu) idx)))

(defun pic-indirect-addr (cpu)
  "Compute 9-bit indirect RAM address IRP:FSR."
  (declare (type pic cpu))
  (logior (ash (logand (pic-status cpu) #x80) 1) (pic-fsr cpu)))

(defun pic-banked-addr (cpu f)
  "Compute 9-bit banked RAM address RP1:RP0:f for 7-bit register offset F."
  (declare (type pic cpu) (type (unsigned-byte 8) f))
  (let ((bank (logand (ash (pic-status cpu) -5) 3))
        (off (logand f #x7F)))
    (declare (type (unsigned-byte 8) bank off))
    (if (>= off #x70)
        off
        (logior (ash bank 7) off))))

(defun pic-read-file (cpu f)
  "Read 8-bit file register F (handling common RAM, mirrored SFRs, and INDF/FSR)."
  (declare (type pic cpu) (type (unsigned-byte 8) f))
  (let ((off (logand f #x7F)))
    (declare (type (unsigned-byte 8) off))
    (cond
      ((>= off #x70) (aref (pic-ram cpu) off))
      ((= off #x00)
       (let ((eff (pic-indirect-addr cpu)))
         (declare (type (unsigned-byte 16) eff))
         (cond ((= (logand eff #x7F) 0) 0)
               ((>= (logand eff #x7F) #x70) (aref (pic-ram cpu) (logand eff #x7F)))
               (t (aref (pic-ram cpu) eff)))))
      ((= off #x02) (logand (pic-pc cpu) #xFF))
      ((= off #x03) (pic-status cpu))
      ((= off #x04) (pic-fsr cpu))
      ((= off #x08) (pic-bsr cpu))
      ((= off #x0A) (logand (pic-pclath cpu) #x1F))
      ((= off #x0B) (pic-intcon cpu))
      (t (aref (pic-ram cpu) (pic-banked-addr cpu off))))))

(defun pic-write-file (cpu f val)
  "Write 8-bit VAL to file register F and return the written 8-bit value."
  (declare (type pic cpu) (type (unsigned-byte 8) f) (type (unsigned-byte 16) val))
  (let ((off (logand f #x7F))
        (v (logand val #xFF)))
    (declare (type (unsigned-byte 8) off v))
    (cond
      ((>= off #x70) (setf (aref (pic-ram cpu) off) v))
      ((= off #x00)
       (let ((eff (pic-indirect-addr cpu)))
         (declare (type (unsigned-byte 16) eff))
         (unless (= (logand eff #x7F) 0)
           (if (>= (logand eff #x7F) #x70)
               (setf (aref (pic-ram cpu) (logand eff #x7F)) v)
               (setf (aref (pic-ram cpu) eff) v)))))
      ((= off #x02)
       (setf (pic-npc cpu) (logior (ash (logand (pic-pclath cpu) #x1F) 8) v)))
      ((= off #x03) (setf (pic-status cpu) v))
      ((= off #x04) (setf (pic-fsr cpu) v))
      ((= off #x08) (setf (pic-bsr cpu) (logand v #x1F)))
      ((= off #x0A) (setf (pic-pclath cpu) (logand v #x1F)))
      ((= off #x0B) (setf (pic-intcon cpu) v))
      (t (setf (aref (pic-ram cpu) (pic-banked-addr cpu off)) v)))
    v))

(defun pic-store-result (cpu f d val)
  "Store 8-bit VAL into W (d = 0) or file register F (d = 1)."
  (declare (type pic cpu) (type (unsigned-byte 8) f d) (type (unsigned-byte 16) val))
  (let ((v (logand val #xFF)))
    (declare (type (unsigned-byte 8) v))
    (if (= d 0)
        (setf (pic-w cpu) v)
        (pic-write-file cpu f v))
    v))
