;;;; chan.lisp - the System/370's channels joined to its CPU and devices: the hooks of src/dev/bus/css and of the ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The CPU's I/O instructions (src/isa/s390/io.lisp) call the channels
;;;; (src/dev/bus/css); the channels call the devices: the unit-record devices
;;;; (ur.lisp), the CKD DASDs (src/dev/storage/ckd, unit N the Nth DASD of the
;;;; configuration) and the 3705s (src/dev/net/c3705, polled on the machine's
;;;; time by ncp-tick). The channels' storage accesses are absolute; the storage keys
;;;; are the CPU's ([S370POP] 3-9, 12-30: a channel's key against the block's,
;;;; fetch protection, the reference and change bits set), and the CAW, the CSW and
;;;; the channel ID are at real 72, 64 and 168 (through the prefix).
;;;;
;;;; A DASD's data are in its own buffer (*ckd-buf*): the channel's bytes are copied
;;;; there before each command, and the bytes the DASD gives are copied back.
;;;; Its writes go to the image's overlay (src/dev/storage/blk): IMAGE.xov beside
;;;; the image, disk N's at (N + 1) x 256 GiB of the wide space (docs/run.md,
;;;; "Disks"). This machine has no option that writes in an image.

(in-package :sys.s390)

(defconstant +overlay-span-bits+ 38)

