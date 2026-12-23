;;;; own.lisp - what a machine is fitted with: its memory, its cards and its disks, and the user's own machines.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The rows, their words and their keys in the settings are the C menu's (tools/gui/xmb.c), so both menus show the same
;;;; machines. What there is to choose from is in each machine's description (optiongen.lisp): the sizes of a memory, with the
;;;; board's table of its banks where it has one, the cards, the disks' letters.
;;;;   opt.<owner>.<mode>.-m=MIB, .-device#CARD=CARD, .--hdX=IMAGE, .--hdX-rw=IMAGE (written in place)
;;;;   commit.<owner>.<mode>.hdX=IMAGE    the next run writes the overlay's changes into this image, while the disk still has it
;;;;   mine.N=<machine>, mine.N.name=NAME    the user's own machine, whose OWNER is <machine>~N
(in-package :gui.xmb)

;;; ---- memory ----------------------------------------------------------------------------------------

(defun memory-lines (o)
  "how many lines the board's table of the memory O has, 0: it has none"
  (declare (type u32 o))
  (let ((n (- (aref *option-first* (+ o 1)) (aref *option-first* o))))
    (declare (type u32 n))
    (if (< n 6) 0 (floor (- n 5) (+ 1 (option-number o 4))))))

(defmacro memory-cell (o line i) "the I-th number of a LINE of the table: 0 the MiB, then each bank's depth"
  `(option-number ,o (+ 5 (* ,line (+ 1 (option-number ,o 4))) ,i)))

(defun memory-size (o k)
  "the K-th size of the memory O in MiB, 0 for the first, the machine's own; past the last the last one"
  (declare (type u32 o k))
  (let ((lines (memory-lines o)))
    (declare (type u32 lines))
    (when (= k 0) (return-from memory-size 0))
    (when (> lines 0) (return-from memory-size (memory-cell o (- (min k lines) 1) 0)))
    ;; the powers of two between the least and the most
    (let* ((low (option-number o 0)) (high (option-number o 1)) (high (if (= high 0) (* 1024 low) high)) (s 1) (n 0) (last 0))
      (declare (type u32 low high s n last))
      (loop while (and (<= s high) (< n k)) do
        (when (>= s low) (setq n (+ n 1) last s))
        (setq s (* 2 s)))
      last)))

(defun memory-count (o)
  "how many sizes there are, the machine's own among them"
  (declare (type u32 o))
  (let ((n 1))
    (declare (type u32 n))
    (loop while (and (< n 32) (or (= n 1) (/= (memory-size o n) (memory-size o (- n 1))))) do (setq n (+ n 1)))
    n))

(defun text-number (at)
  "the number that the text at AT begins with"
  (declare (type u32 at))
  (let ((v 0))
    (declare (type u32 v))
    (dotimes (i 9 v)
      (let ((c (mem-read 8 (+ at i)))) (if (and (>= c 48) (<= c 57)) (setq v (+ (* 10 v) (- c 48))) (return v))))))

(defun memory-place (o mib)
  "the place of the size MIB among the memory O's, 0: it is none of them"
  (declare (type u32 o mib))
  (dotimes (k (memory-count o) 0) (when (= mib (memory-size o k)) (return k))))

(defun memory-shown (ui o at)
  "the size in the row of the memory O in MiB, 0: the machine's own: the one that changes now, else the setting's at AT"
  (declare (type xmb ui) (type u32 o at))
  (cond ((= 1 (editing ui act-memory o)) (memory-size o (wrap 32 (max 0 (ui-ed-val ui))))) ((= at 0) 0) (t (text-number at))))

(defun add-banks (o mib)
  "to the line: what the board's table puts into each bank for MIB"
  (declare (type u32 o mib))
  (dotimes (l (memory-lines o))
    (when (= mib (memory-cell o l 0))
      (dotimes (b (option-number o 4))
        (let ((deep (memory-cell o l (+ b 1))) (bits (option-number o 3)))
          (declare (type u32 deep bits))
          (when (> b 0) (line-more " ") (add-code #xB7) (line-more " "))
          (line-more "Bank ") (add-number b)
          (if (= deep 0)
              (line-more ": empty")
              (progn (line-more ": ") (add-number (option-number o 2)) (line-more " SIMMs of ")
                     (add-number (floor (* deep bits) 8)) (line-more " MiB (") (add-number deep) (line-more "M x ")
                     (add-number bits) (line-more ")")))))
      (return)))
  nil)

(declaim (type u32 *memory-mib*))
(defparameter *memory-mib* 0)           ; the size in the memory's row, for the picture of its banks (look.lisp)

(defun memory-row (ui o)
  (declare (type xmb ui) (type u32 o))
  (let* ((at (option-value ui o)) (mib (memory-shown ui o at)))
    (declare (type u32 at mib))
    (setq *memory-mib* mib)
    (row *rows* (act-memory o) icon-chip ("Memory")
         ((edit-words ui act-memory o (if (= mib 0) (line-more "Its own") (progn (add-number mib) (line-more " MiB")))))
         ((if (and (> mib 0) (> (memory-lines o) 0) (> (memory-place o mib) 0))
              (add-banks o mib)
              (progn (option-text o 0)
                     (if (= mib 0) (line-more " (not given): ") (line-more " (given): "))
                     (option-text o 1))))
         :mark (if (/= at 0) mark-on mark-none)))
  nil)

(defun memory-keep (ui o k)
  (declare (type xmb ui) (type u32 o) (type s32 k))
  (option-key ui (ui-open ui) (ui-mode ui) o)
  (line-parts (:number (memory-size o (wrap 32 (max 0 k)))))
  (setting-keep ui (if (> k 0) *line-n* 0))
  nil)

;;; ---- cards -----------------------------------------------------------------------------------------

(defun card-mark (o)
  "where the name of the option O has its #, before the card's own"
  (declare (type u32 o))
  (let ((from (aref *option-at* (* 4 o))) (end (aref *option-at* (+ 1 (* 4 o)))))
    (declare (type u32 from end))
    (loop for i from from below end do (when (= 35 (aref *option-texts* i)) (return-from card-mark (- i from))))
    (- end from)))

(defun card-row (ui o)
  (declare (type xmb ui) (type u32 o))
  (let ((at (option-value ui o)) (cut (card-mark o)))
    (declare (type u32 at cut))
    (row *rows* (act-card o) icon-wrench ((option-text o 1))
         ((edit-words ui act-card o
            (if (if (= 1 (editing ui act-card o)) (= 1 (ui-ed-val ui)) (/= at 0)) (line-more "On") (line-more "Off"))))
         ;; -device#sb16 is said as it is given: -device sb16
         ((option-text o 0) (when (< cut *line-n*) (mem-write 8 (+ *line* cut) 32)) ": " (option-text o 3))
         :mark (if (/= at 0) mark-on mark-none)))
  nil)

(defun card-keep (ui o on)
  (declare (type xmb ui) (type u32 o) (type s32 on))
  (option-key ui (ui-open ui) (ui-mode ui) o)
  (setq *line-n* 0)
  (option-text o 0)
  (let ((from (+ 1 (card-mark o))))
    (declare (type u32 from))
    (setq *line-n* (- *line-n* (min *line-n* from)))
    (dotimes (i *line-n*) (mem-write 8 (+ *line* i) (mem-read 8 (+ *line* from i)))))
  (setting-keep ui (if (= on 1) *line-n* 0))
  nil)

;;; ---- disks -----------------------------------------------------------------------------------------
;;; a disk is the option O times 32 and its letter's place K

(defun add-disk-name (o k short)
  "to the line: the disk K's option, --hdb, or without its strokes, hdb"
  (declare (type u32 o k short))
  (let ((from (aref *option-at* (* 4 o))) (end (aref *option-at* (+ 1 (* 4 o)))) (words 0))
    (declare (type u32 from end words))
    (loop for i from from below end do
      (let ((c (aref *option-texts* i)))
        (when (or (/= c 45) (= words 1)) (setq words 1))
        (when (or (= short 0) (= words 1)) (add-code (if (= (+ i 1) end) (+ c k) c))))))
  nil)

(defun disk-key (ui o k in-place)
  (declare (type xmb ui) (type u32 o k in-place))
  (key-of ui (ui-open ui) (ui-mode ui) (add-disk-name o k 0) (when (= in-place 1) (line-more "-rw"))))

(defun commit-key (ui o k)
  (declare (type xmb ui) (type u32 o k))
  (line-parts "commit." (add-owner ui (ui-open ui)) "." (add-mode-name (ui-mode ui)) "." (add-disk-name o k 1))
  (copy-text (slot-address ui 3) *line* *line-n*)
  (slot-address ui 3))

(defmacro disk-image (ui o k in-place) `(config-get ,ui (disk-key ,ui ,o ,k ,in-place)))

