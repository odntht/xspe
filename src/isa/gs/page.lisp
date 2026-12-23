;;;; page.lisp - PS2 GS local-memory page geometry, transfer/batch overlap, and texel-bound helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Pure guest-ISA math over GS local memory (512 pages of 8 KiB), pixel storage modes (PSM),
;;;; and core:gfx primitive state; shared by CPU coherence (src/sys/ps2/show.lisp) and the
;;;; host-neutral compute-raster queue (src/sys/ps2/gsqueue.lisp) with zero host coupling.

(in-package :isa.gs)

(defun gs-page-w (psm)
  "Width in pixels of a GS memory page of format PSM."
  (declare (type u8 psm))
  (case psm ((#x13 #x14) 128) (t 64)))

(defun gs-page-h (psm)
  "Height in pixels of a GS memory page of format PSM."
  (declare (type u8 psm))
  (case psm ((#x02 #x0A #x32 #x3A #x13) 64) (#x14 128) (t 32)))

(defmacro do-gs-pages ((p-var bp bw psm x0 y0 x1 y1) &body body)
  "Iterate over each GS memory page (0..511) covered by pixels X0..X1, Y0..Y1 of buffer (BP, BW, PSM)."
  (let ((pw (gensym "PW")) (ph (gensym "PH")) (across (gensym "ACROSS"))
        (base (gensym "BASE")) (two (gensym "TWO")) (py (gensym "PY")) (px (gensym "PX")) (p0 (gensym "P0")))
    `(let* ((,pw (gs-page-w ,psm)) (,ph (gs-page-h ,psm))
            (,across (if (= ,pw 128) (ash ,bw -1) ,bw)) (,base (ash ,bp -5)) (,two (/= (logand ,bp 31) 0)))
       (loop for ,py from (floor ,y0 ,ph) to (floor ,y1 ,ph) do
         (loop for ,px from (floor ,x0 ,pw) to (floor ,x1 ,pw) do
           (let ((,p0 (logand (+ ,base (* ,py ,across) ,px) 511)))
             (let ((,p-var ,p0)) ,@body)
             (when ,two (let ((,p-var (logand (+ ,p0 1) 511))) ,@body))))))))

(defun gs-pages-of (pages bp bw psm x0 y0 x1 y1 value)
  (declare (type (simple-array (unsigned-byte 8) (512)) pages) (type u32 bp bw x0 y0 x1 y1 value) (type u8 psm))
  (do-gs-pages (p bp bw psm x0 y0 x1 y1) (setf (aref pages p) value))
  nil)

(defun gs-page-mark (pages pl n bp bw psm x0 y0 x1 y1)
  (declare (type (simple-array (unsigned-byte 8) (512)) pages) (type (simple-array (unsigned-byte 32) (512)) pl)
           (type u32 n bp bw x0 y0 x1 y1) (type u8 psm))
  (let ((m n))
    (declare (type u32 m))
    (do-gs-pages (p bp bw psm x0 y0 x1 y1)
      (when (= (aref pages p) 0) (setf (aref pages p) 1 (aref pl m) p) (setq m (+ m 1))))
    m))

(defun gs-pages-clear (pages pl n)
  (declare (type (simple-array (unsigned-byte 8) (512)) pages) (type (simple-array (unsigned-byte 32) (512)) pl)
           (type u32 n))
  (dotimes (j n) (setf (aref pages (aref pl j)) 0))
  nil)

(defun gs-page-list (pl bp bw psm x0 y0 x1 y1)
  (declare (type (simple-array (unsigned-byte 32) (1024)) pl) (type u32 bp bw x0 y0 x1 y1) (type u8 psm))
  (let ((n 0))
    (declare (type u32 n))
    (do-gs-pages (p bp bw psm x0 y0 x1 y1)
      (when (< n 1024) (setf (aref pl n) p) (setq n (+ n 1))))
    n))

(defun gs-span-alone-p (bw psm x0 y0 x1 y1)
  "True when pixels X0..X1, Y0..Y1 of buffer (BW, PSM) stay within its width and fewer than 512 pages."
  (declare (type u32 bw x0 y0 x1 y1) (type u8 psm))
  (let* ((pw (gs-page-w psm)) (ph (gs-page-h psm)) (across (if (= pw 128) (ash bw -1) bw)))
    (and (> across 0) (< x1 (* pw across)) (< (* across (+ 1 (- (floor y1 ph) (floor y0 ph)))) 512))))

(defun gs-xfer-alone-p (bb pos reg)
  (declare (type u64 bb pos reg))
  (let ((dx (gs-field TRXPOS dsax pos)) (dy (gs-field TRXPOS dsay pos)) (w (gs-field TRXREG rrw reg))
        (h (gs-field TRXREG rrh reg)))
    (and (<= (+ dx w) 2048) (<= (+ dy h) 2048) (> w 0) (> h 0)
         (gs-span-alone-p (gs-field BITBLTBUF dbw bb) (gs-field BITBLTBUF dpsm bb) dx dy (+ dx w -1) (+ dy h -1)))))

(defun gs-batch-key (bp bw psm)
  (declare (type u32 bp bw) (type u8 psm))
  (+ 1 bp (ash bw 14) (ash psm 20)))

(defun gs-buf-page (bw psm x y)
  (declare (type u32 bw) (type u8 psm) (type s32 x y))
  (let* ((pw (gs-page-w psm)) (across (if (= pw 128) (ash bw -1) bw)))
    (+ (* (floor y (gs-page-h psm)) across) (floor x pw))))

(defun gs-psm-of (format layout)
  "Inverse of GS-PSM-FORMAT / GS-PSM-LAYOUT (#x3F = +PSM-NONE+ for unnamed PSMs)."
  (declare (type u32 format layout))
  (cond ((= format (texfmt-code a8b8g8r8)) #x00) ((= format (texfmt-code x8b8g8r8)) #x01)
        ((= format (texfmt-code a1b5g5r5)) (if (= layout (gfx-code texture-layout gs-swizzle-s)) #x0A #x02))
        ((= format (texfmt-code index8)) #x13) ((= format (texfmt-code index4)) #x14)
        ((= format (texfmt-code index8h)) #x1B) ((= format (texfmt-code index4hl)) #x24)
        ((= format (texfmt-code index4hh)) #x2C) ((= format (texfmt-code d32)) #x30)
        ((= format (texfmt-code x8d24)) #x31)
        ((= layout (gfx-code texture-layout gs-swizzle-zs)) #x3A)
        ((= layout (gfx-code texture-layout gs-swizzle-z)) #x32)
        (t #x3F)))

(defun gs-compare-code (op table)
  "TABLE 0: ATST (0..7); TABLE 1: ZTST (0 never, 1 always, 2 gequal, 3 greater)."
  (declare (type u32 op) (type u8 table))
  (if (= table 1)
      (cond ((= op (gfx-code compare-op never)) 0) ((= op (gfx-code compare-op always)) 1)
            ((= op (gfx-code compare-op greater-or-equal)) 2) (t 3))
      (cond ((= op (gfx-code compare-op never)) 0) ((= op (gfx-code compare-op always)) 1)
            ((= op (gfx-code compare-op less)) 2) ((= op (gfx-code compare-op less-or-equal)) 3)
            ((= op (gfx-code compare-op equal)) 4) ((= op (gfx-code compare-op greater-or-equal)) 5)
            ((= op (gfx-code compare-op greater)) 6) (t 7))))

(defun gs-wrap-code (m)
  (declare (type u32 m))
  (cond ((= m (gfx-code address-mode repeat)) 0) ((= m (gfx-code address-mode clamp-to-edge)) 1)
        ((= m (gfx-code address-mode region-clamp)) 2) (t 3)))

(defun gs-absdiff (a b) (declare (type u32 a b)) (if (> a b) (- a b) (- b a)))

(defun gs-near-kind-p (kind dev ref)
  "True when words DEV and REF on a page of KIND (0: 32/24 colour, 1: 16 colour, 2: 32/24 depth, 3: 16 depth) are within HLE float tolerance."
  (declare (type u32 kind dev ref))
  (let ((ok 1))
    (case kind
      (1 (dotimes (h 2)
           (let ((a (ldb (byte 16 (* 16 h)) dev)) (b (ldb (byte 16 (* 16 h)) ref)))
             (dotimes (c 3) (when (> (gs-absdiff (ldb (byte 5 (* 5 c)) a) (ldb (byte 5 (* 5 c)) b)) 1) (setq ok 0))))))
      (2 (when (> (gs-absdiff dev ref) 1) (setq ok 0)))
      (3 (dotimes (h 2) (when (> (gs-absdiff (ldb (byte 16 (* 16 h)) dev) (ldb (byte 16 (* 16 h)) ref)) 1) (setq ok 0))))
      (t (dotimes (k 4) (when (> (gs-absdiff (ldb (byte 8 (* 8 k)) dev) (ldb (byte 8 (* 8 k)) ref)) 2) (setq ok 0)))))
    (= ok 1)))

(defun gs-clamp-texel (c size mode lo hi)
  (declare (type s32 c) (type u32 size mode lo hi))
  (case mode (1 (max 0 (min c (- size 1)))) (2 (max lo (min c hi))) (t (if (and (>= c 0) (< c size)) c -1))))

(defun gs-texel-wrap (c size mode lo hi)
  (declare (type s32 c) (type u32 size mode lo hi))
  (case mode
    (0 (logand c (- size 1))) (1 (max 0 (min c (- size 1))))
    (2 (max lo (min c hi))) (t (logior (logand c lo) hi))))

(defun gs-texel-floor16 (tc)
  (declare (type single-float tc))
  (cond ((< (abs tc) 1073741824.0) (floor tc)) ((> tc 0.0) 1073741824) ((< tc 0.0) -1073741824) (t 0)))

(defun gs-texel-set (c a mmag size mode lo hi)
  (declare (type (simple-array (signed-byte 32) (2)) c) (type s32 a) (type u32 mmag size mode lo hi))
  (let ((t0 (if (= mmag 1) (ash (- a 8) -4) (ash a -4))))
    (declare (type s32 t0))
    (setf (aref c 0) (gs-texel-wrap t0 size mode lo hi)
          (aref c 1) (if (and (= mmag 1) (/= (logand (- a 8) 15) 0))
                         (gs-texel-wrap (+ t0 1) size mode lo hi)
                         -1)))
  nil)

(defun gs-wrap-keeps-p (c0 c1 size mode lo hi)
  (declare (type s32 c0 c1) (type u32 size mode lo hi))
  (case mode ((0 1) (if (and (>= c0 0) (< c1 size)) 1 0)) (2 (if (and (>= c0 lo) (<= c1 hi)) 1 0)) (t 0)))

(defmacro with-gs-sprite ((g fst x0 y0 x1 y1 u0 v0 u1 v1 dx dy) &body body)
  "Bind canonicalized sprite coordinates/UVs and spans (X0<=X1, Y0<=Y1) from immediate vertices 0 and 1 of G."
  (let ((gv (gensym "G")) (q1 (gensym "Q1")) (tx (gensym "TX")) (tu (gensym "TU")) (ty (gensym "TY")) (tv (gensym "TV")))
    `(let* ((,gv ,g) (,fst (- 1 (gfx-ref ,gv coordinates perspective)))
            (,x0 (gfx-ref ,gv immediate 0 x)) (,y0 (gfx-ref ,gv immediate 0 y))
            (,x1 (gfx-ref ,gv immediate 1 x)) (,y1 (gfx-ref ,gv immediate 1 y))
            (,q1 (max 1.0e-30 (gfx-ref ,gv immediate 1 q)))
            (,u0 (if (= ,fst 1) (float (gfx-ref ,gv immediate 0 u) 1.0) (/ (gfx-ref ,gv immediate 0 s) ,q1)))
            (,v0 (if (= ,fst 1) (float (gfx-ref ,gv immediate 0 v) 1.0) (/ (gfx-ref ,gv immediate 0 tt) ,q1)))
            (,u1 (if (= ,fst 1) (float (gfx-ref ,gv immediate 1 u) 1.0) (/ (gfx-ref ,gv immediate 1 s) ,q1)))
            (,v1 (if (= ,fst 1) (float (gfx-ref ,gv immediate 1 v) 1.0) (/ (gfx-ref ,gv immediate 1 tt) ,q1))))
       (declare (type s32 ,x0 ,y0 ,x1 ,y1) (type single-float ,q1 ,u0 ,v0 ,u1 ,v1)
                (ignorable ,x0 ,y0 ,x1 ,y1 ,u0 ,v0 ,u1 ,v1))
       (when (> ,x0 ,x1) (let ((,tx ,x0) (,tu ,u0)) (setq ,x0 ,x1 ,x1 ,tx ,u0 ,u1 ,u1 ,tu)))
       (when (> ,y0 ,y1) (let ((,ty ,y0) (,tv ,v0)) (setq ,y0 ,y1 ,y1 ,ty ,v0 ,v1 ,v1 ,tv)))
       (let ((,dx (float (max 1 (- ,x1 ,x0)) 1.0)) (,dy (float (max 1 (- ,y1 ,y0)) 1.0)))
         (declare (type single-float ,dx ,dy) (ignorable ,dx ,dy))
         ,@body))))
