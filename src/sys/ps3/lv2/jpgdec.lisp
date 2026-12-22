;;;; jpgdec.lisp - cellJpgDec: JPEG pictures decoded from a file or from memory, through the media layer.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Create, Open, ReadHeader, SetParameter, DecodeData, Close and Destroy
;;;; over src/lib/media.lisp (FFmpeg's mjpeg decoder and libswscale in the
;;;; unix resolute), on the calling thread and at once: a CELL_JPGDEC_STOP in
;;;; commandPtr is seen only before the decoding begins. A stream's picture
;;;; is decoded once, by the first call that needs it (ReadHeader for the
;;;; size, SetParameter, DecodeData), and kept in its media handle until
;;;; Close. A file source is read whole at Open through sys_fs (an fd of its
;;;; own, closed again), from fileOffset and for fileSize bytes (0: to the
;;;; end). The decoder's memory is the HLE's: the game's malloc and free
;;;; callbacks must be given but are never called, and initSpaceAllocated and
;;;; useMemorySpace say 0. The output is 8-bit RGBA or ARGB (alpha
;;;; outputColorAlpha), RGB or grey; YCbCr, UPSAMPLE_ONLY, the grey-to-alpha
;;;; spaces and a downScale other than 1 are CELL_JPGDEC_ERROR_ARG. Not known
;;;; here, so written as 0: the codec version Create reports and the mean
;;;; DecodeData does. Every error is printed with the value that caused it.
;;;;
;;;; A handle is an address in a table in HLE memory, 16 bytes a slot:
;;;; decoders (main handles) first, then streams (sub handles).

(in-package :sys.ps3.lv2)