;;; A disk has one image: that of --hdX-rw when the settings have this key, else that of --hdX. The page shows that one, a mark is
;;; for that one, and a start gives that one alone, for an emulator takes the later of the two on its command line.

(defun disk-hidden (ui i)
  "1 when the I-th setting is a disk's --hdX with a --hdX-rw beside it (by hand, or by another menu): it counts for nothing"
  (declare (type xmb ui) (type u32 i))
  (let* ((key (slot-address ui (+ key-slots i))) (n (cstr-len key slot-size)) (at (slot-address ui 9)))
    (declare (type u32 key n at))
    (when (or (< n 5) (not (bytes= key "opt.")) (>= (+ n 4) slot-size)) (return-from disk-hidden 0))
    (guest-move at key n)
    (mem-write 8 (+ at n (put-literal (+ at n) "-rw")) 0)
    (if (= 0 (config-index ui at)) 0 1)))

(defun disk-one (ui m mode)
  "the disks of the machine M in MODE with one image each: a --hdX beside a --hdX-rw goes out of the settings, and the messages
   say which image it had"
  (declare (type xmb ui) (type u32 m mode))
  (let ((i 0) (name (slot-address ui 10)) (image (slot-address ui 9)))
    (declare (type u32 i name image))
    ;; (each setting once: one that goes, or that can't and is the last one then, leaves its place to the next)
    (dotimes (step (ui-keys ui))
      (let ((key (slot-address ui (+ key-slots i))))
        (declare (type u32 key))
        (key-of ui m mode)
        (let ((n *line-n*))
          (declare (type u32 n))
          (if (and (dotimes (k n t) (when (/= (mem-read 8 (+ key k)) (mem-read 8 (+ *line* k))) (return nil)))
                   (= 1 (disk-hidden ui i)))
              (progn
                (copy-text name (+ key n) (cstr-len (+ key n) slot-size))
                (copy-text (slot-address ui 3) key (cstr-len key slot-size))
                (let ((value (slot-address ui (+ value-slots i))))
                  (declare (type u32 value))
                  (copy-text image value (cstr-len value slot-size)))
                (let ((gone (setting-keep ui 0)))
                  (declare (type u32 gone))
                  (line-parts "== " (:text name) "=" (:text image)
                              (if (= gone 1) (line-more " is taken out of the settings") (line-more " is not given to the emulator"))
                              ": the disk has " (:text name) "-rw too, whose image is the one that its row shows"))
                (log-add *line* *line-n*))
              (setq i (+ i 1)))))))
  nil)

;;; A mark to commit a disk at the next run, commit.<owner>.<mode>.hdX=<bytes> <seconds> <image>, is for the file that it names and
;;; that had this size and this time of its last change: the run writes the overlay's changes into it, which cannot be undone. An
;;; image is not written while it has an overlay, so another size or time is another file under the same name, or one that
;;; something else changed. The disk may have another image by now too, chosen here, in another menu or by hand.
(define-numbers commit-none commit-good commit-other commit-replaced commit-old)

(defun add-bytes-number (v)
  "a file's size or time on the line"
  (declare (type u64 v))
  (let ((unit 1))
    (declare (type u64 unit))
    (loop while (>= (floor v unit) 10) do (setq unit (* unit 10)))
    (loop while (> unit 0) do (add-code (+ 48 (wrap 32 (mod (floor v unit) 10)))) (setq unit (floor unit 10))))
  nil)

(defun mark-line (image)
  "the value of a mark for the file IMAGE as it is now, on the line -> 1, or 0: it is not there"
  (declare (type u32 image))
  (let* ((n (cstr-len image slot-size)) (h (host-file-open image n)) (size -1) (time (host-file-time image n)))
    (declare (type u32 n) (type s32 h) (type s64 size time))
    (when (>= h 0)
      (setq size (host-file-size (wrap 32 h)))
      (host-file-close (wrap 32 h)))
    (when (or (< size 0) (< time 0)) (return-from mark-line 0))
    (setq *line-n* 0)
    (add-bytes-number (wrap 64 size)) (line-more " ") (add-bytes-number (wrap 64 time)) (line-more " ") (add-text image)
    (mem-write 8 (+ *line* *line-n*) 0)
    1))

(defun mark-name (ui i)
  "where the disk's name begins in the I-th setting when that is a mark, else 0"
  (declare (type xmb ui) (type u32 i))
  (let* ((key (slot-address ui (+ key-slots i))) (n (cstr-len key slot-size)) (dot (ending key n)))
    (declare (type u32 key n dot))
    (if (and (> n 7) (bytes= key "commit.") (> dot 7) (< dot n)) (+ dot 1) 0)))

(defun mark-image (at)
  "where the image begins in the mark AT, behind the two numbers, or 0: it has none (of an older menu)"
  (declare (type u32 at))
  (dotimes (k 2 at)
    (let ((n 0))
      (declare (type u32 n))
      (loop while (and (>= (mem-read 8 (+ at n)) 48) (<= (mem-read 8 (+ at n)) 57)) do (setq n (+ n 1)))
      (when (or (= n 0) (/= 32 (mem-read 8 (+ at n)))) (return 0))
      (setq at (+ at n 1)))))

(defun mark-state (ui i at)
  "how the mark of the I-th setting stands, whose disk's name is AT. The disk's image is under the same owner and mode,
   opt.<owner>.<mode>.--hdX-rw, else .--hdX"
  (declare (type xmb ui) (type u32 i at))
  (let* ((key (slot-address ui (+ key-slots i))) (mark (slot-address ui (+ value-slots i))) (marked (mark-image mark)) (image 0))
    (declare (type u32 key mark marked image))
    (macrolet ((shown (&rest more)
                 `(when (= image 0)
                    (line-parts "opt." (add-bytes (+ key 7) (- at 8) 0) ".--" (:text (+ key at)) ,@more)
                    (copy-text (slot-address ui 3) *line* *line-n*)
                    (setq image (config-get ui (slot-address ui 3))))))
      (shown "-rw") (shown))
    (cond ((= marked 0) commit-old)
          ((or (= image 0) (= 0 (same-text marked image))) commit-other)
          ((and (= 1 (mark-line image)) (= 1 (same-text mark *line*))) commit-good)
          (t commit-replaced))))

(defun commit-state (ui o k)
  "how the mark of the K-th disk of the option O stands, COMMIT-NONE: it has none"
  (declare (type xmb ui) (type u32 o k))
  (let ((i (config-index ui (commit-key ui o k))))
    (declare (type u32 i))
    (if (= i 0) commit-none (mark-state ui (- i 1) (mark-name ui (- i 1))))))

(defconstant overlay-none 0) (defconstant overlay-other 1) (defconstant overlay-empty 2) (defconstant overlay-changed 3)
(declaim (type u64 *overlay-blocks*))
(defparameter *overlay-blocks* 0)

(defun overlay-of (ui image)
  "how the overlay of the IMAGE stands, the file IMAGE.xov (docs/run.md, \"Disks\"): none is there, it is another file,
   it has no changes, or it has *OVERLAY-BLOCKS*"
  (declare (type xmb ui) (type u32 image))
  (setq *overlay-blocks* 0)
  (let ((path (slot-address ui 9)) (head (slot-address ui 10)) (n (cstr-len image slot-size)))
    (declare (type u32 path head n))
    (when (>= (+ n 5) slot-size) (return-from overlay-of overlay-none))
    (guest-move path image n)
    (mem-write 8 (+ path n (put-literal (+ path n) ".xov")) 0)
    (let ((h (host-file-open path (+ n 4))) (got 0))
      (declare (type s32 h) (type s64 got))
      (when (< h 0) (return-from overlay-of overlay-none))
      (setq got (host-file-read (wrap 32 h) 0 head 40))
      (host-file-close (wrap 32 h))
      (when (or (< got 40) (not (bytes= head "XSPEXOV1"))) (return-from overlay-of overlay-other))
      (setq *overlay-blocks* (mem-read 64 (+ head 32) :le))
      (if (= *overlay-blocks* 0) overlay-empty overlay-changed))))

(defun disk-rows (ui o)
  "each chosen disk with its overlay's state, and a row for the next while a letter is free"
  (declare (type xmb ui) (type u32 o))
  (let ((free 99) (shown 0))
    (declare (type u32 free shown))
    (dotimes (k (option-number o 0))
      (let* ((rw (disk-image ui o k 1)) (image (if (= rw 0) (disk-image ui o k 0) rw)) (arg (+ (* 32 o) k)))
        (declare (type u32 rw image arg))
        (if (= image 0)
            (setq free (min free k))
            (let ((state (overlay-of ui image)) (commit (commit-state ui o k)))
              (declare (type u32 state commit))
              (setq shown (+ shown 1))
              (row *rows* (act-disk arg) icon-disc ("Disk " (add-disk-name o k 1)) ((add-last-name image))
                   ((add-disk-name o k 1) (line-more " ") (add-code #xB7) (line-more " ")
                    ;; a mark that is worth nothing: said first, for a narrow screen has not all of the line
                    (cond ((= commit commit-other) (line-more "Nothing is committed: the mark was for another image. "))
                          ((= commit commit-replaced)
                           (line-more "Nothing is committed: the image was replaced or changed since it was marked. "))
                          ((= commit commit-old)
                           (line-more "Nothing is committed: the mark does not say for which file it was. ")))
                    (cond
                      ((/= rw 0)
                       (line-more "Written in place (") (add-disk-name o k 0) (line-more "-rw).")
                       (when (= state overlay-changed)
                         (line-more " Its old overlay has changes: the run writes nothing until they are committed.")))
                      ((= state overlay-changed)
                       (add-number (wrap 32 (min *overlay-blocks* #xFFFFFFFF))) (line-more " blocks changed, in ") (add-last-name image)
                       (line-more ".xov, not committed."))
                      ((= state overlay-empty) (line-more "Its overlay ") (add-last-name image) (line-more ".xov has no changes."))
                      ((= state overlay-other)
                       (add-last-name image)
                       (line-more ".xov is not its overlay: the run leaves it, and the writes last the run only."))
                      (t (line-more "No changes: the image is never written, only ") (add-last-name image) (line-more ".xov.")))
                    (when (and (= commit commit-good) (or (/= rw 0) (= state overlay-changed)))
                      (line-more " The next run commits them.")))
                   :mark mark-on)))))
    (when (< free 99)
      (row *rows* (act-disk-add (+ (* 32 o) free)) icon-file ((if (> shown 0) (line-more "Add a disk") (line-more "Choose a disk")))
           () ((add-disk-name o free 0) ": " (option-text o 1)))))
  nil)

;;; the question about a disk: its buttons, of which a machine or an overlay may lack some
(define-numbers disk-choose disk-commit disk-in-place disk-remove disk-cancel)

(defun disk-button (ui i)
  "what the I-th button of the question does"
  (declare (type xmb ui) (type u32 i))
  (let* ((o (ash (ui-dialog-arg ui) -5)) (k (logand 31 (ui-dialog-arg ui))) (can (option-number o 1)) (n 0)
         (rw (disk-image ui o k 1)) (image (if (= rw 0) (disk-image ui o k 0) rw)))
    (declare (type u32 o k can n rw image))
    (macrolet ((button (act when) `(when ,when (when (= n i) (return-from disk-button ,act)) (setq n (+ n 1)))))
      (button disk-choose t)
      (button disk-commit (and (= can 1) (/= image 0) (= overlay-changed (overlay-of ui image))))
      (button disk-in-place (= can 1))
      (button disk-remove t))
    disk-cancel))

(defun disk-buttons (ui)
  (declare (type xmb ui))
  (dotimes (i 5 5) (when (= disk-cancel (disk-button ui i)) (return (+ i 1)))))

(defun add-disk-button (ui i)
  (declare (type xmb ui) (type u32 i))
  (let ((b (disk-button ui i)) (o (ash (ui-dialog-arg ui) -5)) (k (logand 31 (ui-dialog-arg ui))))
    (declare (type u32 b o k))
    (let* ((rw (disk-image ui o k 1)) (commit (commit-state ui o k)))
      (declare (type u32 commit rw))
      (setq *line-n* 0)
      (cond ((= b disk-choose) (line-more "Choose another image"))
            ((= b disk-commit) (if (= commit commit-good) (line-more "Keep the changes apart") (line-more "Commit at the next run")))
            ((= b disk-in-place) (if (= rw 0) (line-more "Write in place") (line-more "Write to its overlay")))
            ((= b disk-remove) (line-more "Remove"))
            (t (line-more "Cancel")))))
  nil)

(defun disk-press (ui i)
  (declare (type xmb ui) (type u32 i))
  (let* ((b (disk-button ui i)) (o (ash (ui-dialog-arg ui) -5)) (k (logand 31 (ui-dialog-arg ui)))
         (rw (if (/= 0 (disk-image ui o k 1)) 1 0)))
    (declare (type u32 b o k rw))
    (when (/= b disk-cancel) (disk-one ui (ui-open ui) (ui-mode ui)))
    (cond
      ((= b disk-choose) (disk-key ui o k rw) (pick-start ui act-disk (ui-dialog-arg ui) 0))
      ((= b disk-commit)
       (let* ((image (disk-image ui o k rw)) (on (if (= commit-good (commit-state ui o k)) 1 0)))
         (declare (type u32 image on))
         (commit-key ui o k)
         (cond ((= on 1) (setting-keep ui 0))
               ;; (two numbers of 20 figures at most, and a blank behind each)
               ((>= (+ 42 (cstr-len image slot-size)) slot-size)
                (line-parts "Not marked: the image's path has " (:number (cstr-len image slot-size)) " bytes, and a mark holds "
                            (:number (- slot-size 43)))
                (say-status ui))
               ((= 1 (mark-line image)) (setting-keep ui *line-n*))
               (t (line-parts "Not marked: the image is not there.") (say-status ui)))))
      ((= b disk-in-place)
       ;; the same image under the other key, in one save
       (disk-key ui o k (- 1 rw))
       (copy-text (slot-address ui 11) (slot-address ui 3) (cstr-len (slot-address ui 3) slot-size))
       (disk-key ui o k rw)
       (setting-rename ui))
      ((= b disk-remove)
       (disk-key ui o k rw)
       (when (= 1 (setting-keep ui 0))
         (when (/= 0 (config-get ui (commit-key ui o k))) (setting-keep ui 0)))))
    (row-to ui act-disk (ui-dialog-arg ui)))
  nil)

(defun commit-sweep (ui)
  "each mark whose disk has another file by now than the one it names goes out of the settings, and the messages say so"
  (declare (type xmb ui))
  (let ((i 0))
    (declare (type u32 i))
    (dotimes (step (ui-keys ui))
      (let* ((at (mark-name ui i)) (how (if (= at 0) commit-none (mark-state ui i at))))
        (declare (type u32 at how))
        (if (<= how commit-good)
            (setq i (+ i 1))
            (let* ((key (slot-address ui (+ key-slots i))) (image (mark-image (slot-address ui (+ value-slots i)))) (name (+ key at)))
              (declare (type u32 key image name))
              (cond ((= how commit-old)
                     (line-parts "== " (:text name) " was marked to be committed, and the mark does not say which file it was for: "
                                 "it is taken out, mark the disk again"))
                    ((= how commit-replaced)
                     (line-parts "== " (:text name) " was marked to be committed, and " (:text image)
                                 " is another file now, or it was changed: the mark is taken out"))
                    (t (line-parts "== " (:text name) " was marked to be committed when it had " (:text image)
                                   ", and it has another image now: the mark is taken out")))
              (log-add *line* *line-n*)
              (copy-text (slot-address ui 3) key (cstr-len key slot-size))
              ;; (one that stays in the file is there again for the next run, which looks again)
              (setting-keep ui 0))))))
  nil)

(defun commit-take (ui m mode)
  "one disk that the next run commits, taken out of the settings: its name on the line -> 1, or 0: there is none. One at a time:
   --commit NAME names one disk. A mark that can't be taken out would commit the disk again at a later run: then nothing is
   committed, and the messages say so"
  (declare (type xmb ui) (type u32 m mode))
  (commit-sweep ui)
  (dotimes (i (ui-keys ui) 0)
    (line-parts "commit." (add-owner ui m) "." (add-mode-name mode) ".")
    (let ((key (slot-address ui (+ key-slots i))) (n *line-n*) (name (slot-address ui 10)))
      (declare (type u32 key n name))
      ;; (only a mark of today's file is here now, but for a file that could not be written)
      (when (and (dotimes (k n t) (when (/= (mem-read 8 (+ key k)) (mem-read 8 (+ *line* k))) (return nil)))
                 (= n (mark-name ui i)) (= commit-good (mark-state ui i n)))
        (copy-text name (+ key n) (cstr-len (+ key n) slot-size))
        (copy-text (slot-address ui 3) key (cstr-len key slot-size))
        (when (= 1 (setting-keep ui 0))
          (line-parts (:text name))
          (return 1))
        (line-parts "== " (:text name) " is not committed: its mark could not be taken out of the settings, and a later run would "
                    "commit it again. It stays marked")
        (log-add *line* *line-n*)
        (return 0)))))

;;; ---- the user's own machines -----------------------------------------------------------------------

(defun mine-key (ui n name)
  "the key mine.N, or mine.N.name, in slot 3"
  (declare (type xmb ui) (type u32 n name))
  (line-parts "mine." (:number n) (when (= name 1) (line-more ".name")))
  (copy-text (slot-address ui 3) *line* *line-n*)
  (slot-address ui 3))

(defun mine-number (key)
  "N when the KEY is mine.N, else 0"
  (declare (type u32 key))
  (when (not (bytes= key "mine.")) (return-from mine-number 0))
  (let ((n (cstr-len key slot-size)))
    (declare (type u32 n))
    (when (or (< n 6) (> n 13)) (return-from mine-number 0))
    (loop for i from 5 below n do (let ((c (mem-read 8 (+ key i)))) (when (or (< c 48) (> c 57)) (return-from mine-number 0))))
    (text-number (+ key 5))))

(defun mine-of (ui i m)
  "N when the I-th setting is an own machine mine.N of the machine M, else 0"
  (declare (type xmb ui) (type u32 i m))
  (let ((n (mine-number (slot-address ui (+ key-slots i)))) (at (slot-address ui (+ value-slots i))))
    (declare (type u32 n at))
    (if (and (> n 0) (= m (machine-by-name at (cstr-len at slot-size)))) n 0)))

(defun add-mine-name (ui n m)
  "to the line: the name of the own machine N of the machine M"
  (declare (type xmb ui) (type u32 n m))
  (let ((n-line *line-n*) (at 0))
    (declare (type u32 n-line at))
    ;; (the key is put together on the line)
    (guest-move (slot-address ui 9) *line* n-line)
    (setq at (config-get ui (mine-key ui n 1)))
    (guest-move *line* (slot-address ui 9) n-line)
    (setq *line-n* n-line)
    (if (= at 0) (machine-text m 0) (add-text at)))
  nil)

(defun add-page-name (ui)
  "to the line: the open machine's name, or the user's own for it"
  (declare (type xmb ui))
  (if (= 0 (ui-mine ui)) (machine-text (ui-open ui) 1) (add-mine-name ui (ui-mine ui) (ui-open ui)))
  nil)

(defun mine-save (ui)
  "the choices of the open machine under a name of their own, and that one open in its place"
  (declare (type xmb ui))
  (config-again ui)
  (let ((n 1) (was (ui-keys ui)) (m (ui-open ui)) (from-n 0) (ok 1))
    (declare (type u32 n was m from-n ok))
    (loop while (/= 0 (config-get ui (mine-key ui n 0))) do (setq n (+ n 1)))
    (line-parts "opt." (add-owner ui m) ".")
    (setq from-n *line-n*)
    (guest-move (slot-address ui 9) *line* from-n)
    (macrolet ((keep (value-n) `(when (= 0 (setting-put ui ,value-n)) (setq ok 0))))
      (dotimes (i was)
        (let ((key (slot-address ui (+ key-slots i))) (value (slot-address ui (+ value-slots i))) (at (slot-address ui 9)))
          (declare (type u32 key value at))
          (when (dotimes (k from-n t) (when (/= (mem-read 8 (+ key k)) (mem-read 8 (+ at k))) (return nil)))
            (line-parts "opt." (machine-text m 0) (add-code 126) (:number n) "." (:text (+ key from-n)))
            (copy-text (slot-address ui 3) *line* *line-n*)
            (copy-text (slot-address ui 11) value (cstr-len value slot-size))
            (keep (cstr-len value slot-size)))))
      (setq *line-n* 0)
      (machine-text m 0)
      (copy-text (slot-address ui 11) *line* *line-n*)
      (let ((k *line-n*)) (declare (type u32 k)) (mine-key ui n 0) (keep k))
      (line-parts "My " (machine-text m 1) (when (> n 1) (line-more " ") (add-number n)))
      (copy-text (slot-address ui 11) *line* *line-n*)
      (let ((k *line-n*)) (declare (type u32 k)) (mine-key ui n 1) (keep k)))
    (when (or (= ok 0) (= 0 (config-save ui)))
      ;; they came behind the others: without them the settings are what they were
      (setf (ui-keys ui) was)
      (if (= ok 0)
          (progn (line-parts "Not saved: there is room for " (:number max-entries) " settings, and these would be more")
                 (say-status ui))
          (say-unsaved ui "Not saved"))
      (return-from mine-save nil))
    (setf (ui-mine ui) n)
    (line-parts "Saved as " (add-page-name ui) ", under " (machine-text m 1) ".")
    (say-status ui)
    (row-to ui act-make 0))
  nil)

(defun key-swap (ui i j)
  "the settings I and J change places"
  (declare (type xmb ui) (type u32 i j))
  (when (/= i j)
    (macrolet ((swap (slots)
                 `(let ((a (slot-address ui (+ ,slots i))) (b (slot-address ui (+ ,slots j))) (tmp (slot-address ui 10)))
                    (declare (type u32 a b tmp))
                    (guest-move tmp a slot-size) (guest-move a b slot-size) (guest-move b tmp slot-size))))
      (swap key-slots) (swap value-slots)))
  nil)

(defun mine-remove (ui)
  "the user's own machine that is open goes out of the settings with its choices; its disks' files stay"
  (declare (type xmb ui))
  (let* ((was (ui-keys ui)) (left was) (n (ui-mine ui)) (m (ui-open ui)) (i 0))
    (declare (type u32 was left n m i))
    (line-parts (add-page-name ui) " removed.")
    (copy-text (slot-address ui 12) *line* *line-n*)
    ;; those that go change places with the last ones, and count no more: they come back when the file cannot be written
    (loop while (< i left) do
      (let ((key (slot-address ui (+ key-slots i))) (goes 0))
        (declare (type u32 key goes))
        (macrolet ((begins (exact &rest parts)
                     `(progn (line-parts ,@parts)
                             (when (and (dotimes (k *line-n* t)
                                          (when (/= (mem-read 8 (+ key k)) (mem-read 8 (+ *line* k))) (return nil)))
                                        (or (= ,exact 0) (= 0 (mem-read 8 (+ key *line-n*)))))
                               (setq goes 1)))))
          (begins 0 "opt." (add-owner ui m) ".")
          (begins 0 "commit." (add-owner ui m) ".")
          (begins 1 "mine." (:number n))
          (begins 1 "mine." (:number n) ".name"))
        (if (= goes 1)
            (progn (setq left (- left 1)) (key-swap ui i left))
            (setq i (+ i 1)))))
    (setf (ui-keys ui) left)
    (when (= 0 (config-save ui))
      (setf (ui-keys ui) was)
      (say-unsaved ui "Not removed")
      (return-from mine-remove nil))
    (line-parts (:text (slot-address ui 12)))
    (close-list ui)
    (say-status ui))
  nil)
