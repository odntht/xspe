;;;; lobj.lisp - xcc's lowering: the objects, the data and the host table (lower.c)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; lower.c's "objects" and "calls of the host": each object's place in a frame, in the data, in the zeroed
;;;; data after the image or in a thread's block; the constructors' table; the host table of --native; the
;;;; constant addresses and values of a static initialiser, and the initialisers by position (C23 6.7.11).

(in-package :xcc)

(defconstant +st-static+ 115 "the storage class 's'")
(defconstant +st-extern+ 101 "'e'")
(defconstant +deep+ 64 "init_list's DEEP")

(defun utok (i)
  "the current unit's token I, in the pool"
  (declare (type (unsigned-byte 32) i))
  (+ (un tbase (lw cur)) i))

(defun round-up (v al)
  (declare (type (unsigned-byte 64) v) (type (unsigned-byte 32) al))
  (* (floor (+ v al -1) al) al))

(defun put-le (v n at to-tls)
  "the N low bytes of V, little-endian, at AT in the data, or in the thread copies when TO-TLS is 1"
  (declare (type (unsigned-byte 64) v) (type (unsigned-byte 32) n at to-tls))
  (dotimes (i n)
    (let ((b (logand (ash v (- (* 8 i))) 255)) (p (+ at i)))
      (declare (type (unsigned-byte 32) b p))
      (if (= to-tls 1)
          (when (< p +tls-cap+) (setf (lw tls p) b))
          (when (< p +data-cap+) (setf (lw data p) b))))))

(defun get-le32 (at)
  (declare (type (unsigned-byte 32) at))
  (logior (lw data at) (ash (lw data (+ at 1)) 8) (ash (lw data (+ at 2)) 16) (ash (lw data (+ at 3)) 24)))

;;; ---- the frame ------------------------------------------------------------------------------------------

(defun frame-alloc (size align)
  (declare (type (unsigned-byte 32) size align))
  (let ((at (round-up (lw floc) (if (= align 0) 1 align))))
    (declare (type (unsigned-byte 32) at))
    (setf (lw floc) (+ at size))
    (when (> (lw floc) (lw fhigh)) (setf (lw fhigh) (lw floc)))
    (fval-object at size)
    at))

(defun local-off (s)
  (declare (type (unsigned-byte 32) s))
  (+ 8 (* 8 (if (= (lw pass) 2) (lw saves (lw fi)) 0)) (lw symoff s)))

(defun frame-off (at)
  "the frame offset, from r255, of an object placed at frame-alloc's AT"
  (declare (type (unsigned-byte 32) at))
  (+ 8 (* 8 (if (= (lw pass) 2) (lw saves (lw fi)) 0)) at))

(defun byref (s)
  "a struct or union parameter is the address of the caller's copy, in its slot"
  (declare (type (unsigned-byte 32) s))
  (and (= (sy kind s) +cs-param+) (isagg (sy ty s))))

;;; ---- the data -------------------------------------------------------------------------------------------

(defun sym-align (s)
  "the alignment of symbol S: its type's alignment, or its _Alignas / aligned attribute when larger"
  (declare (type (unsigned-byte 32) s))
  (let ((a (ct align (ct-unqual (sy ty s)))) (sa (sy align s)))
    (declare (type (unsigned-byte 32) a sa))
    (when (= a 0) (setq a 1))
    (if (> sa a) sa a)))

(defun data-room (size al)
  "SIZE bytes of the data, aligned to AL -> their place"
  (declare (type (unsigned-byte 32) size al))
  (if (not (lw-ok))
      0
      (let ((at (round-up (lw ndata) al)))
        (declare (type (unsigned-byte 64) at))
        (when (> al 4096)
          (lrefuse "aligned to " (:udec al) " bytes, above the 4096 of a page")
          (return-from data-room 0))
        (when (> al (lw dataalign)) (setf (lw dataalign) al))
        (if (> (+ at size) +data-cap+)
            (progn (lw-full-k 3) 0)
            (progn (setf (lw ndata) (+ at size)) at)))))

(defun data-alloc (s)
  "the place of the object S with static storage: the data, or the zeroed data when nothing initialises it"
  (declare (type (unsigned-byte 32) s))
  (let* ((t0 (sy ty s)) (size (objsize t0 "an object")) (al (sym-align s)))
    (declare (type (unsigned-byte 32) t0 size al))
    (unless (lw-ok) (return-from data-alloc 0))
    (if (= (lw hasinit s) 0)
        (let ((at (round-up (lw nbss) al)))
          (declare (type (unsigned-byte 64) at))
          (when (> al +bss-align+)
            (lrefuse "the object " (:name (sy name s)) ", aligned to " (:udec al)
                    " bytes: the zeroed data after the image is aligned to " (:udec +bss-align+))
            (return-from data-alloc 0))
          (when (> (+ at size) #xFFFFFFFF)
            (lrefuse "the zeroed data past 4 GiB with " (:name (sy name s)))
            (return-from data-alloc 0))
          (setf (lw nbss) (+ at size) (lw inbss s) 1)
          at)
        (data-room size al))))

(defun lstring (n)
  "the bytes of the string literal N after the scratch's, the final 0 with them -> their number (lower.c's
   string)"
  (declare (type (unsigned-byte 32) n))
  (let ((mark (tx nscr)))
    (declare (type (unsigned-byte 32) mark))
    (if (= (str-bytes (utok (ca t0 n)) (utok (ca t1 n))) 0)
        (progn (setf (tx nscr) mark)
               (lrefuse "a string literal with a prefix or an escape not known")
               0)
        (progn (scr-byte 0) (- (tx nscr) mark)))))

