;;;; conf.lisp - the System/370's configuration from a Hercules configuration file: storage, CPU ID, devices.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The subset of Hercules' configuration statements ([HYPERION] config.c and the
;;;; device handlers; [TK4] conf/tk4-.cnf is the file it must read) that says what the
;;;; machine is:
;;;;
;;;;   MAINSIZE n        main storage in MiB (16 at most: 24-bit addresses)
;;;;   CPUSERIAL h       the CPU ID's serial number (hex), CPUMODEL h its model,
;;;;   CPUVERID h        its version code
;;;;   ARCHMODE S/370    the only architecture of this machine (another is said)
;;;;   NUMCPU n          one CPU (more are said)
;;;;   INCLUDE file      the file's statements, at most 4 deep
;;;;   addr type args    a device at the channel address ADDR (hex): 3215 or 3215-C (the
;;;;                     console), 1403 or 3211 (a printer over the file args[0],
;;;;                     "crlf" for CR LF line ends), 3505 (a reader of the deck
;;;;                     args[0]; "eof" for unit exception after the last card; a
;;;;                     socket device, "sockdev", has no deck), 3525 (a punch over
;;;;                     args[0]), 2314 3330 3340 3350 3375 3380 3390 (a CKD DASD
;;;;                     over the image args[0]). A 3505 and a 3525 take codepage=037 (the
;;;;                     default) or codepage=1047, this machine's own word: the EBCDIC of
;;;;                     their cards. 3705 (a communications
;;;;                     controller running an NCP, src/dev/net/c3705, with
;;;;                     Hercules' keywords: lport=N, lhost=A.B.C.D or *
;;;;                     for every address (this host alone, 127.0.0.1, when
;;;;                     there is none; Hercules: every address),
;;;;                     locsuba=N rmtsuba=N (1 to 31), locncpnm=NAME
;;;;                     rmtncpnm=NAME (8 characters at most), idblk=HHH
;;;;                     idnum=HHHHH, unitsz=N (42 to 512), ackspeed=N; rport,
;;;;                     rhost, dial, rto, pto, eto, switched, lnctl and debug
;;;;                     are read and not used, as in Hercules; emu3791 is
;;;;                     refused; a keyword refused leaves the controller not
;;;;                     operational, as Hercules defines no device then)
;;;;
;;;; ${NAME:=default} and ${NAME} give the default, or nothing: the machine reads no
;;;; environment. A # starts a comment where a word starts; a line that starts with
;;;; * or # is a comment. Paths are the host's, relative to the current directory, as
;;;; Hercules opens them. Each other statement, and each device type not described
;;;; (3270, 3287, 3420, 3088, 2703 and the others: not operational, condition
;;;; code 3), is said once.

(in-package :sys.s390)

