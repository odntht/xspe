;;;; kmd.lisp - a kernel driver's interface as the description reaches it: ioctl argument structs (their C layout) and ioctl numbers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A GPU host with no Vulkan driver between (src/isa/adreno, src/isa/i915) talks to the kernel's own
;;;; driver through ioctls: each takes a struct of the driver's header, laid out as C lays it out, and a
;;;; request number made from the struct's size. This file has the mechanism, once for every such host;
;;;; each host's kmd.lisp declares its own structs and numbers with it.
;;;;
;;;;   (defkmd-struct drm_gem_close (handle :u32) (pad :u32))   a struct, its fields in the header's order:
;;;;                                                             (field type [count]); a type is :u32 :s32
;;;;                                                             :uint :int :u64 :s64 :ulong :size :ptr :u16
;;;;                                                             :u8, or a struct declared before
;;;;   (kmd-struct "drm_gem_close")       (name size align ((field offset bytes) ...))
;;;;   (kmd-field "drm_gem_close" "pad")  (offset bytes)
;;;;   (kmd-ioc :rw #x64 #x09 "drm_gem_close" [os])  the request number
;;;;   (kmd-sizeof S) (kmd-off S F)       the same as constants, for run time
;;;;
;;;; The layout is LP64's (Linux and FreeBSD on 64-bit hosts): each field at its alignment (its size; a
;;;; struct's, the largest of its fields'), the size a multiple of the alignment.
;;;;
;;;; The request number differs between the kernels ([LINUXIOC], [FBSDIOC]): both put the struct's size at
;;;; bit 16, the type (the driver's letter) at bit 8 and the number at bit 0, but the direction bits are
;;;; another pair. Linux (asm-generic/ioctl.h, as arm64 and x86 take it): write 1 << 30, read 2 << 30, the
;;;; size 14 bits. FreeBSD (sys/ioccom.h): IOC_IN (the caller writes) 80000000h, IOC_OUT (the caller
;;;; reads) 40000000h, the size 13 bits. A read-write request is C0000000h on both; a write-only or a
;;;; read-only one is not. drm-kmod's drivers on FreeBSD take FreeBSD's numbers (libdrm's drm.h includes
;;;; sys/ioccom.h off Linux).

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *kmd-structs* nil "((name size align ((field offset bytes) ...)) ...), the last defined first")

  (defun kmd-type-size (type)
    "a C type of the interfaces, LP64: its size (= its alignment), or a struct's"
    (case type
      ((:u8) 1)
      ((:u16) 2)
      ((:u32 :s32 :uint :int) 4)
      ((:u64 :s64 :ulong :size :ptr) 8)
      (t (let ((s (find type *kmd-structs* :key #'first :test #'string-equal)))
           (if s
               (second s)
               (error "no C type ~S among the interfaces' (u8 u16 u32 s32 uint int u64 s64 ulong size ptr, a struct)"
                      type))))))

  (defun kmd-type-align (type)
    (let ((s (find type *kmd-structs* :key #'first :test #'string-equal)))
      (if s (third s) (kmd-type-size type))))

  (defun kmd-layout (fields)
    "(size align ((field offset bytes) ...)): C's layout, each field at its alignment, the size a multiple of
     the largest; a field (name type) or (name type count)"
    (let ((at 0) (align 1) (out nil))
      (dolist (f fields)
        (destructuring-bind (name type &optional (count 1)) f
          (let ((a (kmd-type-align type)) (b (* count (kmd-type-size type))))
            (setq at (* a (ceiling at a)) align (max align a))
            (push (list (string-downcase (symbol-name name)) at b) out)
            (incf at b))))
      (list (* align (ceiling at align)) align (nreverse out))))

  (defun kmd-struct (name)
    (or (find name *kmd-structs* :key #'first :test #'string-equal)
        (error "no argument struct ~A (defkmd-struct)" name)))

  (defun kmd-field (struct field)
    "(offset bytes) of FIELD of STRUCT"
    (let ((f (find field (fourth (kmd-struct struct)) :key #'first :test #'string-equal)))
      (unless f
        (error "the struct ~A has no field ~A (its fields: ~{~A~^ ~})" struct field
               (mapcar #'first (fourth (kmd-struct struct)))))
      (rest f)))

  (defun kmd-ioc (dir type nr struct &optional (os :linux))
    "the request number of an ioctl of TYPE and NR whose argument is STRUCT (nil: none), DIR :w (the caller
     writes the struct), :r (it reads it), :rw or :none, as OS (:linux or :freebsd) makes it"
    (let ((size (if struct (second (kmd-struct struct)) 0)))
      (ecase os
        (:linux
         (unless (< size (ash 1 14)) (error "~A: ~D bytes, more than Linux's 14 bits of size" struct size))
         (logior (ash (ecase dir (:none 0) (:w 1) (:r 2) (:rw 3)) 30) (ash size 16) (ash type 8) nr))
        (:freebsd
         (unless (< size (ash 1 13)) (error "~A: ~D bytes, more than FreeBSD's 13 bits of size" struct size))
         (logior (ecase dir (:none #x20000000) (:w #x80000000) (:r #x40000000) (:rw #xC0000000))
                 (ash size 16) (ash type 8) nr))))))

(defmacro defkmd-struct (name &rest fields)
  "an ioctl's argument struct, its fields in the header's order: (field type [count])"
  (let ((l (kmd-layout fields)))
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *kmd-structs* (cons '(,(string-downcase (symbol-name name)) ,@l)
                                 (remove ,(string-downcase (symbol-name name)) *kmd-structs* :key #'first
                                         :test #'string=)))
       ',name)))

(defmacro kmd-sizeof (struct) (second (kmd-struct struct)))
(defmacro kmd-off (struct field) (first (kmd-field struct field)))

;;; ---- drm.h: the structs of every DRM driver ([MESAFD], [MESAINTEL]: include/drm-uapi/drm.h, MIT) ------

;; the driver's name (to find a driver's node among /dev/dri/renderD*), a buffer's end
(defkmd-struct drm_version (version_major :int) (version_minor :int) (version_patchlevel :int) (name_len :size)
  (name :ptr) (date_len :size) (date :ptr) (desc_len :size) (desc :ptr))
(defkmd-struct drm_gem_close (handle :u32) (pad :u32))

;; a buffer (PRIME's dma-buf) and a fence (a syncobj's sync file) as a file descriptor, which another device's driver
;; takes. Linux 6.18's own header has a further field after drm_syncobj_handle's pad (point, a timeline's): the kernel
;; takes the shorter struct as one whose point is 0
(defkmd-struct drm_prime_handle (handle :u32) (flags :u32) (fd :s32))
(defkmd-struct drm_syncobj_handle (handle :u32) (flags :u32) (fd :s32) (pad :u32))

;;; ---- a device node's driver: the unix resolute's primitives -------------------------------------------
;;;
;;; A GPU host with no library between (src/isa/i915/drm.lisp) reaches the kernel's driver through these and
;;; no more: open, ioctl and mmap, over a block of bytes the resolute owns, the argument block
;;; (tools/ctil/resolute/unix/unix.c):
;;;
;;;   (host-dev-open path n)          open PATH (PATH and N in decimal when N >= 0): an fd, or -errno
;;;   (host-dev-close fd)
;;;   (host-dev-ioctl fd request)     ioctl(FD, REQUEST, the block): 0, or -errno. REQUEST in Linux's encoding
;;;                                   (KMD-IOC's :linux), which the resolute re-encodes on the BSDs and macOS
;;;                                   (unix/devioc.h); one with no form there (over 8191 bytes) is refused
;;;   (host-dev-arg-clear) (host-dev-arg-set32 off v) (host-dev-arg-set64 off v)
;;;   (host-dev-arg-get32 off) (host-dev-arg-get64 off)
;;;   (host-dev-arg-addr off)         the block's address plus OFF (a pointer an argument struct holds)
;;;   (host-dev-arg-is off text)      1 when the bytes at OFF are TEXT's and a 0
;;;   (host-dev-map fd offset size)   mmap(FD, OFFSET, SIZE) read-write shared: a map number from 1, 0 when it
;;;                                   fails (HOST-DEV-ERRNO says why)
;;;   (host-dev-unmap map) (host-dev-map-write32 map off v) (host-dev-map-read32 map off)
;;;   (host-dev-map-addr map off n)   the address of N bytes of the map at OFF
;;;   (host-dev-map-to-guest map off ea n)  N bytes of the map at OFF copied to guest memory at EA
;;;   (host-dev-guest-addr ea n)      the CPU's address of N bytes of guest memory at EA (a driver that takes user
;;;                                   pages reads and writes them there)
;;;   (host-dev-now-ns)               CLOCK_MONOTONIC in ns (a syncobj wait's absolute timeout)
;;;   (host-dev-watch fd)                the run loop's one wait between two frames wakes when FD, a sync file, is signalled, once,
;;;                                      and runs the kit's entry PRESENT-LOOK -> 1; 0: this run has no such wait, or it takes
;;;                                      no more or not this kind. (host-dev-unwatch fd) before FD is closed
;;;   (host-dev-fence-wait fd deadline)  the CPU waits until the sync file FD, any driver's, is signalled, to DEADLINE
;;;                                   of HOST-DEV-NOW-NS at most: 1, 0 when it is not by then, or -errno
;;;   (host-dev-fence-merge a b)      a sync file signalled once A and B are, any driver's: its fd (all three are the
;;;                                   caller's to close), or -errno
;;;   (host-dev-fd-size fd)           the bytes a dma-buf's FD has, or -errno where the system cannot say
;;;   (host-dev-errno) (host-dev-say-errno e)   the last error, its text (strerror) printed
;;;
;;; Evaluated (ctil --eval), the bodies below answer as a kernel would: DEV-REF-IOCTL, which a driver's host
;;; defines again (the kernel it describes), answers each ioctl on the block *KMD-ARG*; a map is a byte
;;; array of *KMD-MAPS*, the one DEV-REF-MAP gives (a driver's kernel defines it again to share its buffers). With no driver's kernel defined, every open answers ENOENT (2).

(defvar *dev-arg* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)
  "the reference argument block")
(defvar *dev-errno* 0)
(defvar *dev-maps* nil "the reference's maps, the last made first: ((number offset . byte-array) ...)")
(defparameter +dev-arg-base+ #x7f0000000000 "the reference block's address")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun dev-ref-get (off bytes)
    "the reference block's little-endian value of BYTES at OFF"
    (let ((v 0)) (dotimes (i bytes v) (setq v (logior v (ash (aref *dev-arg* (+ off i)) (* 8 i)))))))
  (defun dev-ref-set (off bytes v)
    (dotimes (i bytes) (setf (aref *dev-arg* (+ off i)) (ldb (byte 8 (* 8 i)) v))))
  (defun dev-ref-map-bytes (map)
    (or (cddr (assoc map *dev-maps*)) (error "the reference has no map ~D" map))))

(declaim (notinline dev-ref-open dev-ref-ioctl dev-ref-map))
(defun dev-ref-open (path n)
  "the reference kernel's open: an fd, or -errno (no driver's kernel: ENOENT)"
  (declare (ignore path n))
  (setq *dev-errno* 2)
  -2)

(defun dev-ref-ioctl (fd request)
  "the reference kernel's ioctl: no driver's kernel here"
  (error "the reference kernel has no driver for ioctl ~8,'0X on fd ~D" request fd))

(defun dev-ref-map (fd offset size)
  "the reference kernel's mmap: the bytes of the map (no driver's kernel: SIZE fresh zero bytes; a driver's
   kernel that keeps its buffers' bytes gives the buffer's own array, so the map and the device share them)"
  (declare (ignore fd offset))
  (make-array size :element-type '(unsigned-byte 8) :initial-element 0))

(defvar *dev-now-ns* 1000000000 "the reference clock: a millisecond more at each reading")
(defhost host-dev-open ((path string) (n s32)) s32 (dev-ref-open path n))
(defhost host-dev-close ((fd s32)) nil (declare (ignore fd)) nil)
(defhost host-dev-ioctl ((fd s32) (request u64)) s32 (dev-ref-ioctl fd request))
(defhost host-dev-arg-clear () nil (fill *dev-arg* 0) nil)
(defhost host-dev-arg-set32 ((off u32) (v u32)) nil (dev-ref-set off 4 v) nil)
(defhost host-dev-arg-set64 ((off u32) (v u64)) nil (dev-ref-set off 8 v) nil)
(defhost host-dev-arg-get32 ((off u32)) u32 (dev-ref-get off 4))
(defhost host-dev-arg-get64 ((off u32)) u64 (dev-ref-get off 8))
(defhost host-dev-arg-addr ((off u32)) u64 (+ +dev-arg-base+ off))
(defhost host-dev-arg-is ((off u32) (text string)) u32
  (if (and (every (lambda (c k) (= (char-code c) (aref *dev-arg* (+ off k)))) text
                  (loop for k below (length text) collect k))
           (= (aref *dev-arg* (+ off (length text))) 0))
      1 0))
(defhost host-dev-map ((fd s32) (offset u64) (size u64)) u32
  (let ((n (1+ (length *dev-maps*))))
    (push (list* n offset (dev-ref-map fd offset size)) *dev-maps*)
    n))
(defhost host-dev-unmap ((map u32)) nil (declare (ignore map)) nil)
(defhost host-dev-map-write32 ((map u32) (off u64) (v u32)) nil
  (let ((b (dev-ref-map-bytes map))) (dotimes (i 4) (setf (aref b (+ off i)) (ldb (byte 8 (* 8 i)) v)))) nil)
(defhost host-dev-map-read32 ((map u32) (off u64)) u32
  (let ((b (dev-ref-map-bytes map)) (v 0)) (dotimes (i 4 v) (setq v (logior v (ash (aref b (+ off i)) (* 8 i)))))))
(defhost host-dev-map-addr ((map u32) (off u64) (n u64)) u64
  (declare (ignore n))
  (+ (ash map 32) off))
(defhost host-dev-map-to-guest ((map u32) (off u64) (ea u32) (n u32)) nil
  (let ((b (dev-ref-map-bytes map))) (dotimes (i n) (mem-write 8 (wrap 32 (+ ea i)) (aref b (+ off i))))) nil)
(defparameter +dev-guest-base+ #x700000000000 "the reference address of guest memory's byte 0")
(defhost host-dev-guest-addr ((ea u32) (n u32)) u64
  (declare (ignore n))
  (+ +dev-guest-base+ ea))
(defhost host-dev-now-ns () u64 (incf *dev-now-ns* 1000000))
;; the reference's batches are over when they are given, or, for a look with no time to wait, when *DEV-REF-FENCE-LATE* lets
;; them be
(defvar *dev-ref-fence-late* nil "a function of a sync file: true when a look at it finds its batch still running")
(defhost host-dev-fence-wait ((fd s32) (deadline u64)) s32
  (cond ((< fd 0) -9)
        ((and (= deadline 0) *dev-ref-fence-late* (funcall *dev-ref-fence-late* fd)) 0)
        (t 1)))
(defhost host-dev-watch ((fd s32)) u32 (declare (ignore fd)) 0)
(defhost host-dev-unwatch ((fd s32)) nil (declare (ignore fd)) nil)
(declaim (notinline dev-ref-fence-merge dev-ref-fd-size))
(defun dev-ref-fence-merge (a b)
  "the reference kernel's merge of two sync files (no driver's kernel: ENOSYS)"
  (declare (ignore a b))
  -38)
(defun dev-ref-fd-size (fd)
  "the reference kernel's size of a dma-buf (no driver's kernel: EBADF)"
  (declare (ignore fd))
  -9)
(defhost host-dev-fence-merge ((a s32) (b s32)) s32 (dev-ref-fence-merge a b))
(defhost host-dev-fd-size ((fd s32)) s64 (dev-ref-fd-size fd))
(defhost host-dev-errno () s32 *dev-errno*)
(defhost host-dev-say-errno ((e s32)) nil
  (format t "~A" (case e (2 "No such file or directory") (13 "Permission denied") (t "error"))) nil)
