;; Switch 1 Horizon bring-up fixes:
;; 1. kernel/vmem: GetInfo 6 (vm-total) never below GetInfo 7 (vm-used), vm-budget uninflated
;; 2. service/audio: audout:u AppendAudioOutBuffer ignores uninitialized data_offset (+0x20)
;; 3. fs/files + service/fsp: OpenReadOnlySaveDataFileSystem (cmd 53) enforces WriteUnpermitted
;; 4. nn/prepo: AddSessionId hook (SDK >= 9.0.0) invokes guest PlayReport::Add with zero Any64BitId
(in-package :os.horizon.ipc)

(defparameter +base+ #x200000)

(defun check-eq (label got want)
  (unless (equal got want)
    (error "FAIL ~A: got ~S want ~S" label got want))
  (format t "ok ~A~%" label))

(boot)

;;; ---- 1. kernel/vmem: vm-total never below vm-used -------------------------------------------
(format t "---- vmem total clamp~%")
(let ((orig-code os.horizon.kernel::*vm-code*)
      (orig-sysres os.horizon:*npdm-sysres*)
      (reach (os.horizon.kernel::vm-pool-reach))
      (cpu0 (aref os.horizon.kernel:*k-cpu* 0)))
  (unwind-protect
      (progn
        (check-eq "normal vm-total equals pool reach" (os.horizon.kernel::vm-total) reach)
        (setq os.horizon.kernel::*vm-code* (+ reach #x200000)
              os.horizon:*npdm-sysres* #x100000)
        (let ((used (os.horizon.kernel::vm-used))
              (total (os.horizon.kernel::vm-total))
              (budget (os.horizon.kernel::vm-budget)))
          (check-eq "clamped vm-total equals vm-used when used > reach" total used)
          (check-eq "vm-budget stays 0 when fixed >= reach" budget 0)
          (setf (aref (isa.a64:a64-x cpu0) 1) 6
                (aref (isa.a64:a64-x cpu0) 2) #xFFFF8001
                (aref (isa.a64:a64-x cpu0) 3) 0)
          (os.horizon.kernel::svc-get-info cpu0)
          (check-eq "GetInfo 6 matches clamped vm-used"
                    (list (aref (isa.a64:a64-x cpu0) 0) (aref (isa.a64:a64-x cpu0) 1))
                    (list 0 used))
          (setf (aref (isa.a64:a64-x cpu0) 1) 21
                (aref (isa.a64:a64-x cpu0) 2) #xFFFF8001
                (aref (isa.a64:a64-x cpu0) 3) 0)
          (os.horizon.kernel::svc-get-info cpu0)
          (check-eq "GetInfo 21 does not underflow"
                    (list (aref (isa.a64:a64-x cpu0) 0) (aref (isa.a64:a64-x cpu0) 1))
                    (list 0 (- used #x100000)))))
    (setq os.horizon.kernel::*vm-code* orig-code
          os.horizon:*npdm-sysres* orig-sysres)))

;;; ---- 2. service/audio: audout:u AppendAudioOutBuffer ignores data_offset --------------------
(format t "---- audout data_offset~%")
(let* ((aom (open-service "audout:u"))
       (pcm (+ +buf+ #x2000))
       (hdr (+ +buf+ #x4000)))
  (put-string (+ +buf+ #x100) "DeviceOut" #x100)
  (put-string (+ +buf+ #x200) "" #x100)
  (request 4 1 (list 48000 2 0 0) :pid t :copy (list #xFFFF8001)
           :a (list (list (+ +buf+ #x100) #x100))
           :b (list (list (+ +buf+ #x200) #x100)))
  (ask aom "OpenAudioOut" 4)
  (let ((ao (first *handles*)))
    (dotimes (i 480) (ww32 (+ pcm (* i 4)) #xFC1803E8))
    (dolist (bad-off '(1 2 #xFFFFFFFF #xCDCDCDCDCDCDCDCD))
      (ww64 hdr 0)
      (ww64 (+ hdr 8) pcm)
      (ww64 (+ hdr 16) #x2000)
      (ww64 (+ hdr 24) 1920)
      (ww64 (+ hdr 32) bad-off)
      (request 4 3 (words64 (+ #x2000 (logand bad-off #xFF))) :a (list (list hdr #x28)))
      (check-eq (format nil "AppendAudioOutBuffer accepts bad data_offset ~X" bad-off)
                (ask ao "AppendAudioOutBuffer" 0) 0))
    (let ((slot (aref *obj-data* (handle-object ao handle-session))))
      ;; verify all 4 queued entries point directly to pcm (offset 0)
      (check-eq "all 4 queued audout entries use samples at offset 0"
                (list (aref os.horizon.service::*ao-pcm* (+ (* slot 64) 0))
                      (aref os.horizon.service::*ao-pcm* (+ (* slot 64) 1))
                      (aref os.horizon.service::*ao-pcm* (+ (* slot 64) 2))
                      (aref os.horizon.service::*ao-pcm* (+ (* slot 64) 3)))
                (list pcm pcm pcm pcm)))))

;;; ---- 3. fs/files + fsp-srv: OpenReadOnlySaveDataFileSystem ----------------------------------
(format t "---- fsp read-only save~%")
(let* ((fsp (open-service "fsp-srv"))
       (attr-words '(1 0 0 0 0 0 0 0 3 0 0 0 0 0 0 0 0 0)))
  ;; Open writable device save (cmd 51) and create /ro.dat with 4 bytes
  (request 4 51 attr-words)
  (ask fsp "OpenSaveDataFileSystem" 0)
  (let ((rw (first *handles*)))
    (put-string (+ +buf+ #x300) "/ro.dat" #x301)
    (request 4 0 '(0 0 4 0) :x (list (list (+ +buf+ #x300) #x301)))
    (check-eq "writable save CreateFile /ro.dat" (ask rw "CreateFile" 0) 0)
    (request 4 8 '(3) :x (list (list (+ +buf+ #x300) #x301)))
    (check-eq "writable save OpenFile /ro.dat RW" (ask rw "OpenFile" 0) 0)
    (let ((fh (first *handles*)))
      (ww32 (+ +buf+ #x600) #x41424344)
      (request 4 1 '(0 0 0 0 4 0) :a (list (list (+ +buf+ #x600) 4)))
      (check-eq "writable save IFile Write" (ask fh "Write" 0) 0)
      (handle-close fh))
    ;; the read-only save shows the last commit (files.lisp, fss-commit), so the file is committed first
    (request 4 10 '())
    (check-eq "writable save Commit" (ask rw "Commit" 0) 0)
    (handle-close rw))
  ;; Open read-only device save (cmd 53)
  (request 4 53 attr-words)
  (ask fsp "OpenReadOnlySaveDataFileSystem" 0)
  (let ((ro (first *handles*)))
    (put-string (+ +buf+ #x300) "/ro.dat" #x301)
    (put-string (+ +buf+ #x700) "/new.dat" #x301)
    ;; Reading succeeds
    (request 4 8 '(1) :x (list (list (+ +buf+ #x300) #x301)))
    (check-eq "read-only save OpenFile mode=1 succeeds" (ask ro "OpenFile R" 0) 0)
    (let ((fh (first *handles*)))
      (ww32 (+ +buf+ #x600) 0)
      (request 4 0 '(0 0 0 0 4 0) :b (list (list (+ +buf+ #x600) 4)))
      (check-eq "read-only save IFile Read succeeds"
                (list (ask fh "Read" 2) (reply64 0) (wr32 (+ +buf+ #x600)))
                '(0 4 #x41424344))
      (handle-close fh))
    ;; All mutating operations return WriteUnpermitted (#x307602)
    (request 4 8 '(2) :x (list (list (+ +buf+ #x300) #x301)))
    (check-eq "read-only save OpenFile mode=2 refused" (ask ro "OpenFile W" 0) os.horizon.fs:rc-fs-write-unpermitted)
    (request 4 8 '(3) :x (list (list (+ +buf+ #x300) #x301)))
    (check-eq "read-only save OpenFile mode=3 refused" (ask ro "OpenFile RW" 0) os.horizon.fs:rc-fs-write-unpermitted)
    (request 4 0 '(0 0 4 0) :x (list (list (+ +buf+ #x700) #x301)))
    (check-eq "read-only save CreateFile refused" (ask ro "CreateFile" 0) os.horizon.fs:rc-fs-write-unpermitted)
    (request 4 2 '() :x (list (list (+ +buf+ #x700) #x301)))
    (check-eq "read-only save CreateDirectory refused" (ask ro "CreateDirectory" 0) os.horizon.fs:rc-fs-write-unpermitted)
    (request 4 1 '() :x (list (list (+ +buf+ #x300) #x301)))
    (check-eq "read-only save DeleteFile refused" (ask ro "DeleteFile" 0) os.horizon.fs:rc-fs-write-unpermitted)
    (request 4 5 '() :x (list (list (+ +buf+ #x300) #x301) (list (+ +buf+ #x700) #x301)))
    (check-eq "read-only save RenameFile refused" (ask ro "RenameFile" 0) os.horizon.fs:rc-fs-write-unpermitted)
    (handle-close ro)))

;;; ---- 4. nn/prepo: AddSessionId hook ---------------------------------------------------------
(format t "---- nn::prepo::AddSessionId~%")
(os.horizon.nn:hook-install)
(let* ((cpu0 (aref os.horizon.kernel:*k-cpu* 0))
       (stub #x300000)
       (sp0 #x310000)
       (rep #x308000)
       (key #x308100)
       (out #x308200))
  ;; Without PlayReport::Add exported, AddSessionId returns 0 cleanly
  (setq os.horizon.nn::*hook-sym-prepo-add* 0)
  (check-eq "AddSessionId without PlayReport::Add returns 0"
            (os.horizon.nn::hk/nnprepo-add-session-id cpu0 rep key) 0)
  ;; Guest stub for PlayReport::Add(X0=report, X1=key, X2=id_ptr):
  ;;   LDR X9, [X2]       ; 0xF9400049  (load 8-byte Any64BitId)
  ;;   ORR X10, X0, X1    ; 0xAA01000A
  ;;   ADD X10, X10, X9   ; 0x8B09014A  (equals rep | key iff id == 0)
  ;;   MOVZ X11, #0x30, LSL #16  ; 0xD2A0060B
  ;;   MOVK X11, #0x8200         ; 0xF290400B  (X11 = 0x308200)
  ;;   STR X10, [X11]     ; 0xF900016A
  ;;   STR X2,  [X11, #8] ; 0xF9000562
  ;;   MOVZ W0, #0x1234   ; 0x52824680
  ;;   RET                ; 0xD65F03C0
  (ww32 (+ stub 0) #xF9400049)
  (ww32 (+ stub 4) #xAA01000A)
  (ww32 (+ stub 8) #x8B09014A)
  (ww32 (+ stub 12) #xD2A0060B)
  (ww32 (+ stub 16) #xF290400B)
  (ww32 (+ stub 20) #xF900016A)
  (ww32 (+ stub 24) #xF9000562)
  (ww32 (+ stub 28) #x52824680)
  (ww32 (+ stub 32) #xD65F03C0)
  (ww64 out #xDEADBEEF)
  (ww64 (+ out 8) 0)
  ;; Pre-fill stack below sp0 with non-zero to prove AddSessionId zeroes the 8-byte id
  (ww64 (- sp0 16) #xFFFFFFFFFFFFFFFF)
  (setf (aref (isa.a64:a64-x cpu0) 31) sp0)
  (setq os.horizon.nn::*hook-sym-prepo-add* stub
        os.horizon.nn::*hook-depth* 1
        os.horizon.nn::*hook-on-kcpu* 1)
  (let ((r (os.horizon.nn::hk/nnprepo-add-session-id cpu0 rep key)))
    (setq os.horizon.nn::*hook-depth* 0
          os.horizon.nn::*hook-on-kcpu* 0)
    (check-eq "AddSessionId calls PlayReport::Add with zero Any64BitId and restores SP"
              (list r (wr64 out) (wr64 (+ out 8)) (aref (isa.a64:a64-x cpu0) 31))
              (list #x1234 (logior rep key) (- sp0 16) sp0))))
