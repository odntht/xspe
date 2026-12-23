;;;; making.lisp - an emulator is made: xspe's builder runs beside the menu, and what it says is in Making and Messages.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The builder is still the C menu's (tools/gui/build.c), as the program xmbtools or xmb. All that the menu knows of it is
;;;; here: where it is (BUILDER-FIND), its command line (MAKE-START), and how its lines are read (MAKE-LINE): "[3/120] ..." is
;;;; a step, and its exit status says whether the emulator is there. A builder in Lisp would take the place of those three.
;;;; It writes into <sources>/build-kit/<machine>.<mode>, where the C menu has its emulators too.
(in-package :gui.xmb)

(define-numbers making-none making-setup making-steps making-done making-failed making-stopped)
(defconstant make-slot 0 "the builder's place among the children (src/lib/hosts.lisp)")

(declaim (type u32 *making* *made* *made-mode* *made-step* *made-total* *child-open* *log-n* *log-at*
                *log-file-n*)
         (type s32 *log-file*))
(defparameter *making* making-none)
(defparameter *child-open* 0)           ; 1: the builder has its place, and more words may come
(defparameter *made* 0)                 ; the machine that is made or was the last one
(defparameter *made-mode* 0)
(defparameter *made-step* 0)
(defparameter *made-total* 0)

(defun making-now () (if (or (= *making* making-setup) (= *making* making-steps)) 1 0))

;;; ---- the messages: the last LOG-LINES lines, each cut to its place ---------------------------------

(defconstant log-lines 480)
(defconstant log-width 240)
(defparameter *log-n* 0)                ; the lines there ever were
(defparameter *log-at* 0)               ; their places, and behind them a newline
(defparameter *log-file* -1)            ; the build's log.txt, which has them whole
(defparameter *log-file-n* 0)

(defun log-kept () (min *log-n* log-lines))
(defun log-row (i)
  "where the I-th of the kept lines is"
  (declare (type u32 i))
  (+ *log-at* (* log-width (mod (+ (- *log-n* (log-kept)) i) log-lines))))

