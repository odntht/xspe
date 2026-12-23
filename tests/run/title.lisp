;;;; title.lisp - tests of a window's title (src/run/machine.lisp): the build's words, the frames a second, the host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; "ps3-cell-hle (50 FPS) - paced, host threads, 954cab1, FreeBSD 15.0
;;;; clang 22.1.8, <the Vulkan device>, gpu ga104, cpu znver4": the machine,
;;;; its main CPU's model where the machine names one and the mode, as the
;;;; build model has them; the frames shown in the last second; after the
;;;; hyphen the run's time and its guest threads' scheduler (a run's first
;;;; line has them), the checkout's commit, the host's system and C compiler
;;;; with their versions, the Vulkan device's name, and the GPU and CPU cost
;;;; models the build selected. No "kit". A title bar often shows 32
;;;; characters or so, so the first part, to its closing bracket, fits in
;;;; 32 with three digits of frames.
;;;; After the first hyphen, the game's ID when the machine knows one
;;;; (MACHINE-TITLE-ID; a made-up one here), and nothing, no hyphen, when it
;;;; does not; TITLE-BOOT-SERIAL makes a PS1 or PS2 disc's serial of its
;;;; boot file's name (made-up names here).
;;;; The test runs in each machine's build with that build's words; what it
;;;; prints names none of them, so its golden output is every machine's. A
;;;; ps2 build's title and a ps3 build's are spelt out whole below, but for
;;;; what the build's host gives (its versions, its cost models). The
;;;; commit and the device are the reference platform's here.

(in-package :run)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

;; the guest threads' scheduler as a machine with host threads decides it (the PS3's main.lisp)
(defun machine-deterministic-p () (or (= *opt-deterministic* 1) (not (build-has :threads-host))))

