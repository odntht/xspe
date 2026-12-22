;;;; media.lisp - the media layer: an encoded packet or picture in, 16-bit PCM or pixels out, per codec.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Any machine's HLE decodes the codecs its firmware carried through these
;;;; host interfaces, on the platform's abstract media state
;;;; (tools/ctil/resolute/media/media.h, docs/media.md): streams by handle,
;;;; their staged input and their output described as data (layout, planes
;;;; and pitches, colour model, chroma siting, range, matrix, timestamp). Its
;;;; back end is the build's media host (XSPE_MEDIA_HOST, cmake/switch.cmake):
;;;; ffmpeg (FFmpeg's libavcodec decodes, its libswscale converts pixels) or
;;;; none (every open answers HOST-MEDIA-UNBUILT). The back ends' calls are
;;;; priced as a command ISA (src/hostisa/media/), and the codecs' bitstreams
;;;; are described as data (src/lib/mediafmt/). A codec that needs its configuration (ATRAC9,
;;;; AAC's raw frames) is opened with it (HOST-MEDIA-OPEN-CONFIG). A decoder is a handle (>= 0) that keeps its state
;;;; from packet to packet (MP3's layer III frames borrow bits from the
;;;; frames before them). Its input is staged a byte at a time
;;;; (HOST-MEDIA-PUT: from an SPU's local store, say) or from guest memory
;;;; (HOST-MEDIA-INPUT), then decoded (HOST-MEDIA-DECODE: for audio the
;;;; samples per channel, for a picture 1, 0 when it gave nothing yet, or a
;;;; HOST-MEDIA- error); at the stream's end HOST-MEDIA-FLUSH gives what the
;;;; decoder still holds, one output a call. Audio comes back as signed 16-bit samples
;;;; (HOST-MEDIA-SAMPLE); a picture's size is HOST-MEDIA-WIDTH and -HEIGHT,
;;;; its coded colour components and model HOST-MEDIA-COMPONENTS and -COLOR,
;;;; and HOST-MEDIA-IMAGE writes it to guest memory in a MEDIA-PIXEL- format.
;;;;
;;;; The references below are a stand-in decoder for the tests. Audio: a
;;;; packet of N bytes gives 4 samples on each of 2 channels, sample I of
;;;; channel C being ((byte I of the packet) - 128) * 256 + C. Pictures: any
;;;; packet is 2x2 RGB, pixel (X, Y) of colour R = byte (2Y + X), G = 16X,
;;;; B = 16Y, alpha 255, grey R.

(in-package :lib)

(defconstant media-mp3 1)
(defconstant media-atrac3 2)
(defconstant media-atrac3plus 3)
(defconstant media-jpeg 4)
(defconstant media-atrac9 5)            ; the PS Vita's: its configuration through HOST-MEDIA-OPEN-CONFIG
(defconstant media-aac 6)               ; raw frames (an AudioSpecificConfig) or ADTS
(defconstant media-h264 7)
(defconstant media-vp8 8)
(defconstant media-vp9 9)              ; Annex B access units

;; the pixel formats of HOST-MEDIA-IMAGE, in this byte order in memory: 4 bytes a pixel, then RGB in 3 and grey in 1
(defconstant media-pixel-argb 1)
(defconstant media-pixel-rgba 2)
(defconstant media-pixel-rgb 3)
(defconstant media-pixel-grey 4)

;; a picture's colour model (HOST-MEDIA-COLOR)
(defconstant media-color-other 0)
(defconstant media-color-grey 1)
(defconstant media-color-ycbcr 2)
(defconstant media-color-rgb 3)

(defconstant host-media-unbuilt -1)     ; the build has no decoder library
(defconstant host-media-unknown -2)     ; a codec it does not know
(defconstant host-media-full -3)        ; no free handle
(defconstant host-media-invalid -4)     ; the packet is not one the decoder takes

(declaim (type (simple-array (unsigned-byte 8) (8192)) *ref-media-in*)
         (type (unsigned-byte 32) *ref-media-open*))
(defparameter *ref-media-in* (make-array 8192 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ref-media-open* 0)

;; a decoder of CODEC (MEDIA-) -> its handle, or a negative HOST-MEDIA- code.
;; When built with XSPE_MEDIA_HOST=lisp (:media-lisp), src/lib/media/backend.lisp defines
;; HOST-MEDIA-* directly as pure static Lisp functions; otherwise they are host calls.
(build-case
  (:media-lisp nil)
  (t
   (defhost host-media-open ((codec u32)) s32
     (if (or (= codec media-mp3) (= codec media-jpeg))
         (progn (setq *ref-media-open* (+ *ref-media-open* 1)) (- *ref-media-open* 1))
         host-media-unknown))

   (defhost host-media-close ((h u32)) nil
     nil)

   ;; a decoder of CODEC with its configuration: the N bytes at guest EA as the codec's extra data (FFmpeg's
   ;; extradata: ATRAC9's 12 bytes, a version word then its 4-byte configuration; ATRAC3's 14-byte WAVE extradata;
   ;; AAC's AudioSpecificConfig; N 0 for none), ALIGN as its block size for audio (ATRAC3/ATRAC3plus frame, ATRAC9
   ;; superframe, 0 for none; 1 for video decodes pictures in decode order for NVDEC), CHANNELS and RATE (0 when
   ;; carried by the bitstream or extradata) -> its handle, or a negative HOST-MEDIA- code. Reference: as
   ;; HOST-MEDIA-OPEN, for the audio codecs
   (defhost host-media-open-config ((codec u32) (ea u32) (n u32) (align u32) (channels u32) (rate u32)) s32
     (if (or (= codec media-mp3) (= codec media-atrac3) (= codec media-atrac3plus)
             (= codec media-atrac9) (= codec media-aac))
         (progn (setq *ref-media-open* (+ *ref-media-open* 1)) (- *ref-media-open* 1))
         host-media-unknown))

   ;; byte I of the packet of decoder H
   (defhost host-media-put ((h u32) (i u32) (b u32)) nil
     (when (< i 8192) (setf (aref *ref-media-in* i) (logand b #xFF)))
     nil)

   ;; N bytes of guest memory at EA as H's input -> N, or a negative HOST-MEDIA- code
   (defhost host-media-input ((h u32) (ea u32) (n u32)) s32
     (if (> n 8192)
         host-media-invalid
         (progn (dotimes (i n) (setf (aref *ref-media-in* i) (mem-read 8 (+ ea i)))) n)))

   ;; decode the N-byte packet staged for H -> samples per channel, 0, or a negative HOST-MEDIA- code
   (defhost host-media-decode ((h u32) (n u32)) s32
     (if (< n 4) host-media-invalid 4))

   ;; the end of H's stream: what the decoder still holds (H.264's pictures kept for output order) given, one a call,
   ;; as a decode gives it -> samples per channel or 1, 0 when nothing is left (H then takes a new stream), or a
   ;; negative HOST-MEDIA- code (HOST-MEDIA-UNBUILT where no decoder can drain). From the first call until one gives
   ;; 0, a decode of H is refused (HOST-MEDIA-INVALID). Reference: the stand-in decoder holds nothing
   (defhost host-media-flush ((h u32)) s32
     0)

   ;; the channels of the samples the last decode of H gave
   (defhost host-media-channels ((h u32)) u32
     2)

   ;; sample I of channel CH (audio: -32768..32767; picture: ch 0..2 byte I of plane CH, ch 4..6 four packed LE
   ;; bytes of plane CH-4 starting at byte 4*I, ch 8 four packed LE NV12 chroma bytes starting at byte 4*I)
   (defhost host-media-sample ((h u32) (ch u32) (i u32)) s32
     (+ (* (- (aref *ref-media-in* (logand i 8191)) 128) 256) ch))

   ;; the width and height of the picture the last decode of H gave, 0 for none
   (defhost host-media-width ((h u32)) u32
     2)

   (defhost host-media-height ((h u32)) u32
     2)

   ;; the colour components of the picture the last decode of H gave (alpha not counted), 0 for none
   (defhost host-media-components ((h u32)) u32
     3)

   ;; its colour model, a MEDIA-COLOR-
   (defhost host-media-color ((h u32)) u32
     media-color-rgb)

   ;; the picture of the last decode of H to guest memory at EA, rows PITCH bytes apart, in MEDIA-PIXEL- FORMAT -> 0, or a
   ;; negative HOST-MEDIA- code
   (defhost host-media-image ((h u32) (ea u32) (pitch u32) (format u32)) s32
     (if (or (< format media-pixel-argb) (> format media-pixel-grey))
         host-media-invalid
         (progn
           (dotimes (y 2)
             (dotimes (x 2)
               (let* ((r (aref *ref-media-in* (+ (* 2 y) x))) (g (* 16 x)) (b (* 16 y))
                      (a (+ ea (* y pitch) (* x (case format (3 3) (4 1) (t 4))))))
                 (case format
                   (1 (mem-write 8 a 255) (mem-write 8 (+ a 1) r) (mem-write 8 (+ a 2) g) (mem-write 8 (+ a 3) b))
                   (2 (mem-write 8 a r) (mem-write 8 (+ a 1) g) (mem-write 8 (+ a 2) b) (mem-write 8 (+ a 3) 255))
                   (3 (mem-write 8 a r) (mem-write 8 (+ a 1) g) (mem-write 8 (+ a 2) b))
                   (t (mem-write 8 a r))))))
           0)))))

(defconstant media-handles 64)          ; more than the platform keeps (CTIL_MEDIA_MAX)
(defun media-close-all ()
  "close every decoder of the platform: after a state load they are those of the run before it, and the handles in the
   state name decoders of the run that saved it. The machine forgets its handles, or opens a decoder for each again"
  (dotimes (h media-handles) (host-media-close h))
  nil)
