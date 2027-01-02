;;;; mtl_opt_parity.lisp - Metal dynamic-state dirty bitmask, shared bufcache, and dirty-band texture upload tests.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun mtl-opt-parity-main ()
  (let ((p *present*) (a *present-arena*) (g (make-gfx)))
    (present-open 64 64 2)
    (present-frame p)

    ;; 1. Shared staged-buffer cache on Metal
    (present-stage-invalidate)
    (setf (pbc-hits *present-bufcache*) 0
          (pbc-misses *present-bufcache*) 0
          (pbc-invalidated *present-bufcache*) 0
          (pr-upload p) 1024)
    (multiple-value-bind (hit1 slot1) (present-bufcache-lookup p #x100000 256)
      (check "mtl bufcache miss 1" hit1 #xFFFFFFFF)
      (present-bufcache-store p #x100000 256 256 slot1)
      (multiple-value-bind (hit2 slot2) (present-bufcache-lookup p #x100000 256)
        (declare (ignore slot2))
        (check "mtl bufcache hit returns stored offset" hit2 256)
        (check "mtl bufcache hits = 1" (pbc-hits *present-bufcache*) 1))
      (present-stage-invalidate-range #x100040 32)
      (check "mtl bufcache surgical invalidate" (pbc-invalidated *present-bufcache*) 1)
      (multiple-value-bind (hit3 slot3) (present-bufcache-lookup p #x100000 256)
        (declare (ignore slot3))
        (check "mtl bufcache miss after invalidate" hit3 #xFFFFFFFF)))

    ;; 2. Dynamic-state dirty-group bitmask & counters on Metal
    (setf (pr-viewport-set p) 0 (pr-scissor-set p) 0 (pr-raster-set p) 0
          (pr-fill-set p) 0 (pr-stencil-ref-set p) 0 (pr-blend-const-set p) 0
          (pr-bias-set p) 0 (pr-depth-clip p) 0
          (pr-dyn-draws p) 0 (pr-dyn-emitted p) 0 (pr-dyn-skipped p) 0
          (gfx-ref g viewport count) 1
          (gfx-ref g viewport 0 x) 0.0 (gfx-ref g viewport 0 y) 0.0
          (gfx-ref g viewport 0 width) 64.0 (gfx-ref g viewport 0 height) 64.0
          (gfx-ref g viewport 0 min-depth) 0.0 (gfx-ref g viewport 0 max-depth) 1.0
          (gfx-ref g scissor count) 1
          (gfx-ref g scissor 0 x) 0 (gfx-ref g scissor 0 y) 0
          (gfx-ref g scissor 0 width) 64 (gfx-ref g scissor 0 height) 64
          (gfx-ref g raster cull-mode) 0 (gfx-ref g raster front-face) 1
          (gfx-ref g raster polygon-mode-front) 0 (gfx-ref g raster depth-clip) 1
          (gfx-ref g depth-bias enable) 0
          (gfx-ref g stencil-face 0 reference) 5 (gfx-ref g stencil-face 1 reference) 5
          (gfx-ref g blend-constant r) 0.0 (gfx-ref g blend-constant g) 0.0
          (gfx-ref g blend-constant b) 0.0 (gfx-ref g blend-constant a) 1.0)
    (let ((enc 1))
      (check "mtl dyn draw 1 emits vp|sc|raster|stencil|blend"
             (present-emit-dynamic-state p a enc g)
             (logior +present-dyn-vp+ +present-dyn-sc+ +present-dyn-raster+ +present-dyn-stencil+ +present-dyn-blend+))
      (check "mtl dyn draw 2 identical emits 0"
             (present-emit-dynamic-state p a enc g)
             0)
      (setf (gfx-ref g viewport 0 width) 32.0)
      (check "mtl dyn draw 3 viewport only"
             (present-emit-dynamic-state p a enc g)
             +present-dyn-vp+)
      (setf (gfx-ref g stencil-face 0 reference) 9)
      (check "mtl dyn draw 4 stencil only"
             (present-emit-dynamic-state p a enc g)
             +present-dyn-stencil+)
      (check "mtl dyn-draws = 4" (pr-dyn-draws p) 4)
      (check "mtl dyn-emitted = 7" (pr-dyn-emitted p) 7)
      (check "mtl dyn-skipped = 17" (pr-dyn-skipped p) 17)
      ;; Shared dynamic-state dirty hint (present-dyn-hint-set/reset) parity checks (silent on pass)
      (setf (pr-viewport-set p) 0 (pr-scissor-set p) 0 (pr-raster-set p) 0
            (pr-fill-set p) 0 (pr-stencil-ref-set p) 0 (pr-blend-const-set p) 0 (pr-bias-set p) 0)
      (present-dyn-hint-set 0)
      (let ((h0 (present-emit-dynamic-state p a enc g)))
        (unless (and (/= (logand h0 +present-dyn-vp+) 0)
                     (/= (logand h0 +present-dyn-sc+) 0)
                     (= (present-dyn-hint-get) +present-dyn-all+))
          (error "mtl_opt_parity: dyn-hint=0 on fresh pass must emit vp+sc (got ~X)" h0)))
      ;; Mutate non-hinted viewport with hint=0 -> skipped; next unhinted draw emits vp
      (setf (gfx-ref g viewport 0 width) 48.0)
      (present-dyn-hint-set 0)
      (let ((h1 (present-emit-dynamic-state p a enc g)))
        (unless (and (= h1 0) (= (present-dyn-hint-get) +present-dyn-all+))
          (error "mtl_opt_parity: dyn-hint=0 fast skip failed (got ~X)" h1)))
      (let ((h1b (present-emit-dynamic-state p a enc g)))
        (unless (= h1b +present-dyn-vp+)
          (error "mtl_opt_parity: unhinted draw after hint=0 did not emit vp (got ~X)" h1b)))
      ;; Mutate scissor + blend with hint=+present-dyn-sc+ -> only scissor emitted; next unhinted emits blend
      (setf (gfx-ref g scissor 0 x) 4 (gfx-ref g scissor 0 width) 32
            (gfx-ref g blend-constant r) 0.5)
      (present-dyn-hint-set +present-dyn-sc+)
      (let ((h2 (present-emit-dynamic-state p a enc g)))
        (unless (= h2 +present-dyn-sc+)
          (error "mtl_opt_parity: dyn-hint sc-only emit failed (got ~X)" h2)))
      (let ((h2b (present-emit-dynamic-state p a enc g)))
        (unless (= h2b +present-dyn-blend+)
          (error "mtl_opt_parity: unhinted draw after sc-hint did not emit blend (got ~X)" h2b)))
      ;; MED 6 + HIGH 3: with bias disabled and hint=0, depth-clip/bias block is skipped;
      ;; hinting +present-dyn-raster+ emits mutated depth-clip/depth-bias.
      (setf (gfx-ref g depth-bias enable) 0
            (gfx-ref g raster depth-clip) 0)
      (present-dyn-hint-set 0)
      (let ((h3 (present-emit-dynamic-state p a enc g)))
        (unless (= h3 0)
          (error "mtl_opt_parity: hint=0 with bias disabled should skip depth-clip block (got ~X)" h3)))
      (present-dyn-hint-set +present-dyn-raster+)
      (let ((h3b (present-emit-dynamic-state p a enc g)))
        (unless (/= (logand h3b +present-dyn-depth+) 0)
          (error "mtl_opt_parity: raster hint did not emit mutated depth-clip (got ~X)" h3b)))
      (setf (gfx-ref g depth-bias enable) 1 (gfx-ref g depth-bias constant) 2.0)
      (present-dyn-hint-set +present-dyn-raster+)
      (let ((h3c (present-emit-dynamic-state p a enc g)))
        (unless (/= (logand h3c +present-dyn-depth+) 0)
          (error "mtl_opt_parity: raster hint did not emit mutated depth-bias (got ~X)" h3c)))
      ;; A clear keeps the pass viewport but resets the other six flags and the dynamic hint.
      (let ((orig-pl (symbol-function 'present-pipeline))
            (orig-ds (symbol-function 'present-depth-stencil))
            (orig-vp (symbol-function 'mtl-emit-viewport))
            (vp-calls nil)
            (orig-usz (pr-upload-size p))
            (orig-up (pr-upload p)))
        (unwind-protect
            (progn
              (setf (symbol-function 'present-pipeline) (lambda (p0 g0) (declare (ignore p0 g0)) 1)
                    (symbol-function 'present-depth-stencil) (lambda (p0 g0) (declare (ignore p0 g0)) 1)
                    (pr-pass-width p) 64 (pr-pass-height p) 64 (pr-enc p) enc
                    (pr-upload-size p) 4096 (pr-upload p) 0)
              (present-dyn-hint-set 0)
              (present-clear-draw p g 0 #xF 0 0 1 0 0 64 64)
              (unless (and (= (pr-scissor-set p) 0)
                           (= (pr-raster-set p) 0) (= (pr-fill-set p) 0)
                           (= (pr-stencil-ref-set p) 0) (= (pr-blend-const-set p) 0)
                           (= (pr-bias-set p) 0) (= (present-dyn-hint-get) +present-dyn-all+))
                (error "mtl_opt_parity: present-clear-draw did not reset dynamic-state cache flags"))
              ;; Observe actual emissions on the first raster draw, even with no viewport hint.
              (setf (symbol-function 'mtl-emit-viewport)
                    (lambda (arena encoder x y w h near far)
                      (push (list encoder x y w h near far) vp-calls)
                      (funcall orig-vp arena encoder x y w h near far))
                    (gfx-ref g viewport 0 width) 64.0)
              (present-dyn-hint-set 0)
              (present-emit-dynamic-state p a enc g)
              (when vp-calls
                (error "mtl_opt_parity: redundant viewport after clear: ~S" vp-calls))
              (present-clear-draw p g 0 #xF 0 0 1 0 0 64 64)
              (setf vp-calls nil
                    (gfx-ref g viewport 0 x) 2.0 (gfx-ref g viewport 0 y) 3.0
                    (gfx-ref g viewport 0 width) 48.0 (gfx-ref g viewport 0 height) 32.0
                    (gfx-ref g viewport 0 min-depth) 0.25 (gfx-ref g viewport 0 max-depth) 0.75)
              (present-dyn-hint-set 0)
              (present-emit-dynamic-state p a enc g)
              (unless (equal vp-calls (list (list enc 2.0 3.0 48.0 32.0 0.25 0.75)))
                (error "mtl_opt_parity: expected one changed viewport after clear, got ~S" vp-calls)))
          (setf (symbol-function 'mtl-emit-viewport) orig-vp
                (symbol-function 'present-pipeline) orig-pl
                (symbol-function 'present-depth-stencil) orig-ds
                (pr-upload-size p) orig-usz
                (pr-upload p) orig-up))))

    ;; 3. Partial dirty-band texture upload on Metal via shared texcache-dirty-row-band
    (texcache-reset)
    (let* ((base #x10000000)
           (size (* 8 1024 1024))
           (strip (* 32 (ash 512 4)))
           (slot (texcache-find base #x18116 2048 4096 1 1 1 4 0 size)))
      (texcache-set-image slot 11)
      (texcache-uploaded slot)
      (texcache-clear-dirty slot)
      (texcache-mark-dirty-range (+ base (* 4 strip) #x1000) #x1000)
      (multiple-value-bind (y0 bh)
          (present-texture-upload-band slot base size 4096 1 2048 4 0 1 2048 4096 1 0 0)
        (check "mtl bl strip-4 dirty band" (list y0 bh) '(512 128)))
      ;; Padding-only write on 200-row texture yields empty (0 0)
      (texcache-mark-dirty-range (+ base (* 2 strip)) 4096)
      (multiple-value-bind (y0 bh)
          (present-texture-upload-band slot base (* 3 strip) 200 1 2048 4 0 1 2048 200 1 0 0)
        (check "mtl bl padding-only dirty band" (list y0 bh) '(0 0))))

    (texcache-reset)
    (let* ((base #x20000000)
           (size (* 512 4096))
           (slot (texcache-find base #x18117 1024 512 1 1 0 0 4096 size)))
      (texcache-set-image slot 12)
      (texcache-uploaded slot)
      (texcache-clear-dirty slot)
      (texcache-mark-dirty-range (+ base (* 10 4096) 4095) (+ 4096 2))
      (multiple-value-bind (y0 bh)
          (present-texture-upload-band slot base size 512 0 4096 0 4096 1 1024 512 4 0 0)
        (check "mtl pitch rows 10..12 dirty band" (list y0 bh) '(10 3))))

    ;; 4. Covered zombie dirty RT eviction on full clear (Metal parity)
    (rtcache-reset)
    (let ((g (make-gfx)))
      (rtcache-record 1 101 1 #x40000000 256 256 #x13 #x13 0 512 0 #x20000 1)
      (rtcache-record 2 102 1 #x40002000 64 64 #x13 #x13 0 128 0 #x2000 1)
      (rtcache-mark-dirty 102)
      (rtcache-record 3 103 1 #x4001E000 64 64 #x13 #x13 0 128 0 #x4000 1)
      (rtcache-mark-dirty 103)
      (check "mtl bounded cleared-span preserves uncleared slice" (rtcache-evict-covered g 101 #x2000 2) 0)
      (check "mtl full clear evicts 100%-contained zombie RT" (rtcache-evict-covered g 101 0 2) 1)
      (check "mtl zombie RT cleared" (aref (rtc-image *rtcache*) 2) 0)
      (check "mtl partial-overlap RT preserved" (aref (rtc-image *rtcache*) 3) 103)
      (setf (gfx-ref g clear write-mask) #xF
            (gfx-ref g clear stencil-mask) #xFF)
      (check "mtl full depth-only clear ok" (rtcache-full-depth-clear-p g 2 0 0 0 256 256 256 256) 1)
      (check "mtl depth-only clear on D24S8 refused" (rtcache-full-depth-clear-p g 2 1 0 0 256 256 256 256) 0)
      (check "mtl scissored color clear refused" (rtcache-full-color-clear-p g 8 0 248 256 256 256) 0)
      (multiple-value-bind (rw rh) (rtcache-dims 101)
        (check "mtl 128x128 clear on 256x256 RT refused"
               (list (rtcache-full-color-clear-p g 0 0 128 128 rw rh)
                     (rtcache-full-depth-clear-p g 2 0 0 0 128 128 rw rh))
               '(0 0))))

    ;; 5. Metal present-wpg tracking & close cleanup parity (silent on pass)
    (present-wpg-set-tracked 1)
    (let ((tok (present-wpg-arm-and-now #x500000 256)))
      (unless (and (/= tok 0) (= (present-wpg-written-since-p #x500000 256 tok) 0))
        (error "mtl_opt_parity: (5) initial present-wpg state unexpected (tok=~D)" tok))
      (present-wpg-mark-range #x500000 256)
      (unless (= (present-wpg-written-since-p #x500000 256 tok) 1)
        (error "mtl_opt_parity: (5) present-wpg-mark-range did not invalidate"))
      (unless (= (present-wpg-written-since-p #x502000 256 tok) 0)
        (error "mtl_opt_parity: (5) unrelated page falsely marked written")))
    (present-wpg-set-hw 0)
    (unless (= (present-wpg-tracked-p) 0)
      (error "mtl_opt_parity: (5) present-wpg-set-hw 0 did not clear tracked"))

    ;; 5b. Metal wmem-watch partial-band upload parity (silent on pass, UNVERIFIED on Apple Silicon HW)
    (let ((orig-span (symbol-function 'present-wpg-guest-dirty-span))
          (orig-clk (symbol-function 'present-wpg-hw-clock))
          (orig-arm (symbol-function 'present-wpg-arm-and-now))
          (orig-hw (pwpg-hw *present-wpg*)))
      (unwind-protect
           (progn
             (texcache-reset)
             (let* ((base #x21000000)
                    (size (* 16 4096)) ; 16 rows x 4096B pitch (16 pages)
                    (slot (texcache-find base #x18117 1024 16 1 1 0 0 4096 size)))
               (texcache-set-image slot 13)
               (texcache-uploaded slot)
               (texcache-clear-dirty slot)
               (texcache-set-watch-seen slot 5)
               (setf (pwpg-hw *present-wpg*) 1
                     (symbol-function 'present-wpg-hw-clock) (lambda () 9)
                     (symbol-function 'present-wpg-arm-and-now)
                     (lambda (addr bytes) (declare (ignore addr bytes)) 14)
                     (symbol-function 'present-wpg-guest-dirty-span)
                     (lambda (addr bytes wseen)
                       (declare (ignore addr bytes wseen))
                       (values (+ base (* 4 4096)) (+ base (* 5 4096)) 1 16)))
               ;; Pre-read contract: caller invokes texcache-wmem-prepare-upload BEFORE staging guest RAM,
               ;; unioning partial RT band [row 1..2) + CPU-dirty page [row 4..5) -> [row 1..5), then passes ws=min(9,14)=9
               (texcache-mark-dirty-range (+ base 4096) 4096)
               (let ((ws (texcache-wmem-prepare-upload slot base size t)))
                 (multiple-value-bind (y0 bh)
                     (present-texture-upload-band slot base size 16 0 4096 0 4096 1 1024 16 4 0 ws)
                   (unless (and (= y0 1) (= bh 4) (= (texcache-watch-seen slot) 9))
                     (error "mtl_opt_parity: (5b) wmem partial union failed (y0=~D bh=~D ws=~D)"
                            y0 bh (texcache-watch-seen slot)))))))
        (setf (pwpg-hw *present-wpg*) orig-hw
              (symbol-function 'present-wpg-guest-dirty-span) orig-span
              (symbol-function 'present-wpg-hw-clock) orig-clk
              (symbol-function 'present-wpg-arm-and-now) orig-arm)))

    (present-close)

    ;; Metal AIR [[early_fragment_tests]] (UNVERIFIED on Apple Silicon HW): emitted iff early-z=1 and no kill/depth
    (let ((f (make-shade-iface))
          (sh (isa.air:make-air-shader)))
      (shade-iface-reset f (gfx-code shade-stage fragment))
      (setf (sif-early-z f) 1 (sif-out-used f) 1)
      (shade-iface-output f 0 (gfx-code shade-slot color) 0)
      (isa.air:ais-begin-fragment sh f)
      (isa.air::ais-out-slot sh f 0 (isa.air::ais-undef sh isa.air::+aty-v4f32+))
      (let ((n (isa.air:ais-finish sh)))
        (check "mtl early-z compiled" (> n 0) t)
        (check "mtl early-z flag set" (isa.air::ash-early-z sh) 1)
        (check "mtl early-z no kill" (isa.air::ash-has-kill sh) 0))
      (isa.air:ais-begin-fragment sh f)
      (isa.air:ais-kill sh)
      (isa.air::ais-out-slot sh f 0 (isa.air::ais-undef sh isa.air::+aty-v4f32+))
      (let ((n (isa.air:ais-finish sh)))
        (check "mtl early-z kill compiled" (> n 0) t)
        (check "mtl early-z kill flag" (isa.air::ash-has-kill sh) 1)))

    ;; Feedback snapshot epoch parity (ScarletNX #2092/#2137):
    ;; 1) non-feedback gen is odd and tracks rtcache-mark-dirty;
    ;; 2) feedback gen is even and stays fixed across writes without a texture barrier;
    ;; 3) rtcache-texture-barrier advances feedback gen for next capture.
    (let ((g0 (present-mtl-rt-snap-gen 101 nil))
          (f0 (present-mtl-rt-snap-gen 101 t)))
      (check "fb snap non-fb odd" (logand g0 1) 1)
      (check "fb snap fb even" (logand f0 1) 0)
      (check "fb snap distinct" (/= g0 f0) t)
      (rtcache-mark-dirty 101)
      (check "fb snap non-fb advances on write" (/= (present-mtl-rt-snap-gen 101 nil) g0) t)
      (check "fb snap fb fixed without barrier" (present-mtl-rt-snap-gen 101 t) f0)
      (rtcache-texture-barrier)
      (check "fb snap fb advances on texture barrier" (/= (present-mtl-rt-snap-gen 101 t) f0) t))

    (format t "PASS: mtl_opt_parity~%")))

(mtl-opt-parity-main)
