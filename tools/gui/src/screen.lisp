;;;; screen.lisp - the menu's picture as a whole: its size, its letters, its ground, and when it is drawn again.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The picture has the window's own dots, so that the words are sharp. The ground is the wave, and where a picture
;;;; with it takes longer than a frame of a 60 Hz screen, the plain ground with two waves; where that is too long too,
;;;; the picture is made smaller (3/4, 2/3 or 1/2 of the window each way) and the presenter scales it up. That is
;;;; measured, never told from the machine, and before the menu shows (present.lisp draws the pictures out of sight behind
;;;; the mark): what the menu comes in with stays. The configuration keeps it with the window's size and the program's
;;;; commit (ui.measured), so the next start takes it. It says the ground and the scale itself with ui.bg (wave, waves,
;;;; gradient, flat) and ui.rscale (100, 75, 50), as the C menu's does.
(in-package :gui.xmb)

(defconstant ground-auto 0)
(defconstant ground-wave 1)
(defconstant ground-waves 2)
(defconstant ground-gradient 3)
(defconstant ground-flat 4)
(defconstant room-dots (if (eq (build-value :input-host :none) :lv2_pad) 921600 2304000)
  "the largest picture: 1920 by 1200, or on the PS3, whose menu has 16 MiB for all, 1280 by 720")
(defconstant frame-usec 16667 "a frame of a 60 Hz screen")

(declaim (type u32 *ground* *asked-ground* *asked-scale* *scale* *picture* *ends* *settled* *win-w* *win-h*))
(defparameter *ground* 0)               ; the ground in use: GROUND-AUTO until it is chosen
(defparameter *asked-ground* 0)         ; ui.bg, GROUND-AUTO: measured
(defparameter *asked-scale* 0)          ; ui.rscale, 0: measured
(defparameter *scale* 100)              ; the picture's share of the window each way, in 100ths
(defparameter *picture* 0)              ; its dots, and the wave's table
(defparameter *ends* 0)
(defparameter *settled* 0)              ; 1: the ground and the scale stay
(defparameter *win-w* 0)                ; the window that the places are for
(defparameter *win-h* 0)

;;; ---- the letters' files ------------------------------------------------------------------

