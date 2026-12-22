;;;; onefile.lisp - a host with one save file, on a disk that can be full, and what a cartridge's save is asked on it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For the tests of the machines that have DEFINE-CARTRIDGE-SAVE (src/lib/savefile.lisp): the file functions of lib
;;;; are this file's, evaluated only. A save goes into a file beside the old one, which takes *ROOM* bytes, and is put
;;;; in its place.

(in-package :lib)

(defvar *file* nil)                     ; the save's bytes; nil: there is none
(defvar *beside* nil)                   ; those of the file being written
(defvar *room* nil)                     ; how many bytes the disk takes; nil: all
(defvar *readable* t)
(defvar *at* 0)                         ; where the next read starts
(setf (symbol-function 'host-fs-mkdir) (lambda (p l) (declare (ignore p l)) 0)
      (symbol-function 'host-fs-open)
      (lambda (p l f) (declare (ignore p l)) (setq *at* 0) (cond ((/= f 0) (setq *beside* nil) 4) (*file* 3) (t -1)))
      (symbol-function 'host-fs-close) (lambda (h) (declare (ignore h)) 0)
      (symbol-function 'host-fs-size) (lambda (h) (declare (ignore h)) (length *file*))
      (symbol-function 'host-fs-seek) (lambda (h off whence) (declare (ignore h whence)) (setq *at* off))
      (symbol-function 'host-fs-unlink) (lambda (p l) (declare (ignore p l)) (setq *beside* nil) 0)
      (symbol-function 'host-fs-replace)
      (lambda (p l q m) (declare (ignore p l q m)) (setq *file* *beside*) 0)
      (symbol-function 'host-fs-read)
      (lambda (h ea n)
        (declare (ignore h))
        (if *readable*
            (let ((m (max 0 (min n (- (length *file*) *at*)))))
              (dotimes (i m) (mem-write 8 (+ ea i) (aref *file* (+ *at* i))))
              (setq *at* (+ *at* m))
              m)
            -5))
      (symbol-function 'host-fs-write)
      (lambda (h ea n)
        (declare (ignore h))
        (let ((m (if *room* (min n *room*) n)))
          (setq *beside* (make-array m :element-type '(unsigned-byte 8)))
          (dotimes (i m) (setf (aref *beside* i) (mem-read 8 (+ ea i))))
          m)))

(defun a-file (bytes)
  "a file of BYTES bytes, byte I being I mod 251"
  (let ((f (make-array bytes :element-type '(unsigned-byte 8))))
    (dotimes (i bytes f) (setf (aref f i) (mod i 251)))))

(defun as-made (from to)
  "how many of the file's bytes FROM to TO - 1 are A-FILE's"
  (loop for i from from below (min to (length *file*)) count (= (aref *file* i) (mod i 251))))

(defun save-cases (ea size load save)
  "a machine whose save is SIZE bytes, the save memory at EA: LOAD its load at the boot -> 0 or an error, SAVE what it
   does at a vertical blank after the game wrote a byte when it is handed 1, and with 0 when the game did nothing"
  (flet ((show (what r)
           (format t "~A: ~D; in memory ~2,'0X ~2,'0X; the file has ~D bytes, ~D of them as made~%" what r
                   (mem-read 8 ea) (mem-read 8 (+ ea 1)) (length *file*) (as-made 0 (length *file*))))
         (game-writes (v) (mem-write 8 ea v) (funcall save 1)))
    (setq *file* nil *room* nil *readable* t)
    (show "no file" (funcall load))
    (game-writes #xA0)
    (show "the game's first save" 0)
    (setq *file* (a-file size))
    (show "a file" (funcall load))
    (game-writes #xA1)
    (show "the game saves" 0)
    (setq *file* (a-file (+ size 44)))
    (show "a file with 44 bytes more" (funcall load))
    (game-writes #xA2)
    (show "the game saves" 0)
    (setq *file* (a-file (floor size 2)))
    (show "half a file" (funcall load))
    (setq *file* (a-file size))
    (funcall load)
    (setq *room* 100)
    (game-writes #xA3)
    (show "the disk is full" 0)
    (setq *room* nil)
    (dotimes (k 60) (funcall save 0))
    (show "there is room again, 60 vertical blanks later" 0)
    (funcall save 0)
    (show "one more" 0)
    (setq *file* (a-file size))
    (funcall load)
    (setq *room* 100)
    (game-writes #xA4)
    (save-files-last (funcall save 0))
    (show "the disk is full to the end" 0)
    (setq *room* nil *file* (a-file (+ save-file-max 1)))
    (show "a file of 1 MiB and a byte" (funcall load))
    (setq *file* (a-file size) *readable* nil)
    (show "a file that cannot be read" (funcall load))
    (setq *readable* t))
  nil)
