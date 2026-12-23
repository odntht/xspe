;;;; low.lisp - lowerable ARM11 end-to-end test for Zeebo BREW vtable + Adreno 130 HLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :tests.zeebo.low
  (:use :cl :core :lib :isa.a32 :sys.zeebo))

(in-package :tests.zeebo.low)

;; 74-word ARMv6 program exercising real BREW COM vtable dispatch (LDR+BLX) and Adreno 130 MMIO:
;; - stores R1 (classId) -> [00200000h], reads Adreno 130 ID [A0000060h] -> [00200004h]
;; - IShell->CreateInstance(IHeap) -> IHeap->Malloc(4096) -> [00200008h]
;; - IShell->CreateInstance(IGLES) -> glClearColor(0,0,255), glClear(1),
;;   glDrawRect(40,40,120,80,red), glDrawRect(160,120,80,80,green)
;; - reads GLES draw count [A0000070h] -> [0020000Ch], stores pIGLES -> [00200010h],
;;   sentinel 5A454542h ("ZEEB") -> [00200014h]
;; - IGLES->eglSwapBuffers(), IShell->CloseApplet(0)
(declaim (type (simple-array u32 (74)) *zeebo-prog*))
(defparameter *zeebo-prog*
  (make-array 74 :element-type 'u32 :initial-contents
    '(#xE1A05000 #xE3A04602 #xE5841000
      #xE3A064A0 #xE5960060 #xE5840004
      #xE1A00005 #xE3A01401 #xE3811A01 #xE3811002 #xE2842020
      #xE590C000 #xE59CC008 #xE12FFF3C
      #xE5940020 #xE3A01A01 #xE590C000 #xE59CC008 #xE12FFF3C #xE5840008
      #xE1A00005 #xE3A01401 #xE3811A01 #xE3811004 #xE2842024
      #xE590C000 #xE59CC008 #xE12FFF3C #xE5947024
      #xE1A00007 #xE3A01000 #xE3A02000 #xE3A030FF #xE590C000 #xE59CC008 #xE12FFF3C
      #xE1A00007 #xE3A01001 #xE590C000 #xE59CC00C #xE12FFF3C
      #xE1A00007 #xE3A01028 #xE3811828 #xE3A02078 #xE3822850 #xE3A03CF8
      #xE590C000 #xE59CC010 #xE12FFF3C
      #xE1A00007 #xE3A010A0 #xE3811878 #xE3A02050 #xE3822850 #xE3A03E7E
      #xE590C000 #xE59CC010 #xE12FFF3C
      #xE5960070 #xE584000C #xE5847010 #xE59F0024 #xE5840014
      #xE1A00007 #xE590C000 #xE59CC014 #xE12FFF3C
      #xE1A00005 #xE3A01000 #xE590C000 #xE59CC014 #xE12FFF3C
      #x5A454542)))

(define-entry main "main" ()
  (zeebo-reset)
  ;; Build a BREW .MOD container in the staging buffer
  (dotimes (i 32) (mem-write 8 (+ +stage-base+ i) 0))
  (mem-write 32 (+ +stage-base+ 0) #x57455242 :le) ; "BREW"
  (mem-write 32 (+ +stage-base+ 4) #x0100BEEF :le) ; classId
  (mem-write 32 (+ +stage-base+ 8) 32 :le)         ; codeOff
  (mem-write 32 (+ +stage-base+ 12) (* 74 4) :le)  ; codeSize
  (mem-write 32 (+ +stage-base+ 16) 0 :le)         ; entryOff
  (dotimes (i 74)
    (mem-write 32 (+ +stage-base+ 32 (* i 4)) (aref *zeebo-prog* i) :le))
  (zeebo-load-staged +stage-base+ (+ 32 (* 74 4)))
  (zeebo-boot)
  (setq *frame-limit* 2)
  (zeebo-run)
  (say 0 "zeebo: stop " (udec *zeebo-stop*) " exit " (udec *exit-code*)
       " frames " (udec *frames*) " brew " (udec *brew-calls*))
  (say 0 "size " (udec *mdp-w*) "x" (udec *mdp-h*) " hash " (hex (zeebo-frame-hash) 16))
  (say 0 "clsid " (hex (zb-peek32 #x00200000) 8)
       " gpu " (hex (zb-peek32 #x00200004) 8)
       " heap " (hex (zb-peek32 #x00200008) 8)
       " draws " (udec (zb-peek32 #x0020000C))
       " gles " (hex (zb-peek32 #x00200010) 8)
       " sentinel " (hex (zb-peek32 #x00200014) 8))
  (say 0 "pixels " (hex (zeebo-pixel 10 10) 6)
       " " (hex (zeebo-pixel 60 60) 6)
       " " (hex (zeebo-pixel 180 140) 6))
  (say 0 "unmapped " (udec (+ *unmapped-reads* *unmapped-writes*)))
  0)
