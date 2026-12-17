;;;; mipsramwin.lisp - RAM window table, generated MIPS-BUS-READn readers, and in-window SAT miter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(define-guest-address-map isa.mips::r5900 isa.mips::mips-bus-read32
  :address 1 :size 2
  :windows ((:name :ram :clear #xD0000000 :mask #x01FFFFFF :align t :order :le
             :sizes (8 16 32 64 128))))

(defun test-mmio-fallback (bits a)
  (declare (type (unsigned-byte 8) bits) (type (unsigned-byte 32) a))
  (let ((tag (logior #x5A000000 (logand a #x00FFFFFF))))
    (cond ((= bits 8) (logand tag #xFF))
          ((= bits 16) (logand tag #xFFFF))
          ((= bits 32) tag)
          ((= bits 64) (logior (ash (wrap 32 (+ tag 1)) 32) tag))
          (t (logior (ash (wrap 32 (+ tag 3)) 96)
                     (ash (wrap 32 (+ tag 2)) 64)
                     (ash (wrap 32 (+ tag 1)) 32)
                     tag)))))

(isa.mips:define-mips-bus-window-readers
  :isa isa.mips::r5900
  :map isa.mips::mips-bus-read32
  :fallback test-mmio-fallback)

(defun assert-eq-val (label got want)
  (unless (= got want)
    (error "FAIL ~A: got ~X, want ~X" label got want)))

;; 1. Verify window table metadata and generated MIPS-BUS-READ8/16/32/64/128 readers
(let ((ws (guest-address-map-windows 'isa.mips::r5900 'isa.mips::mips-bus-read32)))
  (unless (= (length ws) 1)
    (error "FAIL: expected 1 declared RAM window, got ~D" (length ws)))
  (core:mem-write 128 #x00001000 #x112233445566778899AABBCCDDEEFF00 :le)
  ;; In-window and #x20000000 mirror reads hit RAM directly
  (assert-eq-val "bus read8 in-window" (isa.mips::mips-bus-read8 #x00001000) #x00)
  (assert-eq-val "bus read16 mirror" (isa.mips::mips-bus-read16 #x20001002) #xDDCC)
  (assert-eq-val "bus read32 mirror" (isa.mips::mips-bus-read32 #x20001004) #x99AABBCC)
  (assert-eq-val "bus read64 in-window" (isa.mips::mips-bus-read64 #x00001008) #x1122334455667788)
  (assert-eq-val "bus read128 mirror" (isa.mips::mips-bus-read128 #x20001000) #x112233445566778899AABBCCDDEEFF00)
  ;; Out-of-window reads dispatch through fallback
  (assert-eq-val "bus read8 oow" (isa.mips::mips-bus-read8 #x10000042) #x42)
  (assert-eq-val "bus read16 oow" (isa.mips::mips-bus-read16 #x30001234) #x1234)
  (assert-eq-val "bus read32 oow" (isa.mips::mips-bus-read32 #x80000055) #x5A000055)
  (assert-eq-val "bus read64 oow" (isa.mips::mips-bus-read64 #x10000010) #x5A0000115A000010)
  (assert-eq-val "bus read128 oow" (isa.mips::mips-bus-read128 #x30000020)
                 (test-mmio-fallback 128 #x30000020)))

;; 2. Verify SAT miter on every covered R5900 load over the declared RAM window
(let ((res (prove-mips-rec-ram-windows :x86 'isa.mips::r5900)))
  (when (null res)
    (error "FAIL: prove-mips-rec-ram-windows returned no proof rows"))
  (prove-report "r5900 -> x86-64, ram windows" res)
  (dolist (row res)
    (unless (eq (car (second row)) :proved)
      (error "FAIL: miter failed on ~A -> ~S" (first row) (second row)))))

;; 3. Verify :be + :sext32 KSEG0/KSEG1 window read miter (N64-style window)
(let* ((be-win '(:name :rdram :sext32 t :align t :order :be :sizes (8 16 32 64)
                 :range (#xDFFFFFFF #x80000000 #x00400000)))
       (va '(wrap 64 (+ (:reg 4) (sext 16 imm))))
       (fields '((rs . 5) (imm . 16))))
  (dolist (n '(8 16 32 64))
    (let* ((guard (guest-ram-window-guard be-win va :bytes (floor n 8) :bits 64 :align-p t :include-when nil))
           (phys (guest-ram-window-phys be-win va 64))
           (step-phys (guest-ram-window-step-phys be-win va 64))
           (guest-read (guest-ram-window-read-expr be-win n va 64))
           (host-read (if (> n 8)
                          `(wrap ,n (bswap ,n (core:mem-read ,n ,step-phys :le)))
                          `(core:mem-read ,n ,step-phys :le)))
           (r1 (prove-guest-ram-window-read 'isa.mips::r5900 be-win n phys step-phys
                                            :assume guard :fields fields :reg-width 64))
           (r2 (prove-guest-ram-window-read 'isa.mips::r5900 be-win n guest-read host-read
                                            :assume guard :fields fields :reg-width 64)))
      (unless (and (eq (car r1) :proved) (eq (car r2) :proved))
        (error "FAIL: :be/:sext32 miter (~D bits) failed: ~S / ~S" n r1 r2)))))

(format t "PASS~%")
