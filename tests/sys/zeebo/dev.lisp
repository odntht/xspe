;;;; dev.lisp - unit tests for Zeebo SDRAM/VRAM/MMIO, MDP RGB565/XRGB8888 scan-out and BREW HLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :tests.zeebo.dev
  (:use :cl :core :lib :isa.a32 :sys.zeebo))

(in-package :tests.zeebo.dev)

(declaim (type u32 *fails*))
(defparameter *fails* 0)

(defun check (name ok)
  (unless ok
    (setq *fails* (+ *fails* 1))
    (format t "FAIL ~A~%" name))
  nil)

(defun run-tests ()
  (zeebo-reset)

  ;; 1. SDRAM, VRAM and MMIO read/write
  (zb-write32 #x00123400 #xCAFEBABE)
  (check "sdram-rw" (= (zb-read32 #x00123400) #xCAFEBABE))
  (zb-write16 +vram-base+ #xF800)
  (check "vram-rw" (= (zb-read16 +vram-base+) #xF800))
  (check "adreno-id" (= (zb-read32 (+ +mmio-base+ #x60)) #x01300000))
  (hw-set-pad #x00000055 #x004000C0)
  (check "pad-buttons" (= (zb-read32 (+ +mmio-base+ #x20)) #x00000055))
  (check "pad-stick" (= (zb-read32 (+ +mmio-base+ #x24)) #x004000C0))

  ;; 2. MDP scan-out: RGB565 and XRGB8888
  (zb-write16 (+ +vram-base+ 0) #xF800)      ; red
  (zb-write16 (+ +vram-base+ 2) #x07E0)      ; green
  (zb-write16 (+ +vram-base+ 4) #x001F)      ; blue
  (zeebo-latch)
  (check "mdp-565-r" (= (zeebo-pixel 0 0) #xFF0000))
  (check "mdp-565-g" (= (zeebo-pixel 1 0) #x00FF00))
  (check "mdp-565-b" (= (zeebo-pixel 2 0) #x0000FF))
  (zb-write32 (+ +mmio-base+ #x00) #x03)    ; enable + XRGB8888
  (zb-write32 (+ +mmio-base+ #x10) (* +screen-w+ 4))
  (zb-write32 +vram-base+ #x00123456)
  (zeebo-latch)
  (check "mdp-8888" (= (zeebo-pixel 0 0) #x123456))
  ;; the program chooses the size, up to 640 x 480, and the stride
  (zb-write32 (+ +mmio-base+ #x08) 1000)
  (zb-write32 (+ +mmio-base+ #x0C) 2)
  (zb-write32 (+ +mmio-base+ #x10) 4096)
  (zb-write32 (+ +vram-base+ 4096 (* 639 4)) #x00654321)
  (zeebo-latch)
  (check "mdp-size" (and (= (zeebo-size) (+ 640 (ash 2 16))) (= (zeebo-pixel 639 1) #x654321)))
  ;; any stride: a line that lies too far away is black, and the first one is there
  (zb-write32 (+ +mmio-base+ #x00) #x01)    ; RGB565
  (zb-write32 (+ +mmio-base+ #x0C) 480)
  (zb-write16 +vram-base+ #xF800)
  (dolist (stride '(#x01000000 #x02000000 #xFFFFFFFE))
    (zb-write32 (+ +mmio-base+ #x10) stride)
    (zeebo-latch)
    (check "mdp-far-lines" (and (= (zeebo-pixel 0 0) #xFF0000) (= (zeebo-pixel 0 1) 0) (= (zeebo-pixel 639 479) 0))))

  ;; 3. BREW vtable installation and direct SWI dispatch
  (zeebo-reset)
  (brew-install-tables)
  (check "ishell-vtbl" (= (zb-read32 +ishell-ptr+) (+ +ishell-ptr+ 16)))
  (setf (aref (arm-r *cpu*) 0) +ishell-ptr+
        (aref (arm-r *cpu*) 1) +clsid-display+
        (aref (arm-r *cpu*) 2) #x00200000)
  (brew-svc *cpu* #x12)
  (check "create-disp-rc" (= (aref (arm-r *cpu*) 0) 0))
  (check "create-disp-ptr" (= (zb-read32 #x00200000) +idisplay-ptr+))

  ;; 4. BREW .MOD container loader
  (let ((off +stage-base+))
    (declare (type u32 off))
    (dotimes (i 40) (mem-write 8 (+ off i) 0))
    ;; "BREW" magic, classId 0x0100ABCD, codeOff 32, codeSize 8, entryOff 0
    (mem-write 32 (+ off 0) #x57455242 :le)
    (mem-write 32 (+ off 4) #x0100ABCD :le)
    (mem-write 32 (+ off 8) 32 :le)
    (mem-write 32 (+ off 12) 8 :le)
    (mem-write 32 (+ off 16) 0 :le)
    (mem-write 32 (+ off 32) #xE1A00000 :le)
    (mem-write 32 (+ off 36) #xE12FFF1E :le)
    (check "mod-load" (= (zeebo-load-staged off 40) 0))
    (check "mod-fmt" (= *image-fmt* 1))
    (check "mod-clsid" (= *brew-class-id* #x0100ABCD))
    (check "mod-word" (= (zb-read32 +code-base+) #xE1A00000)))

  ;; A Thumb AddRef resumes at the halfword following SVC.
  (setq *entry-pc* (+ +code-base+ 1))
  (zb-write16 +code-base+ (isa-encode 'isa.a32::t16 'isa.a32::svc-t1 :imm8 #x10))
  (zeebo-boot)
  (check "thumb-svc" (and (= (zeebo-step) 0) (= (aref (arm-r *cpu*) 0) 2)
                          (= (arm-pc *cpu*) (+ +code-base+ 2)) (= (arm-exc *cpu*) 0)))
  (check "zero-unmapped" (= (+ *unmapped-reads* *unmapped-writes*) 0))
  (say 0 "zeebo_dev: " (udec *fails*) " failures")
  nil)

(run-tests)
