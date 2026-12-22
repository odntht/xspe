;;;; util.lisp - file format status codes, the log, the staging area, guest byte helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The formats work in guest memory: files are read into a staging area
;;;; (a range of guest addresses the guest program never uses), decrypted
;;;; and unpacked there, and only the final segments are copied to their
;;;; addresses. The staging area is a bump allocator, emptied by STAGE-RESET.

(in-package :lib)

;;; ---- status codes: 0 is success, every failure a negative code ---------------------

(defconstant fmt-ok 0)

;; status codes and their reasons: one table makes each constant and what SAY-FMT-ERROR writes
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *fmt-errors*
    '((fmt-e-io -1 "a host file is missing or unreadable")
      (fmt-e-format -2 "not the format expected / malformed")
      (fmt-e-nokey -3 "no key: unknown revision, no licence, no disc key")
      (fmt-e-decrypt -4 "decryption gave garbage (wrong key)")
      (fmt-e-inflate -5 "a zlib stream is corrupt")
      (fmt-e-space -6 "the staging area or a table is full")
      (fmt-e-unsupported -7 "a valid file this loader cannot handle yet")
      (fmt-e-notfound -8 "no such file in the disc image"))))

(defmacro define-fmt-errors ()
  `(progn
     ,@(mapcar (lambda (e) `(defconstant ,(first e) ,(second e))) *fmt-errors*)
     (defun fmt-error-known-p (code)
       "T when CODE is one of the FMT-E-* status codes"
       (declare (type s32 code))
       (case code
         ,@(mapcar (lambda (e) `(,(second e) t)) *fmt-errors*)
         (t nil)))
     (defun say-fmt-error (code)
       "write the reason for FMT-E-* status code CODE -> T when known, NIL otherwise"
       (declare (type s32 code))
       (case code
         ,@(mapcar (lambda (e) `(,(second e) (host-write-string ,(third e)) t)) *fmt-errors*)
         (t nil)))))

(define-fmt-errors)

;;; ---- the log -------------------------------------------------------------------------

(declaim (type (unsigned-byte 8) *fmt-verbose*))
(defparameter *fmt-verbose* 1
  "0 quiet, 1 a summary of each step, 2 every import too")

