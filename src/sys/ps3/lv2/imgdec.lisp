;;;; imgdec.lisp - shared handle table, sys_fs file reader and lifecycle for cellPngDec and cellJpgDec.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; cellPngDec (pngdec.lisp) and cellJpgDec (jpgdec.lisp) share the same
;;;; 8-decoder / 16-stream handle table in HLE memory (16 bytes a slot,
;;;; decoders first, streams next, followed by 32 bytes for sys_fs results),
;;;; the same sys_fs file-source reader and the same Create / Destroy / Open /
;;;; Close control flow. IMGDEC-READ-FILE implements the file read once;
;;;; DEFINE-IMGDEC-COMMON expands each codec's state, slot helpers and
;;;; lifecycle HLE entries while keeping each library's own error codes, log
;;;; messages, codec version and codec-specific Open / Close hooks.

(in-package :sys.ps3.lv2)

(defconstant imgdec-dec-max 8)
(defconstant imgdec-stream-max 16)

(defconstant imgdec-file-ok 0)
(defconstant imgdec-file-e-open 1)
(defconstant imgdec-file-e-lseek 2)
(defconstant imgdec-file-e-offset 3)
(defconstant imgdec-file-e-oom 4)
(defconstant imgdec-file-e-short 5)

;; scratch results of IMGDEC-READ-FILE (always consumed immediately by its caller)
(declaim (type u32 *imgdec-file-copy* *imgdec-file-size* *imgdec-file-err*)
         (type u64 *imgdec-file-end* *imgdec-file-got*))
(defparameter *imgdec-file-copy* 0)
(defparameter *imgdec-file-size* 0)
(defparameter *imgdec-file-err* 0)
(defparameter *imgdec-file-end* 0)
(defparameter *imgdec-file-got* 0)

