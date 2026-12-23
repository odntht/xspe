;;;; ldst.lisp - PPU fixed-point and floating-point loads and stores.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Effective addresses are computed in 64 bits (core's ea); mem/set-mem
;;;; access them in the model's byte order (defmem ppu, util.lisp) and the
;;;; core memory takes them modulo 2^32 (src/core/mem.lisp). Update forms
;;;; write the EA to RA after the access; the invalid forms (RA = 0, or RA =
;;;; RT for loads) are not trapped: they do what the formula says.
;;;;
;;;; lwarx/ldarx and stwcx./stdcx.: the reservation holds the address and the
;;;; value loaded. A store conditional succeeds when a reservation exists, its
;;;; granule (the model's reservation size: the Cell's 128 bytes) is the one addressed, and
;;;; memory still holds the loaded value. Comparing the value lets other
;;;; threads and SPUs break a reservation simply by changing the data; a
;;;; store of the same value is not seen (the usual emulator trade-off).

;; EA of the D, DS and X forms

(in-package :isa.ppc)

(defmacro ea-d (ra d) `(ea (+ (reg0 gpr ,ra) (sext 16 ,d))))
(defmacro ea-du (ra d) `(ea (+ (reg gpr ,ra) (sext 16 ,d))))
(defmacro ea-ds (ra ds) `(ea (+ (reg0 gpr ,ra) (sext 16 (ash ,ds 2)))))
(defmacro ea-dsu (ra ds) `(ea (+ (reg gpr ,ra) (sext 16 (ash ,ds 2)))))
(defmacro ea-x (ra rb) `(ea (+ (reg0 gpr ,ra) (reg gpr ,rb))))
(defmacro ea-xu (ra rb) `(ea (+ (reg gpr ,ra) (reg gpr ,rb))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ppu-mnemonic (sym) (string-downcase (symbol-name sym))))

;; (def-int-loads (lbz lbzu lbzx lbzux) 34 87 8 nil): the D, D-update, X and
;; X-update forms of a zero (sign = nil) or sign (t) extending load
(defmacro def-int-loads ((d du x xu) dop xop width sign doc &optional features)
  (let ((val (if sign `(xwrap (sext ,width (mem ,width ea))) `(mem ,width ea)))
        (feat (when features `((:feature ,@features))))
        (atom (unless sign `((:atomic :op :load :width ,width :order :relaxed :ref "[PPCISA] Book II 1.6")))))
    `(progn
       ,@(when d
           `((defppu ,d ((,dop 6) "rt:5 ra:5 d:16") (:asm ,(ppu-mnemonic d) rt d ra) ,@feat (:doc ,doc) ,@atom
               (let ((ea (ea-d ra d))) (ppu-commit (set-reg gpr rt ,val))))))
       ,@(when du
           `((defppu ,du ((,(1+ dop) 6) "rt:5 ra:5 d:16") (:asm ,(ppu-mnemonic du) rt d ra) ,@feat
               (:doc ,(concatenate 'string doc " with Update"))
               (let ((ea (ea-du ra d))) (ppu-commit (set-reg gpr rt ,val)) (ppu-commit (set-reg gpr ra ea))))))
       (defppu ,x ((31 6) "rt:5 ra:5 rb:5" (,xop 10) ".") (:asm ,(ppu-mnemonic x) rt ra rb) ,@feat
         (:doc ,(concatenate 'string doc " Indexed"))
         (let ((ea (ea-x ra rb))) (ppu-commit (set-reg gpr rt ,val))))
       ,@(when xu
           `((defppu ,xu ((31 6) "rt:5 ra:5 rb:5" (,(+ xop 32) 10) ".") (:asm ,(ppu-mnemonic xu) rt ra rb) ,@feat
               (:doc ,(concatenate 'string doc " with Update Indexed"))
               (let ((ea (ea-xu ra rb))) (ppu-commit (set-reg gpr rt ,val)) (ppu-commit (set-reg gpr ra ea)))))))))

(defmacro def-int-stores ((d du x xu) dop xop width doc)
  `(progn
     (defppu ,d ((,dop 6) "rs:5 ra:5 d:16") (:asm ,(ppu-mnemonic d) rs d ra) (:doc ,doc)
       (:atomic :op :store :width ,width :order :relaxed :ref "[PPCISA] Book II 1.6")
       (set-mem ,width (ea-d ra d) (reg gpr rs)))
     (defppu ,du ((,(1+ dop) 6) "rs:5 ra:5 d:16") (:asm ,(ppu-mnemonic du) rs d ra)
       (:doc ,(concatenate 'string doc " with Update"))
       (let ((ea (ea-du ra d))) (set-mem ,width ea (reg gpr rs)) (ppu-commit (set-reg gpr ra ea))))
     (defppu ,x ((31 6) "rs:5 ra:5 rb:5" (,xop 10) ".") (:asm ,(ppu-mnemonic x) rs ra rb)
       (:doc ,(concatenate 'string doc " Indexed"))
       (set-mem ,width (ea-x ra rb) (reg gpr rs)))
     (defppu ,xu ((31 6) "rs:5 ra:5 rb:5" (,(+ xop 32) 10) ".") (:asm ,(ppu-mnemonic xu) rs ra rb)
       (:doc ,(concatenate 'string doc " with Update Indexed"))
       (let ((ea (ea-xu ra rb))) (set-mem ,width ea (reg gpr rs)) (ppu-commit (set-reg gpr ra ea))))))

(def-int-loads (lbz lbzu lbzx lbzux) 34 87 8 nil "Load Byte and Zero")
(def-int-loads (lhz lhzu lhzx lhzux) 40 279 16 nil "Load Halfword and Zero")
(def-int-loads (lha lhau lhax lhaux) 42 343 16 t "Load Halfword Algebraic")
(def-int-loads (lwz lwzu lwzx lwzux) 32 23 32 nil "Load Word and Zero")
(def-int-loads (nil nil lwax lwaux) 0 341 32 t "Load Word Algebraic" (:ppc64))
(def-int-loads (nil nil ldx ldux) 0 21 64 nil "Load Doubleword" (:ppc64))
(def-int-stores (stb stbu stbx stbux) 38 215 8 "Store Byte")
(def-int-stores (sth sthu sthx sthux) 44 407 16 "Store Halfword")
(def-int-stores (stw stwu stwx stwux) 36 151 32 "Store Word")

;;; DS forms

(defppu ld ((58 6) "rt:5 ra:5 ds:14" (0 2)) (:asm "ld" rt (ds ds) ra) (:feature :ppc64) (:doc "Load Doubleword")
  (:atomic :op :load :width 64 :order :relaxed :ref "[PPCISA] Book II 1.6")
  (ppu-commit (set-reg gpr rt (mem 64 (ea-ds ra ds)))))
(defppu ldu ((58 6) "rt:5 ra:5 ds:14" (1 2)) (:asm "ldu" rt (ds ds) ra) (:feature :ppc64)
  (:doc "Load Doubleword with Update")
  (let ((ea (ea-dsu ra ds))) (ppu-commit (set-reg gpr rt (mem 64 ea))) (ppu-commit (set-reg gpr ra ea))))
(defppu lwa ((58 6) "rt:5 ra:5 ds:14" (2 2)) (:asm "lwa" rt (ds ds) ra) (:feature :ppc64) (:doc "Load Word Algebraic")
  (ppu-commit (set-reg gpr rt (wrap 64 (sext 32 (mem 32 (ea-ds ra ds)))))))
(defppu std ((62 6) "rs:5 ra:5 ds:14" (0 2)) (:asm "std" rs (ds ds) ra) (:feature :ppc64) (:doc "Store Doubleword")
  (:atomic :op :store :width 64 :order :relaxed :ref "[PPCISA] Book II 1.6")
  (set-mem 64 (ea-ds ra ds) (reg gpr rs)))
(defppu stdu ((62 6) "rs:5 ra:5 ds:14" (1 2)) (:asm "stdu" rs (ds ds) ra) (:feature :ppc64)
  (:doc "Store Doubleword with Update")
  (let ((ea (ea-dsu ra ds))) (set-mem 64 ea (reg gpr rs)) (ppu-commit (set-reg gpr ra ea))))
(defppu stdx ((31 6) "rs:5 ra:5 rb:5" (149 10) ".") (:asm "stdx" rs ra rb) (:feature :ppc64) (:doc "Store Doubleword Indexed")
  (set-mem 64 (ea-x ra rb) (reg gpr rs)))
(defppu stdux ((31 6) "rs:5 ra:5 rb:5" (181 10) ".") (:asm "stdux" rs ra rb) (:feature :ppc64)
  (:doc "Store Doubleword with Update Indexed")
  (let ((ea (ea-xu ra rb))) (set-mem 64 ea (reg gpr rs)) (ppu-commit (set-reg gpr ra ea))))

;;; byte-reversed

(defppu lhbrx ((31 6) "rt:5 ra:5 rb:5" (790 10) ".") (:asm "lhbrx" rt ra rb)
  (:doc "Load Halfword Byte-Reverse Indexed")
  (ppu-commit (set-reg gpr rt (bswap 16 (mem 16 (ea-x ra rb))))))
(defppu lwbrx ((31 6) "rt:5 ra:5 rb:5" (534 10) ".") (:asm "lwbrx" rt ra rb)
  (:doc "Load Word Byte-Reverse Indexed")
  (ppu-commit (set-reg gpr rt (bswap 32 (mem 32 (ea-x ra rb))))))
(defppu ldbrx ((31 6) "rt:5 ra:5 rb:5" (532 10) ".") (:asm "ldbrx" rt ra rb) (:feature :ppc64)
  (:doc "Load Doubleword Byte-Reverse Indexed")
  (ppu-commit (set-reg gpr rt (bswap 64 (mem 64 (ea-x ra rb))))))
(defppu sthbrx ((31 6) "rs:5 ra:5 rb:5" (918 10) ".") (:asm "sthbrx" rs ra rb)
  (:doc "Store Halfword Byte-Reverse Indexed")
  (set-mem 16 (ea-x ra rb) (bswap 16 (wrap 16 (reg gpr rs)))))
(defppu stwbrx ((31 6) "rs:5 ra:5 rb:5" (662 10) ".") (:asm "stwbrx" rs ra rb)
  (:doc "Store Word Byte-Reverse Indexed")
  (set-mem 32 (ea-x ra rb) (bswap 32 (wrap 32 (reg gpr rs)))))
(defppu stdbrx ((31 6) "rs:5 ra:5 rb:5" (660 10) ".") (:asm "stdbrx" rs ra rb) (:feature :ppc64)
  (:doc "Store Doubleword Byte-Reverse Indexed")
  (set-mem 64 (ea-x ra rb) (bswap 64 (reg gpr rs))))

;;; multiple and string

(defppu lmw ((46 6) "rt:5 ra:5 d:16") (:asm "lmw" rt d ra) (:doc "Load Multiple Word")
  (let ((ea (ea-d ra d)) (r rt))
    (loop
      (ppu-commit (set-reg gpr r (mem 32 ea)))           ; after a fault no register changes
      (when (= r 31) (return))
      (setq r (+ r 1) ea (xwrap (+ ea 4))))))

(defppu stmw ((47 6) "rs:5 ra:5 d:16") (:asm "stmw" rs d ra) (:doc "Store Multiple Word")
  (let ((ea (ea-d ra d)) (r rs))
    (loop
      (set-mem 32 ea (reg gpr r))
      (when (= r 31) (return))
      (setq r (+ r 1) ea (xwrap (+ ea 4))))))

;; n bytes from ea into rt, rt+1, ... (wrapping after r31), four per
;; register, filling bits 32..63 from the most significant end; bits 0..31
;; and the unfilled bytes of the last register become 0
(defmacro load-string (rt ea n)
  `(let ((r (wrap 5 (- ,rt 1))) (a ,ea) (k 0))
     (dotimes (i ,n)
       (when (= k 0) (setq r (wrap 5 (+ r 1))) (ppu-commit (set-reg gpr r 0)))
       (ppu-commit (set-reg gpr r (logior (reg gpr r) (ash (mem 8 a) (- 24 (* 8 k))))))
       (setq a (xwrap (+ a 1)) k (wrap 2 (+ k 1))))))

(defmacro store-string (rs ea n)
  `(let ((r (wrap 5 (- ,rs 1))) (a ,ea) (k 0))
     (dotimes (i ,n)
       (when (= k 0) (setq r (wrap 5 (+ r 1))))
       (set-mem 8 a (bit-field (reg gpr r) (- 24 (* 8 k)) 8))
       (setq a (xwrap (+ a 1)) k (wrap 2 (+ k 1))))))

(defppu lswi ((31 6) "rt:5 ra:5 nb:5" (597 10) ".") (:asm "lswi" rt ra nb)
  (:doc "Load String Word Immediate")
  (load-string rt (reg0 gpr ra) (if (= nb 0) 32 nb)))
(defppu lswx ((31 6) "rt:5 ra:5 rb:5" (533 10) ".") (:asm "lswx" rt ra rb)
  (:doc "Load String Word Indexed")
  (load-string rt (ea-x ra rb) (xer-count)))
(defppu stswi ((31 6) "rs:5 ra:5 nb:5" (725 10) ".") (:asm "stswi" rs ra nb)
  (:doc "Store String Word Immediate")
  (store-string rs (reg0 gpr ra) (if (= nb 0) 32 nb)))
(defppu stswx ((31 6) "rs:5 ra:5 rb:5" (661 10) ".") (:asm "stswx" rs ra rb)
  (:doc "Store String Word Indexed")
  (store-string rs (ea-x ra rb) (xer-count)))

;;; reservations

;; The machine can track a reservation across stores to any word in the
;; same reservation granule (e.g. an SPU putllc or another PPU's stwcx.
;; writing a different word in the 128-byte cache line [PPCISA]).
;; Load-and-reserve and store-conditional call these hooks under the line lock.
(declaim (notinline ppc-reserve ppc-reserved-p))
(defun ppc-reserve (cpu line)
  (declare (type ppu cpu) (type (unsigned-byte 64) line) (ignorable cpu line))
  nil)
(defun ppc-reserved-p (cpu)
  (declare (type ppu cpu) (ignorable cpu))
  t)

(defmacro reserve-load (n ea &environment env)
  (let ((a (gensym "EA")) (v (gensym "V"))
        (mask (lognot (1- (static-value '(model-value :reservation) env)))))
    (if (build-has :ppc-cas)
        (if (ppu-model-has :oea64)
            `(let* ((,a ,ea) (,v (mem ,n ,a)))
               (when (= (ppu-exc cpu) 0)
                 (setf (ppu-reserve-addr cpu) ,a (ppu-reserve-data cpu) ,v (ppu-reserve-valid cpu) 1)
                 (ppc-reserve cpu (logand ,a (wrap 64 ,mask))))
               ,v)
            `(let ((,a ,ea))
               (line-locked ,a
                 (let ((,v (mem ,n ,a)))
                   (setf (ppu-reserve-addr cpu) ,a (ppu-reserve-data cpu) ,v (ppu-reserve-valid cpu) 1)
                   (ppc-reserve cpu (logand ,a (wrap 64 ,mask)))
                   ,v))))
        `(let* ((,a ,ea) (,v (mem ,n ,a)))
           ,(if (ppu-model-has :oea64)
                `(when (= (ppu-exc cpu) 0)
                   (setf (ppu-reserve-addr cpu) ,a (ppu-reserve-data cpu) ,v (ppu-reserve-valid cpu) 1)
                   (ppc-reserve cpu (logand ,a (wrap 64 ,mask))))
                `(progn
                   (setf (ppu-reserve-addr cpu) ,a (ppu-reserve-data cpu) ,v (ppu-reserve-valid cpu) 1)
                   (ppc-reserve cpu (logand ,a (wrap 64 ,mask)))))
           ,v))))

