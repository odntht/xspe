;;;; psw.lisp - the S/370 PSW in its BC and EC modes, and the interruptions that swap it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The state holds the PSW as its doubleword as last loaded (s390-psw-hi), with the
;;;; condition code, the program mask and the instruction address apart (cc, pm,
;;;; pc). The two formats ([S370POP] 4-6 to 4-9), bits MSB-0:
;;;;
;;;;   EC (bit 12 one): 1 PER, 5 DAT, 6 I/O mask, 7 external mask, 8-11 key, 13 M, 14 W,
;;;;                    15 P, 16 space (DAS), 18-19 CC, 20-23 program mask, 40-63 address;
;;;;                    0, 2-4, 17 and 24-39 must be zero
;;;;   BC (bit 12 zero): 0-5 the masks of channels 0-5, 6 of channels 6 and up, 7
;;;;                    external, 8-11 key, 13-15 as EC, 16-31 interruption code,
;;;;                    32-33 ILC, 34-35 CC, 36-39 program mask, 40-63 address
;;;;
;;;; An interruption ([S370POP] chapter 6) stores the current PSW as the old PSW of
;;;; its class in real storage and loads the class's new PSW; in the EC mode the
;;;; code and the ILC go to the assigned locations (3-46, 3-47) instead of the PSW:
;;;;
;;;;   class        old  new  EC-mode code
;;;;   external      24   88  CPU address 132, code 134
;;;;   SVC           32   96  ILC 137, code 138
;;;;   program       40  104  ILC 141, code 142, translation-exception address 144
;;;;   I/O           56  120  device address 186 (the CSW at 64 is the channel's)
;;;;
;;;; The old PSW's address is the next instruction's, but for the nullifying
;;;; exceptions, segment and page translation, whose instruction runs again
;;;; (6-11, "Types of Instruction Ending"). An exception found when fetching the
;;;; instruction has ILC 1 (6-8, "ILC on Instruction-Fetching Exceptions": 1, 2 or
;;;; 3, as the CPU likes, and the address moved on by as much, but for the two that
;;;; nullify). ILC 0 is only a wrong PSW's, which is not described here.

(in-package :isa.s390)

(defconstant +psw-old-ext+ 24)
(defconstant +psw-old-svc+ 32)
(defconstant +psw-old-prog+ 40)
(defconstant +psw-old-io+ 56)
(defconstant +psw-new-ext+ 88)
(defconstant +psw-new-svc+ 96)
(defconstant +psw-new-prog+ 104)
(defconstant +psw-new-io+ 120)

;; external interruption codes ([S370POP] 6-12 to 6-14) and their subclass masks in CR0 (MSB-0)
(defconstant +ext-ckc+ #x1004)
(defconstant +ext-cpt+ #x1005)
(defconstant +ext-itimer+ #x0080)
(defconstant +ext-key+ #x0040)
(defconstant +ext-emergency+ #x1201)
(defconstant +ext-call+ #x1202)
(defconstant +extpend-key+ 1)                 ; (s390-extpend cpu) bits the machine sets
(defconstant +extpend-itimer+ 2)
(defconstant +extpend-emergency+ 4)           ; SIGNAL PROCESSOR's, of this CPU to itself
(defconstant +extpend-call+ 8)

(defun s370-psw-image (cpu code ilc)
  "the current PSW as a doubleword, with interruption CODE and ILC in it in the BC mode"
  (declare (type s390 cpu) (type (unsigned-byte 16) code) (type (unsigned-byte 8) ilc))
  (let ((hi (s390-psw-hi cpu))
        (ia (logand (s390-pc cpu) #xFFFFFF)))
    (declare (type (unsigned-byte 64) hi ia))
    (the (unsigned-byte 64)
         (if (s370-ec-p cpu)
             (logior (logand hi #xFFFFC00000000000)              ; bits 0-17
                     (ash (s390-cc cpu) 44) (ash (s390-pm cpu) 40) ia)
             (logior (logand hi #xFFFF000000000000)              ; bits 0-15
                     (ash code 32) (ash (logand ilc 3) 30)
                     (ash (s390-cc cpu) 28) (ash (s390-pm cpu) 24) ia)))))

(defun s370-psw-valid-p (v)
  "true when doubleword V is a PSW this model takes: an EC-mode PSW has zeros in bits 0, 2-4, 16, 17
   and 24-39 (bit 16 is DAS's, which this model has not) ([S370POP] 10-20, 6-9 'Early Exception
   Recognition')"
  (declare (type (unsigned-byte 64) v))
  (or (= (bit-at v 51) 0)
      (= (logand v #xB800C0FFFF000000) 0)))

(defun s370-set-psw (cpu v)
  "make doubleword V the current PSW: the mode's CC, program mask and address taken out of it"
  (declare (type s390 cpu) (type (unsigned-byte 64) v))
  (setf (s390-psw-hi cpu) v
        (s390-amode cpu) 24)
  (if (= (bit-at v 51) 1)
      (setf (s390-cc cpu) (bit-field v 44 2) (s390-pm cpu) (bit-field v 40 4))
      (setf (s390-cc cpu) (bit-field v 28 2) (s390-pm cpu) (bit-field v 24 4)))
  (setf (s390-pc cpu) (logand v #xFFFFFF)
        (s390-npc cpu) (logand v #xFFFFFF))
  nil)

(defun s370-swap (cpu old new code ilc)
  "an interruption: the current PSW (CODE and ILC in it in the BC mode) stored at real OLD, the PSW
   at real NEW loaded"
  (declare (type s390 cpu) (type (unsigned-byte 32) old new) (type (unsigned-byte 16) code)
           (type (unsigned-byte 8) ilc))
  (s370-real-write cpu old 64 (s370-psw-image cpu code ilc))
  (s370-set-psw cpu (s370-real-read cpu new 64))
  nil)

(defun s370-program-interrupt (cpu)
  "take the program or SVC interruption of the pending exception (s390-exc); the exception cleared"
  (declare (type s390 cpu))
  (let* ((code (s390-exc cpu))
         (ilc (s390-ilc cpu))
         (ec (s370-ec-p cpu))
         (nullify (or (= code +exc-segment+) (= code +exc-page+))))
    (declare (type (unsigned-byte 16) code) (type (unsigned-byte 8) ilc))
    (setf (s390-exc cpu) 0)
    (unless nullify
      (setf (s390-pc cpu) (logand (+ (s390-pc cpu) (* 2 ilc)) #xFFFFFF)))
    (if (= code +exc-svc+)
        (let ((svc (s390-svc-code cpu)))
          (when ec
            (s370-real-write cpu 136 16 (* 2 ilc))
            (s370-real-write cpu 138 16 svc))
          (s370-swap cpu +psw-old-svc+ +psw-new-svc+ svc ilc))
        (progn
          (when ec
            (s370-real-write cpu 140 16 (* 2 ilc))
            (s370-real-write cpu 142 16 code))
          (when (or (= code +exc-segment+) (= code +exc-page+))
            (s370-real-write cpu 144 32 (s390-tea cpu)))
          (s370-swap cpu +psw-old-prog+ +psw-new-prog+ code ilc))))
  nil)

(defun s370-ext-code (cpu)
  "the code of the external interruption that is pending and enabled (PSW bit 7, the CR0 subclass
   masks), by priority ([S370POP] 6-10, 6-11): the interval timer and the interrupt key, both in one code, the
   emergency signal, the external call, the clock comparator, the CPU timer; 0 for none"
  (declare (type s390 cpu))
  (let* ((p (s390-extpend cpu))
         (low (logior (if (and (= (cr32-bit 0 24) 1) (/= (logand p +extpend-itimer+) 0)) +ext-itimer+ 0)
                      (if (and (= (cr32-bit 0 25) 1) (/= (logand p +extpend-key+) 0)) +ext-key+ 0))))
    (declare (type (unsigned-byte 8) p) (type (unsigned-byte 16) low))
    (the (unsigned-byte 16)
         (cond ((= (psw-bit 7) 0) 0)
               ((/= low 0) low)
               ((and (= (cr32-bit 0 17) 1) (/= (logand p +extpend-emergency+) 0)) +ext-emergency+)
               ((and (= (cr32-bit 0 18) 1) (/= (logand p +extpend-call+) 0)) +ext-call+)
               ((and (= (cr32-bit 0 20) 1) (> (s390-tod cpu) (s390-ckc cpu))) +ext-ckc+)
               ((and (= (cr32-bit 0 21) 1) (= (bit-at (s390-cpt cpu) 63) 1)) +ext-cpt+)
               (t 0)))))

(defun s370-io-mask (cpu)
  "the channels enabled for I/O interruptions, channel N at bit 31-N: in the EC mode PSW bit 6 and
   CR2; in the BC mode PSW bits 0-5 for channels 0-5, bit 6 with CR2 for the others ([S370POP] 6-26)"
  (declare (type s390 cpu))
  (let ((cr2 (logand (aref (s390-cr cpu) 2) #xFFFFFFFF)))
    (declare (type (unsigned-byte 32) cr2))
    (the (unsigned-byte 32)
         (if (s370-ec-p cpu)
             (if (= (psw-bit 6) 1) cr2 0)
             (logior (ash (bit-field (s390-psw-hi cpu) 58 6) 26)
                     (if (= (psw-bit 6) 1) (logand cr2 #x03FFFFFF) 0))))))

(defun s370-interrupts (cpu)
  "take the enabled external or I/O interruption that is pending, between instructions -> 1 when one
   was taken. The channels' (s390-io-take, io.lisp) when the machine says one is pending"
  (declare (type s390 cpu))
  (let ((x (s370-ext-code cpu)))
    (declare (type (unsigned-byte 16) x))
    (cond ((/= x 0)
           ;; the requests that were held are the interruption's now; the clocks' stay while their condition does
           (let ((done (cond ((< x #x100)
                              (logior (if (/= (logand x +ext-key+) 0) +extpend-key+ 0)
                                      (if (/= (logand x +ext-itimer+) 0) +extpend-itimer+ 0)))
                             ((= x +ext-emergency+) +extpend-emergency+)
                             ((= x +ext-call+) +extpend-call+)
                             (t 0))))
             (declare (type (unsigned-byte 8) done))
             (setf (s390-extpend cpu) (logand (s390-extpend cpu) (logxor done #xFF))))
           ;; the signalling CPU's address with a code whose bit 6 is one, in both modes; else zeros, in the EC mode
           (cond ((/= (logand x #x200) 0) (s370-real-write cpu 132 16 (s390-cpuad cpu)))
                 ((s370-ec-p cpu) (s370-real-write cpu 132 16 0)))
           (when (s370-ec-p cpu) (s370-real-write cpu 134 16 x))
           (s370-swap cpu +psw-old-ext+ +psw-new-ext+ x 0)
           1)
          ((and (/= (s390-iopend cpu) 0) (= (s390-chanset cpu) 0))   ; a disconnected channel set's wait (4-43)
           (let ((m (s370-io-mask cpu)))
             (declare (type (unsigned-byte 32) m))
             (if (= m 0)
                 0
                 (let ((dev (s390-io-take cpu m)))
                   (declare (type (unsigned-byte 32) dev))
                   (if (= dev #xFFFFFFFF)
                       0
                       (progn
                         (when (s370-ec-p cpu) (s370-real-write cpu 186 16 dev))
                         (s370-swap cpu +psw-old-io+ +psw-new-io+ (wrap 16 dev) 0)
                         1))))))
          (t 0))))

(defun s370-wait-p (cpu)
  "true when the PSW is in the wait state (bit 14)"
  (declare (type s390 cpu))
  (= (psw-bit 14) 1))
