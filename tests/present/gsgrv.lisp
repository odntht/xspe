;;;; gsgrv.lisp - the PS2 GS shaders (src/isel/guest-gs.lisp) built as grv graphs through sxgrv.lisp and run on grvrun against the CPU GS reference (no GPU hardware needed).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Builds all nine GS shaders (transfer, CLUT load, picture, copy, sprite, triangle, line, batch walker,
;;;; paged walker) from the shared sink-neutral bodies in src/isel/guest-gs.lisp through src/present/sxgrv.lisp,
;;;; runs each on src/isel/grvrun.lisp (8 lanes, 64-bit i64/f64, compute bindings 0..3 and atomics), and checks
;;;; bit-exact agreement (0 words apart) with the CPU GS reference (src/isa/gs).

(defpackage :present-gsgrv-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsgrv-test)

;;; ---- 4 compute bindings for grvrun (0 local memory + CLUT + snap, 1 params, 2 picture, 3 upload) --------

(defconstant +mem-words+ 4194304)  ; 1024 x 4096 words: rows 0..1023 GS mem, 1024..2047 CLUT, 2048..3071 snap
(defconstant +param-words+ 256)
(defconstant +out-words+ 4096)
(defconstant +up-words+ 65536)

(declaim (type (simple-array u32 (4194304)) *g-mem*)
         (type (simple-array u32 (256)) *g-params*)
         (type (simple-array u32 (4096)) *g-out*)
         (type (simple-array u32 (65536)) *g-up*)
         (type (simple-array u32 (8192)) *g-frame*)
         (type (simple-array u32 (4096)) *g-banks*)
         (type gsm *ref*)
         (type u32 *seed*))