(defconstant +conf-max+ #x10000)
(defconstant +conf-depth+ 4)
(defconstant +line-max+ 1024)
(defconstant +toks+ 16)
(defconstant +said-max+ 32)

(declaim (type u32 *line* *conf-depth* *conf-devices* *said-n*)
         (type (simple-array u32 (16)) *tok-at* *tok-len*)
         (type u32 *ntok*)
         (type (simple-array u32 (4)) *conf-buf*)
         (type (simple-array u32 (32)) *said*))
(defparameter *line* 0 "the expanded line, in flat memory")
(defvar *tok-at* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *tok-len* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *ntok* 0)
(defvar *conf-buf* (make-array 4 :element-type 'u32 :initial-element 0) "a file's bytes at each depth")
(defparameter *conf-depth* 0)
(defparameter *conf-devices* 0)
(defvar *said* (make-array 32 :element-type 'u32 :initial-element 0) "the statements and types said")
(defparameter *said-n* 0)

(defmacro tok-is (i s)
  "token I is the literal S, case ignored"
  `(and (< ,i *ntok*) (= (aref *tok-len* ,i) ,(length s)) (bytes-ci= (aref *tok-at* ,i) ,s)))

(defun say-once (key)
  "-> T the first time KEY is given"
  (declare (type u32 key))
  (dotimes (i *said-n*) (when (= (aref *said* i) key) (return-from say-once nil)))
  (when (< *said-n* +said-max+)
    (setf (aref *said* *said-n*) key)
    (setq *said-n* (+ *said-n* 1)))
  t)

(defun tok-hex (i)
  "token I as a hex number, or #xFFFFFFFF"
  (declare (type u32 i))
  (if (or (>= i *ntok*) (= (aref *tok-len* i) 0) (> (aref *tok-len* i) 8))
      #xFFFFFFFF
      (let ((v 0))
        (declare (type u32 v))
        (dotimes (k (aref *tok-len* i))
          (let ((c (upcase8 (mem-read 8 (+ (aref *tok-at* i) k)))))
            (declare (type u32 c))
            (cond ((and (>= c 48) (<= c 57)) (setq v (logior (ash v 4) (- c 48))))
                  ((and (>= c 65) (<= c 70)) (setq v (logior (ash v 4) (- c 55))))
                  (t (return-from tok-hex #xFFFFFFFF)))))
        v)))

(defun tok-dec (i)
  "token I as a decimal number, or #xFFFFFFFF"
  (declare (type u32 i))
  (if (or (>= i *ntok*) (= (aref *tok-len* i) 0) (> (aref *tok-len* i) 9))
      #xFFFFFFFF
      (let ((v 0))
        (declare (type u32 v))
        (dotimes (k (aref *tok-len* i))
          (let ((c (mem-read 8 (+ (aref *tok-at* i) k))))
            (declare (type u32 c))
            (if (and (>= c 48) (<= c 57))
                (setq v (+ (* v 10) (- c 48)))
                (return-from tok-dec #xFFFFFFFF))))
        v)))

(defun tok-any (s0 lit-p)
  "a token from S0 on that LIT-P (0 eof, 1 crlf, 2 sockdev) names"
  (declare (type u32 s0 lit-p))
  (let ((i s0))
    (declare (type u32 i))
    (loop while (< i *ntok*)
          do (when (cond ((= lit-p 0) (tok-is i "eof"))
                         ((= lit-p 1) (tok-is i "crlf"))
                         (t (tok-is i "sockdev")))
               (return-from tok-any 1))
             (setq i (+ i 1))))
  0)

(defun expand (a n)
  "the N bytes of a line at flat A into *line*, ${NAME:=default} and ${NAME} given their defaults -> its length"
  (declare (type u32 a n))
  (let ((i 0) (o 0))
    (declare (type u32 i o))
    (loop while (and (< i n) (< o (- +line-max+ 1)))
          do (let ((c (mem-read 8 (+ a i))))
               (declare (type u32 c))
               (if (and (= c 36) (< (+ i 1) n) (= (mem-read 8 (+ a i 1)) 123))
                   ;; ${ ... }: the text after := up to the }
                   (let ((j (+ i 2)) (def 0))
                     (declare (type u32 j def))
                     (loop while (and (< j n) (/= (mem-read 8 (+ a j)) 125))
                           do (when (and (= def 0) (= (mem-read 8 (+ a j)) 58) (< (+ j 1) n)
                                         (= (mem-read 8 (+ a j 1)) 61))
                                (setq def (+ j 2)))
                              (setq j (+ j 1)))
                     (unless (= def 0)
                       (dotimes (k (- j def))
                         (when (< o (- +line-max+ 1))
                           (mem-write 8 (+ *line* o) (mem-read 8 (+ a def k)))
                           (setq o (+ o 1)))))
                     (setq i (+ j 1)))
                   (progn (mem-write 8 (+ *line* o) c) (setq o (+ o 1) i (+ i 1))))))
    o))

(defun tokens (n)
  "the words of *line*'s N bytes, up to a # that starts a word"
  (declare (type u32 n))
  (setq *ntok* 0)
  (let ((i 0))
    (declare (type u32 i))
    (loop while (< i n)
          do (let ((c (mem-read 8 (+ *line* i))))
               (declare (type u32 c))
               (cond ((or (= c 32) (= c 9) (= c 13)) (setq i (+ i 1)))
                     ((= c 35) (setq i n))
                     (t (let ((s i))
                          (declare (type u32 s))
                          (loop while (and (< i n) (let ((d (mem-read 8 (+ *line* i))))
                                                     (and (/= d 32) (/= d 9) (/= d 13))))
                                do (setq i (+ i 1)))
                          (when (< *ntok* +toks+)
                            (setf (aref *tok-at* *ntok*) (+ *line* s) (aref *tok-len* *ntok*) (- i s))
                            (setq *ntok* (+ *ntok* 1)))))))))
  nil)

(defmacro kw-is (i s)
  "token I is the keyword S, case ignored, then =: its value follows"
  `(and (> (aref *tok-len* ,i) ,(length s)) (= (mem-read 8 (+ (aref *tok-at* ,i) ,(length s))) 61)
        (bytes-ci= (aref *tok-at* ,i) ,s)))

(defun span-num (p n base)
  "the N bytes at flat P as a number in BASE (10 or 16), or #xFFFFFFFF"
  (declare (type u32 p n base))
  (if (or (= n 0) (> n 9))
      #xFFFFFFFF
      (let ((v 0))
        (declare (type u32 v))
        (dotimes (k n)
          (let* ((c (upcase8 (mem-read 8 (+ p k))))
                 (d (cond ((and (>= c 48) (<= c 57)) (- c 48))
                          ((and (= base 16) (>= c 65) (<= c 70)) (- c 55))
                          (t 99))))
            (declare (type u32 c d))
            (if (= d 99)
                (return-from span-num #xFFFFFFFF)
                (setq v (wrap 32 (+ (* v base) d))))))
        v)))

(defun span-ipv4 (p n)
  "the N bytes at flat P as a dotted IPv4 address (host order), or #xFFFFFFFF; * is 0, every address"
  (declare (type u32 p n))
  (if (and (= n 1) (= (mem-read 8 p) 42))
      0
      (let ((a 0) (s 0) (parts 0))
        (declare (type u32 a s parts))
        (dotimes (i (+ n 1))
          (when (or (= i n) (= (mem-read 8 (+ p i)) 46))
            (let ((v (span-num (+ p s) (- i s) 10)))
              (declare (type u32 v))
              (when (or (> v 255) (>= parts 4)) (return-from span-ipv4 #xFFFFFFFF))
              (setq a (logior (wrap 32 (ash a 8)) v) parts (+ parts 1) s (+ i 1)))))
        (if (= parts 4) a #xFFFFFFFF))))

(defun conf-3705 (a)
  "a 3705 statement's keywords ([HYPERION] comm3705.c, commadpt_init_handler: Hercules defines no device
   when one is wrong) -> 1 when the controller is attached"
  (declare (type u16 a))
  (let ((ok 1) (loc 7) (rmt 8) (blk #x17) (num #x17) (usz 256) (ack 0) (port 0) (host dev.net.c3705:+tn-here+)
        (lp 0) (ln 0) (rp 0) (rn 0))
    (declare (type u32 ok loc rmt blk num usz ack port host lp ln rp rn))
    (dotimes (i *ntok*)
      (when (>= i 2)
        (let ((at (aref *tok-at* i)) (tl (aref *tok-len* i)) (e 0))
          (declare (type u32 at tl e))
          (dotimes (k tl) (when (and (= e 0) (= (mem-read 8 (+ at k)) 61)) (setq e k)))
          (let ((vp (+ at e 1)) (vn (if (= e 0) 0 (- tl e 1))))
            (declare (type u32 vp vn))
            (cond
              ((kw-is i "lport")
               (setq port (span-num vp vn 10))
               (when (or (= port 0) (> port #xFFFF))
                 (say 0 "s390: 3705 " (hex a 4) ": lport " (text vp (min vn 32))
                      " is refused: a port number (no service names)")
                 (setq ok 0)))
              ((kw-is i "lhost")
               (setq host (span-ipv4 vp vn))
               (when (= host #xFFFFFFFF)
                 (say 0 "s390: 3705 " (hex a 4) ": lhost " (text vp (min vn 64))
                      " is refused: a dotted IPv4 address or * (the kit resolves no names)")
                 (setq ok 0)))
              ((or (kw-is i "locsuba") (kw-is i "rmtsuba"))
               (let ((v (span-num vp vn 10)))
                 (declare (type u32 v))
                 (if (or (= v 0) (> v 31))
                     (progn (say 0 "s390: 3705 " (hex a 4) ": a subarea of 1 to 31: " (text at (min tl 32)))
                            (setq ok 0))
                     (if (kw-is i "locsuba") (setq loc v) (setq rmt v)))))
              ((or (kw-is i "locncpnm") (kw-is i "rmtncpnm"))
               (if (or (= vn 0) (> vn 8))
                   (progn (say 0 "s390: 3705 " (hex a 4) ": an NCP name of 1 to 8 characters: " (text at (min tl 32)))
                          (setq ok 0))
                   (if (kw-is i "locncpnm") (setq lp vp ln vn) (setq rp vp rn vn))))
              ((kw-is i "idblk")
               (setq blk (if (> vn 3) #xFFFFFFFF (span-num vp vn 16)))
               (when (= blk #xFFFFFFFF)
                 (say 0 "s390: 3705 " (hex a 4) ": idblk is three hex digits") (setq ok 0)))
              ((kw-is i "idnum")
               (setq num (if (> vn 5) #xFFFFFFFF (span-num vp vn 16)))
               (when (= num #xFFFFFFFF)
                 (say 0 "s390: 3705 " (hex a 4) ": idnum is five hex digits") (setq ok 0)))
              ((kw-is i "unitsz") (setq usz (span-num vp vn 10)))
              ((kw-is i "ackspeed")
               (setq ack (span-num vp vn 10))
               (when (= ack #xFFFFFFFF) (say 0 "s390: 3705 " (hex a 4) ": ackspeed is a number") (setq ok 0)))
              ((kw-is i "emu3791")
               (say 0 "s390: 3705 " (hex a 4) ": emu3791 (a 3791, FID2) is not described")
               (setq ok 0))
              ((or (kw-is i "rport") (kw-is i "rhost") (kw-is i "dial") (kw-is i "rto") (kw-is i "pto")
                   (kw-is i "eto") (kw-is i "switched") (kw-is i "lnctl") (kw-is i "debug"))
               ;; Hercules reads them and does nothing with them
               (when (say-once #x20003705)
                 (say 1 "s390: 3705: rport, rhost, dial, rto, pto, eto, switched, lnctl and debug are not used")))
              (t
               (say 0 "s390: 3705 " (hex a 4) ": the keyword " (text at (min tl 32)) " is refused")
               (setq ok 0)))))))
    (if (= ok 0)
        (progn (css-install (wrap 8 (ash a -8))) 0)
        (let ((u (dev.net.c3705:c3705-attach a +kind-3705+)))
          (declare (type u32 u))
          (cond
            ((= u dev.net.c3705:+c3705-none+)
             (say 0 "s390: 3705 " (hex a 4) ": not attached (4 at most, or the address is taken)") 0)
            ((= (dev.net.c3705:c3705-set-unitsz u usz) 0)
             (say 0 "s390: 3705 " (hex a 4) ": unitsz " (udec usz) " is refused: 42 to 512") 0)
            (t
             (dev.net.c3705:c3705-set-subareas u loc rmt)
             (unless (= ln 0) (dev.net.c3705:c3705-set-name u 0 lp ln))
             (unless (= rn 0) (dev.net.c3705:c3705-set-name u 1 rp rn))
             (dev.net.c3705:c3705-set-station u blk num)
             (dev.net.c3705:c3705-set-ackspeed u ack)
             (dev.net.c3705:c3705-set-listen u host port)
             (setq *ncp-due* 0)
             (say 1 "s390: 3705 " (hex a 4) ", subareas " (udec loc) " and " (udec rmt) ", port " (udec port))
             1))))))

(defun open-tok (i create)
  "token I as a host path, opened (CREATE 1: created for writing) -> its handle, or -1"
  (declare (type u32 i create))
  (if (>= i *ntok*)
      -1
      (if (= create 1)
          (host-file-create (aref *tok-at* i) (aref *tok-len* i))
          (host-file-open (aref *tok-at* i) (aref *tok-len* i)))))

(defun conf-codepage (addr s0)
  "the flag of the code page that a token from S0 on names for the cards of the device at ADDR"
  (declare (type u32 addr s0))
  (let ((i s0) (flag 0))
    (declare (type u32 i) (type u8 flag))
    (loop while (< i *ntok*)
          do (when (and (>= (aref *tok-len* i) 9) (bytes-ci= (aref *tok-at* i) "codepage="))
               (cond ((tok-is i "codepage=1047") (setq flag +ur-flag-1047+))
                     ((tok-is i "codepage=037") (setq flag 0))
                     (t (say 0 "s390: " (text (aref *tok-at* 1) (min 16 (aref *tok-len* 1))) " " (hex addr 4) ": "
                             (text (aref *tok-at* i) (min 32 (aref *tok-len* i)))
                             " is refused: 037 or 1047; its cards are in 037"))))
             (setq i (+ i 1)))
    flag))

(defun conf-attach (addr type file flags)
  "UR-ATTACH, a refusal said"
  (declare (type u16 addr type) (type s32 file) (type u8 flags))
  (when (= (ur-attach addr type file flags) +css-none+)
    (say 0 "s390: the " (hex type 4) " at " (hex addr 4) " is not attached: the address is taken, or the machine has "
         (udec +ur-units+) " such devices already"))
  nil)

(defun tok-key (i)
  "a number for token I's letters, case ignored: what SAY-ONCE knows it by"
  (declare (type u32 i))
  (let ((v 5381))
    (declare (type u32 v))
    (dotimes (k (aref *tok-len* i)) (setq v (wrap 32 (+ (* v 33) (upcase8 (mem-read 8 (+ (aref *tok-at* i) k)))))))
    v))

(defun conf-device (addr)
  "the device statement of *line*'s tokens at ADDR"
  (declare (type u32 addr))
  (let ((a (wrap 16 addr)) (ty (aref *tok-at* 1)) (tl (aref *tok-len* 1)))
    (declare (type u16 a) (type u32 ty tl))
    (setq *conf-devices* (+ *conf-devices* 1))
    (cond ((or (tok-is 1 "3215") (tok-is 1 "3215-C") (tok-is 1 "1052") (tok-is 1 "1052-C"))
           (conf-attach a #x3215 -1 0))
          ((or (tok-is 1 "1403") (tok-is 1 "3211"))
           (let ((h (open-tok 2 1)))
             (declare (type s32 h))
             (when (< h 0) (say 0 "s390: printer " (hex addr 4) ": its file does not open"))
             (conf-attach a (if (tok-is 1 "1403") #x1403 #x3211) h (if (= (tok-any 3 1) 1) +ur-flag-crlf+ 0))))
          ((tok-is 1 "3505")
           (let* ((sock (tok-any 3 2)) (h (if (= sock 1) -1 (open-tok 2 0))))
             (declare (type u32 sock) (type s32 h))
             (when (and (= sock 0) (< h 0)) (say 0 "s390: reader " (hex addr 4) ": its deck does not open"))
             (conf-attach a #x3505 h (logior (if (= (tok-any 3 0) 1) +ur-flag-eof+ 0) (conf-codepage addr 2)
                                           (if (>= h 0) +ur-flag-deck+ 0)))))
          ((tok-is 1 "3525")
           (let ((h (open-tok 2 1)))
             (declare (type s32 h))
             (when (< h 0) (say 0 "s390: punch " (hex addr 4) ": its file does not open"))
             (conf-attach a #x3525 h (conf-codepage addr 2))))
          ((or (tok-is 1 "2314") (tok-is 1 "3330") (tok-is 1 "3340") (tok-is 1 "3350") (tok-is 1 "3375")
               (tok-is 1 "3380") (tok-is 1 "3390"))
           (if (< *ntok* 3)
               (say 0 "s390: DASD " (hex addr 4) " has no image")
               (dasd-attach a (aref *tok-at* 2) (aref *tok-len* 2) 0)))
          ((tok-is 1 "3705") (conf-3705 a))
          (t
           (css-install (wrap 8 (ash a -8)))          ; its channel is there, the device not operational
           (when (say-once (tok-key 1))
             (say 1 "s390: device type " (text ty (min tl 16))
                  " is not described: its devices are not operational")))))
  nil)

(defun conf-statement (n)
  "the statement of *line*'s N bytes"
  (declare (type u32 n))
  (tokens n)
  (when (> *ntok* 0)
    (let ((c0 (mem-read 8 (aref *tok-at* 0))))
      (declare (type u32 c0))
      (cond ((or (= c0 42) (= c0 35)) nil)
            ((tok-is 0 "MAINSIZE")
             (let ((m (tok-dec 1)))
               (declare (type u32 m))
               (if (or (= m 0) (> m 16))
                   (say 0 "s390: MAINSIZE " (text (aref *tok-at* 1) (if (> *ntok* 1) (min 16 (aref *tok-len* 1)) 0))
                        " is refused: 1 to 16 MiB; the machine has " (udec (ash *mainsize* -20)))
                   (setq *mainsize* (ash m 20)))))
            ((tok-is 0 "CPUSERIAL") (setq *cpuserial* (logand (tok-hex 1) #xFFFFFF)))
            ((tok-is 0 "CPUMODEL") (setq *cpumodel* (logand (tok-hex 1) #xFFFF)))
            ((tok-is 0 "CPUVERID") (setq *cpuver* (logand (tok-hex 1) #xFF)))
            ((tok-is 0 "ARCHMODE")
             (unless (tok-is 1 "S/370")
               (say 0 "s390: ARCHMODE " (text (aref *tok-at* 1) (min 16 (aref *tok-len* 1)))
                    " is not this machine's: it is an S/370")))
            ((tok-is 0 "NUMCPU")
             (unless (= (tok-dec 1) 1) (say 0 "s390: NUMCPU: the machine has one CPU")))
            ((tok-is 0 "INCLUDE")
             (when (> *ntok* 1) (conf-file (aref *tok-at* 1) (aref *tok-len* 1))))
            ((/= (tok-hex 0) #xFFFFFFFF)
             (if (and (> *ntok* 1) (<= (tok-hex 0) #xFFFF))
                 (conf-device (tok-hex 0))
                 (say 0 "s390: the device statement at " (text (aref *tok-at* 0) (min 16 (aref *tok-len* 0)))
                      " is refused")))
            (t
             (when (say-once (tok-key 0))
               (say 1 "s390: the statement " (text (aref *tok-at* 0) (min 16 (aref *tok-len* 0)))
                    " is not described: ignored"))))))
  nil)

(defun conf-file (p n)
  "the statements of the file named by the N bytes at flat P -> 1, or 0 (said)"
  (declare (type u32 p n))
  (if (>= *conf-depth* +conf-depth+)
      (progn (say 0 "s390: INCLUDE more than " (udec +conf-depth+) " deep") 0)
      (let ((h (host-file-open p n)))
        (declare (type s32 h))
        (when (and (>= h 0) (> (host-file-size (wrap 32 h)) +conf-max+))
          (say 0 "s390: the configuration " (text p (min n 200)) " has " (dec (host-file-size (wrap 32 h)))
               " bytes: only its first " (udec +conf-max+) " are read"))
        (if (< h 0)
            (progn (say 0 "s390: the configuration " (text p (min n 200)) " does not open") 0)
            (let ((buf (aref *conf-buf* *conf-depth*))
                  (size (min +conf-max+ (max 0 (host-file-size (wrap 32 h))))))
              (declare (type u32 buf) (type u64 size))
              (when (= buf 0)
                (setq buf (stage-alloc +conf-max+))
                (setf (aref *conf-buf* *conf-depth*) buf))
              (host-file-read (wrap 32 h) 0 buf (wrap 32 size))
              (host-file-close (wrap 32 h))
              (setq *conf-depth* (+ *conf-depth* 1))
              ;; each line; INCLUDE reads the next depth's buffer, and *line* again after it
              (let ((s 0) (i 0))
                (declare (type u32 s i))
                (loop while (<= i size)
                      do (when (or (= i size) (= (mem-read 8 (+ buf i)) 10))
                           (conf-statement (expand (+ buf s) (- i s)))
                           (setq s (+ i 1)))
                         (setq i (+ i 1))))
              (setq *conf-depth* (- *conf-depth* 1))
              1)))))

(defun conf-load (p n)
  "the machine configured from the file named by the N bytes at flat P -> 1, or 0"
  (declare (type u32 p n))
  (when (= *line* 0) (setq *line* (stage-alloc +line-max+)))
  (conf-file p n))
