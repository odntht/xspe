;;;; cost.lisp - declarative Cell SPU (SPE) and MFC DMA cost model tests (spu_cost).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.spu)

(defun check (what ok)
  (unless ok (error "FAILED: ~A" what)))

;; 1. CELL-SPU is registered without clobbering *COST-CPU*
(check "cell-spu registered" (not (null (find-cost-model 'cell-spu nil))))
(check "*spu-cost* is cell-spu" (eq *spu-cost* 'cell-spu))
(check "*cost-cpu* preserved as generic-cpu" (eq *cost-cpu* 'generic-cpu))

;; 2. Even/Odd dual-pipe classification and CBE latencies
(dolist (spec '((a      :even :fx2  2  1.0)
                (selb   :even :fx2  2  1.0)
                (shl    :even :fx3  4  1.0)
                (fma    :even :sp   6  1.0)
                (mpy    :even :fint 7  1.0)
                (dfa    :even :dp   13 7.0)
                (shufb  :odd  :perm 4  1.0)
                (lqd    :odd  :ls   6  1.0)
                (stqd   :odd  :ls   6  1.0)
                (brnz   :odd  :br   4  1.0)
                (hbr    :odd  :br   4  1.0)
                (rdch   :odd  :chan 6  1.0)
                (wrch   :odd  :chan 6  1.0)))
  (destructuring-bind (mnem want-pipe want-cls want-lat want-rtp) spec
    (multiple-value-bind (e cls) (spu-insn-cost mnem)
      (check (format nil "~A pipe" mnem) (eq (spu-insn-pipe mnem) want-pipe))
      (check (format nil "~A class" mnem) (eq cls want-cls))
      (check (format nil "~A lat" mnem) (= (cost-lat e) want-lat))
      (check (format nil "~A rtp" mnem) (= (cost-rtp e) want-rtp))
      (format t "~8A pipe ~4A class ~5A lat ~2D rtp ~4,1F units ~D~%"
              mnem (spu-insn-pipe mnem) cls (cost-lat e) (cost-rtp e) (spu-insn-cost-units mnem)))))

;; 3. Core DEFCOSTKINDS integration (4x32-bit SIMD vs 2x64-bit DP stall)
(let ((fma-u (cost-kind-units 'cell-spu :fma))
      (dp-u  (cost-kind-units 'cell-spu :fdiv64)))
  (check "SPU 4-lane FMA = 0.25 cyc/lane" (< (abs (- fma-u 0.25d0)) 1d-6))
  (check "SPU 2-lane DP = 3.5 cyc/lane" (< (abs (- dp-u 3.5d0)) 1d-6))
  (format t "kind units: :fma ~,3F :fdiv64 ~,3F~%" fma-u dp-u))

;; 4. Strict 256 KiB Local Store residency check
(check "64 KiB fits in LS" (spu-ls-fits-p 65536))
(check "224 KiB fits in LS (with 32 KiB code)" (spu-ls-fits-p 229376))
(check "256 KiB overflows usable LS (with 32 KiB code)" (not (spu-ls-fits-p 262144)))
(format t "usable LS (32 KiB code): ~D B; fits 64K=~A 224K=~A 256K=~A~%"
        (spu-usable-ls-bytes) (spu-ls-fits-p 65536) (spu-ls-fits-p 229376) (spu-ls-fits-p 262144))

;; 5. MFC 16 KiB max single DMA chunking & DMA list requirement
(dolist (sz '(4096 16384 65536 262144))
  (multiple-value-bind (chunks list-p) (spu-dma-chunks sz)
    (check "chunk ceiling" (= chunks (ceiling sz 16384)))
    (check "list required iff >16 KiB" (eq list-p (> sz 16384)))
    (format t "DMA ~6D B -> ~2D chunk(s), list=~A, XDR get ~D ns~%"
            sz chunks list-p (spu-dma-time-ns sz :space :xdr :direction :get))))

;; 6. Interconnect asymmetry: LS<->LS fastest, XDR fast, GDDR3 write fast vs GDDR3 read cliff
(let ((t-ls   (spu-dma-time-ns 65536 :space :ls :direction :get))
      (t-xdr  (spu-dma-time-ns 65536 :space :xdr :direction :get))
      (t-gwr  (spu-dma-time-ns 65536 :space :gddr3 :direction :put))
      (t-grd  (spu-dma-time-ns 65536 :space :gddr3 :direction :get)))
  (check "LS <= XDR < GDDR3-put << GDDR3-get" (< t-ls t-xdr t-gwr t-grd))
  (check "GDDR3 readback > 200x slower than put" (> t-grd (* 200 t-gwr)))
  (format t "64 KiB MFC DMA (ns): LS=~D XDR=~D GDDR3-put=~D GDDR3-get=~D~%"
          t-ls t-xdr t-gwr t-grd))

;; 7. Workload scaling: 1 SPU vs 6 SPUs, and >256 KiB Local Store tiling/streaming
(multiple-value-bind (t1 b1)
    (spu-work-cost-ns :ops '((:fma . 16) (:load . 2) (:store . 1)) :items 16384
                      :input-bytes 65536 :output-bytes 65536 :spu-count 1)
  (multiple-value-bind (t6 b6)
      (spu-work-cost-ns :ops '((:fma . 16) (:load . 2) (:store . 1)) :items 16384
                        :input-bytes 65536 :output-bytes 65536 :spu-count 6)
    (check "64 KiB batch fits on 1 SPU" (getf b1 :ls-fits-p))
    (check "6 SPUs faster than 1 SPU" (< t6 t1))
    (format t "64 KiB SIMD batch: 1 SPU=~D ns (tiles ~D), 6 SPUs=~D ns (tiles ~D)~%"
            t1 (getf b1 :tiles) t6 (getf b6 :tiles))))

(multiple-value-bind (t-dbl b-dbl)
    (spu-work-cost-ns :ops '((:fma . 8) (:load . 2) (:store . 1)) :items 524288
                      :input-bytes 2097152 :output-bytes 2097152 :spu-count 1 :double-buffer-p t)
  (multiple-value-bind (t-sgl b-sgl)
      (spu-work-cost-ns :ops '((:fma . 8) (:load . 2) (:store . 1)) :items 524288
                        :input-bytes 2097152 :output-bytes 2097152 :spu-count 1 :double-buffer-p nil)
    (check "2 MiB does NOT fit in 1 SPU LS" (not (getf b-dbl :ls-fits-p)))
    (check "requires multi-tile streaming" (> (getf b-dbl :tiles) 1))
    (check "double-buffered streaming beats single-buffered" (< t-dbl t-sgl))
    (format t "2 MiB streaming (1 SPU): double-buf=~D ns (~D tiles) vs single-buf=~D ns (~D tiles)~%"
            t-dbl (getf b-dbl :tiles) t-sgl (getf b-sgl :tiles))))

;; How work reaches an SPU (wait.lisp): each event that a command gives is one that a wait or a poll takes, each resource that
;; one reads somebody writes, and of the three ways to hand over a word the watched line is the soonest answered.
(let ((calls (remove-if-not (lambda (c) (eq (caar c) :spu)) core::*api-calls*)))
  (flet ((all (key) (remove-duplicates (loop for c in calls for v = (getf (cdr c) key) append (if (listp v) v (list v))))))
    (check "each event is waited for" (and (null (set-difference (all :gives) (all :takes)))
                                        (null (set-difference (all :takes) (all :gives)))))
    (check "each resource read is written" (null (set-difference (all :reads) (all :writes)))))
  (let ((ways (sort (loop for c in calls when (eq (getf (cdr c) :gives) 'answer) collect (cons (getf (cdr c) :after) (cdar c)))
                    #'< :key #'car)))
    (format t "~D commands; a word to the SPU and its answer:~{ ~A~^,~}~%" (length calls)
            (mapcar (lambda (w) (format nil "~A ~D ns" (cdr w) (car w))) ways))
    (check "the line is the soonest" (string= (cdr (first ways)) "store to the line"))))

(format t "spu_cost: ok~%")
