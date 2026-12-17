;;;; raster.lisp - Vulkan compute rasterizer backend: local memory image, upload blocks, SPIR-V pipelines, dispatches, readback, and picture hashes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Provides the PRESENT-RASTER-* compute primitives over Vulkan (host-vkp-raster-*) used by
;;;; host-neutral SX rasterizers: sxspr.lisp (PS1 psx-spans) and src/present/gsvk.lisp (PS2 GS).
;;;;
;;;; The memory is an R16_UINT image (the PS1's halfwords) or R32_UINT image (the GS's words,
;;;; PRESENT-RASTER-MEMORY with 32): a run opens one. A barrier follows each dispatch
;;;; (PRESENT-RASTER-DISPATCH), so a dispatch sees all that the ones before it wrote.

(in-package :present)

(defconstant +raster-param-bytes+ 512)
(defconstant +vkr-recs-total+ 16777216 "16 MiB dedicated batch records/states buffer (2 x 8 MiB in-flight slots)")
(defconstant +vkr-recs-slot+   8388608 "8 MiB per in-flight slot in recs buffer")
(defconstant +vkr-recs-a+      6291456 "6 MiB primitive records sub-ring per slot")
(defconstant +vkr-recs-b+      2097152 "2 MiB state blocks sub-ring per slot")

(declaim (type u8 *vkr-memory* *vkr-bits* *vkr-recs-open* *vkr-last-pass*
                  *vkr-dirty-compute* *vkr-dirty-transfer* *vkr-readers*)
         (type u32 *vkr-recs-epoch* *vkr-recs-a-pos* *vkr-recs-b-pos* *vkr-recs-a-end* *vkr-recs-b-end*
               *vkr-npipes* *vkr-barriers-visible* *vkr-barriers-wait* *vkr-barriers-elided*)
         (type u64 *vkr-dispatches*)
         (type (simple-array u64 (64)) *vkr-pipe-handles*)
         (type (simple-array u8 (64)) *vkr-pipe-pass*)
         (type (simple-array u32 (256)) *vkr-run-starts* *vkr-run-counts*))
