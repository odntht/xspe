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

;;; ---- state, handle table, file source and lifecycle (imgdec.lisp) --------------------

(declaim (type (simple-array (unsigned-byte 8) (16)) *jpgdec-space*)
         (type (simple-array (signed-byte 32) (16)) *jpgdec-media*))
;; media handle once its picture is decoded (-1 before), and output colour space
(defparameter *jpgdec-media* (make-array 16 :element-type '(signed-byte 32) :initial-element -1))
(defparameter *jpgdec-space* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))

(define-imgdec-common jpgdec "cellJpgDec"
  :err-arg cell_jpgdec_error_arg
  :err-fatal cell_jpgdec_error_fatal
  :err-open-file cell_jpgdec_error_open_file
  :src-file cell_jpgdec_file
  :src-buffer cell_jpgdec_buffer
  :thread-in-struct cell-jpg-dec-thread-in-param
  :src-struct cell-jpg-dec-src
  :signed-enums nil
  :codec-version 0
  :on-reset (progn (when (>= (aref *jpgdec-media* i) 0) (lib:host-media-close (aref *jpgdec-media* i)))
                   (setf (aref *jpgdec-media* i) -1))
  :on-close (progn (when (>= (aref *jpgdec-media* j) 0) (lib:host-media-close (aref *jpgdec-media* j)))
                   (setf (aref *jpgdec-media* j) -1))
  :on-open-init (setf (aref *jpgdec-media* j) -1))

(defun jpgdec-loaded ()
  "a state was loaded: the media decoders are those of the run before it. No stream has its picture, and the next call
   that wants it decodes the stream's bytes again (JPGDEC-PICTURE)"
  (dotimes (i imgdec-stream-max) (setf (aref *jpgdec-media* i) -1))
  nil)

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
