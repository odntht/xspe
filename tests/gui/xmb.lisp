;;;; Same paths in the reference store and in the lowered test's private directory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :gui.xmb)
(defparameter *first-ui* (make-xmb))
(defparameter *next-ui* (make-xmb))

(defun show-text (p)
  (declare (type u32 p))
  (when (/= p 0)
    (dotimes (i (cstr-len p slot-size)) (host-write-char (mem-read 8 (+ p i)))))
  (host-newline))

(defun row-now (ui)
  "the chosen row of what is open, from 1"
  (declare (type xmb ui))
  (if (= 0 (ui-panel ui)) (aref (ui-cursor ui) (+ 1 (cat-now ui))) (ui-row ui)))

(defun step-state (ui)
  (declare (type xmb ui))
  (host-write-udec (ui-category ui)) (host-write-char 32)
  (host-write-udec (ui-panel ui)) (host-write-char 32)
  (host-write-udec (row-now ui)) (host-write-char 32)
  (show-text (aref (if (= 0 (ui-panel ui)) (tb-title *items*) (tb-title *rows*)) (- (row-now ui) 1))))

(defun keys (ui key n) (declare (type xmb ui) (type u32 key n)) (dotimes (i n) (xmb-event ui key)))

(defun tap-row (ui row)
  "a press on the middle of this row, once nothing moves"
  (declare (type xmb ui) (type u32 row))
  (look-step ui 0d0)
  (look-step ui 100d0)
  (tap ui 500 (truncate (/ (* 1000d0 (item-y (- (float row 1d0) (float (row-now ui) 1d0)) (if (= 0 (ui-panel ui)) 0 1)))
                           (float *cv-h* 1d0)))))

(defun finger (ui x0 y0 x1 y1)
  "a finger comes down at the first place, goes to the second in five steps and leaves, places in dots of 1280 by 720"
  (declare (type xmb ui) (type s32 x0 y0 x1 y1))
  (dotimes (i 6)
    (xmb-pointer ui 1 (truncate (* 1000 (+ x0 (truncate (* (- x1 x0) i) 5))) 1280)
                 (truncate (* 1000 (+ y0 (truncate (* (- y1 y0) i) 5))) 720)))
  (xmb-pointer ui 0 0 0)
  (step-state ui))

(defun fingers (ui)
  "what a finger does to the bar, a column and an open list: a press counts when it leaves where it came, a drag moves"
  (declare (type xmb ui))
  (let ((down (truncate *down*)) (across (truncate *across*)))
    (declare (type s32 down across))
    (setf (ui-category ui) *bar-n* (ui-panel ui) 0)
    (lists-make ui)
    (look-step ui 400d0) (look-step ui 500d0)
    (host-write-string "fingers") (host-newline)
    (finger ui 600 600 600 (- 600 (* 3 down)))          ; three items up
    (finger ui 600 300 600 (+ 300 (* 2 down)))          ; two back
    (finger ui 600 500 (+ 600 (* 2 across)) 505)        ; the bar, two places to the right
    (finger ui 600 500 (- 600 across) 505)              ; and one to the left
    (setf (ui-category ui) *bar-n*)
    (xmb-event ui key-end) (xmb-event ui key-up) (xmb-event ui key-enter)
    (step-state ui)
    (finger ui 600 600 600 (- 600 (* 4 down)))          ; an open list
    (finger ui 600 300 700 303)                         ; along it: nothing, and no press either
    (finger ui 600 300 603 304)                         ; a press that shakes is a press
    (xmb-event ui key-esc) (xmb-event ui key-esc)
    (setf (ui-panel ui) 0)
    ;; a finger that stands still opens nothing until it leaves
    (xmb-event ui key-home)
    (look-step ui 600d0) (look-step ui 700d0)
    (xmb-pointer ui 1 500 420) (step-state ui)
    (host-write-udec (ui-ed-act ui)) (host-newline)
    (xmb-pointer ui 1 500 420)
    (xmb-pointer ui 0 0 0)
    (host-write-udec (ui-ed-act ui)) (host-newline)))