(defparameter *vkr-memory* 0)
(defparameter *vkr-bits* 16)
(defparameter *vkr-recs-open* 0)
(defparameter *vkr-last-pass* 0 "PR 10 last raster pass: 0 :none, 1 rect-copy, 2 draws, 3 picture, 4 pull")
(defparameter *vkr-dirty-compute* 0 "PR 10 stage mask (1 compute, 2 transfer) of writes not yet visible to COMPUTE")
(defparameter *vkr-dirty-transfer* 0 "PR 10 stage mask (1 compute, 2 transfer) of writes not yet visible to TRANSFER")
(defparameter *vkr-readers* 0 "PR 10 stage mask (1 compute, 2 transfer) of readers pending WAR before next write")
(defparameter *vkr-recs-epoch* #xFFFFFFFF)
(defparameter *vkr-recs-a-pos* 0)
(defparameter *vkr-recs-b-pos* 0)
(defparameter *vkr-recs-a-end* 0)
(defparameter *vkr-recs-b-end* 0)
(defparameter *vkr-npipes* 0)
(defparameter *vkr-barriers-visible* 0 "PR 10 memory visibility barriers emitted")
(defparameter *vkr-barriers-wait* 0 "PR 10 execution-only (:wait) barriers emitted (0 memory barriers)")
(defparameter *vkr-barriers-elided* 0 "PR 10 redundant barriers elided by bufplan-barrier")
(defparameter *vkr-dispatches* 0)
(defvar *vkr-pipe-handles* (make-array 64 :element-type 'u64 :initial-element 0))
(defvar *vkr-pipe-pass* (make-array 64 :element-type 'u8 :initial-element 2))
(defvar *vkr-run-starts* (make-array 256 :element-type 'u32 :initial-element 0))
(defvar *vkr-run-counts* (make-array 256 :element-type 'u32 :initial-element 0))

;;; ---- Vulkan buffer plan: PR 6 written-in-place/memory windows & PR 7 readbacks/present ----------
;;; Measured on AMD Radeon RX 6700 XT (RADV NAVI22, PCIe 4.0 x16, 12 GiB ReBAR, DDR5):
;;;   CPU seq write: system 8000, host-cached 17300, host-wc 37600, device-mapped 44000 fs/B;
;;;   GPU read: host-cached 35500 (28.2 GB/s), host-wc 35200 (28.4 GB/s), device-mapped 1800 (564 GB/s);
;;;   CopyImageToBuffer -> host-cached: 43300 fs/B (23.1 GB/s), gpu-region 500e6 fs/run (0.51 us/run),
;;;   gpu-submit 40e9 fs (39.6 us), stall-fence 41e9 fs (41.0 us).

(define-buffer-host :vk-pages
  :memories ((:device :where :device :cpu :none :gpu :local)
             (:device-mapped :where :device :cpu :wc :gpu :local :limit 268435456 :when :vram-visible)
             (:host-wc :where :host :cpu :wc :gpu :remote)
             (:host-cached :where :host :cpu :cached :gpu :remote)
             (:system :where :host :cpu :cached :gpu :none))
  :rates (((:cpu :read :system) 8000) ((:cpu :write :system) 8000)
          ((:cpu :read :host-cached) 8100) ((:cpu :write :host-cached) 17300)
          ((:cpu :write :host-wc) 37600) ((:cpu :write :device-mapped) 44000)
          ((:cpu :read :cached) 8100) ((:cpu :hash) 400000)
          ((:gpu :read :host-cached) 35500) ((:gpu :read :host-wc) 35200) ((:gpu :read :device-mapped) 1800)
          ((:gpu :copy :host-cached) 43300) ((:gpu :region) 500000000) ((:gpu :submit) 40000000000)
          ((:gpu :blit) 4000) ((:stall :fence) 41000000000) ((:call :ffi) 5000000))
  :classes (:upload-cached :vram-visible :present-direct :frame-dump)
  :engines ((:cpu-copy) (:gpu-copy) (:gpu-compute))
  :barrier-today :visible
  :in-flight 2)
(define-buffer :vk-pages gsm-mem :memory :system :writer :cpu :ring 1)
(define-buffer :vk-pages raster :memory :device :writer :gpu :ring 1)
(define-buffer :vk-pages show :memory :device :writer :gpu :ring 2 :layouts (((:rgba8 :optimal))))
(define-buffer :vk-pages upload :memory (:if :upload-cached :host-cached :host-wc) :writer :cpu :ring 2 :writes :seq
  :cpu-reads ((:tail-word :kind :value :bytes 8
                          :terms (((:cpu :read :mem) :bytes 1) ((:call :ffi) :n 1))
                          :shadow (((:cpu :write :system) :bytes 1)))))
(define-buffer :vk-pages wb :memory :host-cached :writer :gpu :ring 2 :layouts (((:rgba8 :linear))))
(define-buffer :vk-pages gv-buf :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :vk-pages gv-xrec :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :vk-pages gv-xrow :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :vk-pages gv-recs :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :vk-pages gv-states :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :vk-pages recs :memory (:any-of :host-cached :host-wc :device-mapped) :writer :cpu :ring 2
  :writes :seq :bytes 2228224 :size 16777216
  :access (((:cpu :write :mem) :bytes 1) ((:gpu :read :mem) :bytes 64)))
(define-buffer-copy :vk-pages gs-pages-up :from gsm-mem :to upload :bytes (8192 4194304)
  :options ((:put32 :engine :cpu-copy
                    :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :words 1)))
            (:put-span :engine :cpu-copy
                       :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1))))
  :today :put32)
(define-buffer-copy :vk-pages gs-pages-back :from wb :to gsm-mem :bytes (8192 4194304)
  :options ((:get :engine :cpu-copy
                  :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :words 1)))
            (:get-span :engine :cpu-copy :available t
                       :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1))))
  :today :get)
;; PR 6: written-in-place transfer queue and batch records/states
(define-buffer-copy :vk-pages gs-queue-up :from gv-buf :to upload :bytes (8 2097152)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
(define-buffer-copy :vk-pages gs-xrec-up :from gv-xrec :to upload :bytes (64 262144)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
(define-buffer-copy :vk-pages gs-xrow-up :from gv-xrow :to upload :bytes (4 262144)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
(define-buffer-copy :vk-pages gs-recs-up :from gv-recs :to recs :bytes (208 2228224)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
(define-buffer-copy :vk-pages gs-states-up :from gv-states :to recs :bytes (256 262144)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
;; PR 7: sparse pull by runs, deferred hash at retire, direct 1-blit present, headless dump readback elision
(define-buffer-copy :vk-pages gs-pull :from raster :to wb :bytes (8192 4194304)
  :options ((:span :engine :gpu-copy :moves :span
                   :terms (((:gpu :copy :dst) :bytes 1) ((:gpu :region) :n 1) ((:gpu :submit) :n 1)))
            (:runs :engine :gpu-copy :moves :dirty
                   :terms (((:gpu :copy :dst) :bytes 1) ((:gpu :region) :runs 1) ((:gpu :submit) :n 1))))
  :today :span)
(define-buffer-flow :vk-pages gs-hash :from wb :bytes 1146880
  :consumers ((:hash :latency-ok 2
                     :options ((:now :via :in-place :layouts ((:rgba8 :linear))
                                     :terms (((:cpu :read :cached) :bytes 1) ((:cpu :hash) :bytes 1)
                                             ((:stall :fence) :n 1)))
                               (:at-retire :via :in-place :defer t :layouts ((:rgba8 :linear))
                                           :terms (((:cpu :read :cached) :bytes 1) ((:cpu :hash) :bytes 1))))))
  :today ((:now ((:cpu :read :cached) :bytes 1) ((:cpu :hash) :bytes 1) ((:stall :fence) :n 1))))
(define-buffer-flow :vk-pages gs-show :from show :bytes 1146880
  :consumers ((:screen
               :options ((:copied :via :copy :layouts ((:rgba8 :optimal)) :terms (((:gpu :blit) :bytes 2)))
                         (:direct :via :copy :layouts ((:rgba8 :optimal)) :when :present-direct
                                  :terms (((:gpu :blit) :bytes 1))))))
  :today ((:copied ((:gpu :blit) :bytes 2))))
(define-buffer-flow :vk-pages gs-dump :from show :bytes 1146880
  :consumers ((:dump :when :frame-dump
               :options ((:readback :via :copy :layouts ((:rgba8 :optimal))
                                    :terms (((:gpu :copy :host-cached) :bytes 1) ((:stall :fence) :n 1))))))
  :today ((:readback ((:gpu :copy :host-cached) :bytes 1) ((:stall :fence) :n 1))))
;; PR 10: passes for hazard-driven Vulkan pipeline barriers (bufplan-barrier)
(define-buffer-pass :vk-pages rect-copy :reads (upload) :writes ((raster :region)))
(define-buffer-pass :vk-pages draws :reads (raster upload recs) :writes ((raster :region)))
(define-buffer-pass :vk-pages picture :reads (raster upload) :writes ((show :region)))
(define-buffer-pass :vk-pages pull :reads (raster) :writes (wb))
(define-buffer-pass :vk-pages hash :agent :cpu :reads (wb))

(defun present-vk-sync-plan ()
  "sync :vk-pages classes from the Vulkan device layer and apply gs-show / gs-dump plan choices"
  (bufplan-set-class :vk-pages :upload-cached (host-vkp-upload-cached))
  (bufplan-set-class :vk-pages :vram-visible (host-vkp-vram-visible))
  (bufplan-set-class :vk-pages :present-direct (host-vkp-present-direct))
  (bufplan-set-class :vk-pages :frame-dump (host-vkp-frame-dump))
  (bufplan-case (:vk-pages gs-show :screen)
    (:direct (host-vkp-set-present-direct 1))
    (:copied (host-vkp-set-present-direct 0))
    (:today  (host-vkp-set-present-direct 0)))
  (bufplan-case (:vk-pages gs-dump :dump)
    (:readback (host-vkp-set-frame-dump 1))
    (:inactive (host-vkp-set-frame-dump 0))
    (:today    (host-vkp-set-frame-dump 1)))
  nil)

;;; ---- pipelines and memory ------------------------------------------------------------------------

(defun vkr-barrier-code (prev next)
  "PR 10: map (bufplan-barrier (:vk-pages PREV NEXT)) to 0 :none, 1 :wait, 2 :visible, 3 :host"
  (declare (type u8 prev next))
  (macrolet ((bk (a b)
               (ecase (macroexpand (list 'bufplan-barrier (list :vk-pages a b)))
                 (:none 0) (:wait 1) (:visible 2) (:host 3))))
    (cond ((= prev 0) 0)
          ((= prev 1) (cond ((= next 1) (bk rect-copy rect-copy))
                            ((= next 2) (bk rect-copy draws))
                            ((= next 3) (bk rect-copy picture))
                            ((= next 4) (bk rect-copy pull))
                            (t (bk rect-copy hash))))
          ((= prev 2) (cond ((= next 1) (bk draws rect-copy))
                            ((= next 2) (bk draws draws))
                            ((= next 3) (bk draws picture))
                            ((= next 4) (bk draws pull))
                            (t (bk draws hash))))
          ((= prev 3) (cond ((= next 1) (bk picture rect-copy))
                            ((= next 2) (bk picture draws))
                            ((= next 3) (bk picture picture))
                            ((= next 4) (bk picture pull))
                            (t (bk picture hash))))
          ((= prev 4) (cond ((= next 1) (bk pull rect-copy))
                            ((= next 2) (bk pull draws))
                            ((= next 3) (bk pull picture))
                            ((= next 4) (bk pull pull))
                            (t (bk pull hash))))
          (t 0))))

(defun vkr-pass-stage (pass)
  "1 COMPUTE_SHADER_BIT for draws/picture, 2 TRANSFER_BIT for rect-copy/pull"
  (declare (type u8 pass))
  (if (or (= pass 1) (= pass 4)) 2 1))

(defun vkr-sync-clear ()
  "PR 10: clear pending hazard masks after a host fence wait (vkWaitForFences retires all prior GPU work)"
  (setq *vkr-last-pass* 0 *vkr-dirty-compute* 0 *vkr-dirty-transfer* 0 *vkr-readers* 0)
  nil)

(defun vkr-emit-pre-barrier (next-pass)
  "PR 10: emit exact Vulkan pipeline barrier derived from (bufplan-barrier (:vk-pages *vkr-last-pass* NEXT-PASS))
   combined with Vulkan's per-stage memory-visibility masks (*vkr-dirty-compute*, *vkr-dirty-transfer*) and
   pending WAR reader mask (*vkr-readers*), then record NEXT-PASS's stage effects"
  (declare (type u8 next-pass))
  (let* ((prev *vkr-last-pass*)
         (dst (vkr-pass-stage next-pass))
         (writer (if (or (= next-pass 1) (= next-pass 2)) 1 0))
         (bk (vkr-barrier-code prev next-pass))
         (need-vis (if (= dst 1) *vkr-dirty-compute* *vkr-dirty-transfer*)))
    (declare (type u8 prev dst writer bk need-vis))
    (cond
      ((/= need-vis 0)
       (let ((src (logior need-vis (if (= writer 1) *vkr-readers* 0))))
         (declare (type u8 src))
         (host-vkp-raster-barrier 2 src dst)
         (setq *vkr-barriers-visible* (+ *vkr-barriers-visible* 1)))
       (if (= dst 1) (setq *vkr-dirty-compute* 0) (setq *vkr-dirty-transfer* 0))
       (when (= writer 1) (setq *vkr-readers* 0)))
      ((or (= bk 1) (and (= writer 1) (/= *vkr-readers* 0)))
       (let ((src (if (/= *vkr-readers* 0) *vkr-readers* (vkr-pass-stage prev))))
         (declare (type u8 src))
         (host-vkp-raster-barrier 1 src dst)
         (setq *vkr-barriers-wait* (+ *vkr-barriers-wait* 1)))
       (setq *vkr-readers* 0))
      (t
       (when (/= prev 0)
         (setq *vkr-barriers-elided* (+ *vkr-barriers-elided* 1)))))
    (cond
      ((= next-pass 1)
       (setq *vkr-dirty-compute* (logior *vkr-dirty-compute* 2)
             *vkr-dirty-transfer* (logior *vkr-dirty-transfer* 2)))
      ((= next-pass 2)
       (setq *vkr-dirty-compute* (logior *vkr-dirty-compute* 1)
             *vkr-dirty-transfer* (logior *vkr-dirty-transfer* 1)))
      ((= next-pass 3)
       (setq *vkr-readers* (logior *vkr-readers* 1)))
      ((= next-pass 4)
       (setq *vkr-readers* (logior *vkr-readers* 2))))
    (setq *vkr-last-pass* next-pass))
  nil)

(defun vkr-pipeline-pass (pipeline)
  "2 draws (writes raster) or 3 picture (writes show only) for PIPELINE"
  (declare (type u64 pipeline))
  (dotimes (i *vkr-npipes* 2)
    (when (= (aref *vkr-pipe-handles* i) pipeline)
      (return (aref *vkr-pipe-pass* i)))))

(defun present-raster-module-pipeline ()
  "the compute pipeline of the shader just built in *PRESENT-SPV* (SX-BEGIN ... SX-END) -> its handle, 0
   when the module is incomplete (a section full, an id past SX's table) or the device refuses it"
  (let ((m *present-spv*) (words *present-spv-words*) (a *present-arena*) (p *present*)
        (pass (if (and (= *sx-wrote-out* 1) (= *sx-wrote-mem* 0)) 3 2)))
    (declare (type u8 pass))
    (let ((n (isa.spirv:spv-finish m words #x00010000)))
      (if (= n 0)
          0
          (let ((code (vk-alloc a "uint32_t" n)))
            (if (= (vka-overflow a) 1)
                (progn (vka-reset a) 0)
                (progn
                  (dotimes (i n)
                    (vk-set a "uint32_t" (vk-elt "uint32_t" code i) (aref words i)))
                  (let ((module (vk-emit-shader-module a (pr-device p) code (* 4 n))))
                    (vka-reset a)
                    (if (= module 0)
                        0
                        (let ((h (host-vkp-raster-pipeline module)))
                          (declare (type u64 h))
                          (when (and (/= h 0) (< *vkr-npipes* 64))
                            (setf (aref *vkr-pipe-handles* *vkr-npipes*) h
                                  (aref *vkr-pipe-pass* *vkr-npipes*) pass)
                            (setq *vkr-npipes* (+ *vkr-npipes* 1)))
                          h))))))))))

(defun present-raster-memory (width height bits)
  "the rasterizer's memory, WIDTH x HEIGHT texels of BITS (16 or 32) bits, powers of two -> 0, or -1
   without a presenter, -2 when the device layer does not make it (it says why)"
  (declare (type u32 width height bits))
  (cond ((= (pr-open *present*) 0) -1)
        ((/= (host-vkp-raster-open width height bits) 0) -2)
        (t
         (setq *sx-mem-w* width *sx-mem-h* height *sx-mem-bits* bits
               *vkr-memory* 1 *vkr-bits* bits
               *vkr-recs-open* 0 *vkr-recs-epoch* #xFFFFFFFF
               *vkr-last-pass* 0 *vkr-dirty-compute* 0 *vkr-dirty-transfer* 0 *vkr-readers* 0 *vkr-npipes* 0
               *vkr-barriers-visible* 0 *vkr-barriers-wait* 0 *vkr-barriers-elided* 0)
         (present-vk-sync-plan)
         (let ((kind (bufplan-memory-case (:vk-pages recs)
                       (:host-cached 0)
                       (:host-wc 1)
                       (:device-mapped 2))))
           (declare (type u32 kind))
           (when (= (host-vkp-recs-open +vkr-recs-total+ kind) 0)
             (setq *vkr-recs-open* 1
                   *vkr-recs-a-pos* 0
                   *vkr-recs-a-end* +vkr-recs-a+
                   *vkr-recs-b-pos* +vkr-recs-a+
                   *vkr-recs-b-end* +vkr-recs-slot+)))
         0)))

;;; ---- parameter blocks, bulk data, output, and dispatch -------------------------------------------

(defun present-raster-block ()
  "the next parameter block in the upload buffer -> its offset; the frame is flushed first when full"
  (let ((p *present*))
    (present-frame p)
    (when (or (>= (pr-upload p) (pr-upload-size p))
              (> (* 2 +raster-param-bytes+) (- (pr-upload-size p) (pr-upload p))))
      (present-flush p)
      (present-frame p))
    (let ((at (logand (+ (pr-upload p) (- +raster-param-bytes+ 1)) (lognot (- +raster-param-bytes+ 1)))))
      (setf (pr-upload p) (+ at +raster-param-bytes+))
      at)))

(defun present-raster-block-data (bytes)
  "a parameter block followed by BYTES of data in the same chunk of the upload buffer, within the range
   a shader reaches (HOST-VKP-RASTER-DATA-RANGE) -> the block's offset (data at 1024 bytes past it:
   PRESENT-RASTER-DATA-WORD), or #xFFFFFFFF when BYTES are more than that range holds (said). BYTES 0: the
   block alone, +RASTER-PARAM-BYTES+ of the space as PRESENT-RASTER-BLOCK's (its binding's 1024 bytes in the chunk)"
  (declare (type u32 bytes))
  (let* ((p *present*) (need (+ 1024 bytes +raster-param-bytes+))
         (range (let ((r (min (pr-upload-chunk p) (host-vkp-raster-data-range))))
                  (if (> r 1024) (- r 1024) r))))
    (when (> need range)
      (host-write-string "present: raster data of ") (host-write-udec bytes)
      (host-write-string " bytes with its block needs ") (host-write-udec need)
      (host-write-string " bytes of one upload chunk, of which a shader reaches ") (host-write-udec range)
      (host-write-string ": not drawn") (host-newline)
      (return-from present-raster-block-data #xFFFFFFFF))
    (when (and (= bytes 0) (/= (pr-cb p) 0))
      (let ((at (logand (+ (pr-upload p) (- +raster-param-bytes+ 1)) (lognot (- +raster-param-bytes+ 1)))))
        (when (and (<= (+ at need) (pr-upload-size p)) (<= (+ (present-upload-local p at) need) range))
          (setf (pr-upload p) (+ at +raster-param-bytes+))
          (return-from present-raster-block-data at))))
    (present-frame p)
    (present-upload-room p need)
    (let ((at (logand (+ (pr-upload p) (- +raster-param-bytes+ 1)) (lognot (- +raster-param-bytes+ 1)))))
      (when (or (> (+ at need) (pr-upload-size p)) (> (+ (present-upload-local p at) need) range))
        ;; the next chunk's start, or a new frame's when there is none: within the range either way
        (if (< (pr-upload-size p) (pr-upload-total p))
            (present-upload-chunk-at p (pr-upload-size p))
            (progn (present-flush p) (present-frame p)))
        (setq at (logand (+ (pr-upload p) (- +raster-param-bytes+ 1)) (lognot (- +raster-param-bytes+ 1)))))
      (setf (pr-upload p) (if (= bytes 0) (+ at +raster-param-bytes+) (+ at 1024 bytes)))
      at)))

(defun present-raster-data-word (at)
  "the index, among the words of its chunk (a shader's (UP K)), of the first data word of the block at AT"
  (declare (type u32 at))
  (floor (present-upload-local *present* (+ at 1024)) 4))

;;; ---- PR 6: written-in-place upload slices & dedicated recs buffer --------------------------------

(defmacro present-raster-xfer-in-place-p ()
  `(bufplan-copy-case (:vk-pages gs-queue-up 65536) (:span 0) (:in-place 1)))

(defmacro present-raster-recs-in-place-p ()
  `(if (and (= *vkr-recs-open* 1)
            (= (bufplan-copy-case (:vk-pages gs-recs-up 65536) (:span 0) (:in-place 1)) 1))
       1 0))

(defmacro present-raster-tail-shadow-p ()
  `(bufplan-read-case (:vk-pages upload :tail-word) (:in-place 0) (:shadow 1)))

(defun present-raster-up-alloc (bytes align)
  "reserve BYTES (ALIGN-byte aligned) in the active upload chunk within HOST-VKP-RASTER-DATA-RANGE -> offset or #xFFFFFFFF"
  (declare (type u32 bytes align))
  (let* ((p *present*)
         (a (max 4 align))
         (need (+ bytes a))
         (range (let ((r (min (pr-upload-chunk p) (host-vkp-raster-data-range))))
                  (if (> r 4096) (- r 4096) r))))
    (declare (type u32 a need range))
    (when (or (= (pr-open p) 0) (> need range))
      (return-from present-raster-up-alloc #xFFFFFFFF))
    (present-frame p)
    (present-upload-room p need)
    (let ((at (logand (+ (pr-upload p) (- a 1)) (lognot (- a 1))))
          (clim (if (> (pr-upload-size p) 4096) (- (pr-upload-size p) 4096) (pr-upload-size p))))
      (declare (type u32 at clim))
      (when (or (> (+ at bytes) clim) (> (+ (present-upload-local p at) bytes) range))
        (if (< (pr-upload-size p) (pr-upload-limit p))
            (present-upload-chunk-at p (pr-upload-size p))
            (progn (present-flush p) (present-frame p)))
        (setq at (logand (+ (pr-upload p) (- a 1)) (lognot (- a 1)))
              clim (if (> (pr-upload-size p) 4096) (- (pr-upload-size p) 4096) (pr-upload-size p)))
        (when (or (> (+ at bytes) clim) (> (+ (present-upload-local p at) bytes) range))
          (return-from present-raster-up-alloc #xFFFFFFFF)))
      (setf (pr-upload p) (+ at bytes))
      at)))

(defun present-raster-up-grow (at cur-bytes extra-bytes)
  "extend slice AT..AT+CUR-BYTES in place by EXTRA-BYTES if it is still at the upload tip -> 1 or 0"
  (declare (type u32 at cur-bytes extra-bytes))
  (let* ((p *present*)
         (range (let ((r (min (pr-upload-chunk p) (host-vkp-raster-data-range))))
                  (if (> r 4096) (- r 4096) r)))
         (clim (if (> (pr-upload-size p) 4096) (- (pr-upload-size p) 4096) (pr-upload-size p)))
         (new-end (+ at cur-bytes extra-bytes)))
    (declare (type u32 range clim new-end))
    (if (and (/= (pr-cb p) 0)
             (= (+ at cur-bytes) (pr-upload p))
             (<= new-end clim)
             (<= (+ (present-upload-local p at) cur-bytes extra-bytes) range))
        (progn (setf (pr-upload p) new-end) 1)
        0)))

(defun present-raster-up-shrink (at cur-bytes used-bytes)
  "rewind unused tail of upload slice AT..AT+CUR-BYTES back to USED-BYTES if it is still at the upload tip"
  (declare (type u32 at cur-bytes used-bytes))
  (let ((p *present*))
    (when (and (/= (pr-cb p) 0) (= (+ at cur-bytes) (pr-upload p)) (<= used-bytes cur-bytes))
      (setf (pr-upload p) (+ at used-bytes))))
  nil)

(defun present-raster-up-word (at)
  "u32 word index into binding 3 of upload byte offset AT"
  (declare (type u32 at))
  (ash (present-upload-local *present* at) -2))

(defun present-raster-up-same-chunk-p (a b)
  "1 when upload byte offsets A and B lie in the same upload chunk in order (A <= B)"
  (declare (type u32 a b))
  (let ((ch (pr-upload-chunk *present*)))
    (declare (type u32 ch))
    (if (and (<= a b) (= (floor a ch) (floor b ch))) 1 0)))

(defun present-raster-xfer-slice-cap ()
  "maximum 64-bit transfer words (including 2 guard words) for one written-in-place slice on Vulkan"
  524290)

(defun vkr-recs-sync ()
  (let ((p *present*))
    (present-frame p)
    (unless (= *vkr-recs-epoch* (pr-uploads p))
      (let* ((s (if (= (pr-in-flight p) 2) (pr-slot p) 0))
             (base (* s +vkr-recs-slot+)))
        (declare (type u32 s base))
        (setq *vkr-recs-epoch* (pr-uploads p)
              *vkr-recs-a-pos* base
              *vkr-recs-a-end* (+ base +vkr-recs-a+)
              *vkr-recs-b-pos* (+ base +vkr-recs-a+)
              *vkr-recs-b-end* (+ base +vkr-recs-slot+)))))
  nil)

(defun present-raster-recs-begin ()
  "ensure dedicated recs slot is synced for the active frame -> 1 or 0"
  (if (= *vkr-recs-open* 0)
      0
      (progn (vkr-recs-sync) 1)))

(defun present-raster-recs-room-p (rec-words state-words)
  "1 when the active recs slot has room for REC-WORDS u32s and STATE-WORDS u32s"
  (declare (type u32 rec-words state-words))
  (if (and (= *vkr-recs-open* 1)
           (<= (+ *vkr-recs-a-pos* (* 4 rec-words)) *vkr-recs-a-end*)
           (<= (+ *vkr-recs-b-pos* (* 4 state-words)) *vkr-recs-b-end*))
      1 0))

(defun present-raster-recs-flush ()
  "flush the active frame to rotate to the next recs buffer slot"
  (present-flush *present*)
  (present-frame *present*)
  (vkr-recs-sync)
  nil)

(defun present-raster-recs-alloc (words)
  "reserve WORDS u32s in the active recs sub-ring -> byte offset or #xFFFFFFFF"
  (declare (type u32 words))
  (let ((bytes (* 4 words)) (at *vkr-recs-a-pos*))
    (declare (type u32 bytes at))
    (if (> (+ at bytes) *vkr-recs-a-end*)
        #xFFFFFFFF
        (progn (setq *vkr-recs-a-pos* (+ at bytes)) at))))

(defun present-raster-recs-alloc-state (words)
  "reserve WORDS u32s in the active states sub-ring -> byte offset or #xFFFFFFFF"
  (declare (type u32 words))
  (let ((bytes (* 4 words)) (at *vkr-recs-b-pos*))
    (declare (type u32 bytes at))
    (if (> (+ at bytes) *vkr-recs-b-end*)
        #xFFFFFFFF
        (progn (setq *vkr-recs-b-pos* (+ at bytes)) at))))

(defmacro present-raster-recs-put32 (at v) `(host-vkp-recs-put32 ,at ,v))

(defun present-raster-recs-word (at)
  "u32 word index into binding 3 of recs byte offset AT"
  (declare (type u32 at))
  (ash at -2))

(defun present-raster-dispatch-recs (pipeline at w h)
  "dispatch PIPELINE over W x H invocations with parameter block AT and binding 3 = dedicated recs buffer"
  (declare (type u64 pipeline) (type u32 at w h))
  (let ((pass (vkr-pipeline-pass pipeline)))
    (declare (type u8 pass))
    (vkr-emit-pre-barrier pass)
    (host-vkp-put32 (+ at 12) (wrap 32 w))
    (host-vkp-put32 (+ at 16) (wrap 32 h))
    (host-vkp-raster-dispatch-recs pipeline at (floor (+ w 7) 8) (floor (+ h 7) 8))
    (setq *vkr-last-pass* pass
          *vkr-dispatches* (+ *vkr-dispatches* 1)))
  nil)

(defun present-raster-output (w h)
  "the output picture, W x H RGBA8, that a shader writes with SX-OUT-WRITE -> its image number, 0 on failure"
  (declare (type u32 w h))
  (host-vkp-raster-output w h))

(defun present-raster-dispatch (pipeline at w h)
  "PIPELINE over W x H invocations (8 x 8 a workgroup; parameters :W and :H set) with the block at AT"
  (declare (type u64 pipeline) (type u32 at w h))
  (let ((pass (vkr-pipeline-pass pipeline)))
    (declare (type u8 pass))
    (vkr-emit-pre-barrier pass)
    (host-vkp-put32 (+ at 12) (wrap 32 w))
    (host-vkp-put32 (+ at 16) (wrap 32 h))
    (host-vkp-raster-dispatch pipeline at (floor (+ w 7) 8) (floor (+ h 7) 8))
    (setq *vkr-last-pass* pass
          *vkr-dispatches* (+ *vkr-dispatches* 1)))
  nil)

;;; ---- upload, readback, and hashing ---------------------------------------------------------------

(defun present-raster-upload-begin (w h)
  "room for W x H texels in the upload buffer -> the offset to PUT16 (PUT32 in a 32-bit memory) them at
   (rows packed)"
  (declare (type u32 w h))
  (let* ((p *present*)
         (bytes64 (* (the u64 (if (= *vkr-bits* 32) 4 2)) (the u64 w) (the u64 h))))
    (declare (type u64 bytes64))
    (present-frame p)
    (when (<= (+ bytes64 16) (pr-upload-chunk p))
      (present-upload-room p (wrap 32 (+ bytes64 16))))
    (when (or (>= (pr-upload p) (pr-upload-size p))
              (> (+ bytes64 16) (- (pr-upload-size p) (pr-upload p))))
      (present-flush p)
      (present-frame p))
    (let ((at (logand (+ (pr-upload p) 15) (lognot 15))))
      (declare (type u32 at))
      (setf (pr-upload p) (wrap 32 (+ at bytes64)))
      at)))

(defun present-raster-upload (x y w h at)
  "the texels put at AT into the memory's rectangle (X, Y, W, H)"
  (declare (type u32 x y w h at))
  (when (= *vkr-memory* 1)
    (vkr-emit-pre-barrier 1)
    (host-vkp-raster-upload x y w h at)
    (setq *vkr-last-pass* 1))
  nil)

;; the presenter interface every GPU host gives (src/present/vdraster.lisp on the Voodoo,
;; src/present/amraster.lisp on amdgpu): upload/readback words, shader int64 support, diagnostics,
;; and picture hashing
(defmacro present-raster-int64-p () `(host-vkp-shader-int64))
(defun present-raster-module-failed (name)
  "say why shader NAME's SPIR-V module failed to build"
  (declare (type string name))
  (let ((m *present-spv*))
    (host-write-string "gsvk: the ") (host-write-string name)
    (host-write-string " shader was not built: its module has ")
    (host-write-udec (isa.spirv::spvm-code-n m)) (host-write-string " words of code, ")
    (host-write-udec (isa.spirv::spvm-types-n m)) (host-write-string " of types, ")
    (host-write-udec (isa.spirv::spvm-annot-n m)) (host-write-string " of decorations, overflow ")
    (host-write-udec (isa.spirv::spvm-overflow m)) (host-newline))
  nil)
(defmacro present-raster-put16 (at v) `(host-vkp-put16 ,at ,v))
(defmacro present-raster-put32 (at v) `(host-vkp-put32 ,at ,v))
(defmacro present-raster-put64 (at v) `(host-vkp-put64 ,at ,v))
(defmacro present-raster-up-get64 (at) `(host-vkp-up-get64 ,at))
(defmacro present-raster-put-words (at words from count) `(host-vkp-put-words ,at ,words ,from ,count))
(defun present-raster-put-span (at words from count)
  "copy COUNT 32-bit words from WORDS[FROM..] into the upload buffer at AT, via the plan of :vk-pages gs-pages-up"
  (declare (type u32 at from count) (type (simple-array (unsigned-byte 32) (262144)) words))
  (when (> count 0)
    (let ((bytes (wrap 64 (* (wrap 64 count) 4))))
      (declare (type u64 bytes))
      (bufplan-copy-case (:vk-pages gs-pages-up bytes)
        (:put32
         (dotimes (i count)
           (host-vkp-put32 (+ at (* i 4)) (aref words (+ from i))))
         (bufplan-count (:vk-pages gs-pages-up :put32) bytes))
        (:put-span
         (host-vkp-put-span at words from count)
         (bufplan-count (:vk-pages gs-pages-up :put-span) bytes)))))
  nil)
(defun present-raster-put-pages (at words from count)
  "copy COUNT 32-bit words of GS local memory (1048576 words) from WORDS[FROM..] into the upload buffer at AT,
   via the plan of :vk-pages gs-pages-up"
  (declare (type u32 at from count) (type (simple-array (unsigned-byte 32) (1048576)) words))
  (when (> count 0)
    (let ((bytes (wrap 64 (* (wrap 64 count) 4))))
      (declare (type u64 bytes))
      (bufplan-copy-case (:vk-pages gs-pages-up bytes)
        (:put32
         (dotimes (i count)
           (host-vkp-put32 (+ at (* i 4)) (aref words (+ from i))))
         (bufplan-count (:vk-pages gs-pages-up :put32) bytes))
        (:put-span
         (host-vkp-put-pages at words from count)
         (bufplan-count (:vk-pages gs-pages-up :put-span) bytes)))))
  nil)
(defmacro present-raster-put-span64 (at words from count) `(host-vkp-put-span64 ,at ,words ,from ,count))
(defmacro present-raster-get (at bytes) `(host-vkp-get ,at ,bytes))
(defun present-raster-get-span (at words from count)
  "copy COUNT 32-bit words from the write-back buffer at AT into WORDS[FROM..], via the plan of :vk-pages gs-pages-back"
  (declare (type u32 at from count) (type (simple-array (unsigned-byte 32) (1048576)) words))
  (when (> count 0)
    (let ((bytes (wrap 64 (* (wrap 64 count) 4))))
      (declare (type u64 bytes))
      (bufplan-copy-case (:vk-pages gs-pages-back bytes)
        (:get
         (dotimes (i count)
           (setf (aref words (+ from i)) (host-vkp-get (+ at (* i 4)) 4)))
         (bufplan-count (:vk-pages gs-pages-back :get) bytes))
        (:get-span
         (host-vkp-get-span at words from count)
         (bufplan-count (:vk-pages gs-pages-back :get-span) bytes)))))
  nil)
(defun present-raster-hash-rgb (image w h)
  "the 64-bit FNV-1a RGB hash of picture IMAGE (W x H), read back and waited for"
  (declare (type u32 image w h))
  (present-frame *present*)
  (if (/= (host-vkp-read-image image w h 0 4) 0)
      0
      (progn
        (present-flush *present*)
        (host-vkp-wait)
        (vkr-sync-clear)
        (host-vkp-hash-rgb 0 (* w h)))))
(defun present-raster-hash-later (image w h)
  "defer the FNV-1a RGB hash of picture IMAGE (W x H) until its frame finishes (gs-hash plan) -> 0, or -1"
  (declare (type u32 image w h))
  (bufplan-case (:vk-pages gs-hash :hash)
    (:at-retire
     (present-frame *present*)
     (host-vkp-hash-later image w h))
    (:now -1)
    (:today -1)))
(defun present-raster-hashes () (host-vkp-hashes))
(defun present-raster-hash-take () (host-vkp-hash-take))
(defun present-raster-hashes-settle ()
  "wait for every submitted frame so deferred hashes are ready"
  (present-flush *present*)
  (host-vkp-wait)
  (vkr-sync-clear)
  nil)

(defun present-raster-read (x y w h)
  "the memory's rectangle into the write-back buffer, rows packed, and wait ONLY for this submission's
   slot fence (host-vkp-wait-last) -> 0, or -1"
  (declare (type u32 x y w h))
  (present-frame *present*)
  (when (= *vkr-memory* 0)
    (return-from present-raster-read -1))
  (vkr-emit-pre-barrier 4)
  (if (/= (host-vkp-raster-read x y w h 0) 0)
      -1
      (progn
        (present-flush *present*)
        (host-vkp-wait-last)
        (vkr-sync-clear)
        0)))

(defun present-raster-read-older-pages (words want older)
  "PR 7 (V6 + per-slot wait): pull wanted & GPU-newer GS pages into WORDS via bufplan-runs-case (:vk-pages gs-pull):
   emitting per-run VkBufferImageCopy regions in one command (:runs) or a single bounding span (:span), waiting ONLY on
   this submission's slot fence (host-vkp-wait-last), and clearing OLDER on each pulled page -> 0 or -1"
  (declare (type (simple-array (unsigned-byte 32) (1048576)) words)
           (type (simple-array (unsigned-byte 8) (512)) want older))
  (when (= *vkr-memory* 0)
    (return-from present-raster-read-older-pages -1))
  (let ((lo 512) (hi 0) (dirty-pages 0) (nruns 0) (p 0))
    (declare (type u32 lo hi dirty-pages nruns p))
    (loop while (< p 512) do
      (if (and (= (aref want p) 1) (= (aref older p) 1))
          (let ((q p))
            (declare (type u32 q))
            (loop while (and (< q 512) (= (aref want q) 1) (= (aref older q) 1)) do
              (setq q (+ q 1)))
            (let ((cnt (- q p)))
              (declare (type u32 cnt))
              (when (< p lo) (setq lo p))
              (when (> (- q 1) hi) (setq hi (- q 1)))
              (setq dirty-pages (+ dirty-pages cnt))
              (when (< nruns 256)
                (setf (aref *vkr-run-starts* nruns) p
                      (aref *vkr-run-counts* nruns) cnt)
                (setq nruns (+ nruns 1))))
            (setq p q))
          (setq p (+ p 1))))
    (when (= nruns 0)
      (return-from present-raster-read-older-pages 0))
    (let* ((span-pages (+ 1 (- hi lo)))
           (span (wrap 64 (* (wrap 64 span-pages) 8192)))
           (dirty (wrap 64 (* (wrap 64 dirty-pages) 8192)))
           (t0 (host-vkp-now-ns))
           (rc -1))
      (declare (type u32 span-pages) (type u64 span dirty t0) (type s32 rc))
      (present-frame *present*)
      (vkr-emit-pre-barrier 4)
      (bufplan-runs-case (:vk-pages gs-pull span dirty nruns)
        (:span
         (setq rc (host-vkp-raster-read 0 (* 2 lo) 1024 (* 2 span-pages) (* lo 8192)))
          (when (= rc 0)
           (present-flush *present*)
           (host-vkp-wait-last)
           (vkr-sync-clear)
           (let ((t1 (host-vkp-now-ns)))
             (declare (type u64 t1))
             (bufplan-sample (:vk-pages gs-pull :span) span (if (>= t1 t0) (- t1 t0) 0)))))
        (:runs
         (setq rc (host-vkp-raster-read-runs *vkr-run-starts* *vkr-run-counts* nruns))
         (when (= rc 0)
           (present-flush *present*)
           (host-vkp-wait-last)
           (vkr-sync-clear)
           (let ((t1 (host-vkp-now-ns)))
             (declare (type u64 t1))
             (bufplan-sample (:vk-pages gs-pull :runs) dirty (if (>= t1 t0) (- t1 t0) 0))))))
      (unless (= rc 0)
        (return-from present-raster-read-older-pages -1))
      (dotimes (i nruns)
        (let ((st (aref *vkr-run-starts* i)) (cnt (aref *vkr-run-counts* i)))
          (declare (type u32 st cnt))
          (present-raster-get-span (* st 8192) words (* st 2048) (* cnt 2048))
          (dotimes (k cnt)
            (setf (aref older (+ st k)) 0))))
      0)))
