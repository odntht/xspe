;;;; gpuslot.lisp - the GPU slots of a build of more than one device, and the split of a dispatch among them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/multigpu.md gives the design. A build of two slots or more (XSPE_GPUS, by default auto: sw and every GPU of
;;;; the system) loads this file and <build>/gen/gpuslots.lisp, one DEFGPUSLOT a slot; a build of one slot loads
;;;; neither (zero cost).
;;;;
;;;; A slot's price of a work item comes from its cost model alone, one rule for every host, the CPU's (sw) included:
;;;; the item is a list of (kind . count), kinds of core's vocabulary (*COST-SEM-KINDS*) that each ISA's DEFCOSTKINDS
;;;; puts in its classes (or the model's own classes, a Voodoo's :pixel); their units are COST-KIND-UNITS's, and the
;;;; time of a unit is
;;;;   :fadd   the model's :fadd-fs, the time of one fadd over the whole device (tools/costgen, the run's reference)
;;;;   :clock  the model's :clock-mhz, the graphics clock (a Voodoo)
;;;;   :cycle  the slot's :clock-mhz and :cores, else its CPU cluster's (sw, one slot a cluster of like cores:
;;;;           src/core/cputopo.lisp; configure reads them on a native build)
;;;; A model without the time of its unit, or without a class of the item, cannot price the work: the slot takes
;;;; no share of it, and the plan names why (GPU-SLOT-PRICE's second value). A :dynamic slot (the dynamic build
;;;; model) is priced at run time.
;;;;
;;;; The launch: the item list :launch, plus the fixed part of the model's measured vkCmdDispatch and the CPU's round trip
;;;; of a submit and its wait (tools/vkcost) when it has them: the latency of the slot's link, an integrated GPU's
;;;; shorter than a discrete one's. The bytes of an item that the CPU's memory holds (:bytes) cross the link of a
;;;; GPU with its own memory (:link-mbps, its narrowest PCIe link); the CPU and an integrated GPU read them in
;;;; place. A model with no launch price at all is priced 0 and named once: it costs speed, never a wrong result.
;;;;
;;;; GPU-SPLIT is the run's split (and the build's, for a static pass): the items go to the slots so that all end
;;;; together, the slots in the order of their launch, a slot whose launch is later than the end of the ones
;;;; before it left out. It is in the static subset: a linear pass over at most +GPU-SLOTS-MAX+ slots.

(in-package :core)

(defconstant +gpu-slots-max+ 8 "the most slots a build has")

