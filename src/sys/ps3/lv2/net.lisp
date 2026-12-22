;;;; net.lisp - sys_net (libnet) and cellNetCtl: a console with no network.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine has no network interface: libnet initialises, cellNetCtl
;;;; reports the state CELL_NET_CTL_STATE_Disconnected and never calls a
;;;; handler back, as a console with its cable out does. Checks, codes and
;;;; the place of libnet's errno (the thread's TLS system area, +0x2C) as
;;;; RPCS3's sys_net_.cpp, sys_net_.h, cellNetCtl.cpp and cellNetCtl.h read
;;;; them [RPCS3] (facts only); RPCS3 does not check libnet's
;;;; initialisation, nor does this.
;;;;
;;;; A console with its cable out still has its loopback, and libnet's BSD
;;;; calls reach it: the network state every machine shares (src/lib/net.lisp,
;;;; on the run's backend: --net, loop by default) under libnet's calls,
;;;; numbers and structures as RPCS3's sys_net.h and sys_net.cpp give lv2's
;;;; (facts only) [RPCS3]:
;;;;
;;;;   * A call answers its count or descriptor, or -1 with the error in
;;;;     libnet's errno, numbered as BSD numbers it (EWOULDBLOCK 35,
;;;;     EADDRINUSE 48, ECONNREFUSED 61...), as libnet answers what lv2's
;;;;     sys_net_bnet_* calls give back negated. Descriptors start at 24,
;;;;     lv2_socket's first id; 64 sockets at once (EMFILE past them).
;;;;   * AF_INET (2) alone (EAFNOSUPPORT); streams (1), datagrams (2), and the
;;;;     P2P kinds (6 datagrams, 10 streams, carrying a 16-bit virtual port in
;;;;     sockaddr_in_p2p's sin_vport at +8, mapped onto the state's sub-port);
;;;;     raw and any other kind are refused (EPROTONOSUPPORT, said).
;;;;   * The sockaddr_in is 16 bytes: its length, the family, the port, the
;;;;     address and (for P2P sockets) the virtual port as the network orders
;;;;     them (the machine's own order).
;;;;   * A call that would block a socket left blocking (no SO_NBIO, no
;;;;     MSG_DONTWAIT 80h) makes its thread wait and asks again
;;;;     (thread.lisp's HLE-RETRY) until a socket changes, or until its
;;;;     SO_RCVTIMEO or SO_SNDTIMEO ends it with EWOULDBLOCK. socketpoll
;;;;     and socketselect wait for a socket ready or their timeout.
;;;;   * Options: SO_NBIO, SO_RCVTIMEO and SO_SNDTIMEO act; SO_TYPE and
;;;;     SO_ERROR are answered; the others are kept and given back, with no
;;;;     effect on the socket, said once each.

(in-package :sys.ps3.lv2)

;;; ---- sys_net ----------------------------------------------------------------------------

(declaim (type (unsigned-byte 32) *net-init*))
(defparameter *net-init* 0)            ; sys_net_initialize_network_ex was called

(defhle "sys_net" "sys_net_initialize_network_ex" ((param u32))
  (setq *net-init* 1)
  cell_ok)

(defhle "sys_net" "sys_net_finalize_network" ()
  (setq *net-init* 0)
  cell_ok)

(defhle "sys_net" "sys_net_free_thread_context" ((tid u64) (flags s32))
  (declare (ignore tid flags))
  cell_ok)

(defhle "sys_net" "_sys_net_errno_loc" ()
  (:returns u32)
  (wrap 32 (+ (- (hle-gpr cpu 13) tls-system-area tls-r13-bias) #x2C)))

;; h_errno is the word before errno in the system area (RPCS3's sys_net: facts only)
(defhle "sys_net" "_sys_net_h_errno_loc" ()
  (:returns u32)
  (wrap 32 (+ (- (hle-gpr cpu 13) tls-system-area tls-r13-bias) #x28)))

;;; ---- sys_net's sockets: the network state ----------------------------------------------------

(defconstant net-fd-base 24)           ; the first descriptor: lv2_socket's id_base [RPCS3]
(defconstant net-none 64)              ; no socket: the state has 64 (machine.cmake, XSPE_MACHINE_NET_SOCKETS)
(defconstant net-retry-key #x4E455400) ; what a waiting call waits on (HLE-RETRY): any socket's change
(defconstant net-fail #xFFFFFFFF)      ; a call's -1
(defconstant net-ewouldblock 35)
(defconstant net-ebadf 9)
(defconstant net-einval 22)
(defconstant net-eafnosupport 47)
(defconstant net-eprotonosupport 43)
(defconstant net-enoprotoopt 42)
(defconstant net-msg-peek 2)
(defconstant net-msg-dontwait #x80)
(defconstant net-sol-socket #xFFFF)
(defconstant net-so-nbio #x1100)
(defconstant net-so-rcvtimeo #x1006)
(defconstant net-so-sndtimeo #x1005)
(defconstant net-so-error #x1007)
(defconstant net-sock-stream 1)
(defconstant net-sock-dgram 2)
(defconstant net-sock-dgram-p2p 6)
(defconstant net-sock-stream-p2p 10)
(defconstant net-so-type #x1008)

(declaim (type (simple-array (unsigned-byte 32) (64)) *net-nbio* *net-sock-type*)
         (type (simple-array (unsigned-byte 32) (32)) *net-opt-level* *net-opt-name* *net-opt-value*)
         (type (simple-array (unsigned-byte 64) (64)) *net-rcvtimeo* *net-sndtimeo*)
         (type (simple-array (unsigned-byte 32) (128)) *net-wait-pc*)
         (type (simple-array (unsigned-byte 64) (128)) *net-until*)
         (type (unsigned-byte 32) *net-changes* *net-last-err*))
(defparameter *net-last-err* 0)
(defparameter *net-nbio* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *net-sock-type* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *net-rcvtimeo* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))   ; us, 0 none
(defparameter *net-sndtimeo* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
;; the other options kept: a level and a name (socket << 16 | name) and the word given; a level of 0 is free
(defparameter *net-opt-level* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *net-opt-name* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *net-opt-value* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
;; each thread's waiting call: its address, and the clock its wait ends at
(defparameter *net-wait-pc* (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *net-until* (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *net-changes* 0)         ; the state's change count the waiting calls were last woken at
;; the options said already (level << 16 | name), 0 for a free entry
(declaim (type (simple-array (unsigned-byte 32) (16)) *net-said*))
(defparameter *net-said* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))

(defun net-first-time-p (key)
  "T the first time KEY (never 0) comes; past 16 keys, every time"
  (declare (type (unsigned-byte 32) key))
  (let ((seen nil) (free 16))
    (declare (type (unsigned-byte 32) free))
    (dotimes (k 16)
      (cond ((= (aref *net-said* k) key) (setq seen t))
            ((and (= free 16) (= (aref *net-said* k) 0)) (setq free k))))
    (when (and (not seen) (< free 16)) (setf (aref *net-said* free) key))
    (not seen)))

(defun net-sockets-reset ()
  (lib:net-reset)
  (lib:loopnet-reset)
  (dotimes (i 64)
    (setf (aref *net-nbio* i) 0 (aref *net-sock-type* i) 0
          (aref *net-rcvtimeo* i) 0 (aref *net-sndtimeo* i) 0))
  (dotimes (i 32) (setf (aref *net-opt-level* i) 0))
  (dotimes (i ppu-thread-max) (setf (aref *net-wait-pc* i) 0))
  (dotimes (k 16) (setf (aref *net-said* k) 0))
  (setq *net-changes* 0)
  nil)

(defun net-errno (e)
  "the state's error E (Linux's number) as sys_net's (BSD's)"
  (declare (type (unsigned-byte 32) e))
  (case e
    (9 9) (11 net-ewouldblock) (13 13) (22 22) (24 24) (32 32) (89 39) (90 40) (95 45) (98 48) (99 49) (100 50)
    (101 51) (103 53) (104 54) (105 55) (106 56) (107 57) (110 60) (111 61) (113 65) (114 37) (115 36)
    (t (lib:say 0 "ps3: sys_net: the network's error " (udec e) " has no number of sys_net's: the game hears "
                 "EINVAL (22)")
       net-einval)))

(defun net-fail-with (cpu e)
  "-1, with sys_net's error E in libnet's errno"
  (declare (type ppu cpu) (type (unsigned-byte 32) e))
  (setq *net-last-err* e)
  (let ((tls (hle-gpr cpu 13)))
    (when (/= tls 0)
      (mem-write 32 (wrap 32 (+ (- tls tls-system-area tls-r13-bias) #x2C)) e)))
  net-fail)

(defun net-lv2-answer (r)
  "convert an HLE sys_net return value (-1 on error) into an LV2 sys_net_bnet_* return (-errno)"
  (declare (type (unsigned-byte 32) r))
  (if (= r net-fail) (wrap 32 (- 0 *net-last-err*)) r))

(defun net-tick-woken ()
  "the host's sockets polled (NET-TICK, on --net lan and host): when one's events changed, the waiting calls
   ask again"
  (when (lib:net-tick) (net-woken))
  nil)

(defun net-woken ()
  "the calls waiting on a socket ask again when the state changed"
  (unless (= lib:*net-changes* *net-changes*)
    (setq *net-changes* lib:*net-changes*)
    (hle-retry-wake net-retry-key))
  nil)

(defun net-answer (cpu v)
  "a state call's answer V: itself, or -1 with its error in errno"
  (declare (type ppu cpu) (type (unsigned-byte 32) v))
  (net-woken)
  (if (= v lib:+net-fail+) (net-fail-with cpu (net-errno lib:*net-error*)) v))

(defun net-sock (fd)
  "descriptor FD's socket of the state, NET-NONE for none"
  (declare (type (unsigned-byte 32) fd))
  (let ((s (wrap 32 (- fd net-fd-base))))
    (if (and (< s net-none) (lib:net-socket-p s)) s net-none)))

(defun net-p2p-p (s)
  "T when socket S is a P2P socket (SOCK_DGRAM_P2P or SOCK_STREAM_P2P)"
  (declare (type (unsigned-byte 32) s))
  (and (< s net-none)
       (or (= (aref *net-sock-type* s) net-sock-dgram-p2p)
           (= (aref *net-sock-type* s) net-sock-stream-p2p))))

(defun net-addr-in (s addr len)
  "the sockaddr_in (or sockaddr_in_p2p for a P2P socket S) at ADDR (LEN bytes) as the state's call's
   address -> 0, or sys_net's error"
  (declare (type (unsigned-byte 32) s addr len))
  (cond ((or (= addr 0) (< len 16)) net-einval)
        ((and (/= (mem-read 8 (+ addr 1)) 2) (/= (mem-read 8 (+ addr 1)) 0)) net-eafnosupport)
        (t (lib:net-addr-v4 (mem-read 32 (+ addr 4)) (mem-read 16 (+ addr 2)))
           (when (net-p2p-p s) (setq lib:*net-sub* (mem-read 16 (+ addr 8))))
           0)))

(defun net-addr-out (addr plen a port vport)
  "the sockaddr_in (or sockaddr_in_p2p with VPORT) of A:PORT at ADDR, as much of its 16 bytes as *PLEN
   holds; *PLEN 16 (nothing without ADDR)"
  (declare (type (unsigned-byte 32) addr plen a port vport))
  (unless (= addr 0)
    (let ((n (if (= plen 0) 16 (min 16 (mem-read 32 plen)))))
      (declare (type (unsigned-byte 32) n))
      (dotimes (k n)
        (mem-write 8 (+ addr k) (case k (0 16) (1 2) (2 (ldb (byte 8 8) port)) (3 (ldb (byte 8 0) port))
                                  (4 (ldb (byte 8 24) a)) (5 (ldb (byte 8 16) a)) (6 (ldb (byte 8 8) a))
                                  (7 (ldb (byte 8 0) a)) (8 (ldb (byte 8 8) vport)) (9 (ldb (byte 8 0) vport))
                                  (t 0))))
      (unless (= plen 0) (mem-write 32 plen 16))))
  nil)

(defun net-blocks-p (s v flags)
  "T when the answer V of socket S's call is EAGAIN and the call waits: S blocking, no MSG_DONTWAIT"
  (declare (type (unsigned-byte 32) s v flags))
  (and (= v lib:+net-fail+) (= lib:*net-error* 11) (= (aref *net-nbio* s) 0)
       (= (logand flags net-msg-dontwait) 0)))

(defun net-waited-p (cpu usec)
  "T when the current thread's call at its address has waited USEC (0: for ever) since it was first asked;
   NIL with the time it ends at kept"
  (declare (type ppu cpu) (type (unsigned-byte 64) usec))
  (let ((i *thr-current*) (pc (wrap 32 (ppu-pc cpu))) (now (clock-now)))
    (declare (type (unsigned-byte 32) i pc) (type (unsigned-byte 64) now))
    (cond ((/= (aref *net-wait-pc* i) pc)
           (setf (aref *net-wait-pc* i) pc (aref *net-until* i) (if (= usec 0) #xFFFFFFFFFFFFFFFF (+ now usec)))
           nil)
          ((>= now (aref *net-until* i)) (setf (aref *net-wait-pc* i) 0) t)
          (t nil))))

(defun net-done (cpu)
  "the current thread's call answers: its wait is over"
  (declare (type ppu cpu) (ignore cpu))
  (setf (aref *net-wait-pc* *thr-current*) 0)
  nil)

(defmacro net-call (cpu s v flags timeo)
  "the answer of socket S's call V (the state's answer): a would-be block waits (asked again) until the
   socket's TIMEO ends it with EWOULDBLOCK"
  `(if (net-blocks-p ,s ,v ,flags)
       (if (net-waited-p ,cpu (aref ,timeo ,s))
           (progn (net-woken) (net-fail-with ,cpu net-ewouldblock))
           (hle-retry ,cpu net-retry-key))
       (progn (net-done ,cpu) (net-answer ,cpu ,v))))

(defhle "sys_net" "socket" ((family s32) (type s32) (protocol s32))
  (cond ((/= family 2) (net-fail-with cpu net-eafnosupport))
        ((or (= type net-sock-stream) (= type net-sock-dgram)
             (= type net-sock-dgram-p2p) (= type net-sock-stream-p2p))
         (let* ((k (if (or (= type net-sock-stream) (= type net-sock-stream-p2p))
                       lib:+net-stream+ lib:+net-dgram+))
                (v (lib:net-open lib:+net-inet+ k 0)))
           (declare (type (unsigned-byte 32) k v))
           (unless (= v lib:+net-fail+)
             (setf (aref *net-nbio* v) 0 (aref *net-sock-type* v) (wrap 32 type)
                   (aref *net-rcvtimeo* v) 0 (aref *net-sndtimeo* v) 0)
             (dotimes (j 32)
               (when (= (ash (aref *net-opt-name* j) -16) v) (setf (aref *net-opt-level* j) 0)))
             (setq v (+ v net-fd-base)))
           (net-answer cpu v)))
        (t (lib:say 0 "ps3: sys_net: socket of the kind " (dec type) " (protocol " (dec protocol) "): the kit's "
                     "sys_net has streams (1, 10) and datagrams (2, 6) alone, refused (EPROTONOSUPPORT)")
           (net-fail-with cpu net-eprotonosupport))))

(defhle "sys_net" "bind" ((fd s32) (addr u32) (len u32))
  (let* ((s (net-sock fd)) (e (net-addr-in s addr len)))
    (declare (type (unsigned-byte 32) s e))
    (cond ((/= e 0) (net-fail-with cpu e))
          ((= s net-none) (net-fail-with cpu net-ebadf))
          (t (net-answer cpu (lib:net-bind s))))))

(defhle "sys_net" "getsockname" ((fd s32) (addr u32) (plen u32))
  (let ((s (net-sock fd)))
    (declare (type (unsigned-byte 32) s))
    (if (= s net-none)
        (net-fail-with cpu net-ebadf)
        (let ((v (lib:net-name s)))
          (declare (type (unsigned-byte 32) v))
          (unless (= v lib:+net-fail+) (net-addr-out addr plen (lib:net-v4) lib:*net-port* lib:*net-sub*))
          (net-answer cpu v)))))

(defhle "sys_net" "getpeername" ((fd s32) (addr u32) (plen u32))
  (let ((s (net-sock fd)))
    (declare (type (unsigned-byte 32) s))
    (if (= s net-none)
        (net-fail-with cpu net-ebadf)
        (let ((v (lib:net-peer-name s)))
          (declare (type (unsigned-byte 32) v))
          (unless (= v lib:+net-fail+) (net-addr-out addr plen (lib:net-v4) lib:*net-port* lib:*net-sub*))
          (net-answer cpu v)))))

(defhle "sys_net" "listen" ((fd s32) (backlog s32))
  (let ((s (net-sock fd)))
    (declare (type (unsigned-byte 32) s))
    (cond ((<= backlog 0) (net-fail-with cpu net-einval))
          ((= s net-none) (net-fail-with cpu net-ebadf))
          (t (net-answer cpu (lib:net-listen s (wrap 32 backlog)))))))

(defhle "sys_net" "connect" ((fd s32) (addr u32) (len u32))
  (let* ((s (net-sock fd)) (e (net-addr-in s addr len)))
    (declare (type (unsigned-byte 32) s e))
    (cond ((/= e 0) (net-fail-with cpu e))
          ((= s net-none) (net-fail-with cpu net-ebadf))
          ;; a connect on the host's network that is under way waits as a recv does
          (t (let ((v (lib:net-connect s)))
               (declare (type (unsigned-byte 32) v))
               (net-call cpu s v 0 *net-sndtimeo*))))))

(defhle "sys_net" "accept" ((fd s32) (addr u32) (plen u32))
  (let ((s (net-sock fd)))
    (declare (type (unsigned-byte 32) s))
    (if (= s net-none)
        (net-fail-with cpu net-ebadf)
        (let ((v (lib:net-accept s)))
          (declare (type (unsigned-byte 32) v))
          (unless (= v lib:+net-fail+)
            (setf (aref *net-nbio* v) 0 (aref *net-sock-type* v) (aref *net-sock-type* s)
                  (aref *net-rcvtimeo* v) 0 (aref *net-sndtimeo* v) 0)
            (net-addr-out addr plen (lib:net-v4) lib:*net-port* lib:*net-sub*)
            (setq v (+ v net-fd-base)))
          (net-call cpu s v 0 *net-rcvtimeo*)))))

(defun net-send (cpu fd buf len flags addr alen)
  (declare (type ppu cpu) (type (unsigned-byte 32) fd buf len flags addr alen))
  (let* ((s (net-sock fd)) (e (if (= addr 0) 0 (net-addr-in s addr alen))))
    (declare (type (unsigned-byte 32) s e))
    (cond ((/= e 0) (net-fail-with cpu e))
          ((= s net-none) (net-fail-with cpu net-ebadf))
          (t (let ((v (lib:net-send s buf len 0 (if (= addr 0) 0 1))))
               (declare (type (unsigned-byte 32) v))
               (net-call cpu s v flags *net-sndtimeo*))))))

(defun net-recv (cpu fd buf len flags addr plen)
  (declare (type ppu cpu) (type (unsigned-byte 32) fd buf len flags addr plen))
  (let ((s (net-sock fd)))
    (declare (type (unsigned-byte 32) s))
    (if (= s net-none)
        (net-fail-with cpu net-ebadf)
        (let ((v (lib:net-recv s buf len (if (= (logand flags net-msg-peek) 0) 0 lib:+net-msg-peek+))))
          (declare (type (unsigned-byte 32) v))
          (unless (= v lib:+net-fail+) (net-addr-out addr plen (lib:net-v4) lib:*net-port* lib:*net-sub*))
          (net-call cpu s v flags *net-rcvtimeo*)))))

(defhle "sys_net" "send" ((fd s32) (buf u32) (len u32) (flags s32))
  (net-send cpu (wrap 32 fd) buf len (wrap 32 flags) 0 0))
(defhle "sys_net" "sendto" ((fd s32) (buf u32) (len u32) (flags s32) (addr u32) (alen u32))
  (net-send cpu (wrap 32 fd) buf len (wrap 32 flags) addr alen))
(defhle "sys_net" "recv" ((fd s32) (buf u32) (len u32) (flags s32))
  (net-recv cpu (wrap 32 fd) buf len (wrap 32 flags) 0 0))
(defhle "sys_net" "recvfrom" ((fd s32) (buf u32) (len u32) (flags s32) (addr u32) (plen u32))
  (net-recv cpu (wrap 32 fd) buf len (wrap 32 flags) addr plen))

(defhle "sys_net" "shutdown" ((fd s32) (how s32))
  (let ((s (net-sock fd)))
    (declare (type (unsigned-byte 32) s))
    (if (= s net-none) (net-fail-with cpu net-ebadf) (net-answer cpu (lib:net-shutdown s (wrap 32 how))))))

(defhle "sys_net" "socketclose" ((fd s32))
  (let ((s (net-sock fd)))
    (declare (type (unsigned-byte 32) s))
    (if (= s net-none) (net-fail-with cpu net-ebadf) (net-answer cpu (lib:net-close s)))))

(defun net-opt-slot (s level name)
  "the slot keeping socket S's option LEVEL NAME, or a free one, 32 when all are taken"
  (declare (type (unsigned-byte 32) s level name))
  (let ((at 32) (free 32))
    (declare (type (unsigned-byte 32) at free))
    (dotimes (k 32)
      (cond ((and (= (aref *net-opt-level* k) level) (= (aref *net-opt-name* k) (logior (ash s 16) name)))
             (setq at k))
            ((and (= free 32) (= (aref *net-opt-level* k) 0)) (setq free k))))
    (if (= at 32) free at)))

(defun net-timeval-us (at)
  "the sys_net_timeval at AT (two 64-bit words, seconds and microseconds) in microseconds"
  (declare (type (unsigned-byte 32) at))
  (wrap 64 (+ (* (mem-read 64 at) 1000000) (mem-read 64 (+ at 8)))))

(defhle "sys_net" "setsockopt" ((fd s32) (level s32) (name s32) (val u32) (len u32))
  (let ((s (net-sock fd)) (lv (wrap 32 level)) (nm (wrap 32 name)))
    (declare (type (unsigned-byte 32) s lv nm))
    (cond ((= s net-none) (net-fail-with cpu net-ebadf))
          ((or (= val 0) (< len 4)) (net-fail-with cpu net-einval))
          ((and (= lv net-sol-socket) (= nm net-so-nbio))
           (setf (aref *net-nbio* s) (if (= (mem-read 32 val) 0) 0 1)) 0)
          ((and (= lv net-sol-socket) (or (= nm net-so-rcvtimeo) (= nm net-so-sndtimeo)))
           (if (< len 16)
               (net-fail-with cpu net-einval)
               (progn (if (= nm net-so-rcvtimeo)
                          (setf (aref *net-rcvtimeo* s) (net-timeval-us val))
                          (setf (aref *net-sndtimeo* s) (net-timeval-us val)))
                      0)))
          ((and (= lv net-sol-socket) (or (= nm net-so-type) (= nm net-so-error))) (net-fail-with cpu net-enoprotoopt))
          (t (let ((k (net-opt-slot s lv nm)))
               (declare (type (unsigned-byte 32) k))
               (when (net-first-time-p (logior (ash (logand lv #xFFFF) 16) (logand nm #xFFFF)))
                 (lib:say 1 "ps3: sys_net: the option " (hex lv 4) "/" (hex nm 4) " is kept and given back, with "
                           "no effect on the socket (once)"))
               (if (= k 32)
                   (net-fail-with cpu net-einval)
                   (progn (setf (aref *net-opt-level* k) lv (aref *net-opt-name* k) (logior (ash s 16) nm)
                                (aref *net-opt-value* k) (mem-read 32 val))
                          0)))))))

(defhle "sys_net" "getsockopt" ((fd s32) (level s32) (name s32) (val u32) (plen u32))
  (let ((s (net-sock fd)) (lv (wrap 32 level)) (nm (wrap 32 name)))
    (declare (type (unsigned-byte 32) s lv nm))
    (cond ((= s net-none) (net-fail-with cpu net-ebadf))
          ((or (= val 0) (= plen 0) (< (mem-read 32 plen) 4)) (net-fail-with cpu net-einval))
          ((and (= lv net-sol-socket) (or (= nm net-so-rcvtimeo) (= nm net-so-sndtimeo)))
           (if (< (mem-read 32 plen) 16)
               (net-fail-with cpu net-einval)
               (let ((us (if (= nm net-so-rcvtimeo) (aref *net-rcvtimeo* s) (aref *net-sndtimeo* s))))
                 (declare (type (unsigned-byte 64) us))
                 (mem-write 64 val (floor us 1000000)) (mem-write 64 (+ val 8) (mod us 1000000))
                 (mem-write 32 plen 16)
                 0)))
          (t (let ((v (cond ((/= lv net-sol-socket) #xFFFFFFFF)
                            ((= nm net-so-nbio) (aref *net-nbio* s))
                            ((= nm net-so-type) (aref *net-sock-type* s))
                            ((= nm net-so-error) 0)
                            (t #xFFFFFFFF)))
                   (k (net-opt-slot s lv nm)))
               (declare (type (unsigned-byte 32) v k))
               (when (and (= v #xFFFFFFFF) (< k 32) (= (aref *net-opt-level* k) lv))
                 (setq v (aref *net-opt-value* k)))
               (if (= v #xFFFFFFFF)
                   (net-fail-with cpu net-enoprotoopt)
                   (progn (mem-write 32 val v) (mem-write 32 plen 4) 0)))))))

(defun net-ready (fd events)
  "what descriptor FD could do of EVENTS (sys_net's POLLIN 1, POLLOUT 4), and POLLERR 8 and POLLHUP 10h
   as the state gives them (Linux's bits), POLLNVAL 20h for no socket"
  (declare (type (unsigned-byte 32) fd events))
  (let ((s (net-sock fd)))
    (declare (type (unsigned-byte 32) s))
    (if (= s net-none)
        #x20
        (let ((p (lib:net-events s)))
          (declare (type (unsigned-byte 32) p))
          (logior (if (and (/= (logand p lib:+net-pollin+) 0) (/= (logand events #x41) 0)) (logand events #x41) 0)
                  (if (and (/= (logand p lib:+net-pollout+) 0) (logbitp 2 events)) 4 0)
                  (if (/= (logand p lib:+net-pollerr+) 0) 8 0)
                  (if (/= (logand p lib:+net-pollhup+) 0) #x10 0))))))

;; socketpoll(the pollfds, their count, the milliseconds: 0 at once, below 0 for ever) -> the count ready
(defhle "sys_net" "socketpoll" ((fds u32) (n s32) (ms s32))
  (let ((ready 0))
    (declare (type (unsigned-byte 32) ready))
    (dotimes (i (if (> n 0) n 0))
      (let ((r (net-ready (mem-read 32 (+ fds (* 8 i))) (mem-read 16 (+ fds (* 8 i) 4)))))
        (declare (type (unsigned-byte 32) r))
        (mem-write 16 (+ fds (* 8 i) 6) r)
        (unless (= r 0) (setq ready (+ ready 1)))))
    (cond ((or (> ready 0) (= ms 0) (<= n 0)) (net-done cpu) ready)
          ((net-waited-p cpu (if (< ms 0) 0 (* (wrap 64 ms) 1000))) 0)
          (t (hle-retry cpu net-retry-key)))))

;; the bit of descriptor FD in the fd_set at SET (32 words of 32 bits, word FD / 32, bit FD mod 32)
(defun net-fd-bit (set fd)
  (declare (type (unsigned-byte 32) set fd))
  (and (/= set 0) (logbitp (logand fd 31) (mem-read 32 (+ set (* 4 (ash fd -5)))))))

(defun net-select-scan (rd wr ex top write)
  "the descriptors below TOP asked for in the sets RD, WR and EX (0 for none) that are ready: their count,
   #xFFFFFFFF for one that is no socket; WRITE 1 leaves each set holding its ready ones alone"
  (declare (type (unsigned-byte 32) rd wr ex top write))
  (let ((count 0) (bad nil))
    (declare (type (unsigned-byte 32) count))
    (dotimes (w (ceiling top 32))
      (let ((r-out 0) (w-out 0))
        (declare (type (unsigned-byte 32) r-out w-out))
        (dotimes (b 32)
          (let ((fd (+ (* w 32) b)))
            (declare (type (unsigned-byte 32) fd))
            (when (< fd top)
              (let ((want-r (net-fd-bit rd fd)) (want-w (net-fd-bit wr fd)))
                (when (or want-r want-w (net-fd-bit ex fd))
                  (if (= (net-sock fd) net-none)
                      (setq bad t)
                      ;; Linux's sets: read on IN, HUP or ERR; write on OUT or ERR
                      (let ((p (lib:net-events (net-sock fd))))
                        (declare (type (unsigned-byte 32) p))
                        (when (and want-r (/= (logand p (logior lib:+net-pollin+ lib:+net-pollhup+ lib:+net-pollerr+)) 0))
                          (setq r-out (logior r-out (ash 1 b)) count (+ count 1)))
                        (when (and want-w (/= (logand p (logior lib:+net-pollout+ lib:+net-pollerr+)) 0))
                          (setq w-out (logior w-out (ash 1 b)) count (+ count 1))))))))))
        (when (= write 1)
          (unless (= rd 0) (mem-write 32 (+ rd (* 4 w)) r-out))
          (unless (= wr 0) (mem-write 32 (+ wr (* 4 w)) w-out))
          (unless (= ex 0) (mem-write 32 (+ ex (* 4 w)) 0)))))
    (if bad #xFFFFFFFF count)))

;; socketselect(the descriptors' bound, the read, write and except sets, the timeout or 0 for ever) -> the
;; count ready, each set left holding its ready descriptors (none is ever exceptional: no out-of-band data)
(defhle "sys_net" "socketselect" ((nfds s32) (rd u32) (wr u32) (ex u32) (timeout u32))
  (let* ((top (if (< nfds 0) 0 (min 1024 nfds))) (ready (net-select-scan rd wr ex top 0))
         (us (if (= timeout 0) 0 (net-timeval-us timeout))))
    (declare (type (unsigned-byte 32) top ready) (type (unsigned-byte 64) us))
    (cond ((= ready #xFFFFFFFF) (net-done cpu) (net-fail-with cpu net-ebadf))
          ((or (> ready 0) (and (/= timeout 0) (= us 0)))
           (net-done cpu) (net-select-scan rd wr ex top 1))
          ((net-waited-p cpu us) (net-select-scan rd wr ex top 1))
          (t (hle-retry cpu net-retry-key)))))

;;; ---- addresses and host names ------------------------------------------------------------------
;;;; inet_addr reads BSD's forms (inet_aton's: one to four parts, each decimal, octal after a 0 or
;;;; hexadecimal after 0x, the last filling the bytes left, then the string's end or a space) and answers
;;;; the address in the network's order, the machine's own, or INADDR_NONE (0xFFFFFFFF). inet_pton reads
;;;; AF_INET's form alone (four decimal parts of 0 to 255): 1 and the four bytes at DST, 0 when SRC is not
;;;; one, -1 with EAFNOSUPPORT for another family. inet_ntoa writes an address (a struct in_addr, by
;;;; value) as four decimal parts in one string of the process, the next call's too. gethostbyname asks the network state's resolver
;;;; (src/lib/netdns.lisp: a dotted address, localhost, the host's resolver on --net host, none on the other
;;;; modes) and answers its hostent, kept for the process as BSD keeps it, or NULL with h_errno: TRY_AGAIN
;;;; (2) for EAI_AGAIN, HOST_NOT_FOUND (1) for EAI_NONAME, NO_DATA (4) for EAI_NODATA, NO_RECOVERY (3) for
;;;; the others (POSIX's netdb.h and the BSD resolver; RPCS3 leaves these to the firmware's libnet).

(defconstant net-inaddr-none #xFFFFFFFF)
(defconstant net-af-inet 2)

(defun net-inet-aton (cp)
  "BSD's inet_aton of the string at CP -> the address, or #x100000000 when it is not one"
  (declare (type (unsigned-byte 32) cp))
  (let ((i 0) (n 0) (p0 0) (p1 0) (p2 0) (v 0) (base 10) (digits 0) (bad 0) (done 0))
    (declare (type (unsigned-byte 32) i n p0 p1 p2 base digits bad done) (type (unsigned-byte 64) v))
    (loop while (and (= done 0) (= bad 0) (< i 256)) do
      (setq v 0 base 10 digits 0)
      (when (= (mem-read 8 (+ cp i)) 48)
        (setq base 8 digits 1 i (+ i 1))
        (when (or (= (mem-read 8 (+ cp i)) 120) (= (mem-read 8 (+ cp i)) 88)) (setq base 16 digits 0 i (+ i 1))))
      (loop while (and (= bad 0) (< i 256)) do
        (let* ((c (mem-read 8 (+ cp i)))
               (d (cond ((and (>= c 48) (<= c 57)) (- c 48))
                        ((and (= base 16) (>= c 97) (<= c 102)) (- c 87))
                        ((and (= base 16) (>= c 65) (<= c 70)) (- c 55))
                        (t 99))))
          (declare (type (unsigned-byte 32) c d))
          (when (>= d base) (return))
          (setq v (+ (* v base) d) i (+ i 1) digits (+ digits 1))
          (when (> v #xFFFFFFFF) (setq bad 1))))
      (cond ((= digits 0) (setq bad 1))
            ((= (mem-read 8 (+ cp i)) 46)
             (if (>= n 3)
                 (setq bad 1)
                 (progn (case n (0 (setq p0 (wrap 32 v))) (1 (setq p1 (wrap 32 v))) (t (setq p2 (wrap 32 v))))
                        (setq n (+ n 1) i (+ i 1)))))
            (t (setq done 1))))
    (let ((c (mem-read 8 (+ cp i))))
      (declare (type (unsigned-byte 32) c))
      (unless (or (= c 0) (= c 32) (and (>= c 9) (<= c 13))) (setq bad 1)))
    (cond ((= bad 1) #x100000000)
          ((= n 0) v)
          ((= n 1) (if (or (> p0 255) (> v #xFFFFFF)) #x100000000 (logior (ash p0 24) v)))
          ((= n 2) (if (or (> p0 255) (> p1 255) (> v #xFFFF)) #x100000000 (logior (ash p0 24) (ash p1 16) v)))
          (t (if (or (> p0 255) (> p1 255) (> p2 255) (> v 255))
                 #x100000000
                 (logior (ash p0 24) (ash p1 16) (ash p2 8) v))))))

(defhle "sys_net" "inet_addr" ((cp u32))
  (:returns u32)
  (if (= cp 0)
      net-inaddr-none
      (let ((a (net-inet-aton cp)))
        (declare (type (unsigned-byte 64) a))
        (if (> a #xFFFFFFFF) net-inaddr-none (wrap 32 a)))))

(defun net-name-from (ea)
  "the NUL-ended string at EA as the resolver's name -> its length, or 256 when it is longer than 255"
  (declare (type (unsigned-byte 32) ea))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop while (and (< n 256) (/= (mem-read 8 (+ ea n)) 0)) do
      (when (< n 255) (setf (aref lib:*net-name* n) (mem-read 8 (+ ea n))))
      (setq n (+ n 1)))
    (setq lib:*net-name-len* (min n 255))
    n))

(defhle "sys_net" "inet_pton" ((af s32) (src u32) (dst u32))
  (:returns s32)
  (cond ((/= af net-af-inet)
         (lib:say 1 "ps3: sys_net: inet_pton of family " (dec af) ", not AF_INET (2), the one the console reads: "
                  "EAFNOSUPPORT")
         (wrap 32 (net-fail-with cpu net-eafnosupport)))
        ((or (= src 0) (= dst 0) (> (net-name-from src) 255)) 0)
        (t (let ((a (lib:net-name-ipv4)))
             (declare (type (unsigned-byte 64) a))
             (if (> a #xFFFFFFFF)
                 0
                 (progn (dotimes (k 4) (mem-write 8 (+ dst k) (ldb (byte 8 (- 24 (* 8 k))) a))) 1))))))

;; inet_ntoa's string, kept for the process as BSD keeps it (0: no call yet)
(declaim (type (unsigned-byte 32) *net-ntoa*))
(defparameter *net-ntoa* 0)

(defhle "sys_net" "inet_ntoa" ((in u32))
  (:returns u32)
  (when (= *net-ntoa* 0) (setq *net-ntoa* (hle-alloc 16 16)))
  (if (= *net-ntoa* 0)
      (progn (lib:say 0 "ps3: sys_net: no room in HLE memory for inet_ntoa's string: NULL") 0)
      (let ((at *net-ntoa*))
        (declare (type (unsigned-byte 32) at))
        (dotimes (k 4)
          (let ((v (ldb (byte 8 (- 24 (* 8 k))) in)))
            (declare (type (unsigned-byte 32) v))
            (when (> k 0) (mem-write 8 at 46) (setq at (+ at 1)))
            (when (>= v 100) (mem-write 8 at (+ 48 (floor v 100))) (setq at (+ at 1)))
            (when (>= v 10) (mem-write 8 at (+ 48 (mod (floor v 10) 10))) (setq at (+ at 1)))
            (mem-write 8 at (+ 48 (mod v 10)))
            (setq at (+ at 1))))
        (mem-write 8 at 0)
        *net-ntoa*)))

;; the hostent kept for the process: hostent {h_name, h_aliases, h_addrtype, h_length, h_addr_list} at 0,
;; the empty alias list at 32, the address list at 40 (16 and its end), the addresses at 112, the name at 176
(declaim (type (unsigned-byte 32) *net-hostent*))
(defparameter *net-hostent* 0)

(defun net-h-fail (cpu h)
  "NULL, with H in libnet's h_errno"
  (declare (type ppu cpu) (type (unsigned-byte 32) h))
  (mem-write 32 (wrap 32 (+ (- (hle-gpr cpu 13) tls-system-area tls-r13-bias) #x28)) h)
  0)

(defhle "sys_net" "gethostbyname" ((name u32))
  (:returns u32)
  (cond ((or (= name 0) (> (net-name-from name) 255)) (net-h-fail cpu 1))
        (t (let ((g (lib:net-resolve 0 0)))
             (declare (type (unsigned-byte 32) g))
             (cond ((= g lib::+eai-again+) (net-h-fail cpu 2))
                   ((= g lib::+eai-noname+) (net-h-fail cpu 1))
                   ((= g lib::+eai-nodata+) (net-h-fail cpu 4))
                   ((/= g 0) (net-h-fail cpu 3))
                   (t (when (= *net-hostent* 0) (setq *net-hostent* (hle-alloc 512 16)))
                      (if (= *net-hostent* 0)
                          (progn (lib:say 0 "ps3: sys_net: no room in HLE memory for gethostbyname's hostent: "
                                          "NO_RECOVERY")
                                 (net-h-fail cpu 3))
                          (let ((h *net-hostent*) (n (min lib:*net-naddr* 16)))
                            (declare (type (unsigned-byte 32) h n))
                            (guest-fill h 512 0)
                            (dotimes (i lib:*net-name-len*) (mem-write 8 (+ h 176 i) (aref lib:*net-name* i)))
                            (mem-write 32 h (+ h 176))
                            (mem-write 32 (+ h 4) (+ h 32))
                            (mem-write 32 (+ h 8) net-af-inet)
                            (mem-write 32 (+ h 12) 4)
                            (mem-write 32 (+ h 16) (+ h 40))
                            (dotimes (k n)
                              (mem-write 32 (+ h 112 (* 4 k)) (aref lib:*net-addrs* k))
                              (mem-write 32 (+ h 40 (* 4 k)) (+ h 112 (* 4 k))))
                            h))))))))

;;; ---- cellNetCtl ---------------------------------------------------------------------------

(defconstant cell_net_ctl_error_not_initialized #x80130101)
(defconstant cell_net_ctl_error_not_terminated #x80130102)
(defconstant cell_net_ctl_error_invalid_addr #x80130107)
(defconstant cell_net_ctl_error_handler_max #x80130103)
(defconstant cell_net_ctl_state_disconnected 0)
(defconstant cell_net_ctl_error_not_connected #x80130108)
(defconstant cell_net_ctl_error_id_not_found #x80130104)
(defconstant cell_net_ctl_error_invalid_id #x80130105)
(defconstant cell_net_ctl_error_invalid_type #x8013010A)
(defconstant cell_net_ctl_error_invalid_size #x8013010B)
(defconstant cell_net_ctl_error_net_disabled #x80130181)
(defconstant cell_net_ctl_error_net_not_connected #x80130182)
(defconstant cell_net_ctl_info_ether_addr 2)
(defconstant net-ctl-handler-max 4)            ; handler ids are 0..3

(declaim (type (unsigned-byte 32) *netctl-init*)
         (type (simple-array (unsigned-byte 32) (4)) *netctl-handler*))
(defparameter *netctl-init* 0)
;; the handlers' OPDs, 0 for a free id: kept, never called with no network
(defparameter *netctl-handler* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))

(declaim (type (unsigned-byte 32) *netctl-dialog* *netctl-dialog-result*))
(defparameter *netctl-dialog* 0)               ; 1 while a network start dialog is loaded
;; what the last one ended with; before any, that there is no connection: 0 would say there is one
(defparameter *netctl-dialog-result* cell_net_ctl_error_net_disabled)

(defun netctl-reset ()
  (setq *netctl-init* 0 *netctl-dialog* 0 *netctl-dialog-result* cell_net_ctl_error_net_disabled)
  (dotimes (i net-ctl-handler-max) (setf (aref *netctl-handler* i) 0)))

(defun net-reset ()
  (setq *net-init* 0)
  (net-sockets-reset)
  (netctl-reset))

(defhle "cellNetCtl" "cellNetCtlInit" ()
  (cond ((= *netctl-init* 1) cell_net_ctl_error_not_terminated)
        (t (setq *netctl-init* 1) cell_ok)))

(defhle "cellNetCtl" "cellNetCtlTerm" ()
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        (t (netctl-reset) cell_ok)))

(defhle "cellNetCtl" "cellNetCtlGetState" ((state u32))
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        ((= state 0) cell_net_ctl_error_invalid_addr)
        (t (mem-write 32 state cell_net_ctl_state_disconnected) cell_ok)))

(defhle "cellNetCtl" "cellNetCtlAddHandler" ((handler u32) (arg u32) (hid u32))
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        ((= hid 0) cell_net_ctl_error_invalid_addr)
        (t (dotimes (i net-ctl-handler-max cell_net_ctl_error_handler_max)
             (when (= (aref *netctl-handler* i) 0)
               (setf (aref *netctl-handler* i) handler)
               (mem-write 32 hid i)
               (return cell_ok))))))

(defhle "cellNetCtl" "cellNetCtlDelHandler" ((hid s32))
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        ((or (< hid 0) (>= hid net-ctl-handler-max)) cell_net_ctl_error_invalid_id)
        ((= (aref *netctl-handler* hid) 0) cell_net_ctl_error_id_not_found)
        (t (setf (aref *netctl-handler* hid) 0) cell_ok)))

;; With the cable out, every piece of information but the console's ethernet address is
;; CELL_NET_CTL_ERROR_NOT_CONNECTED, as RPCS3's cellNetCtlGetInfo answers a disconnected console (facts only).
;; There is no console's address to read: the answer is a made-up 02:00:00:00:00:01 (a locally
;; administered one), said once.
(defhle "cellNetCtl" "cellNetCtlGetInfo" ((code s32) (info u32))
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        ((= info 0) cell_net_ctl_error_invalid_addr)
        ((= code cell_net_ctl_info_ether_addr)
         (when (net-first-time-p #x45544852)
           (lib:say 1 "ps3: cellNetCtlGetInfo answers a made-up ethernet address 02:00:00:00:00:01 (no console's "
                    "to read)"))
         (mem-write 8 info 2)
         (dotimes (k 4) (mem-write 8 (+ info 1 k) 0))
         (mem-write 8 (+ info 5) 1)
         cell_ok)
        (t cell_net_ctl_error_not_connected)))

;;;; The network start dialog: the system's, over the game, which connects the console (type 0) or signs it in to
;;;; PSN too (type 1). The game asks for it, hears by sysutil events that it is there (LOADED) and that it ended
;;;; (FINISHED), reads its result as it unloads it, and hears that it is gone (UNLOADED); a game that waits for one
;;;; of the events and gets none stays on its connecting screen. The checks are the firmware's libnetctl.sprx's, in
;;;; its order; what the system does is its vsh.self's ([PS3NETCTL]): a second dialog over the first
;;;; is CELL_SYSUTIL_ERROR_STATUS, and with the console's Internet connection disabled in its settings, as here where
;;;; there is no network, the dialog says so, ends when the user leaves it and gives NET_DISABLED, or
;;;; NET_NOT_CONNECTED to a program of an SDK before 2.00. No screen shows it here: it is there and ends at once.

(defconstant cell_sysutil_net_ctl_netstart_loaded #x0801)
(defconstant cell_sysutil_net_ctl_netstart_finished #x0802)
(defconstant cell_sysutil_net_ctl_netstart_unloaded #x0803)
(defconstant cell_net_ctl_netstart_type_np 1)

(define-guest-struct net-start-param (:pack 4) (size u32) (type s32) (cid u32))
(define-guest-struct net-start-result (:pack 4) (size u32) (result u32))

(defun netctl-post (status)
  "a sysutil event of the dialog; one the full queue loses is said"
  (declare (type (unsigned-byte 64) status))
  (when (= (sysutil-post-event status 0) 0)
    (lib:say 0 "ps3: cellNetCtl: the sysutil event " (hex status 4) " is lost: the event queue is full"))
  nil)

(defhle "cellNetCtl" "cellNetCtlNetStartDialogLoadAsync" ((param u32))
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        ((= param 0) cell_net_ctl_error_invalid_addr)
        ((> (guest-ref net-start-param type param) cell_net_ctl_netstart_type_np) cell_net_ctl_error_invalid_type)
        ((/= (guest-ref net-start-param size param) (guest-sizeof net-start-param)) cell_net_ctl_error_invalid_size)
        ((= *netctl-dialog* 1) cell_sysutil_error_status)
        (t (setq *netctl-dialog* 1
                 *netctl-dialog-result* (if (> *process-sdk-version* #x1FFFFF)
                                            cell_net_ctl_error_net_disabled
                                            cell_net_ctl_error_net_not_connected))
           (lib:say 1 "ps3: the network start dialog ends at once: no network to connect")
           (netctl-post cell_sysutil_net_ctl_netstart_loaded)
           (netctl-post cell_sysutil_net_ctl_netstart_finished)
           cell_ok)))

;; the dialog has ended by the time a game can abort it
(defhle "cellNetCtl" "cellNetCtlNetStartDialogAbortAsync" ()
  (if (= *netctl-init* 0) cell_net_ctl_error_not_initialized cell_ok))

(defhle "cellNetCtl" "cellNetCtlNetStartDialogUnloadAsync" ((result u32))
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        ((= result 0) cell_net_ctl_error_invalid_addr)
        ((/= (guest-ref net-start-result size result) (guest-sizeof net-start-result))
         cell_net_ctl_error_invalid_size)
        (t (guest-set net-start-result result result *netctl-dialog-result*)
           (setq *netctl-dialog* 0)
           (netctl-post cell_sysutil_net_ctl_netstart_unloaded)
           cell_ok)))

;;; ---- LV2 sys_net_bnet_* & control syscalls (700..726) ----------------------------

(deflv2 700 "sys_net_bnet_accept" ((fd s32) (addr u32) (plen u32))
  (net-lv2-answer (call-hle "sys_net" "accept" cpu fd addr plen)))

(deflv2 701 "sys_net_bnet_bind" ((fd s32) (addr u32) (len u32))
  (net-lv2-answer (call-hle "sys_net" "bind" cpu fd addr len)))

(deflv2 702 "sys_net_bnet_connect" ((fd s32) (addr u32) (len u32))
  (net-lv2-answer (call-hle "sys_net" "connect" cpu fd addr len)))

(deflv2 703 "sys_net_bnet_getpeername" ((fd s32) (addr u32) (plen u32))
  (net-lv2-answer (call-hle "sys_net" "getpeername" cpu fd addr plen)))

(deflv2 704 "sys_net_bnet_getsockname" ((fd s32) (addr u32) (plen u32))
  (net-lv2-answer (call-hle "sys_net" "getsockname" cpu fd addr plen)))

(deflv2 705 "sys_net_bnet_getsockopt" ((fd s32) (level s32) (name s32) (val u32) (plen u32))
  (net-lv2-answer (call-hle "sys_net" "getsockopt" cpu fd level name val plen)))

(deflv2 706 "sys_net_bnet_listen" ((fd s32) (backlog s32))
  (net-lv2-answer (call-hle "sys_net" "listen" cpu fd backlog)))

(deflv2 707 "sys_net_bnet_recvfrom" ((fd s32) (buf u32) (len u32) (flags s32) (addr u32) (plen u32))
  (net-lv2-answer (call-hle "sys_net" "recvfrom" cpu fd buf len flags addr plen)))

(deflv2 708 "sys_net_bnet_recvmsg" ((fd s32) (msg u32) (flags s32))
  (wrap 32 (- 0 net-ewouldblock)))

(deflv2 709 "sys_net_bnet_sendmsg" ((fd s32) (msg u32) (flags s32))
  (wrap 32 (- 0 net-einval)))

(deflv2 710 "sys_net_bnet_sendto" ((fd s32) (buf u32) (len u32) (flags s32) (addr u32) (alen u32))
  (net-lv2-answer (call-hle "sys_net" "sendto" cpu fd buf len flags addr alen)))

(deflv2 711 "sys_net_bnet_setsockopt" ((fd s32) (level s32) (name s32) (val u32) (len u32))
  (net-lv2-answer (call-hle "sys_net" "setsockopt" cpu fd level name val len)))

(deflv2 712 "sys_net_bnet_shutdown" ((fd s32) (how s32))
  (net-lv2-answer (call-hle "sys_net" "shutdown" cpu fd how)))

(deflv2 713 "sys_net_bnet_socket" ((family s32) (type s32) (protocol s32))
  (net-lv2-answer (call-hle "sys_net" "socket" cpu family type protocol)))

(deflv2 714 "sys_net_bnet_close" ((fd s32))
  (net-lv2-answer (call-hle "sys_net" "socketclose" cpu fd)))

(deflv2 715 "sys_net_bnet_poll" ((fds u32) (n s32) (ms s32))
  (net-lv2-answer (call-hle "sys_net" "socketpoll" cpu fds n ms)))

(deflv2 716 "sys_net_bnet_select" ((nfds s32) (rd u32) (wr u32) (ex u32) (timeout u32))
  (net-lv2-answer (call-hle "sys_net" "socketselect" cpu nfds rd wr ex timeout)))

(deflv2 721 "sys_net_abort" ((type s32) (arg u64) (flags s32))
  (if (or (< type 0) (> type 4)) (wrap 32 (- 0 net-einval)) cell_ok))

(deflv2 722 "sys_net_infoctl" ((cmd s32) (arg u32))
  (if (and (= cmd 6) (= arg 0)) (wrap 32 (- 0 net-einval)) cell_ok))

(deflv2 723 "sys_net_control" ((a1 u32) (a2 s32) (a3 u32) (a4 s32))
  cell_ok)

(deflv2 724 "sys_net_bnet_ioctl" ((a1 s32) (a2 u32) (a3 u32))
  cell_ok)

(deflv2 725 "sys_net_bnet_sysctl" ((a1 u32) (a2 u32) (a3 u32) (a4 u32) (a5 u32) (a6 u32))
  cell_ok)

(deflv2 726 "sys_net_eurus_post_command" ((a1 s32) (a2 u32) (a3 u32))
  cell_ok)