(defun open-font (face path n)
  "the font file PATH, N bytes long, for FACE -> 1, or 0 when it is not there or no font for us"
  (declare (type u32 face path n))
  (let ((h (host-file-open path n)) (ok 0))
    (declare (type s32 h) (type u32 ok))
    (when (>= h 0)
      (let ((size (host-file-size (wrap 32 h))))
        (declare (type s64 size))
        (when (and (> size 0) (< size #x1000000))
          (let ((ea (stage-alloc (wrap 32 size))) (name (stage-alloc (+ n 1))))
            (declare (type u32 ea name))
            ;; what is wrong with one of its glyphs is said with the file's name
            (when (/= name 0)
              (copy-text name path n)
              (if (= face face-bold) (ttf-named *bold* name n) (ttf-named *regular* name n)))
            (when (and (/= ea 0) (= size (host-file-read (wrap 32 h) 0 ea (wrap 32 size)))
                       (= 0 (open-face face ea (wrap 32 size))))
              (setq ok 1)))))
      (host-file-close (wrap 32 h)))
    ok))

(defun open-fonts (ui)
  "the regular and the bold face: what the configuration names (ui.font, ui.font.bold), else the first of the usual
   places that has one"
  (declare (type xmb ui))
  (let ((at (slot-address ui 3)) (found 0) (n 0))
    (declare (type u32 at found n))
    (macrolet ((face (face key &rest paths)
                 `(let ((named 0))
                    (declare (type u32 named))
                    (label-at ui 3 ,key)
                    (setq found 0 named (config-get ui at))
                    (when (/= named 0) (setq found (open-font ,face named (cstr-len named slot-size))))
                    (when (= found 1) (setq named 0))
                    ,@(loop for p in paths
                            collect `(when (= found 0)
                                       (setq n (put-literal at ,p))
                                       (setq found (open-font ,face at n))))
                    (when (/= named 0)
                      (say-on 0 "xmb: " ,key " names " (text named (cstr-len named slot-size))
                              ", which is not there or no TrueType file below 16 MiB: ")
                      (if (= found 1)
                          (say 0 (text at n) " is taken")
                          (say 0 ,(if (eq face 'face-bold) "the regular face is taken" "none is taken")))))))
      (if (eq (build-value :input-host :none) :lv2_pad)
          (progn (face face-regular "ui.font" "/dev_flash/data/font/SCE-PS3-RD-R-LATIN.TTF"
                       "/dev_flash/data/font/SCE-PS3-VR-R-LATIN.TTF")
                 (face face-bold "ui.font.bold" "/dev_flash/data/font/SCE-PS3-RD-B-LATIN.TTF"))
          (progn (face face-regular "ui.font" "/usr/share/fonts/noto/NotoSans-Regular.ttf"
                       "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf"
                       "/usr/share/fonts/google-noto/NotoSans-Regular.ttf" "/usr/share/fonts/TTF/DejaVuSans.ttf"
                       "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf" "/usr/share/fonts/dejavu/DejaVuSans.ttf"
                       "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf"
                       "/usr/local/share/fonts/dejavu/DejaVuSans.ttf"
                       "/usr/local/share/fonts/noto/NotoSans-Regular.ttf"
                       "/usr/share/fonts/liberation/LiberationSans-Regular.ttf"
                       "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf"
                       "/System/Library/Fonts/Supplemental/Arial.ttf" "/system/fonts/Roboto-Regular.ttf"
                       "/system/fonts/NotoSans-Regular.ttf" "/system/fonts/DroidSans.ttf"
                       "C:/Windows/Fonts/segoeui.ttf")
                 (face face-bold "ui.font.bold" "/usr/share/fonts/noto/NotoSans-Bold.ttf"
                       "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"
                       "/usr/share/fonts/google-noto/NotoSans-Bold.ttf"
                       "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf" "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
                       "/usr/share/fonts/dejavu/DejaVuSans-Bold.ttf"
                       "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans-Bold.ttf"
                       "/usr/local/share/fonts/dejavu/DejaVuSans-Bold.ttf"
                       "/usr/local/share/fonts/noto/NotoSans-Bold.ttf"
                       "/usr/share/fonts/liberation/LiberationSans-Bold.ttf"
                       "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf"
                       "/System/Library/Fonts/Supplemental/Arial Bold.ttf" "/system/fonts/Roboto-Bold.ttf"
                       "/system/fonts/NotoSans-Bold.ttf" "/system/fonts/DroidSans-Bold.ttf"
                       "C:/Windows/Fonts/segoeuib.ttf"))))
    (unless (logbitp face-regular *faces*)
      (say 0 "xmb: no font of this machine could be read (ui.font names one): the letters are those of 5 by 8 dots")))
  nil)

;;; ---- the picture -------------------------------------------------------------------------

(defun screen-open (ui fonts)
  "the rooms, the letters and what the configuration says of the look -> 1, or 0 with no memory for them. FONTS 0: the
   letters of 5 by 8 dots, whatever the machine has"
  (declare (type xmb ui) (type u32 fonts))
  (let ((glyphs (stage-alloc glyph-room)))
    (declare (type u32 glyphs))
    (setq *picture* (stage-alloc (* 4 room-dots)) *ends* (stage-alloc (* 2 (+ room-dots (* 2 widest))))
          *line* (stage-alloc slot-size) *faces* 0 *ground* ground-auto *asked-scale* 0 *scale* 100
          *settled* 0 *win-w* 0 *win-h* 0 *starting* 0)
    (when (or (= glyphs 0) (= *picture* 0) (= *ends* 0) (= *line* 0)) (return-from screen-open 0))
    (letters-room glyphs))
  (when (= fonts 1) (open-fonts ui))
  (macrolet ((setting (key &rest cases)
               `(progn (label-at ui 3 ,key)
                       (let ((v (config-get ui (slot-address ui 3))))
                         (declare (type u32 v))
                         (when (/= v 0)
                           (let ((n (cstr-len v slot-size)))
                             (declare (type u32 n))
                             (cond ,@(loop for (word form) in cases
                                           collect `((and (= n ,(length word)) (bytes= v ,word)) ,form))
                                   (t (say 0 "xmb: " ,key " is " (text v n)
                                           ", which is none of its values: measured")))))))))
    (setting "ui.bg" ("wave" (setq *ground* ground-wave)) ("waves" (setq *ground* ground-waves))
             ("gradient" (setq *ground* ground-gradient)) ("flat" (setq *ground* ground-flat)) ("auto" nil))
    (setting "ui.rscale" ("100" (setq *asked-scale* 100)) ("75" (setq *asked-scale* 75)) ("50" (setq *asked-scale* 50))
             ("auto" nil)))
  (setq *asked-ground* *ground*)
  (when (/= *asked-scale* 0) (setq *scale* *asked-scale*))
  (when (and (/= *asked-scale* 0) (/= *ground* ground-auto)) (setq *settled* 1))
  1)

(defun screen-size (w h)
  "the picture for a window of W by H dots: the places are found again when it is another one"
  (declare (type u32 w h))
  (when (or (/= w *win-w*) (/= h *win-h*))
    (setq *win-w* w *win-h* h)
    (let ((k *scale*))
      (declare (type u32 k))
      ;; a window larger than the room gets a smaller picture
      (loop while (or (> (floor (* w k) 100) 2048) (> (floor (* w k h k) 10000) room-dots)) do (setq k (- k 1)))
      (canvas-open *picture* (max 1 (floor (* w k) 100)) (max 1 (floor (* h k) 100)))
      (when (/= k *scale*)
        (say 0 "xmb: the window of " (udec w) "x" (udec h) " gets a picture of " (udec *cv-w*) "x" (udec *cv-h*) ", "
             (udec k) "% of it each way and not " (udec *scale*) "%: a picture has at most " (udec room-dots)
             " dots and 2048 columns"))
      (ground-room *ends*)
      (lay-out)))
  nil)

(defun screen-draw (ui seconds)
  "the picture at the time SECONDS"
  (declare (type xmb ui) (type double-float seconds))
  (look-step ui seconds)
  (let ((g (if (= *ground* ground-auto) ground-wave *ground*)) (light (aref *move* move-light)))
    (declare (type u32 g) (type double-float light))
    (cond ((= g ground-waves) (waves seconds light))
          ((= g ground-flat) (part part-ground (fill-box 0 0 *cv-w* *cv-h* (dim (flat-colour 0) light) 255)))
          (t (when (= g ground-wave) (part part-waves (wave-spans (* seconds 0.6d0))))
             (part part-ground (ground 0 (if (= g ground-wave) 1 0) light))))
    (when (/= *starting* 0)
      (draw-mark (* (if (= *starting* 2) 1d0 light) (- 1d0 (out-circle (aref *move* move-in)))))))
  (draw-look ui)
  nil)

(defun screen-mark (light)
  "the picture before the menu: the mark at LIGHT on black"
  (declare (type double-float light))
  (fill-box 0 0 *cv-w* *cv-h* #xFF000000 255)
  (draw-mark light)
  nil)

(defun screen-alive ()
  "1 when the ground moves by itself"
  (if (or (= *ground* ground-gradient) (= *ground* ground-flat)) 0 1))

(defun screen-choice (usec)
  "a picture takes USEC microseconds as the ground and the scale are now: what it says of them -> 1 when they stay, 0
   when a picture has to be timed again with what is next"
  (declare (type u32 usec))
  (let ((slow (if (> usec frame-usec) 1 0)))
    (declare (type u32 slow))
    (cond ((and (= *ground* ground-auto) (= slow 0)) (setq *ground* ground-wave *settled* 1))
          ((= *ground* ground-auto) (setq *ground* ground-waves))
          ((or (= slow 0) (/= *asked-scale* 0) (<= *scale* 50)) (setq *settled* 1))
          ;; the time goes with the dots
          (t (setq *scale* (cond ((and (> *scale* 75) (<= (* usec 9) (* 16 frame-usec))) 75)
                                 ((and (> *scale* 66) (<= (* usec *scale* *scale*) (* 22500 frame-usec))) 66)
                                 (t 50))
                   *win-w* 0)))
    ;; both were asked for: nothing is left to find
    (when (and (/= *asked-scale* 0) (/= *asked-ground* ground-auto)) (setq *settled* 1)))
  *settled*)

(defmacro ground-word (g &rest forms)
  "the form of FORMS for the ground G, each made from its word"
  `(cond ,@(loop for (n word) in '((ground-wave "wave") (ground-waves "waves") (ground-gradient "gradient")
                                   (ground-flat "flat"))
                 collect `((= ,g ,n) ,@(subst word :word forms)))
         (t ,@(subst "auto" :word forms))))

(defun choice-line (w h commit n)
  "the line up to the choice: the window, the program and what the configuration asks for"
  (declare (type u32 w h commit n))
  (line-of (:number w) "x" (:number h) " ")
  (add-bytes commit n 0)
  (add-code 32)
  (ground-word *asked-ground* (setq *line-n* (+ *line-n* (put-literal (+ *line* *line-n*) :word))))
  (add-code 32) (add-number *asked-scale*) (add-code 32)
  nil)

(defun choice-take (ui w h commit n)
  "what an earlier start measured for a window of W by H with the program COMMIT (N bytes) -> 1, or 0: nothing"
  (declare (type xmb ui) (type u32 w h commit n))
  (when (or (= n 0) (= *settled* 1)) (return-from choice-take 0))
  (label-at ui 3 "ui.measured")
  (let ((v (config-get ui (slot-address ui 3))) (g 0) (k 0))
    (declare (type u32 v g k))
    (when (= v 0) (return-from choice-take 0))
    (choice-line w h commit n)
    (let ((size (cstr-len v slot-size)) (at *line-n*))
      (declare (type u32 size at))
      (when (<= size at) (return-from choice-take 0))
      (dotimes (i at) (when (/= (mem-read 8 (+ v i)) (mem-read 8 (+ *line* i))) (return-from choice-take 0)))
      (macrolet ((is (word form)
                   `(when (and (= (- size at) ,(length word)) (bytes= (+ v at) ,word)) ,form)))
        (macrolet ((each ()
                     `(progn ,@(loop for (word n) in '(("wave" 1) ("waves" 2) ("gradient" 3) ("flat" 4))
                                     append (loop for s in '(100 75 66 50)
                                                  collect `(is ,(format nil "~a ~d" word s) (setq g ,n k ,s)))))))
          (each))))
    (when (= k 0) (return-from choice-take 0))
    (setq *ground* g *scale* k *settled* 1 *win-w* 0)
    1))

(defun choice-keep (ui w h commit n)
  "the choice for the next start -> 1, or 0 when it could not be written"
  (declare (type xmb ui) (type u32 w h commit n))
  (choice-line w h commit n)
  (ground-word *ground* (setq *line-n* (+ *line-n* (put-literal (+ *line* *line-n*) :word))))
  (add-code 32) (add-number *scale*)
  (mem-write 8 (+ *line* *line-n*) 0)
  (label-at ui 3 "ui.measured")
  (if (and (= 1 (config-put ui (slot-address ui 3) *line*)) (= 1 (config-save ui))) 1 0))