;; each DEFCOSTMODEL sets *COST-GPU* or *COST-CPU* to itself: the slots' models load after the build's own, and
;; <build>/gen/gpuslots.lisp puts the build's back
(defvar *gpu-cost-before-slots* *cost-gpu* "the build's GPU model before the slots' cost models load")
(defvar *cpu-cost-before-slots* *cost-cpu* "the build's CPU model before the slots' cost models load")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *gpu-slots* nil "the build's slots, in order: ((index :host H :model M :cost C :device D ...) ...)")

  (defun register-gpu-slot (index props)
    (unless (and (integerp index) (<= 0 index) (< index +gpu-slots-max+))
      (error "defgpuslot: slot ~S is not one of 0 to ~D" index (- +gpu-slots-max+ 1)))
    (when (assoc index *gpu-slots*)
      (error "defgpuslot: slot ~D given twice" index))
    (unless (getf props :host)
      (error "defgpuslot ~D: no :host" index))
    (setq *gpu-slots* (sort (cons (cons index props) (copy-list *gpu-slots*)) #'< :key #'car))
    index)

  (defun gpu-slot (index)
    (or (cdr (assoc index *gpu-slots*)) (error "no GPU slot ~D (the build has ~D)" index (length *gpu-slots*))))

  (defun gpu-slot-cluster (slot)
    "the CPU cluster of an sw SLOT (src/core/cputopo.lisp), or nil"
    (let ((k (getf slot :cluster)))
      (and k (cpu-cluster k))))

  (defun gpu-slot-get (slot key)
    "KEY of SLOT, else of its CPU cluster"
    (or (getf slot key) (getf (gpu-slot-cluster slot) key)))

  (defun gpu-slot-model (slot)
    "the cost model of SLOT's props: its :cost; :cpu, an sw slot's, is its cluster's own model when the cluster has
     one (an E core's, a LITTLE core's), else the build's CPU model"
    (let ((c (getf slot :cost)))
      (if (eq c :cpu)
          (or (getf (gpu-slot-cluster slot) :cost) *cost-cpu*)
          c)))

  (defun gpu-unit-fs (model slot)
    "the time of one unit of MODEL on SLOT in femtoseconds, and nil with why when neither gives it:
     :fadd   the model's :fadd-fs (the whole device)
     :clock  the model's :clock-mhz (a Voodoo)
     :cycle  the slot's :clock-mhz and :cores (the CPU: one cycle over its cores: an SMT thread shares its core's vector units)"
    (let* ((m (find-cost-model model)) (props (costm-props m)) (name (costm-name m)))
      (case (costm-unit m)
        (:fadd (let ((fs (getf props :fadd-fs)))
                 (if fs (values fs nil) (values nil (format nil "~(~A~) has no :fadd-fs (a run with results.json)" name)))))
        (:clock (let ((mhz (getf props :clock-mhz)))
                  (if mhz (values (floor 1000000000 mhz) nil) (values nil (format nil "~(~A~) has no :clock-mhz" name)))))
        (:cycle (let ((mhz (gpu-slot-get slot :clock-mhz)) (cores (gpu-slot-get slot :cores)))
                  (cond ((and cores (= cores 0))
                         (values nil (format nil "the slot of ~(~A~) has no core left for work (the placement's)" name)))
                        ((and mhz cores)
                         (values (floor 1000000000 (* mhz cores)) nil))
                        (t
                         (values nil (format nil "the slot of ~(~A~) has no~:[ :clock-mhz~;~]~:[ :cores~;~]"
                                             name mhz cores))))))
        (t (values nil (format nil "~(~A~) is in ~(~S~), which has no time" name (costm-unit m)))))))

  (defun gpu-items-units (model items)
    "the units of ITEMS ((kind . count) ...), kinds of core's vocabulary or the model's own classes, under MODEL
     (COST-KIND-UNITS), and nil with why"
    (let ((sum 0))
      (dolist (it items (values sum nil))
        (multiple-value-bind (u why) (cost-kind-units model (car it))
          (unless u (return (values nil why)))
          (setq sum (+ sum (* (cdr it) u)))))))

  (defun gpu-slot-cal-fs (slot)
    "Runtime-calibrated unit time in femtoseconds on SLOT, or nil when uncalibrated."
    (let ((v (or (getf slot :fadd-fs) (getf slot :cycle-fs) (getf slot :op-fs))))
      (and (integerp v) (> v 0) v)))

  (defun gpu-raw-items-units (items)
    "Fallback item count sum when no cost model is loaded for a runtime-calibrated slot."
    (let ((sum 0))
      (dolist (it items sum)
        (setq sum (+ sum (cdr it))))))

  (defun gpu-staging-multiplier (elem-bits writable)
    "Staging widening multiplier for grvspv u32 buffers: 4x for writable u8/i8, 2x for writable
     u16/i16, 1x for 32/64-bit or read-only arrays."
    (let ((w (and writable (not (eql writable 0)))))
      (cond ((and w (<= elem-bits 8)) 4)
            ((and w (<= elem-bits 16)) 2)
            (t 1))))

  (defun gpu-widened-bytes (bytes elem-bits writable)
    "Widened staging byte count for BYTES of ELEM-BITS elements (WRITABLE non-nil/non-zero)."
    (* (max 0 bytes) (gpu-staging-multiplier elem-bits writable)))

  (defun gpu-arrays-xfer-bytes (arrays)
    "Compute split (values upload-bytes readback-bytes) across ARRAYS, a list of plists
     (:bytes B :bits ELEM-BITS :writable W [:read-p R]). Writable u8/i8 widen 4x and u16/i16 widen 2x."
    (let ((up 0) (rb 0))
      (dolist (arr arrays (values up rb))
        (let* ((b (max 0 (or (getf arr :bytes) 0)))
               (bits (or (getf arr :bits) 32))
               (w (and (getf arr :writable) (not (eql (getf arr :writable) 0))))
               (wb (gpu-widened-bytes b bits w)))
          (when (or (not w) (getf arr :read-p t))
            (setq up (+ up wb)))
          (when w
            (setq rb (+ rb wb)))))))

  (defun gpu-probe-bytes-fs (upload-bytes readback-bytes copy-mbps &key uma)
    "Compute split host-device transfer cost (values xfer-fs upload-fs readback-fs) in femtoseconds
     from widened UPLOAD-BYTES, READBACK-BYTES, and calibrated COPY-MBPS."
    (if (or (and uma (or (null copy-mbps) (<= copy-mbps 0)))
            (null copy-mbps)
            (<= copy-mbps 0))
        (values 0 0 0)
        (let ((up-fs (if (> upload-bytes 0) (floor (* upload-bytes 1000000000) copy-mbps) 0))
              (rb-fs (if (> readback-bytes 0) (floor (* readback-bytes 1000000000) copy-mbps) 0)))
          (values (+ up-fs rb-fs) up-fs rb-fs))))

  (defparameter *gpu-loop-refusal-reasons*
    '((0  . "eligible for GPU dispatch")
      (1  . "uncalibrated: no GPU/CPU probe prices")
      (2  . "nested inside an enclosing independent loop")
      (3  . "non-leaf body (inner loop or non-inline call)")
      (4  . "calls a Lisp function")
      (5  . "calls a host function")
      (6  . "integer wider than 64 bits")
      (7  . "uses 64-bit float (f64)")
      (8  . "uses struct/string/aggregate capture")
      (9  . "writes global scalar state")
      (10 . "contains unproven runtime trap")
      (11 . "uses indirect array/pointer access")
      (12 . "uses 64-bit integer without device Int64 support")
      (13 . "CPU is cheaper than GPU at loop count/type"))
    "Refusal reason codes and messages matching plancore's +PLNK-GPU-*+.")

  (defun gpu-loop-refusal-reason (code)
    "Human-readable refusal reason string for plancore +PLNK-GPU-*+ CODE."
    (or (cdr (assoc code *gpu-loop-refusal-reasons*))
        (format nil "unknown GPU refusal code ~D" code)))

  (defun gpu-loop-eligible-p (&key (leaf 1) (nest 0) (call-count 0) (host-count 0) (wide-count 0)
                                   f64 struct global-write trap indirect int64 (int64-ok t) (calibrated t))
    "Check Phee & Aogo's GPU loop eligibility rules -> (values eligible-p code reason).
     Ineligible loops never trigger build errors; they stay on CPU with a recorded refusal code/reason."
    (flet ((flagp (v) (and v (not (eql v 0)))))
      (let ((code
              (cond ((not (flagp calibrated)) 1)
                    ((and (integerp nest) (/= nest 0)) 2)
                    ((and (integerp host-count) (> host-count 0)) 5)
                    ((and (integerp call-count) (> call-count 0)) 4)
                    ((not (if (integerp leaf) (= leaf 1) leaf)) 3)
                    ((and (integerp wide-count) (> wide-count 0)) 6)
                    ((flagp f64) 7)
                    ((flagp struct) 8)
                    ((flagp global-write) 9)
                    ((flagp trap) 10)
                    ((flagp indirect) 11)
                    ((and (flagp int64) (not (flagp int64-ok))) 12)
                    (t 0))))
        (values (= code 0) code (gpu-loop-refusal-reason code)))))

  (defun gpu-slot-price (index work)
    "slot INDEX's price of WORK, a plist (:item ((kind . count) ...) :launch ((kind . count) ...)
     :bytes B): (launch-fs per-item-fs) as two integers, and a third value: the notes (why a part is priced 0).
     B is the bytes of one item in the CPU's memory (read and written): a slot of the CPU's memory (sw, an
     integrated GPU, :memory :shared) reads them in place, its model's :load prices that; a slot of its own memory
     (:memory :local) moves them over its link, :link-mbps. nil, with why, when the slot cannot run the work, or
     when it is an uncalibrated :dynamic slot"
    (let* ((slot (gpu-slot index))
           (model (gpu-slot-model slot))
           (m (and model (find-cost-model model nil)))
           (cal-fs (gpu-slot-cal-fs slot))
           (cal-launch (let ((v (getf slot :launch-fs)))
                         (and (integerp v) (>= v 0) v))))
      (when (and (getf slot :dynamic) (null cal-fs))
        (return-from gpu-slot-price
          (values nil (format nil "slot ~D: dynamic, priced at run time (docs/multigpu.md, step 2)" index))))
      (unless (or m cal-fs)
        (return-from gpu-slot-price (values nil (format nil "slot ~D: no cost model ~(~A~) is loaded" index model))))
      (multiple-value-bind (fs why)
          (if cal-fs (values cal-fs nil) (gpu-unit-fs m slot))
        (unless fs (return-from gpu-slot-price (values nil (format nil "slot ~D: ~A" index why))))
        (multiple-value-bind (per why)
            (if m (gpu-items-units m (getf work :item)) (values (gpu-raw-items-units (getf work :item)) nil))
          (unless per (return-from gpu-slot-price (values nil (format nil "slot ~D: ~A" index why))))
          (multiple-value-bind (lu why)
              (if m (gpu-items-units m (getf work :launch)) (values (gpu-raw-items-units (getf work :launch)) nil))
            (unless lu (return-from gpu-slot-price (values nil (format nil "slot ~D: ~A" index why))))
            (let* (;; the dispatch command's fixed part: the fits' price a group is the time their own kernels ran,
                   ;; which :item prices for this one
                   (vk (and m (costm-commands m) (cost-command-price m "vkCmdDispatch")))
                   ;; the CPU's round trip of a submit and its wait (tools/vkcost): the latency of the slot's
                   ;; link as the CPU sees it, an iGPU's shorter than a dGPU's behind PCIe
                   (rt (and m (costm-commands m)
                            (cost-command-price m "vkWaitForFences" :group "submit+wait round trip" :metric :cpu)))
                   (launch (if cal-launch
                               (round (+ (* lu fs) cal-launch))
                               (round (+ (* lu fs) (* (+ (or vk 0) (or rt 0)) 1000000)))))
                   (arrays (getf work :arrays))
                   (bytes (or (getf work :bytes) 0))
                   (up-b (if arrays
                             (multiple-value-bind (u r) (gpu-arrays-xfer-bytes arrays)
                               (declare (ignore r))
                               u)
                             (or (getf work :upload-bytes) bytes)))
                   (rb-b (if arrays
                             (multiple-value-bind (u r) (gpu-arrays-xfer-bytes arrays)
                               (declare (ignore u))
                               r)
                             (or (getf work :readback-bytes) 0)))
                   (total-xfer (+ up-b rb-b))
                   (shared (or (eq (getf slot :host) :sw) (eq (getf slot :memory) :shared)))
                   (mbps (or (let ((v (getf slot :link-mbps))) (and (integerp v) (> v 0) v))
                             (let ((v (getf slot :copy-mbps))) (and (integerp v) (> v 0) v))))
                   (move (if (and (> total-xfer 0) (not shared) mbps)
                             (gpu-probe-bytes-fs up-b rb-b mbps)
                             0))
                   (notes nil))
              (when (and (null cal-launch) (null vk) (null rt) (zerop lu))
                (push (format nil "slot ~D: ~(~A~) has no measured launch, priced 0"
                              index (if m (costm-name m) model))
                      notes))
              (when (and (> total-xfer 0) (not shared) (null mbps))
                (push (format nil "slot ~D: no link to the CPU's memory is known, its bytes priced 0" index) notes))
              (values launch (+ (max 1 (round (* per fs))) move) (nreverse notes)))))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *gpu-host-affinity*
    '((:sw :threads "the CPU's: each worker pinned to its cluster's cores (host-sched-affinity)")
      (:rocm :cu-mask "a stream on a set of compute units (HIP's hipExtStreamCreateWithCUMask, (unverified))")
      (:vk-rocm :cu-mask "its ROCm compute as :rocm's; its Vulkan as :vk's")
      (:amdgpu nil "a DRM context takes a priority, not a set of units: the CU mask is KFD's, which kmd.lisp does not open (unverified)")
      (:vk nil "Vulkan chooses a device and a queue family, not the units under them")
      (:mtl nil "Metal chooses a device and a queue")
      (:dx12 nil "Direct3D 12 chooses an adapter and a queue")
      (:voodoo nil "one pipeline: an SLI pair splits scanlines in its own hardware"))
    "what a slot's host gives the placement inside a device: :threads (the CPU's cores), :cu-mask (a set of compute
     units), nil (the device as a whole: the slot is the placement's unit). A host not listed is nil")

  (defun gpu-slot-affinity (slot)
    "the affinity SLOT's host gives inside its device, and why"
    (let ((e (assoc (getf slot :host) *gpu-host-affinity*)))
      (values (second e) (or (third e) "not described: the device as a whole")))))