(defun log-add (at n)
  "one more line, the N bytes at AT"
  (declare (type u32 at n))
  (when (= *log-at* 0)
    (setq *log-at* (stage-alloc (+ (* log-lines log-width) 8)))
    (when (= *log-at* 0) (return-from log-add nil))
    (mem-write 8 (+ *log-at* (* log-lines log-width)) 10))
  (let ((to (+ *log-at* (* log-width (mod *log-n* log-lines)))) (k (min n (- log-width 1))))
    (declare (type u32 to k))
    ;; no letter is cut in two
    (when (< k n) (loop while (and (> k 0) (= #x80 (logand #xC0 (mem-read 8 (+ at k))))) do (setq k (- k 1))))
    (dotimes (i k) (let ((c (mem-read 8 (+ at i)))) (mem-write 8 (+ to i) (if (< c 32) 32 c))))
    (mem-write 8 (+ to k) 0)
    (setq *log-n* (+ *log-n* 1)))
  (when (>= *log-file* 0)
    (let ((h (wrap 32 *log-file*)))
      (declare (type u32 h))
      (when (> n 0) (host-file-write h *log-file-n* at n))
      (host-file-write h (+ *log-file-n* n) (+ *log-at* (* log-lines log-width)) 1)
      (setq *log-file-n* (+ *log-file-n* n 1))))
  nil)

(defun log-clear () (setq *log-n* 0) nil)

;;; ---- where the sources and the builder are ---------------------------------------------------------

(defun tree-here (ui at n)
  "1 when the N-byte folder at AT is xspe's source tree"
  (declare (type xmb ui) (type u32 at n))
  (let ((k (path-with ui 9 at n "CMakeLists.txt")) (path (slot-address ui 9)))
    (declare (type u32 k path))
    (when (or (= n 0) (= k 0)) (return-from tree-here 0))
    (let ((h (host-file-open path k)))
      (declare (type s32 h))
      (when (< h 0) (return-from tree-here 0))
      (host-file-close (wrap 32 h)))
    (setq k (path-with ui 9 at n "src/sys"))
    (let ((r (if (= k 0) -1 (host-file-dirent path k 0 (slot-address ui 10) slot-size))))
      (declare (type s32 r))
      (if (>= r 0) 1 0))))

(defun tree-find (ui)
  "xspe's sources into slot 5 -> 1, or 0: they are not here. The setting src names them; else the working folder or one above
   it, src in it, and the menu's own folder, src in it, or one above it"
  (declare (type xmb ui))
  (let ((dst (slot-address ui 5)) (said (setting-of ui "src")) (own (slot-address ui 13)) (n 0))
    (declare (type u32 dst said own n))
    (macrolet ((try () `(when (= 1 (tree-here ui dst (cstr-len dst slot-size))) (return-from tree-find 1))))
      (when (/= said 0)
        (copy-text dst said (cstr-len said slot-size))
        (try)
        (mem-write 8 dst 0)
        (return-from tree-find 0))
      (label-at ui 5 ".") (try)
      (dotimes (up 8)
        (dotimes (i (+ up 1)) (put-literal (+ dst (* 3 i)) "../"))
        (mem-write 8 (+ dst (* 3 up) 2) 0)
        (try))
      (label-at ui 5 "src") (try)
      (let ((r (host-self-dir own 512)))
        (declare (type s32 r))
        (when (and (> r 0) (< r 512))
          (setq n (wrap 32 r))
          (path-with ui 5 own n "src") (try)
          (loop while (> n 1) do
            (copy-text dst own n)
            (try)
            (setq n (last-name own n))
            (when (> n 1) (setq n (- n 1))))))
      (mem-write 8 dst 0)))
  0)

(defun builder-find (ui)
  "whether an emulator can be made here: the sources, and the builder into slot 4. The setting builder names it; else it is
   beside the menu or in the sources' tools/gui"
  (declare (type xmb ui))
  (setq *builder-here* 0 *builder-file* 0)
  (when (= 0 (able can-build)) (return-from builder-find 0))
  (tree-find ui)
  (let ((dst (slot-address ui 4)) (tree (slot-address ui 5)) (own (slot-address ui 13)) (said (setting-of ui "builder"))
        (n 0))
    (declare (type u32 dst tree own said n))
    (macrolet ((try (&rest forms)
                 `(progn ,@(loop for f in forms
                                 collect `(progn ,f (when (= 1 (host-file-exec-p dst (cstr-len dst slot-size)))
                                                      (setq *builder-file* 1 *builder-here* (if (= 0 (mem-read 8 tree)) 0 1))
                                                      (return-from builder-find *builder-here*)))))))
      (if (/= said 0)
          (try (copy-text dst said (cstr-len said slot-size)))
          (let ((r (host-self-dir own 512)))
            (declare (type s32 r))
            (when (and (> r 0) (< r 512))
              (setq n (wrap 32 r))
              (try (path-with ui 4 own n "xmbtools") (path-with ui 4 own n "xmbtools.exe")))
            (setq n (cstr-len tree slot-size))
            (when (= n 0) (mem-write 8 dst 0) (return-from builder-find 0))
            (try (path-with ui 4 tree n "tools/gui/xmbtools") (path-with ui 4 tree n "tools/gui/xmb")))))
    (mem-write 8 dst 0))
  0)

;;; ---- the build --------------------------------------------------------------------------------------

(defun make-line (ui at n)
  "a line that the builder said"
  (declare (type xmb ui) (type u32 at n))
  (when (and (> n 4) (= 91 (mem-read 8 at)))
    (let ((step 0) (total 0) (i 1) (ok 0))
      (declare (type u32 step total i ok))
      (macrolet ((digits (v)
                   `(loop while (and (< i n) (< ,v 1000000) (>= (mem-read 8 (+ at i)) 48) (<= (mem-read 8 (+ at i)) 57)) do
                      (setq ,v (+ (* 10 ,v) (- (mem-read 8 (+ at i)) 48)) i (+ i 1) ok (+ ok 1)))))
        (digits step)
        (when (and (> ok 0) (< i n) (= 47 (mem-read 8 (+ at i))))
          (setq i (+ i 1) ok 0)
          (digits total)
          (when (and (> ok 0) (< i n) (= 93 (mem-read 8 (+ at i))) (= 1 (making-now)))
            (setq *making* making-steps *made-step* step *made-total* total))))))
  (when (> n 0) (copy-text (slot-address ui 7) at (min n (- slot-size 1))))
  (log-add at n)
  nil)

(defun make-start (ui m mode)
  "the builder starts for the machine M in MODE"
  (declare (type xmb ui) (type u32 m mode))
  (when (or (= 1 *child-open*) (= 0 *builder-here*) (= 1 (machine-refused m)) (= 1 (fetching))) (return-from make-start nil))
  (let ((out (slot-address ui 6)) (tree (slot-address ui 5)) (jobs (aref *set* set-jobs)) (driver (driver-chosen ui m)) (ok 1))
    (declare (type u32 out tree driver ok) (type s32 jobs))
    (setq *made* m *made-mode* mode *made-step* 0 *made-total* 0 *making* making-setup)
    (mem-write 8 (slot-address ui 7) 0)
    (mem-write 8 (slot-address ui 8) 0)
    ;; <sources>/build-kit/<machine>.<mode>/gui/log.txt has the messages whole, as the C menu's
    (macrolet ((folder (&rest parts) `(progn (line-parts ,@parts) (host-file-mkdir *line* *line-n*)))
               (word (&rest parts) `(progn (line-parts ,@parts) (when (= 0 (argv-add ui *line* *line-n*)) (setq ok 0)))))
      (folder (:text tree) "/build-kit")
      (folder (:text tree) "/build-kit/" (machine-text m 0) "." (add-mode-name mode))
      (copy-text out *line* *line-n*)
      (folder (:text out) "/gui")
      (line-parts (:text out) "/gui/log.txt")
      (setq *log-file* (host-file-create *line* *line-n*) *log-file-n* 0)
      (setf (ui-launch-argv-len ui) 0)
      (word (:text (slot-address ui 4)))
      (word "--build") (word (machine-text m 0)) (word (add-mode-name mode))
      (word "--src") (word (:text tree)) (word "--out") (word (:text out))
      (when (> jobs 0) (word "--jobs") (word (:number (wrap 32 jobs))))
      (word "--vk-limits") (word (if (= 1 (aref *set* set-limits)) (line-more "device") (line-more "spec")))
      ;; the build's own choice of graphics drivers and compiler stands but where the settings have another
      (when (/= driver 0) (word "-D") (word "XSPE_GPUS=" (:text driver)))
      (when (/= 0 (aref *set* set-compiler)) (word "-D") (word "CMAKE_C_COMPILER=" (compiler-key (aref *set* set-compiler)))))
    ;; the command among the messages
    (log-command ui)
    (let ((at (slot-address ui argv-slot)))
      (declare (type u32 at))
      (let ((r (if (= ok 0) -1 (host-child-start make-slot at (ui-launch-argv-len ui)))))
        (declare (type s32 r))
        (if (= r 0)
            (setq *child-open* 1)
            (progn (line-parts "== the builder did not start: " (:text (slot-address ui 4)))
                   (copy-text (slot-address ui 7) *line* *line-n*)
                   (log-add *line* *line-n*)
                   (make-end ui making-failed))))))
  nil)

(defun make-end (ui how)
  "the build is over, HOW says how"
  (declare (type xmb ui) (type u32 how))
  (setq *making* how)
  (when (>= *log-file* 0) (host-file-close (wrap 32 *log-file*)) (setq *log-file* -1))
  (kits-find ui)
  (kit-name-keep ui)
  (cond ((= how making-done) (line-parts (machine-text *made* 1) " is ready."))
        ((= how making-stopped) (line-parts "Making " (machine-text *made* 1) " was stopped."))
        (t (line-parts "Making " (machine-text *made* 1) " did not work.")))
  (say-status ui)
  nil)

(defconstant child-quiet 0) (defconstant child-said 1) (defconstant child-ended 2)

(defun child-words (ui slot part-slot build)
  "what the child in SLOT has said by now, each line among the messages; the line that it is in stays in PART-SLOT. BUILD 1: the
   lines are the builder's, 2: those of the sources' update -> CHILD-QUIET, CHILD-SAID, or CHILD-ENDED: it will say no more"
  (declare (type xmb ui) (type u32 slot part-slot build))
  (let* ((buf (slot-address ui 9)) (part (slot-address ui part-slot)) (k (cstr-len part slot-size)) (said child-quiet) (n 1))
    (declare (type u32 buf part k said) (type s32 n))
    (macrolet ((line-ends () `(progn (cond ((= build 1) (make-line ui part k)) ((= build 2) (sync-line ui part k)) (t (log-add part k))) (setq k 0))))
      (dotimes (turn 64)
        (setq n (host-child-read slot buf slot-size))
        (when (<= n 0) (return))
        (setq said child-said)
        (dotimes (i (wrap 32 n))
          (let ((c (mem-read 8 (+ buf i))))
            (when (or (= c 10) (>= (+ k 1) slot-size)) (line-ends))
            (when (and (/= c 10) (/= c 13) (/= c 0)) (mem-write 8 (+ part k) c) (setq k (+ k 1))))))
      (when (< n 0)
        (setq said child-ended)
        (when (> k 0) (line-ends))))
    (mem-write 8 (+ part k) 0)
    said))

(defun news-shown (ui)
  "the lists new after a child's words; the messages' stays at its end when it stood there"
  (declare (type xmb ui))
  (when (and (= panel-log (ui-panel ui)) (>= (ui-row ui) (tb-n *rows*))) (setf (ui-row ui) max-rows))
  (lists-make ui)
  (setf (ui-changes ui) (wrap 32 (+ (ui-changes ui) 1)))
  nil)

(defun make-poll (ui)
  "takes what the builder has said by now -> 1 when that is anything: then the lists are made new"
  (declare (type xmb ui))
  (when (= 0 *child-open*) (return-from make-poll 0))
  (let ((r (child-words ui make-slot 8 1)))
    (declare (type u32 r))
    (when (= r child-ended)
      (setq *child-open* 0)
      (let ((status (host-child-end make-slot)))
        (declare (type s32 status))
        (make-end ui (cond ((= *making* making-stopped) making-stopped) ((= status 0) making-done) (t making-failed)))))
    (when (/= r child-quiet) (news-shown ui))
    (if (= r child-quiet) 0 1)))

(defun make-stop ()
  "asks the builder to end; its last words still come"
  (when (= 1 (making-now))
    (setq *making* making-stopped)
    (line-parts "== stopped by the Stop button")
    (log-add *line* *line-n*)
    (host-child-stop make-slot))
  nil)

(defun make-quit ()
  "the menu ends: no builder stays behind"
  (when (= 1 *child-open*)
    (host-child-stop make-slot)
    (host-child-end make-slot)
    (setq *child-open* 0))
  nil)

(defun add-phase ()
  "to the line: how the build stands"
  (cond ((= *making* making-setup) (line-more "Getting ready..."))
        ((= *making* making-steps)
         (line-more "Making it: step ") (add-number *made-step*) (line-more " of ") (add-number *made-total*))
        ((= *making* making-done) (line-more "Done. It is ready to play."))
        ((= *making* making-failed) (line-more "Something went wrong."))
        (t (line-more "Stopped.")))
  nil)
