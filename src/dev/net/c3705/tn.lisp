;;;; tn.lisp - the 3705's client: a Telnet or TN3270 connection on LPORT that is the remote NCP's switched PU and LU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each controller listens on its LPORT (at LHOST, all addresses by default)
;;;; and takes one client at a time, as Hercules' 3705 does ([HYPERION]
;;;; comm3705.c, telnet_thread, connect_client, negotiate, commadpt_read_tty;
;;;; facts only). The sockets are the run's (src/lib/net.lisp, `--net'): with
;;;; `loop' only the kit itself can connect, with `lan' or `host' a terminal
;;;; emulator of the host can. LPORT 0 opens no port (Hercules binds a port the
;;;; host chooses).
;;;;
;;;; The negotiation, Telnet's commands and options ([RFC854]; the numbers as
;;;; [HYPERION] comm3705.c lists them): DO TERMINAL-TYPE (24), expect WILL
;;;; TERMINAL-TYPE, SB TERMINAL-TYPE SEND, and the answer SB TERMINAL-TYPE IS
;;;; name SE (a WILL NAWS before it is left). A name that does not start with
;;;; "IBM-" is a line-mode client ("ANSI" first: WONT ECHO, expect DONT ECHO).
;;;; "IBM-DYNAMIC" and "IBM-" with 3270, 3277, 3278, 3279, 3178, 3179, 3180 or
;;;; 3287 (then "-1" to "-5" when a "-" follows) are 3270s: DO EOR and WILL EOR
;;;; (25), expect WILL EOR and DO EOR, DO BINARY and WILL BINARY (0), expect
;;;; WILL BINARY and DO BINARY (or the two the other way, as MVS's TCP/IP sends
;;;; them, [RFC1576]). Any other name, or an answer not expected, ends the
;;;; connection. A 3287 is a printer: it is negotiated as a 3270 and then served
;;;; as a line-mode client, as Hercules serves it.
;;;;
;;;; Connected, the client is greeted (a 3270 with an Erase/Write of one line,
;;;; a line-mode client with a line; the 3287 not), and the NCP sends REQCONT
;;;; (piu.lisp). Its bytes then make records: a 3270's end at IAC EOR, a
;;;; line-mode client's at a CR, each byte from Latin-1 to EBCDIC (code page
;;;; 037, [CP037]). IAC IAC is the byte X'FF'; IAC IP (244) makes the NCP send
;;;; SIG; to IAC WILL x the controller answers IAC DONT x, to IAC DO x IAC WONT
;;;; x. IAC WONT x and IAC DONT x take their option byte and IAC SB ... IAC SE
;;;; is left, as [RFC854] says (Hercules reads those bytes as data). Each record
;;;; goes to the host at once (piu-input).
;;;;
;;;; The host's data for the LU go to the client: to a 3270 as they are, each
;;;; X'FF' doubled and IAC EOR after the chain's last RU; to a line-mode client
;;;; from EBCDIC to Latin-1. ANA tells a line-mode client "VTAM CONNECTION
;;;; ACCEPTED - NETWORK NODE= nnnn", DACTLU and ABCONN "VTAM CONNECTION
;;;; TERMINATED" and end the connection (no INOP). A connection the client ends
;;;; makes the NCP send INOP. Bytes a send cannot take now are lost, counted.

(in-package :dev.net.c3705)