(defun make-fixture (p n)
  (declare (type u32 p n))
  (let ((h (host-file-create p n)))
    (when (>= h 0) (host-file-close (wrap 32 h)))))

(define-entry main "main" ()
  (let ((p #x1000) (root #x2000) (conf #x3000) (key #x4000) (value #x5000))
    (declare (type u32 p root conf key value))
    (host-file-mkdir root (put-literal root "gui-fixture"))
    (host-file-mkdir p (put-literal p "gui-fixture/Library"))
    (host-file-mkdir p (put-literal p "gui-fixture/Library/Disc"))
    (make-fixture p (put-literal p "gui-fixture/Library/Disc/file"))
    (make-fixture p (put-literal p "gui-fixture/AAA.txt"))
    (put-literal conf "gui-fixture/xspe.conf")
    ;; Start with the older single-folder key and a CRLF line ending.
    (let ((h (host-file-create conf 21)))
      (when (>= h 0)
        (put-literal p "games=old")
        (mem-write 8 (+ p 9) 13) (mem-write 8 (+ p 10) 10)
        (host-file-write (wrap 32 h) 0 p 11)
        (host-file-close (wrap 32 h))))
    (xmb-init *first-ui* root 11 conf 21)
    (mem-write 8 (+ key (put-literal key "ui.order")) 0)
    (mem-write 8 (+ value (put-literal value "settings=first")) 0)
    (config-put *first-ui* key value)
    ;; the bar stops at its ends
    (keys *first-ui* key-right 20)
    (step-state *first-ui*)
    (keys *first-ui* key-left 20)
    ;; the folder of the older key is in the list, and there is a row to add one
    (xmb-event *first-ui* key-end) (xmb-event *first-ui* key-enter)
    (step-state *first-ui*)
    (xmb-event *first-ui* key-down) (xmb-event *first-ui* key-enter)
    (show-text (slot-address *first-ui* 2))
    (keys *first-ui* key-down 2)
    (step-state *first-ui*)
    (xmb-event *first-ui* key-enter)
    (keys *first-ui* key-down 2) (xmb-event *first-ui* key-enter)
    (show-text (slot-address *first-ui* 2))
    (xmb-event *first-ui* key-down) (xmb-event *first-ui* key-enter)
    (xmb-event *first-ui* key-enter)
    (step-state *first-ui*)
    (screen-open *first-ui* 0)
    (screen-size 1280 720)
    ;; by presses: Add a folder, and the folder that the browser begins with once more
    (tap-row *first-ui* 3) (tap-row *first-ui* 1)
    (host-write-string "duplicate ") (host-write-udec (ui-status *first-ui*)) (host-newline)
    ;; back by a press beside the list, twice; then a press on the sign two places to the right
    (tap *first-ui* 50 500) (tap *first-ui* 50 500)
    (step-state *first-ui*)
    (look-step *first-ui* 200d0)
    (look-step *first-ui* 300d0)
    (tap *first-ui* (truncate (/ (* 1000d0 (+ *bar-x* (* *across* 2d0)))
                                 1280d0))
         (truncate (/ (* 1000d0 *bar-y*) 720d0)))
    (step-state *first-ui*)
    (fingers *first-ui*)
    (xmb-init *next-ui* root 11 conf 21)
    (show-text (config-get *next-ui* key))
    (host-write-udec (ui-folders *next-ui*)) (host-write-char 32)
    (show-text (folder-at *next-ui* 1))
    (show-text (folder-at *next-ui* 2))
    (host-win-inject win-ev-resize (logior 800 (ash 480 16)) 1)
    (host-write-udec (xmb-frame *next-ui*)) (host-write-char 32)
    (host-write-udec (ldb (byte 16 0) (host-win-get 0 win-pixels))) (host-newline)
    (host-win-inject win-ev-close 0 2)
    (host-write-udec (xmb-frame *next-ui*)) (host-newline))
  0)

#-ctil (main)