(defvar *g-mem* (make-array 4194304 :element-type 'u32 :initial-element 0))
(defvar *g-params* (make-array 256 :element-type 'u32 :initial-element 0))
(defvar *g-out* (make-array 4096 :element-type 'u32 :initial-element 0))
(defvar *g-up* (make-array 65536 :element-type 'u32 :initial-element 0))
(defvar *g-frame* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *g-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(defvar *ref* (make-gsm))
(defparameter *seed* #x13579BDF)

(defun rnd (n)
  (declare (type u32 n))
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun rnd32 () (logior (ash (rnd 65536) 16) (rnd 65536)))

(defun isel::grvrun-load (binding addr)
  (declare (type u32 binding addr))
  (let ((w (ash addr -2)))
    (declare (type u32 w))
    (case binding
      (0 (if (< w +mem-words+) (aref *g-mem* w) 0))
      (1 (if (< w +param-words+) (aref *g-params* w) 0))
      (2 (if (< w +out-words+) (aref *g-out* w) 0))
      (3 (if (< w +up-words+) (aref *g-up* w) 0))
      (t 0))))

(defun isel::grvrun-store (binding addr val)
  (declare (type u32 binding addr val))
  (let ((w (ash addr -2)))
    (declare (type u32 w))
    (case binding
      (0 (when (< w +mem-words+) (setf (aref *g-mem* w) val)))
      (1 (when (< w +param-words+) (setf (aref *g-params* w) val)))
      (2 (when (< w +out-words+) (setf (aref *g-out* w) val)))
      (3 (when (< w +up-words+) (setf (aref *g-up* w) val)))))
  nil)

(defun isel::grvrun-atomic (op binding addr val)
  (declare (type u32 op binding addr val))
  (let* ((w (ash addr -2))
         (old (if (and (= binding 0) (< w +mem-words+)) (aref *g-mem* w) 0))
         (nv (cond ((= op 0) (wrap 32 (+ old val)))
                   ((= op 1) (logand old val))
                   (t (logior old val)))))
    (declare (type u32 w old nv))
    (when (and (= binding 0) (< w +mem-words+)) (setf (aref *g-mem* w) nv))
    old))

(defun gp! (idx val)
  (declare (type u32 idx val))
  (setf (aref *g-params* idx) val)
  nil)

(defmacro p! (name val) `(gp! (sx-param-index ,name) (wrap 32 ,val)))

(defun clear-params ()
  (dotimes (i +param-words+) (setf (aref *g-params* i) 0))
  nil)

(defun dispatch-grv (w h)
  "dispatch the built grv graph over W x H invocations in 8-lane waves (*GRV-GROUP-LOG2* = 3)"
  (declare (type u32 w h))
  (p! :w w)
  (p! :h h)
  ;; param(0) = byte offset 0 into binding 1; param(1..7) mirror words 0..6 (sxgrv.lisp)
  (setf (aref *g-frame* isel::+gf-ctl+) 255
        (aref *g-frame* isel::+gf-param+) 0)
  (dotimes (k 7) (setf (aref *g-frame* (+ isel::+gf-param+ 1 k)) (aref *g-params* k)))
  (isel::grvrun-prepare)
  (let ((gx-n (floor (+ w 7) 8)) (why 0))
    (declare (type u32 gx-n why))
    (dotimes (gy h)
      (dotimes (gx gx-n)
        (let ((r (isel::grvrun-wave *g-frame* *g-banks* gx gy 0 0)))
          (declare (type u32 r))
          (when (/= r 0) (setq why r)))))
    why))

(defun sync-ref-to-dev (pages)
  "copy the first PAGES pages of *REF*'s memory into *G-MEM*"
  (declare (type u32 pages))
  (let ((m (gsm-mem *ref*)))
    (dotimes (i (* pages 2048)) (setf (aref *g-mem* i) (aref m i))))
  nil)

(defun diff-pages (first n)
  "words differing between *G-MEM* and *REF*'s memory across pages FIRST .. FIRST + N - 1"
  (declare (type u32 first n))
  (let ((m (gsm-mem *ref*)) (bad 0) (w0 (* first 2048)))
    (declare (type u32 bad w0))
    (dotimes (i (* n 2048))
      (unless (= (aref *g-mem* (+ w0 i)) (aref m (+ w0 i)))
        (setq bad (+ bad 1))))
    bad))

(defun say-stat (name live full)
  (declare (type string name) (type u32 live full))
  (host-write-string "shader ") (host-write-string name)
  (host-write-string ": full ") (host-write-udec full)
  (host-write-string ", live ") (host-write-udec live)
  (host-newline))

(defun say-check (name why apart)
  (declare (type string name) (type u32 why apart))
  (host-write-string "check ") (host-write-string name)
  (host-write-string ": why ") (host-write-udec why)
  (host-write-string ", words apart ") (host-write-udec apart)
  (host-newline))

;;; ---- 1. Build check: all 9 GS shaders build cleanly through sxgrv (no overflow) -------------------------

(defun test-build-all ()
  (setq isel::*grv-group-log2* 3)
  (flet ((one (name fn)
           (funcall fn)
           (say-stat name (isel::grv-dead) isel::*grv-full*)))
    (one "xfer" #'gsvk-xfer-shader)
    (one "clut" #'gsvk-clut-shader)
    (one "picture" #'gsvk-picture-shader)
    (one "copy" #'gsvk-copy-shader)
    (one "sprite" #'gs-sprite-shader)
    (one "triangle" #'gs-triangle-shader)
    (one "line" #'gs-line-shader)
    (one "batch" #'gsvk-batch-shader)
    (one "paged" #'gs-paged-shader))
  nil)

;;; ---- 2. Transfer shader across 9 GS formats (including 24-bit cross-word & sub-word atomics) ------------

(defun run-xfer-case (psm page bw dx dy w h)
  (declare (type u32 psm page bw dx dy w h))
  (let* ((bp (* 32 page))
         (bits (gs-psm-bits psm))
         (npix (* w h))
         (nwords64 (floor (+ (* npix bits) 63) 64))
         (nwords32 (* 2 nwords64))
         (rows (floor (+ npix (- +gx-row+ 1)) +gx-row+)))
    (declare (type u32 bp bits npix nwords64 nwords32 rows))
    ;; CPU reference
    (gs-write *ref* #x50 (logior (ash bp 32) (ash bw 48) (ash psm 56)))
    (gs-write *ref* #x51 (logior (ash dx 32) (ash dy 48)))
    (gs-write *ref* #x52 (logior w (ash h 32)))
    (gs-write *ref* #x53 0)
    ;; upload words in *G-UP* starting at 0, then 2 pad words, then 16-word rec, then row table
    (dotimes (i nwords64)
      (let ((lo (rnd32)) (hi (rnd32)))
        (declare (type u32 lo hi))
        (setf (aref *g-up* (* 2 i)) lo (aref *g-up* (+ (* 2 i) 1)) hi)
        (gs-hwreg *ref* (logior (ash hi 32) lo))))
    (setf (aref *g-up* nwords32) 0 (aref *g-up* (+ nwords32 1)) 0)
    (let* ((recs (+ nwords32 2)) (rowtab (+ recs +gx-rec-words+)))
      (declare (type u32 recs rowtab))
      (setf (aref *g-up* recs) (gs-psm-kind psm)
            (aref *g-up* (+ recs 1)) (gs-psm-z psm)
            (aref *g-up* (+ recs 2)) (gs-psm-s psm)
            (aref *g-up* (+ recs 3)) (gs-psm-shift psm)
            (aref *g-up* (+ recs 4)) (gs-psm-mask psm)
            (aref *g-up* (+ recs 5)) bits
            (aref *g-up* (+ recs 6)) bp
            (aref *g-up* (+ recs 7)) bw
            (aref *g-up* (+ recs 8)) dx
            (aref *g-up* (+ recs 9)) dy
            (aref *g-up* (+ recs 10)) w
            (aref *g-up* (+ recs 11)) 0
            (aref *g-up* (+ recs 12)) 0
            (aref *g-up* (+ recs 13)) 0
            (aref *g-up* (+ recs +gx-n+)) npix
            (aref *g-up* (+ recs +gx-row0+)) 0)
      (dotimes (r rows) (setf (aref *g-up* (+ rowtab r)) 0))
      (clear-params)
      (p! :gx-words 0) (p! :gx-recs recs) (p! :gx-rows rowtab)
      (dispatch-grv +gx-row+ rows))))

(defun test-xfer ()
  (gs-reset *ref*)
  ;; seed pages 0..15 with deterministic random data so sub-word AND/OR atomics preserve untouched bits
  (let ((m (gsm-mem *ref*)))
    (dotimes (i (* 16 2048)) (setf (aref m i) (rnd32))))
  (sync-ref-to-dev 16)
  (gsvk-xfer-shader)
  (let ((why 0))
    (declare (type u32 why))
    ;; PSMCT32, PSMCT24, PSMCT16, PSMCT16S, PSMT8, PSMT4, PSMT8H, PSMT4HL, PSMT4HH
    (setq why (logior why (run-xfer-case #x00 0 1 3 5 11 7)))
    (setq why (logior why (run-xfer-case #x01 1 1 2 3 9 6)))
    (setq why (logior why (run-xfer-case #x02 2 1 5 4 13 9)))
    (setq why (logior why (run-xfer-case #x0A 3 1 1 7 15 8)))
    (setq why (logior why (run-xfer-case #x13 4 2 7 3 17 9)))
    (setq why (logior why (run-xfer-case #x14 5 2 3 5 23 11)))
    (setq why (logior why (run-xfer-case #x1B 6 1 4 2 10 6)))
    (setq why (logior why (run-xfer-case #x24 7 1 2 6 12 7)))
    (setq why (logior why (run-xfer-case #x2C 8 1 6 1 10 8)))
    (say-check "xfer (9 formats)" why (diff-pages 0 16)))
  nil)

;;; ---- 3. CLUT load shader (CSM1 256-entry, CSM1 16-entry with CSA, CSM2) ----------------------------------

(defun test-clut ()
  ;; Use *REF* memory already seeded; load CLUT from page 0 (PSMCT32) and page 2 (PSMCT16)
  (gsvk-clut-shader)
  (let ((why 0) (apart 0))
    (declare (type u32 why apart))
    ;; Case A: CSM1 256-entry PSMCT32 from page 0 (bp=0, bw=1) into row 1024
    (gs-write *ref* #x06 (logior 0 (ash 1 14) (ash #x13 20) (ash 6 26) (ash 6 30) (ash 0 37) (ash 0 51) (ash 1 61)))
    (clear-params)
    (p! :gc-csm 0) (p! :gc-kind (gs-psm-kind #x00)) (p! :gc-s 0) (p! :gc-mask (gs-psm-mask #x00))
    (p! :gc-bp 0) (p! :gc-bw 1) (p! :gc-x 0) (p! :gc-y 0) (p! :gc-four 0) (p! :gc-base 0)
    (p! :gc-row 1024) (p! :gc-prev 1024)
    (setq why (logior why (dispatch-grv 256 1)))
    (dotimes (i 256)
      (unless (= (aref *g-mem* (+ (* 1024 1024) i)) (aref (gsm-clut *ref*) i))
        (setq apart (+ apart 1))))
    ;; Case B: CSM1 16-entry PSMCT16 from page 2 (bp=64, bw=1), CSA=3 (base 48), into row 1025 preserving row 1024
    (gs-write *ref* #x06 (logior 0 (ash 1 14) (ash #x14 20) (ash 6 26) (ash 6 30) (ash 64 37) (ash 2 51) (ash 3 56) (ash 1 61)))
    (clear-params)
    (p! :gc-csm 0) (p! :gc-kind (gs-psm-kind #x02)) (p! :gc-s 0) (p! :gc-mask (gs-psm-mask #x02))
    (p! :gc-bp 64) (p! :gc-bw 1) (p! :gc-x 0) (p! :gc-y 0) (p! :gc-four 1) (p! :gc-base 48)
    (p! :gc-row 1025) (p! :gc-prev 1024)
    (setq why (logior why (dispatch-grv 256 1)))
    (dotimes (i 256)
      (unless (= (aref *g-mem* (+ (* 1025 1024) i)) (aref (gsm-clut *ref*) i))
        (setq apart (+ apart 1))))
    (say-check "clut (CSM1 256 + 16)" why apart))
  nil)

;;; ---- 4. Picture shader (circuit 1, circuit 2, merged PMODE) ---------------------------------------------

(defun set-circuit-params (dispfb n)
  (declare (type u64 dispfb) (type u8 n))
  (let* ((psm (gsf dispfb 15 5))
         (kind (gs-psm-kind psm)) (z (gs-psm-z psm)) (s (gs-psm-s psm))
         (shift (gs-psm-shift psm)) (mask (gs-psm-mask psm))
         (c (case psm ((#x02 #x0A #x32 #x3A) 1) ((#x01 #x31) 2) (t 0))))
    (if (= n 1)
        (progn (p! :gp-bp1 (* 32 (gsf dispfb 0 9))) (p! :gp-bw1 (gsf dispfb 9 6))
               (p! :gp-kind1 kind) (p! :gp-z1 z) (p! :gp-s1 s) (p! :gp-shift1 shift)
               (p! :gp-mask1 mask) (p! :gp-c1 c)
               (p! :gp-x1 (gsf dispfb 32 11)) (p! :gp-y1 (gsf dispfb 43 11)))
        (progn (p! :gp-bp2 (* 32 (gsf dispfb 0 9))) (p! :gp-bw2 (gsf dispfb 9 6))
               (p! :gp-kind2 kind) (p! :gp-z2 z) (p! :gp-s2 s) (p! :gp-shift2 shift)
               (p! :gp-mask2 mask) (p! :gp-c2 c)
               (p! :gp-x2 (gsf dispfb 32 11)) (p! :gp-y2 (gsf dispfb 43 11)))))
  nil)

(defun test-picture ()
  (gsvk-picture-shader)
  ;; PMODE: EN1=1, EN2=1, MMOD=0 (circuit 1 alpha), ALP=#x60
  (let ((pmode (logior 1 2 (ash #x60 8)))
        (fb1 (logior 0 (ash 1 9) (ash #x00 15) (ash 2 32) (ash 1 43)))
        (fb2 (logior 2 (ash 1 9) (ash #x02 15) (ash 1 32) (ash 2 43)))
        (w 16) (h 8) (apart 0))
    (declare (type u64 pmode fb1 fb2) (type u32 w h apart))
    (setf (aref (gsm-priv *ref*) 0) pmode
          (aref (gsm-priv *ref*) 7) fb1
          (aref (gsm-priv *ref*) 9) fb2)
    (clear-params)
    (p! :gp-en1 1) (p! :gp-en2 1) (p! :gp-mmod 0) (p! :gp-alpha #x60)
    (set-circuit-params fb1 1)
    (set-circuit-params fb2 2)
    (let ((why (dispatch-grv w h)))
      (declare (type u32 why))
      (dotimes (y h)
        (dotimes (x w)
          (let ((refpx (logior (logand (gs-display-pixel *ref* x y) #xFFFFFF) #xFF000000))
                (devpx (aref *g-out* (+ (* y w) x))))
            (declare (type u32 refpx devpx))
            (unless (= refpx devpx) (setq apart (+ apart 1))))))
      (say-check "picture (merged C1+C2)" why apart)))
  nil)

;;; ---- 5. Copy shader -------------------------------------------------------------------------------------

(defun test-copy ()
  (gsvk-copy-shader)
  (clear-params)
  (p! :gk-row 0) (p! :gk-to +snap-row+)
  (let ((why (dispatch-grv 64 2)) (apart 0))
    (declare (type u32 why apart))
    (dotimes (r 2)
      (dotimes (x 64)
        (unless (= (aref *g-mem* (+ (* (+ r +snap-row+) 1024) x))
                   (aref *g-mem* (+ (* r 1024) x)))
          (setq apart (+ apart 1)))))
    (say-check "copy (snap rows)" why apart))
  nil)

;;; ---- 6. Drawing setup helper (shared by sprite, triangle, line, batch, paged) ---------------------------

(defun setup-draw-context (fb-page z-page tex-page clut-row tme)
  "configure *REF* context 1 and mirror into *G-PARAMS*: PSMCT32 FB at FB-PAGE, PSMZ32 ZBUF at Z-PAGE,
   ZTE=1 GEQUAL, ABE=1 src-alpha blend, optional PSMT8 texture at TEX-PAGE with CLUT-ROW"
  (declare (type u32 fb-page z-page tex-page clut-row tme))
  (let ((fbp (* 32 fb-page)) (zbp (* 32 z-page)) (tbp (* 32 tex-page)))
    (declare (type u32 fbp zbp tbp))
    (gs-write *ref* #x1A 1)
    (gs-write *ref* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
    (gs-write *ref* #x40 (logior 0 (ash 63 16) (ash 0 32) (ash 31 48)))
    (gs-write *ref* #x4C (logior fb-page (ash 1 16) (ash #x00 24)))
    (gs-write *ref* #x4E (logior z-page (ash #x00 24)))
    ;; TEST: ZTE=1, ZTST=2 (GEQUAL)
    (gs-write *ref* #x47 (logior (ash 1 16) (ash 2 17)))
    ;; ALPHA: (Cs - Cd) * As >> 7 + Cd
    (gs-write *ref* #x42 (logior 0 (ash 1 2) (ash 0 4) (ash 1 6) (ash #x40 32)))
    (gs-write *ref* #x45 0) (gs-write *ref* #x46 1) (gs-write *ref* #x49 0) (gs-write *ref* #x4A 0)
    (gs-write *ref* #x22 0) (gs-write *ref* #x3D #x204060)
    (gs-write *ref* #x14 0) (gs-write *ref* #x08 (logior 1 (ash 1 2)))
    ;; TEX0: PSMT8 at tbp, bw=2 (128 wide), 64x64, MODULATE (TFX=0), TCC=1, CLUT PSMCT32 from page 0, CLD=0 (already loaded in row 1024)
    (gs-write *ref* #x06 (logior tbp (ash 2 14) (ash #x13 20) (ash 6 26) (ash 6 30) (ash 1 34) (ash 0 35)
                                 (ash 0 37) (ash 0 51) (ash 0 61)))
    (clear-params)
    (p! :gd-fbp fbp) (p! :gd-fbw 1) (p! :gd-fkind 0) (p! :gd-fs 0) (p! :gd-fpsm #x00) (p! :gd-fbmsk 0)
    (p! :gd-zbp zbp) (p! :gd-zkind 0) (p! :gd-zs 0) (p! :gd-zpsm #x30)
    (p! :gd-zwrite 1) (p! :gd-zte 1) (p! :gd-ztst 2)
    (p! :gd-ate 0) (p! :gd-atst 0) (p! :gd-aref 0) (p! :gd-afail 0)
    (p! :gd-date 0) (p! :gd-datm 0)
    (p! :gd-abe 1) (p! :gd-ba 0) (p! :gd-bb 1) (p! :gd-bc 0) (p! :gd-bd 1) (p! :gd-bfix #x40)
    (p! :gd-pabe 0) (p! :gd-fba 0) (p! :gd-clamp 1) (p! :gd-dthe 0) (p! :gd-dimx-lo 0) (p! :gd-dimx-hi 0)
    (p! :gd-fge 0) (p! :gd-fogcol #x204060)
    (p! :gd-tme tme) (p! :gd-tfx 0) (p! :gd-tcc 1)
    (p! :gd-tbp tbp) (p! :gd-tbw 2) (p! :gd-tkind (gs-psm-kind #x13)) (p! :gd-tz 0) (p! :gd-ts 0)
    (p! :gd-tshift 0) (p! :gd-tmask #xFF) (p! :gd-tpsm #x13) (p! :gd-trow 0)
    (p! :gd-tw 64) (p! :gd-th 64) (p! :gd-cpsm 0) (p! :gd-csa 0)
    (p! :gd-wms 1) (p! :gd-wmt 1) (p! :gd-minu 0) (p! :gd-maxu 0) (p! :gd-minv 0) (p! :gd-maxv 0)
    (p! :gd-ta0 0) (p! :gd-ta1 #x80) (p! :gd-aem 0) (p! :gd-fst 1) (p! :gd-iip 1) (p! :gd-mmag 0)
    (p! :gd-scx0 0) (p! :gd-scx1 63) (p! :gd-scy0 0) (p! :gd-scy1 31) (p! :gd-scanmsk 0)
    (p! :pv-tw16 (f32-bits 1024.0)) (p! :pv-th16 (f32-bits 1024.0)) (p! :pv-crow clut-row))
  nil)

;;; ---- 7. Sprite shader (f32 UV interp, PSMT8 texture + CLUT, alpha blend, Z test) -----------------------

(defun test-sprite ()
  ;; FB at page 10, ZBUF at page 11, texture at page 4 (PSMT8), CLUT row 1025 (*REF*'s current CLUT after Case B)
  (setup-draw-context 10 11 4 1025 1)
  ;; clear FB page 10 to #x80102030, Z page 11 to #x00001000
  (let ((m (gsm-mem *ref*)))
    (dotimes (i 2048)
      (setf (aref m (+ (* 10 2048) i)) #x80102030
            (aref *g-mem* (+ (* 10 2048) i)) #x80102030
            (aref m (+ (* 11 2048) i)) #x00001000
            (aref *g-mem* (+ (* 11 2048) i)) #x00001000)))
  ;; draw sprite (2,3)..(18,15) with FST=1, ABE=1, TME=1, UV 1:1 at texel centres
  (let ((x0 (* 2 16)) (y0 (* 3 16)) (x1 (* 18 16)) (y1 (* 15 16))
        (u0 (+ (* 4 16) 8)) (v0 (+ (* 2 16) 8)) (u1 (+ (* 20 16) 8)) (v1 (+ (* 14 16) 8))
        (col #x60A080C0) (zv #x00005000))
    (gs-write *ref* #x00 (logior 6 (ash 1 4) (ash 1 6) (ash 1 8)))
    (gs-write *ref* #x01 col)
    (gs-write *ref* #x03 (logior u0 (ash v0 16)))
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x0) (ash (+ (* 2048 16) y0) 16) (ash zv 32)))
    (gs-write *ref* #x03 (logior u1 (ash v1 16)))
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x1) (ash (+ (* 2048 16) y1) 16) (ash zv 32)))
    (p! :gd-ox 2) (p! :gd-oy 3)
    (p! :pv-x0 x0) (p! :pv-y0 y0) (p! :pv-x1 x1) (p! :pv-y1 y1)
    (p! :pv-z1 zv) (p! :pv-c1 col) (p! :pv-f1 0)
    (p! :pv-fu0 (f32-bits (float u0 1.0))) (p! :pv-fu1 (f32-bits (float u1 1.0)))
    (p! :pv-fv0 (f32-bits (float v0 1.0))) (p! :pv-fv1 (f32-bits (float v1 1.0)))
    (p! :pv-fdx (f32-bits (float (- x1 x0) 1.0))) (p! :pv-fdy (f32-bits (float (- y1 y0) 1.0)))
    (gs-sprite-shader)
    (let ((why (dispatch-grv 16 12)))
      (say-check "sprite (f32+tex+blend+z)" why (diff-pages 10 2))))
  nil)

;;; ---- 8. Triangle shader (i64 edge functions, f64 depth interpolation, f32 Gouraud + UV) -----------------

(defun top-left-p (ax ay bx by)
  (declare (type s32 ax ay bx by))
  (or (< by ay) (and (= by ay) (> bx ax))))

(defun setup-triangle-params (x0 y0 z0 c0 u0 v0 x1 y1 z1 c1 u1 v1 x2 y2 z2 c2 u2 v2)
  "set up triangle vertex params in *G-PARAMS* (assumes positive area winding) -> (values bx0 by0 w h)"
  (declare (type s32 x0 y0 x1 y1 x2 y2) (type u32 z0 c0 u0 v0 z1 c1 u1 v1 z2 c2 u2 v2))
  (let* ((area (- (* (- x1 x0) (- y2 y0)) (* (- y1 y0) (- x2 x0))))
         (bx0 (ash (+ (min x0 x1 x2) 15) -4)) (bx1 (ash (max x0 x1 x2) -4))
         (by0 (ash (+ (min y0 y1 y2) 15) -4)) (by1 (ash (max y0 y1 y2) -4)))
    (declare (type s64 area) (type s32 bx0 bx1 by0 by1))
    (p! :gd-ox bx0) (p! :gd-oy by0)
    (p! :pv-x0 x0) (p! :pv-y0 y0) (p! :pv-x1 x1) (p! :pv-y1 y1) (p! :pv-x2 x2) (p! :pv-y2 y2)
    (p! :pv-z0 z0) (p! :pv-z1 z1) (p! :pv-z2 z2)
    (p! :pv-c0 c0) (p! :pv-c1 c1) (p! :pv-c2 c2)
    (p! :pv-u0 u0) (p! :pv-u1 u1) (p! :pv-u2 u2)
    (p! :pv-v0 v0) (p! :pv-v1 v1) (p! :pv-v2 v2)
    (p! :pv-f0 0) (p! :pv-f1 0) (p! :pv-f2 0)
    (p! :pv-tl0 (if (top-left-p x1 y1 x2 y2) 1 0))
    (p! :pv-tl1 (if (top-left-p x2 y2 x0 y0) 1 0))
    (p! :pv-tl2 (if (top-left-p x0 y0 x1 y1) 1 0))
    (p! :pv-area-lo (ldb (byte 32 0) area)) (p! :pv-area-hi (ldb (byte 32 32) area))
    (p! :pv-cf c2)
    (values bx0 by0 (+ 1 (- bx1 bx0)) (+ 1 (- by1 by0)))))

(defun test-triangle ()
  ;; FB at page 12, ZBUF at page 13, Gouraud + Z (32-bit values exercising full f64 precision!)
  (setup-draw-context 12 13 4 1024 0)
  (p! :gd-abe 0)
  (let ((m (gsm-mem *ref*)))
    (dotimes (i 2048)
      (setf (aref m (+ (* 12 2048) i)) #x80000000
            (aref *g-mem* (+ (* 12 2048) i)) #x80000000
            (aref m (+ (* 13 2048) i)) #x00000000
            (aref *g-mem* (+ (* 13 2048) i)) #x00000000)))
  ;; Positive area triangle: (2,2), (18,4), (6,18) in 12.4, large 32-bit Z values (0x10000000..0xF0000000)
  (let ((x0 (* 2 16)) (y0 (* 2 16)) (z0 #x10000000) (c0 #x80FF2010)
        (x1 (* 18 16)) (y1 (* 4 16)) (z1 #x80000000) (c1 #x8010FF20)
        (x2 (* 6 16)) (y2 (* 18 16)) (z2 #xF0000000) (c2 #x802010FF))
    ;; PRIM = 3 (triangle), IIP=1 (bit 3)
    (gs-write *ref* #x00 (logior 3 (ash 1 3)))
    (gs-write *ref* #x01 c0)
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x0) (ash (+ (* 2048 16) y0) 16) (ash z0 32)))
    (gs-write *ref* #x01 c1)
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x1) (ash (+ (* 2048 16) y1) 16) (ash z1 32)))
    (gs-write *ref* #x01 c2)
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x2) (ash (+ (* 2048 16) y2) 16) (ash z2 32)))
    (multiple-value-bind (bx0 by0 bw bh)
        (setup-triangle-params x0 y0 z0 c0 0 0 x1 y1 z1 c1 0 0 x2 y2 z2 c2 0 0)
      (declare (ignore bx0 by0))
      (gs-triangle-shader)
      (let ((why (dispatch-grv bw bh)))
        (say-check "triangle (i64 edge + f64 z + f32 gouraud)" why (diff-pages 12 2)))))
  nil)

;; tests/isa/gs/gs.lisp's triangles whose colour or depth this shader's floats miss by one: whole numbers put them right
(defun exact-triangle (x y want-color want-depth x0 y0 z0 c0 x1 y1 z1 c1 x2 y2 z2 c2)
  "pixel (X, Y) alone, by the reference and by the shader: how many of its two words are not WANT-COLOR and WANT-DEPTH"
  (declare (type u32 x y want-color want-depth z0 c0 z1 c1 z2 c2) (type s32 x0 y0 x1 y1 x2 y2))
  (setup-draw-context 0 128 4 1024 0)
  (gs-write *ref* #x4C (ash 8 16)) (gs-write *ref* #x47 (logior (ash 1 16) (ash 1 17))) (gs-write *ref* #x18 0)
  (gs-write *ref* #x40 (logior x (ash x 16) (ash y 32) (ash y 48)))
  (p! :gd-fbw 8) (p! :gd-ztst 1) (p! :gd-abe 0) (p! :gd-scx0 x) (p! :gd-scx1 x) (p! :gd-scy0 y) (p! :gd-scy1 y)
  (gs-write *ref* #x00 (logior 3 (ash 1 3)))
  (gs-write *ref* #x01 c0) (gs-write *ref* #x05 (logior x0 (ash y0 16) (ash z0 32)))
  (gs-write *ref* #x01 c1) (gs-write *ref* #x05 (logior x1 (ash y1 16) (ash z1 32)))
  (gs-write *ref* #x01 c2) (gs-write *ref* #x05 (logior x2 (ash y2 16) (ash z2 32)))
  (setup-triangle-params x0 y0 z0 c0 0 0 x1 y1 z1 c1 0 0 x2 y2 z2 c2 0 0)
  (p! :gd-ox x) (p! :gd-oy y)
  (gs-triangle-shader)
  (let* ((why (dispatch-grv 1 1)) (m (gsm-mem *ref*)) (f (texfmt-gs-addr32 0 8 x y 0)) (d (texfmt-gs-addr32 (* 128 32) 8 x y 1)) (bad (* 100 why)))
    (declare (type u32 why f d bad))
    (unless (and (= (aref *g-mem* f) want-color) (= (aref m f) want-color)) (setq bad (+ bad 1)))
    (unless (and (= (aref *g-mem* d) want-depth) (= (aref m d) want-depth)) (setq bad (+ bad 1)))
    bad))

(defun test-triangle-exact ()
  ;; the vertices in the order that has the inside on the right hand, as the queue's set-up gives them
  (say-check "triangle (colours and depths that floats miss by one)" 0
             (+ (exact-triangle 15 13 #x77B03B6E 0 93 299 0 #x6FEED5E9 184 24 0 #xDDF33BCB 317 297 0 #x3A750F12)
                (exact-triangle 9 8 #x2CBEB6A7 0 153 7 0 #xBD403CBA 179 115 0 #x20BEB2DC 36 188 0 #x38D6DA05)
                (exact-triangle 14 12 #xB173C78C 0 18 291 0 #x7DF0EF6C 313 147 0 #xC83FB799 93 345 0 #x9A91D299)
                (exact-triangle 255 374 0 #xC355717E 1307 5266 #xDD4F6906 0 5838 4707 #x71A223A8 0 5929 7869 #xE6F87300 0)
                (exact-triangle 402 197 0 #x89302276 7340 8189 #x7E163635 0 2394 3576 #xDF746A2D 0 7504 3 #x6D609BAF 0))))

;; tests/isa/gs/gs.lisp's other finding: texel for pixel from U V 0, 37 x 29, this shader's floats alone miss texels
(defun test-uv-exact ()
  (dotimes (triangle 2)
    (setup-draw-context 10 11 4 1025 1)
    (p! :gd-abe 0) (p! :gd-ztst 1)
    (gs-write *ref* #x47 (logior (ash 1 16) (ash 1 17)))
    (gs-write *ref* #x00 (logior (if (= triangle 1) 3 6) (ash 1 4) (ash 1 8))) (gs-write *ref* #x01 #x80808080)
    (gs-write *ref* #x03 0) (gs-write *ref* #x05 (logior (* 2048 16) (ash (* 2048 16) 16)))
    (when (= triangle 1) (gs-write *ref* #x03 592) (gs-write *ref* #x05 (logior (+ (* 2048 16) 592) (ash (* 2048 16) 16))))
    (gs-write *ref* #x03 (logior (if (= triangle 1) 0 592) (ash 464 16)))
    (gs-write *ref* #x05 (logior (+ (* 2048 16) (if (= triangle 1) 0 592)) (ash (+ (* 2048 16) 464) 16)))
    (if (= triangle 1)
        (progn (setup-triangle-params 0 0 0 #x80808080 0 0 592 0 0 #x80808080 592 0 0 464 0 #x80808080 0 464) (gs-triangle-shader))
        (progn (p! :gd-ox 0) (p! :gd-oy 0) (p! :pv-x0 0) (p! :pv-y0 0) (p! :pv-x1 592) (p! :pv-y1 464)
               (p! :pv-z1 0) (p! :pv-c1 #x80808080) (p! :pv-f1 0) (p! :pv-fu0 0) (p! :pv-fv0 0)
               (p! :pv-fu1 (f32-bits 592.0)) (p! :pv-fv1 (f32-bits 464.0)) (p! :pv-fdx (f32-bits 592.0)) (p! :pv-fdy (f32-bits 464.0))
               (gs-sprite-shader)))
    (let ((why (dispatch-grv 37 (if (= triangle 1) 30 29))))
      (if (= triangle 1) (say-check "triangle (texel for pixel)" why (diff-pages 10 2)) (say-check "sprite (texel for pixel)" why (diff-pages 10 2)))))
  nil)

;;; ---- 9. Line shader (f64 depth + f32 step) --------------------------------------------------------------

(defun test-line ()
  (setup-draw-context 14 15 4 1024 0)
  (p! :gd-abe 0)
  (let ((m (gsm-mem *ref*)))
    (dotimes (i 2048)
      (setf (aref m (+ (* 14 2048) i)) 0 (aref *g-mem* (+ (* 14 2048) i)) 0
            (aref m (+ (* 15 2048) i)) 0 (aref *g-mem* (+ (* 15 2048) i)) 0)))
  (let ((x0 (* 1 16)) (y0 (* 2 16)) (z0 #x20000000) (c0 #x80FF0040)
        (x1 (* 17 16)) (y1 (* 10 16)) (z1 #xD0000000) (c1 #x8000FF80) (steps 16))
    ;; PRIM = 1 (line), IIP=1
    (gs-write *ref* #x00 (logior 1 (ash 1 3)))
    (gs-write *ref* #x01 c0)
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x0) (ash (+ (* 2048 16) y0) 16) (ash z0 32)))
    (gs-write *ref* #x01 c1)
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x1) (ash (+ (* 2048 16) y1) 16) (ash z1 32)))
    (p! :pv-x0 x0) (p! :pv-y0 y0) (p! :pv-z0 z0) (p! :pv-c0 c0) (p! :pv-f0 0)
    (p! :pv-x1 x1) (p! :pv-y1 y1) (p! :pv-z1 z1) (p! :pv-c1 c1) (p! :pv-f1 0)
    (p! :pv-n steps)
    (gs-line-shader)
    (let ((why (dispatch-grv steps 1)))
      (say-check "line (f64 z + f32 step)" why (diff-pages 14 2))))
  nil)

;;; ---- 10. Batch walker shader (loop + nested ctl-if + privs + up records: sprite + triangle + point) -----

(defun emit-batch-record (rec-at kind x0 y0 x1 y1 state-idx)
  (declare (type u32 rec-at kind x0 y0 x1 y1 state-idx))
  (setf (aref *g-up* rec-at) kind
        (aref *g-up* (+ rec-at 1)) x0
        (aref *g-up* (+ rec-at 2)) y0
        (aref *g-up* (+ rec-at 3)) x1
        (aref *g-up* (+ rec-at 4)) y1
        (aref *g-up* (+ rec-at 5)) state-idx)
  (let ((pv0 (sx-param-index :pv-x0))
        (n (+ 1 (- (sx-param-index :pv-crow) (sx-param-index :pv-x0)))))
    (declare (type u32 pv0 n))
    (dotimes (k n)
      (setf (aref *g-up* (+ rec-at +gb-head+ k)) (aref *g-params* (+ pv0 k)))))
  nil)

(defun test-batch ()
  ;; Draw 3 overlapping primitives (sprite, triangle, point) on page 10/11 in one batch dispatch
  (setup-draw-context 10 11 4 1024 0)
  (p! :gd-abe 0)
  (let ((m (gsm-mem *ref*)))
    (dotimes (i 2048)
      (setf (aref m (+ (* 10 2048) i)) #x80010203 (aref *g-mem* (+ (* 10 2048) i)) #x80010203
            (aref m (+ (* 11 2048) i)) #x00000100 (aref *g-mem* (+ (* 11 2048) i)) #x00000100)))
  ;; copy state block 0 into *G-UP* starting at 0
  (let ((sb0 (sx-param-index :gd-fbp)) (rec0 +gb-state-words+))
    (declare (type u32 sb0 rec0))
    (dotimes (k +gb-state-words+) (setf (aref *g-up* k) (aref *g-params* (+ sb0 k))))
    ;; Record 0: sprite (0,0)..(12,10), z=#x00002000, col=#x80304050
    (gs-write *ref* #x00 6)
    (gs-write *ref* #x01 #x80304050)
    (gs-write *ref* #x05 (logior (* 2048 16) (ash (* 2048 16) 16) (ash #x00002000 32)))
    (gs-write *ref* #x05 (logior (* (+ 2048 12) 16) (ash (* (+ 2048 10) 16) 16) (ash #x00002000 32)))
    (p! :pv-x0 0) (p! :pv-y0 0) (p! :pv-x1 (* 12 16)) (p! :pv-y1 (* 10 16))
    (p! :pv-z1 #x00002000) (p! :pv-c1 #x80304050) (p! :pv-f1 0)
    (p! :pv-fu0 0) (p! :pv-fu1 0) (p! :pv-fv0 0) (p! :pv-fv1 0)
    (p! :pv-fdx (f32-bits 192.0)) (p! :pv-fdy (f32-bits 160.0))
    (emit-batch-record rec0 +gb-sprite+ 0 0 12 10 0)
    ;; Record 1: triangle (2,1), (14,3), (4,11), overlapping the sprite with higher Z
    (let ((x0 (* 2 16)) (y0 (* 1 16)) (z0 #x00004000) (c0 #x80E02010)
          (x1 (* 14 16)) (y1 (* 3 16)) (z1 #x00006000) (c1 #x8020E010)
          (x2 (* 4 16)) (y2 (* 11 16)) (z2 #x00008000) (c2 #x801020E0))
      (gs-write *ref* #x00 (logior 3 (ash 1 3)))
      (gs-write *ref* #x01 c0)
      (gs-write *ref* #x05 (logior (+ (* 2048 16) x0) (ash (+ (* 2048 16) y0) 16) (ash z0 32)))
      (gs-write *ref* #x01 c1)
      (gs-write *ref* #x05 (logior (+ (* 2048 16) x1) (ash (+ (* 2048 16) y1) 16) (ash z1 32)))
      (gs-write *ref* #x01 c2)
      (gs-write *ref* #x05 (logior (+ (* 2048 16) x2) (ash (+ (* 2048 16) y2) 16) (ash z2 32)))
      (setup-triangle-params x0 y0 z0 c0 0 0 x1 y1 z1 c1 0 0 x2 y2 z2 c2 0 0)
      (emit-batch-record (+ rec0 +gb-rec-words+) +gb-triangle+ 2 1 15 12 0))
    ;; Record 2: point at (5,4) with Z=#x0000FFFF, col=#x80FFFFFF
    (gs-write *ref* #x00 0)
    (gs-write *ref* #x01 #x80FFFFFF)
    (gs-write *ref* #x05 (logior (* (+ 2048 5) 16) (ash (* (+ 2048 4) 16) 16) (ash #x0000FFFF 32)))
    (p! :pv-x0 (* 5 16)) (p! :pv-y0 (* 4 16)) (p! :pv-z0 #x0000FFFF) (p! :pv-c0 #x80FFFFFF)
    (p! :pv-u0 0) (p! :pv-v0 0) (p! :pv-f0 0) (p! :pv-n 0)
    (emit-batch-record (+ rec0 (* 2 +gb-rec-words+)) +gb-point+ 5 4 6 5 0)
    ;; Dispatch batch walker over 16 x 12
    (clear-params)
    (p! :gb-n 3) (p! :gb-base rec0) (p! :gb-sbase 0) (p! :gb-ox 0) (p! :gb-oy 0)
    (gsvk-batch-shader)
    (let ((why (dispatch-grv 16 12)))
      (say-check "batch (sprite+triangle+point)" why (diff-pages 10 2))))
  nil)

;;; ---- 11. Paged walker shader (nested y/x loops) ---------------------------------------------------------

(defun test-paged ()
  (setup-draw-context 10 11 4 1024 0)
  (p! :gd-abe 0)
  (let ((m (gsm-mem *ref*)))
    (dotimes (i 2048)
      (setf (aref m (+ (* 10 2048) i)) 0 (aref *g-mem* (+ (* 10 2048) i)) 0
            (aref m (+ (* 11 2048) i)) 0 (aref *g-mem* (+ (* 11 2048) i)) 0)))
  (let ((x0 (* 1 16)) (y0 (* 1 16)) (z0 #x30000000) (c0 #x80AA5511)
        (x1 (* 9 16)) (y1 (* 2 16)) (z1 #x60000000) (c1 #x8011AA55)
        (x2 (* 3 16)) (y2 (* 8 16)) (z2 #x90000000) (c2 #x805511AA))
    (gs-write *ref* #x00 (logior 3 (ash 1 3)))
    (gs-write *ref* #x01 c0)
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x0) (ash (+ (* 2048 16) y0) 16) (ash z0 32)))
    (gs-write *ref* #x01 c1)
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x1) (ash (+ (* 2048 16) y1) 16) (ash z1 32)))
    (gs-write *ref* #x01 c2)
    (gs-write *ref* #x05 (logior (+ (* 2048 16) x2) (ash (+ (* 2048 16) y2) 16) (ash z2 32)))
    (setup-triangle-params x0 y0 z0 c0 0 0 x1 y1 z1 c1 0 0 x2 y2 z2 c2 0 0)
    (p! :ps-x1 10) (p! :ps-y1 9) (p! :ps-kind +gb-triangle+)
    (gs-paged-shader)
    (let ((why (dispatch-grv 1 1)))
      (say-check "paged (nested loops triangle)" why (diff-pages 10 2))))
  nil)

(test-build-all)
(test-xfer)
(test-clut)
(test-picture)
(test-copy)
(test-sprite)
(test-triangle)
(test-triangle-exact)
(test-uv-exact)
(test-line)
(test-batch)
(test-paged)