(defun imgdec-read-file (cpu w name offset size)
  "read guest file NAME from OFFSET, SIZE bytes (0: to EOF), into a fresh HLE
   buffer using 32-byte scratch W -> IMGDEC-FILE-OK with *IMGDEC-FILE-COPY* and
   *IMGDEC-FILE-SIZE* set, or an IMGDEC-FILE-E-* status code with detail globals"
  (declare (type ppu cpu) (type u32 w name size) (type (signed-byte 64) offset))
  (let ((e (call-lv2 "sys_fs_open" cpu name cell_fs_o_rdonly w 0 0 0)))
    (when (/= e cell_ok)
      (setq *imgdec-file-err* e)
      (return-from imgdec-read-file imgdec-file-e-open))
    (let* ((fd (mem-read 32 w))
           (e2 (call-lv2 "sys_fs_lseek" cpu fd 0 cell_fs_seek_end (+ w 8)))
           (end (mem-read 64 (+ w 8)))
           (n (cond ((or (/= e2 cell_ok) (< offset 0) (> offset end)) 0)
                    ((and (/= size 0) (< size (- end offset))) size)
                    (t (min (- end offset) #xFFFFFFFF))))
           (copy (if (or (/= e2 cell_ok) (< offset 0) (> offset end)) 0 (hle-alloc (max n 16) 16)))
           (got 0))
      (declare (type u64 got))
      (cond ((/= e2 cell_ok)
             (call-lv2 "sys_fs_close" cpu fd)
             (setq *imgdec-file-err* e2)
             imgdec-file-e-lseek)
            ((or (< offset 0) (> offset end))
             (call-lv2 "sys_fs_close" cpu fd)
             (setq *imgdec-file-end* end)
             imgdec-file-e-offset)
            ((= copy 0)
             (call-lv2 "sys_fs_close" cpu fd)
             (setq *imgdec-file-size* n)
             imgdec-file-e-oom)
            (t
             (call-lv2 "sys_fs_lseek" cpu fd offset cell_fs_seek_set (+ w 8))
             (loop
               (when (>= got n) (return nil))
               (let ((r (call-lv2 "sys_fs_read" cpu fd (+ copy got) (- n got) (+ w 16))))
                 (when (or (/= r cell_ok) (= (mem-read 64 (+ w 16)) 0)) (return nil))
                 (setq got (+ got (mem-read 64 (+ w 16))))))
             (call-lv2 "sys_fs_close" cpu fd)
             (if (< got n)
                 (progn (arena-free *sys-arena* copy)
                        (setq *imgdec-file-got* got *imgdec-file-size* n)
                        imgdec-file-e-short)
                 (progn (setq *imgdec-file-copy* copy *imgdec-file-size* n)
                        imgdec-file-ok)))))))

(defmacro define-imgdec-common (prefix module
                                &key err-arg err-fatal err-open-file
                                     src-file src-buffer
                                     thread-in-struct src-struct
                                     (signed-enums nil)
                                     (codec-version 0)
                                     (on-reset nil)
                                     (on-close nil)
                                     (on-open-init nil)
                                     (on-open-check nil))
  "expand the common handle table, slot validators, file-source reader and
   Create/Destroy/Open/Close HLE entries for an image decoder library (cellPngDec,
   cellJpgDec)"
  (flet ((sym (fmt) (intern (format nil fmt (symbol-name prefix)) *package*)))
    (let* ((base (sym "*~A-BASE*"))
           (dec (sym "*~A-DEC*"))
           (owner (sym "*~A-OWNER*"))
           (stage (sym "*~A-STAGE*"))
           (src-arr (sym "*~A-SRC*"))
           (size-arr (sym "*~A-SIZE*"))
           (copy-arr (sym "*~A-COPY*"))
           (mode-arr (sym "*~A-MODE*"))
           (alpha-arr (sym "*~A-ALPHA*"))
           (cmd-arr (sym "*~A-COMMAND*"))
           (fail-mac (sym "~A-FAIL"))
           (words-fn (sym "~A-WORDS"))
           (dec-slot-fn (sym "~A-DEC-SLOT"))
           (stream-slot-fn (sym "~A-STREAM-SLOT"))
           (close-slot-fn (sym "~A-CLOSE-SLOT"))
           (reset-fn (sym "~A-RESET"))
           (read-file-fn (sym "~A-READ-FILE"))
           (create-name (concatenate 'string module "Create"))
           (destroy-name (concatenate 'string module "Destroy"))
           (open-name (concatenate 'string module "Open"))
           (close-name (concatenate 'string module "Close"))
           (spu-bad (if signed-enums
                        `(or (< (guest-ref ,thread-in-struct spu-thread-enable in) 0)
                             (> (guest-ref ,thread-in-struct spu-thread-enable in) 1))
                        `(> (guest-ref ,thread-in-struct spu-thread-enable in) 1)))
           (fmt-enum (if signed-enums 'dec 'udec)))
      `(progn
         (declaim (type u32 ,base)
                  (type (simple-array (unsigned-byte 8) (8)) ,dec)
                  (type (simple-array (unsigned-byte 8) (16)) ,owner ,stage ,mode-arr ,alpha-arr)
                  (type (simple-array (unsigned-byte 32) (16)) ,src-arr ,size-arr ,copy-arr ,cmd-arr))
         (defparameter ,base 0)    ; the handle table, then 32 bytes for sys_fs's results
         (defparameter ,dec (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))
         ;; a stream: its decoder's slot + 1 (0: free); 1 once SetParameter took its parameters
         (defparameter ,owner (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
         (defparameter ,stage (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
         ;; the picture's bytes: the game's buffer, or a file's copy in HLE memory (COPY, else 0)
         (defparameter ,src-arr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
         (defparameter ,size-arr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
         (defparameter ,copy-arr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
         ;; SetParameter's: bottom to top, the alpha, commandPtr
         (defparameter ,mode-arr (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
         (defparameter ,alpha-arr (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
         (defparameter ,cmd-arr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))

         (defun ,reset-fn ()
           (setq ,base 0)
           (dotimes (i imgdec-dec-max) (setf (aref ,dec i) 0))
           (dotimes (i imgdec-stream-max)
             ,@(when on-reset (list on-reset))
             (setf (aref ,owner i) 0 (aref ,stage i) 0 (aref ,copy-arr i) 0)))

         ;; print "MODULE: FN: ITEMS...: CODE's name" and return CODE (ITEMS as LIB:SAY's)
         (defmacro ,fail-mac (code fn &rest items)
           `(progn (lib:say 0 ,,(concatenate 'string module ": ") ,fn ": " ,@items ": "
                            ,(string-upcase (symbol-name code)))
                   ,code))

         (defun ,words-fn () (+ ,base (* 16 (+ imgdec-dec-max imgdec-stream-max))))

         (defun ,dec-slot-fn (h)
           "the decoder slot of main handle H, or 255 when H is none"
           (declare (type u32 h))
           (let ((off (- h ,base)))
             (if (and (/= ,base 0) (>= h ,base) (< off (* 16 imgdec-dec-max))
                      (= (logand off 15) 0) (/= (aref ,dec (ash off -4)) 0))
                 (ash off -4)
                 255)))

         (defun ,stream-slot-fn (main sub)
           "the stream slot of sub handle SUB, opened by main handle MAIN, or 255"
           (declare (type u32 main sub))
           (let ((d (,dec-slot-fn main))
                 (off (- sub (+ ,base (* 16 imgdec-dec-max)))))
             (if (and (/= d 255) (>= sub (+ ,base (* 16 imgdec-dec-max)))
                      (< off (* 16 imgdec-stream-max)) (= (logand off 15) 0)
                      (= (aref ,owner (ash off -4)) (+ d 1)))
                 (ash off -4)
                 255)))

         (defun ,close-slot-fn (j)
           (declare (type u8 j))
           (when (/= (aref ,copy-arr j) 0) (arena-free *sys-arena* (aref ,copy-arr j)))
           ,@(when on-close (list on-close))
           (setf (aref ,owner j) 0 (aref ,stage j) 0 (aref ,copy-arr j) 0))

         (defun ,read-file-fn (cpu j name offset size)
           "read guest file NAME from OFFSET, SIZE bytes (0: to EOF), into a copy
            in HLE memory for stream J -> CELL_OK, or an error after printing it"
           (declare (type ppu cpu) (type u8 j) (type u32 name size) (type (signed-byte 64) offset))
           (let ((len (guest-strnlen name cell_fs_max_fs_path_length))
                 (st (imgdec-read-file cpu (,words-fn) name offset size)))
             (case st
               (0 (setf (aref ,src-arr j) *imgdec-file-copy*
                        (aref ,size-arr j) *imgdec-file-size*
                        (aref ,copy-arr j) *imgdec-file-copy*)
                  cell_ok)
               (1 (,fail-mac ,err-open-file ,open-name "sys_fs_open of " (text name len)
                             " answers " (hex *imgdec-file-err* 8)))
               (2 (,fail-mac ,err-open-file ,open-name "sys_fs_lseek of " (text name len)
                             " answers " (hex *imgdec-file-err* 8)))
               (3 (,fail-mac ,err-arg ,open-name "fileOffset " (dec offset) " is outside "
                             (text name len) "'s " (udec *imgdec-file-end*) " bytes"))
               (4 (,fail-mac ,err-fatal ,open-name "no room in HLE memory for the "
                             (udec *imgdec-file-size*) " bytes of " (text name len)))
               (t (,fail-mac ,err-open-file ,open-name "read " (udec *imgdec-file-got*) " of the "
                             (udec *imgdec-file-size*) " bytes of " (text name len))))))

         (defhle ,module ,create-name ((main u32) (in u32) (out u32))
           (cond
             ((or (= main 0) (= in 0) (= out 0))
              (,fail-mac ,err-arg ,create-name "mainHandle " (hex main 8) ", threadInParam "
                         (hex in 8) ", threadOutParam " (hex out 8) ": a null pointer"))
             (,spu-bad
              (,fail-mac ,err-arg ,create-name "spuThreadEnable "
                         (,fmt-enum (guest-ref ,thread-in-struct spu-thread-enable in)) " is not 0 or 1"))
             ((or (= (guest-ref ,thread-in-struct cb-ctrl-malloc-func in) 0)
                  (= (guest-ref ,thread-in-struct cb-ctrl-free-func in) 0))
              (,fail-mac ,err-arg ,create-name "cbCtrlMallocFunc "
                         (hex (guest-ref ,thread-in-struct cb-ctrl-malloc-func in) 8) ", cbCtrlFreeFunc "
                         (hex (guest-ref ,thread-in-struct cb-ctrl-free-func in) 8) ": a null callback"))
             (t
              (when (= ,base 0)
                (setq ,base (hle-alloc (+ (* 16 (+ imgdec-dec-max imgdec-stream-max)) 32) 16)))
              (let ((slot imgdec-dec-max))
                (dotimes (i imgdec-dec-max)
                  (when (and (= slot imgdec-dec-max) (= (aref ,dec i) 0)) (setq slot i)))
                (cond ((= ,base 0)
                       (,fail-mac ,err-fatal ,create-name "no room in HLE memory for the handles"))
                      ((= slot imgdec-dec-max)
                       (,fail-mac ,err-fatal ,create-name "all " (udec imgdec-dec-max)
                                  " decoders are in use"))
                      (t (setf (aref ,dec slot) 1)
                         (mem-write 32 main (+ ,base (* 16 slot)))
                         (mem-write 32 out ,codec-version)
                         cell_ok))))))

         (defhle ,module ,destroy-name ((main u32))
           (let ((d (,dec-slot-fn main)) (left 0))
             (declare (type u32 left))
             (if (= d 255)
                 (,fail-mac ,err-arg ,destroy-name "mainHandle " (hex main 8) " is no decoder")
                 (progn
                   (dotimes (j imgdec-stream-max)
                     (when (= (aref ,owner j) (+ d 1))
                       (setq left (+ left 1))
                       (,close-slot-fn j)))
                   (when (/= left 0)
                     (lib:say 0 ,(concatenate 'string module ": " destroy-name ": closes the ")
                              (udec left) " streams left open"))
                   (setf (aref ,dec d) 0)
                   cell_ok))))

         (defhle ,module ,open-name ((main u32) (sub u32) (src u32) (info u32))
           (let ((d (,dec-slot-fn main)) (j imgdec-stream-max))
             (declare (type u8 j))
             (dotimes (i imgdec-stream-max)
               (when (and (= j imgdec-stream-max) (= (aref ,owner i) 0)) (setq j i)))
             (cond
               ((= d 255) (,fail-mac ,err-arg ,open-name "mainHandle " (hex main 8) " is no decoder"))
               ((or (= sub 0) (= src 0) (= info 0))
                (,fail-mac ,err-arg ,open-name "subHandle " (hex sub 8) ", src " (hex src 8)
                           ", openInfo " (hex info 8) ": a null pointer"))
               ((= j imgdec-stream-max)
                (,fail-mac ,err-fatal ,open-name "all " (udec imgdec-stream-max) " streams are open"))
               (t
                (let ((sel (guest-ref ,src-struct src-select src)) (e cell_ok))
                  (declare (type u32 e))
                  (setf (aref ,copy-arr j) 0)
                  ,@(when on-open-init (list on-open-init))
                  (cond
                    ((= sel ,src-buffer)
                     (if (= (guest-ref ,src-struct stream-ptr src) 0)
                         (setq e (,fail-mac ,err-arg ,open-name "streamPtr is null"))
                         (setf (aref ,src-arr j) (guest-ref ,src-struct stream-ptr src)
                               (aref ,size-arr j) (guest-ref ,src-struct stream-size src))))
                    ((= sel ,src-file)
                     (setq e (if (= (guest-ref ,src-struct file-name src) 0)
                                 (,fail-mac ,err-arg ,open-name "fileName is null")
                                 (,read-file-fn cpu j (guest-ref ,src-struct file-name src)
                                                (guest-ref ,src-struct file-offset src)
                                                (guest-ref ,src-struct file-size src)))))
                    (t (setq e (,fail-mac ,err-arg ,open-name "srcSelect " (,fmt-enum sel)
                                          " is not 0 (a file) or 1 (a buffer)"))))
                  (cond
                    ((/= e cell_ok) e)
                    ,@(when on-open-check (list on-open-check))
                    (t (setf (aref ,owner j) (+ d 1) (aref ,stage j) 0)
                       (mem-write 32 sub (+ ,base (* 16 (+ imgdec-dec-max j))))
                       (mem-write 32 info 0)
                       cell_ok)))))))

         (defhle ,module ,close-name ((main u32) (sub u32))
           (let ((j (,stream-slot-fn main sub)))
             (if (= j 255)
                 (,fail-mac ,err-arg ,close-name "mainHandle " (hex main 8) ", subHandle "
                            (hex sub 8) ": no stream of that decoder")
                 (progn (,close-slot-fn j) cell_ok))))))))
