;;;; One staging allocation per frontend. Slot zero and row zero are invalid.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :gui.xmb)

;; Slots 1..3: config path, current path, scratch. 4..8: the builder, xspe's sources, the folder of the build, its last line
;; and the line it is in; 9 and 10: scratch of making.lisp. 11 and 12: a setting's new and old value. 13: the menu's own folder,
;; 14: the file name of the open machine's emulator, 15: the key that the browser chooses a value for. 16..29: labels.
;; 30: a message put together, 31: the name of the file beside the config.
;; 160..671: the arguments of a start, one behind the other.
;; 672..735 formats, 736..767 machines, 768 the path of the game that starts. 769 a folder that is looked for again. (770..1151 are free: the games are in scan.lisp.)
;; 1152: resolved kit path, 1153: the name of its machine, 1154: launch handoff path, 1155: launch handoff payload.
;; KEY-SLOTS and VALUE-SLOTS: the settings. FILE-SLOTS: the file of them (MAX-ENTRIES pairs of at most two slots each).
(defconstant slot-size 1024)
(defconstant max-entries 256)
(defconstant max-names 8192 "a folder's names in the browser, as in the C menu")
(defconstant argv-slot 160)
(defconstant start-path-slot 768 "the path of the game that starts, which is also said")
(defconstant argv-room #x80000)
(defconstant key-slots 1156)
(defconstant value-slots 1412)
(defconstant file-slots 1668)
(defconstant run-name-slot 2180 "the name of the game that runs")
(defconstant run-part-slot 2181 "the line that it is in")
(defconstant root-slot 2182 "the folder that the browser began with")
(defconstant sync-part-slot 2184 "the line that the sources' child is in")
(defconstant sync-head-slot 2185 "the sources' commit")
(defconstant sync-words-slot 2186 "how the last update ended")
(defconstant sync-text-slot 2187 "the stage of the one that runs, or a name")
(defconstant sync-folder-slot 2188 "where the builder would put them")
(defconstant sync-branch-slot 2189)
(defconstant total-slots 2190)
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
  (entries 0 :type u32) (folders 0 :type u32) (keys 0 :type u32)
  (games 0 :type u32) (machines 0 :type u32)
  (formats (make-array 65 :element-type 'u32 :initial-element 0) :type (simple-array u32 (65)))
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

;;; What the settings' file had when it was last read or written, each setting as two sums of its text. The C menu has the same file,
;;; and either may be open twice: before a save the file is read again, and what somebody else changed in it meanwhile is taken
;;; over, but for what was changed here too (CONFIG-MERGE).
(declaim (type (simple-array u64 (257)) *base-key* *base-value*) (type u32 *base-n* *file-size* *merged*) (type u64 *file-sum*))
(defparameter *base-key* (make-array 257 :element-type 'u64 :initial-element 0))
(defparameter *base-value* (make-array 257 :element-type 'u64 :initial-element 0))
(defparameter *base-n* 0)
(defparameter *file-sum* 0)
(defparameter *file-size* 0)
(defparameter *merged* 0 "1 when others' changes came in, which the lists do not show yet (lists.lisp)")

(defun bytes-sum (p n)
  "a sum of the N bytes at P (FNV-1a)"
  (declare (type u32 p n))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (dotimes (i n h) (setq h (wrap 64 (* (logxor h (mem-read 8 (+ p i))) #x100000001B3))))))
(defun text-sum (p) (declare (type u32 p)) (bytes-sum p (cstr-len p config-limit)))

(defun base-take (ui)
  "the settings as they are now are what the file has"
  (declare (type xmb ui))
  (setq *base-n* (ui-keys ui))
  (dotimes (i (ui-keys ui))
    (setf (aref *base-key* i) (text-sum (slot-address ui (+ key-slots i)))
          (aref *base-value* i) (text-sum (slot-address ui (+ value-slots i)))))
  nil)

(defun base-index (sum)
  "where the setting whose name has the SUM is among those of the file, from 1, or 0"
  (declare (type u64 sum))
  (dotimes (i *base-n* 0) (when (= sum (aref *base-key* i)) (return (+ i 1)))))

(defmacro do-settings ((key value ui size) &body body)
  "BODY for each line of the SIZE bytes in the file's buffer, with its KEY and its VALUE as texts -> 1, or 0: a zero is in it"
  (let ((p (gensym)) (i (gensym)) (start (gensym)) (eqpos (gensym)) (c (gensym)) (n (gensym)))
    `(let ((,p (slot-address ,ui file-slots)) (,i 0) (,n ,size))
       (declare (type u32 ,p ,i ,n))
       (block nil
         (loop while (< ,i ,n) do
           (let ((,start ,i) (,eqpos ,n))
             (declare (type u32 ,start ,eqpos))
             (loop while (and (< ,i ,n) (/= 10 (mem-read 8 (+ ,p ,i)))) do
               (let ((,c (mem-read 8 (+ ,p ,i))))
                 (when (= ,c 0) (return-from nil 0))
                 (when (and (= ,c 61) (= ,eqpos ,n)) (setq ,eqpos ,i)))
               (setq ,i (+ ,i 1)))
             (mem-write 8 (+ ,p ,i) 0)
             (when (and (> ,i ,start) (= 13 (mem-read 8 (+ ,p (- ,i 1))))) (mem-write 8 (+ ,p (- ,i 1)) 0))
             (when (< ,eqpos ,i)
               (mem-write 8 (+ ,p ,eqpos) 0)
               (let ((,key (+ ,p ,start)) (,value (+ ,p ,eqpos 1)))
                 (declare (type u32 ,key ,value))
                 ,@body))
             (setq ,i (+ ,i 1))))
         1))))

(defun folders-count (ui)
  "how many folders of games the settings have: games.0 and on"
  (declare (type xmb ui))
  (setf (ui-folders ui) 0)
  (loop while (and (< (ui-folders ui) max-folders) (/= 0 (folder-at ui (+ 1 (ui-folders ui)))))
        do (incf (ui-folders ui)))
  nil)

(defun parse-config (ui size)
  (declare (type xmb ui) (type u32 size))
  (setq *file-size* size *file-sum* (bytes-sum (slot-address ui file-slots) size))
  (when (= 0 (do-settings (key value ui size) (when (= 0 (config-put ui key value)) (return-from parse-config 0))))
    (return-from parse-config 0))
  (base-take ui)
  ;; Migrate the old single folder in place.
  (label-at ui 3 "games")
  (let ((old (config-index ui (slot-address ui 3))))
    (when (and (/= old 0) (= 0 (folder-at ui 1)))
      (label-at ui (+ key-slots -1 old) "games.0")))
  (folders-count ui)
  1)

(defun key-drop (ui i)
  "the I-th setting, from 0, goes, and those behind it move up"
  (declare (type xmb ui) (type u32 i))
  (loop for k from (+ i 1) below (ui-keys ui) do
    (macrolet ((up (slots)
                 `(let ((from (slot-address ui (+ ,slots k))))
                    (declare (type u32 from))
                    (copy-text (slot-address ui (+ ,slots -1 k)) from (cstr-len from slot-size)))))
      (up key-slots) (up value-slots)))
  (setf (ui-keys ui) (- (ui-keys ui) 1))
  nil)

(defconstant whole-n 7 "the bytes of a whole file's last line")

(defun beside-name (ui was)
  "the name of the file that the settings are written to first, the configuration's with .new behind it, or with WAS 1 of the one
   that keeps what was in it, with .was, in slot 31 -> its length, 0: too long"
  (declare (type xmb ui) (type u32 was))
  (let* ((conf (slot-address ui 1)) (n (cstr-len conf slot-size)) (at (slot-address ui 31)))
    (declare (type u32 conf n at))
    (when (>= (+ n 5) slot-size) (return-from beside-name 0))
    (guest-move at conf n)
    (mem-write 8 (+ at n (if (= was 1) (put-literal (+ at n) ".was") (put-literal (+ at n) ".new"))) 0)
    (+ n 4)))

(defconstant read-long -20 "a file of more bytes than the buffer has")
(defun config-read (ui name n)
  "the N-byte file NAME into the buffer -> its bytes, HOST-FILE-ENOENT, READ-LONG, or another number below 0"
  (declare (type xmb ui) (type u32 name n))
  (let ((h (host-file-open name n)))
    (declare (type s32 h))
    (when (< h 0) (return-from config-read h))
    (let* ((fd (wrap 32 h)) (size (host-file-size fd))
           (got (if (and (>= size 0) (< size config-limit)) (host-file-read fd 0 (slot-address ui file-slots) (wrap 32 size)) -1)))
      (declare (type s64 size got))
      (host-file-close fd)
      (cond ((= got size) (sext 32 (wrap 32 size))) ((>= size config-limit) read-long) (t host-file-eio)))))

;;; why the settings were not written the last time (lists.lisp says it), SAVE-FINE when they were
(defconstant save-fine 0) (defconstant save-unread 1) (defconstant save-no-beside 2) (defconstant save-no-room 3)
(defconstant save-no-file 4) (defconstant save-long 5)
;; what another program put into the file is more than there is room for here, or is no setting: it stays as it is
(defconstant save-theirs-long 6) (defconstant save-theirs-many 7) (defconstant save-theirs-odd 8)
(declaim (type u32 *save-end* *save-said* *save-over*))
(defparameter *save-end* 0)
(defparameter *save-over* 0 "how many bytes or settings those are")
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

;;; what the file has when it is read again: each setting's two sums, and where its name and its value are in the buffer
(declaim (type (simple-array u64 (257)) *now-key* *now-value*) (type (simple-array u32 (257)) *now-at* *now-value-at*)
         (type u32 *now-n* *cut* *cut-say* *cut-size* *cut-had* *cut-kept*))
(defparameter *now-key* (make-array 257 :element-type 'u64 :initial-element 0))
(defparameter *now-value* (make-array 257 :element-type 'u64 :initial-element 0))
(defparameter *now-at* (make-array 257 :element-type 'u32 :initial-element 0))
(defparameter *now-value-at* (make-array 257 :element-type 'u32 :initial-element 0))
(defparameter *now-n* 0)
;; another program emptied or cut the file, which holds until a save here (lists.lisp says it once)
(defparameter *cut* 0)
(defparameter *cut-say* 0)
(defparameter *cut-size* 0)
(defparameter *cut-had* 0)
(defparameter *cut-kept* 0 "1 when what was left of it is in the file .was")

(defun now-index (sum)
  "as BASE-INDEX, in what the file has now"
  (declare (type u64 sum))
  (dotimes (i *now-n* 0) (when (= sum (aref *now-key* i)) (return (+ i 1)))))

(defun now-take (ui size)
  "the SIZE bytes in the file's buffer as what the file has now -> SAVE-FINE, or why there is no room for it here"
  (declare (type xmb ui) (type u32 size))
  (setq *now-n* 0 *save-over* 0)
  (do-settings (key value ui size)
    (let ((k (cstr-len key config-limit)) (v (cstr-len value config-limit)))
      (declare (type u32 k v))
      (when (or (>= k slot-size) (>= v slot-size)) (setq *save-over* (max k v)) (return-from now-take save-theirs-long))
      (when (or (= k 0) (= 0 (valid-text key k 1)) (= 0 (valid-text value v 0))) (return-from now-take save-theirs-odd))
      (let* ((sum (bytes-sum key k)) (i (now-index sum)))
        (declare (type u64 sum) (type u32 i))
        (cond ((and (= i 0) (= *now-n* max-entries)) (setq *save-over* (+ *save-over* 1)))
              (t (when (= i 0) (setq *now-n* (+ *now-n* 1) i *now-n*))
                 (setf (aref *now-key* (- i 1)) sum (aref *now-value* (- i 1)) (bytes-sum value v)
                       (aref *now-at* (- i 1)) key (aref *now-value-at* (- i 1)) value))))))
  (when (> *save-over* 0) (setq *save-over* (+ *save-over* *now-n*)) (return-from now-take save-theirs-many))
  save-fine)

(defun gone-there (ui i)
  "whether the I-th setting, from 0, was taken out of the file by others, and not changed here -> 1 or 0"
  (declare (type xmb ui) (type u32 i))
  (let* ((sum (text-sum (slot-address ui (+ key-slots i)))) (base (base-index sum)))
    (declare (type u64 sum) (type u32 base))
    (if (and (/= base 0) (= 0 (now-index sum)) (= (aref *base-value* (- base 1)) (text-sum (slot-address ui (+ value-slots i))))) 1 0)))

(defun file-cut (ui size)
  "whether the SIZE bytes in the file's buffer are what a program leaves that writes the file in place, empties it for that, and
   stops there: less than half of what it had, or a zero in it. Nobody took anything out then -> 1 or 0"
  (declare (type xmb ui) (type u32 size))
  (let ((buf (slot-address ui file-slots)))
    (declare (type u32 buf))
    (if (< (* 2 size) *file-size*) 1 (dotimes (i size 0) (when (= 0 (mem-read 8 (+ buf i))) (return 1))))))

(defun config-merge (ui)
  "what others changed in the file since it was read or written here, into the settings, and then this is what the file has ->
   SAVE-FINE, or why there is no room for it here: then nothing of it is taken over, and the file may not be written.
   Of a file that was cut nothing is taken over either, but the next save writes it. What it had is kept beside it, as .was"
  (declare (type xmb ui))
  (let* ((name (slot-address ui 1)) (buf (slot-address ui file-slots)) (got (config-read ui name (cstr-len name slot-size)))
         (size 0) (sum 0) (new 0) (i 0))
    (declare (type u32 name buf size new i) (type s32 got) (type u64 sum))
    (when (= got read-long) (return-from config-merge save-long))
    (when (< got 0) (return-from config-merge save-fine))
    (setq size (wrap 32 got) sum (bytes-sum buf size))
    (when (and (= size *file-size*) (= sum *file-sum*)) (return-from config-merge save-fine))
    (when (= 1 (file-cut ui size))
      (let ((was (if (= size 0) 0 (beside-name ui 1))))
        (declare (type u32 was))
        (when (= *cut* 0) (setq *cut-say* 1))
        (setq *cut* 1 *cut-size* size *cut-had* *file-size*
              *cut-kept* (if (and (/= was 0) (= 1 (write-whole (slot-address ui 31) was buf size))) 1 0)))
      (return-from config-merge save-fine))
    (let ((end (now-take ui size)))
      (declare (type u32 end))
      (when (/= end save-fine) (return-from config-merge end)))
    ;; new in the file, and not one that was taken out here
    (setq new (ui-keys ui))
    (dotimes (k (ui-keys ui)) (when (= 1 (gone-there ui k)) (setq new (- new 1))))
    (dotimes (k *now-n*)
      (when (and (= 0 (base-index (aref *now-key* k))) (= 0 (config-index ui (aref *now-at* k)))) (setq new (+ new 1))))
    (when (> new max-entries) (setq *save-over* new) (return-from config-merge save-theirs-many))
    (loop while (< i (ui-keys ui)) do
      (if (= 1 (gone-there ui i)) (progn (key-drop ui i) (setq *merged* 1)) (setq i (+ i 1))))
    (dotimes (k *now-n*)
      (let ((mine (config-index ui (aref *now-at* k))) (base (base-index (aref *now-key* k))))
        (declare (type u32 mine base))
        ;; new there, or changed there and the same here as it was in the file
        (when (if (= mine 0)
                  (= base 0)
                  (and (/= base 0) (/= (aref *now-value* k) (aref *base-value* (- base 1)))
                       (= (aref *base-value* (- base 1)) (text-sum (slot-address ui (+ value-slots -1 mine))))))
          (config-put ui (aref *now-at* k) (aref *now-value-at* k))
          (setq *merged* 1))))
    (dotimes (k *now-n*) (setf (aref *base-key* k) (aref *now-key* k) (aref *base-value* k) (aref *now-value* k)))
    (setq *base-n* *now-n* *file-size* size *file-sum* sum))
  save-fine)

(defun config-load (ui)
  "the settings. A save that was stopped before it was done has left them whole in the file beside: then those, and the
   configuration is written again"
  (declare (type xmb ui))
  (let* ((beside (beside-name ui 0)) (size (if (= beside 0) -1 (config-read ui (slot-address ui 31) beside)))
         (buf (slot-address ui file-slots)) (p (slot-address ui 1)))
    (declare (type u32 beside buf p) (type s32 size))
    (when (and (>= size whole-n) (bytes= (+ buf (- size whole-n)) "#whole") (= 10 (mem-read 8 (+ buf size -1))))
      (when (= 1 (parse-config ui (wrap 32 size)))
        (setf (ui-writable ui) 1)
        ;; (what is in the file itself is what the stopped save left of it: nobody's change)
        (config-write ui 0)
        (return-from config-load 1))
      (setf (ui-keys ui) 0 (ui-folders ui) 0))
    (setq size (config-read ui p (cstr-len p slot-size)))
    (cond ((= size host-file-enoent) (setq *base-n* 0 *file-size* 0) 1) ((< size 0) 0) (t (parse-config ui (wrap 32 size))))))

(defun config-save (ui)
  "the settings into the file, with what others changed in it meanwhile -> 1, or 0: they could not be written, and the file is as
   it was. *SAVE-END* is why"
  (declare (type xmb ui))
  (setq *save-end* (config-write ui 1))
  (when (= *save-end* save-fine) (setq *save-said* 0))
  (if (= *save-end* save-fine) 1 0))

(defun config-again (ui)
  "what others changed in the file, before something here goes by the whole of it: the list of the folders, the numbers of the user's
   own machines"
  (declare (type xmb ui))
  (when (= 1 (ui-writable ui)) (config-merge ui) (folders-count ui))
  nil)

(defun config-write (ui merge)
  "CONFIG-SAVE's work, with MERGE 1 after what others changed -> SAVE-FINE, or why not"
  (declare (type xmb ui) (type u32 merge))
  (when (= 0 (ui-writable ui)) (return-from config-write save-unread))
  (when (= merge 1)
    (let ((end (config-merge ui)))
      (declare (type u32 end))
      (when (/= end save-fine) (return-from config-write end))))
  (let* ((p (slot-address ui 1)) (p-n (cstr-len p slot-size)) (buf (slot-address ui file-slots)) (n 0))
    (declare (type u32 p p-n buf n))
    (dotimes (i (ui-keys ui))
      (dotimes (j 2)
        (let* ((src (slot-address ui (+ (if (= j 0) key-slots value-slots) i))) (size (cstr-len src slot-size)))
          (guest-move (+ buf n) src size)
          (setq n (+ n size))
          (mem-write 8 (+ buf n) (if (= j 0) 61 10))
          (setq n (+ n 1)))))
    (when (>= (+ n whole-n) config-limit) (return-from config-write save-long))
    (let* ((r (host-file-replace p p-n buf n))
           (end (cond ((= r 0) save-fine) ((= r -1) save-no-beside) ((= r -2) save-no-file) ((= r -3) (config-write-twice ui n))
                      (t save-no-room))))
      (declare (type s32 r) (type u32 end))
      (when (= end save-fine)
        (setq *file-size* n *file-sum* (bytes-sum buf n) *cut* 0)
        (base-take ui))
      end)))

(defun config-write-twice (ui n)
  "the N bytes of settings in the buffer into the file, on a system that renames nothing over a file that is there. A file is emptied
   before it is written, so they go whole into one beside it first, whose last line says so, and the next menu takes that one when
   this is stopped in between -> as CONFIG-WRITE"
  (declare (type xmb ui) (type u32 n))
  (let ((p (slot-address ui 1)) (buf (slot-address ui file-slots)) (beside (beside-name ui 0)) (name (slot-address ui 31)))
    (declare (type u32 p buf beside name))
    (when (= beside 0) (return-from config-write-twice save-long))
    (put-literal (+ buf n) "#whole")
    (mem-write 8 (+ buf n 6) 10)
    (let ((done (write-whole name beside buf (+ n whole-n))))
      (declare (type u32 done))
      (when (= done 2) (return-from config-write-twice save-no-beside))
      ;; (what is there of it goes, on a disk that has no room for it)
      (when (= done 0) (write-whole name beside buf 0) (return-from config-write-twice save-no-room))
      (setq done (write-whole p (cstr-len p slot-size) buf n))
      ;; the file was emptied and the disk was full only then: the one beside it has them all, and the next menu reads that
      (when (= done 0) (return-from config-write-twice save-fine))
      (write-whole name beside buf 0)
      (if (= done 2) save-no-file save-fine))))
