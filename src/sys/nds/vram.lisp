;;;; vram.lisp - the nine VRAM banks, where VRAMCNT puts them, and VRAM, the palettes and the OAM as the engines see them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The banks A to I (128, 128, 128, 128, 64, 16, 16, 32 and 16 KiB) lie one
;;;; after another at +VRAM-STORE+ (params.lisp), each at its place in the
;;;; LCDC space (GBATEK "DS Memory Control - VRAM" *(unverified)*). A bank is
;;;; seen in one space at a time: VRAMCNT_A..I (04000240h-04000249h, but
;;;; 04000247h, which is WRAMCNT) give each bank its enable bit (7), its mode
;;;; (bits 0-2: two bits for A, B, H and I) and its offset (bits 3-4). Where
;;;; each mode and offset puts a bank is [SCARLETNX-NDS] src/nds/board/memory.c's
;;;; table (which follows melonDS's GPU.cpp, MapVRAM_*), page by page:
;;;;
;;;;   space          size     unit   the ARM9 sees it at
;;;;   BG A           512 KiB  16 KiB 06000000h
;;;;   BG B           128 KiB  16 KiB 06200000h
;;;;   OBJ A          256 KiB  16 KiB 06400000h
;;;;   OBJ B          128 KiB  16 KiB 06600000h
;;;;   LCDC           656 KiB  16 KiB 06800000h
;;;;   BG ext pal A    32 KiB   8 KiB (the 2D engine's slots 0-3)
;;;;   BG ext pal B    32 KiB   8 KiB
;;;;   OBJ ext pal A    8 KiB   8 KiB
;;;;   OBJ ext pal B    8 KiB   8 KiB
;;;;   textures       512 KiB  16 KiB (the 3D engine's slots 0-3)
;;;;   texture pals    96 KiB  16 KiB
;;;;
;;;; *VRAM-PAGE* is every space's pages in one table: the guest address (in
;;;; the store) of the bank's bytes a page shows, or 0 where no bank is. Two
;;;; banks at one page: the later bank (in the order A to I) is the one seen,
;;;; as in [SCARLETNX-NDS] (the console ORs their reads, GBATEK *(unverified)*;
;;;; not described yet). A page with no bank reads 0 and takes no write.
;;;;
;;;; The GPU's interface (the brief of the DS port): (nds-vram-read width
;;;; space offset), (nds-vram-write width space offset value), offsets from
;;;; the space's start; (nds-pal-read width offset) and (nds-oam-read width
;;;; offset) in the 2 KiB at 05000000h and 07000000h.

(in-package :sys.nds)

(defconstant +vram-bga+ 0)
(defconstant +vram-bgb+ 1)
(defconstant +vram-obja+ 2)
(defconstant +vram-objb+ 3)
(defconstant +vram-lcdc+ 4)
(defconstant +vram-bgexta+ 5)
(defconstant +vram-bgextb+ 6)
(defconstant +vram-objexta+ 7)
(defconstant +vram-objextb+ 8)
(defconstant +vram-tex+ 9)
(defconstant +vram-texpal+ 10)
(defconstant +vram-spaces+ 11)
(defconstant +vram-pages+ 153)