;; the store conditional of n bits: store if the reservation holds, CR0 <-
;; 0 0 success SO, and the reservation is gone either way. The reservation
;; holds while the monitor was not cleared by a conflicting reservation
;; store in the granule and memory keeps the value lwarx/ldarx read; with
;; the ppc-cas switch (XSPE_THREADS_HOST: guest threads on host threads,
;; src/core/sched) that check and the store run inside the stripe of its
;; 128-byte line (core's line-locked), atomic with the SPU's putllc of the
;; line (src/isa/spu/mfc.lisp, the spu-cas switch). A store that succeeded
;; calls core::line-committed inside the stripe and line-stored once let go.
(defmacro store-conditional (n ea value &environment env)
  (let ((a (gensym "EA")) (ok (gensym "OK")) (r (gensym "R"))
        (shift (- (integer-length (1- (static-value '(model-value :reservation) env))))))
    (if (build-has :ppc-cas)
        (if (ppu-model-has :oea64)
            (let ((cas-fn (if (= n 32) 'ppc-bus-cas32 'ppc-bus-cas64)))
              `(let* ((,a ,ea)
                      (,ok (and (= (ppu-reserve-valid cpu) 1)
                                (= (ash ,a ,shift) (ash (ppu-reserve-addr cpu) ,shift))
                                (ppc-reserved-p cpu)
                                (= (,cas-fn ,a (wrap ,n (ppu-reserve-data cpu)) (wrap ,n ,value)) 1)
                                (= (ppu-exc cpu) 0))))
                 (when (= (ppu-exc cpu) 0)
                   (when ,ok (core::line-committed ,a))
                   (setf (ppu-reserve-valid cpu) 0)
                   (set-cr-field 0 (logior (ash (b2i ,ok) 1) (xer-so))))))
            `(let* ((,a ,ea)
                    (,ok (and (= (ppu-reserve-valid cpu) 1)
                              (= (ash ,a ,shift) (ash (ppu-reserve-addr cpu) ,shift))
                              (= (line-locked ,a
                                   (let ((,r (if (and (ppc-reserved-p cpu)
                                                      (= (cas-mem ,n ,a (wrap ,n (ppu-reserve-data cpu)) ,value) 1))
                                                 1
                                                 0)))
                                     (when (= ,r 1) (core::line-committed ,a))
                                     ,r))
                                 1))))
               (setf (ppu-reserve-valid cpu) 0)
               (when ,ok (line-stored ,a))
               (set-cr-field 0 (logior (ash (b2i ,ok) 1) (xer-so)))))
        (if (ppu-model-has :oea64)
            `(let* ((,a ,ea)
                    (,ok (and (= (ppu-reserve-valid cpu) 1)
                              (= (ash ,a ,shift) (ash (ppu-reserve-addr cpu) ,shift))
                              (ppc-reserved-p cpu)
                              (= (mem ,n ,a) (wrap ,n (ppu-reserve-data cpu)))
                              (= (ppu-exc cpu) 0))))
               (when (= (ppu-exc cpu) 0)
                 (when ,ok
                   (set-mem ,n ,a ,value)
                   (when (= (ppu-exc cpu) 0) (core::line-committed ,a)))
                 (when (= (ppu-exc cpu) 0)
                   (setf (ppu-reserve-valid cpu) 0)
                   (set-cr-field 0 (logior (ash (b2i ,ok) 1) (xer-so))))))
            `(let* ((,a ,ea)
                    (,ok (and (= (ppu-reserve-valid cpu) 1)
                              (= (ash ,a ,shift) (ash (ppu-reserve-addr cpu) ,shift))
                              (ppc-reserved-p cpu)
                              (= (mem ,n ,a) (wrap ,n (ppu-reserve-data cpu))))))
               (when ,ok
                 (set-mem ,n ,a ,value)
                 (core::line-committed ,a))
               (setf (ppu-reserve-valid cpu) 0)
               (set-cr-field 0 (logior (ash (b2i ,ok) 1) (xer-so))))))))

(defppu lwarx ((31 6) "rt:5 ra:5 rb:5" (20 10) ".") (:asm "lwarx" rt ra rb)
  (:doc "Load Word And Reserve Indexed")
  (:atomic :op :ll :width 32 :order :relaxed :ref "[PPCISA] Book II 1.8.2")
  (ppu-commit (set-reg gpr rt (reserve-load 32 (ea-x ra rb)))))
(defppu ldarx ((31 6) "rt:5 ra:5 rb:5" (84 10) ".") (:asm "ldarx" rt ra rb) (:feature :ppc64)
  (:doc "Load Doubleword And Reserve Indexed")
  (:atomic :op :ll :width 64 :order :relaxed :ref "[PPCISA] Book II 1.8.2")
  (ppu-commit (set-reg gpr rt (reserve-load 64 (ea-x ra rb)))))
(defppu stwcx. ((31 6) "rs:5 ra:5 rb:5" (150 10) "1") (:asm "stwcx." rs ra rb)
  (:doc "Store Word Conditional Indexed")
  (:atomic :op :sc :width 32 :order :relaxed :ref "[PPCISA] Book II 1.8.2")
  (store-conditional 32 (ea-x ra rb) (reg gpr rs)))
(defppu stdcx. ((31 6) "rs:5 ra:5 rb:5" (214 10) "1") (:asm "stdcx." rs ra rb) (:feature :ppc64)
  (:doc "Store Doubleword Conditional Indexed")
  (:atomic :op :sc :width 64 :order :relaxed :ref "[PPCISA] Book II 1.8.2")
  (store-conditional 64 (ea-x ra rb) (reg gpr rs)))

;; zeroes the cache line (the model's: the Cell's 128 bytes) holding the EA
(defmacro cache-line-mask (&environment env) (lognot (1- (static-value '(model-value :cache-line) env))))
(defmacro cache-line-words (&environment env) (floor (static-value '(model-value :cache-line) env) 8))
(defppu dcbz ((31 6) "..... ra:5 rb:5" (1014 10) ".") (:asm "dcbz" ra rb)
  (:doc "Data Cache Block set to Zero")
  (let ((base (logand (ea-x ra rb) (wrap 64 (cache-line-mask)))))
    (dotimes (i (cache-line-words))
      (feature-case (:oea64 (when (= (ppu-exc cpu) 0) (set-mem 64 (+ base (* 8 i)) 0)))
                    (t (set-mem 64 (+ base (* 8 i)) 0))))))

;;; floating point: lfs/stfs convert between single and double formats;
;;; lfd/stfd move bits

;; lfs: the double with the value of the single bits s ([PPCISA] 4.6.2,
;; p. 103), written by fields as the manual writes it: a normalized single's
;; exponent rebased; a denormalized one normalized, its exponent counting
;; the shift; a zero, an infinity and a NaN with the exponent's bits copied
;; (a NaN keeps its payload and stays signalling or quiet). Every case is
;; exact, so no float primitive is in it, and it is a macro: instruction
;; selection reads the value an lfs writes as an expression of integers
;; (ppu_fpu checks it against the IEEE conversion on every exponent).
(defmacro single->double (s)
  (let ((v (gensym "S")))
    `(let* ((,v ,s)
            (sign (ash (bit-at ,v 31) 63)) (e (bit-field ,v 23 8)) (f (bit-field ,v 0 23)))
       (cond ((and (> e 0) (< e 255)) (logior sign (ash (+ e 896) 52) (ash f 29)))
             ;; f * 2^-149, f's leading one at bit 63 - z: 1.x * 2^(-86 - z)
             ((and (= e 0) (/= f 0))
              (let ((z (clz 64 f)))
                (logior sign (ash (- 937 z) 52) (wrap 52 (ash f (- z 11))))))
             (t (logior sign (ash (if (= e 0) 0 2047) 52) (ash f 29)))))))

;; stfs: the single bits stored for the double d ([PPCISA] 4.6.3, p. 106):
;; bit selection for values in single range, zeros, infinities and NaNs;
;; denormalization below. No rounding. For exponents under 874 the result
;; is undefined; the denormalization gives 0 there. A macro, as lfs's.
(defmacro double->single-store (d)
  (let ((v (gensym "D")))
    `(let* ((,v ,d) (e (bit-field ,v 52 11)))
       (if (or (> e 896) (fzero-p :f64 ,v))
           (logior (ash (bit-field ,v 62 2) 30) (bit-field ,v 29 30))
           (let ((shift (- 897 e)))                         ; >= 1
             (logior (ash (fsign :f64 ,v) 31)
                     (if (> shift 24) 0
                         (bit-field (ash (logior (ash 1 52) (bit-field ,v 0 52)) (- shift)) 29 23))))))))

(defmacro def-fp-ldst ((d du x xu) dop xop doc load-p width)
  (flet ((body (ea-form update)
           `(let ((ea ,ea-form))
              ,(if load-p
                   (if (= width 32)
                       (if (ppu-model-has :paired-singles)
                           ;; both halves, as the Gekko loads a single ([DOLPHIN] lfs: Fill)
                           `(let ((v (single->double (mem 32 ea))))
                              (set-reg fpr frt v)
                              (setf (aref (ppu-ps1 cpu) frt) v))
                           `(ppu-commit (set-reg fpr frt (single->double (mem 32 ea)))))
                       `(ppu-commit (set-reg fpr frt (mem 64 ea))))
                   (if (= width 32)
                       `(set-mem 32 ea (double->single-store (reg fpr frt)))
                       `(set-mem 64 ea (reg fpr frt))))
              ,@(when update `((ppu-commit (set-reg gpr ra ea)))))))
    `(progn
       (deffp ,d ((,dop 6) "frt:5 ra:5 d:16") (:asm ,(ppu-mnemonic d) frt d ra) (:doc ,doc)
         ,(body '(ea-d ra d) nil))
       (deffp ,du ((,(1+ dop) 6) "frt:5 ra:5 d:16") (:asm ,(ppu-mnemonic du) frt d ra)
         (:doc ,(concatenate 'string doc " with Update"))
         ,(body '(ea-du ra d) t))
       (deffp ,x ((31 6) "frt:5 ra:5 rb:5" (,xop 10) ".") (:asm ,(ppu-mnemonic x) frt ra rb)
         (:doc ,(concatenate 'string doc " Indexed"))
         ,(body '(ea-x ra rb) nil))
       (deffp ,xu ((31 6) "frt:5 ra:5 rb:5" (,(+ xop 32) 10) ".") (:asm ,(ppu-mnemonic xu) frt ra rb)
         (:doc ,(concatenate 'string doc " with Update Indexed"))
         ,(body '(ea-xu ra rb) t)))))

(def-fp-ldst (lfs lfsu lfsx lfsux) 48 535 "Load Floating-Point Single" t 32)
(def-fp-ldst (lfd lfdu lfdx lfdux) 50 599 "Load Floating-Point Double" t 64)
(def-fp-ldst (stfs stfsu stfsx stfsux) 52 663 "Store Floating-Point Single" nil 32)
(def-fp-ldst (stfd stfdu stfdx stfdux) 54 727 "Store Floating-Point Double" nil 64)

(deffp stfiwx ((31 6) "frs:5 ra:5 rb:5" (983 10) ".") (:asm "stfiwx" frs ra rb)
  (:doc "Store Floating-Point as Integer Word Indexed")
  (set-mem 32 (ea-x ra rb) (reg fpr frs)))
