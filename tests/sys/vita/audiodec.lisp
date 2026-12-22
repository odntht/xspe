;; audiodec.lisp - SceAudiodec's decoders over a state load (src/sys/vita/hle/audiodec.lisp): each decoder of the state is
;; opened again with what it was made with. AD-OPEN stages the codec's extradata at +AD-CFG+ in guest memory and gives the
;; media layer it, the block size, the channels and the rate of the decoder's tables: both are compared, made and loaded,
;; so the test says the same whatever codecs the build has (a type the media layer lacks is not made: its tables are set)
(in-package :sys.vita)

(defconstant +ctrl+ #x81100000)
(setq *ad-said* 1)                      ; a codec the build lacks is not said
(defun ad-cfg-bytes () (loop for i below 16 collect (mem-read 8 (+ +ad-cfg+ i))))
(defun ad-given (d) (list (ad-cfg-bytes) (aref *ad-align* d) (aref *ad-ch* d) (aref *ad-rate* d)))
(defun ad-wipe () (dotimes (i 16) (mem-write 8 (+ +ad-cfg+ i) #xEE)))

(defun ad-make (d what type &rest info)
  "decoder D made from the info words INFO -> what the media layer was given"
  (let ((ctrl (+ +ctrl+ (* d #x100))) (at (+ +ctrl+ (* d #x100) #x40)))
    (dotimes (k #x28) (mem-write 8 (+ ctrl k) 0))
    (mem-write 32 ctrl #x28 :le)
    (mem-write 32 (+ ctrl #x24) at :le)
    (loop for w in info for k from 4 by 4 do (mem-write 32 (+ at k) w :le))
    (ad-wipe)
    (ad-create ctrl type)
    (setf (aref *ad-used* d) 1)         ; made, whether this build has the codec or not
    (let ((given (ad-given d)))
      (format t "~A: ~S~%" what given)
      given)))

;; ATRAC9 (its configuration word is big-endian in memory), MP3, AAC raw and ADTS
(defparameter *ad-made*
  (list (ad-make 0 "ATRAC9" +ad-at9+ #x000374FE) (ad-make 1 "MP3" +ad-mp3+ 2 3)
        (ad-make 2 "AAC" +ad-aac+ 0 2 44100 0) (ad-make 3 "AAC in ADTS" +ad-aac+ 1 1 48000 0)))
(defparameter *ad-mp3* (aref *ad-media* 1))
(ad-delete (+ +ctrl+ #x100))

(defparameter *ad-again*
  (loop for d below 4 collect (progn (ad-wipe) (ad-open d) (ad-given d))))
(format t "each opened again as it was made: ~A~%" (equal *ad-again* *ad-made*))

;; a load: the handles in the state are the other run's; a deleted decoder stays deleted
(dotimes (d 4) (setf (aref *ad-media* d) 12345))
(media-close-all)
(ad-loaded)
(format t "after a load the old handles are gone: ~A, the deleted decoder's is not asked for: ~A~%"
        (loop for d in '(0 2 3) never (= (aref *ad-media* d) 12345)) (= (aref *ad-media* 1) 12345))
