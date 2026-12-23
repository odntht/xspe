;;;; kits.lisp - the emulators that are here, and the options that each takes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An emulator (a kit) is a file kit.MACHINE[.MODEL][.MODE]: the settings name one with kit.<machine>=PATH, it stands beside
;;;; the menu, or a build put it into the sources' build-kit (making.lisp).
(in-package :gui.xmb)

(declaim (type (simple-array u8 (256)) *kits*))
(defparameter *kits* (make-array 256 :element-type 'u8 :initial-element 0)) ; a machine's: a bit for each mode that has one

(defmacro same-as-kept (k at n)
  "whether the K-th of the catalogue's words is the N bytes at AT"
  (let ((from (gensym)) (i (gensym)))
    `(let ((,from (aref *text-at* ,k)))
       (declare (type u32 ,from))
       (and (= ,n (- (aref *text-at* (+ ,k 1)) ,from))
            (dotimes (,i ,n t) (when (/= (mem-read 8 (+ ,at ,i)) (aref *texts* (+ ,from ,i))) (return nil)))))))

(defun machine-by-name (at n)
  "the machine whose name is the N bytes at AT, MACHINE-TOTAL: none"
  (declare (type u32 at n))
  (dotimes (m machine-total machine-total)
    (when (same-as-kept (+ (* 2 group-count) (* 4 m)) at n) (return m))))

(defun usual-mode (m)
  "the mode that the machine M starts in: the first of its description"
  (declare (type u32 m))
  (let ((b (aref *machine-modes* m))) (cond ((logbitp 0 b) 0) ((logbitp 1 b) 1) (t 2))))

(defun add-mode-name (mode)
  (declare (type u32 mode))
  (cond ((= mode 0) (line-more "hle")) ((= mode 1) (line-more "mle")) (t (line-more "lle")))
  nil)

(defconstant any-mode 3)
(defconstant no-kit #xFFFF)
(defconstant kits-end #xFFFFFFFF)

(defun kit-named (at n)
  "what the name of N bytes at AT says of an emulator, kit.MACHINE[.MODEL][.MODE]: the machine * 4 + the mode, or ANY-MODE when
   it says none; NO-KIT: it is not such a name, or of no machine"
  (declare (type u32 at n))
  (when (or (< n 5) (not (bytes= at "kit."))) (return-from kit-named no-kit))
  (let* ((dot (ending at n)) (tail (- n (min n (+ dot 1)))) (end 4))
    (declare (type u32 dot tail end))
    ;; a system's own ending of its programs
    (when (or (and (= tail 3) (bytes= (+ at dot 1) "exe")) (and (= tail 4) (bytes= (+ at dot 1) "self")))
      (setq n dot dot (ending at n) tail (- n (min n (+ dot 1)))))
    (loop while (and (< end n) (/= 46 (mem-read 8 (+ at end)))) do (setq end (+ end 1)))
    (let ((m (machine-by-name (+ at 4) (- end 4))) (last (+ at dot 1)))
      (declare (type u32 m last))
      (cond ((= m machine-total) no-kit)
            ((or (= end n) (/= tail 3)) (+ (* 4 m) any-mode))
            ((bytes= last "hle") (* 4 m)) ((bytes= last "mle") (+ (* 4 m) 1)) ((bytes= last "lle") (+ (* 4 m) 2))
            (t (+ (* 4 m) any-mode))))))

(defun last-name (at n)
  "where the last name of the N-byte path at AT begins"
  (declare (type u32 at n))
  (dotimes (i n 0) (when (separator (mem-read 8 (+ at (- n i 1)))) (return (- n i)))))

(defun path-join (dst dir n name-at name-n)
  "the N bytes of the folder DIR, a stroke and the name into DST -> the length, 0: too long"
  (declare (type u32 dst dir n name-at name-n))
  (let ((at (if (and (> n 0) (separator (mem-read 8 (+ dir (- n 1))))) n (+ n 1))))
    (declare (type u32 at))
    (when (>= (+ at name-n) slot-size) (return-from path-join 0))
    (guest-move dst dir n)
    (when (> at n) (mem-write 8 (+ dst n) 47))
    (guest-move (+ dst at) name-at name-n)
    (mem-write 8 (+ dst at name-n) 0)
    (+ at name-n)))

(defmacro path-with (ui slot dir n name)
  "the N-byte folder DIR and the literal NAME in SLOT -> the length"
  (let ((at (gensym)))
    `(let ((,at (slot-address ,ui 10)))
       (declare (type u32 ,at))
       (path-join (slot-address ,ui ,slot) ,dir ,n ,at (put-literal ,at ,name)))))

(defun kit-folder (ui place)
  "the folder of the PLACE (from 1) where emulators may be, into slot 13: the menu's own, then those in build-kit -> its length,
   0: that is no folder, KITS-END: there are no more"
  (declare (type xmb ui) (type u32 place))
  (let ((dir (slot-address ui 13)) (tree (slot-address ui 5)))
    (declare (type u32 dir tree))
    (when (= place 1)
      (let ((n (host-self-dir dir 512))) (declare (type s32 n)) (return-from kit-folder (if (or (<= n 0) (>= n 512)) 0 (wrap 32 n)))))
    (when (= 0 (mem-read 8 tree)) (return-from kit-folder kits-end))
    (let* ((n (path-with ui 13 tree (cstr-len tree slot-size) "build-kit")) (name (slot-address ui 9)) (r -1))
      (declare (type u32 n name) (type s32 r))
      (when (> n 0) (setq r (host-file-dirent dir n (- place 2) name slot-size)))
      (when (< r 0) (return-from kit-folder kits-end))
      (let ((k (ldb (byte 16 0) r)))
        (declare (type u32 k))
        (if (or (not (logbitp 16 r)) (>= k slot-size) (= 46 (mem-read 8 name)) (>= (+ n k 1) slot-size))
            0
            (progn (mem-write 8 (+ dir n) 47)
                   (copy-text (+ dir n 1) name k)
                   (+ n k 1)))))))

(defun kit-at (ui place n i)
  "the I-th entry of a place that may have emulators, its path into slot 1152: the settings' kit.<machine>=PATH for the place 0,
   else a file in the N-byte folder in slot 13 -> as KIT-NAMED, or KITS-END behind the last"
  (declare (type xmb ui) (type u32 place n i))
  (let ((dst (slot-address ui 1152)) (dir (slot-address ui 13)))
    (declare (type u32 dst dir))
    (when (= place 0)
      (when (>= i (ui-keys ui)) (return-from kit-at kits-end))
      (let ((key (slot-address ui (+ key-slots i))) (path (slot-address ui (+ value-slots i))))
        (declare (type u32 key path))
        (let ((k (kit-named key (cstr-len key slot-size))) (n (cstr-len path slot-size)))
          (declare (type u32 k n))
          (when (or (= k no-kit) (= n 0)) (return-from kit-at no-kit))
          (copy-text dst path n)
          (let* ((from (last-name path n)) (said (kit-named (+ path from) (- n from))))
            (declare (type u32 from said))
            (return-from kit-at (if (= said no-kit) k (+ (* 4 (ash k -2)) (logand said 3))))))))
    (when (= n 0) (return-from kit-at kits-end))
    (let ((at (if (separator (mem-read 8 (+ dir (- n 1)))) n (+ n 1))))
      (declare (type u32 at))
      (guest-move dst dir n)
      (when (> at n) (mem-write 8 (+ dst n) 47))
      (let* ((r (host-file-dirent dir n i (+ dst at) (- slot-size at))) (len (ldb (byte 16 0) r)))
        (declare (type s32 r) (type u32 len))
        (cond ((< r 0) kits-end)
              ((or (logbitp 16 r) (>= (+ at len) slot-size)) no-kit)
              (t (mem-write 8 (+ dst at len) 0)
                 (kit-named (+ dst at) len)))))))

(defmacro do-kits ((ui k place) &body body)
  "BODY for each file that may be an emulator, K as KIT-AT has it, the path in slot 1152; PLACE 0: the settings name it"
  (let ((i (gensym)) (n (gensym)))
    `(let ((,i 0) (,k 0) (,place 0) (,n 0))
       (declare (type u32 ,i ,k ,place ,n))
       (loop while (/= ,n kits-end) do
         (setq ,k 0 ,i 0)
         (loop while (/= ,k kits-end) do
           (setq ,k (kit-at ,ui ,place ,n ,i) ,i (+ ,i 1))
           (when (and (/= ,k no-kit) (/= ,k kits-end)) ,@body))
         (setq ,place (+ ,place 1) ,n (kit-folder ,ui ,place))))))

(declaim (type u32 *kits-asked*))
(defparameter *kits-asked* 1)           ; 0: a test says itself which emulators there are

(defun kits-again (ui)
  "asked again when a machine's page opens: one may have been made meanwhile, here or in the C menu, or be gone"
  (declare (type xmb ui))
  (when (= 1 *kits-asked*)
    (builder-find ui)
    (kits-find ui))
  nil)

(defun kits-find (ui)
  "which machines have an emulator here, and in which modes"
  (declare (type xmb ui))
  (dotimes (m machine-total) (setf (aref *kits* m) 0))
  (do-kits (ui k place)
    (let ((path (slot-address ui 1152)) (m (ash k -2)))
      (declare (type u32 path m))
      (when (= 1 (host-file-exec-p path (cstr-len path slot-size)))
        (setf (aref *kits* m)
              (logior (aref *kits* m) (ash 1 (if (= any-mode (logand k 3)) (usual-mode m) (logand k 3))))))))
  (mem-write 8 (slot-address ui 1152) 0)
  nil)

(defun kit-path (ui m mode)
  "the emulator of the machine M in MODE, or in ANY-MODE, into slot 1152 -> its mode, or NO-KIT: none is here. The settings'
   own comes first, then the others by their modes, those beside the menu before a build's"
  (declare (type xmb ui) (type u32 m mode))
  (dotimes (turn 4 no-kit)
    (do-kits (ui k place)
      (when (= m (ash k -2))
        (let ((has (if (= any-mode (logand k 3)) (usual-mode m) (logand k 3))) (path (slot-address ui 1152)))
          (declare (type u32 has path))
          (when (and (or (= mode any-mode) (= mode has))
                     (if (= turn 0)
                         (= place 0)
                         (and (> place 0) (= has (- turn 1)) (= 1 (host-file-exec-p path (cstr-len path slot-size))))))
            (return-from kit-path has)))))))

;;; ---- a machine's options -------------------------------------------------------------------

(defmacro option-text (o f)
  "to the line: the option O's name (F 0), what it is (1), the switch that a build needs for it (2), a card's option (3)"
  `(add-kept (+ (* 4 ,o) ,f) *option-texts* *option-at*))
(defmacro option-number (o i) "the I-th of the option O's numbers" `(aref *option-numbers* (+ (aref *option-first* ,o) ,i)))

(defun option-shown (o mode)
  "1 when the option O is one of a build's in MODE, or of no build without a switch"
  (declare (type u32 o mode))
  (if (and (or (= 0 (aref *option-needs* o)) (logbitp mode (aref *option-needs* o)))
           (or (= 0 (aref *option-modes* o)) (logbitp mode (aref *option-modes* o))))
      1 0))

(declaim (type (simple-array u8 (1024)) *option-open*))
(defparameter *option-open* (make-array 1024 :element-type 'u8 :initial-element 0)) ; 1: the emulator has the option's switch

(defun switches-read (ui m here)
  "which of the machine M's options that need a switch the emulator in slot 1152 was built with, none of them when HERE is 0. A
   build says its switches in gen/build.lisp beside the emulator, (build :features (:hle ...)), which the C menu reads too; one
   that is somewhere else does not say, and counts as having none"
  (declare (type xmb ui) (type u32 m here))
  (loop for o from (aref *option-from* m) below (aref *option-from* (+ m 1)) do (setf (aref *option-open* o) 0))
  (when (= here 0) (return-from switches-read nil))
  (let* ((path (slot-address ui 1152)) (from (last-name path (cstr-len path slot-size))) (name (slot-address ui 10))
         (text (slot-address ui file-slots)) (n 0) (at 0))
    (declare (type u32 path from name text n at))
    (when (>= (+ from 16) slot-size) (return-from switches-read nil))
    (guest-move name path from)
    (let ((h (host-file-open name (+ from (put-literal (+ name from) "gen/build.lisp")))))
      (declare (type s32 h))
      (when (< h 0) (return-from switches-read nil))
      (let ((got (host-file-read (wrap 32 h) 0 text (- config-limit 1))))
        (declare (type s64 got))
        (host-file-close (wrap 32 h))
        (setq n (wrap 32 (max 0 got)))
        (mem-write 8 (+ text n) 0)))
    ;; the list, in a line that is no comment
    (loop while (< at n) do
      (let ((comment (= 59 (mem-read 8 (+ text at)))) (word 0))
        (declare (type u32 word))
        (loop while (and (< at n) (/= 10 (mem-read 8 (+ text at)))) do
          (when (and (not comment) (= word 0) (= 58 (mem-read 8 (+ text at))) (bytes= (+ text at) ":features (")) (setq word 1 at (+ at 10)))
          (when (= word 1)
            (cond ((= 41 (mem-read 8 (+ text at))) (setq word 2))
                  ((= 58 (mem-read 8 (+ text at))) (switch-here (+ text at 1) m))))
          (setq at (+ at 1)))
        (setq at (+ at 1)))))
  nil)

(defun switch-here (at m)
  "the emulator has the switch whose name begins at AT: the machine M's options that need it are open"
  (declare (type u32 at m))
  (loop for o from (aref *option-from* m) below (aref *option-from* (+ m 1)) do
    (let* ((from (aref *option-at* (+ (* 4 o) 2))) (n (- (aref *option-at* (+ (* 4 o) 3)) from)))
      (declare (type u32 from n))
      (when (and (> n 0) (dotimes (i n t) (when (/= (mem-read 8 (+ at i)) (aref *option-texts* (+ from i))) (return nil))))
        (let ((c (mem-read 8 (+ at n)))) (when (or (<= c 32) (= c 41)) (setf (aref *option-open* o) 1))))))
  nil)

(defun option-here (o mode)
  "1 when an emulator in MODE takes the option O: its build has it, or it was built with the switch for it"
  (declare (type u32 o mode))
  (if (or (logbitp mode (aref *option-modes* o)) (and (= 0 (aref *option-modes* o)) (= 1 (aref *option-open* o)))) 1 0))

(defun option-held (m mode at n)
  "1 when the option whose name is the N bytes at AT is one of the machine M that its emulator in MODE does not take: it would
   end at once with \"unknown option\". One that no description names is the user's own affair and not held back"
  (declare (type u32 m mode at n))
  (loop for o from (aref *option-from* m) below (aref *option-from* (+ m 1)) do
    (let ((from (aref *option-at* (* 4 o))))
      (declare (type u32 from))
      (when (and (= n (- (aref *option-at* (+ (* 4 o) 1)) from))
                 (dotimes (i n t) (when (/= (mem-read 8 (+ at i)) (aref *option-texts* (+ from i))) (return nil))))
        (return-from option-held (- 1 (option-here o mode))))))
  0)

(defun add-owner (ui m)
  "to the line: whose choices these are, the machine M, or the user's own that is open, as M~N"
  (declare (type xmb ui) (type u32 m))
  (machine-text m 0)
  (when (> (ui-mine ui) 0) (add-code 126) (add-number (ui-mine ui)))
  nil)

(defmacro key-of (ui m mode &rest parts)
  "the settings' key opt.<owner>.<mode>.PARTS, in slot 3"
  `(progn (line-parts "opt." (add-owner ,ui ,m) "." (add-mode-name ,mode) "." ,@parts)
          (copy-text (slot-address ,ui 3) *line* *line-n*)
          (slot-address ,ui 3)))

(defun option-key (ui m mode o)
  "the settings' key of the machine M's option O in MODE, in slot 3"
  (declare (type xmb ui) (type u32 m mode o))
  (key-of ui m mode (option-text o 0)))

(defun option-value (ui o)
  "the chosen value of the open machine's option O in the chosen mode, 0: none"
  (declare (type xmb ui) (type u32 o))
  (config-get ui (option-key ui (ui-open ui) (ui-mode ui) o)))

(defun option-lacking (ui m mode)
  "the first file that the machine M needs in MODE and that nobody chose, or OPTION-TOTAL"
  (declare (type xmb ui) (type u32 m mode))
  (loop for o from (aref *option-from* m) below (aref *option-from* (+ m 1)) do
    (when (and (<= (aref *option-kind* o) option-either) (logbitp mode (aref *option-needs* o))
               (logbitp mode (aref *option-modes* o)) (= 0 (config-get ui (option-key ui m mode o))))
      (return-from option-lacking o)))
  option-total)