(declaim (type u32 *dasd-count*) (type u64 *ncp-due*))
(defparameter *dasd-count* 0)
(defparameter *ncp-due* #xFFFFFFFFFFFFFFFF "when a 3705 is next polled, in TOD units; never with none")

;;; ---- the channels' hooks ----------------------------------------------------------------------

(defun dev.bus.css:css-now () (s390-tod *cpu*))

(defun dev.bus.css:css-store-csw (csw)
  (declare (type u64 csw))
  (mem-write 64 (s370-absolute *cpu* 64) csw :be)
  nil)

(defun dev.bus.css:css-store-status (status)
  (declare (type u16 status))
  (mem-write 16 (+ (s370-absolute *cpu* 64) 4) status :be)
  nil)

(defun dev.bus.css:css-caw () (mem-read 32 (s370-absolute *cpu* 72) :be))

(defun dev.bus.css:css-store-chanid (word)
  (declare (type u32 word))
  (mem-write 32 (s370-absolute *cpu* 168) word :be)
  nil)

(defun dev.bus.css:css-check-block (a key write)
  (declare (type u32 a) (type u8 key write))
  (let ((cpu *cpu*))
    (if (>= a (s390-msize cpu))
        2
        (let* ((i (ash a -11)) (k (aref (s390-keys cpu) i)) (acc (ash k -4)))
          (declare (type u32 i) (type u8 k acc))
          (if (and (/= key 0) (/= acc key)
                   (or (= write 1) (/= (logand k +key-f+) 0)))
              1
              (progn
                (setf (aref (s390-keys cpu) i)
                      (logior k +key-r+ (if (= write 1) +key-c+ 0)))
                0))))))

(defun dev.bus.css:css-device-start (kind unit)
  (declare (type u8 kind) (type u16 unit))
  (when (= kind +kind-dasd+) (dev.storage.ckd:ckd-start unit))
  nil)

(defun dev.bus.css:css-device-halt (kind unit)
  (declare (type u8 kind) (type u16 unit) (ignore kind unit))
  nil)

(defun dasd-ccw (unit cmd count chained)
  "a DASD's command, its data through *ckd-buf*"
  (declare (type u16 unit) (type u8 cmd chained) (type u32 count))
  (let ((n (min count 65536)))
    (declare (type u32 n))
    (dotimes (i n) (setf (aref dev.storage.ckd:*ckd-buf* i) (aref *css-buf* i)))
    (let* ((r (dev.storage.ckd:ckd-ccw unit cmd count chained))
           (resid (min count (bit-field r 8 16)))
           (back (min (- count resid) 65536))
           (avail (dev.storage.ckd:ckd-avail unit)))
      (declare (type u32 r resid back avail))
      ;; a read's or sense's bytes (a write's are the channel's own already)
      (when (/= (logand cmd 3) 1)
        (dotimes (i back) (setf (aref *css-buf* i) (aref dev.storage.ckd:*ckd-buf* i))))
      (if (and (> avail count) (/= (logand cmd 3) 1) (/= (logand cmd 3) 3))
          (logior r #x1000000)
          r))))

(defun dev.bus.css:css-device-ccw (kind unit cmd count chained)
  (declare (type u8 kind cmd chained) (type u16 unit) (type u32 count))
  (cond ((= kind +kind-dasd+) (dasd-ccw unit cmd count chained))
        ((= kind +kind-3705+) (dev.net.c3705:c3705-ccw unit cmd count))
        (t (ur-ccw kind unit cmd count))))


;;; ---- the CPU's I/O instructions -----------------------------------------------------------------

(defun io-pending ()
  (setf (s390-iopend *cpu*) (if (css-pending-p) 1 0))
  nil)

(defun isa.s390::s390-io-start (cpu dev fast)
  (declare (type s390 cpu) (type u16 dev) (type u8 fast) (ignore cpu))
  (let ((cc (css-sio dev fast))) (io-pending) cc))

(defun isa.s390::s390-io-test (cpu dev)
  (declare (type s390 cpu) (type u16 dev) (ignore cpu))
  (let ((cc (css-tio dev))) (io-pending) cc))

(defun isa.s390::s390-io-clear (cpu dev)
  (declare (type s390 cpu) (type u16 dev) (ignore cpu))
  (let ((cc (css-clrio dev))) (io-pending) cc))

(defun isa.s390::s390-io-halt (cpu dev device-only)
  (declare (type s390 cpu) (type u16 dev) (type u8 device-only) (ignore cpu device-only))
  (let ((cc (css-hio dev))) (io-pending) cc))

(defun isa.s390::s390-io-tch (cpu chan)
  (declare (type s390 cpu) (type u8 chan) (ignore cpu))
  (css-tch chan))

(defun isa.s390::s390-io-clrch (cpu chan)
  "CLEAR CHANNEL ([S370POP] 13-16): the channel's devices have no program here that a reset would end"
  (declare (type s390 cpu) (type u8 chan) (ignore cpu))
  (if (= (css-tch chan) 3) 3 0))

(defun isa.s390::s390-io-stidc (cpu chan)
  (declare (type s390 cpu) (type u8 chan) (ignore cpu))
  (css-stidc chan))

(defun isa.s390::s390-io-take (cpu mask)
  (declare (type s390 cpu) (type u32 mask))
  (let ((dev (css-take mask)))
    (declare (type u32 dev))
    (setf (s390-iopend cpu) (if (css-pending-p) 1 0))
    (unless (= dev #xFFFFFFFF)
      (say 3 "io " (hex dev 4) " " (hex (mem-read 64 (s370-absolute cpu 64) :be) 16)))
    dev))

;;; ---- the DASDs ----------------------------------------------------------------------------------

(defun dasd-attach (addr p n rw)
  "the next DASD at ADDR over the image named by the N bytes at flat P (RW 1 written in place) -> 1, or 0 (said)"
  (declare (type u16 addr) (type u32 p n rw))
  (let ((u *dasd-count*))
    (declare (type u32 u))
    (cond ((>= u dev.storage.ckd:+ckd-units+)
           (say 0 "s390: DASD " (hex addr 4) ": more than " (udec dev.storage.ckd:+ckd-units+) " DASDs") 0)
          ((= (dev.storage.ckd:ckd-attach u p n) 0)
           (say 0 "s390: DASD " (hex addr 4) ": the image " (text p n) " does not open") 0)
          ((= (css-attach addr +kind-dasd+ u) +css-none+)
           (say 0 "s390: DASD " (hex addr 4) ": the address is taken") 0)
          (t
           (dev.storage.ckd:ckd-set-devnum u addr)
           (dev.storage.ckd:ckd-set-overlay u (ash (+ u 1) +overlay-span-bits+))
           (dev.storage.ckd:ckd-store u u p n rw)
           (setq *dasd-count* (+ u 1))
           (say 1 "s390: DASD " (hex addr 4) " " (hex (dev.storage.ckd:ckd-devtype u) 4) " "
                (udec (dev.storage.ckd:ckd-cyls u)) " cylinders")
           1))))

;;; ---- the communications controllers -------------------------------------------------------------

(defun ncp-tick ()
  "the 3705s whose time has come are polled (src/dev/net/c3705): their clients, their attentions"
  (let ((next (dev.net.c3705:c3705-poll (ash (s390-tod *cpu*) -12))))
    (declare (type u64 next))
    (setq *ncp-due* (if (= next dev.net.c3705:+c3705-never+) #xFFFFFFFFFFFFFFFF (ash next 12)))
    (io-pending))
  nil)
