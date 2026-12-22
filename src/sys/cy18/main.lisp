;;;; main.lisp - the Cyber 18 as a program: a core image of 16-bit words, the processor, the teletypewriter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine of XSPE_MACHINE=cy18: kit [options] IMAGE. IMAGE is text:
;;;; hexadecimal 16-bit words separated by anything else, "*" to the end of
;;;; its line a comment (the assemblers' comment column), loaded from --org
;;;; (default 0). The processor is the build's first model of
;;;; XSPE_CDC16_MODELS (cy18; cdc1700 runs the same image without the
;;;; enhanced set) and starts at --start (default --org) with the
;;;; interrupt system off. The console's switches: --keys (default 1: the
;;;; SELECTIVE STOP on), so an SLS ends the run.
;;;;
;;;; The A/Q channel ([C1700RM] section 5): Q's bits 10-7 the equipment,
;;;; bit 0 the director. Equipment 1 is the 1711/1712/1713 teletypewriter
;;;; (5-23 to 5-25, Q 0090 and 0091): OUT 0090 types A's bits 6-0 on the
;;;; console; INP 0090 reads the next byte of --input; OUT 0091 (director
;;;; function) is taken; INP 0091 (director status) is Ready and Data (0009),
;;;; with Read mode (0200) when read mode is selected. The device's times
;;;; (100 ms a character) and its interrupts are not modelled: a program
;;;; that waits for the Data status gets it at once *(unverified for a
;;;; program that waits on the interrupt)*. Every other address is
;;;; rejected (io.lisp's default, [C1700RM] 5-2).
;;;;
;;;; The run ends at a selective stop (exit status 0, the registers said),
;;;; or as a fault at an instruction refused (the Cyber 18's micro memory,
;;;; ports and M05 devices). A "frame" is a slice of +SLICE+ instructions.
;;;; No display: it runs as with --no-gpu. No MSOS: it needs the disks and
;;;; their controllers, not described (README.md).

(defpackage :sys.cy18.main
  (:use :cl :core :lib :isa.cdc16 :run))

(in-package :sys.cy18.main)

(declaim (type u32 *opt-org* *opt-start* *opt-keys* *opt-input* *opt-dump*))
(defparameter *opt-org* 0)
(defparameter *opt-start* #xFFFFFFFF)
(defparameter *opt-keys* 1)
(defparameter *opt-input* arg-none)
(defparameter *opt-dump* #xFFFFFFFF)

(define-machine-options "IMAGE: a core image, hexadecimal 16-bit words (\"*\" starts a comment)"
  (:number "--org" *opt-org* "ADDR" "the address of IMAGE's first word (default 0)" :range (0 32767))
  (:number "--start" *opt-start* "ADDR" "where the run starts (default: --org)" :range (0 32767))
  (:number "--keys" *opt-keys* "N" "the console's switches: 1 SELECTIVE STOP, 2 SELECTIVE SKIP, 4 PROGRAM PROTECT (default 1)"
           :range (0 7))
  (:path "--input" *opt-input* "FILE" "the teletypewriter's keyboard: FILE's bytes (default: none)")
  (:number "--dump" *opt-dump* "ADDR" "at the end: the 16 words from ADDR, in hex (default: none)" :range (0 32767)))

(defconstant +stage+ #x100000)            ; a path
(defconstant +stage-room+ #xF000)
(defconstant +text+ #x01000000)           ; the image's text, above the 64 KiB of words
(defconstant +text-room+ #x00F00000)
(defconstant +slice+ 100000)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun model () (first (cdc16-models)))
  (defun model-fn (suffix) (cdc16-sym (cdc16-model-isa (model)) suffix)))

(defmacro cpu-start (cpu p) `(,(model-fn "START") ,cpu ,p))
(defmacro cpu-run (cpu stop n) `(,(model-fn "RUN") ,cpu ,stop ,n))
(defmacro mwords () (cdc16-model-prop (model) :mwords))
(defmacro word (a) `(mem-read 16 (* 2 ,a) :be))
(defmacro set-word (a v) `(mem-write 16 (* 2 ,a) (wrap 16 ,v) :be))

(defvar *cpu* (make-cdc16))
(declaim (type cdc16 *cpu*) (type u64 *c18-insns* *c18-slices* *c18-loaded* *in-at* *in-size*)
         (type s32 *in-handle*) (type u8 *tty-read*))
(defparameter *c18-insns* 0)
(defparameter *c18-slices* 0)
(defparameter *c18-loaded* 0)
(defparameter *in-handle* -1)
(defparameter *in-at* 0)
(defparameter *in-size* 0)
(defparameter *tty-read* 0)                ; read mode selected (director bit 9)

(define-state :packages (:sys.cy18.main))

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 3) *opt-no-gpu* 1))

;; the virtual clock: an instruction a microsecond (nominal: the times are cost.lisp's)
(define-machine-counters :frames *c18-slices* :insns *c18-insns* :clock *c18-insns*
                         :loaded ((apply-options)))
(defun machine-peek (address) (declare (type u32 address)) (if (< address (mwords)) (word address) 0))

;;; ---- the A/Q channel ------------------------------------------------------------------

(in-package :isa.cdc16)

(defun cdc16-io-out (cpu q a)
  (declare (type cdc16 cpu) (type (unsigned-byte 32) q a) (ignore cpu))
  (cond ((/= (ldb (byte 4 7) q) 1) (the (unsigned-byte 32) +io-reject+))
        ((= (logand q 1) 1)
         ;; Select Write Mode (bit 8) or Read Mode (bit 9); Clear Controller (bit 0): read mode
         (cond ((/= (logand a #x100) 0) (setq sys.cy18.main::*tty-read* 0))
               ((/= (logand a #x201) 0) (setq sys.cy18.main::*tty-read* 1)))
         (the (unsigned-byte 32) 0))
        (t (host-write-char (logand a #x7F)) (the (unsigned-byte 32) 0))))

(defun cdc16-io-in (cpu q)
  (declare (type cdc16 cpu) (type (unsigned-byte 32) q) (ignore cpu))
  (cond ((/= (ldb (byte 4 7) q) 1) (the (unsigned-byte 32) +io-reject+))
        ((= (logand q 1) 1) (the (unsigned-byte 32) (logior 9 (ash sys.cy18.main::*tty-read* 9))))
        (t (sys.cy18.main::tty-key))))

(in-package :sys.cy18.main)

(defun tty-key ()
  "the next byte of --input, or the processor's Reject with none left *(unverified)*"
  (if (or (< *in-handle* 0) (>= *in-at* *in-size*))
      (the (unsigned-byte 32) +io-reject+)
      (progn
        (host-file-read (wrap 32 *in-handle*) *in-at* +stage+ 1)
        (setq *in-at* (+ *in-at* 1))
        (the (unsigned-byte 32) (mem-read 8 +stage+)))))

;;; ---- loading ---------------------------------------------------------------------------

(defun open-arg (i)
  "host argument I as a file -> its handle, or a negative number"
  (declare (type u32 i))
  (let ((n (host-arg i +stage+ +stage-room+)))
    (if (or (<= n 0) (>= n +stage-room+))
        -1
        (host-file-open +stage+ (wrap 32 n)))))

(defun load-image (i)
  "IMAGE's words to storage from --org -> a fmt- status"
  (declare (type u32 i))
  (let ((h (open-arg i)))
    (if (< h 0)
        (progn (say 0 "cy18: the image does not open") fmt-e-io)
        (let ((size (host-file-size h)))
          (if (or (< size 0) (> size +text-room+) (/= (host-file-read h 0 +text+ (wrap 32 size)) size))
              (progn (host-file-close h) (say 0 "cy18: the image does not read whole") fmt-e-io)
              (let ((v 0) (in 0) (skip 0) (bad 0) (a *opt-org*))
                (declare (type u32 v a) (type u8 in skip bad))
                (host-file-close h)
                ;; one byte past the end closes the last word
                (dotimes (k (+ size 1))
                  (let* ((c (if (< k size) (mem-read 8 (+ +text+ k)) 32)) (x (keyfile-hex c)))
                    (cond ((= c 10) (setq skip 0)))
                    (cond ((= skip 1) nil)
                          ((< x 16) (setq v (wrap 32 (+ (* v 16) x)) in 1))
                          (t (when (= in 1)
                               (if (or (>= a (mwords)) (> v #xFFFF))
                                   (setq bad 1)
                                   (progn (set-word a v) (setq a (+ a 1) *c18-loaded* (+ *c18-loaded* 1)))))
                             (setq v 0 in 0)
                             (when (= c 42) (setq skip 1))))))
                (if (= bad 1)
                    (progn (say 0 "cy18: a word past FFFF, or past the " (udec (mwords)) " words of storage")
                           fmt-e-space)
                    fmt-ok)))))))

(defun machine-boot ()
  (apply-options)
  (setq *c18-loaded* 0)
  (let ((r (load-image *opt-image*)))
    (when (and (= r fmt-ok) (/= *opt-input* arg-none))
      (let ((h (open-arg *opt-input*)))
        (if (< h 0)
            (progn (say 0 "cy18: --input does not open") (setq r fmt-e-io))
            (setq *in-handle* h *in-at* 0 *in-size* (wrap 64 (host-file-size h))))))
    (when (= r fmt-ok)
      (say 1 "cy18: " (udec *c18-loaded*) " words loaded")
      (setf (cdc16-keys *cpu*) *opt-keys*)
      (cpu-start *cpu* (if (= *opt-start* #xFFFFFFFF) *opt-org* *opt-start*)))
    r))

(defun machine-run (until)
  (declare (type u64 until) (ignorable until))
  (let* ((cpu *cpu*) (k (cpu-run cpu #xFFFF +slice+)))
    (setq *c18-insns* (+ *c18-insns* k) *c18-slices* (+ *c18-slices* 1))
    (cond ((/= (cdc16-exc cpu) 0)
           (say 0 "cy18: an instruction not described at P " (hex (cdc16-pc cpu) 4) ": "
                (hex (word (cdc16-pc cpu)) 4))
           +run-fault+)
          ((/= (cdc16-stop cpu) +stop-run+) +run-exit+)
          (t +run-go+))))

(defun machine-exit-status () 0)

(defun machine-state-check (r)
  (declare (type (signed-byte 32) r))
  (if (= r 0)
      (progn (say 0 "cy18: no state loads: the input file's place is not in a state") -4)
      r))

(defun registers ()
  (let ((cpu *cpu*))
    (say 0 "cy18: P " (hex (cdc16-pc cpu) 4) " A " (hex (aref (cdc16-r cpu) 0) 4)
         " Q " (hex (aref (cdc16-r cpu) 1) 4) " M " (hex (aref (cdc16-m cpu) 0) 4)
         " R1 " (hex (aref (cdc16-x cpu) 0) 4) " R2 " (hex (aref (cdc16-x cpu) 1) 4)
         " R3 " (hex (aref (cdc16-x cpu) 2) 4) " R4 " (hex (aref (cdc16-x cpu) 3) 4)
         " overflow " (udec (cdc16-ovf cpu)))))

(defun machine-status ()
  (say 0 "ok frame " (udec *c18-slices*) " insns " (udec *c18-insns*))
  (registers))

(defun machine-summary (real-us)
  (declare (type u64 real-us) (ignorable real-us))
  (say 1 "run: instructions " (udec *c18-insns*))
  (registers)
  (unless (= *opt-dump* #xFFFFFFFF)
    (dotimes (i 16)
      (let ((a (+ *opt-dump* i)))
        (when (< a (mwords))
          (host-write-string (if (= i 0) "words" ""))
          (host-write-string " ")
          (host-write-hex (word a) 4))))
    (host-newline)))

(define-machine-entry)