(defconstant cell_jpgdec_error_header #x80611101)
(defconstant cell_jpgdec_error_stream_format #x80611102)
(defconstant cell_jpgdec_error_arg #x80611103)
(defconstant cell_jpgdec_error_seq #x80611104)
(defconstant cell_jpgdec_error_fatal #x80611106)
(defconstant cell_jpgdec_error_open_file #x80611107)

(defconstant cell_jpgdec_file 0)
(defconstant cell_jpgdec_buffer 1)
(defconstant cell_jpg_unknown 0)
(defconstant cell_jpg_grayscale 1)
(defconstant cell_jpg_rgb 2)
(defconstant cell_jpg_ycbcr 3)
(defconstant cell_jpg_rgba 10)
(defconstant cell_jpg_argb 20)
(defconstant cell_jpgdec_stop 1)
(defconstant cell_jpgdec_dec_status_finish 0)
(defconstant cell_jpgdec_dec_status_stop 1)

(define-guest-struct cell-jpg-dec-thread-in-param
  (spu-thread-enable u32) (ppu-thread-priority u32) (spu-thread-priority u32)
  (cb-ctrl-malloc-func u32) (cb-ctrl-malloc-arg u32) (cb-ctrl-free-func u32) (cb-ctrl-free-arg u32))

(define-guest-struct cell-jpg-dec-src
  (src-select u32) (file-name u32) (file-offset s64) (file-size u32)
  (stream-ptr u32) (stream-size u32) (spu-thread-enable u32))

(define-guest-struct cell-jpg-dec-info
  (image-width u32) (image-height u32) (num-components u32) (color-space u32))

(define-guest-struct cell-jpg-dec-in-param
  (command-ptr u32) (down-scale u32) (method u32) (output-mode u32) (output-color-space u32)
  (output-color-alpha u8))

(define-guest-struct cell-jpg-dec-out-param
  (output-width-byte u64) (output-width u32) (output-height u32) (output-components u32)
  (output-mode u32) (output-color-space u32) (down-scale u32) (use-memory-space u32))

(define-guest-struct cell-jpg-dec-data-out-info
  (mean u32) (output-lines u32) (status u32))

;;; ---- state -----------------------------------------------------------------------

(defconstant jpgdec-dec-max 8)
(defconstant jpgdec-stream-max 16)

(declaim (type u32 *jpgdec-base*)
         (type (simple-array (unsigned-byte 8) (8)) *jpgdec-dec*)
         (type (simple-array (unsigned-byte 8) (16)) *jpgdec-owner* *jpgdec-stage* *jpgdec-mode* *jpgdec-alpha*
               *jpgdec-space*)
         (type (simple-array (signed-byte 32) (16)) *jpgdec-media*)
         (type (simple-array (unsigned-byte 32) (16)) *jpgdec-src* *jpgdec-size* *jpgdec-copy* *jpgdec-command*))
(defparameter *jpgdec-base* 0)    ; the handle table, then 32 bytes for sys_fs's results
(defparameter *jpgdec-dec* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))
;; a stream: its decoder's slot + 1 (0: free); 1 once SetParameter took its parameters
(defparameter *jpgdec-owner* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *jpgdec-stage* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
;; its media handle once its picture is decoded, -1 before
(defparameter *jpgdec-media* (make-array 16 :element-type '(signed-byte 32) :initial-element -1))
;; the JPEG's bytes: the game's buffer, or a file's copy in HLE memory (COPY, else 0)
(defparameter *jpgdec-src* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *jpgdec-size* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *jpgdec-copy* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
;; SetParameter's: bottom to top, alpha, output colour space, commandPtr
(defparameter *jpgdec-mode* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *jpgdec-alpha* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *jpgdec-space* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *jpgdec-command* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))

(defun jpgdec-reset ()
  (setq *jpgdec-base* 0)
  (dotimes (i jpgdec-dec-max) (setf (aref *jpgdec-dec* i) 0))
  (dotimes (i jpgdec-stream-max)
    (when (>= (aref *jpgdec-media* i) 0) (lib:host-media-close (aref *jpgdec-media* i)))
    (setf (aref *jpgdec-owner* i) 0 (aref *jpgdec-stage* i) 0 (aref *jpgdec-copy* i) 0 (aref *jpgdec-media* i) -1)))

(defun jpgdec-loaded ()
  "a state was loaded: the media decoders are those of the run before it. No stream has its picture, and the next call
   that wants it decodes the stream's bytes again (JPGDEC-PICTURE)"
  (dotimes (i jpgdec-stream-max) (setf (aref *jpgdec-media* i) -1))
  nil)

;; print "cellJpgDec: FN: ITEMS...: CODE's name" and return CODE (ITEMS as LIB:SAY's)
(defmacro jpgdec-fail (code fn &rest items)
  `(progn (lib:say 0 "cellJpgDec: " ,fn ": " ,@items ": " ,(string-upcase (symbol-name code))) ,code))

(defun jpgdec-words () (+ *jpgdec-base* (* 16 (+ jpgdec-dec-max jpgdec-stream-max))))

(defun jpgdec-dec-slot (h)
  "the decoder slot of main handle H, or 255 when H is none"
  (declare (type u32 h))
  (let ((off (- h *jpgdec-base*)))
    (if (and (/= *jpgdec-base* 0) (>= h *jpgdec-base*) (< off (* 16 jpgdec-dec-max))
             (= (logand off 15) 0) (/= (aref *jpgdec-dec* (ash off -4)) 0))
        (ash off -4)
        255)))

(defun jpgdec-stream-slot (main sub)
  "the stream slot of sub handle SUB, opened by main handle MAIN, or 255"
  (declare (type u32 main sub))
  (let ((d (jpgdec-dec-slot main))
        (off (- sub (+ *jpgdec-base* (* 16 jpgdec-dec-max)))))
    (if (and (/= d 255) (>= sub (+ *jpgdec-base* (* 16 jpgdec-dec-max)))
             (< off (* 16 jpgdec-stream-max)) (= (logand off 15) 0)
             (= (aref *jpgdec-owner* (ash off -4)) (+ d 1)))
        (ash off -4)
        255)))

(defun jpgdec-close-slot (j)
  (declare (type u8 j))
  (when (/= (aref *jpgdec-copy* j) 0) (arena-free *sys-arena* (aref *jpgdec-copy* j)))
  (when (>= (aref *jpgdec-media* j) 0) (lib:host-media-close (aref *jpgdec-media* j)))
  (setf (aref *jpgdec-owner* j) 0 (aref *jpgdec-stage* j) 0 (aref *jpgdec-copy* j) 0 (aref *jpgdec-media* j) -1))

;;; ---- the source and its picture ---------------------------------------------------------

(defun jpgdec-read-file (cpu j name offset size)
  "read the file NAME from OFFSET, SIZE bytes (0: to the end), into a copy
   in HLE memory for stream J -> CELL_OK, or an error after printing it"
  (declare (type ppu cpu) (type u8 j) (type u32 name size) (type (signed-byte 64) offset))
  (let* ((w (jpgdec-words)) (len (guest-strnlen name cell_fs_max_fs_path_length))
         (e (call-lv2 "sys_fs_open" cpu name cell_fs_o_rdonly w 0 0 0)))
    (when (/= e cell_ok)
      (return-from jpgdec-read-file
        (jpgdec-fail cell_jpgdec_error_open_file "cellJpgDecOpen" "sys_fs_open of " (text name len)
                     " answers " (hex e 8))))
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
             (jpgdec-fail cell_jpgdec_error_open_file "cellJpgDecOpen" "sys_fs_lseek of " (text name len)
                          " answers " (hex e2 8)))
            ((or (< offset 0) (> offset end))
             (call-lv2 "sys_fs_close" cpu fd)
             (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecOpen" "fileOffset " (dec offset) " is outside "
                          (text name len) "'s " (udec end) " bytes"))
            ((= copy 0)
             (call-lv2 "sys_fs_close" cpu fd)
             (jpgdec-fail cell_jpgdec_error_fatal "cellJpgDecOpen" "no room in HLE memory for the "
                          (udec n) " bytes of " (text name len)))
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
                        (jpgdec-fail cell_jpgdec_error_open_file "cellJpgDecOpen" "read " (udec got) " of the "
                                     (udec n) " bytes of " (text name len)))
                 (progn (setf (aref *jpgdec-src* j) copy (aref *jpgdec-size* j) n
                              (aref *jpgdec-copy* j) copy)
                        cell_ok)))))))

;; stream J's picture decoded (once), for the call named FN (a string literal) -> CELL_OK, or an
;; error after printing it
(defmacro jpgdec-picture (j fn)
  (let ((s (gensym "J")) (h (gensym "H")) (n (gensym "N")) (in (gensym "IN")) (r (gensym "R")))
    `(let ((,s ,j))
       (if (>= (aref *jpgdec-media* ,s) 0)
           cell_ok
           (let ((,h (lib:host-media-open lib:media-jpeg)) (,n (aref *jpgdec-size* ,s)))
             (cond
               ((= ,h lib:host-media-unbuilt)
                (jpgdec-fail cell_jpgdec_error_fatal ,fn "this build decodes no JPEG (FFmpeg left out, "
                             "XSPE_MEDIA_HOST none)"))
               ((< ,h 0)
                (jpgdec-fail cell_jpgdec_error_fatal ,fn "the media layer opens no JPEG decoder (" (dec ,h) ")"))
               (t
                (let* ((,in (lib:host-media-input ,h (aref *jpgdec-src* ,s) ,n))
                       (,r (if (< ,in 0) ,in (lib:host-media-decode ,h ,n))))
                  ;; a picture is 1 (any count above 0 is one here)
                  (if (> ,r 0)
                      (progn (setf (aref *jpgdec-media* ,s) ,h) cell_ok)
                      (progn
                        (lib:host-media-close ,h)
                        (jpgdec-fail cell_jpgdec_error_header ,fn "the " (udec ,n) " bytes at "
                                     (hex (aref *jpgdec-src* ,s) 8) " give no picture (the media layer answers "
                                     (dec ,r) ")")))))))))))

;;; ---- the library -----------------------------------------------------------------------

(defhle "cellJpgDec" "cellJpgDecCreate" ((main u32) (in u32) (out u32))
  (cond
    ((or (= main 0) (= in 0) (= out 0))
     (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecCreate" "mainHandle " (hex main 8) ", threadInParam "
                  (hex in 8) ", threadOutParam " (hex out 8) ": a null pointer"))
    ((> (guest-ref cell-jpg-dec-thread-in-param spu-thread-enable in) 1)
     (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecCreate" "spuThreadEnable "
                  (udec (guest-ref cell-jpg-dec-thread-in-param spu-thread-enable in)) " is not 0 or 1"))
    ((or (= (guest-ref cell-jpg-dec-thread-in-param cb-ctrl-malloc-func in) 0)
         (= (guest-ref cell-jpg-dec-thread-in-param cb-ctrl-free-func in) 0))
     (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecCreate" "cbCtrlMallocFunc "
                  (hex (guest-ref cell-jpg-dec-thread-in-param cb-ctrl-malloc-func in) 8) ", cbCtrlFreeFunc "
                  (hex (guest-ref cell-jpg-dec-thread-in-param cb-ctrl-free-func in) 8) ": a null callback"))
    (t
     (when (= *jpgdec-base* 0)
       (setq *jpgdec-base* (hle-alloc (+ (* 16 (+ jpgdec-dec-max jpgdec-stream-max)) 32) 16)))
     (let ((slot jpgdec-dec-max))
       (dotimes (i jpgdec-dec-max)
         (when (and (= slot jpgdec-dec-max) (= (aref *jpgdec-dec* i) 0)) (setq slot i)))
       (cond ((= *jpgdec-base* 0)
              (jpgdec-fail cell_jpgdec_error_fatal "cellJpgDecCreate" "no room in HLE memory for the handles"))
             ((= slot jpgdec-dec-max)
              (jpgdec-fail cell_jpgdec_error_fatal "cellJpgDecCreate" "all " (udec jpgdec-dec-max)
                           " decoders are in use"))
             (t (setf (aref *jpgdec-dec* slot) 1)
                (mem-write 32 main (+ *jpgdec-base* (* 16 slot)))
                (mem-write 32 out 0)
                cell_ok))))))

(defhle "cellJpgDec" "cellJpgDecDestroy" ((main u32))
  (let ((d (jpgdec-dec-slot main)) (left 0))
    (declare (type u32 left))
    (if (= d 255)
        (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecDestroy" "mainHandle " (hex main 8) " is no decoder")
        (progn
          (dotimes (j jpgdec-stream-max)
            (when (= (aref *jpgdec-owner* j) (+ d 1))
              (setq left (+ left 1))
              (jpgdec-close-slot j)))
          (when (/= left 0)
            (lib:say 0 "cellJpgDec: cellJpgDecDestroy: closes the " (udec left) " streams left open"))
          (setf (aref *jpgdec-dec* d) 0)
          cell_ok))))

(defhle "cellJpgDec" "cellJpgDecOpen" ((main u32) (sub u32) (src u32) (info u32))
  (let ((d (jpgdec-dec-slot main)) (j jpgdec-stream-max))
    (declare (type u8 j))
    (dotimes (i jpgdec-stream-max)
      (when (and (= j jpgdec-stream-max) (= (aref *jpgdec-owner* i) 0)) (setq j i)))
    (cond
      ((= d 255) (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecOpen" "mainHandle " (hex main 8) " is no decoder"))
      ((or (= sub 0) (= src 0) (= info 0))
       (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecOpen" "subHandle " (hex sub 8) ", src " (hex src 8)
                    ", openInfo " (hex info 8) ": a null pointer"))
      ((= j jpgdec-stream-max)
       (jpgdec-fail cell_jpgdec_error_fatal "cellJpgDecOpen" "all " (udec jpgdec-stream-max) " streams are open"))
      (t
       (let ((sel (guest-ref cell-jpg-dec-src src-select src)) (e cell_ok))
         (declare (type u32 e))
         (setf (aref *jpgdec-copy* j) 0 (aref *jpgdec-media* j) -1)
         (cond
           ((= sel cell_jpgdec_buffer)
            (if (= (guest-ref cell-jpg-dec-src stream-ptr src) 0)
                (setq e (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecOpen" "streamPtr is null"))
                (setf (aref *jpgdec-src* j) (guest-ref cell-jpg-dec-src stream-ptr src)
                      (aref *jpgdec-size* j) (guest-ref cell-jpg-dec-src stream-size src))))
           ((= sel cell_jpgdec_file)
            (setq e (if (= (guest-ref cell-jpg-dec-src file-name src) 0)
                        (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecOpen" "fileName is null")
                        (jpgdec-read-file cpu j (guest-ref cell-jpg-dec-src file-name src)
                                          (guest-ref cell-jpg-dec-src file-offset src)
                                          (guest-ref cell-jpg-dec-src file-size src)))))
           (t (setq e (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecOpen" "srcSelect " (udec sel)
                                   " is not 0 (a file) or 1 (a buffer)"))))
         (if (/= e cell_ok)
             e
             (progn (setf (aref *jpgdec-owner* j) (+ d 1) (aref *jpgdec-stage* j) 0)
                    (mem-write 32 sub (+ *jpgdec-base* (* 16 (+ jpgdec-dec-max j))))
                    (mem-write 32 info 0)
                    cell_ok)))))))

(defhle "cellJpgDec" "cellJpgDecClose" ((main u32) (sub u32))
  (let ((j (jpgdec-stream-slot main sub)))
    (if (= j 255)
        (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecClose" "mainHandle " (hex main 8) ", subHandle "
                     (hex sub 8) ": no stream of that decoder")
        (progn (jpgdec-close-slot j) cell_ok))))

(defun jpgdec-color-space (h)
  "CellJpgDecColorSpace of the picture of media handle H"
  (declare (type s32 h))
  (let ((c (lib:host-media-color h)))
    (cond ((= c lib:media-color-grey) cell_jpg_grayscale)
          ((= c lib:media-color-ycbcr) cell_jpg_ycbcr)
          ((= c lib:media-color-rgb) cell_jpg_rgb)
          (t cell_jpg_unknown))))

(defhle "cellJpgDec" "cellJpgDecReadHeader" ((main u32) (sub u32) (info u32))
  (let ((j (jpgdec-stream-slot main sub)))
    (cond
      ((= j 255)
       (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecReadHeader" "mainHandle " (hex main 8) ", subHandle "
                    (hex sub 8) ": no stream of that decoder"))
      ((= info 0) (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecReadHeader" "info is null"))
      (t
       (let ((e (jpgdec-picture j "cellJpgDecReadHeader")))
         (if (/= e cell_ok)
             e
             (let ((h (aref *jpgdec-media* j)))
               (guest-set cell-jpg-dec-info image-width info (lib:host-media-width h))
               (guest-set cell-jpg-dec-info image-height info (lib:host-media-height h))
               (guest-set cell-jpg-dec-info num-components info (lib:host-media-components h))
               (guest-set cell-jpg-dec-info color-space info (jpgdec-color-space h))
               cell_ok)))))))

(defun jpgdec-pixel-bytes (space)
  (declare (type u32 space))
  (case space (1 1) (2 3) (t 4)))

(defhle "cellJpgDec" "cellJpgDecSetParameter" ((main u32) (sub u32) (in u32) (out u32))
  (let ((j (jpgdec-stream-slot main sub)))
    (cond
      ((= j 255)
       (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecSetParameter" "mainHandle " (hex main 8) ", subHandle "
                    (hex sub 8) ": no stream of that decoder"))
      ((or (= in 0) (= out 0))
       (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecSetParameter" "inParam " (hex in 8) ", outParam "
                    (hex out 8) ": a null pointer"))
      (t
       (let ((space (guest-ref cell-jpg-dec-in-param output-color-space in))
             (scale (guest-ref cell-jpg-dec-in-param down-scale in))
             (method (guest-ref cell-jpg-dec-in-param method in))
             (mode (guest-ref cell-jpg-dec-in-param output-mode in)))
         (cond
           ((not (or (= space cell_jpg_rgba) (= space cell_jpg_argb) (= space cell_jpg_rgb)
                     (= space cell_jpg_grayscale)))
            (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecSetParameter" "outputColorSpace " (udec space)
                         " is not one decoded here (GRAYSCALE 1, RGB 2, RGBA 10, ARGB 20)"))
           ((/= scale 1)
            (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecSetParameter" "downScale " (udec scale)
                         " is not one decoded here (1)"))
           ((> method 1)
            (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecSetParameter" "method " (udec method)
                         " is not 0 (fast) or 1 (quality)"))
           ((> mode 1)
            (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecSetParameter" "outputMode " (udec mode)
                         " is not 0 (top to bottom) or 1 (bottom to top)"))
           (t
            (let ((e (jpgdec-picture j "cellJpgDecSetParameter")))
              (if (/= e cell_ok)
                  e
                  (let* ((h (aref *jpgdec-media* j)) (w (lib:host-media-width h)) (bytes (jpgdec-pixel-bytes space)))
                    (setf (aref *jpgdec-stage* j) 1
                          (aref *jpgdec-mode* j) (logand mode 1)
                          (aref *jpgdec-space* j) (logand space #xFF)
                          (aref *jpgdec-alpha* j) (guest-ref cell-jpg-dec-in-param output-color-alpha in)
                          (aref *jpgdec-command* j) (guest-ref cell-jpg-dec-in-param command-ptr in))
                    (guest-set cell-jpg-dec-out-param output-width-byte out (* bytes w))
                    (guest-set cell-jpg-dec-out-param output-width out w)
                    (guest-set cell-jpg-dec-out-param output-height out (lib:host-media-height h))
                    (guest-set cell-jpg-dec-out-param output-components out bytes)
                    (guest-set cell-jpg-dec-out-param output-mode out mode)
                    (guest-set cell-jpg-dec-out-param output-color-space out space)
                    (guest-set cell-jpg-dec-out-param down-scale out 1)
                    (guest-set cell-jpg-dec-out-param use-memory-space out 0)
                    cell_ok))))))))))

(defun jpgdec-finish (data pitch w h bytes alpha argb flip)
  "the picture the media layer wrote at DATA: ALPHA in every pixel of a
   4-byte layout (byte 0 for ARGB, 3 for RGBA), and its rows reversed when FLIP is 1"
  (declare (type u32 data pitch w h bytes alpha) (type (unsigned-byte 1) argb flip))
  (when (= bytes 4)
    (dotimes (y h)
      (let ((row (+ data (* y pitch) (if (= argb 1) 0 3))))
        (dotimes (x w) (mem-write 8 (+ row (* 4 x)) alpha)))))
  (when (= flip 1)
    (dotimes (y (floor h 2))
      (let ((a (+ data (* y pitch))) (b (+ data (* (- h 1 y) pitch))))
        (dotimes (i (* w bytes))
          (let ((t0 (mem-read 8 (+ a i))))
            (mem-write 8 (+ a i) (mem-read 8 (+ b i)))
            (mem-write 8 (+ b i) t0)))))))

(defhle "cellJpgDec" "cellJpgDecDecodeData" ((main u32) (sub u32) (data u32) (ctrl u32) (info u32))
  (let ((j (jpgdec-stream-slot main sub)))
    (when (/= info 0) (guest-set cell-jpg-dec-data-out-info status info cell_jpgdec_dec_status_stop))
    (cond
      ((= j 255)
       (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecDecodeData" "mainHandle " (hex main 8) ", subHandle "
                    (hex sub 8) ": no stream of that decoder"))
      ((or (= data 0) (= ctrl 0) (= info 0))
       (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecDecodeData" "data " (hex data 8) ", dataCtrlParam "
                    (hex ctrl 8) ", dataOutInfo " (hex info 8) ": a null pointer"))
      ((= (aref *jpgdec-stage* j) 0)
       (jpgdec-fail cell_jpgdec_error_seq "cellJpgDecDecodeData" "no cellJpgDecSetParameter on this stream yet"))
      ;; there since the header, but after a state load (JPGDEC-LOADED)
      ((/= (jpgdec-picture j "cellJpgDecDecodeData") cell_ok) cell_jpgdec_error_fatal)
      (t
       (let* ((h (aref *jpgdec-media* j)) (w (lib:host-media-width h)) (ht (lib:host-media-height h))
              (space (aref *jpgdec-space* j)) (bytes (jpgdec-pixel-bytes space)) (pitch (mem-read 64 ctrl)))
         (cond
           ((< pitch (* bytes w))
            (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecDecodeData" "outputBytesPerLine " (udec pitch)
                         " is below a row's " (udec (* bytes w)) " bytes"))
           ((> pitch #xFFFFFFFF)
            (jpgdec-fail cell_jpgdec_error_arg "cellJpgDecDecodeData" "outputBytesPerLine " (udec pitch)
                         " is past the 4 GiB of guest memory"))
           ((and (/= (aref *jpgdec-command* j) 0)
                 (= (mem-read 32 (aref *jpgdec-command* j)) cell_jpgdec_stop))
            (lib:say 0 "cellJpgDec: cellJpgDecDecodeData: commandPtr " (hex (aref *jpgdec-command* j) 8)
                     " says CELL_JPGDEC_STOP: nothing decoded")
            cell_ok)
           (t
            (let ((r (lib:host-media-image h data (ldb (byte 32 0) pitch)
                                           (case space (1 lib:media-pixel-grey) (2 lib:media-pixel-rgb)
                                             (20 lib:media-pixel-argb) (t lib:media-pixel-rgba)))))
              (if (/= r 0)
                  (jpgdec-fail cell_jpgdec_error_stream_format "cellJpgDecDecodeData" "the media layer writes no "
                               (udec w) "x" (udec ht) " picture at " (hex data 8) " (it answers " (dec r) ")")
                  (progn
                    (jpgdec-finish data (ldb (byte 32 0) pitch) w ht bytes (aref *jpgdec-alpha* j)
                                   (if (= space cell_jpg_argb) 1 0) (aref *jpgdec-mode* j))
                    (guest-set cell-jpg-dec-data-out-info mean info 0)
                    (guest-set cell-jpg-dec-data-out-info output-lines info ht)
                    (guest-set cell-jpg-dec-data-out-info status info cell_jpgdec_dec_status_finish)
                    cell_ok))))))))))

(defhle-todo "cellJpgDec"
  "cellJpgDecExtCreate" "cellJpgDecExtOpen" "cellJpgDecExtReadHeader" "cellJpgDecExtSetParameter"
  "cellJpgDecExtDecodeData")
