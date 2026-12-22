;;;; pngdec.lisp - cellPngDec: PNG images decoded from a file or from memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Create, Open, ReadHeader, SetParameter, DecodeData, Close and Destroy
;;;; over src/lib/png.lisp, on the calling thread and at once: no SPU thread
;;;; is started, so a CELL_PNGDEC_STOP in commandPtr is seen only before the
;;;; decoding begins. The decoder's memory is the HLE's: the game's malloc
;;;; and free callbacks must be given but are never called, and
;;;; initSpaceAllocated and useMemorySpace say 0. What DecodeData works in (the
;;;; image data in one piece and its scanlines, the size of the picture) is the
;;;; staging area's (src/lib/util.lisp), free once the program is loaded, and
;;;; given back before it returns: the HLE's arena, 16 MiB for everything, is
;;;; smaller than one picture of 2048 x 2048. A file source is read whole
;;;; at Open through sys_fs (an fd of its own, closed again), from fileOffset
;;;; and for fileSize bytes (0: to the end). The output is 8-bit RGBA or ARGB,
;;;; one pixel a 4-byte word; another output colour space, depth or packing
;;;; is CELL_PNGDEC_ERROR_ARG. Every error is printed with the value that
;;;; caused it.
;;;;
;;;; A handle is an address in a table in HLE memory, 16 bytes a slot:
;;;; decoders (main handles) first, then streams (sub handles).

(in-package :sys.ps3.lv2)

