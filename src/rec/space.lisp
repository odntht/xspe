;;;; space.lisp - a guest's declared memory space in recompiled code, on every CPU host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest whose DEFMEM declares a space held in its state (:space BITS
;;;; :slot ACCESSOR: the SPU's local store) says so once in its pair glue:
;;;;
;;;;   (define-rec-space spu)
;;;;
;;;; which makes what gen.lisp's emitters call for a plan's (:smem form)
;;;; nodes:
;;;;
;;;;   (rec-x86-space form reg addr vvvv imm)
;;;;                          on x86-64 and IA-32: the form with the r/m
;;;;                          [context + slot + addr]: the space's byte at
;;;;                          the address in register ADDR. isel proved the
;;;;                          access stays inside the space (docs/isel.md,
;;;;                          "A declared space")
;;;;   (rec-a64-space load width r addr)
;;;;                          on A64: a load (LOAD 1) or store of WIDTH bits
;;;;                          (8 to 128) of register R at [context + slot +
;;;;                          addr], the slot's offset in IP0
;;;;   (rec-space-store-check)
;;;;                          after an instruction that stored there
;;;;                          (rec-space-stored kept the address register and
;;;;                          the size): the space's write hook (DEFMEM's
;;;;                          <state>-mem-wrote) called with the state, the
;;;;                          address and the bytes, as the interpreter's
;;;;                          store calls it. A true result (code was written
;;;;                          over: its blocks are dropped) leaves the block,
;;;;                          the instruction counted and pc = npc = the next
;;;;                          one, as a fallback's does
;;;;
;;;; and the entry the call goes to (rec_space_wrote). The call is the
;;;; fallback's sequence: the aliases written are stored first and reloaded
;;;; after, membase and context saved around it where the host's convention
;;;; does not keep them. A space whose DEFMEM has a :write-filter has the
;;;; store's own plan mark the pages it wrote and set its :wanted register
;;;; (core/mem.lisp): the call is then made only when that register, in the
;;;; state once the instruction's writes are, is not 0; the aliases are
;;;; stored on both paths, so the block goes on with the same registers
;;;; whichever was taken. On x86-64 and A64 that test branches to a stub out
;;;; of line (rec-space-flush-cold, after the block's exit), so the store's
;;;; common path is the test alone.
;;;;
;;;; This file is the host's only through the hooks the host's layer defines
;;;; (emitx86.lisp, emita64.lisp), each a function run as the macros expand
;;;; that gives forms:
;;;;
;;;;   (rec-space-access-forms state slot)    the access function's DEFUN
;;;;   (rec-space-wide-access-forms bits)     the wide space's, of BITS address bits
;;;;   (rec-space-cold-prelude-forms)         optional shared helper before cold stubs
;;;;   (rec-space-cold-stub-forms pc-bits)    one cold stub's call and exit
;;;;   (rec-space-queue-test-forms state wanted)
;;;;                                          the filter test queuing one, or
;;;;                                          nil where the host queues none
;;;;   (rec-space-skip-test-forms state wanted wanted-bits)
;;;;                                          the filter test skipping the call
;;;;   (rec-space-call-forms next pc-bits)    the write hook's call
;;;;
;;;; On x86-64 the call is System V (membase and context pushed around it, one
;;;; call helper shared by a block's cold stubs); on IA-32 cdecl (stores into
;;;; the SPU's local store currently run in the interpreter,
;;;; src/isel/spui386.lisp); on A64 AAPCS64. A host without 128-bit registers
;;;; in the recompiler (rv64) loads neither this file nor a vector layer:
;;;; src/rec/files.cmake.
;;;;
;;;; A guest whose DEFMEM is the wide space (:space BITS with no :slot: A64,
;;;; src/core/mem.lisp) says instead
;;;;
;;;;   (define-rec-wide-space a64)
;;;;
;;;; Its blocks get the wide space's base as membase (the glue runs them with
;;;; host-code-run-wide, hosts.lisp), so a plan's (:smem form) is the form
;;;; with the r/m [membase + addr]: isel masked the address to the space's
;;;; bits, and the host reserves a page past the space's end for an access
;;;; at its top. A 64-bit space (the C bitcode's native memory) masks
;;;; nothing, so a base plus an offset is (:smem form :disp), the r/m
;;;; [membase + addr + disp32]; a known address is :abs, with no ADDR, and an
;;;; index :index, ADDR scaled by 1, 2, 4 or 8. A store there calls nothing: the wide space's write hook is
;;;; DEFMEM's own, which does nothing, and no table keeps code by content in
;;;; the wide space (its blocks are found by address, as the PPU's are).

(in-package :rec)

(declaim (type u8 *rec-store-reg* *rec-store-bytes* *rec-store-pending*)
         (type (simple-array u32 (64)) *rec-scold-jmp* *rec-scold-ret* *rec-scold-idx* *rec-scold-vdirty*)
         (type (simple-array u8 (64)) *rec-scold-reg* *rec-scold-bytes*)
         (type (simple-array u64 (64)) *rec-scold-next* *rec-scold-dirty*))
(define-tls *rec-store-reg* *rec-store-bytes* *rec-store-pending*
            *rec-scold-jmp* *rec-scold-ret* *rec-scold-idx* *rec-scold-vdirty*
            *rec-scold-reg* *rec-scold-bytes* *rec-scold-next* *rec-scold-dirty*)
(defparameter *rec-store-reg* 0 "the register holding the address of the instruction's store into the space")
(defparameter *rec-store-bytes* 0 "its size")
(defparameter *rec-store-pending* 0 "1: the instruction stored into the space, the hook has not heard yet")
(defparameter *rec-scold-jmp* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-scold-ret* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-scold-idx* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-scold-vdirty* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-scold-reg* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *rec-scold-bytes* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *rec-scold-next* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *rec-scold-dirty* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))

(defun rec-vec-begin ()
  "the start of an instruction that uses vector registers or the space"
  (setq *rec-vfree* (logand (- (ash 1 +rec-nvscratch+) 1) (lognot *rec-valias-slots*))
        *rec-kfree* #xFE
        *rec-kpinned* 0
        *rec-store-pending* 0)
  nil)

(defun rec-space-stored (addr nbytes)
  "the instruction stored NBYTES at the space address in register ADDR"
  (declare (type u8 addr nbytes))
  (setq *rec-store-reg* addr *rec-store-bytes* nbytes *rec-store-pending* 1)
  nil)

;;; ---- the declared space and the wide space ------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-space-filter-slot (state filter key)
    "the slot symbol and bit width for FILTER's KEY (:pages, :written, :wanted) in STATE"
    (let* ((prefix (concatenate 'string (symbol-name state) "-"))
           (rf (find (getf filter key) (gethash state core::*regs*)
                     :key #'core::rf-name :test #'core::same-name-p)))
      (unless rf
        (error "define-rec-space: ~S's :write-filter names ~S, no register file of it (DEFREGS)"
               state (getf filter key)))
      (values (intern (subseq (symbol-name (core::rf-slot rf)) (length prefix))
                      (symbol-package state))
              (core::rf-width rf))))

  (defun rec-space-inline-filter (state)
    "when STATE's declared space has an aligned 64-bit :write-filter on a host whose
     rec-space-store-check computes it inline (x86-64, A64), return a plist
     (:pages :written :wanted :page-shift); else nil"
    (let* ((m (core::find-mem state))
           (filter (and (getf m :space) (getf m :slot) (getf m :write-filter))))
      (when (and filter (getf filter :aligned) (member (rec-host-key) '(:x86-64 :a64)))
        (multiple-value-bind (pages pages-bits) (rec-space-filter-slot state filter :pages)
          (multiple-value-bind (written written-bits) (rec-space-filter-slot state filter :written)
            (multiple-value-bind (wanted wanted-bits) (rec-space-filter-slot state filter :wanted)
              (declare (ignore wanted-bits))
              (when (and (= pages-bits 64) (= written-bits 64))
                (list :pages pages :written written :wanted wanted
                      :page-shift (getf filter :page-shift)))))))))

  (defun rec-space-strip-filter-plans (state plans)
    "on hosts whose rec-space-store-check computes STATE's :write-filter inline from *rec-store-reg*,
     drop the redundant :written and :wanted slot writes from variants that store into the space"
    (let ((inline (rec-space-inline-filter state)))
      (if (null inline)
          plans
          (let ((written (getf inline :written))
                (wanted (getf inline :wanted)))
            (loop for entry in plans
                  collect (cons (car entry)
                                (loop for v in (cdr entry)
                                      for writes = (third v)
                                      collect (if (some (lambda (w) (and (consp (car w)) (eq (caar w) :store))) writes)
                                                  (list (first v)
                                                        (second v)
                                                        (remove-if (lambda (w)
                                                                     (and (consp (car w))
                                                                          (eq (caar w) :slot)
                                                                          (or (core::same-name-p (second (car w)) written)
                                                                              (core::same-name-p (second (car w)) wanted))))
                                                                   writes)
                                                        (fourth v))
                                                  v)))))))))

(defmacro define-rec-space (state)
  "STATE's declared space for recompiled code (the file's header)"
  (let* ((m (core::find-mem state))
         (acc (getf m :slot))
         (hook (getf m :write-hook))
         (c (find-control state))
         (prefix (concatenate 'string (symbol-name state) "-"))
         (slot (and acc (intern (subseq (symbol-name acc) (length prefix)) (symbol-package state))))
         (filter (getf m :write-filter))
         (inline (rec-space-inline-filter state))
         (wanted-f (and filter
                        (find (getf filter :wanted) (gethash state core::*regs*)
                              :key #'core::rf-name :test #'core::same-name-p)))
         (wanted (and filter
                      (progn (unless wanted-f
                               (error "define-rec-space: ~S's :write-filter names ~S, no register file of it (DEFREGS)"
                                      state (getf filter :wanted)))
                             (intern (subseq (symbol-name (core::rf-slot wanted-f)) (length prefix))
                                     (symbol-package state)))))
         (wanted-bits (and wanted-f (core::rf-width wanted-f)))
         (pc-bits (or (getf c :storage) (getf c :addr-width)))
         (next `(wrap ,(getf c :addr-width) (+ *rec-insn-pc* ,(getf c :insn-bytes))))
         (queue (and wanted (rec-space-queue-test-forms state wanted inline))))
    (unless (and (getf m :space) acc hook)
      (error "define-rec-space: ~S declares no space held in its state (DEFMEM :space :slot)" state))
    `(progn
         ,(rec-space-access-forms state slot)
         ;; the space's write hook, called from recompiled code: true when
         ;; the block must be left
         (define-entry rec-space-wrote "rec_space_wrote" (cpu addr nbytes)
           (declare (type ,state cpu) (type u32 addr nbytes))
           (if (,hook cpu addr nbytes) t nil))
         (defun rec-space-flush-cold ()
           "emit the block's deferred space-store write-hook stubs out of line, after its exit"
           ,@(if queue
                 `((when (> *rec-scold-n* 0)
                     (let ((n *rec-scold-n*) (helper *rec-pos*))
                       (declare (type u32 n helper) (ignorable helper))
                       (setq *rec-scold-n* 0)
                       ,@(rec-space-cold-prelude-forms)
                       (dotimes (k n)
                         (rec-patch-rel32 (aref *rec-scold-jmp* k))
                         (setq *rec-dirty* (aref *rec-scold-dirty* k)
                               *rec-vdirty* (aref *rec-scold-vdirty* k))
                         (rec-flush-dirty)
                         ,@(rec-space-cold-stub-forms pc-bits))
                       (setq *rec-dirty* 0 *rec-vdirty* 0))))
                 '((setq *rec-scold-n* 0)))
           nil)
         (defun rec-space-store-check ()
           "the write hook's call for the instruction's store (the file's header)"
           (when (= *rec-store-pending* 1)
             (setq *rec-store-pending* 0)
             (let ((skip 0) (saved-dirty *rec-dirty*) (saved-vdirty *rec-vdirty*))
               (declare (type u32 skip) (type u64 saved-dirty) (type u32 saved-vdirty)
                        (ignorable skip saved-dirty saved-vdirty))
               ,@(when queue
                   `((when (and (= *rec-space-cold-on* 1) (< *rec-scold-n* 64))
                       ,@queue
                       (let ((k *rec-scold-n*))
                         (declare (type u32 k))
                         (setf (aref *rec-scold-jmp* k) *rec-pos*
                               (aref *rec-scold-ret* k) *rec-pos*
                               (aref *rec-scold-reg* k) *rec-store-reg*
                               (aref *rec-scold-bytes* k) *rec-store-bytes*
                               (aref *rec-scold-idx* k) *rec-insn-index*
                               (aref *rec-scold-next* k) ,next
                               (aref *rec-scold-dirty* k) saved-dirty
                               (aref *rec-scold-vdirty* k) saved-vdirty
                               *rec-scold-n* (+ k 1)))
                       (return-from rec-space-store-check nil))))
               ,@(when wanted (rec-space-skip-test-forms state wanted wanted-bits inline))
               (rec-flush-dirty)
               ,@(rec-space-call-forms next pc-bits)
               ;; the hook may have written any guest register
               (rec-load-hot)
               (unless (= skip 0)
                 (setq *rec-dirty* saved-dirty *rec-vdirty* saved-vdirty)
                 (rec-patch-rel32 skip))))
           nil))))

(defmacro define-rec-wide-space (state)
  "STATE's memory, the wide space, for recompiled code (the file's header)"
  (let ((m (core::find-mem state)))
    (unless (and (getf m :space) (null (getf m :slot)))
      (error "define-rec-wide-space: ~S's memory is not the wide space (DEFMEM :space with no :slot): ~S"
             state m))
    `(progn
       ,(rec-space-wide-access-forms (getf m :space))
       (defun rec-space-store-check ()
         "after a native store into the wide space: its write hook, DEFMEM's, does nothing, so no call"
         (setq *rec-store-pending* 0)
         nil))))