(defmacro space-first (s)
  "the space's first page in *VRAM-PAGE*"
  `(case ,s (0 0) (1 32) (2 40) (3 56) (4 64) (5 105) (6 109) (7 113) (8 114) (9 115) (t 147)))
(defmacro space-size (s)
  `(case ,s (0 #x80000) (1 #x20000) (2 #x40000) (3 #x20000) (4 #xA4000) (5 #x8000) (6 #x8000)
     (7 #x2000) (8 #x2000) (9 #x80000) (t #x18000)))
(defmacro space-unit-shift (s)
  "log2 of the space's page: 8 KiB for the extended palettes' slots, else 16 KiB"
  `(if (and (>= ,s 5) (<= ,s 8)) 13 14))
(defmacro bank-size (b)
  `(case ,b ((0 1 2 3) #x20000) (4 #x10000) ((5 6 8) #x4000) (t #x8000)))
(defmacro bank-lcdc (b)
  "the bank's place in the LCDC space (and in the store)"
  `(case ,b (0 0) (1 #x20000) (2 #x40000) (3 #x60000) (4 #x80000) (5 #x90000) (6 #x94000) (7 #x98000)
     (t #xA0000)))

(declaim (type (simple-array u32 (153)) *vram-page*) (type (simple-array u8 (9)) *vramcnt*))
(defparameter *vram-page* (make-array 153 :element-type 'u32 :initial-element 0))
(defparameter *vramcnt* (make-array 9 :element-type 'u8 :initial-element 0))

(defun bank-at (space page bank size)
  "SIZE bytes of BANK from its start at SPACE's pages from PAGE on"
  (declare (type u8 space bank) (type u32 page size))
  (let* ((shift (space-unit-shift space)) (unit (ash 1 shift)) (pages (ash (space-size space) (- shift)))
         (first (space-first space)) (done 0) (p page))
    (declare (type u32 unit pages first done p))
    (loop while (and (< done size) (< p pages))
          do (setf (aref *vram-page* (+ first p)) (+ +vram-store+ (bank-lcdc bank) done))
             (setq done (+ done unit) p (+ p 1))))
  nil)

(defun vram-remap ()
  "every space's pages again, from VRAMCNT_A..I ([SCARLETNX-NDS] nds_vram_remap)"
  (dotimes (i +vram-pages+) (setf (aref *vram-page* i) 0))
  (dotimes (bank 9)
    (let* ((c (aref *vramcnt* bank)) (ofs (ldb (byte 2 3) c)) (size (bank-size bank))
           (mode (logand c (if (or (< bank 2) (>= bank 7)) 3 7))))
      (declare (type u8 c ofs mode) (type u32 size))
      (when (logbitp 7 c)
        (if (= mode 0)
            (bank-at +vram-lcdc+ (ash (bank-lcdc bank) -14) bank size)
            (cond ((< bank 4)                  ; A, B, C, D
                   (case mode
                     (1 (bank-at +vram-bga+ (* ofs 8) bank size))
                     (2 (when (< bank 2) (bank-at +vram-obja+ (* (logand ofs 1) 8) bank size)))
                     (3 (bank-at +vram-tex+ (* ofs 8) bank size))
                     (4 (when (= bank 2) (bank-at +vram-bgb+ 0 bank size))
                        (when (= bank 3) (bank-at +vram-objb+ 0 bank size)))
                     ;; C's and D's mode 2 is the ARM7's memory, which the ARM9 does not see (VRAM7-ADDR)
                     (t nil)))
                  ((= bank 4)                  ; E
                   (case mode
                     (1 (bank-at +vram-bga+ 0 bank size))
                     (2 (bank-at +vram-obja+ 0 bank size))
                     (3 (bank-at +vram-texpal+ 0 bank size))
                     (4 (bank-at +vram-bgexta+ 0 bank #x8000))
                     (t nil)))
                  ((< bank 7)                  ; F, G: 16 KiB pages 0, 1, 4, 5 by the offset
                   (let ((page (+ (logand ofs 1) (* (logand ofs 2) 2))))
                     (declare (type u32 page))
                     (case mode
                       (1 (bank-at +vram-bga+ page bank size) (bank-at +vram-bga+ (+ page 2) bank size))
                       (2 (bank-at +vram-obja+ page bank size) (bank-at +vram-obja+ (+ page 2) bank size))
                       (3 (bank-at +vram-texpal+ page bank size))
                       (4 (bank-at +vram-bgexta+ (* (logand ofs 1) 2) bank size))
                       (5 (bank-at +vram-objexta+ 0 bank #x2000))
                       (t nil))))
                  ((= bank 7)                  ; H
                   (case mode
                     (1 (bank-at +vram-bgb+ 0 bank size) (bank-at +vram-bgb+ 4 bank size))
                     (2 (bank-at +vram-bgextb+ 0 bank size))
                     (t nil)))
                  (t                           ; I
                   (case mode
                     (1 (bank-at +vram-bgb+ 2 bank size) (bank-at +vram-bgb+ 3 bank size)
                        (bank-at +vram-bgb+ 6 bank size) (bank-at +vram-bgb+ 7 bank size))
                     (2 (dotimes (p 8) (bank-at +vram-objb+ p bank size)))
                     (3 (bank-at +vram-objextb+ 0 bank #x2000))
                     (t nil))))))))
  nil)

;;; ---- what a line of the 2D engines reads, as marked by its writers ----------------------------------
;;; A bit for each 16 KiB of the VRAM store (0-40), one for the palettes, one for OAM, one for the spaces' pages. The
;;; CPUs, their DMA and the sound capture mark (PLAIN-WRITE), and VRAMCNT-WRITE; the display capture does not: the
;;; engine that writes there has the bytes. bands.lisp takes the marks.

(declaim (type u64 *picture-changed*))
(defconstant +changed-pal+ 41)
(defconstant +changed-oam+ 42)
(defconstant +changed-map+ 43)
(defconstant +changed-all+ (- (ash 1 44) 1))
(defparameter *picture-changed* +changed-all+)

(defun picture-wrote (g)
  "a CPU's write at the store's address G, in the palettes, in OAM or from the VRAM store up"
  (declare (type u32 g))
  (let ((bit (cond ((= (ash g -24) 5) +changed-pal+)
                   ((= (ash g -24) 7) +changed-oam+)
                   ((and (>= g +vram-store+) (< g (+ +vram-store+ +vram-size+))) (ash (- g +vram-store+) -14))
                   (t 64))))
    (declare (type u32 bit))
    (when (< bit 64) (setq *picture-changed* (logior *picture-changed* (wrap 64 (ash 1 bit))))))
  nil)

(defmacro mark-picture (g)
  "main memory and the work RAM, most of all writes, are past it with one test"
  `(when (or (= (logand (ash ,g -24) #xFD) 5) (>= ,g +vram-store+)) (picture-wrote ,g)))

(declaim (type u8 *textures-changed*))
(defparameter *textures-changed* 0)     ; 1: a bank became or was the 3D engine's since it last drew

(defmacro bank-textures-p (bank v)
  "bank A-G by VRAMCNT V the 3D engine's: its textures (A-D) or their palettes (E-G)"
  `(and (< ,bank 7) (logbitp 7 ,v) (= (logand ,v (if (< ,bank 2) 3 7)) 3)))

(defun vramcnt-write (bank v)
  "VRAMCNT of BANK (0-8) written: the spaces again when it changed. No CPU reaches a bank while it is the 3D
   engine's, so its textures change only where one is taken or given back"
  (declare (type u8 bank v))
  (let ((nv (logand v #x9F)) (old (aref *vramcnt* bank)))
    (declare (type u8 nv old))
    (unless (= old nv)
      (when (or (bank-textures-p bank old) (bank-textures-p bank nv)) (setq *textures-changed* 1))
      (setf (aref *vramcnt* bank) nv)
      (setq *picture-changed* (logior *picture-changed* (ash 1 +changed-map+)))
      (vram-remap)))
  nil)

;;; ---- a space's bytes --------------------------------------------------------------------------------

(defun vram-addr (space offset)
  "the store's guest address of OFFSET in SPACE, 0 where no bank is"
  (declare (type u8 space) (type u32 offset))
  (if (>= offset (space-size space))
      0
      (let* ((shift (space-unit-shift space))
             (e (aref *vram-page* (+ (space-first space) (ash offset (- shift))))))
        (declare (type u32 e))
        (if (= e 0) 0 (+ e (logand offset (- (ash 1 shift) 1)))))))

(defun nds-vram-read (width space offset)
  "WIDTH (8, 16, 32) bits at OFFSET of VRAM space SPACE (+VRAM-BGA+ ...), as the engines see it; 0 where no
   bank is"
  (declare (type u8 width space) (type u32 offset))
  (let ((a (vram-addr space offset)))
    (if (= a 0)
        0
        (case width
          (8 (mem-read 8 a :le))
          (16 (mem-read 16 (logand a #xFFFFFFFE) :le))
          (t (mem-read 32 (logand a #xFFFFFFFC) :le))))))

(defun nds-vram-write (width space offset value)
  "WIDTH bits of VALUE at OFFSET of SPACE (the display capture's write); nothing where no bank is"
  (declare (type u8 width space) (type u32 offset value))
  (let ((a (vram-addr space offset)))
    (unless (= a 0)
      (case width
        (8 (mem-write 8 a (logand value #xFF) :le))
        (16 (mem-write 16 (logand a #xFFFFFFFE) (logand value #xFFFF) :le))
        (t (mem-write 32 (logand a #xFFFFFFFC) value :le)))))
  nil)

(defun nds-pal-read (width offset)
  "WIDTH bits of the palettes (2 KiB at 05000000h: engine A's BG and OBJ, then engine B's) at OFFSET"
  (declare (type u8 width) (type u32 offset))
  (let ((a (+ +pal-base+ (logand offset #x7FF))))
    (case width
      (8 (mem-read 8 a :le))
      (16 (mem-read 16 (logand a #xFFFFFFFE) :le))
      (t (mem-read 32 (logand a #xFFFFFFFC) :le)))))

(defun nds-oam-read (width offset)
  "WIDTH bits of the OAM (2 KiB at 07000000h: engine A's, then engine B's) at OFFSET"
  (declare (type u8 width) (type u32 offset))
  (let ((a (+ +oam-base+ (logand offset #x7FF))))
    (case width
      (8 (mem-read 8 a :le))
      (16 (mem-read 16 (logand a #xFFFFFFFE) :le))
      (t (mem-read 32 (logand a #xFFFFFFFC) :le)))))

;;; ---- the ARM9's view: 06000000h-06FFFFFFh -----------------------------------------------------------

(defun vram-cpu-addr (a)
  "the store's guest address of the ARM9's VRAM address A, 0 where no bank is: bits 21-23 choose the space
   (BG A, BG B, OBJ A, OBJ B, then the LCDC space), each mirrored through its range *(unverified)*"
  (declare (type u32 a))
  (let ((r (ldb (byte 3 21) a)))
    (case r
      (0 (vram-addr +vram-bga+ (logand a #x7FFFF)))
      (1 (vram-addr +vram-bgb+ (logand a #x1FFFF)))
      (2 (vram-addr +vram-obja+ (logand a #x3FFFF)))
      (3 (vram-addr +vram-objb+ (logand a #x1FFFF)))
      (t (vram-addr +vram-lcdc+ (logand a #xFFFFF))))))

;;; ---- the ARM7's view: 06000000h-06FFFFFFh -----------------------------------------------------------

(defun vram7-bank (bank slot)
  "bank C (2) or D (3) is on, in mode 2, at the ARM7's 128 KiB SLOT (its offset's low bit)"
  (declare (type u8 bank) (type u32 slot))
  (let ((c (aref *vramcnt* bank)))
    (declare (type u8 c))
    (and (= (logand c #x87) #x82) (= (ldb (byte 1 3) c) slot))))

(defun vram7-addr (a)
  "the store's guest address of the ARM7's VRAM address A, 0 where no bank is: two slots of 128 KiB, mirrored
   (GBATEK \"DS Memory Control - VRAM\" *(unverified)*, [MELONDS] src/GPU.h's ReadVRAM_ARM7); with both banks at one
   slot D is the one seen, the later one, as in the other spaces"
  (declare (type u32 a))
  (let ((slot (ldb (byte 1 17) a)) (at (+ +vram-store+ (logand a #x1FFFF))))
    (declare (type u32 slot at))
    (cond ((vram7-bank 3 slot) (+ at (bank-lcdc 3)))
          ((vram7-bank 2 slot) (+ at (bank-lcdc 2)))
          (t 0))))

(defun vramstat ()
  "VRAMSTAT, the ARM7's 04000240h: bit 0 bank C is its, bit 1 bank D"
  (logior (if (= (logand (aref *vramcnt* 2) #x87) #x82) 1 0) (if (= (logand (aref *vramcnt* 3) #x87) #x82) 2 0)))