(defconstant cell_pngdec_error_header #x80611201)
(defconstant cell_pngdec_error_stream_format #x80611202)
(defconstant cell_pngdec_error_arg #x80611203)
(defconstant cell_pngdec_error_seq #x80611204)
(defconstant cell_pngdec_error_fatal #x80611206)
(defconstant cell_pngdec_error_open_file #x80611207)

(defconstant cell_pngdec_file 0)
(defconstant cell_pngdec_buffer 1)
(defconstant cell_pngdec_rgba 10)
(defconstant cell_pngdec_argb 20)
(defconstant cell_pngdec_1byte_per_1pixel 1)
(defconstant cell_pngdec_fix_alpha 1)
(defconstant cell_pngdec_bottom_to_top 1)
(defconstant cell_pngdec_stop 1)
(defconstant cell_pngdec_dec_status_finish 0)
(defconstant cell_pngdec_dec_status_stop 1)
(defconstant pngdec-codec-version #x00420000)

(define-guest-struct cell-png-dec-thread-in-param
  (spu-thread-enable s32) (ppu-thread-priority u32) (spu-thread-priority u32)
  (cb-ctrl-malloc-func u32) (cb-ctrl-malloc-arg u32) (cb-ctrl-free-func u32) (cb-ctrl-free-arg u32))

(define-guest-struct cell-png-dec-src
  (src-select s32) (file-name u32) (file-offset s64) (file-size u32)
  (stream-ptr u32) (stream-size u32) (spu-thread-enable s32))

(define-guest-struct cell-png-dec-info
  (image-width u32) (image-height u32) (num-components u32) (color-space s32) (bit-depth u32)
  (interlace-method s32) (chunk-information u32))

(define-guest-struct cell-png-dec-in-param
  (command-ptr u32) (output-mode s32) (output-color-space s32) (output-bit-depth u32)
  (output-pack-flag s32) (output-alpha-select s32) (output-color-alpha u32))

(define-guest-struct cell-png-dec-out-param
  (output-width-byte u64) (output-width u32) (output-height u32) (output-components u32)
  (output-bit-depth u32) (output-mode s32) (output-color-space s32) (use-memory-space u32))

(define-guest-struct cell-png-dec-data-out-info
  (chunk-information u32) (num-text u32) (num-unknown-chunk u32) (status s32))

;;; ---- state, handle table, file source and lifecycle (imgdec.lisp) --------------------

(declaim (type (simple-array (unsigned-byte 8) (16)) *pngdec-fixed* *pngdec-argb*))
;; SetParameter's PNG-specific options: ARGB, fixed alpha flag
(defparameter *pngdec-argb* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pngdec-fixed* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))

(define-imgdec-common pngdec "cellPngDec"
  :err-arg cell_pngdec_error_arg
  :err-fatal cell_pngdec_error_fatal
  :err-open-file cell_pngdec_error_open_file
  :src-file cell_pngdec_file
  :src-buffer cell_pngdec_buffer
  :thread-in-struct cell-png-dec-thread-in-param
  :src-struct cell-png-dec-src
  :signed-enums t
  :codec-version pngdec-codec-version
  :on-open-check
  ((/= (lib:png-parse (aref *pngdec-src* j) (aref *pngdec-size* j) 1) lib:fmt-ok)
   (pngdec-close-slot j)
   (if (= sel cell_pngdec_file)
       (let ((name (guest-ref cell-png-dec-src file-name src)))
         (pngdec-fail cell_pngdec_error_header "cellPngDecOpen" "the "
                      (udec (aref *pngdec-size* j)) " bytes read from "
                      (text name (guest-strnlen name cell_fs_max_fs_path_length))
                      " have no good PNG header"))
       (pngdec-fail cell_pngdec_error_header "cellPngDecOpen" "the PNG at "
                    (hex (aref *pngdec-src* j) 8) " (" (udec (aref *pngdec-size* j))
                    " bytes) has no good header"))))

;;; ---- the library -----------------------------------------------------------------------

(defun pngdec-color-space (ctype)
  (declare (type u8 ctype))
  (case ctype (0 1) (2 2) (3 4) (4 9) (t 10)))

(defhle "cellPngDec" "cellPngDecReadHeader" ((main u32) (sub u32) (info u32))
  (let ((j (pngdec-stream-slot main sub)))
    (cond
      ((= j 255)
       (pngdec-fail cell_pngdec_error_arg "cellPngDecReadHeader" "mainHandle " (hex main 8) ", subHandle "
                    (hex sub 8) ": no stream of that decoder"))
      ((= info 0) (pngdec-fail cell_pngdec_error_arg "cellPngDecReadHeader" "info is null"))
      ((/= (lib:png-parse (aref *pngdec-src* j) (aref *pngdec-size* j) 1) lib:fmt-ok)
       (pngdec-fail cell_pngdec_error_header "cellPngDecReadHeader" "the PNG at " (hex (aref *pngdec-src* j) 8)
                    " changed since Open"))
      (t
       (guest-set cell-png-dec-info image-width info lib:*png-width*)
       (guest-set cell-png-dec-info image-height info lib:*png-height*)
       (guest-set cell-png-dec-info num-components info (case lib:*png-ctype* (2 3) (4 2) (6 4) (t 1)))
       (guest-set cell-png-dec-info color-space info (pngdec-color-space lib:*png-ctype*))
       (guest-set cell-png-dec-info bit-depth info lib:*png-depth*)
       (guest-set cell-png-dec-info interlace-method info lib:*png-interlace*)
       (guest-set cell-png-dec-info chunk-information info lib:*png-chunks-head*)
       cell_ok))))

(defhle "cellPngDec" "cellPngDecSetParameter" ((main u32) (sub u32) (in u32) (out u32))
  (let ((j (pngdec-stream-slot main sub)))
    (if (= j 255)
        (pngdec-fail cell_pngdec_error_arg "cellPngDecSetParameter" "mainHandle " (hex main 8) ", subHandle "
                     (hex sub 8) ": no stream of that decoder")
        (if (or (= in 0) (= out 0))
            (pngdec-fail cell_pngdec_error_arg "cellPngDecSetParameter" "inParam " (hex in 8) ", outParam "
                         (hex out 8) ": a null pointer")
            (let ((space (guest-ref cell-png-dec-in-param output-color-space in))
                  (depth (guest-ref cell-png-dec-in-param output-bit-depth in))
                  (pack (guest-ref cell-png-dec-in-param output-pack-flag in))
                  (mode (guest-ref cell-png-dec-in-param output-mode in))
                  (sel (guest-ref cell-png-dec-in-param output-alpha-select in))
                  (alpha (guest-ref cell-png-dec-in-param output-color-alpha in)))
              (cond
                ((and (/= space cell_pngdec_rgba) (/= space cell_pngdec_argb))
                 (pngdec-fail cell_pngdec_error_arg "cellPngDecSetParameter" "outputColorSpace " (dec space)
                              " is not one decoded here (RGBA 10, ARGB 20)"))
                ((/= depth 8)
                 (pngdec-fail cell_pngdec_error_arg "cellPngDecSetParameter" "outputBitDepth " (udec depth)
                              " is not one decoded here (8)"))
                ((/= pack cell_pngdec_1byte_per_1pixel)
                 (pngdec-fail cell_pngdec_error_arg "cellPngDecSetParameter" "outputPackFlag " (dec pack)
                              " is not one decoded here (1, a byte a component)"))
                ((or (< mode 0) (> mode 1))
                 (pngdec-fail cell_pngdec_error_arg "cellPngDecSetParameter" "outputMode " (dec mode)
                              " is not 0 (top to bottom) or 1 (bottom to top)"))
                ((or (< sel 0) (> sel 1))
                 (pngdec-fail cell_pngdec_error_arg "cellPngDecSetParameter" "outputAlphaSelect " (dec sel)
                              " is not 0 (the stream's) or 1 (fixed)"))
                ((> alpha 255)
                 (pngdec-fail cell_pngdec_error_arg "cellPngDecSetParameter" "outputColorAlpha " (udec alpha)
                              " is not from 0 to 255"))
                ((/= (lib:png-parse (aref *pngdec-src* j) (aref *pngdec-size* j) 1) lib:fmt-ok)
                 (pngdec-fail cell_pngdec_error_header "cellPngDecSetParameter" "the PNG at "
                              (hex (aref *pngdec-src* j) 8) " changed since Open"))
                (t
                 (setf (aref *pngdec-stage* j) 1
                       (aref *pngdec-mode* j) (logand mode 1)
                       (aref *pngdec-argb* j) (if (= space cell_pngdec_argb) 1 0)
                       (aref *pngdec-fixed* j) (logand sel 1)
                       (aref *pngdec-alpha* j) (logand alpha #xFF)
                       (aref *pngdec-command* j) (guest-ref cell-png-dec-in-param command-ptr in))
                 (guest-set cell-png-dec-out-param output-width-byte out (* 4 lib:*png-width*))
                 (guest-set cell-png-dec-out-param output-width out lib:*png-width*)
                 (guest-set cell-png-dec-out-param output-height out lib:*png-height*)
                 (guest-set cell-png-dec-out-param output-components out 4)
                 (guest-set cell-png-dec-out-param output-bit-depth out 8)
                 (guest-set cell-png-dec-out-param output-mode out mode)
                 (guest-set cell-png-dec-out-param output-color-space out space)
                 (guest-set cell-png-dec-out-param use-memory-space out 0)
                 cell_ok)))))))

(defhle "cellPngDec" "cellPngDecDecodeData" ((main u32) (sub u32) (data u32) (ctrl u32) (info u32))
  (let ((j (pngdec-stream-slot main sub)))
    (when (/= info 0) (guest-set cell-png-dec-data-out-info status info cell_pngdec_dec_status_stop))
    (cond
      ((= j 255)
       (pngdec-fail cell_pngdec_error_arg "cellPngDecDecodeData" "mainHandle " (hex main 8) ", subHandle "
                    (hex sub 8) ": no stream of that decoder"))
      ((or (= data 0) (= ctrl 0) (= info 0))
       (pngdec-fail cell_pngdec_error_arg "cellPngDecDecodeData" "data " (hex data 8) ", dataCtrlParam "
                    (hex ctrl 8) ", dataOutInfo " (hex info 8) ": a null pointer"))
      ((= (aref *pngdec-stage* j) 0)
       (pngdec-fail cell_pngdec_error_seq "cellPngDecDecodeData" "no cellPngDecSetParameter on this stream yet"))
      ((/= (lib:png-parse (aref *pngdec-src* j) (aref *pngdec-size* j) 0) lib:fmt-ok)
       (pngdec-fail cell_pngdec_error_stream_format "cellPngDecDecodeData" "the PNG at "
                    (hex (aref *pngdec-src* j) 8) " (" (udec (aref *pngdec-size* j)) " bytes) is not whole"))
      ((< (mem-read 64 ctrl) (* 4 lib:*png-width*))
       (pngdec-fail cell_pngdec_error_arg "cellPngDecDecodeData" "outputBytesPerLine " (udec (mem-read 64 ctrl))
                    " is below a row's " (udec (* 4 lib:*png-width*)) " bytes"))
      ((> (mem-read 64 ctrl) #xFFFFFFFF)
       (pngdec-fail cell_pngdec_error_arg "cellPngDecDecodeData" "outputBytesPerLine " (udec (mem-read 64 ctrl))
                    " is past the 4 GiB of guest memory"))
      ((and (/= (aref *pngdec-command* j) 0) (= (mem-read 32 (aref *pngdec-command* j)) cell_pngdec_stop))
       (lib:say 0 "cellPngDec: cellPngDecDecodeData: commandPtr " (hex (aref *pngdec-command* j) 8)
                " says CELL_PNGDEC_STOP: nothing decoded")
       cell_ok)
      (t
       (let* ((need (lib:png-raw-size)) (isize lib:*png-idat-size*) (top lib:*stage-top*)
              (idat (if (> (+ need isize) #xFFFFFFF) 0 (lib:stage-alloc (max isize 16))))
              (raw (if (= idat 0) 0 (lib:stage-alloc (ldb (byte 32 0) need)))))
         (cond
           ((> need #xFFFFFFFF)
            (pngdec-fail cell_pngdec_error_fatal "cellPngDecDecodeData" "a " (udec lib:*png-width*) "x"
                         (udec lib:*png-height*) " PNG is past what guest memory holds"))
           ((= raw 0)
            (setq lib:*stage-top* top)
            (pngdec-fail cell_pngdec_error_fatal "cellPngDecDecodeData" "no room in the staging area to decode a "
                         (udec lib:*png-width*) "x" (udec lib:*png-height*) " PNG: " (udec isize)
                         " bytes of image data and " (udec need) " of scanlines"))
           (t
            (let ((r (lib:png-decode (aref *pngdec-src* j) (aref *pngdec-size* j) idat raw data
                                     (ldb (byte 32 0) (mem-read 64 ctrl)) (aref *pngdec-argb* j)
                                     (aref *pngdec-fixed* j) (aref *pngdec-alpha* j) (aref *pngdec-mode* j))))
              (setq lib:*stage-top* top)
              (if (/= r lib:fmt-ok)
                  (pngdec-fail cell_pngdec_error_stream_format "cellPngDecDecodeData" "the PNG at "
                               (hex (aref *pngdec-src* j) 8) " does not decode")
                  (progn
                    (guest-set cell-png-dec-data-out-info chunk-information info lib:*png-chunks*)
                    (guest-set cell-png-dec-data-out-info num-text info lib:*png-text*)
                    (guest-set cell-png-dec-data-out-info num-unknown-chunk info lib:*png-unknown*)
                    (guest-set cell-png-dec-data-out-info status info cell_pngdec_dec_status_finish)
                    cell_ok))))))))))

(defhle-todo "cellPngDec"
  "cellPngDecExtCreate" "cellPngDecExtOpen" "cellPngDecExtReadHeader" "cellPngDecExtSetParameter"
  "cellPngDecExtDecodeData" "cellPngDecGetUnknownChunks" "cellPngDecGetpCAL" "cellPngDecGetcHRM"
  "cellPngDecGetsCAL" "cellPngDecGetpHYs" "cellPngDecGetoFFs" "cellPngDecGetsPLT" "cellPngDecGetbKGD"
  "cellPngDecGettIME" "cellPngDecGethIST" "cellPngDecGettRNS" "cellPngDecGetsBIT" "cellPngDecGetiCCP"
  "cellPngDecGetsRGB" "cellPngDecGetgAMA" "cellPngDecGetPLTE" "cellPngDecGetTextChunk")
