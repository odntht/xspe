;;;; disc.lisp - synthetic encrypted Wii disc image boot, partition decryption and /dev/di + /dev/es IOS IPC tests.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Builds a small 416 KiB (#x68000) synthetic encrypted Wii ISO in memory
;;;; (registered via ref-host-file-put) with a Wii disc header (5D1C9EA3h),
;;;; partition table at 40000h, DATA partition at 50000h (ticket with AES-128-CBC
;;;; encrypted title key, TMD at 502C0h, and two AES-128-CBC encrypted clusters
;;;; at 58000h..67FFFh). Boots via (dol-load 0) + (dol-boot), runs guest
;;;; Broadway code that issues /dev/di DVDLowRead across the cluster boundary
;;;; into MEM2, then exercises /dev/di ioctls, DVDLowOpenPartition ioctlv,
;;;; and /dev/es ES_GETTITLEID.

(in-package :sys.gc)

(defun w32 (pa v) (gc-write32 pa v))
(defun r32 (pa) (gc-read32 pa))
(defun w8 (pa v) (gc-write8 pa v))

(defun put-be32 (vec off v)
  (setf (aref vec off) (ldb (byte 8 24) v)
        (aref vec (+ off 1)) (ldb (byte 8 16) v)
        (aref vec (+ off 2)) (ldb (byte 8 8) v)
        (aref vec (+ off 3)) (ldb (byte 8 0) v)))

(defun write-cstr (pa s)
  (dotimes (i (length s))
    (w8 (+ pa i) (char-code (char s i))))
  (w8 (+ pa (length s)) 0))

;; Guest Broadway program loaded from the encrypted Wii partition's main DOL at 80004000h:
;;   - opens "/dev/di" via Hollywood IPC (CD000000h)
;;   - issues IOS_IOCTL #x71 (DVDLowRead) of 64 bytes at logical offset 7BF0h (straddling cluster 0/1)
;;     into MEM2 physical 10010000h
;;   - closes /dev/di fd
;;   - stores open fd, read rc, close rc at MEM2 90020000h..90020008h
(defparameter *wii-guest-code*
  (ppu-assemble
    '((lis 3 #xCD00)                                        ; r3 = Hollywood IPC base
      (lis 31 #x9002)                                       ; r31 = results at 90020000h (phys 10020000h)
      ;; Write "/dev/di\0" at D0002000h (phys 10002000h)
      (lis 5 #xD000) (ori 5 5 #x2000)
      (lis 6 #x2F64) (ori 6 6 #x6576) (stw 6 0 5)           ; "/dev"
      (lis 6 #x2F64) (ori 6 6 #x6900) (stw 6 4 5)           ; "/di\0"
      ;; IOS_OPEN "/dev/di" (IPC block at phys 10002100h)
      (lis 5 #xD000) (ori 5 5 #x2100)
      (li 6 1) (stw 6 0 5)                                  ; cmd = IOS_OPEN
      (li 6 -1) (stw 6 4 5)
      (li 6 0) (stw 6 8 5)
      (lis 6 #x1000) (ori 6 6 #x2000) (stw 6 12 5)          ; path = 10002000h
      (li 6 0) (stw 6 16 5)
      (lis 6 #x1000) (ori 6 6 #x2100) (stw 6 0 3)           ; HW_IPC_PPCMSG
      (li 6 1) (stw 6 4 3)                                  ; X1
      (lwz 10 4 5)                                          ; r10 = fd
      (stw 10 0 31)
      (li 6 6) (stw 6 4 3)                                  ; clear Y1/Y2
      ;; DI input buffer at phys 10002200h: cmd=71000000h, len=40h, word_off=7BF0h>>2 (1EFCh)
      (lis 7 #xD000) (ori 7 7 #x2200)
      (lis 6 #x7100) (stw 6 0 7)
      (li 6 #x40) (stw 6 4 7)
      (li 6 #x1EFC) (stw 6 8 7)
      ;; IOS_IOCTL #x71 (DVDLowRead) -> out phys 10010000h
      (li 6 6) (stw 6 0 5)                                  ; cmd = IOS_IOCTL
      (li 6 -1) (stw 6 4 5)
      (stw 10 8 5)                                          ; fd
      (li 6 #x71) (stw 6 12 5)                              ; ioctl = DVDLowRead
      (lis 6 #x1000) (ori 6 6 #x2200) (stw 6 16 5)          ; in_pa
      (li 6 #x20) (stw 6 20 5)                              ; in_len
      (lis 6 #x1001) (stw 6 24 5)                           ; out_pa = 10010000h
      (li 6 #x40) (stw 6 28 5)                              ; out_len = 64
      (lis 6 #x1000) (ori 6 6 #x2100) (stw 6 0 3)
      (li 6 1) (stw 6 4 3)
      (lwz 9 4 5)
      (stw 9 4 31)                                          ; read rc (expect 1)
      (li 6 6) (stw 6 4 3)
      ;; IOS_CLOSE
      (li 6 2) (stw 6 0 5)
      (li 6 -1) (stw 6 4 5)
      (stw 10 8 5)
      (lis 6 #x1000) (ori 6 6 #x2100) (stw 6 0 3)
      (li 6 1) (stw 6 4 3)
      (lwz 9 4 5)
      (stw 9 8 31)                                          ; close rc (expect 0)
      (li 6 6) (stw 6 4 3)
      spin (b spin))
    #x80004000))

(defun make-synthetic-wii-iso ()
  "416 KiB (#x68000) synthetic encrypted Wii ISO with 1 DATA partition and 2 encrypted clusters"
  (let ((img (make-array #x68000 :element-type '(unsigned-byte 8) :initial-element 0))
        (plain (make-array #xF800 :element-type '(unsigned-byte 8) :initial-element 0))
        (tkey (make-array 16 :element-type '(unsigned-byte 8)
                          :initial-contents '(#x01 #x23 #x45 #x67 #x89 #xAB #xCD #xEF
                                              #xFE #xDC #xBA #x98 #x76 #x54 #x32 #x10)))
        (tmp (stage-alloc #x8100)))
    ;; 00000h: Wii disc header
    (put-be32 img #x0000 #x524D4745)                        ; GameID "RMGE"
    (put-be32 img #x0004 #x30310000)                        ; maker "01"
    (put-be32 img #x0018 +wii-magic+)                       ; Wii magic 5D1C9EA3h
    ;; 40000h: partition table group 0 (1 partition at 40020h -> DATA partition at 50000h)
    (put-be32 img #x40000 1)
    (put-be32 img #x40004 (ash #x40020 -2))
    (put-be32 img #x40020 (ash #x50000 -2))
    (put-be32 img #x40024 0)                                ; type 0 = DATA
    ;; 50000h: partition header + ticket (Title ID 00010000-524D4745)
    (put-be32 img #x501DC #x00010000)
    (put-be32 img #x501E0 #x524D4745)
    ;; Encrypt title key with the common key and IV = Title ID || 8 zero bytes
    (dotimes (i 8)
      (mem-write 8 (+ tmp i) (aref img (+ #x501DC i)))
      (mem-write 8 (+ tmp 8 i) 0))
    (dotimes (i 16)
      (mem-write 8 (+ tmp #x10 i) (aref tkey i)))
    (aes-set-key-table *wii-common-key* 0 128)
    (aes-set-iv tmp)
    (aes-cbc-encrypt (+ tmp #x10) 16)
    (dotimes (i 16)
      (setf (aref img (+ #x501BF i)) (mem-read 8 (+ tmp #x10 i))))
    ;; Partition metadata: TMD at 502C0h (200h bytes), data at 58000h (10000h bytes = 2 clusters)
    (put-be32 img #x502A4 #x200)
    (put-be32 img #x502A8 (ash #x2C0 -2))
    (put-be32 img #x502B8 (ash #x8000 -2))
    (put-be32 img #x502BC (ash #x10000 -2))
    ;; 502C0h: synthetic TMD
    (put-be32 img #x502C0 #x00010001)
    (put-be32 img (+ #x502C0 #x18C) #x00010000)
    (put-be32 img (+ #x502C0 #x190) #x524D4745)
    ;; Build plaintext logical partition data (boot.bin, bi2.bin, DOL, FST, cross-cluster payload)
    (put-be32 plain #x0000 #x524D4745)
    (put-be32 plain #x0004 #x30310000)
    (put-be32 plain #x0018 +wii-magic+)
    ;; Wii boot.bin 0420h..042Ch: 4-byte word offsets and sizes
    (put-be32 plain #x0420 (ash #x2800 -2))
    (put-be32 plain #x0424 (ash #x3800 -2))
    (put-be32 plain #x0428 (ash #x0040 -2))
    (put-be32 plain #x042C (ash #x0040 -2))
    ;; bi2.bin at 0440h
    (put-be32 plain #x0444 #x01800000)
    (put-be32 plain #x0458 1)
    ;; Main DOL at 2800h -> text0 at 80004000h, BSS at 80005000h (32 bytes)
    (let ((n (length *wii-guest-code*)))
      (put-be32 plain (+ #x2800 #x00) #x0100)
      (put-be32 plain (+ #x2800 #x48) #x80004000)
      (put-be32 plain (+ #x2800 #x90) (* 4 n))
      (put-be32 plain (+ #x2800 #xD8) #x80005000)
      (put-be32 plain (+ #x2800 #xDC) #x20)
      (put-be32 plain (+ #x2800 #xE0) #x80004000)
      (dotimes (i n)
        (put-be32 plain (+ #x2900 (* 4 i)) (nth i *wii-guest-code*))))
    ;; FST at 3800h
    (put-be32 plain #x3800 #x01000000)
    (put-be32 plain #x3808 1)
    (put-be32 plain #x380C #x5A5AA5A5)
    ;; 64-byte payload at 7BF0h..7C2Fh (16 bytes in cluster 0, 48 bytes in cluster 1)
    (dotimes (i 16)
      (put-be32 plain (+ #x7BF0 (* 4 i)) (+ #xCAFE0000 i)))
    ;; Encrypt both clusters with the title key and each cluster's raw 3D0h..3DFh IV
    (dotimes (c 2)
      (let ((raw-off (+ #x58000 (* c +wii-cluster-raw+)))
            (log-off (* c +wii-cluster-data+)))
        (dotimes (i +wii-cluster-hdr+) (mem-write 8 (+ tmp i) 0))
        (dotimes (i 16) (mem-write 8 (+ tmp #x3D0 i) (logand (+ #xA0 (* c 16) i) #xFF)))
        (dotimes (i +wii-cluster-data+)
          (mem-write 8 (+ tmp +wii-cluster-hdr+ i) (aref plain (+ log-off i))))
        (aes-set-key-table tkey 0 128)
        (aes-set-iv (+ tmp #x3D0))
        (aes-cbc-encrypt (+ tmp +wii-cluster-hdr+) +wii-cluster-data+)
        (dotimes (i +wii-cluster-raw+)
          (setf (aref img (+ raw-off i)) (mem-read 8 (+ tmp i))))))
    img))

;; Helper for host-driven Hollywood IOS IPC calls in MEM2
(defun ipc-call (req-pa)
  (w32 #x0D000000 req-pa)
  (w32 #x0D000004 1)
  (let ((res (r32 (+ req-pa 4))))
    (w32 #x0D000004 6)
    res))

(defun ipc-open (path)
  (write-cstr #x10003000 path)
  (w32 #x10003100 1)
  (w32 #x10003104 #xFFFFFFFF)
  (w32 #x10003108 0)
  (w32 #x1000310C #x10003000)
  (w32 #x10003110 0)
  (ipc-call #x10003100))

(defun ipc-close (fd)
  (w32 #x10003100 2)
  (w32 #x10003104 #xFFFFFFFF)
  (w32 #x10003108 fd)
  (ipc-call #x10003100))

(defun ipc-ioctl (fd ioctl in-pa in-len out-pa out-len)
  (w32 #x10003100 6)
  (w32 #x10003104 #xFFFFFFFF)
  (w32 #x10003108 fd)
  (w32 #x1000310C ioctl)
  (w32 #x10003110 in-pa)
  (w32 #x10003114 in-len)
  (w32 #x10003118 out-pa)
  (w32 #x1000311C out-len)
  (ipc-call #x10003100))

(defun ipc-ioctlv (fd ioctl in-cnt out-cnt vec-pa)
  (w32 #x10003100 7)
  (w32 #x10003104 #xFFFFFFFF)
  (w32 #x10003108 fd)
  (w32 #x1000310C ioctl)
  (w32 #x10003110 in-cnt)
  (w32 #x10003114 out-cnt)
  (w32 #x10003118 vec-pa)
  (ipc-call #x10003100))

;; 1. Boot the synthetic encrypted Wii ISO via dol-load + dol-boot
(gc-reset)
(mem-write 32 #x5000 #xDEADBEEF)
;; the common key is one made up for this test, given as a user gives theirs
(ref-host-file-put "made-up.keys" (map 'vector #'char-code (format nil "wii_common_key = 000102030405060708090A0B0C0D0E0F~%")))
(let ((path (stage-alloc 16))) (wii-keys-load path (put-literal path "made-up.keys")))
(ref-host-file-put "synthetic-wii.iso" (make-synthetic-wii-iso))
(setq *ref-host-args* '("synthetic-wii.iso"))

(let ((rc (dol-load 0)))
  (dol-boot)
  (format t "boot: rc ~D entry ~8,'0X id ~8,'0X magic ~8,'0X bss ~8,'0X~%"
          rc *dol-entry* (r32 #x00) (r32 #x18) (r32 #x5000))
  (format t "lowmem: arenaLo ~8,'0X arenaHi ~8,'0X fst ~8,'0X/~X bi2 ~8,'0X wii3108 ~8,'0X wii3180 ~8,'0X ~8,'0X ipc ~8,'0X-~8,'0X~%"
          (r32 #x30) (r32 #x34) (r32 #x38) (r32 #x3C) (r32 #xF4)
          (r32 #x3108) (r32 #x3180) (r32 #x3184) (r32 #x3130) (r32 #x3134))
  (let ((fst-pa (logand (r32 #x38) #x3FFFFFFF))
        (bi2-pa (logand (r32 #xF4) #x3FFFFFFF)))
    (format t "tables: fst ~8,'0X ~8,'0X, bi2 sim ~8,'0X country ~D~%"
            (r32 fst-pa) (r32 (+ fst-pa #xC)) (r32 (+ bi2-pa 4)) (r32 (+ bi2-pa #x18)))))

;; 2. Run guest Broadway DOL: opens /dev/di, issues DVDLowRead across cluster 0/1 into MEM2 10010000h
(setq *insn-limit* 120 *frame-limit* 0)
(gc-run)
(format t "guest: fd ~D read-rc ~D close-rc ~D data ~8,'0X ~8,'0X ~8,'0X ~8,'0X~%"
        (r32 #x10020000) (r32 #x10020004) (r32 #x10020008)
        (r32 #x10010000) (r32 #x1001000C) (r32 #x10010010) (r32 #x1001003C))

;; 3. Exercise /dev/di ioctls and DVDLowOpenPartition ioctlv
(let ((di (ipc-open "/dev/di")))
  ;; Inquiry (#x12)
  (let ((rc (ipc-ioctl di #x12 #x10003200 #x20 #x10003300 #x20)))
    (format t "di-inq: rc ~D ~8,'0X ~8,'0X~%" rc (r32 #x10003300) (r32 #x10003304)))
  ;; ReadDiskID (#x70)
  (let ((rc (ipc-ioctl di #x70 #x10003200 #x20 #x10003300 #x20)))
    (format t "di-id: rc ~D ~8,'0X ~8,'0X ~8,'0X~%" rc (r32 #x10003300) (r32 #x10003304) (r32 #x10003318)))
  ;; CoverRegister (#x7A), CoverStatus (#x88), StatusReg (#x95), ControlReg (#x96), Reset (#x8A), ClearCvrInt (#x86), StopMotor (#xE3)
  (let ((rc-cvr (ipc-ioctl di #x7A 0 0 #x10003300 4))
        (cvr (r32 #x10003300))
        (rc-st (ipc-ioctl di #x88 0 0 #x10003304 4))
        (st (r32 #x10003304))
        (rc-sr (ipc-ioctl di #x95 0 0 #x10003308 4))
        (rc-cr (ipc-ioctl di #x96 0 0 #x1000330C 4))
        (rc-rst (ipc-ioctl di #x8A 0 0 0 0))
        (rc-clr (ipc-ioctl di #x86 0 0 0 0))
        (rc-stp (ipc-ioctl di #xE3 0 0 0 0)))
    (format t "di-ctl: cvr ~D/~D st ~D/~D misc ~D ~D ~D ~D ~D~%"
            rc-cvr cvr rc-st st rc-sr rc-cr rc-rst rc-clr rc-stp))
  ;; UnencryptedRead (#x8D): read partition table at 40000h (16 bytes)
  (w32 #x10003200 #x8D000000)
  (w32 #x10003204 #x10)
  (w32 #x10003208 (ash #x40000 -2))
  (let ((rc (ipc-ioctl di #x8D #x10003200 #x20 #x10003300 #x10)))
    (format t "di-raw: rc ~D cnt ~D tbl ~8,'0X~%" rc (r32 #x10003300) (ash (r32 #x10003304) 2)))
  ;; Seek (#xAB): valid offset then out-of-range, then RequestError (#xE0) twice
  (w32 #x10003200 #xAB000000)
  (w32 #x10003204 (ash #x50000 -2))
  (let ((rc-ok (ipc-ioctl di #xAB #x10003200 #x20 0 0)))
    (w32 #x10003204 (ash #x80000 -2))
    (let* ((rc-bad (ipc-ioctl di #xAB #x10003200 #x20 0 0))
           (rc-e1 (ipc-ioctl di #xE0 0 0 #x10003300 4))
           (err1 (r32 #x10003300))
           (rc-e2 (ipc-ioctl di #xE0 0 0 #x10003304 4))
           (err2 (r32 #x10003304)))
      (format t "di-seek: ok ~D bad ~D err ~D/~8,'0X cleared ~D/~8,'0X~%"
              rc-ok rc-bad rc-e1 err1 rc-e2 err2)))
  ;; ClosePartition (#x8C), verify DVDLowRead (#x71) fails while closed, then reopen via ioctlv #x8B
  (let ((rc-cls (ipc-ioctl di #x8C 0 0 0 0)))
    (w32 #x10003200 #x71000000)
    (w32 #x10003204 #x20)
    (w32 #x10003208 0)
    (let ((rc-closed (ipc-ioctl di #x71 #x10003200 #x20 #x10003300 #x20)))
      ;; DVDLowOpenPartition (#x8B): 1 in (cmd+part_off>>2), 2 out (TMD -> 10003400h, ES status -> 10003600h)
      (w32 #x10003200 #x8B000000)
      (w32 #x10003204 (ash #x50000 -2))
      (w32 #x10003280 #x10003200) (w32 #x10003284 #x20)
      (w32 #x10003288 #x10003400) (w32 #x1000328C #x200)
      (w32 #x10003290 #x10003600) (w32 #x10003294 4)
      (w32 #x10003600 #xDEADBEEF)
      (let* ((rc-open (ipc-ioctlv di #x8B 1 2 #x10003280))
             (tmd-sig (r32 #x10003400))
             (tmd-tid-hi (r32 (+ #x10003400 #x18C)))
             (tmd-tid-lo (r32 (+ #x10003400 #x190)))
             (es-st (r32 #x10003600)))
        (w32 #x10003200 #x71000000)
        (w32 #x10003204 #x20)
        (w32 #x10003208 0)
        (let ((rc-reopen (ipc-ioctl di #x71 #x10003200 #x20 #x10003300 #x20)))
          (format t "di-part: close ~D closed-read ~D open ~D tmd ~8,'0X ~8,'0X-~8,'0X es ~D read ~D/~8,'0X~%"
                  rc-cls rc-closed rc-open tmd-sig tmd-tid-hi tmd-tid-lo es-st rc-reopen (r32 #x10003300))))))
  (ipc-close di))

;; 4. /dev/es ES_GETTITLEID (#x20) returns the open partition's Title ID
(let ((es (ipc-open "/dev/es")))
  (w32 #x10003280 #x10003300) (w32 #x10003284 8)
  (let ((rc (ipc-ioctlv es #x20 0 1 #x10003280)))
    (format t "es-tid: rc ~D tid ~8,'0X-~8,'0X unknown ~D unmapped ~D~%"
            rc (r32 #x10003300) (r32 #x10003304) *io-unknown-count* *gc-unmapped*))
  (ipc-close es))
