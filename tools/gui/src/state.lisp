;;;; One staging allocation per frontend. Slot zero and row zero are invalid.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :gui.xmb)

;; Slots 1..3: config path, current path, scratch. 4..8: the builder, xspe's sources, the folder of the build, its last line
;; and the line it is in; 9 and 10: scratch of making.lisp. 11 and 12: a setting's new and old value. 13: the menu's own folder,
;; 14: the file name of the open machine's emulator, 15: the key that the browser chooses a value for. 16..29: labels.
;; 30: a message put together, 31: the name of the file beside the config.
;; 160..671: the arguments of a start, one behind the other.
;; 672..735 formats, 736..767 machines, 768..895 scan queue, 896..1151 game paths.
;; 1152: resolved kit path, 1153: the name of its machine, 1154: launch handoff path, 1155: launch handoff payload.
;; KEY-SLOTS and VALUE-SLOTS: the settings. FILE-SLOTS: the file of them (MAX-ENTRIES pairs of at most two slots each).
(defconstant slot-size 1024)
(defconstant max-entries 256)
(defconstant max-names 8192 "a folder's names in the browser, as in the C menu")
(defconstant argv-slot 160)
(defconstant argv-room #x80000)
(defconstant key-slots 1156)
(defconstant value-slots 1412)
(defconstant file-slots 1668)
(defconstant run-name-slot 2180 "the name of the game that runs")
(defconstant run-part-slot 2181 "the line that it is in")
(defconstant root-slot 2182 "the folder that the browser began with")
(defconstant total-slots 2183)
(defconstant max-folders 64)
(defconstant config-limit 524288)

(defstruct (xmb (:conc-name ui-))
  (base 0 :type u32) (root 0 :type u32) (length 0 :type u32)
  (category 1 :type u32) (panel 0 :type u32) (row 1 :type u32)
  (cursor (make-array 17 :element-type 'u32 :initial-element 1) :type (simple-array u32 (17))) ; by the category's number + 1
  (open 0 :type u32) (dialog 0 :type u32) (dialog-row 0 :type u32) (dialog-arg 0 :type u32) (changes 0 :type u32)
  (ed-act 0 :type u32) (ed-arg 0 :type u32) (ed-val 0 :type s32)
  (all 0 :type u32)                     ; 1: a group shows every machine, 0: those whose games the library lists
  (mode 0 :type u32) (mine 0 :type u32) ; the open machine's mode, and N when it is the user's own mine.N
  (pick 0 :type u32) (pick-act 0 :type u32) (pick-arg 0 :type u32) (launch-mode 3 :type u32)
  (from (make-array 257 :element-type 'u32 :initial-element 0) :type (simple-array u32 (257))) ; the folder of a game
  (entries 0 :type u32) (folders 0 :type u32) (keys 0 :type u32)
  (games 0 :type u32) (machines 0 :type u32) (queued 0 :type u32) (queue-of 0 :type u32)
  (formats (make-array 65 :element-type 'u32 :initial-element 0) :type (simple-array u32 (65)))
  (depth (make-array 129 :element-type 'u32 :initial-element 0) :type (simple-array u32 (129)))
  (mask (make-array 257 :element-type 'u32 :initial-element 0) :type (simple-array u32 (257)))
  (name (make-array 257 :element-type 'u32 :initial-element 0) :type (simple-array u32 (257)))
  (status 0 :type u32) (said 0 :type u64) (writable 0 :type u32) ; since when the message stands
  (previous 0 :type u32) (touch 0 :type u32) (quit 0 :type u32)
  (press-x 0 :type u32) (press-y 0 :type u32) (drag 0 :type u32) (dragged 0 :type s32) ; a pointer that is down (main.lisp)
  (pad (make-array 6 :element-type 'u32 :initial-element 0) :type (simple-array u32 (6)))
  (launch-pending 0 :type u32) (launch-game 0 :type u32) (launch-machine 0 :type u32)
  (launch-argv-len 0 :type u32) (launch-exec 0 :type u32) (launch-code 0 :type s32))

(defun slot-address (ui i)
  (declare (type xmb ui) (type u32 i))
  (+ (ui-base ui) (* i slot-size)))

(defmacro label-at (ui i text)
  `(let ((ea (slot-address ,ui ,i)))
     (declare (type u32 ea))
     (mem-write 8 (+ ea (put-literal ea ,text)) 0)))

(defun copy-text (dst src n)
  (declare (type u32 dst src n))
  (guest-move dst src n)
  (mem-write 8 (+ dst n) 0))

(defun same-text (a b)
  (declare (type u32 a b))
  (dotimes (i slot-size 0)
    (let ((c (mem-read 8 (+ a i))))
      (when (/= c (mem-read 8 (+ b i))) (return 0))
      (when (= c 0) (return 1)))))

(defun valid-text (p n key)
  (declare (type u32 p n key))
  (when (>= n slot-size) (return-from valid-text 0))
  (dotimes (i n 1)
    (let ((c (mem-read 8 (+ p i))))
      (when (or (= c 0) (= c 10) (= c 13) (and (= key 1) (= c 61))) (return 0)))))

(defun config-index (ui key)
  (declare (type xmb ui) (type u32 key))
  (dotimes (i (ui-keys ui) 0)
    (when (= 1 (same-text key (slot-address ui (+ key-slots i)))) (return (+ i 1)))))

(defun config-get (ui key)
  "NUL-terminated key in staging memory -> value address or zero."
  (declare (type xmb ui) (type u32 key))
  (let ((i (config-index ui key)))
    (if (= i 0) 0 (slot-address ui (+ value-slots -1 i)))))

(defun config-put (ui key value)
  (declare (type xmb ui) (type u32 key value))
  (let ((k (cstr-len key slot-size)) (v (cstr-len value slot-size)) (i (config-index ui key)))
    (declare (type u32 k v i))
    (when (or (= k 0) (= 0 (valid-text key k 1)) (= 0 (valid-text value v 0)))
      (return-from config-put 0))
    (when (= i 0)
      (when (>= (ui-keys ui) max-entries) (return-from config-put 0))
      (setq i (+ 1 (ui-keys ui)))
      (setf (ui-keys ui) i)
      (copy-text (slot-address ui (+ key-slots -1 i)) key k))
    (copy-text (slot-address ui (+ value-slots -1 i)) value v)
    1))

(defun folder-key (ui i)
  ;; One-based in memory, zero-based in xspe.conf.
  (declare (type xmb ui) (type u32 i))
  (let ((p (slot-address ui 3)) (n (- i 1)))
    (declare (type u32 p n))
    (put-literal p "games.")
    (when (>= n 10) (mem-write 8 (+ p 6) (+ 48 (floor n 10))))
    (mem-write 8 (+ p (if (< n 10) 6 7)) (+ 48 (mod n 10)))
    (mem-write 8 (+ p (if (< n 10) 7 8)) 0)
    p))

(defun folder-at (ui i)
  (declare (type xmb ui) (type u32 i))
  (if (or (= i 0) (> i max-folders)) 0 (config-get ui (folder-key ui i))))

(defun parse-config (ui size)
  (declare (type xmb ui) (type u32 size))
  (let ((p (slot-address ui file-slots)) (i 0))
    (declare (type u32 p i))
    (loop while (< i size) do
      (let ((start i) (eqpos size))
        (declare (type u32 start eqpos))
        (loop while (and (< i size) (/= 10 (mem-read 8 (+ p i)))) do
          (let ((c (mem-read 8 (+ p i))))
            (when (= c 0) (return-from parse-config 0))
            (when (and (= c 61) (= eqpos size)) (setq eqpos i)))
          (setq i (+ i 1)))
        (mem-write 8 (+ p i) 0)
        (when (and (> i start) (= 13 (mem-read 8 (+ p (- i 1)))))
          (mem-write 8 (+ p (- i 1)) 0))
        (when (< eqpos i)
          (mem-write 8 (+ p eqpos) 0)
          (when (= 0 (config-put ui (+ p start) (+ p eqpos 1))) (return-from parse-config 0)))
        (setq i (+ i 1)))))
  ;; Migrate the old single folder in place.
  (label-at ui 3 "games")
  (let ((old (config-index ui (slot-address ui 3))))
    (when (and (/= old 0) (= 0 (folder-at ui 1)))
      (label-at ui (+ key-slots -1 old) "games.0")))
  (loop while (and (< (ui-folders ui) max-folders) (/= 0 (folder-at ui (+ 1 (ui-folders ui)))))
        do (incf (ui-folders ui)))
  1)

(defconstant whole-n 7 "the bytes of a whole file's last line")

(defun beside-name (ui)
  "the name of the file that the settings are written to first, the configuration's with .new behind it, in slot 31 -> its
   length, 0: too long"
  (declare (type xmb ui))
  (let* ((conf (slot-address ui 1)) (n (cstr-len conf slot-size)) (at (slot-address ui 31)))
    (declare (type u32 conf n at))
    (when (>= (+ n 5) slot-size) (return-from beside-name 0))
    (guest-move at conf n)
    (mem-write 8 (+ at n (put-literal (+ at n) ".new")) 0)
    (+ n 4)))

(defun config-read (ui name n)
  "the N-byte file NAME into the buffer -> its bytes, HOST-FILE-ENOENT, or another number below 0"
  (declare (type xmb ui) (type u32 name n))
  (let ((h (host-file-open name n)))
    (declare (type s32 h))
    (when (< h 0) (return-from config-read h))
    (let* ((fd (wrap 32 h)) (size (host-file-size fd))
           (got (if (and (>= size 0) (< size config-limit)) (host-file-read fd 0 (slot-address ui file-slots) (wrap 32 size)) -1)))
      (declare (type s64 size got))
      (host-file-close fd)
      (if (= got size) (sext 32 (wrap 32 size)) host-file-eio))))

(defun config-load (ui)
  "the settings. A save that was stopped before it was done has left them whole in the file beside: then those, and the
   configuration is written again"
  (declare (type xmb ui))
  (let* ((beside (beside-name ui)) (size (if (= beside 0) -1 (config-read ui (slot-address ui 31) beside)))
         (buf (slot-address ui file-slots)) (p (slot-address ui 1)))
    (declare (type u32 beside buf p) (type s32 size))
    (when (and (>= size whole-n) (bytes= (+ buf (- size whole-n)) "#whole") (= 10 (mem-read 8 (+ buf size -1))))
      (when (= 1 (parse-config ui (wrap 32 size)))
        (setf (ui-writable ui) 1)
        (config-save ui)
        (return-from config-load 1))
      (setf (ui-keys ui) 0 (ui-folders ui) 0))
    (setq size (config-read ui p (cstr-len p slot-size)))
    (cond ((= size host-file-enoent) 1) ((< size 0) 0) (t (parse-config ui (wrap 32 size))))))

;;; why the settings were not written the last time (lists.lisp says it), SAVE-FINE when they were
(defconstant save-fine 0) (defconstant save-unread 1) (defconstant save-no-beside 2) (defconstant save-no-room 3)
(defconstant save-no-file 4) (defconstant save-long 5)
(declaim (type u32 *save-end* *save-said*))
(defparameter *save-end* 0)
(defparameter *save-said* 0 "1 when the messages say it already")

(defun write-whole (name n buf size)
  "the SIZE bytes at BUF as the N-byte file NAME -> 1, 0: not all of them, or 2: it can't be made or opened, and is what it was"
  (declare (type u32 name n buf size))
  (let ((h (host-file-create name n)))
    (declare (type s32 h))
    (when (< h 0) (return-from write-whole 2))
    (let ((written (if (= size 0) 0 (host-file-write (wrap 32 h) 0 buf size))))
      (declare (type s64 written))
      ;; (it does not wait for the disk: the menu's window would stand still until a busy one answers, which can take minutes)
      (if (and (= 0 (host-file-close (wrap 32 h))) (= written size)) 1 0))))

(defun config-save (ui)
  "the settings into the file -> 1, or 0: they could not be written, and the file is as it was. A file is emptied before
   it is written, so they go whole into one beside it first, whose last line says so; a disk with no room is found out
   there. (A rename would do it in one step, but a PS3's file system has none over a file that is there.) *SAVE-END* is why"
  (declare (type xmb ui))
  (setq *save-end* (config-write ui))
  (when (= *save-end* save-fine) (setq *save-said* 0))
  (if (= *save-end* save-fine) 1 0))

(defun config-write (ui)
  "CONFIG-SAVE's work -> SAVE-FINE, or why not"
  (declare (type xmb ui))
  (when (= 0 (ui-writable ui)) (return-from config-write save-unread))
  (let ((p (slot-address ui 1)) (buf (slot-address ui file-slots)) (n 0))
    (declare (type u32 p buf n))
    (dotimes (i (ui-keys ui))
      (dotimes (j 2)
        (let* ((src (slot-address ui (+ (if (= j 0) key-slots value-slots) i))) (size (cstr-len src slot-size)))
          (guest-move (+ buf n) src size)
          (setq n (+ n size))
          (mem-write 8 (+ buf n) (if (= j 0) 61 10))
          (setq n (+ n 1)))))
    (when (>= (+ n whole-n) config-limit) (return-from config-write save-long))
    (let ((beside (beside-name ui)) (name (slot-address ui 31)))
      (declare (type u32 beside name))
      (put-literal (+ buf n) "#whole")
      (mem-write 8 (+ buf n 6) 10)
      (when (= beside 0) (return-from config-write save-long))
      (let ((done (write-whole name beside buf (+ n whole-n))))
        (declare (type u32 done))
        (when (= done 2) (return-from config-write save-no-beside))
        ;; (what is there of it goes, on a disk that has no room for it)
        (when (= done 0) (write-whole name beside buf 0) (return-from config-write save-no-room))
        (setq done (write-whole p (cstr-len p slot-size) buf n))
        ;; the file was emptied and the disk was full only then: the one beside it has them all, and the next menu reads that
        (when (= done 0) (return-from config-write save-fine))
        (write-whole name beside buf 0)
        (if (= done 2) save-no-file save-fine)))))