(defun string-addr (n)
  "a string literal is an object of its own in the data"
  (declare (type (unsigned-byte 32) n))
  (when (and (= (lw nodeaux n) +nooff+) (lw-ok))
    (let* ((mark (tx nscr)) (len (lstring n)))
      (declare (type (unsigned-byte 32) mark len))
      (when (lw-ok)
        (let ((at (data-room len 1)))
          (declare (type (unsigned-byte 32) at))
          (when (lw-ok)
            (setf (lw nodeaux n) at)
            (dotimes (i len) (setf (lw data (+ at i)) (tx scr (+ mark i)))))))
      (setf (tx nscr) mark)))
  (if (lw-ok) (+ (lw base) (* 8 (lw codewords)) (lw nodeaux n)) 0))

(defun string-init (t0 n)
  "an array of characters from a string literal: its bytes after the scratch's, to at most the array's size
   (the final 0 has no place in char a[3] = \"abc\") -> their number"
  (declare (type (unsigned-byte 32) t0 n))
  (let ((len (lstring n)))
    (declare (type (unsigned-byte 32) len))
    (unless (lw-ok) (return-from string-init 0))
    (when (/= (ct size (ct-unqual (ct base t0))) 1)
      (lrefuse "a string literal for an array that is not of characters")
      (return-from string-init 0))
    (when (and (>= (ct count t0) 0) (> len (ct count t0)))
      (when (> (- len 1) (ct count t0))
        (lrefuse "a string literal longer than its array")
        (return-from string-init 0))
      (setq len (ct count t0)))
    len))

;;; ---- constructors ---------------------------------------------------------------------------------------

(defun ctors-off ()
  "the place of __xcc_ctors in the data, which the lowering defines: the address of each constructor in the
   order they run, then 0, for the start of the program to call (tools/xcc/README.md, \"Constructors\")"
  (when (and (= (lw ctoroff) 0) (lw-ok))
    (let* ((ps (tg-size-ptr (lw tg))) (at (data-room (* (+ (lw nctor) 1) ps) ps)))
      (declare (type (unsigned-byte 32) ps at))
      (when (lw-ok) (setf (lw ctoroff) (+ at 1)))))
  (if (= (lw ctoroff) 0) 0 (- (lw ctoroff) 1)))

(defun ctors-fill ()
  "__xcc_ctors' entries, once the code's labels are known"
  (when (/= (lw ctoroff) 0)
    (let ((ps (tg-size-ptr (lw tg))) (at (- (lw ctoroff) 1)))
      (declare (type (unsigned-byte 32) ps at))
      (dotimes (i (lw nctor))
        (put-le (+ (lw base) (* 8 (lw lab (lw fnlab (lw ctor-sym i))))) ps (+ at (* i ps)) 0))
      (put-le 0 ps (+ at (* (lw nctor) ps)) 0))))

(defun ctor-order ()
  "the constructors (a function with __attribute__((constructor)) that a unit defines), in the order they
   run: by priority, the ones without one last, then in the order of the units and of their definitions"
  (dotimes (k (un n))
    (dotimes (j (un ntop k))
      (let ((n (ca lst (+ (un top k) j))))
        (declare (type (unsigned-byte 32) n))
        (when (= (ca kind n) +ca-func+)
          (let ((s (ca iv n)))
            (declare (type (unsigned-byte 32) s))
            (when (/= (sy ctor s) 0)
              (if (>= (lw nctor) +ctors-cap+)
                  (lw-full)
                  ;; insertion, stable: after every one of a priority not above
                  (let ((i (lw nctor)))
                    (declare (type (unsigned-byte 32) i))
                    (loop while (and (> i 0) (> (sy ctor (lw ctor-sym (- i 1))) (sy ctor s)))
                          do (setf (lw ctor-unit i) (lw ctor-unit (- i 1)) (lw ctor-sym i) (lw ctor-sym (- i 1)))
                             (setq i (- i 1)))
                    (setf (lw ctor-unit i) k (lw ctor-sym i) s (lw nctor) (+ (lw nctor) 1)))))))))))

;;; ---- thread storage and the zeroed data -----------------------------------------------------------------

(defun tls-layout ()
  "each thread-local object a unit defines, its place in a thread's block: those with an initialiser first
   (their values are the image's copy, which each thread starts from), then the others, which start at zero"
  (setf (lw tlsalign) 1)
  (loop for n from 1 below (ca n)
        do (when (and (or (= (ca kind n) +ca-decl+) (= (ca kind n) +ca-gdecl+)) (/= (ca a n) 0)
                      (= (sy tls (ca iv n)) 1))
             (setf (lw tinit (ca iv n)) 1)))
  (dotimes (pass 2)
    (dotimes (k (un n))
      (enter k)
      (loop for i from (un sym0 k) below (un nsym k)
            do (let ((dk (lw def i)) (t0 (sy ty i)))
                 (declare (type (unsigned-byte 32) dk t0))
                 (when (and (= (sy tls i) 1) (= (sy kind i) +cs-global+) (= (lw tinit i) (if (= pass 0) 1 0))
                            (or (= (lw gc-whole) 0) (= (lw live i) 1))
                            (or (= (sy stclass i) +st-static+)
                                (not (or (= dk 0) (/= (lw def-unit dk) k) (/= (lw def-sym dk) i)))))
                   (setf (lw fname) (+ (sy name i) 1))
                   (let ((size (objsize t0 "a thread-local object")) (al (sym-align i)))
                     (declare (type (unsigned-byte 32) size al))
                     (unless (lw-ok) (return-from tls-layout 0))
                     (when (> al 64)
                       (lrefuse "aligned to " (:udec al) " bytes, above the 64 of a thread's block")
                       (return-from tls-layout 0))
                     (when (> al (lw tlsalign)) (setf (lw tlsalign) al))
                     (setf (lw symoff i) (round-up (lw ntls) al) (lw ntls) (+ (lw symoff i) size)))))))
    (when (= pass 0) (setf (lw ntinit) (lw ntls))))
  (setf (lw fname) 0)
  (if (>= (lw ntinit) +tls-cap+)
      (lw-full)
      (dotimes (i (+ (lw ntinit) 1)) (setf (lw tls i) 0)))
  0)

(defun bss-base ()
  "where the zeroed data starts: after the image's words (the code, the data the first pass left, the thread
   copies), at BSS_ALIGN; the first pass's value is not used (an address is one li in both)"
  (round-up (+ (lw base) (* 8 (+ (lw codewords) (ceiling (lw ndata-fixed) 8) (ceiling (lw ntinit) 8))))
            +bss-align+))

(defun lundef (name)
  "-k: a name that no unit defines, listed once at the end"
  (declare (type (unsigned-byte 32) name))
  (when (lw-ok)
    (dotimes (i (lw nundef)) (when (= (lw undef i) name) (return-from lundef 0)))
    (if (>= (lw nundef) +undef-cap+)
        (lw-full)
        (setf (lw undef (lw nundef)) name (lw nundef) (+ (lw nundef) 1))))
  0)

(defun data-addr (s)
  (declare (type (unsigned-byte 32) s))
  (let ((dk (lw def s)))
    (declare (type (unsigned-byte 32) dk))
    (when (and (/= dk 0) (or (/= (lw def-unit dk) (lw cur)) (/= (lw def-sym dk) s)))
      ;; another unit's object, or this unit's under another symbol
      (let ((cur (lw cur)) (a 0))
        (declare (type (unsigned-byte 32) cur) (type (unsigned-byte 64) a))
        (enter (lw def-unit dk))
        (setq a (data-addr (lw def-sym dk)))
        (unless (lw-ok) (return-from data-addr 0))
        (enter cur)
        (return-from data-addr a)))
    (when (= (sy tls s) 1)
      (lrefuse "the thread-local " (:name (sy name s)) "'s address taken as a constant: each thread has its own")
      (return-from data-addr 0))
    (when (and (= dk 0) (/= (sy stclass s) +st-static+))
      (when (name-is (sy name s) "__xcc_ctors")
        (let ((off (ctors-off)))
          (declare (type (unsigned-byte 32) off))
          (return-from data-addr (+ (lw base) (* 8 (lw codewords)) off))))
      (when (/= (logand (sy attr s) +cs-attr-weak+) 0)
        (return-from data-addr 0))
      (when (= (lw keep-going) 0)
        (lrefuse "the object " (:name (sy name s)) ", which no file defines")
        (return-from data-addr 0))
      (lundef (sy name s))
      (return-from data-addr (lw base)))
    (when (= (lw symoff s) +nooff+)
      (let ((at (data-alloc s)))
        (declare (type (unsigned-byte 32) at))
        (unless (lw-ok) (return-from data-addr 0))
        (setf (lw symoff s) at)))
    (if (= (lw inbss s) 1)
        (+ (bss-base) (lw symoff s))
        (+ (lw base) (* 8 (lw codewords)) (lw symoff s)))))

(defun tls-off (s)
  "the place of the thread-local S in each thread's block (laid out by tls-layout before the code), its
   unit's or the one of the unit that defines it; 0 for a name no unit defines, with -k"
  (declare (type (unsigned-byte 32) s))
  (let ((dk (lw def s)))
    (declare (type (unsigned-byte 32) dk))
    (when (and (/= dk 0) (or (/= (lw def-unit dk) (lw cur)) (/= (lw def-sym dk) s)))
      (let ((cur (lw cur)) (off 0))
        (declare (type (unsigned-byte 32) cur off))
        (enter (lw def-unit dk))
        (setq off (tls-off (lw def-sym dk)))
        (unless (lw-ok) (return-from tls-off 0))
        (enter cur)
        (return-from tls-off off)))
    (when (= (lw symoff s) +nooff+)
      (when (host-object-p s)
        (host-object s)                 ; refused, by name
        (unless (lw-ok) (return-from tls-off 0)))
      (when (= (lw keep-going) 0)
        (lrefuse "the thread-local object " (:name (sy name s)) ", which no file defines")
        (return-from tls-off 0))
      (lundef (sy name s))
      (return-from tls-off 0))
    (lw symoff s)))

;;; ---- calls of the host (CC_LOWER_HOST, --native) --------------------------------------------------------
;;; A function no unit defines is the host's: a call of it is hcall K, K its entry in the image's host table,
;;; which says its name and its signature, "r:aa...": the result's class then each argument's, i an integer
;;; or a pointer, f a float, d a double, v no result (tools/xcc/README.md). An ahead-of-time object calls it
;;; by the SysV convention from that.

(defun host-class (t0 result)
  (declare (type (unsigned-byte 32) t0 result))
  (let ((u (ct-unqual t0)))
    (declare (type (unsigned-byte 32) u))
    (cond ((and (= result 1) (= (ct kind u) +ct-void+)) 118)          ; v
          ((isflt t0) (case (ct size u) (4 102) (8 100) (t 0)))        ; f d
          ;; SysV leaves the bits of rax above a narrower result unset: the caller extends it by its class
          ((and (= result 1) (ct-is-int u) (< (ct size u) 8))
           (let ((sg (ct-is-signed u)))
             (case (ct size u)
               (1 (if sg 98 66)) (2 (if sg 104 72)) (t (if sg 119 87)))))   ; b B h H w W
          ((and (or (= (ct kind u) +ct-ptr+) (ct-is-int u)) (<= (ct size u) 8)) 105)  ; i
          (t 0))))

(defun fn-sig (ft)
  "the signature of the function type FT in the host table's letters at (LW NSIGS), not kept, a 0 after it
   -> 0, or why it has none: 1 variable arguments, 2 more than MAXARG, 3 its result, 4 + i its argument i"
  (declare (type (unsigned-byte 32) ft))
  (let ((at (lw nsigs)) (c 0))
    (declare (type (unsigned-byte 32) at c))
    (when (> (+ at 4 +host-maxarg+) +sigs-cap+) (lw-full) (return-from fn-sig 1))
    (when (= (ct variadic ft) 1) (return-from fn-sig 1))
    (when (> (ct nf ft) (host-arg-limit)) (return-from fn-sig 2))
    (setq c (host-class (ct base ft) 1))
    (when (= c 0) (return-from fn-sig 3))
    (setf (lw sigs at) c (lw sigs (+ at 1)) 58)
    (dotimes (i (ct nf ft))
      (setq c (host-class (ct fty (+ (ct fst ft) i)) 0))
      (when (= c 0) (return-from fn-sig (+ 4 i)))
      (setf (lw sigs (+ at 2 i)) c))
    (setf (lw sigs (+ at 2 (ct nf ft))) 0)
    0))

(defun sig-same (a b)
  "are the signatures at A and B in (LW SIGS) the same"
  (declare (type (unsigned-byte 32) a b))
  (loop for k from 0
        do (when (/= (lw sigs (+ a k)) (lw sigs (+ b k))) (return-from sig-same nil))
           (when (= (lw sigs (+ a k)) 0) (return-from sig-same t)))
  t)

(defun sig-len (a)
  (declare (type (unsigned-byte 32) a))
  (let ((k 0)) (declare (type (unsigned-byte 32) k)) (loop while (/= (lw sigs (+ a k)) 0) do (setq k (+ k 1))) k))

(defun host-add (name star)
  "a new entry of the host table: NAME, the signature fn-sig left at (LW NSIGS), or \"*\" for STAR 1"
  (declare (type (unsigned-byte 32) name star))
  (when (or (>= (lw nhost) +hosts-cap+) (> (+ (lw nsigs) 4 +host-maxarg+) +sigs-cap+))
    (lw-full)
    (return-from host-add 0))
  (when (= star 1) (setf (lw sigs (lw nsigs)) 42 (lw sigs (+ (lw nsigs) 1)) 0))
  (setf (lw hostname (lw nhost)) name (lw hostsig (lw nhost)) (lw nsigs)
        (lw nsigs) (+ (lw nsigs) (sig-len (lw nsigs)) 1))
  (setf (lw nhost) (+ (lw nhost) 1))
  (- (lw nhost) 1))

(defun host-index (s ft)
  "the host table's entry of the function S of type FT, made at its first call"
  (declare (type (unsigned-byte 32) s ft))
  (unless (lw-ok) (return-from host-index 0))
  (let ((name (sy name s)) (why (fn-sig ft)) (at (lw nsigs)))
    (declare (type (unsigned-byte 32) name why at))
    (unless (lw-ok) (return-from host-index 0))
    (cond ((= why 1)
           (lrefuse "a call of the host function " (:name name)
                   ", which takes variable arguments and is given one that is no integer or pointer"))
          ((= why 2)
           (lrefuse "a call of the host function " (:name name) " with " (:udec (ct nf ft))
                   " arguments: a host call takes " (:udec (host-arg-limit))))
          ((= why 3)
           (lrefuse "a call of the host function " (:name name)
                   ", whose result is no integer, pointer or floating value"))
          ((>= why 4)
           (lrefuse "a call of the host function " (:name name) ", whose argument " (:udec (- why 3))
                   " is no integer, pointer or floating value")))
    (unless (lw-ok) (return-from host-index 0))
    (dotimes (i (lw nhost))
      (when (= (lw hostname i) name)
        (unless (sig-same (lw hostsig i) at)
          (lrefuse "the host function " (:name name) " is called as " (:sig at) " here and as "
                  (:sig (lw hostsig i)) " before: one host function, one signature")
          (return-from host-index 0))
        (return-from host-index i)))
    (when (/= (lw hostoff) +nooff+)
      (lrefuse "the host function " (:name name) ", first called in the second pass")
      (return-from host-index 0))
    (host-add name 0)))

(defun host-object-p (s)
  "an object no unit defines, with --native: the host's"
  (declare (type (unsigned-byte 32) s))
  (and (= (lw host) 1) (= (sy kind s) +cs-global+) (/= (sy stclass s) +st-static+) (= (lw def s) 0)
       (not (name-is (sy name s) "__xcc_ctors"))))

(defun host-object (s)
  "the host table's entry of the object S, made at its first use: its signature \"*\", its third word the
   object's address, which an ahead-of-time object's link fills; the code reads the address there"
  (declare (type (unsigned-byte 32) s))
  (unless (lw-ok) (return-from host-object 0))
  (let ((name (sy name s)))
    (declare (type (unsigned-byte 32) name))
    (when (= (sy tls s) 1)
      (lrefuse "the host's thread-local object " (:name name) ": each host thread has its own, and the image "
              "reaches a host object through one word of its host table")
      (return-from host-object 0))
    (dotimes (i (lw nhost))
      (when (= (lw hostname i) name)
        (unless (and (= (lw sigs (lw hostsig i)) 42) (= (lw sigs (+ (lw hostsig i) 1)) 0))
          (lrefuse "the host name " (:name name) ", a function called as " (:sig (lw hostsig i))
                  ", used as an object")
          (return-from host-object 0))
        (return-from host-object i)))
    (when (/= (lw hostoff) +nooff+)
      (lrefuse "the host object " (:name name) ", first used in the second pass")
      (return-from host-object 0))
    (host-add name 1)))

(defun host-slot (k)
  "the address of the word of host entry K that holds a host object's address (the base in the first pass,
   before the table has its place)"
  (declare (type (unsigned-byte 32) k))
  (if (= (lw hostoff) +nooff+)
      (lw base)
      (+ (lw base) (* 8 (lw codewords)) (lw hostoff) (* 24 k) 16)))

(defun host-layout ()
  "the host table in the data, at the end of the first pass: the entries, then each name's and signature's
   bytes, which the entries point at once the code's size is known (host-fill)"
  (let ((off (data-room (* 24 (lw nhost)) 8)))
    (declare (type (unsigned-byte 32) off))
    (unless (lw-ok) (return-from host-layout 0))
    (setf (lw hostoff) off)
    (dotimes (i (lw nhost))
      (let* ((n (lw hostname i)) (nl (name-len n)) (a (data-room (+ nl 1) 1)) (sg (lw hostsig i))
             (sl (sig-len sg)) (b (data-room (+ sl 1) 1)))
        (declare (type (unsigned-byte 32) n nl a sg sl b))
        (unless (lw-ok) (return-from host-layout 0))
        (dotimes (j nl) (setf (lw data (+ a j)) (name-byte n j)))
        (setf (lw data (+ a nl)) 0)
        (dotimes (j sl) (setf (lw data (+ b j)) (lw sigs (+ sg j))))
        (setf (lw data (+ b sl)) 0)
        ;; the strings' offsets, kept in the entries until host-fill
        (put-le a 4 (+ off (* 24 i)) 0)
        (put-le b 4 (+ off (* 24 i) 8) 0))))
  0)

(defun host-fill ()
  (let ((at (+ (lw base) (* 8 (lw codewords)))))
    (declare (type (unsigned-byte 64) at))
    (dotimes (i (lw nhost))
      (let* ((e (+ (lw hostoff) (* 24 i))) (a (get-le32 e)) (b (get-le32 (+ e 8))))
        (declare (type (unsigned-byte 32) e a b))
        (put-le (+ at a) 8 e 0)
        (put-le (+ at b) 8 (+ e 8) 0)
        (put-le 0 8 (+ e 16) 0)))))

(defun fnlabel (s)
  "the label of the function S, its unit's or the one of the unit that defines it; 0 for a name no unit
   defines, with -k"
  (declare (type (unsigned-byte 32) s))
  (when (= (lw fnlab s) 0)
    (when (= (lw keep-going) 0)
      (lrefuse "the function " (:name (sy name s)) ", which no file defines")
      (return-from fnlabel 0))
    (lundef (sy name s)))
  (lw fnlab s))

;;; ---- constant addresses and values ----------------------------------------------------------------------

(defvar *av* 0 "the address lvalue-addr or const-addr found")
(declaim (type (unsigned-byte 64) *av*))
(defvar *fv* 0d0 "the value const-flt found")
(declaim (type double-float *fv*))
(defvar *soff* 0 "the offset subobject found")
(declaim (type (unsigned-byte 32) *soff*))

(defun lvalue-addr (n)
  "the address of the lvalue N with static storage, known when the image is laid out, in *AV*: 1, or 0 if it
   is not one"
  (declare (type (unsigned-byte 32) n))
  (let ((k (ca kind n)))
    (declare (type (unsigned-byte 32) k))
    (cond
      ((= k +ca-id+)
       (let ((s (ca iv n)))
         (declare (type (unsigned-byte 32) s))
         (cond ((and (= (sy kind s) +cs-global+) (= (sy tls s) 1))
                (setf (lw tls-const) s)          ; each thread's own: not a constant
                0)
               ((and (= (sy kind s) +cs-global+) (host-object-p s))
                (setf (lw host-const) s)         ; known when the program runs
                0)
               ((= (sy kind s) +cs-global+)
                (setq *av* (data-addr s))
                1)
               ((= (sy kind s) +cs-func+)
                (if (and (= (lw fnlab s) 0) (/= (logand (sy attr s) +cs-attr-weak+) 0))
                    (setq *av* 0)
                    (let ((l (fnlabel s)))
                      (declare (type (unsigned-byte 32) l))
                      (setq *av* (+ (lw base) (* 8 (lw lab l))))))
                1)
               (t 0))))
      ((= k +ca-str+) (setq *av* (string-addr n)) 1)
      ((= k +ca-index+)
       (let ((a (ca a n)) (b (ca b n)))
         (declare (type (unsigned-byte 32) a b))
         (unless (isptr (ca ty a)) (rotatef a b))
         (if (or (= (const-addr a) 0) (= (const-int b) 0))
             0
             (let ((kv *cv*) (av *av*) (size (objsize (ca ty n) "an element")))
               (declare (type (signed-byte 64) kv) (type (unsigned-byte 64) av) (type (unsigned-byte 32) size))
               (setq *av* (ldb (byte 64 0) (+ av (* kv size))))
               1))))
      ((or (= k +ca-member+) (= k +ca-arrow+))
       (let ((f (ca iv n)))
         (declare (type (unsigned-byte 32) f))
         (cond ((/= (ct fbits f) 0) 0)
               ((= (if (= k +ca-arrow+) (const-addr (ca a n)) (lvalue-addr (ca a n))) 0) 0)
               (t (setq *av* (ldb (byte 64 0) (+ *av* (ct foff f)))) 1))))
      ((= k +ca-deref+) (const-addr (ca a n)))
      ((= k +ca-cast+)
       (if (and (isptr (ca ty (ca a n))) (/= (ct kind (ct-unqual (ca ty (ca a n)))) +ct-ptr+))
           (lvalue-addr (ca a n))
           0))
      (t 0))))

(defun const-addr (n)
  "an address constant ([C23] 6.6): its value when the image is laid out (the second pass) in *AV*: 1, or 0
   if N is not one"
  (declare (type (unsigned-byte 32) n))
  (let ((tk1 (ct kind (ct-unqual (ca ty n)))) (k (ca kind n)))
    (declare (type (unsigned-byte 32) tk1 k))
    ;; an array or a function that decays, with no cast in the tree (an initialiser's element)
    (when (or (= tk1 +ct-array+) (= tk1 +ct-func+)) (return-from const-addr (lvalue-addr n)))
    (cond
      ((= k +ca-str+) (setq *av* (string-addr n)) 1)
      ((= k +ca-addr+) (lvalue-addr (ca a n)))
      ((= k +ca-cast+)
       (let ((a (ca a n)))
         (declare (type (unsigned-byte 32) a))
         ;; an array or a function that decays, a pointer converted
         (cond ((and (isptr (ca ty a)) (/= (ct kind (ct-unqual (ca ty a))) +ct-ptr+)) (lvalue-addr a))
               ((and (not (isptr (ca ty n))) (/= (tw (ca ty n)) (ptrw))) 0)
               ((= (const-addr a) 1) 1)
               ((and (isptr (ca ty n)) (= (const-int a) 1)) (setq *av* (u64 *cv*)) 1)
               (t 0))))
      ((= k +ca-bin+)
       (let ((op (ca iv n)) (a (ca a n)) (b (ca b n)))
         (declare (type (signed-byte 64) op) (type (unsigned-byte 32) a b))
         (cond ((and (/= op 43) (/= op 45)) 0)
               ((and (not (isptr (ca ty a))) (= op 45)) 0)
               (t
                (unless (isptr (ca ty a)) (rotatef a b))
                (if (or (not (isptr (ca ty a))) (isptr (ca ty b)) (= (const-addr a) 0) (= (const-int b) 0))
                    0
                    (let ((kv *cv*) (av *av*) (size (objsize (ct base (ct-unqual (ca ty a))) "pointer arithmetic")))
                      (declare (type (signed-byte 64) kv) (type (unsigned-byte 64) av) (type (unsigned-byte 32) size))
                      (setq kv (s64 (ldb (byte 64 0) (* kv size))))
                      (setq *av* (ldb (byte 64 0) (+ av (if (= op 45) (- kv) kv))))
                      1))))))
      (t 0))))

(defun const-flt (n)
  "the value of the arithmetic constant expression N ([C23] 6.6), rounded to its type at each step as the
   program would round it, in *FV*: 1, or 0 if N is not one"
  (declare (type (unsigned-byte 32) n))
  (let ((t1 (ct-unqual (ca ty n))) (a (ca a n)) (k (ca kind n)) (x 0d0) (y 0d0))
    (declare (type (unsigned-byte 32) t1 a k) (type double-float x y))
    (when (and (ct-is-int t1) (= (const-int n) 1))
      (setq *fv* (if (ct-is-signed t1) (float *cv* 1d0) (float (u64 *cv*) 1d0)))
      (return-from const-flt 1))
    (cond
      ((= k +ca-fnum+) (setq x (ca-fv n)))
      ((or (= k +ca-cast+) (= k +ca-plus+))
       (if (and (ct-is-int (ct-unqual (ca ty a))) (= (const-int a) 1))
           ;; an integer converted once, not through a double
           (let ((sg (ct-is-signed (ct-unqual (ca ty a)))) (kv *cv*))
             (declare (type (signed-byte 64) kv))
             (setq x (if (= (ct kind t1) +ct-float+)
                         (if sg (float (float kv 1f0) 1d0) (float (float (u64 kv) 1f0) 1d0))
                         (if sg (float kv 1d0) (float (u64 kv) 1d0)))))
           (progn (when (= (const-flt a) 0) (return-from const-flt 0))
                  (setq x *fv*))))
      ((= k +ca-neg+)
       (when (= (const-flt a) 0) (return-from const-flt 0))
       (setq x (- *fv*)))
      ((= k +ca-bin+)
       (when (= (const-flt a) 0) (return-from const-flt 0))
       (setq x *fv*)
       (when (= (const-flt (ca b n)) 0) (return-from const-flt 0))
       (setq y *fv*)
       (case (ca iv n)
         (43 (setq x (+ x y)))
         (45 (setq x (- x y)))
         (42 (setq x (* x y)))
         (47 (setq x (/ x y)))
         (t (return-from const-flt 0))))
      (t (return-from const-flt 0)))
    (cond ((= (ct kind t1) +ct-float+) (setq x (float (float x 1f0) 1d0)))
          ((/= (ct kind t1) +ct-double+) (return-from const-flt 0)))
    (setq *fv* x)
    1))

;;; ---- initialisers ---------------------------------------------------------------------------------------

(defun subobject (t0 k designated)
  "the subobject K of an object of type T0 (C23 6.7.11): its type, and its offset in *SOFF*; CC_NONE past the
   last. A union has one subobject in order, its first member, and each by its designator; a scalar is its
   own only."
  (declare (type (unsigned-byte 32) t0 k designated))
  (let ((t1 (ct-unqual t0)))
    (declare (type (unsigned-byte 32) t1))
    (setq *soff* 0)
    (cond
      ((= (ct kind t1) +ct-array+)
       (if (and (>= (ct count t1) 0) (>= k (ct count t1)))
           0
           (let ((size (objsize (ct base t1) "an element")))
             (declare (type (unsigned-byte 32) size))
             (setq *soff* (ldb (byte 32 0) (* k size)))
             (ct-unqual (ct base t1)))))
      ((isagg t1)
       (if (or (>= k (ct nf t1)) (and (= (ct kind t1) +ct-union+) (> k 0) (= designated 0)))
           0
           (let ((f (+ (ct fst t1) k)))
             (declare (type (unsigned-byte 32) f))
             (when (/= (ct fbits f) 0)
               (lrefuse "a bit-field")
               (return-from subobject 0))
             (setq *soff* (ct foff f))
             (ct-unqual (ct fty f)))))
      (t (if (= k 0) t1 0)))))

(defun whole (t0 e)
  "whether the element E initialises a subobject of type T0 whole: braces, a string for an array, a struct or
   union of T0's own type, or any scalar; else it initialises T0's first scalar, and the elements after it
   the next ones (braces left out)"
  (declare (type (unsigned-byte 32) t0 e))
  (let ((t1 (ct-unqual t0)))
    (declare (type (unsigned-byte 32) t1))
    (cond ((= (ca kind e) +ca-init+) t)
          ((= (ct kind t1) +ct-array+) (= (ca kind e) +ca-str+))
          ((isagg t1) (and (isagg (ca ty e)) (= (ct-unqual (ca ty e)) t1)))
          (t t))))

(defun init-list (t0 n off local d)
  "the braced list N for an object of type T0 at OFF: each element to the subobject it initialises (C23
   6.7.11), by init-data (LOCAL 0) or init-local (LOCAL 1, D its depth). The place of the next element is a
   stack of the aggregates entered, each with its next subobject (TY, NEXT and AT in (LW LS)): an element
   without braces for an aggregate enters it, and the ones after it go on there; an aggregate whose
   subobjects are all given is left; a designator enters from the top, and the next element follows the one
   it names."
  (declare (type (unsigned-byte 32) t0 n off local) (type (signed-byte 32) d))
  (let ((fr (lw nls)) (depth 1) (st 0) (to 0))
    (declare (type (unsigned-byte 32) fr depth st to))
    (when (> (+ fr (* 3 +deep+)) +ls-cap+) (lw-full-k 9) (return-from init-list 0))
    (setf (lw nls) (+ fr (* 3 +deep+)))
    (macrolet ((ty (i) `(lw ls (+ fr ,i))) (nx (i) `(lw ls (+ fr +deep+ ,i))) (at (i) `(lw ls (+ fr (* 2 +deep+) ,i))))
      (setf (ty 0) (ct-unqual t0) (nx 0) 0 (at 0) off)
      (block items
        (dotimes (i (ca b n))
          (let ((e (ca lst (+ (ca a n) i))) (dn 0))
            (declare (type (unsigned-byte 32) e dn))
            (setq dn (ca d e))
            (if (/= dn 0)
                (progn
                  (setq depth 1)
                  (loop while (/= dn 0)
                        do (let ((k (ldb (byte 32 0) (ca iv dn))) (pt (ty (- depth 1))))
                             (declare (type (unsigned-byte 32) k pt))
                             (when (or (if (= (ca c dn) 91) (/= (ct kind pt) +ct-array+) (= (ct kind pt) +ct-array+))
                                       (progn (setq st (subobject pt k 1)) (= st 0)))
                               (lrefuse "a designator past the end of what it names, or of the wrong kind")
                               (return-from items))
                             (setf (nx (- depth 1)) (+ k 1))
                             (setq to (+ (at (- depth 1)) *soff*))
                             (when (/= (ca a dn) 0)
                               (when (= depth +deep+)
                                 (lrefuse "designators " (:udec +deep+) " deep")
                                 (return-from items))
                               (setf (ty depth) st (nx depth) 0 (at depth) to)
                               (setq depth (+ depth 1))))
                           (setq dn (ca a dn))))
                (progn
                  (loop
                    (when (= depth 0)
                      (let ((k (ct kind (ty 0))))
                        (declare (type (unsigned-byte 32) k))
                        (cond ((= k +ct-array+) (lrefuse "more initialisers than elements"))
                              ((isagg (ty 0)) (lrefuse "more initialisers than members"))
                              (t (lrefuse "more than one initialiser of a scalar"))))
                      (return-from items))
                    (setq st (subobject (ty (- depth 1)) (nx (- depth 1)) 0))
                    (unless (lw-ok) (return-from items))
                    (when (/= st 0) (return))
                    (setq depth (- depth 1)))
                  (setf (nx (- depth 1)) (+ (nx (- depth 1)) 1))
                  (setq to (+ (at (- depth 1)) *soff*))))
            (loop until (whole st e)
                  do (when (= depth +deep+)
                       (lrefuse "braces left out " (:udec +deep+) " deep")
                       (return-from items))
                     (setf (ty depth) st (nx depth) 1 (at depth) to)
                     (setq depth (+ depth 1))
                     (setq st (subobject (ty (- depth 1)) 0 0))
                     (when (= st 0)
                       (lrefuse "an element for an aggregate with nothing in it")
                       (return-from items))
                     (setq to (+ to *soff*)))
            (if (= local 1)
                (init-local st e to d)
                (init-data st e to))
            (unless (lw-ok) (return-from items))))))
    (setf (lw nls) fr)
    0))

(defun init-data (t0 n off)
  "an initialiser of an object with static storage: constants, by position"
  (declare (type (unsigned-byte 32) t0 n off))
  (let ((t1 (ct-unqual t0)) (v 0))
    (declare (type (unsigned-byte 32) t1) (type (unsigned-byte 64) v))
    (unless (lw-ok) (return-from init-data 0))
    (when (= (ca kind n) +ca-init+)
      (return-from init-data (init-list t1 n off 0 0)))
    (when (and (= (ct kind t1) +ct-array+) (= (ca kind n) +ca-str+))
      (let* ((mark (tx nscr)) (len (string-init t1 n)))
        (declare (type (unsigned-byte 32) mark len))
        (when (lw-ok)
          (dotimes (i len) (put-le (tx scr (+ mark i)) 1 (+ off i) (lw in-tls))))
        (setf (tx nscr) mark)
        (return-from init-data 0)))
    (when (or (= (ct kind t1) +ct-array+) (isagg t1))
      (lrefuse "a struct or union of static storage from an expression, which is no constant")
      (return-from init-data 0))
    (need t1 "an initialiser of a static object")
    (unless (lw-ok) (return-from init-data 0))
    (cond ((isflt t1)
           (when (= (const-flt n) 0)
             (lrefuse "an initialiser of a static object that is not an arithmetic constant")
             (return-from init-data 0))
           (setq v (fbits t1 *fv*)))
          ((= (const-int n) 1) (setq v (u64 *cv*)))
          (t
           (setf (lw tls-const) 0 (lw host-const) 0)
           (when (or (and (not (isptr t1)) (/= (tw t1) (ptrw))) (= (const-addr n) 0))
             (cond ((/= (lw host-const) 0)
                    (lrefuse "an initialiser of a static object with the address of the host object "
                            (:name (sy name (lw host-const))) ", which is known only when the program runs"))
                   ((/= (lw tls-const) 0)
                    (lrefuse "an initialiser of a static object with the address of the thread-local "
                            (:name (sy name (lw tls-const))) ", which each thread has its own of"))
                   (t (lrefuse "an initialiser of a static object that is neither an integer constant nor an "
                              "address constant")))
             (return-from init-data 0))
           (unless (lw-ok) (return-from init-data 0))
           (setq v *av*)))
    (unless (lw-ok) (return-from init-data 0))
    (put-le v (ct size t1) off (lw in-tls))
    0))
