;;;; gpuslot.lisp - the split of a dispatch among GPU slots (src/core/gpuslot.lisp, docs/multigpu.md).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The builds of docs/multigpu.md, priced by the committed cost models: an RX 9060 XT with the Radeon 610M (navi44
;;;; and raphael, measured), the same with the CPU (sw: znver5 at a clock and cores given here, so that the output
;;;; is no machine's), an Intel iGPU with an AMD dGPU (the Intel slot on the generic model, which has no time of its
;;;; unit: refused by name), Metal with the CPU (the M5's AIR model has no time of its unit yet: refused by name),
;;;; the dynamic build model (priced at run time), and four Voodoo2s. Then GPU-SPLIT on lines worked by hand.

(in-package :core)

(defun show (title work ns &key (gran 1))
  "the plan of WORK at each of NS items; the notes once (they are the slots', not the size's)"
  (format t "~A~%" title)
  (let ((said nil))
    (dolist (n ns)
      (destructuring-bind (end shares notes) (gpu-plan work n :gran gran)
        (format t "  ~D items: ~:[none~;~:*~{slot ~D ~D~^, ~}~]; ends at ~,1F us~%" n
                (loop for s in shares append (list (car s) (cdr s))) (/ end 1000000000.0))
        (unless said
          (setq said t)
          (dolist (w notes) (format t "    ~A~%" w)))))))

(defun slots (&rest specs)
  (setq *gpu-slots* nil)
  (let ((i 0))
    (dolist (s specs) (register-gpu-slot i s) (incf i))))

;; a compute item in core's kinds: 64 fadds and 8 integer multiplies (DEFCOSTKINDS puts them in each ISA's classes)
(defparameter *kernel* '(:item ((:fadd . 64) (:mul . 8)) :launch ()))

(slots '(:host :amdgpu :model gfx1200 :cost navi44 :device "0000:03:00.0")
       '(:host :amdgpu :model gfx1036 :cost raphael :device "0000:11:00.0"))
(show "amdgpu RX 9060 XT + amdgpu Radeon 610M, a kernel of 64 fadd and 8 mul an item"
      *kernel* '(1 64 4096 1048576 67108864) :gran 64)

(setq *cost-cpu* 'isa.x86::znver5)
(format t "znver5, units of one item of each kind (the cheapest width over its lanes):~{ ~(~S~) ~,4F~}~%"
        (loop for k in '(:alu :mul :fadd :fma :fdiv32 :fdiv64 :div32 :load :libm)
              append (list k (cost-kind-units 'isa.x86::znver5 k))))
(slots '(:host :sw :cost :cpu :cores 16 :clock-mhz 5000)
       '(:host :vk :cost navi44 :device "0000:03:00.0")
       '(:host :vk :cost raphael :device "0000:11:00.0"))
(show "auto on a native build: sw (znver5, 16 cores at 5000 MHz) + vk RX 9060 XT + vk Radeon 610M"
      *kernel* '(64 4096 1048576) :gran 64)

(slots '(:host :sw :cost :cpu :cores 8) '(:host :mtl :cost air-apple-m5))
(show "sw + mtl: no clock for the CPU, no :fadd-fs for the M5" *kernel* '(4096) :gran 64)

(slots '(:host :sw :cost :cpu :dynamic t) '(:host :vk :cost generic-gpu :dynamic t))
(show "auto on the dynamic build model (CI): both priced at run time" *kernel* '(4096) :gran 64)

(slots '(:host :i915 :model tgl :cost generic-gpu :device "0000:00:02.0")
       '(:host :amdgpu :model gfx1201 :cost navi44 :device "0000:03:00.0"))
(show "i915 + amdgpu: the Intel slot on the generic model" *kernel* '(1048576) :gran 64)

(slots '(:host :voodoo :model voodoo2 :cost voodoo-v2) '(:host :voodoo :model voodoo2 :cost voodoo-v2)
       '(:host :voodoo :model voodoo2 :cost voodoo-v2) '(:host :voodoo :model voodoo2 :cost voodoo-v2))
(show "four Voodoo2s, a 640x480 frame of spans in scanline pairs (a pixel an item, a triangle's setup a launch)"
      '(:item ((:pixel . 1)) :launch ((:setup . 1))) '(1280 307200) :gran 1280)

;; GPU-SPLIT by hand (femtoseconds): slot 0 launch 0 and 1 an item, slot 1 launch 10 and 1 an item; 30 items end
;; at 20 (20 and 10); 6 items end at 6 on slot 0 alone (slot 1's launch, 10, is after it)
(let ((launch (make-array 8 :element-type 'u64 :initial-element 0))
      (per (make-array 8 :element-type 'u64 :initial-element 0))
      (out (make-array 8 :element-type 'u64 :initial-element 0)))
  (setf (aref launch 1) 10 (aref per 0) 1 (aref per 1) 1)
  (format t "split 30: ends ~D, ~D and ~D~%" (gpu-split 30 1 2 launch per out) (aref out 0) (aref out 1))
  (format t "split 6: ends ~D, ~D and ~D~%" (gpu-split 6 1 2 launch per out) (aref out 0) (aref out 1))
  ;; in groups of 4: 30 is 7 groups and 2: the shares are whole groups, the rest to the faster
  (setf (aref per 1) 2)
  (format t "split 30 by 4, slot 1 half as fast: ends ~D, ~D and ~D~%" (gpu-split 30 4 2 launch per out)
          (aref out 0) (aref out 1))
  (setf (aref per 0) 0)
  (format t "split 30, slot 0 out: ends ~D, ~D and ~D~%" (gpu-split 30 1 2 launch per out) (aref out 0) (aref out 1)))

;; The processor's clusters (src/core/cputopo.lisp): three processors, as cmake/cputopo.cmake writes them, and the
;; placement of a PS3's threads (the PPU's 2, the SPUs' 6, the audio, the sw slots' workers, a thread that waits
;; on I/O). Then the 9950X3D's clusters as sw slots beside the two GPUs, each with the cores its workers got.
(defun topo (title clusters)
  (setq *cpu-clusters* nil)
  (let ((i 0)) (dolist (c clusters) (register-cpu-cluster i c) (incf i)))
  (format t "~A~%" title)
  (let ((plan (topo-place '((ppu :need 2 :want :fast) (spu :need 6 :want :fast) (audio :want :slow)
                            (work :want :work) (io :want :slow)))))
    (dolist (p plan)
      (if (eq (second p) :fiber)
          (format t "  ~(~A~): a fiber on ~(~A~)~%" (first p) (third p)))
      (when (eq (second p) :os)
        (format t "  ~(~A~): ~D thread~:P the system places~%" (first p) (third p)))
      (unless (member (second p) '(:fiber :os))
          (format t "  ~(~A~): cluster ~D, cores ~{~D~^ ~}~%" (first p) (second p) (third p))))
    plan))

(topo "Ryzen 9 9950X3D: two CCDs of one clock, CCD0 with 96 MiB of L3"
      '((:kind "core" :cpus (0 1 2 3 4 5 6 7 16 17 18 19 20 21 22 23) :cores 8 :smt 2 :clock-mhz 5756 :l3-kib 98304
         :capacity 1024)
        (:kind "core" :cpus (8 9 10 11 12 13 14 15 24 25 26 27 28 29 30 31) :cores 8 :smt 2 :clock-mhz 5756
         :l3-kib 32768 :capacity 1024)))
(topo "Core i9-14900K: 8 P cores with SMT, 16 E cores (cpu_atom), one L3"
      '((:kind "core" :cpus (0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15) :cores 8 :smt 2 :clock-mhz 6000 :l3-kib 36864
         :capacity 1024)
        (:kind "atom" :cpus (16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31) :cores 16 :smt 1 :clock-mhz 4400
         :l3-kib 36864 :capacity 1024)))
(topo "a phone: 1 Cortex-X4, 3 A720, 4 A520 (cpu_capacity), one L3; the fast threads span the clusters"
      '((:kind "arm-0x41-0xd82" :cpus (7) :cores 1 :smt 1 :clock-mhz 3300 :capacity 1024)
        (:kind "arm-0x41-0xd81" :cpus (4 5 6) :cores 3 :smt 1 :clock-mhz 3150 :capacity 870)
        (:kind "arm-0x41-0xd80" :cpus (0 1 2 3) :cores 4 :smt 1 :clock-mhz 2270 :capacity 340)))

(defparameter *x3d* (topo "Ryzen 9 9950X3D, again for the plan" '((:kind "core" :cpus (0 1 2 3 4 5 6 7 16 17 18 19 20 21 22 23) :cores 8
                                              :smt 2 :clock-mhz 5756 :l3-kib 98304 :capacity 1024)
                                             (:kind "core" :cpus (8 9 10 11 12 13 14 15 24 25 26 27 28 29 30 31)
                                              :cores 8 :smt 2 :clock-mhz 5756 :l3-kib 32768 :capacity 1024))))
(slots '(:host :sw :cost :cpu :cluster 0) '(:host :sw :cost :cpu :cluster 1)
       '(:host :vk :cost navi44 :device "0000:03:00.0") '(:host :vk :cost raphael :device "0000:11:00.0"))
(gpu-slots-place *x3d* 'work)
(show "auto on the 9950X3D: CCD0 (its 8 cores the guest's) and CCD1 (7 workers) beside the two GPUs"
      *kernel* '(1048576) :gran 64)

;; The links (docs/multigpu.md, "The links"): a kernel that reads 64 bytes an item of the CPU's memory (16 loads of
;; 4 bytes, priced by each model's :load). The RX 9060 XT also moves them over PCIe 5.0 x16 (63015 MB/s, configure's
;; figure on this machine); the CPU's clusters and the Radeon 610M read them in place. The launch's other part is
;; the CPU's round trip of a submit and its wait, measured by tools/vkcost: navi22's (an RX 6700 XT) below; the
;; 610M's and the 9060 XT's are not measured yet (priced 0, named).
(defparameter *reader* '(:item ((:fadd . 64) (:mul . 8) (:load . 16)) :launch () :bytes 64))
(slots '(:host :sw :cost :cpu :cluster 0) '(:host :sw :cost :cpu :cluster 1)
       '(:host :vk :cost navi44 :device "0000:03:00.0" :memory :local :link-mbps 63015)
       '(:host :vk :cost raphael :device "0000:11:00.0" :memory :shared))
(gpu-slots-place *x3d* 'work)
(show "64 bytes an item of the CPU's memory: the dGPU behind PCIe, the iGPU and the CPU beside it"
      *reader* '(1048576 67108864) :gran 64)
(show "the same kernel with its bytes in the dGPU's own memory (no move)"
      (list* :bytes 0 *reader*) '(1048576) :gran 64)
(format t "navi22's submit and wait round trip, the CPU's: ~,1F us~%"
        (/ (cost-command-price 'isa.spirv::navi22 "vkWaitForFences" :group "submit+wait round trip" :metric :cpu)
           1000.0))
;; The same card's fadd time is derived (:fadd-from), so it is held against a dispatch measured on it: tools/vkcost's
;; heavy.comp, 1024 groups of 64, 15171.4 ns (its prices.csv). An invocation is 128 turns of a sine, an exponential, a
;; fract, three products and a sum; the loop's own steps are not counted.
(slots '(:host :vk :cost navi22 :memory :local))
(multiple-value-bind (launch per)
    (gpu-slot-price 0 '(:item ((:libm . 256) (:fround . 128) (:fmul . 384) (:fadd . 128)) :launch ()))
  (format t "navi22: a dispatch, its submit and its wait ~,2F us whatever its groups~%" (/ launch 1d9))
  (format t "navi22: a fadd ~D fs, from ~A; heavy.comp's 65536 invocations priced ~,1F us, measured 15.2~%"
          (gpu-unit-fs (find-cost-model 'isa.spirv::navi22) (gpu-slot 0))
          (getf (costm-props (find-cost-model 'isa.spirv::navi22)) :fadd-from)
          (/ (* per 65536) 1d9)))
(slots '(:host :vk :cost navi44 :memory :local))
(show "a dGPU whose link is not known" *reader* '(4096) :gran 64)

;; Contention (src/core/contend.lisp): the 64-byte kernel again on the 9950X3D's slots, under the host's model as
;; configure writes it. The DRAM's bandwidth not known: pessimistic, one slot at a time on it, so one slot alone
;; (the plan says which). Then a DRAM of 64000 MB/s, 700 per thousand of it under contention: the slots together,
;; their end the DRAM's when their bytes take longer than their work.
(slots '(:host :sw :cost :cpu :cluster 0 :uses (:dram)) '(:host :sw :cost :cpu :cluster 1 :uses (:dram))
       '(:host :vk :cost navi44 :device "0000:03:00.0" :memory :local :link-mbps 63015 :uses (:dram :link-2))
       '(:host :vk :cost raphael :device "0000:11:00.0" :memory :shared :uses (:dram)))
(gpu-slots-place *x3d* 'work)
(defcontend host0 :algorithm :share :resources ((:dram :mbps nil) (:link-2 :mbps 63015)))
(setq *gpu-contend* 'host0)
(show "the DRAM's bandwidth not known: pessimistic" *reader* '(1048576) :gran 64)
(show "... a kernel with no bytes of the CPU's memory does not contend" *kernel* '(1048576) :gran 64)
(defcontend host1 :algorithm :share :resources ((:dram :mbps 64000 :efficiency-permille 700) (:link-2 :mbps 63015)))
(setq *gpu-contend* 'host1)
(show "a DRAM of 64000 MB/s, 700 per thousand shared" *reader* '(1048576 67108864) :gran 64)
(setq *gpu-contend* nil)

;; the placement on a host with no thread affinity (DOS, macOS): the system places the threads
(setq *cpu-affinity* nil)
(topo "the 9950X3D's clusters, no affinity on the host" (mapcar #'cdr *cpu-clusters*))
(setq *cpu-affinity* t)
(format t "the hosts' affinity inside a device:~{ ~(~A~) ~(~A~)~^,~}~%"
        (loop for h in '(:sw :rocm :amdgpu :vk :mtl :voodoo :i915) append (list h (gpu-slot-affinity (list :host h)))))