(defvar *gpu-split-order* (make-array 8 :element-type 'u32 :initial-element 0)
  "GPU-SPLIT's slots in the order of their launch: its scratch, so that a split allocates nothing")

;; the run's split: N items in whole GRAN; slot k's launch LAUNCH[k] and its price of one item PER[k] (femtoseconds,
;; PER[k] 0: the slot does not take part) -> OUT[k], its items, and the end in femtoseconds
(defun gpu-split (n gran nslots launch per out)
  (declare (type u64 n gran) (type u32 nslots)
           (type (simple-array u64 (8)) launch per out))
  (let ((order *gpu-split-order*)
        (m 0) (best-k 0) (best-t 0.0d0) (sum-r 0.0d0) (sum-ar 0.0d0))
    (declare (type u32 m best-k) (type double-float best-t sum-r sum-ar))
    (dotimes (k 8) (setf (aref out k) 0))
    ;; the slots that take part, by launch (an insertion sort of at most 8)
    (dotimes (k nslots)
      (when (> (aref per k) 0)
        (let ((j m))
          (declare (type u32 j))
          (loop while (and (> j 0) (> (aref launch (aref order (- j 1))) (aref launch k)))
                do (setf (aref order j) (aref order (- j 1))) (setq j (- j 1)))
          (setf (aref order j) k)
          (setq m (+ m 1)))))
    (when (= m 0)
      (return-from gpu-split 0))
    ;; the end with the first i+1 of them: T = (n + sum a/c) / sum 1/c; the next slot helps only if its launch
    ;; is earlier than T
    (dotimes (i m)
      (let* ((k (aref order i))
             (r (/ 1.0d0 (float (aref per k) 1d0))))
        (declare (type u32 k) (type double-float r))
        (setq sum-r (+ sum-r r) sum-ar (+ sum-ar (* (float (aref launch k) 1d0) r)))
        (let ((tt (/ (+ (float n 1d0) sum-ar) sum-r)))
          (declare (type double-float tt))
          (when (or (= i 0) (< tt best-t))
            (setq best-t tt best-k (+ i 1))))
        (when (and (< (+ i 1) m)
                   (>= (float (aref launch (aref order (+ i 1))) 1d0) best-t))
          (return))))
    ;; the shares, in whole GRAN; the rest to the fastest of them
    (let ((given 0) (fast (aref order 0)))
      (declare (type u64 given) (type u32 fast))
      (dotimes (i best-k)
        (let* ((k (aref order i))
               (items (/ (- best-t (float (aref launch k) 1d0)) (float (aref per k) 1d0)))
               (whole (* gran (floor (max 0.0d0 items) (float gran 1d0)))))
          (declare (type u32 k) (type double-float items) (type u64 whole))
          (when (> whole (- n given)) (setq whole (- n given)))
          (setf (aref out k) whole)
          (setq given (+ given whole))
          (when (< (aref per k) (aref per fast)) (setq fast k))))
      (setf (aref out fast) (+ (aref out fast) (- n given))))
    ;; the end: the latest slot's
    (let ((end 0))
      (declare (type u64 end))
      (dotimes (k nslots)
        (when (> (aref out k) 0)
          (let ((e (+ (aref launch k) (* (aref out k) (aref per k)))))
            (declare (type u64 e))
            (when (> e end) (setq end e)))))
      end)))

(defvar *gpu-split-out* (make-array 8 :element-type 'u64 :initial-element 0)
  "scratch output share array for GPU-SPLIT-BATCH-WINNER")

(defun gpu-split-batch-winner (n nslots launch per)
  "whole-batch winner index in 0..NSLOTS-1 minimizing launch + N * per via GPU-SPLIT (gran = N), or +GPU-SLOTS-MAX+ if none"
  (declare (type u64 n) (type u32 nslots) (type (simple-array u64 (8)) launch per))
  (when (= n 0)
    (return-from gpu-split-batch-winner 0))
  (let ((out *gpu-split-out*))
    (gpu-split n n nslots launch per out)
    (dotimes (k nslots +gpu-slots-max+)
      (when (> (aref out k) 0)
        (return-from gpu-split-batch-winner k)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *gpu-cover-default-work-item* '((:alu . 24) (:load . 10))
    "default integer ALU + memory-load item cost estimate for one flat-array UNIFY candidate")

  (defun gpu-cover-batch-work (bytes-per-cand &optional work-item)
    "build a WORK plist for GPU-SLOT-PRICE / GPU-PLAN of a batch of UNIFY candidates (multi-subject), an item each"
    (list :item (or work-item *gpu-cover-default-work-item*)
          :launch nil
          :bytes (max 0 bytes-per-cand)))

  (defun gpu-cover-pick-slot (n-cand bytes-per-cand &key work-item cpu-per-fs measured-rt-fs)
    "pick CPU vs GPU slot index (and predicted end-fs) for an N-CAND (subject, candidates) UNIFY batch
     using *GPU-SLOTS*, measured vkWaitForFences round trips, link byte transfer, and GPU-SPLIT (gran = N-CAND).
     Optional CPU-PER-FS overrides the CPU (:sw) per-candidate femtosecond estimate when profiled directly;
     MEASURED-RT-FS ((slot . round-trip-fs) ...) supplies runtime round-trip latencies when a GPU cost model lacks one.
     Non-CPU slots with unmeasured (zero) launch latency are skipped so cover batches fail safe to CPU."
    (let* ((work (gpu-cover-batch-work bytes-per-cand work-item))
           (nslots (if *gpu-slots*
                       (min +gpu-slots-max+ (1+ (loop for s in *gpu-slots* maximize (car s))))
                       0))
           (launch (make-array 8 :element-type 'u64 :initial-element 0))
           (per (make-array 8 :element-type 'u64 :initial-element 0))
           (out (make-array 8 :element-type 'u64 :initial-element 0))
           (notes nil)
           (cpu-slot nil))
      (when (zerop nslots)
        (return-from gpu-cover-pick-slot (values 0 0 '("no *gpu-slots* configured; defaulting to CPU"))))
      (dolist (s *gpu-slots*)
        (let* ((idx (car s))
               (spec (cdr s))
               (is-sw (eq (getf spec :host) :sw)))
          (when (< idx +gpu-slots-max+)
            (when is-sw
              (setq cpu-slot idx))
            (multiple-value-bind (l p why) (gpu-slot-price idx work)
              (cond ((and is-sw cpu-per-fs (> cpu-per-fs 0))
                     (setf (aref launch idx) 0 (aref per idx) cpu-per-fs))
                    ((and l (or is-sw (> l 0)))
                     (setf (aref launch idx) l (aref per idx) p)
                     (dolist (w why) (push w notes)))
                    ((and l (not is-sw))
                     (let ((rt (cdr (assoc idx measured-rt-fs))))
                       (if (and rt (> rt 0))
                           (progn
                             (setf (aref launch idx) rt (aref per idx) p)
                             (dolist (w why) (push w notes)))
                           (push (format nil "slot ~D: unmeasured GPU launch, skipped for cover batch" idx) notes))))
                    (t
                     (push why notes)))))))
      (let* ((end (gpu-split (max 1 n-cand) (max 1 n-cand) nslots launch per out))
             (winner (loop for s in *gpu-slots*
                           when (> (aref out (car s)) 0)
                             return (car s))))
        (values (or winner cpu-slot 0) end (nreverse notes) launch per))))

  (defun gpu-slots-place (placement work)
    "each sw slot's :cores from PLACEMENT (TOPO-PLACE's): the cores that the thread WORK (the sw slots' workers)
     got on the slot's cluster, 0 when it got none there (its cluster's cores went to the guest's threads)"
    (setq *gpu-slots*
          (mapcar (lambda (s)
                    (let ((k (getf (cdr s) :cluster)))
                      (if (and (eq (getf (cdr s) :host) :sw) k)
                          (let ((n 0))
                            (dolist (p placement)
                              (when (and (eq (first p) work) (eql (second p) k))
                                (setq n (+ n (length (third p))))))
                            (cons (car s) (list* :cores n (cdr s))))
                          s)))
                  *gpu-slots*)))

  (defvar *gpu-contend* nil
    "the host's contention model (DEFCONTEND, src/core/contend.lisp) that the plans take: <build>/gen/gpuslots.lisp's
     host, its DRAM and each dGPU's link; nil: no resource is shared")

  (defun gpu-plan-contended (work shares launch per model)
    "the end (femtoseconds) of SHARES ((slot . items) ...) of WORK run at once under the contention MODEL: each
     slot's own end, or a resource's that the slots share (the bytes of the CPU's memory: :bytes an item on each
     resource a slot :uses), pessimistic (CONTEND-PHASE-TIME); nil when they may not run together"
    (contend-phase-time
     model
     (mapcar (lambda (sh)
               (let ((k (car sh)) (items (cdr sh)))
                 (list k :time-fs (+ (aref launch k) (* items (aref per k)))
                       :uses (mapcar (lambda (r) (cons r (* items (or (getf work :bytes) 0))))
                                     (getf (gpu-slot k) :uses)))))
             shares)))

  (defun gpu-plan (work n &key (gran 1) (contend *gpu-contend*))
    "the build's plan of WORK over N items (a constant): (end-fs shares notes), SHARES ((slot . items) ...) of the
     slots that take part, NOTES the reasons of the slots left out or priced 0 (once each). With a contention
     model, the split's end is the pessimistic one of its slots at once; when one slot alone ends sooner (their
     memory contends: its bandwidth not known, or too little for them all), the plan is that slot alone"
    (let ((launch (make-array 8 :element-type 'u64 :initial-element 0))
          (per (make-array 8 :element-type 'u64 :initial-element 0))
          (out (make-array 8 :element-type 'u64 :initial-element 0))
          (notes nil))
      (dolist (s *gpu-slots*)
        (multiple-value-bind (l p why) (gpu-slot-price (car s) work)
          (if l
              (setf (aref launch (car s)) l (aref per (car s)) p)
              (push p notes))
          (when l (dolist (w why) (push w notes)))))
      (let* ((end (gpu-split n gran (length *gpu-slots*) launch per out))
             (shares (loop for s in *gpu-slots* when (> (aref out (car s)) 0) collect (cons (car s) (aref out (car s))))))
        (when (and contend (> (length shares) 1))
          (let ((together (gpu-plan-contended work shares launch per contend))
                (best nil) (best-end nil))
            ;; the best slot alone, its own bytes' time included
            (dolist (s *gpu-slots*)
              (when (> (aref per (car s)) 0)
                (let ((e (gpu-plan-contended work (list (cons (car s) n)) launch per contend)))
                  (when (and e (or (null best-end) (< e best-end)))
                    (setq best (car s) best-end e)))))
            (cond ((and together (or (null best-end) (<= together best-end)))
                   (when (> together end)
                     (push (format nil "contention: the slots at once end at ~D fs, not ~D" together end) notes))
                   (setq end together))
                  (best
                   (push (format nil "contention: slot ~D alone (~:[the slots may not share their memory~;~:*~D fs at once~])"
                                 best together)
                         notes)
                   (setq end best-end shares (list (cons best n)))))))
        (list end shares (nreverse notes)))))

  (defun gpu-tier-rank (tier)
    "Numeric rank of a discovered slot's driver tier (:raw > :native > :wrapper > :software)."
    (cond ((integerp tier) tier)
          ((eq tier :raw) 3)
          ((eq tier :native) 2)
          ((eq tier :wrapper) 1)
          (t 0)))

  (defun gpu-discovered-preferable-p (a b)
    "True when discovered GPU slot A outranks B: measured :cost-fs wins whenever both have one;
     tier rank / unshadowed / discrete / compute queues act only as tie-breakers."
    (let ((ca (getf a :cost-fs)) (cb (getf b :cost-fs))
          (ta (gpu-tier-rank (getf a :tier))) (tb (gpu-tier-rank (getf b :tier))))
      (cond ((and (integerp ca) (integerp cb) (> ca 0) (> cb 0) (/= ca cb)) (< ca cb))
            ((/= ta tb) (> ta tb))
            ((not (eq (not (getf a :shadowed)) (not (getf b :shadowed))))
             (not (getf a :shadowed)))
            ((not (eq (not (getf a :discrete)) (not (getf b :discrete))))
             (getf a :discrete))
            (t (> (or (getf a :compute-queues) 0) (or (getf b :compute-queues) 0))))))

  (defun gpu-plist-set (plist key val)
    "Return a copy of PLIST with KEY set to VAL."
    (let ((out nil) (found nil) (p plist))
      (loop while p do
        (let ((k (pop p)) (v (pop p)))
          (if (eq k key)
              (setq out (cons val (cons k out)) found t)
              (setq out (cons v (cons k out))))))
      (unless found
        (setq out (cons val (cons key out))))
      (nreverse out)))

  (defun gpu-apply-probe (slot probe)
    "Merge valid runtime GPU calibration PROBE measurements into SLOT spec/discovered plist."
    (unless (and probe (getf probe :ok))
      (return-from gpu-apply-probe slot))
    (let ((s (copy-list slot)))
      (dolist (kv '((:launch-fs . :launch-fs) (:wg-fs . :wg-fs) (:op-fs . :op-fs) (:lane-fs . :lane-fs)
                    (:cost-fs . :cost-fs)))
        (let ((v (getf probe (car kv))))
          (when (and (integerp v) (if (eq (car kv) :launch-fs) (>= v 0) (> v 0)))
            (setq s (gpu-plist-set s (cdr kv) v)))))
      (let ((mbps (getf probe :copy-mbps)))
        (when (and (integerp mbps) (> mbps 0))
          (setq s (gpu-plist-set s :copy-mbps mbps))
          (unless (let ((cur (getf s :link-mbps))) (and (integerp cur) (> cur 0)))
            (setq s (gpu-plist-set s :link-mbps mbps)))))
      s))

  (defun gpu-apply-cpu-probe (slot probe)
    "Merge valid runtime CPU reference PROBE measurements into an :sw SLOT plist."
    (unless (and probe (getf probe :ok))
      (return-from gpu-apply-cpu-probe slot))
    (let ((s (copy-list slot))
          (op (getf probe :op-fs))
          (it (getf probe :item-fs)))
      (when (and (integerp op) (> op 0))
        (setq s (gpu-plist-set s :op-fs op))
        (unless (getf s :launch-fs)
          (setq s (gpu-plist-set s :launch-fs 0))))
      (when (and (integerp it) (> it 0))
        (setq s (gpu-plist-set s :item-fs it)))
      s))

  (defun gpu-discovered-with-probes (slots probes)
    "Attach matching :index calibration PROBES onto discovered SLOTS plists."
    (mapcar (lambda (s)
              (let* ((idx (getf s :index))
                     (p (find idx probes :key (lambda (x) (getf x :index)) :test #'eql)))
                (gpu-apply-probe s p)))
            slots))

  (defun gpu-probe-rt-alist (probes &optional slot-map)
    "Convert runtime PROBES into ((slot-index . launch-fs) ...) for GPU-COVER-PICK-SLOT."
    (let ((res nil))
      (dolist (p probes (nreverse res))
        (when (and (getf p :ok) (integerp (getf p :launch-fs)) (> (getf p :launch-fs) 0))
          (let* ((didx (getf p :index))
                 (sidx (if slot-map (or (cdr (assoc didx slot-map)) didx) didx)))
            (push (cons sidx (getf p :launch-fs)) res))))))

  (defun gpu-discovered-slot->spec (disc)
    "Convert a discovered GPU slot plist (e.g. from %GPU-SLOTS) into a DEFGPUSLOT-style spec plist."
    (let ((sp (list :host (or (getf disc :host) :vk)
                    :cost 'generic-gpu
                    :dynamic t
                    :memory (if (getf disc :uma) :shared :local)
                    :uses '(:dram)
                    :tier (getf disc :tier)
                    :shadowed (not (null (getf disc :shadowed)))
                    :ban-srem (not (null (getf disc :ban-srem)))
                    :int64 (not (null (getf disc :int64)))
                    :compute-queues (or (getf disc :compute-queues) 0))))
      (when (integerp (getf disc :index))
        (setq sp (gpu-plist-set sp :probe-index (getf disc :index))))
      (dolist (k '(:launch-fs :wg-fs :op-fs :lane-fs :cost-fs :copy-mbps :link-mbps))
        (let ((v (getf disc k)))
          (when v (setq sp (gpu-plist-set sp k v)))))
      sp))

  (defun gpu-select-discovered (slots)
    "Order all discovered slots by measured cost first, then tier tie-break: keeps measured slots and
     unshadowed non-software candidates, falling back to best-ranked slot if only unmeasured wrappers remain."
    (let* ((sorted (sort (copy-list slots) #'gpu-discovered-preferable-p))
           (good (remove-if (lambda (s)
                              (and (not (and (integerp (getf s :cost-fs)) (> (getf s :cost-fs) 0)))
                                   (or (getf s :shadowed)
                                       (= (gpu-tier-rank (getf s :tier)) 0))))
                            sorted)))
      (or good (and sorted (list (first sorted))))))

  (defun gpu-probe-kwargs (cpu-probe cpu-probe-p gpu-probes gpu-probes-p discovered discovered-p)
    "Build a keyword arg list preserving explicit NIL probe/discovery overrides."
    (nconc (when cpu-probe-p (list :cpu-probe cpu-probe))
           (when gpu-probes-p (list :gpu-probes gpu-probes))
           (when discovered-p (list :discovered discovered))))

  (defun gpu-calibrate-slots (&key (cpu-probe nil cpu-probe-p)
                                   (gpu-probes nil gpu-probes-p)
                                   (discovered nil discovered-p)
                                   register)
    "Calibrate *GPU-SLOTS* (or DISCOVERED slots when *GPU-SLOTS* is empty) using runtime CPU/GPU
     compute probes (%CPU-PROBE / %GPU-PROBE when bound), returning (values slots gpu-probes rt-alist cpu-probe).
     Degrades cleanly to CPU-only / uncalibrated slots on nogpu, xcc, or headless builds."
    (let* ((cprobe (if cpu-probe-p cpu-probe (and (fboundp '%cpu-probe) (funcall '%cpu-probe))))
           (gprobes (if gpu-probes-p gpu-probes (and (fboundp '%gpu-probe) (funcall '%gpu-probe))))
           (disc (if discovered-p discovered (and (fboundp '%gpu-slots) (funcall '%gpu-slots))))
           (cal-disc (gpu-discovered-with-probes disc gprobes))
           (gidx 0)
           (new-slots nil)
           (slot-map nil))
      (cond
        (*gpu-slots*
         (dolist (entry *gpu-slots*)
           (let* ((idx (car entry))
                  (sp (cdr entry))
                  (is-sw (eq (getf sp :host) :sw)))
             (cond
               (is-sw
                (push (cons idx (if (getf sp :dynamic) (gpu-apply-cpu-probe sp cprobe) sp)) new-slots))
               (t
                (let* ((p (or (find idx gprobes :key (lambda (x) (getf x :slot-index)) :test #'eql)
                              (and (integerp (getf sp :probe-index))
                                   (find (getf sp :probe-index) gprobes
                                         :key (lambda (x) (getf x :index)) :test #'eql))
                              (nth gidx gprobes))))
                  (when (and p (integerp (getf p :index)))
                    (push (cons (getf p :index) idx) slot-map))
                  (incf gidx)
                  (push (cons idx (gpu-apply-probe sp p)) new-slots))))))
         (setq new-slots (nreverse new-slots))
         (setq *gpu-slots* new-slots))
        (t
         (let ((idx 0))
           (when (and cprobe (getf cprobe :ok))
             (push (cons idx (gpu-apply-cpu-probe '(:host :sw :cost :cpu :dynamic t) cprobe)) new-slots)
             (incf idx))
           (dolist (d (gpu-select-discovered cal-disc))
             (when (integerp (getf d :index))
               (push (cons (getf d :index) idx) slot-map))
             (push (cons idx (gpu-discovered-slot->spec d)) new-slots)
             (incf idx))
           (setq new-slots (nreverse new-slots))
           (when register
             (setq *gpu-slots* new-slots)))))
      (values new-slots gprobes (gpu-probe-rt-alist gprobes (nreverse slot-map)) cprobe)))

  (defun gpu-calibrate-cover-pick (n-cand bytes-per-cand
                                   &key work-item (cpu-probe nil cpu-probe-p)
                                        (gpu-probes nil gpu-probes-p)
                                        (discovered nil discovered-p))
    "Pick CPU vs GPU slot for an N-CAND UNIFY batch using live/provided calibration probes and
     GPU-COVER-PICK-SLOT (zero hardcoded thresholds)."
    (multiple-value-bind (slots gprobes rt cprobe)
        (apply #'gpu-calibrate-slots
               (gpu-probe-kwargs cpu-probe cpu-probe-p gpu-probes gpu-probes-p discovered discovered-p))
      (declare (ignore gprobes))
      (let ((*gpu-slots* (or *gpu-slots* slots))
            (cpu-per (and cprobe (getf cprobe :ok) (getf cprobe :item-fs))))
        (gpu-cover-pick-slot n-cand bytes-per-cand
                             :work-item work-item
                             :cpu-per-fs cpu-per
                             :measured-rt-fs rt))))

  (defun gpu-dispatch-split (n &key (gran 1) (bytes-per-item 0) work-item cpu-per-fs measured-rt-fs)
    "Split N work items in whole GRAN across calibrated *GPU-SLOTS* via GPU-SPLIT using calibrated
     launch, compute, and transfer prices (zero fixed thresholds). Uncalibrated / nogpu defaults
     to 100% CPU. Returns (values shares end-fs notes launch per)."
    (let* ((nslots (if *gpu-slots*
                       (min +gpu-slots-max+ (1+ (loop for s in *gpu-slots* maximize (car s))))
                       0))
           (work (gpu-cover-batch-work bytes-per-item work-item))
           (launch (make-array 8 :element-type 'u64 :initial-element 0))
           (per (make-array 8 :element-type 'u64 :initial-element 0))
           (out (make-array 8 :element-type 'u64 :initial-element 0))
           (notes nil)
           (cpu-slot nil))
      (when (or (zerop nslots) (<= n 0))
        (return-from gpu-dispatch-split
          (values (if (> n 0) (list (cons 0 n)) nil) 0
                  '("no calibrated GPU slots; defaulting to CPU") launch per)))
      (dolist (s *gpu-slots*)
        (let* ((idx (car s))
               (spec (cdr s))
               (is-sw (eq (getf spec :host) :sw)))
          (when (< idx +gpu-slots-max+)
            (when (and is-sw (null cpu-slot))
              (setq cpu-slot idx))
            (multiple-value-bind (l p why) (gpu-slot-price idx work)
              (cond ((and is-sw cpu-per-fs (> cpu-per-fs 0))
                     (setf (aref launch idx) 0 (aref per idx) cpu-per-fs))
                    ((and l (or is-sw (> l 0)))
                     (setf (aref launch idx) l (aref per idx) p)
                     (dolist (w why) (push w notes)))
                    ((and l (not is-sw))
                     (let ((rt (cdr (assoc idx measured-rt-fs))))
                       (if (and rt (> rt 0))
                           (progn
                             (setf (aref launch idx) rt (aref per idx) p)
                             (dolist (w why) (push w notes)))
                           (push (format nil "slot ~D: unmeasured GPU launch, skipped for dispatch" idx) notes))))
                    (t
                     (push why notes)))))))
      (let* ((g (max 1 (min n gran)))
             (end (gpu-split n g nslots launch per out))
             (shares (loop for s in *gpu-slots*
                           for idx = (car s)
                           when (and (< idx +gpu-slots-max+) (> (aref out idx) 0))
                             collect (cons idx (aref out idx)))))
        (unless shares
          (setq shares (list (cons (or cpu-slot 0) n))))
        (values shares end (nreverse notes) launch per))))

  (defun gpu-dispatch-cover (mem params spv-words spv-n
                             &key n-cand total-words cpu-fn work-item
                                  (cpu-probe nil cpu-probe-p)
                                  (gpu-probes nil gpu-probes-p)
                                  (discovered nil discovered-p))
    "Route a compiled SPIR-V cover batch (MEM, PARAMS, SPV-WORDS[0..SPV-N-1]) between CPU and GPU
     purely by calibrated prices (GPU-SPLIT). Uncalibrated, nogpu, or failed probe/dispatch falls
     back silently to CPU-FN with zero behavior change. Returns (values backend slot end-fs notes)."
    (let* ((n (or n-cand (aref params 0)))
           (words (or total-words (length mem)))
           (bytes-per (if (> n 0) (ceiling (* words 4) n) 0)))
      (multiple-value-bind (slots gprobes rt cprobe)
          (apply #'gpu-calibrate-slots
                 (gpu-probe-kwargs cpu-probe cpu-probe-p gpu-probes gpu-probes-p discovered discovered-p))
        (declare (ignore gprobes))
        (let* ((*gpu-slots* (or *gpu-slots* slots))
               (cpu-per (and cprobe (getf cprobe :ok) (getf cprobe :item-fs)))
               (has-cpu (some (lambda (s) (eq (getf (cdr s) :host) :sw)) *gpu-slots*)))
          (multiple-value-bind (winner end-fs notes)
              (gpu-cover-pick-slot n bytes-per :work-item work-item :cpu-per-fs cpu-per :measured-rt-fs rt)
            (let* ((spec (cdr (assoc winner *gpu-slots*)))
                   (is-vk (and spec has-cpu (eq (getf spec :host) :vk)))
                   (gpu-idx (or (and spec (getf spec :probe-index))
                                (and spec (getf spec :index))
                                winner)))
              (when (and is-vk (> n 0) spv-words (> spv-n 0) (fboundp '%gpu-dispatch)
                         (funcall '%gpu-dispatch gpu-idx spv-words spv-n
                                  params (length params) mem words (max 1 (ceiling n 64))))
                (return-from gpu-dispatch-cover (values :gpu winner end-fs notes)))
              (when cpu-fn
                (funcall cpu-fn mem params))
              (values :cpu (if is-vk 0 winner) end-fs notes))))))))

(defmacro defgpuslot (index &rest props)
  "GPU slot INDEX of the build: :host (an XSPE_GPU host), :model (its ISA's model), :cost (its cost model),
   :device (its PCI address, or nil), :uses (the resources of the host's contention model its bytes take). <build>/gen/gpuslots.lisp has one a slot (docs/multigpu.md)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-gpu-slot ,index ',props)))
