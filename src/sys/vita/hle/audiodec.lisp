;;;; audiodec.lisp - SceAudiodec: ATRAC9, MP3 and AAC through the kit's media layer; SceCodecEngine's memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [VITAHEADERS psp2/audiodec.h; SCARLETNX src/vita/hle/audiodec.c] A
;;;; decoder is a media layer decoder (lib/media.lisp: FFmpeg's, behind its
;;;; defhosts, in a build with it): ATRAC9 opened with its configuration
;;;; (FFmpeg's extradata: a version word, then SceAudiodecInfoAt9's 4-byte
;;;; configData; its block size the superframe), AAC with the
;;;; AudioSpecificConfig a raw frame needs (AAC LC, the rate's index, the
;;;; channels), MP3 as it is. SceAudiodecCtrl (#x28 bytes): its size, the
;;;; handle (#x4), the stream (#x8), the bytes a call took (#xC), the most it
;;;; takes (#x10), the PCM (#x14), the bytes a call gave (#x18), the most it
;;;; gives (#x1C), the word length (#x20), the codec's info (#x24). The
;;;; output is 16-bit PCM, interleaved, a frame a call (N with
;;;; DecodeNFrames).
;;;;
;;;; ATRAC9's configuration word (big-endian): #xFE, the sample rate's index
;;;; (4 bits), the channels' layout (3), a zero bit, the frame's bytes less
;;;; one (11), the superframe's frames as a power of two (2). Its rates by
;;;; index and samples a frame are FFmpeg's at9_tab_samplerates and
;;;; at9_tab_sri_frame_log2, its channels by layout FFmpeg's at9_block_layout
;;;; (mono, dual mono, stereo, 5.1, 7.1, quad) [FFMPEG libavcodec/atrac9tab.h].
;;;; A superframe of several frames decodes whole at its first frame (the
;;;; decoder takes it whole); its frames' PCM is kept and given a frame a
;;;; call, the stream going on by the superframe at its first.
;;;;
;;;; Without the media layer (-DXSPE_MEDIA_HOST=none) a decoder can't be made
;;;; (SCE_AUDIODEC_ERROR_API_FAIL), said once.

(in-package :sys.vita)

(defconstant +ad-err-api+ #x807F0000)
(defconstant +ad-err-type+ #x807F0001)
(defconstant +ad-err-handles+ #x807F0007)
(defconstant +ad-err-ptr+ #x807F0008)
(defconstant +ad-err-handle+ #x807F0009)
(defconstant +ad-err-size+ #x807F000D)
(defconstant +ad-at9+ #x1003)
(defconstant +ad-mp3+ #x1004)
(defconstant +ad-aac+ #x1005)
(defconstant +ad-max+ 16)
(defconstant +ad-pcm+ (+ +kdata-base+ #x600000))    ; each decoder's superframe of PCM, 16 KiB
(defconstant +ad-cfg+ (+ +kdata-base+ #x640000))    ; a decoder's configuration being made, 16 bytes

(defmacro define-ad-table (&rest names)
  `(progn (declaim (type (simple-array u32 (16)) ,@names))
          ,@(mapcar (lambda (n) `(defparameter ,n (make-array 16 :element-type 'u32 :initial-element 0))) names)))
;; used, type, the media handle, channels, samples a frame, bytes a frame, frames a superframe, the next frame; and what
;; the media decoder is opened with (AD-OPEN): ATRAC9's configuration word or AAC's two bytes (0: ADTS), the block
;; size, the rate
(define-ad-table *ad-used* *ad-type* *ad-media* *ad-ch* *ad-samples* *ad-bytes* *ad-frames* *ad-index*
                 *ad-conf* *ad-align* *ad-rate*)
(declaim (type u32 *ad-said*))
(defparameter *ad-said* 0)

(defun ad-of (ctrl)
  (declare (type u32 ctrl))
  (let ((h (if (= ctrl 0) 0 (mem-read 32 (+ ctrl 4) :le))))
    (if (and (>= h 1) (<= h +ad-max+) (= (aref *ad-used* (- h 1)) 1)) (- h 1) +ad-max+)))

(defvhle "sceAudiodecInitLibrary" :ret :u32 :args () 0)
(defvhle "sceAudiodecTermLibrary" :ret :u32 :args () 0)
(defvhle "sceAudiodecGetInternalError" :ret :u32 :args () 0)
(defvhle "sceAudiodecGetContextSize" :ret :u32 :args ((ctrl :addr) (type :u32))
  (cond ((= ctrl 0) +ad-err-ptr+)
        ((/= (mem-read 32 ctrl :le) #x28) +ad-err-size+)
        ((= type +ad-aac+) #x18000)
        ((= type +ad-at9+) #xC00)
        ((= type +ad-mp3+) #x4000)
        (t +ad-err-type+)))

(defun at9-rate (i)
  (declare (type u32 i))
  (case i (0 11025) (1 12000) (2 16000) (3 22050) (4 24000) (5 32000) (6 44100) (7 48000) (8 44100) (9 48000)
    (10 64000) (11 88200) (12 96000) (13 128000) (14 176400) (t 192000)))
(defun at9-frame-log2 (i) (declare (type u32 i)) (case (mod i 8) ((0 1) 6) ((2 3 4) 7) (t 8)))
(defun at9-channels (l) (declare (type u32 l)) (case l (0 1) (1 2) (2 2) (3 6) (4 8) (t 4)))

(defun aac-rate-index (rate)
  (declare (type u32 rate))
  (case rate (96000 0) (88200 1) (64000 2) (48000 3) (44100 4) (32000 5) (24000 6) (22050 7) (16000 8) (12000 9)
    (11025 10) (8000 11) (t 12)))

(defun ad-open (d)
  "a media decoder of decoder D's type and configuration -> its handle, or a negative HOST-MEDIA- code, said once"
  (declare (type u32 d))
  (let* ((type (aref *ad-type* d)) (conf (aref *ad-conf* d)) (ch (aref *ad-ch* d)) (rate (aref *ad-rate* d)) (h -1))
    (declare (type (signed-byte 32) h))
    (guest-zero +ad-cfg+ 16)
    (cond ((= type +ad-at9+)
           (mem-write 32 +ad-cfg+ 2 :le)
           (mem-write 32 (+ +ad-cfg+ 4) conf :be)
           (setq h (host-media-open-config media-atrac9 +ad-cfg+ 12 (aref *ad-align* d) ch rate)))
          ((/= type +ad-aac+) (setq h (host-media-open media-mp3)))
          ((= conf 0) (setq h (host-media-open media-aac)))
          (t (mem-write 16 +ad-cfg+ conf :be)
             (setq h (host-media-open-config media-aac +ad-cfg+ 2 0 ch rate))))
    (when (and (< h 0) (= *ad-said* 0))
      (setq *ad-said* 1)
      (say 0 "audiodec: no decoder for type " (hex type 4) " (" (dec h) "): the media layer has none"))
    h))

(defun ad-loaded ()
  "a state was loaded: the media decoders are those of the run before it (MEDIA-CLOSE-ALL). Each decoder of the state
   has a new one, opened as it was; what the old one kept of the frames before (the overlap) is not in a state"
  (dotimes (d +ad-max+)
    (when (= (aref *ad-used* d) 1) (setf (aref *ad-media* d) (wrap 32 (ad-open d)))))
  nil)

(defun ad-create (ctrl type)
  (declare (type u32 ctrl type))
  (let ((info (if (= ctrl 0) 0 (mem-read 32 (+ ctrl #x24) :le))) (d +ad-max+))
    (declare (type u32 d))
    (dotimes (i +ad-max+) (when (and (= d +ad-max+) (= (aref *ad-used* i) 0)) (setq d i)))
    (cond ((= ctrl 0) +ad-err-ptr+)
          ((/= (mem-read 32 ctrl :le) #x28) +ad-err-size+)
          ((= info 0) +ad-err-ptr+)
          ((and (/= type +ad-at9+) (/= type +ad-aac+) (/= type +ad-mp3+)) +ad-err-type+)
          ((= d +ad-max+) +ad-err-handles+)
          (t
           (setf (aref *ad-type* d) type)
           (let ((h -1) (most-es 0) (most-pcm 0))
             (declare (type (signed-byte 32) h) (type u32 most-es most-pcm))
             (cond
               ((= type +ad-at9+)
                ;; SceAudiodecInfoAt9: size, configData (4), ch, bitRate, samplingRate, superFrameSize, frames
                (let* ((w (mem-read 32 (+ info 4) :be)) (bytes (+ (ldb (byte 11 5) w) 1)) (frames (ash 1 (ldb (byte 2 3) w)))
                       (sri (ldb (byte 4 20) w)) (samples (ash 1 (at9-frame-log2 sri))) (ch (at9-channels (ldb (byte 3 17) w)))
                       (rate (at9-rate sri)) (sf (* bytes frames)))
                  (setf (aref *ad-ch* d) ch (aref *ad-samples* d) samples (aref *ad-bytes* d) bytes (aref *ad-frames* d) frames
                        (aref *ad-conf* d) w (aref *ad-align* d) sf (aref *ad-rate* d) rate)
                  (setq h (ad-open d))
                  (when (>= h 0)
                    (mem-write 32 (+ info 8) ch :le)
                    (mem-write 32 (+ info 12) (floor (* sf 8 rate) (* samples frames)) :le)
                    (mem-write 32 (+ info 16) rate :le)
                    (mem-write 32 (+ info 20) sf :le)
                    (mem-write 32 (+ info 24) frames :le)
                    (setq most-es (min sf 1024) most-pcm (* samples ch 2)))))
               ((= type +ad-aac+)
                ;; SceAudiodecInfoAac: size, isAdts, ch, samplingRate, isSbr
                (let* ((adts (mem-read 32 (+ info 4) :le)) (ch (mem-read 32 (+ info 8) :le))
                       (rate (mem-read 32 (+ info 12) :le)) (idx (aac-rate-index rate)))
                  (setf (aref *ad-ch* d) ch (aref *ad-samples* d) 1024 (aref *ad-frames* d) 1 (aref *ad-bytes* d) 0
                        ;; the AudioSpecificConfig: AAC LC, the rate's index, the channels
                        (aref *ad-conf* d) (if (= adts 0) (logior (ash 2 11) (ash idx 7) (ash (logand ch 15) 3)) 0)
                        (aref *ad-align* d) 0 (aref *ad-rate* d) rate)
                  (setq h (ad-open d))
                  (setq most-es (+ 1536 (if (= adts 0) 0 #x100))
                        most-pcm (* ch 2048 (if (= (mem-read 32 (+ info 16) :le) 0) 1 2)))))
               (t
                ;; SceAudiodecInfoMp3: size, ch, version
                (setf (aref *ad-ch* d) (mem-read 32 (+ info 4) :le) (aref *ad-samples* d) 1152 (aref *ad-frames* d) 1
                      (aref *ad-bytes* d) 0 (aref *ad-conf* d) 0 (aref *ad-align* d) 0 (aref *ad-rate* d) 0)
                (setq h (ad-open d))
                (setq most-es 1441 most-pcm (* 1152 2 (max 1 (aref *ad-ch* d))))))
             (if (< h 0)
                 +ad-err-api+
                 (progn
                   (setf (aref *ad-used* d) 1 (aref *ad-media* d) (wrap 32 h) (aref *ad-index* d) 0)
                   (mem-write 32 (+ ctrl 4) (+ d 1) :le)
                   (mem-write 32 (+ ctrl #x10) most-es :le)
                   (mem-write 32 (+ ctrl #x1C) most-pcm :le)
                   0)))))))

(defvhle "sceAudiodecCreateDecoder" :ret :u32 :args ((ctrl :addr) (type :u32)) (ad-create ctrl type))
(defvhle "sceAudiodecCreateDecoderExternal" :ret :u32 :args ((ctrl :addr) (type :u32)) (ad-create ctrl type))
(defun ad-delete (ctrl)
  (declare (type u32 ctrl))
  (let ((d (ad-of ctrl)))
    (if (= d +ad-max+)
        +ad-err-handle+
        (progn (host-media-close (aref *ad-media* d)) (setf (aref *ad-used* d) 0) (mem-write 32 (+ ctrl 4) 0 :le) 0))))
(defvhle "sceAudiodecDeleteDecoder" :ret :u32 :args ((ctrl :addr)) (ad-delete ctrl))
(defvhle "sceAudiodecDeleteDecoderExternal" :ret :u32 :args ((ctrl :addr)) (ad-delete ctrl))
;; the decoder as new, before a seek: a new media decoder of the same configuration is not kept, so the
;; superframe starts again (the decoder's own state, a few frames of overlap, stays)
(defvhle "sceAudiodecClearContext" :ret :u32 :args ((ctrl :addr))
  (let ((d (ad-of ctrl))) (if (= d +ad-max+) +ad-err-handle+ (progn (setf (aref *ad-index* d) 0) 0))))

(defun ad-pcm (d out first count)
  "samples [FIRST, FIRST + COUNT) of decoder D's last decode, interleaved 16-bit, at OUT"
  (declare (type u32 d out first count))
  (let ((ch (aref *ad-ch* d)) (h (aref *ad-media* d)))
    (dotimes (i count)
      (dotimes (c ch)
        (mem-write 16 (+ out (* 2 (+ (* i ch) c))) (wrap 16 (host-media-sample h c (+ first i))) :le))))
  nil)

(declaim (type u32 *ad-took* *ad-gave*))
(defparameter *ad-took* 0)
(defparameter *ad-gave* 0)

(defun ad-frame (d es pcm most)
  "one frame from ES into PCM, the bytes it took and gave in *AD-TOOK* and *AD-GAVE* -> 1, or 0 when it
   can't be decoded"
  (declare (type u32 d es pcm most))
  (let* ((h (aref *ad-media* d)) (ch (aref *ad-ch* d)) (frame-pcm (* (aref *ad-samples* d) ch 2)))
    (if (and (= (aref *ad-type* d) +ad-at9+) (> (aref *ad-frames* d) 1))
        (let ((sf (* (aref *ad-bytes* d) (aref *ad-frames* d))) (ok 1))
          (declare (type u32 ok))
          (setq *ad-took* 0)
          (when (= (aref *ad-index* d) 0)
            (host-media-input h es sf)
            (let ((n (host-media-decode h sf)))
              (if (/= n (* (aref *ad-samples* d) (aref *ad-frames* d)))
                  (setq ok 0)
                  (progn (ad-pcm d (+ +ad-pcm+ (* d #x4000)) 0 (wrap 32 n)) (setq *ad-took* sf)))))
          (when (= ok 1)
            (guest-move pcm (+ +ad-pcm+ (* d #x4000) (* (aref *ad-index* d) frame-pcm)) frame-pcm)
            (setf (aref *ad-index* d) (mod (+ (aref *ad-index* d) 1) (aref *ad-frames* d)))
            (setq *ad-gave* frame-pcm))
          ok)
        (let* ((size (if (= (aref *ad-type* d) +ad-at9+) (aref *ad-bytes* d) most)))
          (host-media-input h es size)
          (let ((n (host-media-decode h size)))
            (if (<= n 0)
                0
                (progn (ad-pcm d pcm 0 (wrap 32 n))
                       (setq *ad-took* size *ad-gave* (* (wrap 32 n) (host-media-channels h) 2))
                       1)))))))

(defun ad-decode (ctrl frames)
  (declare (type u32 ctrl frames))
  (let ((d (ad-of ctrl)))
    (cond ((= ctrl 0) +ad-err-ptr+)
          ((= d +ad-max+) +ad-err-handle+)
          (t (let ((es (mem-read 32 (+ ctrl 8) :le)) (pcm (mem-read 32 (+ ctrl #x14) :le))
                   (most (mem-read 32 (+ ctrl #x10) :le)) (used 0) (given 0) (r 0))
               (declare (type u32 used given r))
               (dotimes (i frames)
                 (when (= r 0)
                   (if (= (ad-frame d (+ es used) (+ pcm given) most) 1)
                       (setq used (+ used *ad-took*) given (+ given *ad-gave*))
                       (setq r +ad-err-api+))))
               (mem-write 32 (+ ctrl #xC) used :le)
               (mem-write 32 (+ ctrl #x18) given :le)
               r)))))
(defvhle "sceAudiodecDecode" :ret :u32 :args ((ctrl :addr)) (ad-decode ctrl 1))
(defvhle "sceAudiodecDecodeNFrames" :ret :u32 :args ((ctrl :addr) (frames :u32)) (ad-decode ctrl frames))

;;; ---- SceCodecEngine: memory carved from blocks the caller allocated -------------------------------------

(define-ad-table *ce-base* *ce-size* *ce-used*)
(defvhle "sceCodecEngineOpenUnmapMemBlock" :ret :u32 :args ((base :u32) (size :u32))
  (let ((b 16))
    (declare (type u32 b))
    (dotimes (i 16) (when (and (= b 16) (= (aref *ce-size* i) 0)) (setq b i)))
    (if (or (= b 16) (= size 0))
        #x80000000
        (progn (setf (aref *ce-base* b) base (aref *ce-size* b) size (aref *ce-used* b) 0) (+ b 1)))))
(defvhle "sceCodecEngineAllocMemoryFromUnmapMemBlock" :ret :u32 :args ((id :u32) (size :u32) (align :u32))
  (if (or (< id 1) (> id 16) (= (aref *ce-size* (- id 1)) 0) (/= (logand align (- align 1)) 0))
      0
      (let* ((b (- id 1)) (al (max align 1)) (at (* al (ceiling (+ (aref *ce-base* b) (aref *ce-used* b)) al))))
        (if (> (+ at size) (+ (aref *ce-base* b) (aref *ce-size* b)))
            0
            (progn (setf (aref *ce-used* b) (wrap 32 (- (+ at size) (aref *ce-base* b)))) (wrap 32 at))))))
(defvhle "sceCodecEngineFreeMemoryFromUnmapMemBlock" :ret :u32 :args () 0)
(defvhle "sceCodecEngineCloseUnmapMemBlock" :ret :u32 :args ((id :u32))
  (if (or (< id 1) (> id 16)) #x80000000 (progn (setf (aref *ce-size* (- id 1)) 0) 0)))