(defconstant +tn-idle+ 0)               ; listening, no client
(defconstant +tn-will-tt+ 1)            ; DO TERMINAL-TYPE sent
(defconstant +tn-tt-is+ 2)              ; SB TERMINAL-TYPE SEND sent
(defconstant +tn-dont-echo+ 3)          ; WONT ECHO sent
(defconstant +tn-eor+ 4)                ; DO EOR WILL EOR sent
(defconstant +tn-bin+ 5)                ; DO BINARY WILL BINARY sent
(defconstant +tn-data+ 6)               ; connected
(defconstant +tn-closed+ 7)             ; no port: LPORT 0, or the port did not open
(defconstant +tn-acc+ 512)              ; negotiation bytes held
(defconstant +tn-out+ 8192)             ; one unit's output buffer, in flat memory
(defconstant +tn-inb+ 1024)             ; one unit's input buffer
(defconstant +net-again+ 11)            ; Linux's EAGAIN, as src/lib/net.lisp answers it
(defconstant +iac+ #xFF)

(declaim (type (simple-array u32 (4)) *tn-lsock* *tn-sock* *tn-lhost* *tn-outn*)
         (type (simple-array u16 (4)) *tn-lport* *tn-accn*)
         (type (simple-array u8 (4)) *tn-state* *tn-iac* *tn-cmd* *tn-eol* *tn-eor* *tn-class*)
         (type (simple-array u8 (2048)) *tn-acc*)
         (type u32 *tn-flat*))
(defvar *tn-lsock* (make-array 4 :element-type 'u32 :initial-element +net-fail+) "the listening socket")
(defvar *tn-sock* (make-array 4 :element-type 'u32 :initial-element +net-fail+) "the client's socket")
(defvar *tn-lhost* (make-array 4 :element-type 'u32 :initial-element 0) "LHOST, IPv4 in the host's order; 0 all")
(defvar *tn-lport* (make-array 4 :element-type 'u16 :initial-element 0))
(defvar *tn-state* (make-array 4 :element-type 'u8 :initial-element 0))
(defvar *tn-iac* (make-array 4 :element-type 'u8 :initial-element 0)
  "after IAC: 1; after WILL or DO 2, WONT or DONT 3; in SB 4, in SB after IAC 5")
(defvar *tn-cmd* (make-array 4 :element-type 'u8 :initial-element 0) "the WILL or DO before its option")
(defvar *tn-eol* (make-array 4 :element-type 'u8 :initial-element 0))
(defvar *tn-eor* (make-array 4 :element-type 'u8 :initial-element 0))
(defvar *tn-class* (make-array 4 :element-type 'u8 :initial-element 0) "the terminal: K line mode, D 3270, P 3287")
(defvar *tn-acc* (make-array 2048 :element-type 'u8 :initial-element 0) "the negotiation's bytes, 512 a unit")
(defvar *tn-accn* (make-array 4 :element-type 'u16 :initial-element 0))
(defvar *tn-outn* (make-array 4 :element-type 'u32 :initial-element 0) "bytes in the output buffer")
(defparameter *tn-flat* 0 "the units' output buffers, then their input buffers, in flat memory")

(defun tn-out-at (u)
  (declare (type u32 u))
  (+ *tn-flat* (* u +tn-out+)))

(defun tn-in-at (u)
  (declare (type u32 u))
  (+ *tn-flat* (* +c3705-units+ +tn-out+) (* u +tn-inb+)))

(defun tn-flush (u)
  "the output buffer to the client; what the socket does not take now is lost (counted)"
  (declare (type u32 u))
  (let ((n (aref *tn-outn* u)) (sent 0) (s (aref *tn-sock* u)))
    (declare (type u32 n sent s))
    (loop while (and (< sent n) (/= s +net-fail+))
          do (let ((r (net-send s (+ (tn-out-at u) sent) (- n sent) 0 0)))
               (declare (type u32 r))
               (if (or (= r +net-fail+) (= r 0))
                   (progn
                     (setq *c3705-lost* (+ *c3705-lost* 1))
                     (when (ca-say-once 1)
                       (say 1 "3705 " (hex (aref *ca-addr* u) 4) ": the client takes no more bytes now: "
                            (udec (- n sent)) " lost"))
                     (setq s +net-fail+))
                   (setq sent (+ sent r)))))
    (setf (aref *tn-outn* u) 0))
  nil)

(defun tn-put (u b)
  (declare (type u32 u b))
  (when (>= (aref *tn-outn* u) +tn-out+) (tn-flush u))
  (mem-write 8 (+ (tn-out-at u) (aref *tn-outn* u)) b)
  (setf (aref *tn-outn* u) (+ (aref *tn-outn* u) 1))
  nil)

(defun tn-put3 (u a b c)
  (declare (type u32 u a b c))
  (tn-put u a) (tn-put u b) (tn-put u c)
  nil)

(defmacro tn-put-text (u s &optional ebcdic)
  "the characters of literal S to unit U's client, in Latin-1 or EBCDIC"
  `(progn ,@(loop for c across s
                  collect (if ebcdic `(tn-put ,u (latin1-ebcdic ,(char-code c))) `(tn-put ,u ,(char-code c))))))

(defun tn-put-hex (u v ebcdic)
  "V's four hex digits"
  (declare (type u32 u v ebcdic))
  (dotimes (i 4)
    (let* ((d (logand (ash v (- (* 4 (- 3 i)))) 15)) (c (if (< d 10) (+ 48 d) (+ 55 d))))
      (declare (type u32 d c))
      (tn-put u (if (= ebcdic 1) (latin1-ebcdic c) c))))
  nil)

(defun tn-drop (u)
  "the client's socket closed: the controller listens again"
  (declare (type u32 u))
  (unless (= (aref *tn-sock* u) +net-fail+)
    (net-close (aref *tn-sock* u)))
  (setf (aref *tn-sock* u) +net-fail+ (aref *tn-state* u) +tn-idle+ (aref *tn-accn* u) 0
        (aref *tn-iac* u) 0 (aref *tn-eol* u) 0 (aref *tn-eor* u) 0 (aref *tn-outn* u) 0
        (aref *ca-rlen* u) 0)
  nil)

(defun tn-connected-p (u)
  (declare (type u32 u))
  (= (aref *tn-state* u) +tn-data+))

;;; ---- the port ---------------------------------------------------------------------------------

(defun tn-open (u)
  "unit U's port opened for clients, when it has one"
  (declare (type u32 u))
  (if (= (aref *tn-lport* u) 0)
      (setf (aref *tn-state* u) +tn-closed+)
      (let ((s (net-open +net-inet+ +net-stream+ 6)))
        (declare (type u32 s))
        (if (= s +net-fail+)
            (progn
              (say 0 "3705 " (hex (aref *ca-addr* u) 4) ": no socket for port " (udec (aref *tn-lport* u))
                   " (error " (udec *net-error*) "; --net off has none)")
              (setf (aref *tn-state* u) +tn-closed+))
            (progn
              (net-addr-v4 (aref *tn-lhost* u) (aref *tn-lport* u))
              (if (or (= (net-bind s) +net-fail+) (= (net-listen s 10) +net-fail+))
                  (progn
                    (say 0 "3705 " (hex (aref *ca-addr* u) 4) ": port " (udec (aref *tn-lport* u))
                         " does not open (error " (udec *net-error*) ")")
                    (net-close s)
                    (setf (aref *tn-state* u) +tn-closed+))
                  (progn
                    (say 1 "3705 " (hex (aref *ca-addr* u) 4) ": clients on port " (udec (aref *tn-lport* u)))
                    (setf (aref *tn-lsock* u) s (aref *tn-state* u) +tn-idle+)))))))
  nil)

;;; ---- the negotiation --------------------------------------------------------------------------

(defun acc (u i)
  (declare (type u32 u i))
  (aref *tn-acc* (+ (* u +tn-acc+) i)))

(defun acc-take (u n)
  "the first N bytes of the negotiation's left"
  (declare (type u32 u n))
  (let ((have (aref *tn-accn* u)) (b (* u +tn-acc+)))
    (declare (type u32 have b))
    (dotimes (i (- have n)) (setf (aref *tn-acc* (+ b i)) (aref *tn-acc* (+ b n i))))
    (setf (aref *tn-accn* u) (- have n)))
  nil)

(defun acc-is (u a0 a1 a2)
  (declare (type u32 u a0 a1 a2))
  (and (= (acc u 0) a0) (= (acc u 1) a1) (= (acc u 2) a2)))

(defun acc-is6 (u a b c d e f)
  (declare (type u32 u a b c d e f))
  (and (acc-is u a b c) (= (acc u 3) d) (= (acc u 4) e) (= (acc u 5) f)))

(defmacro acc-text-p (u at s)
  "the bytes at AT of the negotiation are the ASCII characters of literal S"
  `(and ,@(loop for c across s for i from 0 collect `(= (acc ,u (+ ,at ,i)) ,(char-code c)))))

(defun tt-model-p (u at)
  "the four characters at AT of the terminal type name a 3270 model"
  (declare (type u32 u at))
  (let ((m (logior (ash (acc u at) 24) (ash (acc u (+ at 1)) 16) (ash (acc u (+ at 2)) 8) (acc u (+ at 3)))))
    (declare (type u32 m))
    ;; "3270" "3277" "3278" "3279" "3178" "3179" "3180" "3287", ASCII
    (or (= m #x33323730) (= m #x33323737) (= m #x33323738) (= m #x33323739)
        (= m #x33313738) (= m #x33313739) (= m #x33313830) (= m #x33323837))))

(defun tn-welcome (u)
  "the client connected: its greeting, and REQCONT"
  (declare (type u32 u))
  (let ((cls (aref *tn-class* u)))
    (declare (type u8 cls))
    (setf (aref *tn-state* u) +tn-data+ (aref *ca-3270* u) (if (= cls 68) 1 0))
    (cond ((= cls 68)
           ;; Erase/Write, WCC, SBA row 1 column 1, a protected field, the line, IAC EOR
           (tn-put3 u #xF5 #x40 #x11) (tn-put3 u #x40 #x40 #x1D) (tn-put u #x60)
           (tn-put-text u "xspe 3705 " t) (tn-put-hex u (aref *ca-addr* u) 1)
           (tn-put u +iac+) (tn-put u #xEF))
          ((= cls 75)
           (tn-put-text u "xspe 3705 ") (tn-put-hex u (aref *ca-addr* u) 0) (tn-put u 13) (tn-put u 10)))
    (tn-flush u)
    (if (= cls 68)
        (say 1 "3705 " (hex (aref *ca-addr* u) 4) ": a 3270 client")
        (say 1 "3705 " (hex (aref *ca-addr* u) 4) ": a line-mode client"))
    (piu-reqcont u (if (= cls 68) 2 1)))
  nil)

(defun tn-negotiate (u)
  "the negotiation goes on with the bytes held -> nil; the connection is ended when they are not expected"
  (declare (type u32 u))
  (let ((st (aref *tn-state* u)) (n (aref *tn-accn* u)))
    (declare (type u8 st) (type u32 n))
    (cond
      ((= st +tn-will-tt+)
       (when (>= n 3)
         (if (acc-is u +iac+ 251 24)
             (progn (acc-take u 3)
                    (tn-put3 u +iac+ 250 24) (tn-put3 u 1 +iac+ 240) (tn-flush u)
                    (setf (aref *tn-state* u) +tn-tt-is+))
             (tn-drop u))))
      ((= st +tn-tt-is+)
       ;; WILL NAWS left
       (when (and (>= n 3) (acc-is u +iac+ 251 31)) (acc-take u 3) (setq n (- n 3)))
       (let ((se n))
         (declare (type u32 se))
         (dotimes (i n) (when (and (= se n) (> i 0) (= (acc u (- i 1)) +iac+) (= (acc u i) 240)) (setq se (- i 1))))
         (cond
           ((and (= se n) (>= n +tn-acc+)) (tn-drop u))
           ((= se n) nil)
           ((not (and (>= se 4) (acc-is u +iac+ 250 24) (= (acc u 3) 0))) (tn-drop u))
           ;; the name at 4 .. SE
           ((not (and (>= se 8) (acc-text-p u 4 "IBM-")))
            (let ((ansi (and (>= se 8) (acc-text-p u 4 "ANSI"))))
              (acc-take u (+ se 2))
              (setf (aref *tn-class* u) 75)
              (if ansi
                  (progn (tn-put3 u +iac+ 252 1) (tn-flush u) (setf (aref *tn-state* u) +tn-dont-echo+))
                  (tn-welcome u))))
           (t
            (let ((ok (or (and (>= se 15) (acc-text-p u 8 "DYNAMIC"))
                          (and (>= se 12) (tt-model-p u 8)
                               (or (= se 12) (/= (acc u 12) 45)
                                   (and (> se 13) (>= (acc u 13) 49) (<= (acc u 13) 53)))))))
              (if (not ok)
                  (tn-drop u)
                  (progn
                    (setf (aref *tn-class* u)
                          (if (and (>= se 12) (acc-text-p u 8 "3287")) 80 68))
                    (acc-take u (+ se 2))
                    (tn-put3 u +iac+ 253 25) (tn-put3 u +iac+ 251 25) (tn-flush u)
                    (setf (aref *tn-state* u) +tn-eor+))))))))
      ((= st +tn-dont-echo+)
       (when (>= n 3)
         (if (acc-is u +iac+ 254 1) (progn (acc-take u 3) (tn-welcome u)) (tn-drop u))))
      ((= st +tn-eor+)
       (when (>= n 6)
         (if (acc-is6 u +iac+ 251 25 +iac+ 253 25)
             (progn (acc-take u 6)
                    (tn-put3 u +iac+ 253 0) (tn-put3 u +iac+ 251 0) (tn-flush u)
                    (setf (aref *tn-state* u) +tn-bin+))
             (tn-drop u))))
      ((= st +tn-bin+)
       (when (>= n 6)
         (if (or (acc-is6 u +iac+ 251 0 +iac+ 253 0) (acc-is6 u +iac+ 253 0 +iac+ 251 0))
             (progn (acc-take u 6) (tn-welcome u))
             (tn-drop u))))))
  nil)

;;; ---- the client's data ------------------------------------------------------------------------

(defun tn-in-byte (u c)
  "one data byte of a record"
  (declare (type u32 u c))
  (let ((r (aref *ca-rlen* u)))
    (declare (type u32 r))
    (if (>= r +in-max+)
        (setq *c3705-lost* (+ *c3705-lost* 1))
        (progn
          (setf (aref *ca-in* (+ (* u +in-max+) r)) c)
          (setf (aref *ca-rlen* u) (+ r 1)))))
  nil)

(defun tn-data (u at n)
  "N bytes from the client at flat AT: Telnet's commands, the record's bytes, the record to the host"
  (declare (type u32 u at n))
  (let ((is3270 (aref *ca-3270* u)))
    (declare (type u8 is3270))
    (dotimes (i n)
      (let ((c (mem-read 8 (+ at i))) (st (aref *tn-iac* u)))
        (declare (type u32 c) (type u8 st))
        (cond
          ((= st 2)
           (tn-put3 u +iac+ (if (= (aref *tn-cmd* u) 253) 252 254) c)
           (setf (aref *tn-iac* u) 0))
          ((= st 3) (setf (aref *tn-iac* u) 0))
          ((= st 4) (when (= c +iac+) (setf (aref *tn-iac* u) 5)))
          ((= st 5) (setf (aref *tn-iac* u) (if (= c 240) 0 4)))
          ((= st 1)
           (setf (aref *tn-iac* u) 0)
           (cond ((or (= c 251) (= c 253)) (setf (aref *tn-iac* u) 2 (aref *tn-cmd* u) c))
                 ((or (= c 252) (= c 254)) (setf (aref *tn-iac* u) 3))
                 ((= c 250) (setf (aref *tn-iac* u) 4))
                 ((= c 244) (setf (aref *ca-sig* u) 1))
                 ((= c #xEF) (setf (aref *tn-eor* u) 1))
                 ((= c +iac+) (tn-in-byte u +iac+))))
          ((= c +iac+) (setf (aref *tn-iac* u) 1))
          ((= is3270 1) (tn-in-byte u c))
          (t
           (when (= c 13) (setf (aref *tn-eol* u) 1))
           (tn-in-byte u (latin1-ebcdic c))))))
    (tn-flush u)
    ;; a record: a 3270's at IAC EOR, a line's at a CR
    (when (and (> (aref *ca-rlen* u) 0)
               (or (and (= is3270 1) (= (aref *tn-eor* u) 1))
                   (and (= is3270 0) (= (aref *tn-eol* u) 1))))
      (let ((r (aref *ca-rlen* u)))
        (declare (type u32 r))
        (setf (aref *ca-rlen* u) 0)
        (piu-input u r)))
    (setf (aref *tn-eol* u) 0 (aref *tn-eor* u) 0))
  nil)

(defun tn-poll (u)
  "unit U's port and client: a connection taken, the negotiation's or the data's bytes read"
  (declare (type u32 u))
  (let ((st (aref *tn-state* u)))
    (declare (type u8 st))
    (cond
      ((= st +tn-closed+) nil)
      ((= st +tn-idle+)
       (unless (= (aref *tn-lsock* u) +net-fail+)
         (let ((c (net-accept (aref *tn-lsock* u))))
           (declare (type u32 c))
           (unless (= c +net-fail+)
             (setf (aref *tn-sock* u) c (aref *tn-accn* u) 0 (aref *ca-rlen* u) 0 (aref *tn-iac* u) 0
                   (aref *tn-state* u) +tn-will-tt+)
             (tn-put3 u +iac+ 253 24)
             (tn-flush u)))))
      (t
       (let* ((data (= st +tn-data+))
              (room (if data
                        (min +tn-inb+ (- (aref *ca-unitsz* u) +bufpd+))
                        (- +tn-acc+ (aref *tn-accn* u))))
              (r (net-recv (aref *tn-sock* u) (tn-in-at u) room 0)))
         (declare (type u32 room r))
         (cond
           ((= r +net-fail+) (unless (= *net-error* +net-again+) (tn-drop u)))
           ((= r 0)
            ;; the client ended: INOP, when it was connected
            (when data (piu-inop u))
            (tn-drop u))
           (data (tn-data u (tn-in-at u) r))
           (t
            (dotimes (i r)
              (setf (aref *tn-acc* (+ (* u +tn-acc+) (aref *tn-accn* u) i)) (mem-read 8 (+ (tn-in-at u) i))))
            (setf (aref *tn-accn* u) (+ (aref *tn-accn* u) r))
            (tn-negotiate u)))))))
  nil)

;;; ---- the host's side --------------------------------------------------------------------------

(defun tn-host-data (u at n eci)
  "the host's FMD data for the LU, N bytes of *css-buf* at AT (ECI 1: the chain's last RU), to the client"
  (declare (type u32 u at n eci))
  (when (tn-connected-p u)
    (if (= (aref *ca-3270* u) 1)
        (progn
          (dotimes (i n)
            (let ((c (aref *css-buf* (+ at i))))
              (declare (type u8 c))
              (tn-put u c)
              (when (= c +iac+) (tn-put u +iac+))))
          (when (= eci 1) (tn-put u +iac+) (tn-put u #xEF)))
        (dotimes (i n) (tn-put u (ebcdic-latin1 (aref *css-buf* (+ at i))))))
    (tn-flush u))
  nil)

(defun tn-say-node (u node)
  "ANA: a line-mode client is told its node"
  (declare (type u32 u node))
  (when (and (tn-connected-p u) (= (aref *ca-3270* u) 0))
    (tn-put-text u "VTAM CONNECTION ACCEPTED - NETWORK NODE= ")
    (tn-put-hex u node 0) (tn-put u 13) (tn-put u 10)
    (tn-flush u))
  nil)

(defun tn-hangup (u)
  "DACTLU or ABCONN: the client is told, when line-mode, and its connection ended"
  (declare (type u32 u))
  (when (tn-connected-p u)
    (when (= (aref *ca-3270* u) 0)
      (tn-put-text u "VTAM CONNECTION TERMINATED") (tn-put u 13) (tn-put u 10)
      (tn-flush u))
    (tn-drop u))
  nil)
