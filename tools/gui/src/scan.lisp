;;;; scan.lisp - the games in the user's folders: every file with a game's ending, two folders deep, as in the C menu.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A game is a record in one store of bytes: its format, the number of its folder (from 1), its path's length in 16 bits, the
;;;; path, a zero, the name that the lists show, a zero. *GAME-AT* has where each one is, from 1 on, in the order that is shown.
(in-package :gui.xmb)

(defconstant max-games 4000 "the C menu's number too")
(defconstant games-room #x100000 "the bytes for their records")
(declaim (type (simple-array u32 (4001)) *game-at* *game-more*) (type u32 *games-at* *games-used*))
(defparameter *game-at* (make-array 4001 :element-type 'u32 :initial-element 0))
(defparameter *game-more* (make-array 4001 :element-type 'u32 :initial-element 0)) ; for the sort
(defparameter *games-at* 0)
(defparameter *games-used* 0)

(defun game-format (g) (declare (type u32 g)) (mem-read 8 (aref *game-at* g)))
(defun game-folder (g) (declare (type u32 g)) (mem-read 8 (+ 1 (aref *game-at* g))))
(defun game-path-length (g) (declare (type u32 g)) (mem-read 16 (+ 2 (aref *game-at* g)) :le))
(defun game-path (g) (declare (type u32 g)) (+ 4 (aref *game-at* g)))
(defun game-shown (g) (declare (type u32 g)) (+ (aref *game-at* g) 5 (game-path-length g)))
(defun game-file (g)
  "a game's file by its name alone"
  (declare (type u32 g))
  (+ (game-path g) (last-name (game-path g) (game-path-length g))))
(defmacro game-mask (ui g) `(aref (ui-formats ,ui) (+ 1 (game-format ,g))))

(defun format-of (ui p n)
  "the format that the N-byte name at P ends in, from 0, or FORMAT-COUNT: it is no game"
  (declare (type xmb ui) (type u32 p n))
  (let ((dot (ending p n)))
    (declare (type u32 dot))
    (when (= dot n) (return-from format-of format-count))
    (dotimes (j format-count format-count)
      (let ((e (slot-address ui (+ 672 j))))
        (declare (type u32 e))
        (when (and (= (- n dot 1) (cstr-len e slot-size)) (bytes-equal-ci e (+ p dot 1) (- n dot 1))) (return j))))))

;;; the folders still to look into are in the browser's store of names, as it is not open meanwhile: where each one is times four,
;;; and how deep it is
(define-numbers short-of-nothing short-of-games short-of-room short-of-folders)
(declaim (type u32 *short-of* *to-look* *to-look-used*))
(defparameter *short-of* 0 "what was not enough for all that is there")
(defparameter *to-look* 0)
(defparameter *to-look-used* 0)

(defun looked-into (ui path n f)
  "1 when the N-byte folder PATH was looked into for a folder of games before the F-th one: it is that one, or one or two below it"
  (declare (type xmb ui) (type u32 path n f))
  (loop for i from 1 below f do
    (let* ((other (folder-at ui i)) (k (if (= other 0) 0 (cstr-len other slot-size))) (deep 0))
      (declare (type u32 other k deep))
      (loop while (and (> k 1) (separator (mem-read 8 (+ other (- k 1))))) do (setq k (- k 1)))
      (when (and (> k 0) (<= k n) (dotimes (c k t) (when (/= (mem-read 8 (+ path c)) (mem-read 8 (+ other c))) (return nil)))
                 (or (= k n) (separator (mem-read 8 (+ path k))) (separator (mem-read 8 (+ other (- k 1))))))
        (loop for c from k below n do (when (and (separator (mem-read 8 (+ path c))) (< (+ c 1) n)) (setq deep (+ deep 1))))
        (when (<= deep 2) (return-from looked-into 1)))))
  0)

(defun look-later (ui path n depth f)
  "the N-byte folder PATH for the folder of games F"
  (declare (type xmb ui) (type u32 path n depth f))
  (loop while (and (> n 1) (separator (mem-read 8 (+ path (- n 1))))) do (setq n (- n 1)))
  (when (or (= n 0) (= 1 (looked-into ui path n f))) (return-from look-later nil))
  (when (or (>= *to-look* max-names) (>= (+ *to-look-used* n 1) names-room))
    (setq *short-of* short-of-folders)
    (return-from look-later nil))
  (copy-text (+ *names-at* *to-look-used*) path n)
  (setf (aref *entry-at* *to-look*) (+ (* 4 *to-look-used*) depth))
  (setq *to-look* (+ *to-look* 1) *to-look-used* (+ *to-look-used* n 1))
  nil)

(defmacro ends-in (p n dot word)
  "whether the N-byte name at P, whose last point is at DOT, has the ending WORD, in small letters or capitals"
  `(and (= (- ,n ,dot) ,(+ 1 (length word)))
        ,@(loop for c across word for i from 1 collect `(= ,(char-code c) (logior 32 (mem-read 8 (+ ,p ,dot ,i)))))))

(defun game-add (ui path n at format f)
  "the game in the N-byte file PATH, whose name begins at AT, of the folder of games F -> 1, or 0: no more of them"
  (declare (type xmb ui) (type u32 path n at format f))
  (let* ((dot (ending path n)) (r (+ *games-at* *games-used*)) (shown (+ r 5 n)) (k (- dot at)))
    (declare (type u32 dot r shown k))
    ;; a track of a disc whose .cue is beside it: the .cue is the game
    (when (ends-in path n dot "bin")
      (let ((cue (slot-address ui 9)))
        (declare (type u32 cue))
        (copy-text cue path dot)
        (mem-write 8 (+ cue dot (put-literal (+ cue dot) ".cue")) 0)
        (when (>= (host-file-time cue (+ dot 4)) 0) (return-from game-add 1))))
    (when (= max-games (ui-games ui)) (setq *short-of* short-of-games) (return-from game-add 0))
    (when (> (+ *games-used* n k 6) games-room) (setq *short-of* short-of-room) (return-from game-add 0))
    (mem-write 8 r format) (mem-write 8 (+ r 1) f) (mem-write 16 (+ r 2) n :le)
    (copy-text (+ r 4) path n)
    ;; the name without its ending, and a blank for each underscore
    (dotimes (c k) (let ((b (mem-read 8 (+ path at c)))) (declare (type u32 b)) (mem-write 8 (+ shown c) (if (= b 95) 32 b))))
    (mem-write 8 (+ shown k) 0)
    (setq *games-used* (+ *games-used* n k 6))
    (incf (ui-games ui))
    (setf (aref *game-at* (ui-games ui)) r (ui-machines ui) (logior (aref (ui-formats ui) (+ 1 format)) (ui-machines ui)))
    1))

(defun look-into (ui i f)
  "the I-th folder that was to be looked into, for the folder of games F -> 1, or 0: the search is over"
  (declare (type xmb ui) (type u32 i f))
  (let* ((path (+ *names-at* (ash (aref *entry-at* i) -2))) (depth (logand 3 (aref *entry-at* i))) (n (cstr-len path slot-size))
         (at (if (separator (mem-read 8 (+ path (- n 1)))) n (+ n 1))) (whole (slot-address ui 24))) ; (FOLDER-AT has slot 3)
    (declare (type u32 path depth n at whole))
    (when (>= (+ at 2) slot-size) (return-from look-into 1))
    (copy-text whole path n)
    (when (> at n) (mem-write 8 (+ whole n) 47))
    (dotimes (k #x100000 1)
      (let* ((p (+ whole at)) (r (host-file-dirent path n k p (- slot-size at 1))) (len (ldb (byte 16 0) r)))
        (declare (type u32 p len) (type (signed-byte 32) r))
        (when (< r 0)
          ;; one of the user's folders of games is said by its name; one below it that is not theirs to read (a drive has some) has
          ;; no games for them
          (when (and (/= r host-file-enoent) (= depth 0))
            (line-parts "This folder of games can't be read: " (:text path))
            (say-status ui))
          (return 1))
        ;; (a name that is cut off is not taken for another one)
        (when (and (< (+ at len 1) slot-size) (= 1 (child-name p len)) (/= 46 (mem-read 8 p)))
          (mem-write 8 (+ p len) 0)
          (if (logbitp 16 r)
              (when (< depth 2) (look-later ui whole (+ at len) (+ depth 1) f))
              (let ((format (format-of ui p len)))
                (declare (type u32 format))
                (when (and (< format format-count) (= 0 (game-add ui whole (+ at len) at format f))) (return 0)))))))))

(defun name-before (a b)
  "1 when the name at A comes before the one at B, capitals as small letters"
  (declare (type u32 a b))
  (dotimes (i slot-size 0)
    (let ((x (mem-read 8 (+ a i))) (y (mem-read 8 (+ b i))))
      (declare (type u32 x y))
      (when (and (>= x 65) (<= x 90)) (setq x (+ x 32)))
      (when (and (>= y 65) (<= y 90)) (setq y (+ y 32)))
      (cond ((< x y) (return 1)) ((or (> x y) (= x 0)) (return 0))))))

(define-sort sort-games *game-at* *game-more*
  (a b) (= 1 (name-before (+ a 5 (mem-read 16 (+ a 2) :le)) (+ b 5 (mem-read 16 (+ b 2) :le)))))

(defun scan-games (ui)
  "the games of each folder of the list, in the folders' order, and in one by their names"
  (declare (type xmb ui))
  (setf (ui-games ui) 0 (ui-machines ui) 0)
  (setq *short-of* short-of-nothing *games-used* 0)
  (when (= 0 (ui-folders ui)) (return-from scan-games 0))
  (when (= 0 *names-at*) (setq *names-at* (stage-alloc names-room)))
  (when (= 0 *games-at*) (setq *games-at* (stage-alloc games-room)))
  (when (or (= 0 *names-at*) (= 0 *games-at*)) (setf (ui-status ui) 17) (return-from scan-games 0))
  (dotimes (f (ui-folders ui))
    (let ((from (+ 1 (ui-games ui))) (path (folder-at ui (+ f 1))) (i 0) (more 1))
      (declare (type u32 from path i more))
      (setq *to-look* 0 *to-look-used* 0)
      (when (/= path 0) (look-later ui path (cstr-len path slot-size) 0 (+ f 1)))
      (loop while (and (= more 1) (< i *to-look*)) do
        (setq more (look-into ui i (+ f 1)) i (+ i 1)))
      (sort-games from (+ 1 (ui-games ui)))
      (when (= more 0) (return nil))))
  (when (/= *short-of* short-of-nothing)
    (line-parts (cond ((= *short-of* short-of-folders) (line-more "Not every folder was looked into: this menu looks into ") (add-number *to-look*))
                      (t (line-more "Not every game is listed: this menu has room for ") (add-number (ui-games ui))))
                (if (= *short-of* short-of-room) (line-more " with paths as long as these") nil))
    (say-status ui)
    (line-parts "== " (:text (slot-address ui 30)))
    (log-add *line* *line-n*))
  (ui-games ui))