;; (say level item...): print ITEMs and a newline when *fmt-verbose* >= LEVEL.
;; An item is a string literal, (hex x digits), (dec x), (udec x) or
;; (text ea len), LEN guest bytes as text. (say-on level item...): the same
;; without the newline, a part of a line another SAY ends.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun say-item (i)
    ;; items by name: SAY is used from other packages
    (cond ((stringp i) `(host-write-string ,i))
          ((string= (car i) "HEX") `(host-write-hex ,(second i) ,(third i)))
          ((string= (car i) "DEC") `(host-write-dec ,(second i)))
          ((string= (car i) "UDEC") `(host-write-udec ,(second i)))
          ((string= (car i) "TEXT") `(host-write-bytes ,(second i) ,(third i)))
          (t (error "bad SAY item ~S" i)))))

(defmacro say-on (level &rest items)
  `(when (>= *fmt-verbose* ,level)
     ,@(mapcar #'say-item items)
     nil))

(defmacro say (level &rest items)
  `(when (>= *fmt-verbose* ,level)
     ,@(mapcar #'say-item items)
     (host-newline)))

;;; ---- the staging area ------------------------------------------------------------------

;; The full PS3 map puts staging just below local graphics memory, above the low mapper areas.
;; Other maps use #x60000000. In a build whose guest memory is smaller than 4 GiB (:mem-size, a
;; host's window, cmake/switch.cmake) its top 512 MiB, or the top sixteenth of a window of 512 MiB or less (the PS3
;; as a host, docs/ps3-host.md); in one whose memory's regions leave out #x70000000
;; (:mem-regions; the PS3 on DOS has it: tools/ctil/resolute/dos/dos.h) the 256 MiB at #x60000000 only
(defconstant stage-size
  (let ((size (build-value :mem-size #x100000000)))
    (cond ((<= size #x20000000) (ash size -4))
          ((or (< size #x100000000) (logbitp 7 (build-value :mem-regions #xFFFF))) #x20000000)
          (t #x10000000))))
(defconstant stage-base
  (let ((size (build-value :mem-size #x100000000)))
    (cond ((< size #x100000000) (- size stage-size))
          ((and (eq (build-value :machine :none) :ps3)
                (= (logand (build-value :mem-regions #xFFFF) #xC00) #xC00))
           #xA0000000)
          (t #x60000000))))

(declaim (type u32 *stage-top*))
(defparameter *stage-top* stage-base)

(defun stage-reset () (setq *stage-top* stage-base))

(defun stage-alloc (n)
  "-> the guest address of N fresh bytes, 64-byte aligned, or 0 when full"
  (declare (type u32 n))
  (let ((ea *stage-top*) (end (+ *stage-top* (ash (ash (+ n 63) -6) 6))))
    (if (> end (+ stage-base stage-size))
        0
        (progn (setq *stage-top* (wrap 32 end)) ea))))

(defun stage-alloc-page (n)
  "-> the guest address of N fresh bytes at a 16 KiB boundary (a whole host page on the hosts there are: 4 KiB and
16 KiB), or 0 when full: a host can map its own memory over them (the OSS host's device buffer, docs/audio.md)"
  (declare (type u32 n))
  (setq *stage-top* (logand (+ *stage-top* #x3FFF) #xFFFFC000))
  (stage-alloc n))

;; A machine's own memory that is not the guest's (an RDP's hidden bits, a save's bytes) has to lie at guest addresses
;; that no access of the guest reaches, and not where staging is in this build: in a window of 1 GiB staging starts at
;; 20000000h.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun own-memory-fault (base size stage stage-bytes mem)
    "what keeps SIZE bytes at BASE from being a machine's own, in a guest memory of MEM bytes with STAGE-BYTES of
     staging at STAGE: :past-memory, :staging, or nil"
    (cond ((> (+ base size) mem) :past-memory)
          ((and (< base (+ stage stage-bytes)) (> (+ base size) stage)) :staging)
          (t nil))))

(defmacro own-memory (&rest areas)
  "AREAS, (BASE SIZE)..., are the machine's own: a build in which one of them is no place for it is refused"
  (dolist (a areas nil)
    (let* ((base (eval (first a))) (size (eval (second a))) (stage (eval 'stage-base)) (n (eval 'stage-size))
           (mem (build-value :mem-size #x100000000))
           (fault (own-memory-fault base size stage n mem)))
      (when fault
        (error "the machine's own ~D bytes at ~8,'0Xh (~S) ~A" size base (first a)
               (if (eq fault :staging)
                   (format nil "are staging's too, which has ~D bytes at ~8,'0Xh in this build" n stage)
                   (format nil "reach past this build's ~D bytes of guest memory" mem)))))))

;;; ---- guest bytes ------------------------------------------------------------------------

(defun path-name-start (path len)
  "the guest address where the last component of the LEN-byte path at PATH starts (after its last /)"
  (declare (type u32 path len))
  (let ((at path) (k 0))
    (declare (type u32 at k))
    (loop while (< k len) do
      (when (= (mem-read 8 (wrap 32 (+ path k))) 47)
        (setq at (wrap 32 (+ path k 1))))
      (setq k (wrap 32 (+ k 1))))
    at))

;;; memory cards in two slots, whose files all games of a machine share, and save states: what a card holds is the
;;; run's. A state that brought its card back would have the game write an old table of files over what was saved since.
(defmacro define-slot-cards (&key data bytes on has sum wait note loaded step)
  "Two cards of BYTES bytes each in the u8 array DATA, and ON, the slots (1: a card is in it), an array of the machine's
   that is in its save states. Defines HAS (1: this run has a card for the slot; the machine sets it with ON), SUM and
   WAIT, and
   (NOTE)      a state is about to be saved: what the cards hold, as a hash in SUM
   (LOADED p)  a state was loaded -> 1 when slot P's card holds something else than the state's did: it stays as it is,
               and the slot is empty for 60 vertical blanks, so that a write the game was in the middle of fails and
               the card is a new one to it; the machine then ends what it had open there. 0: the same card
   (STEP)      a vertical blank: at the last of them this run's cards are in the slots again"
  (let ((hash (intern (format nil "~A-OF" (symbol-name sum)) *package*)))
    `(progn
       (declaim (type (simple-array u8 (2)) ,has) (type (simple-array u64 (2)) ,sum) (type u32 ,wait))
       (defparameter ,has (make-array 2 :element-type 'u8 :initial-element 0))
       (defparameter ,sum (make-array 2 :element-type 'u64 :initial-element 0))
       (defparameter ,wait 0)
       (define-run-variables ,data ,has)
       (defun ,hash (p)
         "a hash of what this run's card for slot P holds (FNV-1a), 0 with none"
         (declare (type u32 p))
         (if (= (aref ,has p) 0)
             0
             (let ((h #xCBF29CE484222325) (at (* p ,bytes)))
               (declare (type u64 h) (type u32 at))
               (dotimes (i ,bytes) (setq h (wrap 64 (* (logxor h (aref ,data (+ at i))) #x100000001B3))))
               (logior h 1))))
       (defun ,note () (dotimes (p 2) (setf (aref ,sum p) (,hash p))) nil)
       (defun ,loaded (p)
         (declare (type u32 p))
         (if (= (,hash p) (aref ,sum p))
             0
             (progn
               (setf (aref ,on p) 0)
               (if (= (aref ,has p) 0)
                   (say 0 "card: the state was made with a card in slot " (udec (+ p 1)) ", this run has none")
                   (progn (setq ,wait 60)
                          (say 0 "card: the card in slot " (udec (+ p 1)) " is not as it was when the state was "
                               "made: it stays as it is now, and the game finds that it was changed")))
               1)))
       (defun ,step ()
         (when (> ,wait 0)
           (setq ,wait (- ,wait 1))
           (when (= ,wait 0) (dotimes (p 2) (setf (aref ,on p) (aref ,has p)))))
         nil))))

(defmacro define-save-file (load store dir name name-len buf)
  "LOAD and STORE, a machine's save file FS-ROOT/DIR/NAME.sav (NAME the image's file name: NAME-LEN bytes at the
   guest address NAME), through the machine's own HOST-FS- calls (each machine declares them in its package). BUF
   holds a staging buffer of 4096 bytes, its path in the first 3008. (LOAD ea n ea2 n2) reads N bytes to EA, then
   N2 to EA2: the bytes read, or -1 when there is no file; (STORE ea n ea2 n2) writes them back: 1, or 0 when the
   file cannot be written."
  (flet ((fs (s) (intern s *package*)))
    (let ((path (intern (format nil "~A-PATH" (symbol-name load)) *package*))
          (dir-path (format nil "/~A/" dir)))
      `(progn
         (defun ,path ()
           ,(format nil "\"~ANAME.sav\" in staging -> its length" dir-path)
           (when (= ,buf 0) (setq ,buf (stage-alloc 4096)))
           (let ((n (put-literal ,buf ,dir-path)) (k (min ,name-len 3000)))
             (declare (type u32 n k))
             (dotimes (j k) (mem-write 8 (+ ,buf n j) (mem-read 8 (+ ,name j))))
             (+ n k (put-literal (+ ,buf n k) ".sav"))))
         (defun ,load (ea n ea2 n2)
           (declare (type u32 ea n ea2 n2))
           ;; the path made (and BUF with it) before BUF is passed
           (let* ((len (,path)) (h (,(fs "HOST-FS-OPEN") ,buf len 0)))
             (declare (type u32 len) (type s32 h))
             (if (< h 0)
                 -1
                 (let ((got (,(fs "HOST-FS-READ") h ea n)))
                   (declare (type s64 got))
                   (when (> n2 0) (setq got (+ got (,(fs "HOST-FS-READ") h ea2 n2))))
                   (,(fs "HOST-FS-CLOSE") h)
                   got))))
         (defun ,store (ea n ea2 n2)
           (declare (type u32 ea n ea2 n2))
           (let* ((len (,path))
                  (h (progn (,(fs "HOST-FS-MKDIR") ,buf ,(1- (length dir-path)))
                            (,(fs "HOST-FS-OPEN") ,buf len #o1101))))    ; write, create, truncate
             (declare (type u32 len) (type s32 h))
             (if (< h 0)
                 0
                 (progn (,(fs "HOST-FS-WRITE") h ea n)
                        (when (> n2 0) (,(fs "HOST-FS-WRITE") h ea2 n2))
                        (,(fs "HOST-FS-CLOSE") h)
                        1))))))))

(defmacro guest-addr-mask (ea)
  `(ldb (byte ,(if (mem-wide-p) +mem-wide-bits+ 32) 0) ,ea))

(defmacro guest-word-read (n ea)
  `(mem-read ,n ,ea ,(if (mem-wide-p) :le :be)))

(defmacro guest-word-write (n ea val)
  `(mem-write ,n ,ea ,val ,(if (mem-wide-p) :le :be)))

(defmacro with-guest-flat-zero (ea n &body fallback)
  (if (mem-wide-p)
      `(progn ,@fallback)
      (let ((p (gensym "P")) (rem (gensym "REM")))
        `(if (>= ,n 32)
             (let ((,p ,ea) (,rem ,n))
               (declare (type u64 ,p ,rem))
               (loop while (> ,rem #x80000000) do
                 (host-mem-zero (wrap 32 ,p) #x80000000)
                 (setq ,p (wrap 64 (+ ,p #x80000000))
                       ,rem (wrap 64 (- ,rem #x80000000))))
               (when (> ,rem 0)
                 (host-mem-zero (wrap 32 ,p) (wrap 32 ,rem)))
               nil)
             (progn ,@fallback)))))

(defun cstr-len (ea max)
  "the length of the NUL-terminated string at EA, at most MAX"
  (declare (type u32 ea max))
  (let ((n 0))
    (declare (type u32 n))
    ;; bytes up to a word's start, so that no word lies across two pages: one past the string's own may have no
    ;; memory, and a guest that watches it (src/sys/ps3/lv2/pgfault.lisp) would see an access that nobody made
    (loop while (and (< n max) (/= (logand (wrap 32 (+ ea n)) 7) 0)) do
      (when (= (mem-read 8 (wrap 32 (+ ea n))) 0) (return-from cstr-len n))
      (setq n (wrap 32 (+ n 1))))
    (loop while (>= (wrap 32 (- max n)) 8) do
      (let ((w (guest-word-read 64 (wrap 32 (+ ea n)))))
        (declare (type u64 w))
        (unless (= (logand (wrap 64 (- w #x0101010101010101))
                           (logxor w #xFFFFFFFFFFFFFFFF)
                           #x8080808080808080)
                   0)
          (return))
        (setq n (wrap 32 (+ n 8)))))
    (loop while (and (< n max) (/= (mem-read 8 (wrap 32 (+ ea n))) 0)) do
      (setq n (wrap 32 (+ n 1))))
    n))

(defun guest-zero (ea n)
  "N bytes at EA zero (EA a guest address: 32 bits, or 39 under the wide guest memory, src/core/mem.lisp)"
  (declare (type u64 ea n))
  (with-guest-flat-zero ea n
    (let ((p ea) (rem n))
      (declare (type u64 p rem))
      (when (and (>= rem 8) (/= (logand p 7) 0))
        (let ((head (wrap 64 (- 8 (logand p 7)))))
          (declare (type u64 head))
          (loop while (> head 0) do
            (mem-write 8 p 0)
            (setq p (wrap 64 (+ p 1))
                  rem (wrap 64 (- rem 1))
                  head (wrap 64 (- head 1))))))
      (loop while (>= rem 64) do
        (guest-word-write 64 p 0)
        (guest-word-write 64 (wrap 64 (+ p 8)) 0)
        (guest-word-write 64 (wrap 64 (+ p 16)) 0)
        (guest-word-write 64 (wrap 64 (+ p 24)) 0)
        (guest-word-write 64 (wrap 64 (+ p 32)) 0)
        (guest-word-write 64 (wrap 64 (+ p 40)) 0)
        (guest-word-write 64 (wrap 64 (+ p 48)) 0)
        (guest-word-write 64 (wrap 64 (+ p 56)) 0)
        (setq p (wrap 64 (+ p 64))
              rem (wrap 64 (- rem 64))))
      (loop while (>= rem 8) do
        (guest-word-write 64 p 0)
        (setq p (wrap 64 (+ p 8))
              rem (wrap 64 (- rem 8))))
      (when (>= rem 4)
        (guest-word-write 32 p 0)
        (setq p (wrap 64 (+ p 4))
              rem (wrap 64 (- rem 4))))
      (when (>= rem 2)
        (guest-word-write 16 p 0)
        (setq p (wrap 64 (+ p 2))
              rem (wrap 64 (- rem 2))))
      (when (> rem 0)
        (mem-write 8 p 0))
      nil)))

(defun guest-move-back (d s rem)
  "backward copy for overlapping GUEST-MOVE ranges where DST lies in (SRC, SRC + REM)"
  (declare (type u64 d s rem))
  (setq d (wrap 64 (+ d rem))
        s (wrap 64 (+ s rem)))
  (loop while (>= rem 8) do
    (setq s (wrap 64 (- s 8))
          d (wrap 64 (- d 8))
          rem (wrap 64 (- rem 8)))
    (guest-word-write 64 d (guest-word-read 64 s)))
  (loop while (> rem 0) do
    (setq s (wrap 64 (- s 1))
          d (wrap 64 (- d 1))
          rem (wrap 64 (- rem 1)))
    (mem-write 8 d (mem-read 8 s)))
  nil)

(defmacro with-guest-flat-move (d s rem &body fallback)
  (if (mem-wide-p)
      `(progn ,@fallback)
      `(if (and (>= ,rem 32) (<= ,rem #xFFFFFFFF))
           (progn (host-mem-move (wrap 32 ,d) (wrap 32 ,s) (wrap 32 ,rem)) nil)
           (progn ,@fallback))))

(defun guest-move (dst src n)
  "copy N bytes from SRC to DST, handling overlapping ranges safely (guest addresses, as GUEST-ZERO's)"
  (declare (type u64 dst src n))
  (let ((d (guest-addr-mask dst))
        (s (guest-addr-mask src))
        (rem n))
    (declare (type u64 d s rem))
    (when (or (= rem 0) (= d s))
      (return-from guest-move nil))
    (with-guest-flat-move d s rem
      (when (and (> d s) (< (wrap 64 (- d s)) rem))
        (guest-move-back d s rem)
        (return-from guest-move nil))
      ;; Forward copy (non-overlapping or dst < src): each 8-byte read completes before its write,
      ;; so even src = dst + 1 never clobbers an unread byte.
      (loop while (>= rem 8) do
        (guest-word-write 64 d (guest-word-read 64 s))
        (setq s (wrap 64 (+ s 8))
              d (wrap 64 (+ d 8))
              rem (wrap 64 (- rem 8))))
      (loop while (> rem 0) do
        (mem-write 8 d (mem-read 8 s))
        (setq s (wrap 64 (+ s 1))
              d (wrap 64 (+ d 1))
              rem (wrap 64 (- rem 1))))
      nil)))

;; little-endian reads (ISO 9660 keeps both orders, other formats only LE fields)
(defun le16 (ea) (declare (type u32 ea)) (mem-read 16 ea :le))
(defun le32 (ea) (declare (type u32 ea)) (mem-read 32 ea :le))

;; T when the bytes at EA are those of the string literal S
(defmacro bytes= (ea s)
  (let ((e (gensym "EA")))
    `(let ((,e ,ea))
       (and ,@(loop for c across s for k from 0
                    collect `(= (mem-read 8 (+ ,e ,k)) ,(char-code c)))))))

;; T when the bytes at EA are those of the string literal S, ignoring ASCII case
(defmacro bytes-ci= (ea s)
  (let ((e (gensym "EA")))
    `(let ((,e ,ea))
       (and ,@(loop for c across s for k from 0
                    for u = (char-code (char-upcase c))
                    collect (if (and (>= u 65) (<= u 90))
                                `(= (upcase8 (mem-read 8 (+ ,e ,k))) ,u)
                                `(= (mem-read 8 (+ ,e ,k)) ,u)))))))

;; store the string literal S (no NUL) at EA -> its length
(defmacro put-literal (ea s)
  (let ((e (gensym "EA")))
    `(let ((,e ,ea))
       ,@(loop for c across s for k from 0
               collect `(mem-write 8 (+ ,e ,k) ,(char-code c)))
       ,(length s))))

;; the ASCII byte C in upper case
(defun upcase8 (c)
  (declare (type u8 c))
  (if (and (>= c 97) (<= c 122)) (wrap 8 (- c 32)) c))

;; T when the N bytes at A and B are equal ignoring ASCII case
(defun bytes-equal-ci (a b n)
  (declare (type u32 a b n))
  (let ((i 0))
    (declare (type u32 i))
    (loop while (< i n) do
      (unless (= (upcase8 (mem-read 8 (wrap 32 (+ a i))))
                 (upcase8 (mem-read 8 (wrap 32 (+ b i)))))
        (return-from bytes-equal-ci nil))
      (setq i (wrap 32 (+ i 1))))
    t))

;; T when the LEN-byte path at PATH ends with the SUFFIX-LEN bytes at SUFFIX-EA (ASCII case-insensitive)
(defun path-ends-ci (path len suffix-ea suffix-len)
  (declare (type u32 path len suffix-ea suffix-len))
  (and (>= len suffix-len)
       (bytes-equal-ci (wrap 32 (+ path (- len suffix-len))) suffix-ea suffix-len)))

;; T when the LEN-byte path at PATH ends with the literal SUFFIX (ASCII case-insensitive, no staging allocation)
(defmacro path-has-suffix (path len suffix)
  (let ((p (gensym "PATH")) (l (gensym "LEN")) (n (length suffix)))
    `(let ((,p ,path) (,l ,len))
       (declare (type u32 ,p ,l))
       (and (>= ,l ,n)
            ,@(loop for c across suffix for k from 0
                    for u = (char-code (char-upcase c))
                    collect (if (and (>= u 65) (<= u 90))
                                `(= (upcase8 (mem-read 8 (wrap 32 (+ ,p (- ,l ,(- n k)))))) ,u)
                                `(= (mem-read 8 (wrap 32 (+ ,p (- ,l ,(- n k))))) ,u)))))))

;; copy N bytes of a compile-time table (a (simple-array u8 (*))) from
;; offset OFF to guest memory at EA
(defmacro put-table (ea table off n)
  (let ((e (gensym "EA")) (o (gensym "OFF")) (i (gensym "I")))
    `(let ((,e ,ea) (,o ,off))
       (dotimes (,i ,n) (mem-write 8 (+ ,e ,i) (aref ,table (+ ,o ,i)))))))
