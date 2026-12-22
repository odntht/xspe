;;;; uds.lisp - nwm::UDS, the local wireless of a console with no other console near.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Azahar's core/hle/service/nwm/nwm_uds.cpp [AZAHAR] for the commands, the
;;;; structures and the results, ScarletNX's src/3ds/services/uds.c
;;;; [SCARLETNX] where Azahar has none (unverified on a console). The kit has
;;;; no radio and no room: no beacon ever comes and no console ever joins.
;;;;
;;;;   * Initialize (1, 1Bh: the receive block's size, the caller's NodeInfo,
;;;;     40 bytes, the version; the block) keeps the node and gives the
;;;;     connection status event. Every other command before it, or after
;;;;     Shutdown, is refused with Azahar's NotInitialized (C94113F8), said.
;;;;     A block that is none, or of another size, is refused (D9001830, as
;;;;     ScarletNX answers), said.
;;;;   * BeginHostingNetwork (4 with the first 3Ch bytes of the NetworkInfo in
;;;;     the request, 1Dh with all 108h in a static buffer) hosts a network of
;;;;     its host alone: the status ConnectedAsHost (6), node 1 the caller's,
;;;;     the host's address 02:53:7F:00:00:01 (ScarletNX's form, 02:53 and the
;;;;     console's IPv4 address, here the loopback's), channel 11 when the
;;;;     game names none, the OUI 00 1F 32 and its tag 15h; the status event
;;;;     signalled. Max nodes outside 2 to 16, or application data past 200
;;;;     bytes, refused (E10113EA), said. Nobody ever joins.
;;;;   * RecvBeaconBroadcastData (Fh) waits 300 ms, as Azahar's does (a
;;;;     console's scan takes about 380), and finds no network: the reply
;;;;     header's total size 12, no entry. ConnectToNetwork (9, 1Eh) waits
;;;;     5 s in the status Connecting (7) for a host that never answers, then
;;;;     answers Timeout (C92113FE), the status back to NotConnected (3).
;;;;     DecryptBeaconData (Eh, 1Fh): no beacon came, so none is found
;;;;     (C8A113FA, ScarletNX's answer).
;;;;   * GetConnectionStatus (Bh): its 30h bytes; the changed nodes cleared
;;;;     after each. GetNodeInformation (Dh): node 1's while hosting, any
;;;;     other NotFound (C90113FA). GetChannel (1Ah): the network's channel
;;;;     while connected, else 0.
;;;;   * Bind (12h: the bind's id, the receive size, the data channel, the
;;;;     node) gives the bind's event: an id or channel 0, or a channel
;;;;     already bound, E10113EA; a 17th bind C86113F3; a receive size under
;;;;     5F4h E10113E9 (Azahar's TooLarge). Unbind (13h) of id 0 E10113EA,
;;;;     else success with the id; the bind's event signalled. PullPacket
;;;;     (14h) never has a packet: size 0, the static buffer of the size asked
;;;;     (at most 5C8h bytes) zeros; not connected or not bound C8A113EA.
;;;;   * SendTo (17h): broadcast (node FFFFh, or flag 2) goes to nobody,
;;;;     success; to node 0, its own or one not in the network C90113FA;
;;;;     past 5C6h bytes E10113E9; not connected C8A113EA.
;;;;   * SetApplicationData (10h, at most 200 bytes, else E10113E9) and
;;;;     GetApplicationData (11h: its size and the bytes, or 0 when the room
;;;;     given is smaller) keep the network's application data.
;;;;   * DestroyNetwork (8h, host only, else C8A111EA, Azahar's WrongStatus)
;;;;     and DisconnectNetwork (Ah; the host gets C8A111EA, its network kept)
;;;;     go back to NotConnected, the status and the binds' events
;;;;     signalled, the binds dropped. EjectClient (5h) of node 1 E10113EA,
;;;;     when not hosting E0A113EA, else success. EjectSpectators (6h),
;;;;     UpdateNetworkAttribute (7h) and SetProbeResponseParam (21h): success.
;;;;     23h answers the scan channels 0421h (1, 6 and 11, ScarletNX's).
;;;;
;;;; Each body reads the request before it writes the reply over it.

(in-package :sys.ctr.hle)

(defctr-interface "xspe::ctr::uds" :services ("nwm::UDS") :commands ())

(defconstant +uds-not-initialized+ #xC94113F8)   ; NotInitialized, StatusChanged, Status
(defconstant +uds-bad-block+ #xD9001830)
(defconstant +uds-bad-argument+ #xE10113EA)      ; NotAuthorized, WrongArgument, Usage
(defconstant +uds-too-large+ #xE10113E9)         ; TooLarge, WrongArgument, Usage
(defconstant +uds-out-of-binds+ #xC86113F3)      ; OutOfMemory, OutOfResource, Status
(defconstant +uds-not-connected+ #xC8A113EA)     ; NotAuthorized, InvalidState, Status
(defconstant +uds-not-host+ #xE0A113EA)          ; NotAuthorized, InvalidState, Usage
(defconstant +uds-wrong-status+ #xC8A111EA)      ; WrongStatus (490), InvalidState, Status
(defconstant +uds-not-found+ #xC90113FA)         ; NotFound, WrongArgument, Status
(defconstant +uds-no-beacon+ #xC8A113FA)
(defconstant +uds-timeout+ #xC92113FE)           ; Timeout, Canceled, Status
(defconstant +uds-net+ #x40)                     ; the NetworkInfo's place in *UDS-AREA*, after the node's 40 bytes

(declaim (type u32 *uds-init* *uds-area* *uds-block* *uds-event* *uds-status* *uds-reason* *uds-own* *uds-changed*
               *uds-mask* *uds-sent* *uds-scans*)
         (type (simple-array u32 (16)) *uds-bind-id* *uds-bind-channel* *uds-bind-event*)
         (type (simple-array u32 (32)) *uds-wait-cmd*)
         (type (simple-array u64 (32)) *uds-until*))
(defparameter *uds-init* 0)
(defparameter *uds-area* 0)          ; #x180 bytes of the staging area: the caller's NodeInfo, the NetworkInfo
(defparameter *uds-block* 0)         ; the receive block Initialize was given
(defparameter *uds-event* 0)         ; the connection status event
(defparameter *uds-status* 0)        ; 3 NotConnected, 6 ConnectedAsHost, 7 Connecting
(defparameter *uds-reason* 0)
(defparameter *uds-own* 0)           ; this console's node, 1 while hosting
(defparameter *uds-changed* 0)       ; the nodes changed since the last GetConnectionStatus, a bit each
(defparameter *uds-mask* 0)          ; the nodes in the network, a bit each (node N bit N - 1)
(defparameter *uds-sent* 0)          ; SendTo's packets, for the summary
(defparameter *uds-scans* 0)
(defparameter *uds-bind-id* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *uds-bind-channel* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *uds-bind-event* (make-array 16 :element-type 'u32 :initial-element 0))
;; each thread's waiting request: its command and the tick it answers at (0 for none)
(defparameter *uds-wait-cmd* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *uds-until* (make-array 32 :element-type 'u64 :initial-element 0))

(defun uds-drop-binds ()
  "every bind's event signalled and dropped"
  (dotimes (k 16)
    (unless (= (aref *uds-bind-id* k) 0)
      (signal-obj (aref *uds-bind-event* k))
      (obj-unref (aref *uds-bind-event* k))
      (setf (aref *uds-bind-id* k) 0 (aref *uds-bind-channel* k) 0 (aref *uds-bind-event* k) 0)))
  nil)

(defun uds-reset ()
  (when (= *uds-area* 0) (setq *uds-area* (stage-alloc #x180)))
  (dotimes (k 16) (setf (aref *uds-bind-id* k) 0 (aref *uds-bind-channel* k) 0 (aref *uds-bind-event* k) 0))
  (dotimes (i 32) (setf (aref *uds-until* i) 0 (aref *uds-wait-cmd* i) 0))
  (setq *uds-init* 0 *uds-block* 0 *uds-event* 0 *uds-status* 0 *uds-reason* 0 *uds-own* 0 *uds-changed* 0
        *uds-mask* 0 *uds-sent* 0 *uds-scans* 0)
  nil)

(defun uds-net8 (at) (declare (type u32 at)) (rd8 (+ *uds-area* +uds-net+ at)))

(defun uds-reply (normal translate)
  (declare (type u32 normal translate))
  (out 0 (logior (ash *ipc-cmd* 16) (ash normal 6) translate))
  (out 1 +ok+)
  nil)

(defun uds-static-in (word)
  "the address of the static buffer whose descriptor is word WORD of the request, 0 when it is none"
  (declare (type u32 word))
  (if (= (logand (in word) #xF) 2) (in (+ word 1)) 0))

(defun uds-connected-p () (or (= *uds-status* 6) (= *uds-status* 9)))

(defun uds-wait (ticks)
  "T when the current thread's request has waited TICKS since it was first asked, and answers now; NIL with
   it parked until then (a request woken sooner, by another service's wake, parks again to the same tick)"
  (declare (type u64 ticks))
  (let ((i *cur*) (timed (ipc-timed-out-p)))
    (declare (type u32 i))
    (cond ((and (= (aref *uds-wait-cmd* i) *ipc-cmd*) (/= (aref *uds-until* i) 0)
                (or timed (>= *ticks* (aref *uds-until* i))))
           (setf (aref *uds-until* i) 0)
           t)
          (t (unless (and (= (aref *uds-wait-cmd* i) *ipc-cmd*) (/= (aref *uds-until* i) 0))
               (setf (aref *uds-wait-cmd* i) *ipc-cmd* (aref *uds-until* i) (+ *ticks* ticks)))
             (ipc-park (aref *uds-until* i))
             nil))))

;; Initialize (1) and InitializeWithVersion (1Bh): the block's size, the NodeInfo (words 2 to 11), [the
;; version]; the block
(defun uds-initialize ()
  (let* ((size (in 1)) (h (in (if (= *ipc-cmd* #x1B) 14 13))) (o (handle-of-kind h +o-block+)))
    (declare (type u32 size h o))
    (cond ((or (= o 0) (/= (ob o) size))
           (say 0 "ctr: nwm::UDS: Initialize's block (handle " (hex h 8) ") is no block of " (hex size 8)
                " bytes: refused (D9001830)")
           (ipc-error +uds-bad-block+))
          (t (uds-drop-binds)
             (when (= *uds-event* 0) (setq *uds-event* (event-new 0)))
             (guest-move *uds-area* (+ *cb* 8) 40)
             (guest-zero (+ *uds-area* +uds-net+) #x108)
             (setq *uds-init* 1 *uds-block* o *uds-status* 3 *uds-reason* 0 *uds-own* 0 *uds-changed* 0
                   *uds-mask* 0)
             (let ((hh (copy-handle *uds-event*)))
               (declare (type u32 hh))
               (if (= hh 0) (ipc-error +r-out-of-handles+) (progn (uds-reply 1 2) (out 2 0) (out 3 hh)))))))
  nil)

;; BeginHostingNetwork: 4 (the NetworkInfo's first 3Ch bytes in words 1 to 15, the passphrase's size; its
;; buffer) or 1Dh (the passphrase's size; the NetworkInfo's static buffer, the passphrase's)
(defun uds-host ()
  (let ((src (if (= *ipc-cmd* 4) (+ *cb* 4) (uds-static-in 2))) (n (if (= *ipc-cmd* 4) #x3C #x108))
        (net (+ *uds-area* +uds-net+)))
    (declare (type u32 src n net))
    (cond ((/= *uds-status* 3)
           (say 0 "ctr: nwm::UDS: BeginHostingNetwork in the status " (udec *uds-status*)
                ", not NotConnected (3): refused (C8A111EA)")
           (ipc-error +uds-wrong-status+))
          ((= src 0)
           (say 0 "ctr: nwm::UDS: BeginHostingNetwork's NetworkInfo comes in no static buffer: refused (D9001830)")
           (ipc-error +uds-bad-block+))
          ((or (< (rd8 (+ src 29)) 2) (> (rd8 (+ src 29)) 16) (and (= n #x108) (> (rd8 (+ src 63)) 200)))
           (say 0 "ctr: nwm::UDS: BeginHostingNetwork: max nodes " (udec (rd8 (+ src 29))) " (2 to 16), application "
                "data " (udec (if (= n #x108) (rd8 (+ src 63)) 0)) " bytes (200 at most): refused (E10113EA)")
           (ipc-error +uds-bad-argument+))
          (t (guest-zero net #x108)
             (guest-move net src n)
             ;; the host's address: 02:53 and the console's IPv4 address, the loopback's [SCARLETNX]
             (wr8 net 2) (wr8 (+ net 1) #x53) (wr8 (+ net 2) #x7F) (wr8 (+ net 3) 0) (wr8 (+ net 4) 0) (wr8 (+ net 5) 1)
             (when (= (rd8 (+ net 6)) 0) (wr8 (+ net 6) 11))
             (wr8 (+ net 12) #x00) (wr8 (+ net 13) #x1F) (wr8 (+ net 14) #x32) (wr8 (+ net 15) #x15)
             (wr8 (+ net 28) 1)
             (wr8 (+ *uds-area* 32) 1) (wr8 (+ *uds-area* 33) 0)   ; the caller's NodeInfo: node 1
             (setq *uds-status* 6 *uds-reason* 1 *uds-own* 1 *uds-mask* 1 *uds-changed* 1)
             (signal-obj *uds-event*)
             (when (first-time-p #x5F000001)
               (say 1 "ctr: nwm::UDS: hosting a network: no other console is near, so nobody joins (once)"))
             (uds-reply 1 0))))
  nil)

;; RecvBeaconBroadcastData(the buffer's size, the scan input, the WLAN id, the id; an event, the mapped buffer)
(defun uds-scan ()
  (let ((size (in 1)) (d (in 19)) (to (in 20)))
    (declare (type u32 size d to))
    (cond ((or (/= (logand d #xF) #xC) (< (ash d -4) size) (< size 12))
           (say 0 "ctr: nwm::UDS: RecvBeaconBroadcastData's buffer (descriptor " (hex d 8) ", " (hex size 8)
                " bytes) is no writable mapped buffer of 12 bytes or more: refused (D9001830)")
           (ipc-error +uds-bad-block+))
          ((uds-wait (floor (* 3 +cpu-hz+) 10))
           (wr32 to size) (wr32 (+ to 4) 12) (wr32 (+ to 8) 0)
           (setq *uds-scans* (+ *uds-scans* 1))
           (when (first-time-p #x5F000002)
             (say 1 "ctr: nwm::UDS: no other console is near: a scan finds no network (once)"))
           (uds-reply 1 2) (out 2 d) (out 3 to))))
  nil)

;; ConnectToNetwork: 9 (the NetworkInfo's 3Ch bytes, the type, the passphrase's size; its buffer) or 1Eh (the
;; type, the passphrase's size; the NetworkInfo's buffer, the passphrase's)
(defun uds-connect ()
  (cond ((and (/= *uds-status* 3) (/= *uds-status* 7))
         (say 0 "ctr: nwm::UDS: ConnectToNetwork in the status " (udec *uds-status*)
              ", not NotConnected (3): refused (C8A111EA)")
         (ipc-error +uds-wrong-status+))
        (t (setq *uds-status* 7)
           (when (uds-wait (* 5 +cpu-hz+))
             (setq *uds-status* 3)
             (when (first-time-p #x5F000003)
               (say 1 "ctr: nwm::UDS: ConnectToNetwork: no host is near to answer: it times out after 5 s "
                    "(C92113FE) (once)"))
             (ipc-error +uds-timeout+))))
  nil)

(defun uds-status-out ()
  "GetConnectionStatus's 30h bytes in words 2 to 13; the changed nodes cleared"
  (out 2 *uds-status*)
  (out 3 *uds-reason*)
  (out 4 (logior *uds-own* (ash *uds-changed* 16)))
  (dotimes (k 8)
    (out (+ 5 k) (logior (if (logbitp (* 2 k) *uds-mask*) (+ (* 2 k) 1) 0)
                         (ash (if (logbitp (+ (* 2 k) 1) *uds-mask*) (+ (* 2 k) 2) 0) 16))))
  (out 13 (logior (logcount *uds-mask*) (ash (if (uds-connected-p) (uds-net8 29) 0) 8) (ash *uds-mask* 16)))
  (setq *uds-changed* 0)
  nil)

;; Bind(the bind's id, the receive size, the data channel, the node)
(defun uds-bind ()
  (let ((id (in 1)) (size (in 2)) (channel (logand (in 3) #xFF)) (free 16) (taken nil))
    (declare (type u32 id size channel free))
    (dotimes (k 16)
      (when (and (= free 16) (= (aref *uds-bind-id* k) 0)) (setq free k))
      (when (and (/= (aref *uds-bind-id* k) 0) (= (aref *uds-bind-channel* k) channel)) (setq taken t)))
    (cond ((or (= id 0) (= channel 0) taken)
           (say 0 "ctr: nwm::UDS: Bind of id " (hex id 8) " on the data channel " (udec channel)
                ": an id or channel 0, or a channel already bound: refused (E10113EA)")
           (ipc-error +uds-bad-argument+))
          ((= free 16) (say 0 "ctr: nwm::UDS: Bind: 16 binds are open, the most: refused (C86113F3)")
           (ipc-error +uds-out-of-binds+))
          ((< size #x5F4)
           (say 0 "ctr: nwm::UDS: Bind's receive size " (hex size 8) " is under 5F4h: refused (E10113E9)")
           (ipc-error +uds-too-large+))
          (t (let ((o (event-new 0)))
               (declare (type u32 o))
               (let ((h (copy-handle o)))
                 (declare (type u32 h))
                 (cond ((= h 0) (obj-unref o) (ipc-error +r-out-of-handles+))
                       (t (setf (aref *uds-bind-id* free) id (aref *uds-bind-channel* free) channel
                                (aref *uds-bind-event* free) o)
                          (uds-reply 1 2) (out 2 0) (out 3 h))))))))
  nil)

(defun uds-bound (id)
  "the bind of id ID -> its slot, 16 for none"
  (declare (type u32 id))
  (let ((s 16))
    (declare (type u32 s))
    (dotimes (k 16) (when (and (= s 16) (/= id 0) (= (aref *uds-bind-id* k) id)) (setq s k)))
    s))

;; PullPacket(the bind's id, the room in words, the room in bytes): no packet ever comes
(defun uds-pull ()
  (let* ((s (uds-bound (in 1))) (n (* 4 (min (in 2) #x172))) (to (receive-buffer 0))
         (m (if (= to 0) 0 (min n (receive-size 0)))))
    (declare (type u32 s n to m))
    (cond ((or (not (uds-connected-p)) (= s 16)) (ipc-error +uds-not-connected+))
          (t (unless (= m 0) (guest-zero to m))
             (uds-reply 3 2) (out 2 0) (out 3 0) (out 4 (logior (ash m 14) 2)) (out 5 to))))
  nil)

;; SendTo(_, the node, the data channel, _, the size, the flags; the data)
(defun uds-send ()
  (let ((node (logand (in 2) #xFFFF)) (size (in 5)) (flags (logand (in 6) #xFF)))
    (declare (type u32 node size flags))
    (cond ((not (uds-connected-p)) (ipc-error +uds-not-connected+))
          ((or (= node 0) (= node *uds-own*)
               (and (/= node #xFFFF) (not (logbitp 1 flags))
                    (or (> node 16) (not (logbitp (- node 1) *uds-mask*)))))
           (ipc-error +uds-not-found+))
          ((> size #x5C6) (ipc-error +uds-too-large+))
          (t (setq *uds-sent* (+ *uds-sent* 1)) (uds-reply 1 0))))
  nil)

;; DestroyNetwork (8) and DisconnectNetwork (Ah)
(defun uds-leave ()
  (cond ((and (= *ipc-cmd* 8) (/= *uds-status* 6)) (ipc-error +uds-wrong-status+))
        ((and (= *ipc-cmd* #xA) (= *uds-status* 6))
         (setq *uds-changed* 0 *uds-reason* 0)
         (ipc-error +uds-wrong-status+))
        (t (setq *uds-status* 3 *uds-reason* 0 *uds-changed* 0 *uds-mask* 0)
           (signal-obj *uds-event*)
           (uds-drop-binds)
           (uds-reply 1 0)))
  nil)

(defun uds-run ()
  (cond ((or (= *ipc-cmd* 1) (= *ipc-cmd* #x1B)) (uds-initialize))
        ((= *uds-init* 0)
         ;; a wait Shutdown cut ends here: the thread's next request of that command waits its own time
         (setf (aref *uds-until* *cur*) 0)
         (ipc-timed-out-p)
         (when (first-time-p (logior #x5F000100 (logand *ipc-cmd* #xFF)))
           (say 0 "ctr: nwm::UDS: command " (hex *ipc-cmd* 4) " before Initialize: refused (C94113F8) (once)"))
         (ipc-error +uds-not-initialized+))
        (t (case *ipc-cmd*
             (#x03 (uds-drop-binds)                          ; Shutdown
                   (setq *uds-init* 0 *uds-block* 0 *uds-status* 0 *uds-mask* 0 *uds-own* 0 *uds-changed* 0)
                   (uds-reply 1 0))
             (#x04 (uds-host))
             (#x1D (uds-host))
             (#x05 (let ((node (logand (in 1) #xFFFF)))     ; EjectClient(the node)
                     (declare (type u32 node))
                     (cond ((= node 1) (ipc-error +uds-bad-argument+))
                           ((/= *uds-status* 6) (ipc-error +uds-not-host+))
                           (t (uds-reply 1 0)))))
             (#x06 (uds-reply 1 0))                           ; EjectSpectators
             (#x07 (uds-reply 1 0))                           ; UpdateNetworkAttribute
             (#x21 (uds-reply 1 0))                           ; SetProbeResponseParam
             (#x08 (uds-leave))
             (#x0A (uds-leave))
             (#x09 (uds-connect))
             (#x1E (uds-connect))
             (#x0B (uds-reply 13 0) (uds-status-out))
             (#x0D (let ((node (logand (in 1) #xFFFF)))     ; GetNodeInformation(the node)
                     (declare (type u32 node))
                     (if (and (>= node 1) (<= node 16) (logbitp (- node 1) *uds-mask*))
                         (progn (uds-reply 11 0) (guest-move (+ *cb* 8) *uds-area* 40))
                         (ipc-error +uds-not-found+))))
             (#x0E (ipc-error +uds-no-beacon+))                ; DecryptBeaconData: no beacon came
             (#x1F (ipc-error +uds-no-beacon+))
             (#x0F (uds-scan))
             (#x10 (let ((size (in 1)) (src (uds-static-in 2)))   ; SetApplicationData(the size; the data)
                     (declare (type u32 size src))
                     (cond ((> size 200) (ipc-error +uds-too-large+))
                           ((and (> size 0) (= src 0)) (ipc-error +uds-bad-block+))
                           (t (unless (= size 0) (guest-move (+ *uds-area* +uds-net+ 64) src size))
                              (wr8 (+ *uds-area* +uds-net+ 63) size)
                              (uds-reply 1 0)))))
             (#x11 (let* ((room (in 1)) (size (uds-net8 63)) (to (receive-buffer 0))   ; GetApplicationData(room)
                          (m (if (= to 0) 0 (min size (receive-size 0)))))
                     (declare (type u32 room size to m))
                     (if (< room size)
                         (progn (uds-reply 2 0) (out 2 0))
                         (progn (unless (= m 0) (guest-move to (+ *uds-area* +uds-net+ 64) m))
                                (uds-reply 2 2) (out 2 size) (out 3 (logior (ash m 14) 2)) (out 4 to)))))
             (#x12 (uds-bind))
             (#x13 (let* ((id (in 1)) (s (uds-bound id)))  ; Unbind(the bind's id)
                     (declare (type u32 id s))
                     (cond ((= id 0) (ipc-error +uds-bad-argument+))
                           (t (unless (= s 16)
                                (signal-obj (aref *uds-bind-event* s))
                                (obj-unref (aref *uds-bind-event* s))
                                (setf (aref *uds-bind-id* s) 0 (aref *uds-bind-channel* s) 0
                                      (aref *uds-bind-event* s) 0))
                              (uds-reply 5 0) (out 2 id) (out 3 0) (out 4 0) (out 5 0)))))
             (#x14 (uds-pull))
             (#x17 (uds-send))
             (#x1A (uds-reply 2 0) (out 2 (if (uds-connected-p) (uds-net8 6) 0)))   ; GetChannel
             (#x23 (uds-reply 2 0) (out 2 #x0421))           ; the scan channels: 1, 6 and 11 [SCARLETNX]
             (t (ipc-unknown (iface-of "xspe::ctr::uds") *ipc-cmd*)))))
  nil)

(defun ipc-uds () (uds-run))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (dolist (c '(#x01 #x03 #x04 #x05 #x06 #x07 #x08 #x09 #x0A #x0B #x0D #x0E #x0F #x10 #x11 #x12 #x13 #x14 #x17 #x1A
               #x1B #x1D #x1E #x1F #x21 #x23))
    (ctr-body-add "xspe::ctr::uds" c 'ipc-uds)))
