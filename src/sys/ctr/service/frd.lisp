;;;; frd.lisp - frd:u and frd:a, the friends module of a console that is offline.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Azahar's core/hle/service/frd/frd.cpp [AZAHAR] for what the account
;;;; answers, and ScarletNX's src/3ds/services/frd.c [SCARLETNX] for a console
;;;; that cannot log in (unverified on a console):
;;;;
;;;;   * Login signals its event at once and the module stays logged out
;;;;     (HasLoggedIn, IsOnline 0), said once: the console is offline (Azahar
;;;;     logs in after 500 ms). RequestGameAuthentication signals its event at
;;;;     once too, and GetGameAuthenticationData gives its record all zeros:
;;;;     no answer came from the game's server.
;;;;   * The account: no friend key (zeros), the preference public and showing
;;;;     the game, the profile region, country, area, language and platform 1,
;;;;     no presence, the screen name cfg's user name ("xspe"), the comment
;;;;     "Hey!", the playing and favourite game 0004000E00030700 version 1.
;;;;   * No friend: the key list empty, a friend's profile and attributes
;;;;     zeros, a scrambled friend code unscrambled to zeros.
;;;;   * GetMyMii: no Mii (zeros), said once.
;;;;
;;;; Each body reads the request before it writes the reply over it.

(in-package :sys.ctr.hle)

(defctr-interface "xspe::ctr::frd" :services ("frd:u" "frd:a") :commands ())

(defconstant +frd-auth-size+ #x138)           ; GetGameAuthenticationData's record

(defun frd-reply (normal translate)
  "the reply's header and success; its NORMAL words after the result zeros"
  (declare (type u32 normal translate))
  (out 0 (logior (ash *ipc-cmd* 16) (ash normal 6) translate))
  (out 1 +ok+)
  (dotimes (k (- normal 1)) (out (+ k 2) 0))
  nil)

(defun frd-zeros-out (id n word)
  "N zero bytes into the caller's static receive buffer ID (at most its size), its descriptor at WORD"
  (declare (type u32 id n word))
  (let* ((to (receive-buffer id)) (m (if (= to 0) 0 (min n (receive-size id)))))
    (declare (type u32 to m))
    (unless (= m 0) (guest-zero to m))
    (out word (logior (ash m 14) (ash id 10) 2))
    (out (+ word 1) to))
  nil)

(defun frd-say-offline ()
  (when (first-time-p #x5E000001)
    (say 1 "ctr: frd: the console is offline: the friends module does not log in, and a game's server login "
         "gets no answer (once)"))
  nil)

(defun frd-signal (h)
  "the event handle H signalled"
  (declare (type u32 h))
  (signal-obj (handle-of-kind h +o-event+))
  nil)

(defun frd-run ()
  (case *ipc-cmd*
    ((#x01 #x02) (frd-reply 2 0))                         ; HasLoggedIn, IsOnline: no
    (#x03 (let ((h (in 2))) (declare (type u32 h))         ; Login(the event)
            (frd-say-offline) (frd-signal h) (frd-reply 1 0)))
    (#x04 (frd-reply 1 0))                                ; Logout
    (#x05 (frd-reply 5 0))                                ; GetMyFriendKey: none
    (#x06 (frd-reply 4 0) (out 2 1) (out 3 1))            ; GetMyPreference: public, the game shown
    (#x07 (frd-reply 3 0) (out 2 #x01010101) (out 3 1))   ; GetMyProfile: region, country, area, language, platform 1
    (#x08 (frd-reply 1 2) (frd-zeros-out 0 #x12C 2))       ; GetMyPresence: none
    (#x09 (frd-reply 7 0) (put-literal-16 (+ *cb* 8)))      ; GetMyScreenName: cfg's user name
    (#x0A (when (first-time-p #x5E000002) (say 1 "ctr: frd: GetMyMii: the console has no Mii: zeros (once)"))
          (frd-reply #x19 0))
    ((#x0C #x0D) (frd-reply 5 0) (out 2 #x00030700) (out 3 #x0004000E) (out 4 1))   ; the playing, favourite game
    (#x0F (frd-reply 10 0) (wr16 (+ *cb* 8) 72) (wr16 (+ *cb* 10) 101) (wr16 (+ *cb* 12) 121)
          (wr16 (+ *cb* 14) 33))                          ; GetMyComment: "Hey!"
    (#x11 (frd-reply 2 2) (frd-zeros-out 0 0 3))          ; GetFriendKeyList: no friend
    (#x15 (let ((n (* 8 (in 1)))) (declare (type u32 n)) (frd-reply 1 2) (frd-zeros-out 0 n 2)))   ; GetFriendProfile
    (#x17 (let ((n (in 1))) (declare (type u32 n)) (frd-reply 1 2) (frd-zeros-out 0 n 2)))         ; GetFriendAttributeFlags
    (#x1C (let ((n (* 8 (in 1)))) (declare (type u32 n)) (frd-reply 1 2) (frd-zeros-out 0 n 2)))   ; UnscrambleLocalFriendCode
    (#x23 (frd-reply 1 0))                                ; GetLastResponseResult
    (#x28 (let ((h (in 13))) (declare (type u32 h))        ; RequestGameAuthentication(..., the event)
            (frd-say-offline) (frd-signal h) (frd-reply 1 0)))
    (#x29 (frd-reply 1 2) (frd-zeros-out 0 +frd-auth-size+ 2))   ; GetGameAuthenticationData: no answer
    (#x32 (frd-reply 1 0))                                ; SetClientSdkVersion
    (t (ipc-unknown (iface-of "xspe::ctr::frd") *ipc-cmd*)))
  nil)

(defun ipc-frd () (frd-run))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (dolist (c '(#x01 #x02 #x03 #x04 #x05 #x06 #x07 #x08 #x09 #x0A #x0C #x0D #x0F #x11 #x15 #x17 #x1C #x23 #x28 #x29
               #x32))
    (ctr-body-add "xspe::ctr::frd" c 'ipc-frd)))
