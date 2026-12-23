;; a machine for the command line's test (options.cmake): it boots nothing and
;; shows a frame a turn. Its options are one of each kind the declaration has
;; (a flag, numbers with a range and with a list of values, a path, a setting
;; with no option, a word with its setting, the shared --video-aspect's words,
;; shorthands, one and a run of them, one that repeats), and one that the machine
;; refuses without another.

(defpackage :opttest
  (:use :cl :core :lib :run))

(in-package :opttest)

(declaim (type u64 *opt-alpha* *opt-cpi* *opt-rdram* *opt-check* *opt-test-frames* *opt-shape*) (type u32 *opt-bios*))
(defparameter *opt-shape* 0)
(defparameter *opt-alpha* 0)
(defparameter *opt-cpi* 2)
(defparameter *opt-rdram* 8)
(defparameter *opt-check* 0)
(defparameter *opt-bios* arg-none)
(defparameter *opt-test-frames* 0)
(declaim (type u32 *opt-cdrom*) (type (simple-array u32 (3)) *opt-hd*))
(defparameter *opt-cdrom* arg-none)
(defparameter *opt-hd* (make-array 3 :element-type 'u32 :initial-element arg-none))
(declaim (type (simple-array u32 (3)) *opt-hd-rw*))
(defparameter *opt-hd-rw* (make-array 3 :element-type 'u32 :initial-element 0))

(declaim (type (simple-array u32 (2)) *opt-roots*) (type u32 *opt-root-count*))
(defparameter *opt-roots* (make-array 2 :element-type 'u32 :initial-element arg-none))
(defparameter *opt-root-count* 0)

(defun opt-root (i)
  "--root's value is argument I: kept, 2 of them at most"
  (declare (type u32 i))
  (when (= *opt-root-count* 2)
    (option-error (host-write-string "--root is taken twice at most, and was given again"))
    (return-from opt-root -1))
  (setf (aref *opt-roots* *opt-root-count*) i)
  (setq *opt-root-count* (+ *opt-root-count* 1))
  0)

(define-machine-options "IMAGE: anything (the test machine boots nothing)"
  (:flag "--alpha" *opt-alpha* "a flag")
  (:number "--cpi" *opt-cpi* "N" "a number of a range (default 2)" :range (1 64))
  (:number "--rdram" *opt-rdram* "MIB" "a number of a list (default 8)" :one-of (4 8))
  (:number "--check" *opt-check* "N" "with --alpha: a number the machine refuses without it")
  (:path "--bios" *opt-bios* "FILE" "a path")
  (:each "--root" opt-root "DIR" "one that repeats")
  (:shorthand "--hda" *opt-hd* "FILE" "a run of shorthands: the disks" :through "--hdc" :rw *opt-hd-rw*)
  (:shorthand "--cdrom" *opt-cdrom* "FILE" "a shorthand: the disc")
  (:word "--shape" *opt-shape* "S" "a word, round or square (default round)" ("round" "square"))
  (:video-aspect ("4:3" "16:9") "the shared --video-aspect, this machine's words (default 4:3)")
  (:setting "--record" "OPTTEST_RECORD" "FILE" "a setting of this machine (default: none)"))

(defun machine-options-check ()
  (if (and (/= *opt-check* 0) (= *opt-alpha* 0))
      (progn (option-error (host-write-string "--check compares what --alpha makes, and --alpha is not given"))
             -1)
      0))

(defun machine-boot ()
  (host-write-string "boot: cpi ")
  (host-write-udec *opt-cpi*)
  (host-write-string " rdram ")
  (host-write-udec *opt-rdram*)
  (host-write-string " shape ")
  (host-write-udec *opt-shape*)
  (host-write-string " aspect ")
  (host-write-udec *opt-video-aspect*)
  (host-write-string " video-out ")
  (host-write-udec *opt-video-out*)
  (host-write-string " hd")
  (dotimes (k 3) (host-write-string " ") (host-write-udec (if (= (aref *opt-hd* k) arg-none) 0 (aref *opt-hd* k))))
  (host-write-string " rw")
  (dotimes (k 3) (host-write-string " ") (host-write-udec (aref *opt-hd-rw* k)))
  (host-write-string " commit ")
  (host-write-udec dev.storage.blk:*opt-commit-given*)
  (host-write-string " ")
  (host-write-udec (if (= dev.storage.blk:*opt-commit* arg-none) 0 dev.storage.blk:*opt-commit*))
  (host-write-string " cdrom ")
  (host-write-udec (if (= *opt-cdrom* arg-none) 0 *opt-cdrom*))
  (host-newline)
  (host-write-string "roots ")
  (host-write-udec *opt-root-count*)
  (dotimes (k 2) (host-write-string " ") (host-write-udec (if (= (aref *opt-roots* k) arg-none) 0 (aref *opt-roots* k))))
  (host-newline)
  0)

(defun machine-frames () *opt-test-frames*)

(defun machine-run (until)
  (declare (type u64 until) (ignorable until))
  (setq *opt-test-frames* (+ *opt-test-frames* 1))
  ;; the host's key events (a script's key commands), each said
  (dotimes (k 64)
    (let ((e (host-key-event)))
      (declare (type u32 e))
      (when (= e 0) (return))
      (host-write-string "key ")
      (host-write-hex e 8)
      (host-newline)))
  +run-go+)

(define-machine-entry)