;; the game's ID as a machine says it: the serial of the boot file name at #x1000 of *TEST-ID* bytes, none at 0
(defvar *test-id* 0)
(defun machine-title-id () (if (= *test-id* 0) nil (title-boot-serial #x1000 *test-id*)))

(defun capture-title (fn)
  "call FN and return (its result, the characters it wrote to the title)"
  (setq present::*ref-title-chars* nil)
  (let* ((r (funcall fn)) (written (coerce (reverse present::*ref-title-chars*) 'string)))
    (setq present::*ref-title-chars* nil)
    (list r written)))

(defun put-bytes (ea s)
  (loop for c across s for k from 0 do (mem-write 8 (+ ea k) (char-code c))))

(defun build-sfo (ea key val)
  "write a minimal one-entry SFO at EA with KEY -> VAL -> its byte size"
  (let* ((koff 36) (klen (+ (length key) 1)) (doff (+ koff klen)) (vlen (+ (length val) 1)))
    (mem-write 32 ea #x46535000 :le)
    (mem-write 32 (+ ea 4) #x00000101 :le)
    (mem-write 32 (+ ea 8) koff :le)
    (mem-write 32 (+ ea 12) doff :le)
    (mem-write 32 (+ ea 16) 1 :le)
    (mem-write 16 (+ ea 20) 0 :le)
    (mem-write 16 (+ ea 22) #x0204 :le)
    (mem-write 32 (+ ea 24) vlen :le)
    (mem-write 32 (+ ea 28) vlen :le)
    (mem-write 32 (+ ea 32) 0 :le)
    (put-bytes (+ ea koff) key)
    (mem-write 8 (+ ea koff (length key)) 0)
    (put-bytes (+ ea doff) val)
    (mem-write 8 (+ ea doff (length val)) 0)
    (+ doff vlen)))

(defun serial-of (name)
  "NAME at #x1000 as a boot file's name -> (TITLE-BOOT-SERIAL's answer, what it wrote to the title)"
  (put-bytes #x1000 name)
  (capture-title (lambda () (title-boot-serial #x1000 (length name)))))

(defun title-of (fps)
  "the title RUN-TITLE writes for FPS, as the window takes it"
  (run-title fps)
  present:*ref-title*)

(defun title-main ()
  (let* ((machine (string-downcase (symbol-name (build-value :machine :none))))
         (cpu (build-value :cpu nil))
         (mode (string-downcase (symbol-name (build-value :mode :none))))
         (words (if cpu (format nil "~A-~(~A~)-~A" machine cpu mode) (format nil "~A-~A" machine mode)))
         (host (getf (find-model 'core::host-words) :words))
         (cost (build-cost-words))
         (threads (if (build-has :threads-host) "host threads" "deterministic scheduler"))
         (tail (format nil "paced, ~A, 0000000, ~A, the reference device~A" threads host cost)))
    (check "the build names the machine, the mode and the host" (list (string= machine "none") (string= mode "none") (stringp host))
           '(nil nil t))
    ;; a kept plan search is named by what ctil read before it, the build model too: with a kernel's version in it, two
    ;; machines share no plan
    (check "the build model says nothing of the kernel's or the compiler's version" (build-value :host nil) nil)
    (check "the words: the machine, its CPU's model where it names one, the mode" (build-title-words) words)
    (check "the title at 50 frames a second: the run's time and scheduler, the commit, the host, the device, the cost models"
           (title-of 50) (format nil "~A (50 FPS) - ~A" words tail))
    ;; whole, for the two machines the request names: what the host gives is the build's
    (check "a ps2 build's title and a ps3 build's, whole"
           (title-of 50)
           (cond ((string= machine "ps2")
                  (format nil "ps2-r5900-hle (50 FPS) - paced, deterministic scheduler, 0000000, ~A, the reference device~A" host cost))
                 ((string= machine "ps3")
                  (format nil "ps3-cell-~A (50 FPS) - paced, host threads, 0000000, ~A, the reference device~A" mode host cost))
                 (t (title-of 50))))
    (check "the cost models' words: none, or each after its comma"
           (or (string= cost "") (and (char= (char cost 0) #\,) (or (search "gpu " cost) (search "cpu " cost)) t)) t)
    (setq *opt-deterministic* 1)
    (check "a deterministic run says so, and its scheduler"
           (title-of 50) (format nil "~A (50 FPS) - deterministic, deterministic scheduler, 0000000, ~A, the reference device~A" words host cost))
    (setq *opt-deterministic* 0)
    (check "it does not say kit" (search "kit" (title-of 50)) nil)
    (check "the first part fits in 32 characters with three digits of frames"
           (<= (+ 1 (position #\) (title-of 999))) 32) t)
    (check "the frames: none, one digit, four, the largest"
           (list (subseq (title-of 0) (length words)) (subseq (title-of 7) (length words) (+ (length words) 8))
                 (subseq (title-of 1000) (length words) (+ (length words) 11))
                 (subseq (title-of 4294967295) (length words) (+ (length words) 17)))
           (list (format nil " (0 FPS) - ~A" tail) " (7 FPS)" " (1000 FPS)" " (4294967295 FPS)"))
    (check "a title is whole each time: the one before leaves nothing in it" (title-of 50) (format nil "~A (50 FPS) - ~A" words tail))
    ;; the game's ID after the first hyphen: a boot file's serial (made-up names), none for a name of another form
    (check "a PS2 disc's boot file: ABCD-12345" (serial-of "cdrom0:\\ABCD_123.45;1") '(t "ABCD-12345"))
    (check "a PS1 disc's, without a version: WXYZ-00101" (serial-of "cdrom:WXYZ_001.01") '(t "WXYZ-00101"))
    (check "a name of another form: nothing" (list (serial-of "cdrom:\\PSX.EXE;1") (serial-of "host/game.elf"))
           '((nil "") (nil "")))
    (serial-of "cdrom0:\\ABCD_123.45;1")
    (setq *test-id* 21)
    (check "with an ID: it after the first hyphen, then the rest"
           (title-of 50) (format nil "~A (50 FPS) - ABCD-12345 - ~A" words tail))
    (setq *test-id* 0)
    (check "without one: no hyphen for it" (title-of 50) (format nil "~A (50 FPS) - ~A" words tail))
    ;; other machines' ID helpers: hex title IDs, 4-byte word codes, trimmed ASCII bytes, SFO and param.json
    (check "title-hex: 16-digit, 8-digit, and zero"
           (list (capture-title (lambda () (title-hex #x0100ABCDEF012345 16)))
                 (capture-title (lambda () (title-hex #x41420001 8)))
                 (capture-title (lambda () (title-hex 0 16))))
           '((t "0100ABCDEF012345") (t "41420001") (nil "")))
    (check "title-word-code: four printable bytes, space or control rejected"
           (list (capture-title (lambda () (title-word-code #x44434241)))
                 (capture-title (lambda () (title-word-code #x20434241)))
                 (capture-title (lambda () (title-word-code 0))))
           '((t "ABCD") (nil "") (nil "")))
    (put-bytes #x1200 "  GM 00000000-00  ")
    (put-bytes #x1240 "    ")
    (mem-write 8 #x1260 #x41)
    (mem-write 8 #x1261 7)
    (check "title-bytes: trims spaces, rejects blanks and control bytes"
           (list (capture-title (lambda () (title-bytes #x1200 18)))
                 (capture-title (lambda () (title-bytes #x1240 4)))
                 (capture-title (lambda () (title-bytes #x1260 2))))
           '((t "GM 00000000-00") (nil "") (nil "")))
    (let ((s1 (build-sfo #x1300 "TITLE_ID" "ZZZZ00001"))
          (s2 (build-sfo #x1400 "DISC_ID" "YYYY99999")))
      (check "title-sfo-id: TITLE_ID, DISC_ID, wrong key and truncated"
             (list (capture-title (lambda () (title-sfo-id #x1300 s1 0)))
                   (capture-title (lambda () (title-sfo-id #x1400 s2 1)))
                   (capture-title (lambda () (title-sfo-id #x1300 s1 1)))
                   (capture-title (lambda () (title-sfo-id #x1300 12 0))))
             '((t "ZZZZ00001") (t "YYYY99999") (nil "") (nil ""))))
    (let ((j1 "{\"applicationCategoryType\": 0, \"titleId\" : \"XXXX12345\"}")
          (j2 "{\"other\": \"XXXX12345\"}"))
      (put-bytes #x1500 j1)
      (put-bytes #x1600 j2)
      (check "title-json-title-id: reads titleId, ignores absent key"
             (list (capture-title (lambda () (title-json-title-id #x1500 (length j1))))
                   (capture-title (lambda () (title-json-title-id #x1600 (length j2)))))
             '((t "XXXX12345") (nil ""))))
    ;; the frames shown in a stretch of real time, to the nearest frame a second
    (check "frames a second: 100 in 2 s, 59 in 1.0005 s, 30 in 0.9 s, none, no time"
           (list (title-fps 100 2000000) (title-fps 59 1000500) (title-fps 30 900000) (title-fps 0 1000000) (title-fps 5 0))
           '(50 59 33 0 0))
    ;; once a second of real time the title takes the frames shown in it
    (let ((p present:*present*))
      (setf (present:pr-open p) 1 (present:pr-frames p) 0)
      (setq *ref-real-usec* 5000000)
      (title-reset)
      (check "the window opened: no frame yet" present:*ref-title* (format nil "~A (0 FPS) - ~A" words tail))
      (setf (present:pr-frames p) 30)
      (setq *ref-real-usec* 5500000)
      (title-step)
      (check "half a second later: the title as it was" present:*ref-title* (format nil "~A (0 FPS) - ~A" words tail))
      (setf (present:pr-frames p) 60)
      (setq *ref-real-usec* 6000000)
      (title-step)
      (check "a second after it opened: 60 frames shown" present:*ref-title* (format nil "~A (60 FPS) - ~A" words tail))
      (setf (present:pr-frames p) 85)
      (setq *ref-real-usec* 7000000)
      (title-step)
      (check "the second after: the 25 frames of that second" present:*ref-title* (format nil "~A (25 FPS) - ~A" words tail))
      (setf (present:pr-open p) 0)
      (setq *ref-real-usec* 9000000)
      (title-step)
      (check "no window: nothing written" present:*ref-title* (format nil "~A (25 FPS) - ~A" words tail))))
  nil)

(title-main)
