;;;; host.lisp - host functions of a kit that runs on LV2, in Lisp over LV2's calls: the host files (src/lib/hosts.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A host layer (src/hostisa/body.lisp): a kit loads it in the place of the same functions of tools/ctil/resolute/lv2/lv2.c
;;;; when XSPE_LV2_LISP_HOST is on (cmake/lv2plat.cmake). They answer as the C ones do.
;;;;
;;;; What is left to C:
;;;;   HOST-LV2-SC           the system call itself, the one instruction
;;;;   HOST-LV2-ANSWER       the line that an error of LV2's prints
;;;;   HOST-LV2-FILE-PATH    a guest's name as a path of LV2's: the folder the program is in is known there
;;;; and the argument block and the address of guest memory, as for a driver's kernel (HOST-DEV-ARG-ADDR,
;;;; HOST-DEV-GUEST-ADDR, src/core/kmd.lisp).

(in-package :os.lv2)

(defhost host-lv2-sc ((nr u32) (a u64) (b u64) (c u64) (d u64) (e u64) (f u64) (g u64) (h u64)) s64
  "LV2's call NR with A to H in r3 to r10 -> r3"
  (error "HOST-LV2-SC ~D: no LV2 here" nr))

(defhost host-lv2-answer ((call string) (nr u32) (what string) (expected u32) (r s64)) s64
  "R, LV2's answer to CALL; an error but EXPECTED (0: none) is said, with WHAT the call was for"
  r)

(defhost host-lv2-file-path ((name u32) (len u32)) u32
  "the LEN bytes of guest memory at NAME as a path that LV2 takes (one with no / in front is of the program's folder) ->
   the path's address, 0 when it does not fit. The path stays until the next call"
  0)

(defhost host-lv2-file-answer ((call string) (nr u32) (expected u32) (r s64)) s64
  "HOST-LV2-ANSWER for the path that HOST-LV2-FILE-PATH gave last"
  r)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun lv2-out-bytes (type)
    (case type ((u32 s32 u64 s64) 8) (t (* 8 (ceiling (car (gethash (symbol-name type) lib::*guest-structs*)) 8)))))

  (defun lv2-out-value (type off)
    "the form of what LV2 wrote through the argument at OFF of the argument block: a number, or OFF for a struct"
    (case type
      (u64 `(host-dev-arg-get64 ,off))
      (s64 `(sext 64 (host-dev-arg-get64 ,off)))
      (u32 `(host-dev-arg-get32 ,off))
      (s32 `(sext 32 (host-dev-arg-get32 ,off)))
      (t off))))

(defmacro lv2-call ((name what &optional (expected 0)) &rest args)
  "LV2's call NAME with ARGS, the arguments that it reads -> its answer, then what it wrote through each other argument
   (LV2-OUT-VALUE). WHAT says what the call is for where an error is said, NIL for HOST-LV2-FILE-PATH's path"
  (let* ((d (or (svc-decl-by-name name) (error "LV2-CALL ~S: svc.lisp declares no such call" name)))
         (params (getf (fourth d) :args))
         (reads (remove-if #'consp params :key #'second))
         (off 0) (regs nil) (outs nil) (clear nil))
    (unless (= (length args) (length reads))
      (error "LV2-CALL ~A: ~D arguments given, and it reads ~D:~{ ~(~A~)~}" name (length args) (length reads)
             (mapcar #'first reads)))
    (dolist (p params)
      (if (consp (second p))
          (let* ((type (second (second p))) (bytes (lv2-out-bytes type)))
            (push `(host-dev-arg-addr ,off) regs)
            (push (lv2-out-value type off) outs)
            (dotimes (i (floor bytes 8)) (push `(host-dev-arg-set64 ,(+ off (* 8 i)) 0) clear))
            (incf off bytes))
          (push `(wrap 64 ,(pop args)) regs)))
    (loop while (< (length regs) 8) do (push 0 regs))
    `(progn
       ,@(reverse clear)
       (let ((r (host-lv2-sc ,(first d) ,@(reverse regs))))
         (declare (type s64 r))
         (values ,(if what
                      `(host-lv2-answer ,name ,(first d) ,what ,expected r)
                      `(host-lv2-file-answer ,name ,(first d) ,expected r))
                 ,@(reverse outs))))))

(defconstant +lv2-enoent+ #x80010006)

;;; ---- host files -------------------------------------------------------------------------------

(declaim (type (simple-array (signed-byte 32) (16)) *host-fds*))
(defvar *host-fds* (make-array 16 :element-type '(signed-byte 32) :initial-element 0)
  "a host file's descriptor of LV2's + 1, 0: none")

(defun host-fd (h)
  "the descriptor of the host file H, negative when it is not open"
  (declare (type u32 h))
  (if (< h 16) (- (aref *host-fds* h) 1) -1))

(defhost-body lib:host-file-open (name len)
  (let ((path (host-lv2-file-path name len))
        (h (dotimes (i 16 16) (when (= (aref *host-fds* i) 0) (return i)))))
    (declare (type u32 path h))
    (cond ((= path 0) lib:host-file-enoent)
          ((= h 16) lib:host-file-emfile)
          (t (multiple-value-bind (r fd) (lv2-call ("sys_fs_open" nil +lv2-enoent+) path 0 0 0 0)
               (cond ((/= r 0) lib:host-file-enoent)
                     (t (setf (aref *host-fds* h) (+ fd 1)) h)))))))

(defhost-body lib:host-file-size (h)
  (let ((fd (host-fd h)))
    (if (< fd 0)
        lib:host-file-ebadf
        (multiple-value-bind (r sb) (lv2-call ("sys_fs_fstat" "a file's size") fd)
          (if (/= r 0)
              lib:host-file-eio
              (the s64 (host-dev-arg-get64 (+ sb (guest-offset cell-fs-stat size)))))))))

(defhost-body lib:host-file-read (h off ea n)
  (let ((fd (host-fd h)) (n (min n (- (build-value :mem-size #x100000000) ea))) (done 0))
    (declare (type u32 n done))
    (if (< fd 0)
        lib:host-file-ebadf
        (multiple-value-bind (r pos) (lv2-call ("sys_fs_lseek" "a file's position") fd off 0)
          (declare (ignore pos))
          (loop while (and (= r 0) (< done n)) do
            (multiple-value-bind (e k)
                (lv2-call ("sys_fs_read" "a file's bytes") fd (host-dev-guest-addr (+ ea done) (- n done)) (- n done))
              (when (and (= e 0) (= k 0)) (return))
              (setq r e done (wrap 32 (+ done k)))))
          (if (/= r 0) lib:host-file-eio done)))))

(defhost-body lib:host-file-close (h)
  (let ((fd (host-fd h)))
    (cond ((< fd 0) lib:host-file-ebadf)
          (t (multiple-value-bind (r) (lv2-call ("sys_fs_close" "a file") fd) (declare (ignore r)))
             (setf (aref *host-fds* h) 0)
             0))))
