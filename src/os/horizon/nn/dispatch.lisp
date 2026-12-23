;;;; dispatch.lisp - the hooks' table made from the declarations and the bodies, their install and their trap.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; After ScarletNX's src/nx/nn/hook.c (hook_install) and version.c
;;;; (hook_label_version, hook_select) ([SCARLETNX]).
;;;;
;;;; Loaded after every DEFHOOK. At transpile time each entry of the table
;;;; becomes a branch of HOOK-RUN, which reads its arguments (X0-X7, V0-V7,
;;;; and :stack slots above X31/SP per AAPCS64) and calls its body, and its
;;;; symbol a branch of HOOK-FIND, by the FNV-1a hash of the name ([FNV]);
;;;; no table at run time. An entry is described when its handler has a body,
;;;; no pattern, and no check line (a check of the module's code, which the
;;;; kit does not make yet); the others stay declarations, and their
;;;; functions run their own code.
;;;;
;;;; (hook-install), after the loader relocated the program: for each
;;;; module, its SDK version from its middleware label in its read-only
;;;; data (`SDK MW+<vendor>+<vendor>SDK_nnSdk-x_y_z`, an Ounce's with its
;;;; platform before the version; `..._movie-x_y_z` for the movie key),
;;;; then each function it exports (STT_FUNC, global or weak, defined):
;;;; the entry of its symbol whose versions hold the module's (an
;;;; unversioned one always, a versioned one only for a known version), and
;;;; when that entry is described, a site: its first instruction kept in
;;;; the site's trampoline and `svc #(+HOOK-TRAP+ + 1 + site)` written in
;;;; its place. A second symbol of a function already hooked (an alias) is
;;;; counted. The kernel gives each SVC of +HOOK-TRAP+ or above to
;;;; HOOK-TRAP: +HOOK-TRAP+ itself resumes a body after its wait.

(in-package :os.horizon.nn)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun hook-arg-form (type place)
    "the argument of TYPE at PLACE: (:x N) X<N>, (:v N) V<N>, or (:stack OFF) [SP + OFF]"
    (ecase (first place)
      (:v (let ((vreg (nth (second place) *hook-arg-vregs*)))
            (if (eq type :f32) `(wrap 32 (aref (a64-v cpu) ,vreg)) `(wrap 64 (aref (a64-v cpu) ,vreg)))))
      (:x (hook-narrow type `(aref (a64-x cpu) ,(nth (second place) *hook-arg-regs*))))
      (:stack (let ((addr `(+ (aref (a64-x cpu) ,*hook-sp-reg*) ,(second place))))
                (cond ((eq type :f32) `(wr32 ,addr))
                      ((eq type :f64) `(wr64 ,addr))
                      (t (hook-narrow type `(wr64 ,addr))))))))

  (defun hook-decl-list ()
    "the declarations in the table's order: by symbol, a symbol's by their first version"
    (stable-sort (stable-sort (hook-decls-of :aapcs64) #'< :key (lambda (d) (getf (second d) :lo)))
                 #'string< :key #'first))

  (defun hook-body-of (decl)
    (find (getf (second decl) :handler) *hook-bodies* :key #'first))

  (defun hook-described-decl-p (decl)
    "DECL has a body and is installable (supports X0-X7, V0-V7, :stack args, :pattern, and :check)"
    (let ((p (second decl)))
      (and (hook-body-of decl)
           (not (eq (getf p :via) :none)))))

  (defun hook-pattern-split (pat)
    "split glob PAT at '*' into its literal segments"
    (let ((parts nil) (start 0) (n (length pat)))
      (dotimes (i n)
        (when (char= (char pat i) #\*)
          (push (subseq pat start i) parts)
          (setq start (+ i 1))))
      (push (subseq pat start n) parts)
      (nreverse parts)))

  (defun hook-pattern-match-form (addr len pat)
    "form testing whether the LEN-byte guest string at ADDR matches glob PAT"
    (let* ((segs (hook-pattern-split pat))
           (pre (first segs))
           (mid (butlast (rest segs)))
           (suf (car (last segs)))
           (pre-n (length pre))
           (suf-n (length suf))
           (min-n (+ pre-n suf-n (loop for s in mid sum (length s)))))
      (if (null mid)
          `(and (>= ,len ,min-n)
                ,@(when (> pre-n 0) `((bytes-at-p ,addr ,pre)))
                ,@(when (> suf-n 0) `((bytes-at-p (+ ,addr (- ,len ,suf-n)) ,suf))))
          (let ((pos (gensym "POS")) (lim (gensym "LIM")))
            `(and (>= ,len ,min-n)
                  ,@(when (> pre-n 0) `((bytes-at-p ,addr ,pre)))
                  ,@(when (> suf-n 0) `((bytes-at-p (+ ,addr (- ,len ,suf-n)) ,suf)))
                  (let ((,pos ,pre-n) (,lim (- ,len ,suf-n)))
                    (declare (type (unsigned-byte 32) ,pos ,lim))
                    (and ,@(loop for m in mid
                                 for mn = (length m)
                                 for hit = (gensym "HIT")
                                 when (> mn 0)
                                   collect `(let ((,hit nil))
                                              (loop while (and (not ,hit) (<= (+ ,pos ,mn) ,lim)) do
                                                (if (bytes-at-p (+ ,addr ,pos) ,m)
                                                    (setq ,hit t ,pos (+ ,pos ,mn))
                                                    (setq ,pos (+ ,pos 1))))
                                              ,hit)))))))))

  (defun hook-fn-name (handler layouts)
    (intern (format nil "HK/~A~{/~A~}" (symbol-name handler)
                    (mapcar (lambda (u) (format nil "~A-~D" (symbol-name (first u)) (second u))) layouts))
            (find-package "OS.HORIZON.NN")))

  (defun hook-functions ()
    "a DEFUN for each body and each set of layouts an entry of its handler takes"
    (let ((done nil) (forms nil))
      (dolist (d (hook-decl-list))
        (when (hook-described-decl-p d)
          (let* ((p (second d)) (handler (getf p :handler)) (layouts (getf p :layouts))
                 (name (hook-fn-name handler layouts)) (b (hook-body-of d)) (params (second b)))
            (unless (= (length params) (length (getf p :args)))
              (error "DEFHOOK ~A takes ~D arguments, and ~A's declaration ~D" handler (length params) (first d)
                     (length (getf p :args))))
            (unless (member name done)
              (push name done)
              (push `(defun ,name (cpu ,@params)
                       (declare (type a64 cpu) (ignorable cpu ,@params)
                                ,@(mapcar (lambda (v a) `(type ,(hook-lisp-type (second a)) ,v))
                                          params (getf p :args)))
                       ,@(if (eq (getf p :ret) :void)
                             `(,@(hook-subst-fields (third b) layouts) 0)
                             (hook-subst-fields (third b) layouts)))
                    forms)))))
      (nreverse forms)))

  (defun hook-run-branch (k decl)
    (let* ((p (second decl)) (ret (getf p :ret))
           (arg-forms (mapcar (lambda (a place) (hook-arg-form (second a) place))
                              (getf p :args) (hook-layout :aapcs64 (getf p :args))))
           (ret-place (hook-ret-place :aapcs64 ret))
           (call `(,(hook-fn-name (getf p :handler) (getf p :layouts)) cpu ,@arg-forms)))
      `(,k ,(if (null ret-place)
                call
                `(let ((v ,call))
                   (when (= *hook-pc-set* 0)
                     ,(ecase (first ret-place)
                        (:v `(setf (aref (a64-v cpu) ,*hook-res-vreg*)
                                   (wrap ,(if (eq ret :f32) 32 64) v)))
                        (:x `(setf (aref (a64-x cpu) ,*hook-res-reg*)
                                   ,(cond ((eq ret :bool) '(if (= v 0) 0 1))
                                          ((= (hook-int-bits ret) 64) '(wrap 64 v))
                                          (t `(wrap ,(hook-int-bits ret) v))))))))))))

  (defun hook-run-weak-branch (k decl)
    (let* ((p (second decl)) (ret (getf p :ret))
           (arg-forms (mapcar (lambda (a place) (hook-arg-form (second a) place))
                              (getf p :args) (hook-layout :aapcs64 (getf p :args))))
           (ret-place (hook-ret-place :aapcs64 ret))
           (call `(,(hook-fn-name (getf p :handler) (getf p :layouts)) cpu ,@arg-forms)))
      `(,k ,(if (null ret-place)
                `(progn ,call 0)
                `(let ((v ,call))
                   ,(ecase (first ret-place)
                      (:v `(setf (aref (a64-v cpu) ,*hook-res-vreg*)
                                 (wrap ,(if (eq ret :f32) 32 64) v)))
                      (:x `(setf (aref (a64-x cpu) ,*hook-res-reg*)
                                 ,(cond ((eq ret :bool) '(if (= v 0) 0 1))
                                        ((= (hook-int-bits ret) 64) '(wrap 64 v))
                                        (t `(wrap ,(hook-int-bits ret) v))))))
                   0)))))

  (defun hook-key-code (key) (ecase key (:any 0) (:sdk 1) (:nvn 2) (:movie 3)))

  (defun hook-handler-weak-kind (handler)
    "Weak-dispatch kind (1..10) for boot-frozen lock-free nn hook HANDLER, or 0 for locked dispatch."
    (case handler
      (os-cs-init 1)
      (os-cs-enter 2)
      (os-cs-try-enter 3)
      (os-cs-leave 4)
      (os-cs-mine 5)
      (os-sdk-mutex-lock 6)
      (os-sdk-mutex-try-lock 7)
      (os-sdk-mutex-unlock 8)
      (sync-steady-now 9)
      ((os-core-number os-core-number-impl) 10)
      (t 0))))

