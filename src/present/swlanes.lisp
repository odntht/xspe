;;;; swlanes.lisp - a machine's vertex and fragment programs as the CPU's vector code on the software rasterizer's lanes: its grv graphs through grvx64.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine's pair runs each fragment on its own interpreter (PRESENT-SW-FRAGMENT, swshade.lisp). Here, where
;;;; the build has the CPU back end (src/isel/files.cmake: XSPE_GRVX64), a draw's fragment program is a grv graph
;;;; the pair builds (PRESENT-GRV-FP-GRAPH), compiled once per program (the pair's hash of it: PRESENT-GRV-FP-HASH)
;;;; and run on eight lanes, two 2x2 quads (swraster.lisp's SW-QUADS: helper lanes run, so the quads' derivatives
;;;; and implicit levels of detail are the hardware's). Its constants are the draw's (bank 1,
;;;; PRESENT-GRV-FP-CONSTANTS); a sample is swshade.lisp's PRESENT-SW-SAMPLE on each lane, its implicit level of
;;;; detail the quad's gradients ([VKSPEC] "Scale Factor Operation", as SW-GRADIENT-LOD). A program the pair or
;;;; the back end refuses runs on the pair's interpreter as before: the interpreter stays the reference
;;;; (*SWL-ON* 0: always).
;;;;
;;;; The vertex program the same way (PRESENT-GRV-VP-GRAPH, cached by PRESENT-GRV-VP-HASH): eight vertices a call
;;;; (the rasterizer's PRESENT-SW-VERTEX-LANES), the frame's eight lanes run as the build's class takes them
;;;; (four-lane classes in two groups: GRVX64-RUN), its constants bank 0 (PRESENT-GRV-VP-CONSTANTS), parameter
;;;; word 0 the pair's (PRESENT-GRV-VP-PARAM); refused, the pair's interpreter a vertex as before.
;;;;
;;;; The hooks and their defaults are swshade.lisp's (the AMD GPU's and the Adreno's draws take the same ones); the
;;;; pair calls PRESENT-SW-PROGRAMS-READY once a draw's programs are known (from its PRESENT-SW-PROGRAM-BEGIN).

(in-package :present)

;;; ---- the programs met, by their hashes ---------------------------------------------------------------------

(defstruct (swl-lanes (:conc-name swl-))
  (frame (make-array 8192 :element-type 'u32 :initial-element 0) :type (simple-array u32 (8192)))
  (st (make-array 24 :element-type 'single-float :initial-element 0.0) :type (simple-array single-float (24))))

(defconstant +swl-prog-max+ 1024 "maximum cached compiled CPU lane programs per stage")
(defconstant +swl-ht-size+ 2048 "open-addressed hash table buckets for CPU lane program caches (power of 2)")

(declaim (type (simple-array swl-lanes (32)) *swl-lanes*) (type (simple-array u32 (4096)) *swl-banks*)
         (type (simple-array u64 (1024)) *swl-fp-hash* *swl-vp-hash*)
         (type (simple-array u32 (1024)) *swl-fp-entry-of* *swl-vp-entry-of* *swl-vp-inmask*)
         (type (simple-array u32 (2048)) *swl-fp-ht* *swl-vp-ht*)
         (type (simple-array u8 (32)) *swl-in*)
         (type (simple-array u8 (16)) *swl-vp-act-attr*)
         (type u8 *swl-vp-prepared* *swl-fp-prepared*)
         (type u32 *swl-on* *swl-epoch* *swl-fp-n* *swl-fp-entry* *swl-fp-compiled* *swl-fp-refused*
               *swl-vp-n* *swl-vp-entry* *swl-vp-compiled* *swl-vp-refused* *swl-vp-act-mask* *swl-vp-act-n* *swl-depth*))
(defparameter *swl-lanes* (let ((v (make-array 32))) (dotimes (i 32 v) (setf (aref v i) (make-swl-lanes)))))
(defvar *swl-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(defparameter *swl-on* 1 "1: a program runs as the CPU's vector code where it can; 0: always on the pair's interpreter")
(defparameter *swl-vp-prepared* 0 "1: CPU VP code and bank 0 constants are ready for the current draw")
(defparameter *swl-fp-prepared* 0 "1: CPU FP code and bank 1 constants are ready for the current draw")
(defparameter *swl-epoch* 0 "the code region's resets when the tables were last good (HOST-CODE-EPOCH-GRV)")
(defvar *swl-fp-hash* (make-array +swl-prog-max+ :element-type 'u64 :initial-element 0) "the fragment programs met: their hashes")
(defvar *swl-fp-entry-of* (make-array +swl-prog-max+ :element-type 'u32 :initial-element 0) "and their code, or +GRV-NONE+")
(defvar *swl-fp-ht* (make-array +swl-ht-size+ :element-type 'u32 :initial-element #xFFFFFFFF))
(defparameter *swl-fp-n* 0)
(defparameter *swl-fp-entry* #xFFFFFFFF "the draw's fragment code, or +GRV-NONE+: the pair's interpreter")
(defparameter *swl-fp-compiled* 0 "fragment programs compiled")
(defparameter *swl-fp-refused* 0 "fragment programs refused (the pair's or the back end's reason): the interpreter")
(defvar *swl-vp-hash* (make-array +swl-prog-max+ :element-type 'u64 :initial-element 0) "the vertex programs met: their hashes")
(defvar *swl-vp-entry-of* (make-array +swl-prog-max+ :element-type 'u32 :initial-element 0) "and their code, or +GRV-NONE+")
(defvar *swl-vp-inmask* (make-array +swl-prog-max+ :element-type 'u32 :initial-element #xFFFF) "active 16-bit input attribute mask per VP")
(defvar *swl-vp-ht* (make-array +swl-ht-size+ :element-type 'u32 :initial-element #xFFFFFFFF))
(defparameter *swl-vp-n* 0)
(defparameter *swl-vp-entry* #xFFFFFFFF "the draw's vertex code, or +GRV-NONE+: the pair's interpreter")
(defparameter *swl-vp-compiled* 0 "vertex programs compiled")
(defparameter *swl-vp-refused* 0 "vertex programs refused: the interpreter")
(defparameter *swl-vp-act-mask* #xFFFF "active 16-bit input mask of current draw's lane VP")
(defparameter *swl-vp-act-n* 0 "count of active attributes in *SWL-VP-ACT-ATTR*")
(defvar *swl-vp-act-attr* (make-array 16 :element-type 'u8 :initial-element 0))
;; the draw's fragment inputs (PRESENT-GRV-FP-INPUT, front faces 0..15 then back faces 16..31) and its depth output
(defvar *swl-in* (make-array 32 :element-type 'u8 :initial-element 255))
(defparameter *swl-depth* 0)

(defun swl-ht-bucket (h)
  (declare (type u64 h))
  (let ((x (wrap 32 (logxor (wrap 32 h) (wrap 32 (ash h -32))))))
    (declare (type u32 x))
    (setq x (wrap 32 (* x 2654435761)))
    (logand (logxor x (ash x -16)) (- +swl-ht-size+ 1))))

(defun swl-ht-clear-vp ()
  (dotimes (b +swl-ht-size+) (setf (aref *swl-vp-ht* b) #xFFFFFFFF))
  (setq *swl-vp-n* 0)
  nil)

(defun swl-ht-clear-fp ()
  (dotimes (b +swl-ht-size+) (setf (aref *swl-fp-ht* b) #xFFFFFFFF))
  (setq *swl-fp-n* 0)
  nil)

(defun swl-collect-vp-inmask ()
  "scan current VP grv graph for active 16-bit input attribute mask"
  (let ((mask 0)
        (k-in (isel::grv-kind "input")))
    (declare (type u32 mask k-in))
    (dotimes (i isel::*grv-n*)
      (when (= (aref isel::*grv-kind* i) k-in)
        (let ((attr (ash (wrap 32 (aref isel::*grv-imm* i)) -2)))
          (declare (type u32 attr))
          (when (< attr 16)
            (setq mask (logior mask (ash 1 attr)))))))
    mask))

(defun swl-vp-ready ()
  "lazily compile/lookup the draw's vertex program for CPU lanes (O(1) hash lookup) and copy bank 0 constants"
  (setq *swl-vp-prepared* 1 *swl-vp-entry* isel::+grv-none+ *swl-vp-act-mask* #xFFFF *swl-vp-act-n* 0)
  (when (= *swl-on* 0) (return-from swl-vp-ready nil))
  (let* ((h (present-grv-vp-hash))
         (ht-mask (- +swl-ht-size+ 1))
         (b (swl-ht-bucket h))
         (found isel::+grv-none+)
         (inmask #xFFFF)
         (hit 0))
    (declare (type u64 h) (type u32 ht-mask b found inmask) (type u8 hit))
    (when (= h 0) (return-from swl-vp-ready nil))
    (loop
      (let ((c (aref *swl-vp-ht* b)))
        (declare (type u32 c))
        (when (= c #xFFFFFFFF) (return))
        (when (= (aref *swl-vp-hash* c) h)
          (setq found (aref *swl-vp-entry-of* c)
                inmask (aref *swl-vp-inmask* c)
                hit 1)
          (return))
        (setq b (logand (+ b 1) ht-mask))))
    (when (= hit 0)
      (if (= (present-grv-vp-graph) 1)
          (progn
            (setq inmask (swl-collect-vp-inmask)
                  found (isel::grvx64-compile)))
          (setq found isel::+grv-none+ inmask #xFFFF))
      (if (= found isel::+grv-none+)
          (setq *swl-vp-refused* (+ *swl-vp-refused* 1))
          (setq *swl-vp-compiled* (+ *swl-vp-compiled* 1)))
      (when (>= *swl-vp-n* +swl-prog-max+)
        (swl-ht-clear-vp)
        (setq b (swl-ht-bucket h)))
      (let ((idx *swl-vp-n*))
        (declare (type u32 idx))
        (setf (aref *swl-vp-ht* b) idx
              (aref *swl-vp-hash* idx) h
              (aref *swl-vp-entry-of* idx) found
              (aref *swl-vp-inmask* idx) inmask
              *swl-vp-n* (+ idx 1))))
    (setq *swl-vp-entry* found *swl-vp-act-mask* inmask)
    (unless (= found isel::+grv-none+)
      (let ((na 0))
        (declare (type u32 na))
        (dotimes (a 16)
          (when (logbitp a inmask)
            (setf (aref *swl-vp-act-attr* na) a)
            (setq na (+ na 1))))
        (setq *swl-vp-act-n* na))
      (present-grv-vp-constants *swl-banks*)))
  nil)

(defun swl-fp-ready ()
  "lazily compile/lookup the draw's fragment program for CPU lanes (O(1) hash lookup) and copy bank 1 constants"
  (setq *swl-fp-prepared* 1 *swl-fp-entry* isel::+grv-none+)
  (when (= *swl-on* 0) (return-from swl-fp-ready nil))
  (let* ((h (present-grv-fp-hash))
         (ht-mask (- +swl-ht-size+ 1))
         (b (swl-ht-bucket h))
         (found isel::+grv-none+)
         (hit 0))
    (declare (type u64 h) (type u32 ht-mask b found) (type u8 hit))
    (when (= h 0) (return-from swl-fp-ready nil))
    (loop
      (let ((c (aref *swl-fp-ht* b)))
        (declare (type u32 c))
        (when (= c #xFFFFFFFF) (return))
        (when (= (aref *swl-fp-hash* c) h)
          (setq found (aref *swl-fp-entry-of* c)
                hit 1)
          (return))
        (setq b (logand (+ b 1) ht-mask))))
    (when (= hit 0)
      (setq found (if (= (present-grv-fp-graph) 1) (isel::grvx64-compile) isel::+grv-none+))
      (if (= found isel::+grv-none+)
          (setq *swl-fp-refused* (+ *swl-fp-refused* 1))
          (setq *swl-fp-compiled* (+ *swl-fp-compiled* 1)))
      ;; a full table starts again (the code region keeps the old code until the recompiler's next reset,
      ;; which drops the table too: below)
      (when (>= *swl-fp-n* +swl-prog-max+)
        (swl-ht-clear-fp)
        (setq b (swl-ht-bucket h)))
      (let ((idx *swl-fp-n*))
        (declare (type u32 idx))
        (setf (aref *swl-fp-ht* b) idx
              (aref *swl-fp-hash* idx) h
              (aref *swl-fp-entry-of* idx) found
              *swl-fp-n* (+ idx 1))))
    (setq *swl-fp-entry* found)
    (unless (= found isel::+grv-none+)
      (present-grv-fp-constants *swl-banks*)
      (dotimes (k 32) (setf (aref *swl-in* k) (present-grv-fp-input (logand k 15) (ash k -4))))
      (setq *swl-depth* (present-grv-fp-writes-depth))))
  nil)

(defun present-sw-programs-ready ()
  "mark the draw's CPU lane programs stale; compilation and constant uploads defer until CPU shading runs,
   so draws placed on GPU avoid CPU grvx64 compile and bank-copy stalls"
  ;; the recompiler's reset of the code region took every program's code with it: the tables start again
  (let ((e (isel::host-code-epoch-grv)))
    (declare (type u32 e))
    (unless (= e *swl-epoch*)
      (swl-ht-clear-fp)
      (swl-ht-clear-vp)
      (setq *swl-epoch* e)))
  (setq *swl-vp-prepared* 0 *swl-fp-prepared* 0
        *swl-vp-entry* isel::+grv-none+ *swl-fp-entry* isel::+grv-none+)
  nil)

;;; ---- the rasterizer's lanes through the code ---------------------------------------------------------------

(defun present-sw-vertex-lanes-p ()
  (when (= *swl-vp-prepared* 0) (swl-vp-ready))
  (if (= *swl-vp-entry* isel::+grv-none+) 0 1))

(defun present-sw-vertex-lanes-mask ()
  (when (= *swl-vp-prepared* 0) (swl-vp-ready))
  *swl-vp-act-mask*)

(defun present-sw-vertex-lanes (gfx w i n)
  "the draw's vertices I .. I + N - 1 through the draw's vertex code on worker W's eight lanes: only the
   active VP input attributes are fetched (hoisted per draw) and scattered into worker W's lane frame"
  (declare (type gfx gfx) (type u32 w i n))
  (let ((f (swl-frame (aref *swl-lanes* w))) (sh (sw-shade w)) (m (- (ash 1 n) 1)) (na *swl-vp-act-n*))
    (declare (type (simple-array u32 (8192)) f) (type u32 m na))
    (dotimes (l n)
      (present-grv-vp-inputs-fast gfx sh (aref *sw-vp-vuniq* (+ i l)))
      (dotimes (s na)
        (let ((ab (* 4 (aref *swl-vp-act-attr* s))))
          (declare (type u32 ab))
          (setf (aref f (+ (* 8 (+ ab 0)) l)) (aref (sh-in sh) (+ ab 0))
                (aref f (+ (* 8 (+ ab 1)) l)) (aref (sh-in sh) (+ ab 1))
                (aref f (+ (* 8 (+ ab 2)) l)) (aref (sh-in sh) (+ ab 2))
                (aref f (+ (* 8 (+ ab 3)) l)) (aref (sh-in sh) (+ ab 3))))))
    (setf (aref f isel::+gf-ctl+) m (aref f (+ isel::+gf-ctl+ 1)) m (aref f isel::+gf-param+) (present-grv-vp-param))
    (isel::grvx64-run *swl-vp-entry* f *swl-banks*)
    (dotimes (l n)
      (dotimes (k 64)
        (setf (aref *sw-vls* (+ (* 544 w) (* 68 l) k)) (bits-f32 (aref f (+ isel::+gf-out+ (* 8 k) l)))))))
  nil)

(defun present-sw-quads-p ()
  (when (= *swl-fp-prepared* 0) (swl-fp-ready))
  (if (= *swl-fp-entry* isel::+grv-none+) 0 1))

(defun present-sw-quads (w run covered)
  "worker W's eight lanes through the draw's code: each lane's inputs as PRESENT-GRV-FP-INPUT names them"
  (declare (type u32 w run covered))
  (let ((f (swl-frame (aref *swl-lanes* w))))
    (declare (type (simple-array u32 (8192)) f))
    (dotimes (i 512) (setf (aref f i) 0))
    (dotimes (l 8)
      (let ((back (if (= (sw-q-facing w l) 1) 0 1)))
        (declare (type u32 back))
        (dotimes (a 16)
          (let ((src (aref *swl-in* (+ (* 16 back) a))))
            (declare (type u32 src))
            (cond ((= src +grv-in-position+)
                   (dotimes (c 4) (setf (aref f (+ (* 8 (+ (* 4 a) c)) l)) (f32-bits (sw-q-pos w l c)))))
                  ((= src +grv-in-facing+)
                   (dotimes (c 4) (setf (aref f (+ (* 8 (+ (* 4 a) c)) l)) (if (= back 1) #xBF800000 #x3F800000))))
                  ((< src 16)
                   (dotimes (c 4) (setf (aref f (+ (* 8 (+ (* 4 a) c)) l)) (f32-bits (sw-q-in w l src c))))))))))
    (setf (aref f isel::+gf-ctl+) run (aref f (+ isel::+gf-ctl+ 1)) covered)
    (isel::grvx64-run *swl-fp-entry* f *swl-banks*)
    (dotimes (l 8)
      (when (logbitp l covered)
        (dotimes (k 16)
          (setf (sw-q-out w l (ash k -2) (logand k 3)) (bits-f32 (aref f (+ isel::+gf-out+ (* 8 k) l)))))
        (setf (sw-q-depth w l) (bits-f32 (aref f (+ isel::+gf-out+ (* 8 16) l))))))
    (logior (aref f (+ isel::+gf-ctl+ 2)) (if (= *swl-depth* 1) 256 0))))

;; the sampler of the code's call outs: each lane of MASK through PRESENT-SW-SAMPLE; the implicit level of detail
;; from the lane's quad (the fine differences of the projected coordinates, as the code's DDX and DDY)

(defun isel::grvrun-sample (frame imm n mask)
  (declare (type (simple-array u32 (8192)) frame) (type u32 imm n mask))
  (let ((u (logand imm 255)) (kind (logand (ash imm -12) 15)) (flags (ash imm -16)) (sa isel::+gf-sarg+)
        (st (swl-st (aref *swl-lanes* (par-worker)))))
    (declare (type u32 u kind flags sa) (type (simple-array single-float (24)) st) (ignorable n))
    (dotimes (l 8)
      (let ((s (bits-f32 (aref frame (+ sa l)))) (tt (bits-f32 (aref frame (+ sa 8 l))))
            (r (bits-f32 (aref frame (+ sa 16 l)))))
        (declare (type single-float s tt r))
        (when (logtest flags +shade-sample-project+)
          (let ((q (bits-f32 (aref frame (+ sa 24 l)))))
            (declare (type single-float q))
            (unless (= q 0.0) (setq s (/ s q) tt (/ tt q) r (/ r q)))))
        (setf (aref st (* 3 l)) s (aref st (+ (* 3 l) 1)) tt (aref st (+ (* 3 l) 2)) r)))
    ;; a vertex texture (units 16..19: an explicit level), as the interpreter's SHADE-SAMPLE asks it: no gradients
    (when (>= u 16)
      (dotimes (l 8)
        (when (logbitp l mask)
          (let ((v (present-sw-sample-3d u (aref st (* 3 l)) (aref st (+ (* 3 l) 1)) (aref st (+ (* 3 l) 2))
                                         kind (aref frame (+ sa 32 l)) 0 0)))
            (declare (type vec4 v))
            (dotimes (c 4) (setf (aref frame (+ isel::+gf-sres+ (* 8 c) l)) (vec4-ref v c))))))
      (return-from isel::grvrun-sample nil))
    (dotimes (l 8)
      (when (logbitp l mask)
        (let* ((s (aref st (* 3 l))) (tt (aref st (+ (* 3 l) 1))) (r (aref st (+ (* 3 l) 2)))
               (x0 (logand l 6)) (x1 (logior l 1)) (y0 (logand l 5)) (y1 (logior l 2))
               (dx (vec4-bits (f32-bits (- (aref st (* 3 x1)) (aref st (* 3 x0))))
                              (f32-bits (- (aref st (+ (* 3 x1) 1)) (aref st (+ (* 3 x0) 1)))) 0 0))
               (dy (vec4-bits (f32-bits (- (aref st (* 3 y1)) (aref st (* 3 y0))))
                              (f32-bits (- (aref st (+ (* 3 y1) 1)) (aref st (+ (* 3 y0) 1)))) 0 0))
               (v (cond ((= kind (gfx-code shade-lod implicit))
                         (present-sw-sample-3d u s tt r (gfx-code shade-lod gradient) 0 dx dy))
                        ((= kind (gfx-code shade-lod bias))
                         (present-sw-sample-3d u s tt r (gfx-code shade-lod explicit)
                                               (f32-bits (+ (sw-gradient-lod u dx dy) (bits-f32 (aref frame (+ sa 32 l)))))
                                               dx dy))
                        ((= kind (gfx-code shade-lod explicit))
                         (present-sw-sample-3d u s tt r kind (aref frame (+ sa 32 l)) dx dy))
                        (t (present-sw-sample-3d
                            u s tt r kind 0
                            (vec4-bits (aref frame (+ sa 32 l)) (aref frame (+ sa 40 l)) (aref frame (+ sa 48 l)) 0)
                            (vec4-bits (aref frame (+ sa 56 l)) (aref frame (+ sa 64 l)) (aref frame (+ sa 72 l)) 0))))))
          (declare (type single-float s tt r) (type u32 x0 x1 y0 y1) (type vec4 dx dy v))
          (dotimes (c 4) (setf (aref frame (+ isel::+gf-sres+ (* 8 c) l)) (vec4-ref v c)))))))
  nil)
