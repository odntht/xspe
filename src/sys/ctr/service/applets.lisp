;;;; applets.lisp - the library applets the kit plays: the software keyboard and the Mii selector.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A game starts one through APT (apt.lisp) to ask the player; with no box
;;;; over the game to ask in, each answers at once, in the player's place.
;;;; After ScarletNX's src/3ds/services/swkbd.c and mii_selector.c [SCARLETNX],
;;;; ports of Azahar's core/hle/applets/swkbd and mii_selector [AZAHAR]
;;;; (unverified on a console).
;;;;
;;;; The software keyboard (401h, 201h): StartLibraryApplet gives its
;;;; configuration (400h bytes: libctru's SwkbdState) and the memory block
;;;; its text goes in. It answers the text the player gave ahead (--swkbd-text,
;;;; --swkbd-text: UTF-8, U+FFFD for a byte that makes no character, as
;;;; ScarletNX's swkbd_text), else the game's own initial text, else the
;;;; console's user name (cfg's, "xspe"), cut to the game's length (said,
;;;; with both lengths), with the rightmost button (OK); a text that breaks the configuration's input rule
;;;; or a filter (digits, @, %, \) is answered with Cancel where the keyboard
;;;; has one. The configuration comes back as the parameter of the applet's
;;;; exit (WakeupByExit, 10): the button's result at 138h, the text's offset
;;;; (0) at 144h and length at 148h; the text, NUL-terminated, at the block's
;;;; start. A game that checks the text itself (the callback filter, 20h)
;;;; first gets it as a Message (5), and answers with its verdict at 14Ch:
;;;; OK takes the text, Close ends with BannedInput (30), Continue with
;;;; Cancel (or BannedInput with no Cancel). WakeupByCancel (12) closes it.
;;;;
;;;; The Mii selector (402h, 202h): StartLibraryApplet gives its
;;;; configuration (104h bytes); it answers at once with a Mii of the
;;;; console's database, the kit's own (the Mii database's first, Baguette:
;;;; src/lib/mii; no console's), its author the console's user name: the result
;;;; (84h bytes, its words big-endian) not cancelled, no Guest Mii, the Mii
;;;; with its CRC-16 (XMODEM) at 6Ah.

(in-package :sys.ctr.hle)

(declaim (type u32 *swkbd-config* *swkbd-text* *swkbd-buf* *swkbd-given* *mii-result*))
(defparameter *swkbd-config* 0)       ; the configuration (400h bytes of the staging area)
(defparameter *swkbd-text* 0)         ; the text block while the keyboard runs, 0 when closed
(defparameter *swkbd-buf* 0)          ; the answer's text being made (1000h bytes)
(defparameter *swkbd-given* 0)        ; the text the player gave ahead, as UTF-8 (2000h bytes)

(defconstant +swkbd-given-max+ #x2000) ; 2047 UTF-16 units take 8188 bytes of UTF-8 at most

(defparameter *mii-result* 0)         ; the Mii selector's result (84h bytes)

(defun applets-reset ()
  (when (= *swkbd-config* 0)
    (setq *swkbd-config* (stage-alloc #x400) *swkbd-buf* (stage-alloc #x1004) *mii-result* (stage-alloc #x84)
          *swkbd-given* (stage-alloc +swkbd-given-max+)))
  (setq *swkbd-text* 0)
  nil)

;;; ---- the software keyboard -----------------------------------------------------------------------

(defun swkbd-cfg32 (off) (declare (type u32 off)) (rd32 (+ *swkbd-config* off)))
(defun swkbd-cfg16 (off) (declare (type u32 off)) (rd16 (+ *swkbd-config* off)))

(defun swkbd-most ()
  "the most units the keyboard answers: the game's max_text_length (0: FDE8h, libctru's), what the block holds
   ahead of a terminator, 2047"
  (let ((most (swkbd-cfg16 #x20)) (units (floor (ob *swkbd-text*) 2)))
    (declare (type u32 most units))
    (when (= most 0) (setq most #xFDE8))
    (min most (if (> units 0) (- units 1) 0) 2047)))

(defun swkbd-initial (most)
  "the game's initial text into *SWKBD-BUF*, up to MOST units -> its units, 0 for none"
  (declare (type u32 most))
  (let ((off (swkbd-cfg32 #x120)) (size (ob *swkbd-text*)) (n 0) (go t))
    (declare (type u32 off size n))
    (unless (or (= off #xFFFFFFFF) (>= off size))
      (let ((va (+ (block-va *swkbd-text*) off)) (units (floor (- size off) 2)))
        (declare (type u32 va units))
        (loop while (and go (< n units) (< n most))
              do (let ((u (rd16 (+ va (* 2 n)))))
                   (if (= u 0) (setq go nil) (progn (wr16 (+ *swkbd-buf* (* 2 n)) u) (setq n (+ n 1))))))))
    n))

(defun swkbd-broken (n most)
  "why the N units of *SWKBD-BUF* break the configuration's input rule or a filter, said; 0 when they break none"
  (declare (type u32 n most))
  (let ((rule (swkbd-cfg32 8)) (filters (swkbd-cfg32 #x18)) (most-digits (swkbd-cfg16 #x24))
        (digits 0) (at 0) (percent 0) (backslash 0) (blank 1))
    (declare (type u32 rule filters most-digits digits at percent backslash blank))
    (dotimes (i n)
      (let ((u (rd16 (+ *swkbd-buf* (* 2 i)))))
        (declare (type u32 u))
        (when (and (>= u 48) (<= u 57)) (setq digits (+ digits 1)))
        (when (= u 64) (setq at (+ at 1)))
        (when (= u 37) (setq percent (+ percent 1)))
        (when (= u 92) (setq backslash (+ backslash 1)))
        (unless (or (= u 32) (= u #x3000) (and (>= u 9) (<= u 13))) (setq blank 0))))
    (cond ((and (logbitp 0 filters) (> digits most-digits))
           (say 1 "ctr: swkbd: the text has " (udec digits) " digits, the game takes " (udec most-digits) " at most") 1)
          ((and (logbitp 1 filters) (> at 0)) (say 1 "ctr: swkbd: the text has an @, which the game refuses") 1)
          ((and (logbitp 2 filters) (> percent 0)) (say 1 "ctr: swkbd: the text has a %, which the game refuses") 1)
          ((and (logbitp 3 filters) (> backslash 0)) (say 1 "ctr: swkbd: the text has a \\, which the game refuses") 1)
          ((and (= rule 4) (/= n most))
           (say 1 "ctr: swkbd: the text is " (udec n) " characters, the game asks for exactly " (udec most)) 1)
          ((and (or (= rule 1) (= rule 2)) (= n 0)) (say 1 "ctr: swkbd: the text is empty, which the game refuses") 1)
          ((and (or (= rule 3) (= rule 2)) (> n 0) (= blank 1))
           (say 1 "ctr: swkbd: the text is only spaces, which the game refuses") 1)
          (t 0))))

(defun swkbd-ok-result (buttons)
  "the rightmost button's result, which submits the text: none (FFFFFFFFh) with no button"
  (declare (type u32 buttons))
  (cond ((= buttons 3) #xFFFFFFFF) ((= buttons 0) 0) (t (- (* buttons 3) 1))))

(defun swkbd-cancel-result (buttons)
  "Cancel's result, the leftmost button; #xFFFFFFFF when the keyboard has no Cancel"
  (declare (type u32 buttons))
  (case buttons (1 1) (2 3) (t #xFFFFFFFF)))

(defun swkbd-put (n result)
  "the answer: RESULT, the text's place and its N units (of *SWKBD-BUF*) in the configuration, the text and its
   terminator at the block's start"
  (declare (type u32 n result))
  (wr32 (+ *swkbd-config* #x138) result)
  (wr32 (+ *swkbd-config* #x144) 0)
  (wr16 (+ *swkbd-config* #x148) n)
  (let ((va (block-va *swkbd-text*)))
    (declare (type u32 va))
    (unless (= n 0) (guest-move va *swkbd-buf* (* 2 n)))
    (wr16 (+ va (* 2 n)) 0))
  nil)

(defun swkbd-finish ()
  "the keyboard closes: the application wakes with the configuration as it is now"
  (let ((applet *apt-library*))
    (declare (type u32 applet))
    (unless (= *swkbd-text* 0) (obj-unref *swkbd-text*))
    (setq *swkbd-text* 0)
    (apt-library-closed)
    (apt-send applet +apt-wakeup-by-exit+ 0 *swkbd-config* #x400))
  nil)

(defun swkbd-answer ()
  "the answer in the player's place: the text given ahead, else the game's text, else the user name, with OK or
   Cancel"
  (let* ((most (swkbd-most)) (given (host-swkbd-text *swkbd-given* +swkbd-given-max+)) (all 0) (n 0)
         (buttons (swkbd-cfg32 4)))
    (declare (type (signed-byte 32) given) (type u32 most all n buttons))
    (say 1 "ctr: swkbd: the game opens the software keyboard: type " (udec (swkbd-cfg32 0)) ", buttons " (udec buttons)
         ", input rule " (udec (swkbd-cfg32 8)) ", filters " (hex (swkbd-cfg32 #x18) 1) ", up to " (udec most)
         " characters, language " (udec (swkbd-cfg16 #x11E)) " (0: the system's)")
    (cond ((>= given 0)
           (when (> given +swkbd-given-max+)
             (say 1 "ctr: swkbd: the --swkbd-text text is " (dec given) " bytes: the keyboard reads its first "
                  (udec +swkbd-given-max+)))
           (setq all (utf8-units *swkbd-given* (min (wrap 32 given) +swkbd-given-max+) *swkbd-buf* 2047 0)
                 n (utf16-cut *swkbd-buf* all (min most 2047) 0))
           (when (< n all)
             (say 1 "ctr: swkbd: the --swkbd-text text is cut from " (udec all) " characters to the game's "
                  (udec (min most 2047))))
           (say 1 "ctr: swkbd: the keyboard answers the --swkbd-text text (" (udec n)
                " characters), as no box asks the player"))
          ((> (setq all (swkbd-initial 2047)) 0)
           (setq n (utf16-cut *swkbd-buf* all most 0))
           (when (< n all)
             (say 1 "ctr: swkbd: the game's own text is cut from " (udec all) " characters to the game's " (udec most)))
           (say 1 "ctr: swkbd: the keyboard answers the game's own text (" (udec n)
                " characters), as no box asks the player"))
          (t
           (setq all (put-literal-16 *swkbd-buf*) n (min most all))
           (when (< n all)
             (say 1 "ctr: swkbd: the console's user name is cut from " (udec all) " characters to the game's "
                  (udec most)))
           (say 1 "ctr: swkbd: the keyboard answers the console's user name (" (udec n)
                " characters), as no box asks the player")))
    (if (and (= (swkbd-broken n most) 1) (/= (swkbd-cancel-result buttons) #xFFFFFFFF))
        (progn (say 1 "ctr: swkbd: so the keyboard is cancelled") (swkbd-put 0 (swkbd-cancel-result buttons)))
        (swkbd-put n (swkbd-ok-result buttons))))
  nil)

(defun swkbd-start (src size o)
  "StartLibraryApplet of the keyboard: the configuration (SIZE bytes at SRC) and the text block O -> the result"
  (declare (type u32 src size o))
  (let ((buttons (if (>= size 8) (rd32 (+ src 4)) 0)) (rule (if (>= size 12) (rd32 (+ src 8)) 0)))
    (declare (type u32 buttons rule))
    (if (or (/= size #x400) (= o 0) (/= (okind o) +o-block+) (> buttons 3) (> rule 4))
        (progn (say 0 "ctr: swkbd: the keyboard started with a configuration of " (hex size 3) " bytes, buttons "
                    (udec buttons) ", input rule " (udec rule) ", a block " (udec (if (and (/= o 0) (= (okind o) +o-block+)) 1 0))
                    ": it takes 400h bytes, buttons 0 to 3, rules 0 to 4 and a memory block (1): refused")
               +r-invalid-combination+)
        (progn
          (guest-move *swkbd-config* src #x400)
          (obj-ref o)
          (setq *swkbd-text* o)
          (swkbd-answer)
          ;; a game that checks the text itself gets it first, as the console's keyboard sends it at OK
          (if (and (logbitp 5 (swkbd-cfg32 #x18)) (= (swkbd-cfg32 #x138) (swkbd-ok-result buttons)))
              (apt-send *apt-library* +apt-message+ 0 *swkbd-config* #x400)
              (swkbd-finish))
          +ok+))))

(defun swkbd-parameter (signal src size o)
  "SendParameter to the keyboard: a Message with the game's verdict on the text, or a cancel -> the result"
  (declare (type u32 signal src size o) (ignore o))
  (cond ((and (= signal +apt-message+) (= size #x400) (/= *swkbd-text* 0))
         (guest-move *swkbd-config* src #x400)
         (let ((check (swkbd-cfg32 #x14C)) (buttons (swkbd-cfg32 4)))
           (declare (type u32 check buttons))
           (cond ((= check 0) (swkbd-finish) +ok+)
                 ((or (= check 1) (= check 2))
                  ;; Continue would ask again: with no box, Cancel where the keyboard has one, else BannedInput
                  (let ((r (if (and (= check 2) (/= (swkbd-cancel-result buttons) #xFFFFFFFF))
                               (swkbd-cancel-result buttons) 30)))
                    (declare (type u32 r))
                    (say 1 "ctr: swkbd: the game's own check refuses the text: the keyboard closes with " (udec r))
                    (swkbd-put 0 r)
                    (swkbd-finish)
                    +ok+))
                 (t (say 0 "ctr: swkbd: the game's own check answers " (udec check)
                         ", not OK (0), Close (1) or Continue (2): refused")
                    +r-invalid-state+))))
        ((and (= signal +apt-wakeup-by-cancel+) (/= *swkbd-text* 0)) (swkbd-finish) +ok+)
        (t (say 0 "ctr: swkbd: the keyboard takes no signal " (udec signal) " with " (hex size 3)
                " bytes (a Message with its 400h-byte configuration, or a cancel while it runs): refused")
           +r-invalid-state+)))

;;; ---- the Mii selector ----------------------------------------------------------------------------

(defun mii-make (m)
  "the kit's Mii at M (5Ch bytes): the console's personal Mii, the Mii database's first (Baguette) in the 3DS's
   form (src/lib/mii/db.lisp), her author the console's user name, as a Mii made on the console has it"
  (declare (type u32 m))
  (mii-ctr-build 0)
  (dotimes (i mii-ctr-size) (wr8 (+ m i) (aref *mii-ctr* i)))
  (put-literal-16 (+ m #x48))
  nil)

(defun mii-selector-start (src size)
  "StartLibraryApplet of the Mii selector: its configuration (SIZE bytes at SRC) -> the result; it answers at
   once with the kit's Mii"
  (declare (type u32 src size))
  (if (/= size #x104)
      (progn (say 0 "ctr: mii selector: started with a configuration of " (hex size 3) " bytes: it takes 104h, refused")
             +r-invalid-combination+)
      (let ((r *mii-result*) (applet *apt-library*) (magic (rd32 (+ src #x100))))
        (declare (type u32 r applet magic))
        (unless (= magic #x13DE28CF)
          (say 1 "ctr: mii selector: the configuration's magic is " (hex magic 8) ", not 13DE28CF: the console's "
               "selector would list no Mii, this one answers with its own"))
        (guest-zero r #x84)
        (wr32 (+ r 8) #xFFFFFFFF)                      ; no Guest Mii
        (mii-make (+ r #xC))
        ;; the CRC of the Mii as written, its author too (MII-CTR-CRC's form has none)
        (dotimes (i mii-ctr-size) (setf (aref *mii-ctr* i) (rd8 (+ r #xC i))))
        (let ((crc (mii-ctr-crc)))
          (declare (type u32 crc))
          (wr8 (+ r #x6A) (ash crc -8)) (wr8 (+ r #x6B) (logand crc #xFF)))
        (say 1 "ctr: mii selector: it answers with the kit's own Mii, Baguette, as no box asks the player")
        (apt-library-closed)
        (apt-send applet +apt-wakeup-by-exit+ 0 r #x84)
        +ok+)))