(defmacro define-hook-dispatch ()
  (let* ((decls (hook-decl-list)) (n (length decls)) (symbols nil))
    ;; each symbol's first entry and how many it has, in the table's order (sorted by symbol)
    (loop for d in decls for k from 0
          do (let ((s (assoc (first d) symbols :test #'string=)))
               (if s (incf (third s)) (push (list (first d) k 1) symbols))))
    (let* ((all (nreverse symbols))
           (pats (remove-if-not (lambda (s) (find #\* (first s))) all))
           (exact (remove-if (lambda (s) (find #\* (first s))) all))
           (hashes (mapcar (lambda (s) (hook-fnv (first s))) exact))
           (checks (loop for d in decls for i from 0
                         when (and (hook-described-decl-p d) (getf (second d) :check))
                           collect (list i (intern (symbol-name (getf (second d) :check))
                                                   (find-package "OS.HORIZON.NN"))))))
      (unless (= (length (remove-duplicates hashes)) (length hashes))
        (error "two hooked symbols have one FNV-1a hash"))
      `(progn
         (defconstant +hook-entries+ ,n)
         ,@(hook-functions)
         (defun hook-find (hash len)
           "the first entry of the exact symbol of LEN bytes whose FNV-1a hash is HASH, or -1"
           (declare (type (unsigned-byte 64) hash) (type (unsigned-byte 32) len))
           (case hash
             ,@(mapcar (lambda (s h) `(,h (if (= len ,(length (first s))) ,(second s) -1))) exact hashes)
             (t -1)))
         (defun hook-find-pattern (addr len)
           "the first entry of a pattern matching the LEN-byte guest symbol at ADDR, or -1"
           (declare (type (unsigned-byte 64) addr) (type (unsigned-byte 32) len))
           ,(if pats
                `(cond ,@(mapcar (lambda (s) `(,(hook-pattern-match-form 'addr 'len (first s)) ,(second s))) pats)
                       (t -1))
                (progn `(progn addr len -1))))
         (defun hook-span (k)
           "how many entries the symbol of entry K has from K"
           (declare (type (unsigned-byte 32) k))
           (case k ,@(mapcar (lambda (s) `(,(second s) ,(third s))) all) (t 1)))
         (defun hook-alloc-p (k)
           "T when described entry K belongs to family ALLOC"
           (declare (type (unsigned-byte 32) k))
           (case k
             ,@(loop for d in decls for i from 0
                     when (and (hook-described-decl-p d) (eq (getf (second d) :family) 'alloc))
                       collect `(,i t))
             (t nil)))
         ,@(if checks
               `((defun hook-check-p (k addr)
                   "T when entry K's :check predicate accepts the function at ADDR"
                   (declare (type (unsigned-byte 32) k) (type (unsigned-byte 64) addr) (ignorable addr))
                   (case k
                     ,@(mapcar (lambda (c) `(,(first c) (,(second c) addr))) checks)
                     (t t))))
               `((defmacro hook-check-p (k addr) (declare (ignore k addr)) t)))
         (defun hook-key (k)
           (declare (type (unsigned-byte 32) k))
           (case k ,@(loop for d in decls for i from 0
                           unless (eq (getf (second d) :key) :any)
                             collect `(,i ,(hook-key-code (getf (second d) :key))))
             (t 0)))
         (defun hook-lo (k)
           (declare (type (unsigned-byte 32) k))
           (case k ,@(loop for d in decls for i from 0
                           unless (= (getf (second d) :lo) 0) collect `(,i ,(getf (second d) :lo)))
             (t 0)))
         (defun hook-hi (k)
           (declare (type (unsigned-byte 32) k))
           (case k ,@(loop for d in decls for i from 0
                           unless (= (getf (second d) :hi) #xFFFFFFFF) collect `(,i ,(getf (second d) :hi)))
             (t #xFFFFFFFF)))
         (defun hook-described-p (k)
           (declare (type (unsigned-byte 32) k))
           (case k ,@(loop for d in decls for i from 0 when (hook-described-decl-p d) collect `(,i t))
             (t nil)))
         ;; the ways an entry is installed (:via): a described entry of :any by both, of :patch only at a
         ;; module's export, of :import only through a lookup's stub; with no entry of one way only, each
         ;; test is the described one
         ,@(let ((only (loop for d in decls for i from 0
                             when (and (hook-described-decl-p d) (member (getf (second d) :via) '(:patch :import)))
                               collect (list i (getf (second d) :via)))))
             (if only
                 `((defun hook-via-only (k)
                     "1: entry K is installed only by :patch, 2: only by :import, 0: both"
                     (declare (type (unsigned-byte 32) k))
                     (case k ,@(mapcar (lambda (e) `(,(first e) ,(if (eq (second e) :patch) 1 2))) only) (t 0)))
                   (defmacro hook-patchable-p (k) `(and (hook-described-p ,k) (/= (hook-via-only ,k) 2)))
                   (defmacro hook-importable-p (k) `(and (hook-described-p ,k) (/= (hook-via-only ,k) 1))))
                 `((defmacro hook-patchable-p (k) `(hook-described-p ,k))
                   (defmacro hook-importable-p (k) `(hook-described-p ,k)))))
         (defun hook-say-name (k)
           "write entry K's symbol"
           (declare (type (unsigned-byte 32) k))
           (case k ,@(loop for d in decls for i from 0 collect `(,i (host-write-string ,(first d))))
             (t (host-write-string "?")))
           nil)
         (defun hook-entry-weak-kind (k)
           "weak-dispatch kind (1..+HOOK-WEAK-KIND-COUNT+) for entry K, or 0 when K needs sched_lock"
           (declare (type (unsigned-byte 32) k))
           (case k
             ,@(loop for d in decls for i from 0
                     for wk = (and (hook-described-decl-p d)
                                   (hook-handler-weak-kind (getf (second d) :handler)))
                     when (and wk (/= wk 0))
                       collect `(,i ,wk))
             (t 0)))
         (defun hook-run (cpu k)
           "run the body of entry K for the call in CPU's registers"
           (declare (type a64 cpu) (type (unsigned-byte 32) k))
           (case k
             ,@(loop for d in decls for i from 0 when (hook-described-decl-p d) collect (hook-run-branch i d))
             (t nil))
           nil)
         (defun hook-run-weak (cpu k)
           "lock-free dispatch for :weak hook entry K -> 0 on handled, or OS-CALL-NOT-WEAK"
           (declare (type a64 cpu) (type (unsigned-byte 32) k) (ignorable cpu k))
           ,(if (eq (getf (find-model 'core::build nil) :rec-host :x86) :a64)
                'os-call-not-weak
                `(case k
                   ,@(loop for d in decls for i from 0
                           when (and (hook-described-decl-p d) (getf (second d) :weak))
                             collect (hook-run-weak-branch i d))
                   (otherwise os-call-not-weak))))))))

(define-hook-dispatch)

;;; ---- a module's version, from its middleware label ---------------------------------------------------------

;; (bytes-at-p A "TEXT"): the bytes at A are TEXT's
(defmacro bytes-at-p (a text)
  (let ((g (gensym "A")))
    `(let ((,g ,a))
       (declare (type (unsigned-byte 64) ,g))
       (and ,@(loop for c across text for i from 0 collect `(= (wr8 (+ ,g ,i)) ,(char-code c)))))))

(defun ascii-letter-p (c)
  (declare (type (unsigned-byte 8) c))
  (or (and (>= c 65) (<= c 90)) (and (>= c 97) (<= c 122))))

(defun letters-at (a end)
  "how many letters are at A, before END"
  (declare (type (unsigned-byte 64) a end))
  (let ((n 0))
    (declare (type (unsigned-byte 64) n))
    (loop while (and (< (+ a n) end) (ascii-letter-p (wr8 (+ a n)))) do (setq n (+ n 1)))
    n))

(declaim (type (unsigned-byte 32) *label-part*))
(defparameter *label-part* 0)

(defun label-part (a end)
  "the number of at most 255 at A: its digits' count (its value in
   *LABEL-PART*), 0 for none, too large or more than 3 digits"
  (declare (type (unsigned-byte 64) a end))
  (let ((n 0) (v 0))
    (declare (type (unsigned-byte 64) n) (type (unsigned-byte 32) v))
    (loop while (and (< (+ a n) end) (< n 3) (>= (wr8 (+ a n)) 48) (<= (wr8 (+ a n)) 57))
          do (setq v (+ (* v 10) (- (wr8 (+ a n)) 48)) n (+ n 1)))
    (setq *label-part* v)
    (if (or (= n 0) (> v 255) (and (< (+ a n) end) (>= (wr8 (+ a n)) 48) (<= (wr8 (+ a n)) 57))) 0 n)))

;; (define-label-reader NAME "LIB"): (NAME a end) the version of the label
;; "SDK MW+<vendor>+<vendor>SDK_LIB-x_y_z" at A, packed x << 16 | y << 8 | z,
;; 0 when the bytes at A are not one
(defmacro define-label-reader (name lib)
  `(defun ,name (a end)
     (declare (type (unsigned-byte 64) a end))
     (if (or (> (+ a 7) end) (not (bytes-at-p a "SDK MW+")))
         0
         (let* ((q (+ a 7)) (n (letters-at q end)) (v 0) (ok 1))
           (declare (type (unsigned-byte 64) q n) (type (unsigned-byte 32) v ok))
           (if (or (= n 0) (>= (+ q n) end) (/= (wr8 (+ q n)) 43))           ; '+'
               0
               (progn
                 (setq q (+ q n 1) n (letters-at q end))
                 ;; the second vendor part ends in SDK or Sdk, and an underscore follows it
                 (if (or (< n 4) (>= (+ q n) end) (/= (wr8 (+ q n)) 95) (/= (wr8 (+ q n -3)) 83)
                         (and (/= (wr8 (+ q n -2)) 68) (/= (wr8 (+ q n -2)) 100))
                         (and (/= (wr8 (+ q n -1)) 75) (/= (wr8 (+ q n -1)) 107)))
                     0
                     (progn
                       (setq q (+ q n 1))
                       (if (or (> (+ q ,(length lib) 1) end) (not (bytes-at-p q ,lib))
                               (/= (wr8 (+ q ,(length lib))) 45))                ; '-'
                           0
                           (progn
                             (setq q (+ q ,(length lib) 1) n (letters-at q end))
                             (when (and (> n 0) (< (+ q n) end) (= (wr8 (+ q n)) 95)) (setq q (+ q n 1)))
                             (dotimes (i 3)
                               (let ((d (if (= ok 1) (label-part q end) 0)))
                                 (declare (type (unsigned-byte 64) d))
                                 (if (= d 0)
                                     (setq ok 0)
                                     (progn
                                       (setq v (logior (ash v 8) *label-part*) q (+ q d))
                                       (when (< i 2)
                                         (if (or (>= q end) (/= (wr8 q) 95)) (setq ok 0) (setq q (+ q 1))))))))
                             (if (= ok 1) v 0)))))))))))

(define-label-reader label-sdk-at "nnSdk")
(define-label-reader label-movie-at "movie")

(defun module-version (m key)
  "module M's version of KEY (1 sdk, 3 movie) from its read-only data, 0 unknown"
  (declare (type (unsigned-byte 32) m key))
  (let* ((a (+ (aref *mod-base* m) (aref *mod-ro* m))) (end (+ a (aref *mod-ro-size* m))) (v 0))
    (declare (type (unsigned-byte 64) a end) (type (unsigned-byte 32) v))
    (loop while (and (= v 0) (< a end))
          do (when (= (wr8 a) 83)                                                 ; 'S'
               (setq v (if (= key 1) (label-sdk-at a end) (label-movie-at a end))))
             (setq a (+ a 1)))
    v))

;;; ---- the install --------------------------------------------------------------------------------------------

(defconstant hook-entry-max 2048)

(declaim (type (unsigned-byte 32) *hook-missed* *hook-undescribed* *hook-aliases* *hook-no-original* *hook-full*)
         (type (simple-array (unsigned-byte 64) (2048)) *hook-calls* *hook-entry-stub*)
         (type (simple-array (unsigned-byte 32) (16)) *hook-mod-sdk* *hook-mod-movie*))
(defparameter *hook-missed* 0)       ; symbols with entries, none of which holds for the module's version
(defparameter *hook-undescribed* 0)  ; functions whose entry has no body here: their own code runs
(defparameter *hook-aliases* 0)      ; a second symbol of a function hooked already
(defparameter *hook-no-original* 0)  ; sites whose first instruction reads the pc
(defparameter *hook-full* 0)         ; functions left for want of a site
(defparameter *hook-calls* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0)) ; by entry
(defparameter *hook-entry-stub* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0)) ; dynamic stubs
(defparameter *hook-mod-sdk* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-mod-movie* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))

(defun hook-name-hash (a)
  "FNV-1a 64 of the NUL-terminated name at A (at most 1024 bytes); its length in *LABEL-PART*"
  (declare (type (unsigned-byte 64) a))
  (let ((h #xCBF29CE484222325) (n 0))
    (declare (type (unsigned-byte 64) h) (type (unsigned-byte 32) n))
    (loop while (and (< n 1024) (/= (wr8 (+ a n)) 0))
          do (setq h (wrap 64 (* (logxor h (wr8 (+ a n))) #x100000001B3)) n (+ n 1)))
    (setq *label-part* n)
    h))

(defun hook-ldr-lit-x (reg word-off)
  "encode A64 `ldr Xreg, [pc + word-off*4]`"
  (declare (type (unsigned-byte 32) reg) (type (signed-byte 32) word-off))
  (logior #x58000000 (ash (logand word-off #x7FFFF) 5) (logand reg 31)))

(defun hook-br (reg)
  "encode A64 `br Xreg`"
  (declare (type (unsigned-byte 32) reg))
  (logior #xD61F0000 (ash (logand reg 31) 5)))

(defun hook-emit-step (tr first-word ret-addr jmp)
  "write 24-byte trampoline step at TR: FIRST-WORD then indirect BR Xjmp to RET-ADDR"
  (declare (type (unsigned-byte 64) tr ret-addr) (type (unsigned-byte 32) first-word jmp))
  (ww32 tr first-word)
  (ww32 (+ tr 4) (hook-ldr-lit-x jmp 3))
  (ww32 (+ tr 8) (hook-br jmp))
  (ww32 (+ tr 12) #xD503201F)                                           ; nop
  (ww64 (+ tr 16) ret-addr)
  1)

(defun hook-emit-cond-branch (tr reloc-br next-pc target)
  "write 40-byte conditional branch trampoline at TR: RELOC-BR -> +16, else NEXT-PC"
  (declare (type (unsigned-byte 64) tr next-pc target) (type (unsigned-byte 32) reloc-br))
  (ww32 tr reloc-br)
  (ww32 (+ tr 4) (hook-ldr-lit-x 17 5))                                 ; -> +24
  (ww32 (+ tr 8) (hook-br 17))
  (ww32 (+ tr 12) #xD503201F)                                           ; nop
  (ww32 (+ tr 16) (hook-ldr-lit-x 17 4))                                ; -> +32
  (ww32 (+ tr 20) (hook-br 17))
  (ww64 (+ tr 24) next-pc)
  (ww64 (+ tr 32) target)
  1)

(defun hook-write-tramp (tr addr w)
  "emit relocated trampoline at TR (<= 48 bytes) for entry instruction W at ADDR -> 1 ok, 0 refused"
  (declare (type (unsigned-byte 64) tr addr) (type (unsigned-byte 32) w))
  (let ((next-pc (wrap 64 (+ addr 4))))
    (declare (type (unsigned-byte 64) next-pc))
    (cond
      ((= (logand w #x1F000000) #x10000000)                            ; ADR / ADRP
       (let* ((imm21 (logior (ash (ldb (byte 19 5) w) 2) (ldb (byte 2 29) w)))
              (target (wrap 64 (if (logbitp 31 w)
                                   (+ (logand addr (lognot #xFFF)) (sext 33 (ash imm21 12)))
                                   (+ addr (sext 21 imm21)))))
              (rd (ldb (byte 5 0) w)))
         (declare (type (unsigned-byte 32) imm21 rd) (type (unsigned-byte 64) target))
         (if (= rd 31)
             (hook-emit-step tr #xD503201F next-pc 17)
             (let ((jmp (if (= rd 17) 16 17)))
               (declare (type (unsigned-byte 32) jmp))
               (ww32 tr (hook-ldr-lit-x rd 4))
               (ww32 (+ tr 4) (hook-ldr-lit-x jmp 5))
               (ww32 (+ tr 8) (hook-br jmp))
               (ww32 (+ tr 12) #xD503201F)
               (ww64 (+ tr 16) target)
               (ww64 (+ tr 24) next-pc)
               1))))
      ((= (logand w #x7C000000) #x14000000)                            ; B / BL
       (let ((target (wrap 64 (+ addr (sext 28 (ash (ldb (byte 26 0) w) 2))))))
         (declare (type (unsigned-byte 64) target))
         (if (logbitp 31 w)
             (progn (ww32 tr (hook-ldr-lit-x 30 4))
                    (ww32 (+ tr 4) (hook-ldr-lit-x 17 5))
                    (ww32 (+ tr 8) (hook-br 17))
                    (ww32 (+ tr 12) #xD503201F)
                    (ww64 (+ tr 16) next-pc)
                    (ww64 (+ tr 24) target)
                    1)
             (progn (ww32 tr (hook-ldr-lit-x 17 2))
                    (ww32 (+ tr 4) (hook-br 17))
                    (ww64 (+ tr 8) target)
                    1))))
      ((= (logand w #xFF000010) #x54000000)                            ; B.cond
       (let ((target (wrap 64 (+ addr (sext 21 (ash (ldb (byte 19 5) w) 2))))))
         (declare (type (unsigned-byte 64) target))
         (hook-emit-cond-branch tr (logior (logand w #xFF00001F) (ash 4 5)) next-pc target)))
      ((= (logand w #x7E000000) #x34000000)                            ; CBZ / CBNZ
       (let ((target (wrap 64 (+ addr (sext 21 (ash (ldb (byte 19 5) w) 2))))))
         (declare (type (unsigned-byte 64) target))
         (hook-emit-cond-branch tr (logior (logand w #xFF00001F) (ash 4 5)) next-pc target)))
      ((= (logand w #x7E000000) #x36000000)                            ; TBZ / TBNZ
       (let ((target (wrap 64 (+ addr (sext 16 (ash (ldb (byte 14 5) w) 2))))))
         (declare (type (unsigned-byte 64) target))
         (hook-emit-cond-branch tr (logior (logand w #xFFF8001F) (ash 4 5)) next-pc target)))
      ((= (logand w #x3B000000) #x18000000)                            ; literal loads / PRFM
       (let* ((v (logbitp 26 w))
              (opc (ldb (byte 2 30) w))
              (rt (ldb (byte 5 0) w))
              (ea (wrap 64 (+ addr (sext 21 (ash (ldb (byte 19 5) w) 2))))))
         (declare (type (unsigned-byte 32) opc rt) (type (unsigned-byte 64) ea))
         (cond ((and v (= opc 3)) 0)                                    ; unallocated SIMD literal
               ((and (not v) (= opc 3)) (hook-emit-step tr #xD503201F next-pc 17))
               (t (let ((ld-base (if v
                                     (case opc (0 #xBD400220) (1 #xFD400220) (t #x3DC00220))
                                     (case opc (0 #xB9400220) (1 #xF9400220) (t #xB9800220))))
                        (jmp (if (and (not v) (= rt 17)) 16 17)))
                    (declare (type (unsigned-byte 32) ld-base jmp))
                    (ww32 tr (hook-ldr-lit-x 17 4))
                    (ww32 (+ tr 4) (logior ld-base rt))
                    (ww32 (+ tr 8) (hook-ldr-lit-x jmp 4))
                    (ww32 (+ tr 12) (hook-br jmp))
                    (ww64 (+ tr 16) ea)
                    (ww64 (+ tr 24) next-pc)
                    1)))))
      (t (hook-emit-step tr w next-pc 17)))))

(defun hook-select (first m)
  "the entry of the symbol whose entries begin at FIRST that holds for
   module M's version, or -1"
  (declare (type (unsigned-byte 32) first m))
  (let ((found -1))
    (declare (type (signed-byte 32) found))
    (dotimes (i (hook-span first))
      (let* ((k (+ first i)) (key (hook-key k))
             (v (cond ((= key 1) (aref *hook-mod-sdk* m)) ((= key 3) (aref *hook-mod-movie* m)) (t 0))))
        (declare (type (unsigned-byte 32) k key v))
        (when (and (< found 0) (or (= key 0) (and (/= v 0) (>= v (hook-lo k)) (< v (hook-hi k)))))
          (setq found k))))
    found))

(defun hook-patch-site (site addr)
  "save original first word at ADDR in SITE's trampoline and write its hook SVC trap"
  (declare (type (unsigned-byte 32) site) (type (unsigned-byte 64) addr))
  (let ((w (wr32 addr))
        (tr (hook-tramp-at site)))
    (declare (type (unsigned-byte 32) w) (type (unsigned-byte 64) tr))
    (setf (aref *hook-site-orig-word* site) w
          (aref *hook-site-invalid* site) 0
          (aref *hook-site-tramp-pc* site) 0)
    (if (= (hook-write-tramp tr addr w) 1)
        (setf (aref *hook-site-tramp* site) 1)
        (setf (aref *hook-site-tramp* site) 0 *hook-no-original* (+ *hook-no-original* 1)))
    (ww32 addr (hook-svc-word (+ +hook-trap+ 1 site))))
  nil)

(defun hook-site-add (addr k)
  "the function at ADDR takes entry K"
  (declare (type (unsigned-byte 64) addr) (type (unsigned-byte 32) k))
  (let ((w (wr32 addr)))
    (cond ((and (= (logand w #xFFE0001F) #xD4000001) (>= (ldb (byte 16 5) w) (+ +hook-trap+ 1)))
           (setq *hook-aliases* (+ *hook-aliases* 1)))
          ((>= *hook-sites* hook-site-max) (setq *hook-full* (+ *hook-full* 1)))
          (t (let ((site *hook-sites*))
               (setf (aref *hook-site-addr* site) addr (aref *hook-site-entry* site) k)
               (hook-patch-site site addr)
               (setq *hook-sites* (+ site 1)))))
    nil))

(defun hook-stage-site (addr k)
  "record pending site for ADDR -> K without modifying guest code yet"
  (declare (type (unsigned-byte 64) addr) (type (unsigned-byte 32) k))
  (let ((dup nil))
    (dotimes (j *hook-sites*)
      (when (= (aref *hook-site-addr* j) addr) (setq dup t) (return)))
    (cond (dup (setq *hook-aliases* (+ *hook-aliases* 1)))
          ((>= *hook-sites* hook-site-max) (setq *hook-full* (+ *hook-full* 1)))
          (t (let ((site *hook-sites*))
               (setf (aref *hook-site-addr* site) addr (aref *hook-site-entry* site) k)
               (setq *hook-sites* (+ site 1))))))
  nil)

(defun hook-select-any (first)
  "an unversioned (or first described) entry of the symbol whose entries begin at FIRST, or -1"
  (declare (type (unsigned-byte 32) first))
  (let ((found -1) (fallback -1))
    (declare (type (signed-byte 32) found fallback))
    (dotimes (i (hook-span first))
      (let ((k (+ first i)))
        (declare (type (unsigned-byte 32) k))
        (when (hook-importable-p k)
          (when (and (< found 0) (= (hook-key k) 0)) (setq found k))
          (when (< fallback 0) (setq fallback k)))))
    (if (>= found 0) found fallback)))

(defun hook-stub-for-entry (k)
  "guest address of a stub site in +HOOK-BASE+ for entry K (allocated on first call), or 0 when full"
  (declare (type (unsigned-byte 32) k))
  (if (>= k hook-entry-max)
      0
      (let ((addr (aref *hook-entry-stub* k)))
        (declare (type (unsigned-byte 64) addr))
        (cond ((/= addr 0) addr)
              ((>= *hook-sites* hook-site-max)
               (setq *hook-full* (+ *hook-full* 1))
               0)
              (t (let* ((site *hook-sites*)
                        (stub (hook-tramp-at site)))
                   (declare (type (unsigned-byte 32) site) (type (unsigned-byte 64) stub))
                   (ww32 stub (hook-svc-word (+ +hook-trap+ 1 site)))
                   (ww32 (+ stub 4) #xD65F03C0)                       ; ret
                   (setf (aref *hook-site-addr* site) stub
                         (aref *hook-site-entry* site) k
                         (aref *hook-site-tramp* site) 0
                         (aref *hook-entry-stub* k) stub)
                   (setq *hook-sites* (+ site 1))
                   stub))))))

(defun hook-restore (addr size)
  "invalidate any native hook sites inside [ADDR, ADDR + SIZE) overwritten by guest detours (ext_skyline) (UNVERIFIED)"
  (declare (type (unsigned-byte 64) addr size))
  (when (= size 0) (return-from hook-restore nil))
  (let ((end (if (> size (- #xFFFFFFFFFFFFFFFF addr)) #xFFFFFFFFFFFFFFFF (+ addr size))))
    (declare (type (unsigned-byte 64) end))
    (dotimes (site *hook-sites*)
      (let ((a (aref *hook-site-addr* site)))
        (declare (type (unsigned-byte 64) a))
        (when (and (= (aref *hook-site-invalid* site) 0)
                   (>= a addr) (< a end)
                   (/= (wr32 a) (hook-svc-word (+ +hook-trap+ 1 site))))
          (setf (aref *hook-site-invalid* site) 1)
          (when (< site *hook-boot-sites*)
            (setq *hook-boot-dirty* 1))))))
  nil)

(defun hook-trampoline-p (site tramp-pc end)
  "return T if TRAMP-PC (< END) holds an ext_skyline / And64InlineHook mod trampoline for SITE (UNVERIFIED)"
  (declare (type (unsigned-byte 32) site) (type (unsigned-byte 64) tramp-pc end))
  (when (or (>= site *hook-sites*) (= tramp-pc 0) (/= (logand tramp-pc 3) 0) (>= tramp-pc end))
    (return-from hook-trampoline-p nil))
  (let ((addr (aref *hook-site-addr* site))
        (orig-w (aref *hook-site-orig-word* site)))
    (declare (type (unsigned-byte 64) addr) (type (unsigned-byte 32) orig-w))
    (dolist (k '(1 4 5) nil)
      (declare (type (unsigned-byte 32) k))
      (let ((at (+ tramp-pc (* 4 k)))
            (back (+ addr (* 4 k))))
        (declare (type (unsigned-byte 64) at back))
        (when (<= (+ at 4) end)
          (let ((match (= (wr32 tramp-pc) orig-w)))
            (loop for j from 1 below k while match do
              (when (/= (wr32 (+ tramp-pc (* 4 j))) (wr32 (+ addr (* 4 j))))
                (setq match nil)))
            (when match
              (let ((w (wr32 at)))
                (declare (type (unsigned-byte 32) w))
                (when (if (>= back at)
                          (let ((diff (- back at)))
                            (and (< diff #x8000000)
                                 (= w (logior #x14000000 (logand (ash diff -2) #x3FFFFFF)))))
                          (let ((diff (- at back)))
                            (and (<= diff #x8000000)
                                 (= w (logior #x14000000 (logand (ash (wrap 64 (- diff)) -2) #x3FFFFFF))))))
                  (return-from hook-trampoline-p t))
                (when (= w #xD503201F) (setq at (+ at 4)))
                (when (and (<= (+ at 16) end)
                           (= (wr32 at) #x58000051)
                           (= (wr32 (+ at 4)) #xD61F0220)
                           (= (wr64 (+ at 8)) back))
                  (return-from hook-trampoline-p t))))))))))

(defun hook-trampoline-attach (site tramp-pc &optional (end #xFFFFFFFFFFFFFFFF))
  "attach native hook entry of SITE onto mod trampoline TRAMP-PC (< END) -> new site index, or -1 (UNVERIFIED)"
  (declare (type (unsigned-byte 32) site) (type (unsigned-byte 64) tramp-pc end))
  (unless (hook-trampoline-p site tramp-pc end)
    (return-from hook-trampoline-attach -1))
  (dotimes (j *hook-sites*)
    (when (= (aref *hook-site-addr* j) tramp-pc)
      (setf (aref *hook-site-tramp-pc* site) tramp-pc)
      (return-from hook-trampoline-attach j)))
  (when (>= *hook-sites* hook-site-max)
    (setq *hook-full* (+ *hook-full* 1))
    (return-from hook-trampoline-attach -1))
  (let ((new-site *hook-sites*)
        (k (aref *hook-site-entry* site)))
    (declare (type (unsigned-byte 32) new-site k))
    (setf (aref *hook-site-addr* new-site) tramp-pc
          (aref *hook-site-entry* new-site) k)
    (hook-patch-site new-site tramp-pc)
    (setf (aref *hook-site-tramp-pc* site) tramp-pc)
    (setq *hook-sites* (+ new-site 1))
    new-site))

(declaim (type (unsigned-byte 8) *hook-resolve-why*))
(defparameter *hook-resolve-why* 0)  ; why HOOK-RESOLVE-STUB's last call gave 0 (HOOK-LOOKUP-TRACE)

(defun hook-resolve-stub (name-addr)
  "guest address of a stub site for the described hook named by the NUL-terminated string at NAME-ADDR, or 0.
   Why it gave 0 in *HOOK-RESOLVE-WHY*: 1 no name (address 0), 2 no hook has the name, 3 its hook has no body,
   4 no site is free"
  (declare (type (unsigned-byte 64) name-addr))
  (if (= name-addr 0)
      (progn (setq *hook-resolve-why* 1) 0)
      (let* ((h (hook-name-hash name-addr))
             (first (hook-find h *label-part*)))
        (declare (type (unsigned-byte 64) h) (type (signed-byte 32) first))
        (if (< first 0)
            (progn (setq *hook-resolve-why* 2) 0)
            (let ((k (hook-select-any first)))
              (declare (type (signed-byte 32) k))
              (if (< k 0)
                  (progn (setq *hook-resolve-why* 3) 0)
                  (let ((stub (hook-stub-for-entry k)))
                    (declare (type (unsigned-byte 64) stub))
                    (setq *hook-resolve-why* (if (= stub 0) 4 0))
                    stub)))))))

;; the trace of a lookup (*HORIZON-TRACE*, --log 4), after HOOK-RESOLVE-STUB gave STUB for the name at NAME-ADDR:
;; a lookup that gave a function is counted (*NVN-FOUND*); one that gave 0 is counted (*NVN-ZERO*) and has a
;; line: the thread, the loader (LOADER 0 nvnBootstrapLoader, 1 nvnDeviceGetProcAddress), the name, x30 with
;; its module and offset (the hook's caller: the trap leaves x30 as the call set it), and why. The trace only
;; reads the guest -> STUB
(defun hook-lookup-trace (loader name-addr stub)
  (declare (type (unsigned-byte 8) loader) (type (unsigned-byte 64) name-addr stub))
  (when (= *horizon-trace* 1)
    (if (/= stub 0)
        (setq *nvn-found* (wrap 64 (+ *nvn-found* 1)))
        (let ((lr (aref (a64-x (aref *k-cpu* *thr-current*)) 30)))
          (declare (type (unsigned-byte 64) lr))
          (setq *nvn-zero* (wrap 64 (+ *nvn-zero* 1)))
          (host-write-string "nvn: [trace] thread ")
          (host-write-udec (aref *k-id* *thr-current*))
          (host-write-string (if (= loader 0) ", nvnBootstrapLoader " ", nvnDeviceGetProcAddress "))
          (if (= name-addr 0) (host-write-string "(no name)") (say-wide-name name-addr))
          (host-write-string " -> 0, lr ")
          (host-write-hex lr 10)
          (say-module-at lr)
          (host-write-string (case *hook-resolve-why*
                               (1 ": the name's address is 0")
                               (2 ": no hook has the name")
                               (3 ": its hook has no body")
                               (t ": no hook site is free")))
          (host-newline))))
  stub)

(defmacro hook-attach-match-p (addr h len)
  (let ((sym "_ZN2nn2os33AttachReadableHandleToSystemEventEPNS0_15SystemEventTypeEjbNS0_14EventClearModeE"))
    `(and (= ,h ,(hook-fnv sym))
          (= ,len ,(length sym))
          (bytes-at-p ,addr ,sym))))

(defmacro hook-destroy-match-p (addr h len)
  (let ((sym "_ZN2nn2os18DestroySystemEventEPNS0_15SystemEventTypeE"))
    `(and (= ,h ,(hook-fnv sym))
          (= ,len ,(length sym))
          (bytes-at-p ,addr ,sym))))

(defconstant +fnv-znwm+ #.(hook-fnv "_Znwm"))
(defconstant +fnv-zdlpv+ #.(hook-fnv "_ZdlPv"))
(defconstant +fnv-prepo-add+ #.(hook-fnv "_ZN2nn5prepo10PlayReport3AddEPKcRKNS0_10Any64BitIdE"))
(defconstant +len-prepo-add+ #.(length "_ZN2nn5prepo10PlayReport3AddEPKcRKNS0_10Any64BitIdE"))

(defun hook-install ()
  "hook every described function the program's modules export -> the sites made"
  (setq *hook-sites* 0 *hook-missed* 0 *hook-undescribed* 0 *hook-aliases* 0 *hook-no-original* 0
        *hook-full* 0 *hook-no-original-said* 0 *hook-site* 0 *hook-resumed* 0 *hook-pc-set* 0
        *hook-depth* 0 *hook-on-kcpu* 0 *hook-attach-event-fn* 0
        *hook-destroy-event-fn* 0 *hook-sym-new* 0 *hook-sym-delete* 0 *hook-sym-prepo-add* 0
        *hook-boot-sites* 0 *hook-boot-dirty* 0)
  (dotimes (i hook-entry-max) (setf (aref *hook-calls* i) 0 (aref *hook-entry-stub* i) 0))
  (dotimes (i hook-site-max)
    (setf (aref *hook-site-orig-word* i) 0 (aref *hook-site-invalid* i) 0 (aref *hook-site-tramp-pc* i) 0
          (aref *hook-boot-weak-kind* i) 0))
  (dotimes (i (* thread-max +hook-weak-stride+)) (setf (aref *hook-weak-calls* i) 0))
  (dotimes (i thread-max) (setf (aref *hook-resume* i) 0 (aref *hook-call-depth* i) 0))
  (ww32 +hook-base+ (hook-svc-word +hook-trap+))                        ; the resume word
  (ww32 (+ +hook-base+ 4) (hook-svc-word +hook-call-ret+))              ; the guest-callback return sentinel
  (alloc-reset)                                                         ; the allocator's window empty
  (libc-reset)                                                          ; strtok at no string
  (condvar-reset)                                                       ; no C++ library mutex held
  (libc-num-reset)                                                      ; rand at its first seed
  (pl-nn-reset)
  (gs-reset)
  (codec-reset)
  (prepo-reset)                                                         ; play report rate-limit rings empty
  (audiodev-reset)                                                      ; audio device volume and auto-tune defaults
  (nnaudio-out-reset)                                                   ; audio out slots
  (nnaudio-stream-reset)                                                ; audio input/output stream slots
  (nnfs-reset)
  (nnro-reset)
  (nntime-reset)
  (nn-audren-reset)                                                     ; native audio renderer state & SDK manager symbols
  (when (= *npdm-is64* 0)
    (say 1 "hooks: 32-bit program (AArch32): skipping A64 nn hooks")
    (return-from hook-install 0))
  (let ((alloc-off (/= (alloc-kept) 0)))
    (dotimes (m *mod-count*)
      (setf (aref *hook-mod-sdk* m) (module-version m 1) (aref *hook-mod-movie* m) (module-version m 3))
      (let ((base (aref *mod-base* m)))
        (dotimes (i (aref *mod-nsyms* m))
          (let* ((s (+ base (aref *mod-symtab* m) (* i +sym-size+)))
                 (info (wr8 (+ s 4))) (shndx (ash (wr32 (+ s 4)) -16)) (value (wr64 (+ s 8))))
            (when (and (= (logand info 15) 2) (or (= (ash info -4) 1) (= (ash info -4) 2)) (/= shndx 0) (/= value 0))
              (let* ((name-addr (+ base (aref *mod-strtab* m) (wr32 s)))
                     (h (hook-name-hash name-addr))
                     (exact (hook-find h *label-part*))
                     (first (if (>= exact 0) exact (hook-find-pattern name-addr *label-part*))))
                (declare (type (unsigned-byte 64) name-addr h) (type (signed-byte 32) exact first))
                (when (and (= *hook-attach-event-fn* 0) (hook-attach-match-p name-addr h *label-part*))
                  (setq *hook-attach-event-fn* (+ base value)))
                (when (and (= *hook-destroy-event-fn* 0) (hook-destroy-match-p name-addr h *label-part*))
                  (setq *hook-destroy-event-fn* (+ base value)))
                (when (and (= *hook-sym-new* 0) (= h +fnv-znwm+) (= *label-part* 5) (bytes-at-p name-addr "_Znwm"))
                  (setq *hook-sym-new* (+ base value)))
                (when (and (= *hook-sym-delete* 0) (= h +fnv-zdlpv+) (= *label-part* 6) (bytes-at-p name-addr "_ZdlPv"))
                  (setq *hook-sym-delete* (+ base value)))
                (when (and (= *hook-sym-prepo-add* 0) (= h +fnv-prepo-add+) (= *label-part* +len-prepo-add+)
                           (bytes-at-p name-addr "_ZN2nn5prepo10PlayReport3AddEPKcRKNS0_10Any64BitIdE"))
                  (setq *hook-sym-prepo-add* (+ base value)))
                (nn-audren-capture-sym name-addr *label-part* (+ base value))
                (when (>= first 0)
                  (let ((k (hook-select first m)))
                    (declare (type (signed-byte 32) k))
                    (cond ((< k 0) (setq *hook-missed* (+ *hook-missed* 1)))
                          ((or (not (hook-patchable-p k))
                               (and alloc-off (hook-alloc-p k))
                               (not (hook-check-p k (+ base value))))
                           (setq *hook-undescribed* (+ *hook-undescribed* 1)))
                          (t (hook-stage-site (+ base value) k)))))))))))
    ;; patch guest entries only after all :check scans (alloc-new-shape, alloc-vector-shape) finish on clean text
    (dotimes (site *hook-sites*)
      (hook-patch-site site (aref *hook-site-addr* site))
      (setf (aref *hook-boot-weak-kind* site) (hook-entry-weak-kind (aref *hook-site-entry* site))))
    (setq *hook-boot-sites* *hook-sites*))
  (when (> (+ *hook-sites* *hook-missed*) 0)
    (say 1 "hooks: " (udec *hook-sites*) " functions take their hook, " (udec *hook-undescribed*)
         " declared run their own code, " (udec *hook-missed*) " of no version that holds, "
         (udec *hook-aliases*) " aliases"))
  (when (> *hook-full* 0)
    (say 0 "hooks: " (udec *hook-full*) " functions left with their own code: more than "
         (udec hook-site-max) " sites"))
  *hook-sites*)

;;; ---- synchronous guest callback re-entry -----------------------------------------------------------------------

(declaim (type (unsigned-byte 32) *hook-depth* *hook-on-kcpu*)
         (type (simple-array (unsigned-byte 32) (256)) *hook-call-depth*)
         (type (simple-array (unsigned-byte 32) (1024))
               *hook-call-site* *hook-call-resumed* *hook-call-woke* *hook-call-pc-set*
               *hook-call-nzcv* *hook-call-exc* *hook-call-fpcr* *hook-call-fpsr* *hook-call-excl*)
         (type (simple-array (unsigned-byte 64) (1024)) *hook-call-pc* *hook-call-npc*)
         (type (simple-array (unsigned-byte 64) (32768)) *hook-call-x* *hook-call-v-lo* *hook-call-v-hi*))
(defparameter *hook-depth* 0)
(defparameter *hook-on-kcpu* 0)
(defparameter *hook-call-depth* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-site* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-resumed* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-woke* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-pc-set* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-nzcv* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-exc* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-fpcr* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-fpsr* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-excl* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-call-pc* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *hook-call-npc* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *hook-call-x* (make-array 32768 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *hook-call-v-lo* (make-array 32768 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *hook-call-v-hi* (make-array 32768 :element-type '(unsigned-byte 64) :initial-element 0))

(defun hook-call-guest (fn a0 a1 a2 a3)
  "call guest A64 function FN(A0, A1, A2, A3) synchronously on the current thread's *K-CPU*, saving/restoring
   A64 registers and hook dispatch globals -> 1 on clean RET, 0 on fault/block/not-in-hook.
   On host threads (sched-host-mode-p), guest slices run with the machine lock released and blocking calls
   inside the callback yield and resume on the thread's host thread instead of aborting the callback."
  (declare (type (unsigned-byte 64) fn a0 a1 a2 a3))
  (let* ((slot *thr-current*)
         (d (aref *hook-call-depth* slot)))
    (declare (type (unsigned-byte 32) slot d))
    (when (or (= fn 0) (= *hook-depth* 0) (= *hook-on-kcpu* 0) (>= d +hook-call-max+))
      (return-from hook-call-guest 0))
    (let* ((idx (+ (* slot +hook-call-max+) d))
           (cpu (aref *k-cpu* slot))
           (base (* idx 32))
           (state0 (aref *thr-state* slot))
           (host-thr (and (sched-host-mode-p) (= (host-sched-self) slot)))
           (ret-pc (+ +hook-base+ 4))
           (ret-word (hook-svc-word +hook-call-ret+))
           (ok 0)
           (done 0)
           (budget 10000000))
      (declare (type (unsigned-byte 32) idx base state0 ret-word ok done budget)
               (type a64 cpu)
               (type (unsigned-byte 64) ret-pc))
      (setf (aref *hook-call-depth* slot) (+ d 1))
      ;; save hook dispatch state and A64 user registers (X0..X30 + SP, V0..V31, PC, NZCV, FPCR/FPSR)
      (setf (aref *hook-call-site* idx) *hook-site*
            (aref *hook-call-resumed* idx) *hook-resumed*
            (aref *hook-call-woke* idx) *hook-woke*
            (aref *hook-call-pc-set* idx) *hook-pc-set*
            (aref *hook-call-pc* idx) (a64-pc cpu)
            (aref *hook-call-npc* idx) (a64-npc cpu)
            (aref *hook-call-nzcv* idx) (a64-nzcv cpu)
            (aref *hook-call-exc* idx) (a64-exc cpu)
            (aref *hook-call-fpcr* idx) (a64-fpcr cpu)
            (aref *hook-call-fpsr* idx) (a64-fpsr cpu)
            (aref *hook-call-excl* idx) (a64-excl-on cpu))
      (dotimes (i 32)
        (setf (aref *hook-call-x* (+ base i)) (aref (a64-x cpu) i))
        (let ((v (aref (a64-v cpu) i)))
          (declare (type (unsigned-byte 128) v))
          (setf (aref *hook-call-v-lo* (+ base i)) (ldb (byte 64 0) v)
                (aref *hook-call-v-hi* (+ base i)) (ldb (byte 64 64) v))))
      (unless (= (wr32 ret-pc) ret-word) (ww32 ret-pc ret-word))
      (setf (aref (a64-x cpu) (hook-arg-reg 0)) a0
            (aref (a64-x cpu) (hook-arg-reg 1)) a1
            (aref (a64-x cpu) (hook-arg-reg 2)) a2
            (aref (a64-x cpu) (hook-arg-reg 3)) a3
            (aref (a64-x cpu) (hook-link-reg)) ret-pc
            (a64-pc cpu) fn
            (a64-npc cpu) fn
            (a64-exc cpu) +exc-none+
            (a64-excl-on cpu) 0)
      (loop while (and (= done 0) (> budget 0)) do
        (let ((ran 0))
          (declare (type (unsigned-byte 32) ran))
          (if host-thr
              (let ((sd *hook-depth*) (sk *hook-on-kcpu*) (ss *hook-site*)
                    (sr *hook-resumed*) (sw *hook-woke*) (sp *hook-pc-set*)
                    (slice (min budget (the (unsigned-byte 32) (sched-host-quantum)))))
                (declare (type (unsigned-byte 32) sd sk ss sr sw sp slice))
                (setq *hook-depth* 0 *hook-on-kcpu* 0 *hook-site* 0
                      *hook-resumed* 0 *hook-woke* 0 *hook-pc-set* 0)
                (when (sched-host-need-yield-p)
                  (unless (sched-host-yield-wait slot)
                    (setq done 1)))
                (when (= done 0)
                  (sched-host-unlock-step)
                  (setq ran (os-run cpu slice))
                  (sched-host-relock-step slot)
                  (setq *sched-steps* (wrap 64 (+ *sched-steps* ran))
                        *sched-ran* (wrap 64 (+ *sched-ran* ran))))
                (setq *hook-depth* sd *hook-on-kcpu* sk *hook-site* ss
                      *hook-resumed* sr *hook-woke* sw *hook-pc-set* sp))
              (setq ran (os-run cpu budget)))
          (when (= done 0)
            (setq budget (if (>= budget ran) (- budget ran) 0))
            (let ((exc (a64-exc cpu))
                  (pc (a64-pc cpu)))
              (declare (type (unsigned-byte 8) exc) (type (unsigned-byte 64) pc))
              (cond ((= exc +exc-syscall+)
                     (if (= pc ret-pc)
                         (setq ok 1 done 1)
                         (let ((n (ldb (byte 16 5) (wr32 pc))))
                           (declare (type (unsigned-byte 32) n))
                           (setf (a64-exc cpu) +exc-none+ (a64-pc cpu) (wrap 64 (+ pc 4)))
                           (let ((r (if (>= n +hook-trap+) (hook-trap cpu n) (svc-dispatch cpu n))))
                             (declare (type (unsigned-byte 32) r))
                             (when host-thr (sched-host-spawn))
                             (cond ((or (/= r 0) (/= *k-exit* 0))
                                    (setq done 1))
                                   ((and host-thr (= (aref *thr-state* slot) thread-waiting))
                                    (let ((sd *hook-depth*) (sk *hook-on-kcpu*) (ss *hook-site*)
                                          (sr *hook-resumed*) (sw *hook-woke*) (sp *hook-pc-set*))
                                      (declare (type (unsigned-byte 32) sd sk ss sr sw sp))
                                      (setq *hook-depth* 0 *hook-on-kcpu* 0 *hook-site* 0
                                            *hook-resumed* 0 *hook-woke* 0 *hook-pc-set* 0)
                                      (unless (sched-host-yield-wait slot)
                                        (setq done 1))
                                      (setq *hook-depth* sd *hook-on-kcpu* sk *hook-site* ss
                                            *hook-resumed* sr *hook-woke* sw *hook-pc-set* sp)))
                                   ((/= (aref *thr-state* slot) state0)
                                    (setq done 1)))))))
                    ((and (= exc +exc-none+) (/= pc 0) (/= pc ret-pc) (> ran 0))
                     nil)
                    (t
                     (setq done 1)))))))
      ;; restore A64 registers and outer hook dispatch state unconditionally, preserving callee X0 on clean RET
      (let ((ret-x0 (aref (a64-x cpu) (hook-res-reg))))
        (declare (type (unsigned-byte 64) ret-x0))
        (setq *hook-call-vres* (wrap 64 (aref (a64-v cpu) (hook-res-vreg))))
        (dotimes (i 32)
          (setf (aref (a64-x cpu) i) (aref *hook-call-x* (+ base i))
                (aref (a64-v cpu) i) (logior (aref *hook-call-v-lo* (+ base i))
                                             (ash (aref *hook-call-v-hi* (+ base i)) 64))))
        (when (= ok 1)
          (setf (aref (a64-x cpu) (hook-res-reg)) ret-x0)))
      (setf (a64-pc cpu) (aref *hook-call-pc* idx)
            (a64-npc cpu) (aref *hook-call-npc* idx)
            (a64-nzcv cpu) (aref *hook-call-nzcv* idx)
            (a64-exc cpu) (aref *hook-call-exc* idx)
            (a64-fpcr cpu) (aref *hook-call-fpcr* idx)
            (a64-fpsr cpu) (aref *hook-call-fpsr* idx)
            (a64-excl-on cpu) (aref *hook-call-excl* idx)
            *hook-site* (aref *hook-call-site* idx)
            *hook-resumed* (aref *hook-call-resumed* idx)
            *hook-woke* (aref *hook-call-woke* idx)
            *hook-pc-set* (aref *hook-call-pc-set* idx)
            (aref *hook-call-depth* slot) d)
      ok)))

;;; ---- the trap --------------------------------------------------------------------------------------------------

(defun hook-enter (cpu site resumed)
  (declare (type a64 cpu) (type (unsigned-byte 32) site resumed))
  (when (= (aref *hook-site-invalid* site) 1)
    (setf (a64-pc cpu) (aref *hook-site-addr* site))
    (return-from hook-enter 0))
  (let ((k (aref *hook-site-entry* site))
        (d *hook-depth*)
        (prev-k *hook-on-kcpu*))
    (declare (type (unsigned-byte 32) k d prev-k))
    (setq *hook-depth* (+ d 1)
          *hook-on-kcpu* (if (eq cpu (aref *k-cpu* *thr-current*)) 1 0)
          *hook-site* site *hook-resumed* resumed *hook-pc-set* 0)
    (setf (aref *hook-calls* k) (wrap 64 (+ (aref *hook-calls* k) 1)))
    (if (= *hook-verify* 1) (hook-verify-run cpu site k) (hook-run cpu k))
    (setq *hook-depth* d *hook-on-kcpu* prev-k)
    (when (= *hook-pc-set* 0) (setf (a64-pc cpu) (aref (a64-x cpu) (hook-link-reg))))
    (setq *hook-resumed* 0)
    0))

(defun hook-trap-weak (slot cpu pc n)
  "Handle boot-frozen lock-free nn hooks for thread SLOT at A64 PC (SVC #N >= +HOOK-TRAP+) without
   sched_lock -> 0 when completed, or OS-CALL-NOT-WEAK to fall back under sched_lock (contended lock,
   self-reentry/abort path, dynamic/non-weak hook, resume trap +HOOK-TRAP+, or unbooted tag)."
  (declare (type (unsigned-byte 32) slot n) (type a64 cpu) (type (unsigned-byte 64) pc))
  (when (= n +hook-trap+)
    (return-from hook-trap-weak os-call-not-weak))
  (let ((site (- n +hook-trap+ 1)))
    (declare (type (unsigned-byte 32) site))
    (when (>= site *hook-sites*)
      (return-from hook-trap-weak os-call-not-weak))
    (let ((kind (if (< site *hook-boot-sites*) (aref *hook-boot-weak-kind* site) +hook-weak-none+))
          (base (* slot +hook-weak-stride+)))
      (declare (type (unsigned-byte 8) kind) (type (unsigned-byte 32) base))
      (cond
        ((= kind +hook-weak-none+)
         (when (/= (aref *hook-site-invalid* site) 0)
           (return-from hook-trap-weak os-call-not-weak))
         (let ((r (hook-run-weak cpu (aref *hook-site-entry* site))))
           (declare (type (unsigned-byte 16) r))
           (when (= r os-call-not-weak)
             (return-from hook-trap-weak os-call-not-weak))
           (setf (aref *k-svc-pc* slot) pc
                 (a64-exc cpu) 0
                 (a64-pc cpu) (aref (a64-x cpu) (hook-link-reg))
                 (aref *k-late* slot) 0)
           0))
        ((= kind +hook-weak-cs-init+)
         (let ((cs (aref (a64-x cpu) 0)))
           (declare (type (unsigned-byte 64) cs))
           (ww32 cs 0)
           (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                 (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                 (aref *hook-weak-calls* base) (wrap 64 (+ (aref *hook-weak-calls* base) 1)))
           0))
        ((or (= kind +hook-weak-cs-enter+) (= kind +hook-weak-sdk-lock+))
         (let ((cs (aref (a64-x cpu) 0))
               (tag (aref *k-handle* slot)))
           (declare (type (unsigned-byte 64) cs) (type (unsigned-byte 32) tag))
           (if (and (/= tag 0) (word-cas cs 0 tag))
               (let ((idx (+ base (- kind 1))))
                 (declare (type (unsigned-byte 32) idx))
                 (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                       (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                       (aref *hook-weak-calls* idx) (wrap 64 (+ (aref *hook-weak-calls* idx) 1)))
                 0)
               os-call-not-weak)))
        ((= kind +hook-weak-cs-try-enter+)
         (let ((cs (aref (a64-x cpu) 0))
               (tag (aref *k-handle* slot)))
           (declare (type (unsigned-byte 64) cs) (type (unsigned-byte 32) tag))
           (if (= tag 0)
               os-call-not-weak
               (let ((ok (if (word-cas cs 0 tag) 1 0))
                     (idx (+ base (- kind 1))))
                 (declare (type (unsigned-byte 64) ok) (type (unsigned-byte 32) idx))
                 (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                       (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                       (aref (a64-x cpu) 0) ok
                       (aref *hook-weak-calls* idx) (wrap 64 (+ (aref *hook-weak-calls* idx) 1)))
                 0))))
        ((or (= kind +hook-weak-cs-leave+) (= kind +hook-weak-sdk-unlock+))
         (let ((cs (aref (a64-x cpu) 0))
               (tag (aref *k-handle* slot)))
           (declare (type (unsigned-byte 64) cs) (type (unsigned-byte 32) tag))
           ;; Atomic CAS (not read-then-store): a waiter under sched_lock can set +handle-wait+
           ;; between a read and a plain store, which would clear the bit and lose the wake.
           (if (and (/= tag 0) (word-cas cs tag 0))
               (let ((idx (+ base (- kind 1))))
                 (declare (type (unsigned-byte 32) idx))
                 (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                       (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                       (aref *hook-weak-calls* idx) (wrap 64 (+ (aref *hook-weak-calls* idx) 1)))
                 0)
               os-call-not-weak)))
        ((= kind +hook-weak-cs-mine+)
         (let ((cs (aref (a64-x cpu) 0))
               (tag (aref *k-handle* slot)))
           (declare (type (unsigned-byte 64) cs) (type (unsigned-byte 32) tag))
           (if (= tag 0)
               os-call-not-weak
               (let ((mine (if (= (logand (wr32 cs) (lognot +handle-wait+)) tag) 1 0))
                     (idx (+ base (- kind 1))))
                 (declare (type (unsigned-byte 64) mine) (type (unsigned-byte 32) idx))
                 (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                       (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                       (aref (a64-x cpu) 0) mine
                       (aref *hook-weak-calls* idx) (wrap 64 (+ (aref *hook-weak-calls* idx) 1)))
                 0))))
        ((= kind +hook-weak-sdk-try-lock+)
         (let ((m (aref (a64-x cpu) 0))
               (tag (aref *k-handle* slot)))
           (declare (type (unsigned-byte 64) m) (type (unsigned-byte 32) tag))
           (if (= tag 0)
               os-call-not-weak
               (let ((idx (+ base (- kind 1))))
                 (declare (type (unsigned-byte 32) idx))
                 (cond
                   ((word-cas m 0 tag)
                    (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                          (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                          (aref (a64-x cpu) 0) 1
                          (aref *hook-weak-calls* idx) (wrap 64 (+ (aref *hook-weak-calls* idx) 1)))
                    0)
                   (t
                    (let ((v (wr32 m)))
                      (declare (type (unsigned-byte 32) v))
                      (if (or (= v 0) (= (logand v (lognot +handle-wait+)) tag))
                          os-call-not-weak
                          (progn
                            (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                                  (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                                  (aref (a64-x cpu) 0) 0
                                  (aref *hook-weak-calls* idx) (wrap 64 (+ (aref *hook-weak-calls* idx) 1)))
                            0)))))))))
        ((= kind +hook-weak-steady-now+)
         (let ((ns (wrap 64 (* (clock-now) 1000)))
               (idx (+ base (- kind 1))))
           (declare (type (unsigned-byte 64) ns) (type (unsigned-byte 32) idx))
           (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                 (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                 (aref (a64-x cpu) 0) ns
                 (aref *hook-weak-calls* idx) (wrap 64 (+ (aref *hook-weak-calls* idx) 1)))
           0))
        ((= kind +hook-weak-core-number+)
         (let ((core (aref *thr-held-core* slot)))
           (declare (type (signed-byte 32) core))
           (if (< core 0)
               os-call-not-weak
               (let ((idx (+ base (- kind 1))))
                 (declare (type (unsigned-byte 32) idx))
                 (setf (aref *k-svc-pc* slot) pc (a64-exc cpu) 0
                       (a64-pc cpu) (aref (a64-x cpu) 30) (aref *k-late* slot) 0
                       (aref (a64-x cpu) 0) (wrap 64 core)
                       (aref *hook-weak-calls* idx) (wrap 64 (+ (aref *hook-weak-calls* idx) 1)))
                 0))))
        (t os-call-not-weak)))))

(defun hook-trap (cpu n)
  (declare (type a64 cpu) (type (unsigned-byte 32) n))
  (let ((slot *thr-current*))
    (if (= n +hook-trap+)
        (let ((site (aref *hook-resume* slot)))
          (if (= site 0)
              2
              (progn
                (setf (aref *hook-resume* slot) 0)
                (setq *hook-woke* (wrap 32 (aref (a64-x cpu) (hook-res-reg))))
                (hook-restore-arg-regs cpu slot)
                (hook-enter cpu (- site 1) 1))))
        (let ((site (- n +hook-trap+ 1)))
          (if (>= site *hook-sites*) 2 (hook-enter cpu site 0))))))
