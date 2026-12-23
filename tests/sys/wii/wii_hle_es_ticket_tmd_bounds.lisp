;;;; wii_hle_es_ticket_tmd_bounds.lisp - Wii HLE IOS batch 4 Slice 2: /dev/es bounds.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Status: UNVERIFIED against live commercial Wii titles.

(in-package :sys.gc)

(defun w32 (pa v) (gc-write32 pa v))
(defun r32 (pa) (gc-read32 pa))
(defun w8 (pa v) (gc-write8 pa v))

(defun write-cstr (pa s)
  (dotimes (i (length s))
    (w8 (+ pa i) (char-code (char s i))))
  (w8 (+ pa (length s)) 0))

(defun ipc-ack ()
  (w32 #x0D000004 #x16)
  (w32 #x0D000030 +hw-irq-ipc+))

(defun ipc-send (req-pa)
  (w32 #x0D000000 req-pa)
  (w32 #x0D000004 #x11))

(defun ipc-sync (req-pa)
  (ipc-send req-pa)
  (let ((res (r32 (+ req-pa 4))))
    (ipc-ack)
    res))

(defun ipc-open (req-pa path-pa path mode)
  (write-cstr path-pa path)
  (w32 req-pa 1)
  (w32 (+ req-pa 4) #xFFFFFFFF)
  (w32 (+ req-pa 8) 0)
  (w32 (+ req-pa 12) path-pa)
  (w32 (+ req-pa 16) mode)
  (ipc-sync req-pa))

(defun ipc-close (req-pa fd)
  (w32 req-pa 2)
  (w32 (+ req-pa 4) #xFFFFFFFF)
  (w32 (+ req-pa 8) fd)
  (ipc-sync req-pa))

(defun ipc-ioctlv (req-pa fd ioctl in-cnt out-cnt vec-pa)
  (w32 req-pa 7)
  (w32 (+ req-pa 4) #xFFFFFFFF)
  (w32 (+ req-pa 8) fd)
  (w32 (+ req-pa 12) ioctl)
  (w32 (+ req-pa 16) in-cnt)
  (w32 (+ req-pa 20) out-cnt)
  (w32 (+ req-pa 24) vec-pa)
  (ipc-sync req-pa))

(defun set-vec (vec-pa idx ptr len)
  (w32 (+ vec-pa (* idx 8)) ptr)
  (w32 (+ vec-pa (* idx 8) 4) len))

(gc-reset)
(dol-boot)
(w32 #x0D000034 +hw-irq-ipc+)
(w32 #x0D000004 #x10)

(let ((req #x10001000)
      (path #x10001100)
      (inbuf #x10001200)
      (outbuf #x10001400)
      (vec #x10001800))
  (let ((esfd (ipc-open req path "/dev/es" 0)))
    ;; 1. NULL vec / oversized counts / short TMD & ticket views / TitleID / DataDir
    (let ((r-nullvec (ipc-ioctlv req esfd #x07 0 1 0))
          (r-bigcnt (ipc-ioctlv req esfd #x07 0 33 vec)))
      (set-vec vec 0 outbuf 2)
      (let ((r-tmdsz-s (ipc-ioctlv req esfd #x34 0 1 vec))
            (r-tmd-s (ipc-ioctlv req esfd #x35 0 1 vec))
            (r-tid-s (ipc-ioctlv req esfd #x20 0 1 vec))
            (r-dir-s (ipc-ioctlv req esfd #x1D 0 1 vec))
            (r-tik-s (ipc-ioctlv req esfd #x13 0 1 vec)))
        (set-vec vec 0 0 4)
        (let ((r-b2-null (ipc-ioctlv req esfd #x2E 0 1 vec))
              (r-tcnt-null (ipc-ioctlv req esfd #x0E 0 1 vec)))
          (set-vec vec 0 outbuf 519)
          (let ((r-tmd-519 (ipc-ioctlv req esfd #x35 0 1 vec)))
            (set-vec vec 0 0 8)
            (let ((r-lnch-null (ipc-ioctlv req esfd #x08 1 0 vec)))
              (format t "es-meta: ~8,'0X/~8,'0X ~8,'0X/~8,'0X/~8,'0X/~8,'0X/~8,'0X ~8,'0X/~8,'0X ~8,'0X/~8,'0X~%"
                      r-nullvec r-bigcnt r-tmdsz-s r-tmd-s r-tid-s r-dir-s r-tik-s
                      r-b2-null r-tcnt-null r-tmd-519 r-lnch-null))))))

    ;; 2. Contents without the user's titles: none is there to open, and each call on the number that was not given, on one
    ;; past the table, or with a place that is missing is refused. What a content that is open does: es_titles.lisp
    (set-vec vec 0 0 4)
    (let ((r-open-null (ipc-ioctlv req esfd #x09 1 0 vec))
          (r-open-short (progn (set-vec vec 0 inbuf 2) (ipc-ioctlv req esfd #x09 1 0 vec))))
      (w32 inbuf 0)
      (set-vec vec 0 inbuf 4)
      (let ((cfd (ipc-ioctlv req esfd #x09 1 0 vec)))
        ;; Invalid FD reads/seeks/closes
        (w32 (+ inbuf 4) 99)
        (set-vec vec 0 (+ inbuf 4) 4)
        (set-vec vec 1 outbuf 16)
        (let ((r-rd-badfd (ipc-ioctlv req esfd #x0A 1 1 vec))
              (r-cl-badfd (ipc-ioctlv req esfd #x0B 1 0 vec)))
          ;; NULL outbuf on valid FD read
          (w32 (+ inbuf 4) cfd)
          (set-vec vec 1 0 16)
          (let ((r-rd-nullout (ipc-ioctlv req esfd #x0A 1 1 vec)))
            ;; Seek overflow & short vector on ES_SEEKCONTENT
            (w32 (+ inbuf 8) #xFFFFFFFF)
            (w32 (+ inbuf 12) 0)
            (set-vec vec 0 (+ inbuf 4) 4)
            (set-vec vec 1 (+ inbuf 8) 4)
            (set-vec vec 2 (+ inbuf 12) 4)
            (let ((r-sk-neg (ipc-ioctlv req esfd #x23 3 0 vec)))
              (w32 (+ inbuf 8) #x7FFFFFFF)
              (let ((r-sk-big (ipc-ioctlv req esfd #x23 3 0 vec)))
                (set-vec vec 2 0 4)
                (let ((r-sk-null (ipc-ioctlv req esfd #x23 3 0 vec)))
                  ;; Valid read of 4 bytes and close
                  (set-vec vec 0 (+ inbuf 4) 4)
                  (set-vec vec 1 outbuf 4)
                  (let ((r-rd-ok (ipc-ioctlv req esfd #x0A 1 1 vec))
                        (r-cl-ok (ipc-ioctlv req esfd #x0B 1 0 vec))
                        (r-cl-dup (ipc-ioctlv req esfd #x0B 1 0 vec))
                        (cl (ipc-close req esfd)))
                    (format t "es-cfd: ~8,'0X/~8,'0X cfd ~8,'0X ~8,'0X/~8,'0X/~8,'0X ~8,'0X/~8,'0X/~8,'0X rd ~8,'0X cl ~8,'0X/~8,'0X fdcl ~D~%"
                            r-open-null r-open-short cfd
                            r-rd-badfd r-cl-badfd r-rd-nullout
                            r-sk-neg r-sk-big r-sk-null
                            r-rd-ok r-cl-ok r-cl-dup cl)))))))))

    ;; 3. Error counters
    (format t "es-bounds-done: unknown ~D unmapped ~D~%" *io-unknown-count* *gc-unmapped*)))
