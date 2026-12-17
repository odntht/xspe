;;;; bus.lisp - a machine's memory map under the MIPS models' loads, stores and fetches (XSPE_MIPS_BUS).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after state.lisp and the model files (the flat definitions
;;;; below take the models' byte order) when the build's machine sets
;;;; XSPE_MIPS_BUS (src/isa/mips/files.cmake): a machine with devices in
;;;; the address space (the PS1's I/O at 1F801000h, its RAM mirrors and
;;;; scratchpad [PSXSPX] "Memory Map") routes every access of the models
;;;; through functions it defines again, instead of the flat guest memory
;;;; of src/core/mem.lisp. The memory (defmem mips, state.lisp) is declared
;;;; again here with the bus, before any DEFMIPS body expands, so core's mem
;;;; and set-mem in the instructions become
;;;;
;;;;   (mips-bus-read8 a) .. (mips-bus-read128 a)     -> the value, in MIPS-ORDER
;;;;   (mips-bus-write8 a lines) (mips-bus-write16 a lines)
;;;;   (mips-bus-write32 a v) .. (mips-bus-write128 a v)
;;;;
;;;; and the fetch of an instruction (exec.lisp MIPS-FETCH) becomes
;;;;
;;;;   (mips-bus-fetch32 a)                           -> the instruction word
;;;;
;;;; which is the 32-bit read until the machine defines it again: a machine
;;;; whose map answers a fetch and a load differently does (the PS1's
;;;; scratchpad holds data but is not executable, and a fetch's bus error is
;;;; IBE, not DBE; src/sys/ps1/bus.lisp).
;;;;
;;;; A narrow store (SB, SH) gives its bus write the data lines as the CPU
;;;; drives them, not the byte or halfword alone (state.lisp
;;;; SET-MEM-LANES, [MIPSIV] SB's dataword): LINES is the 32-bit word on the
;;;; data lines, the register shifted to A's byte lanes in the model's byte
;;;; order (LANE-SHIFT), with what the register's lower bits put on the
;;;; other lanes. The lanes of the access are A's low bits and the width.
;;;; Memory takes those lanes, (ldb (byte 8 (lane-shift 1 a)) lines); a
;;;; device that latches every data line takes the whole word (the N64's
;;;; RCP, src/sys/n64/bus.lisp).
;;;;
;;;; whose definitions (core's DEFBUS, src/core/bus.lisp, the layer every
;;;; ISA's bus shares) are the flat memory (what a build without a bus has,
;;;; so the ISA's tests print the same with it). They are declared
;;;; notinline: the machine's own definitions, loaded later, are the ones
;;;; ECL calls and ctil lowers (docs/lisp.md, "Packages"). The machine raises
;;;; a bus error by leaving +exc-ibe+ or +exc-dbe+ in mips-exc of the CPU
;;;; it runs (state.lisp).
;;;;
;;;; A build without XSPE_MIPS_BUS does not load this file: the semantics
;;;; then read the core memory directly, which is what isel's tiles match.

(in-package :isa.mips)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (setq *mips-bus* 'mips-bus))

;; the flat memory in the byte order of the build's models (MIPS-ORDER:
;; little for the PS1's and PS2's, big for the N64's); SB's and SH's data
;; lines (LANE-SHIFT); an instruction fetch the 32-bit read, for a machine
;; that does not tell them apart. The memory again, through the bus: core's
;; mem and set-mem of an N-bit access are then (mips-bus-readN (wrap 32 a))
;; and (mips-bus-writeN (wrap 32 a) (wrap N v)) (state.lisp MIPS-MEM-BUS: an
;; LLE build's VR4300 through its data cache, whose lines are read and
;; written here)
(defbus mips-bus mips :order (mips-order) :addr-width 32 :sizes (8 16 32 64 128) :fetch 32
  :lanes (:sizes (8 16) :shift lane-shift) :bus (mips-mem-bus))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-window-isel-fn (name)
    (let* ((pkg (find-package :isel))
           (sym (and pkg (find-symbol name pkg))))
      (unless (and sym (fboundp sym))
        (error "define-mips-bus-window-readers: isel:~A is unavailable (load src/isel/frontmem.lisp first)" name))
      (symbol-function sym)))

  (defun mips-window-reader-body (windows n a addr-bits fallback cpu)
    (let ((guard-fn (mips-window-isel-fn "GUEST-RAM-WINDOW-GUARD"))
          (phys-fn (mips-window-isel-fn "GUEST-RAM-WINDOW-PHYS"))
          (matching (remove-if-not (lambda (w) (member n (getf w :sizes '(8 16 32)))) windows))
          (else-form (if fallback `(,fallback ,n ,a) 0)))
      (if (null matching)
          else-form
          `(cond
             ,@(loop for w in matching
                     collect `(,(funcall guard-fn w a :bytes (floor n 8) :bits addr-bits
                                         :align-p nil :include-when t :cpu cpu)
                               (mem-read ,n ,(funcall phys-fn w a addr-bits) ,(or (getf w :order) :be))))
             (t ,else-form))))))

(defmacro define-mips-bus-window-readers (&key isa map windows (prefix '*mips-bus*)
                                                (sizes '(8 16 32 64 128)) fallback cpu (addr-bits 32))
  "Generate PREFIX-READ8..PREFIX-READ128 from the RAM window table declared on ISA's DEFINE-GUEST-ADDRESS-MAP
   (or explicit WINDOWS), reading guest memory in each window's declared physical offset and endianness and
   calling (FALLBACK bits a) (or 0 when nil) for out-of-window addresses."
  (let* ((pfx (cond ((symbolp prefix) (if (boundp prefix) (symbol-value prefix) prefix))
                    ((and (consp prefix) (eq (car prefix) 'quote) (symbolp (second prefix))) (second prefix))
                    (t *mips-bus*)))
         (ws (or windows
                 (funcall (mips-window-isel-fn "GUEST-ADDRESS-MAP-WINDOWS")
                          (or isa (error "define-mips-bus-window-readers: :isa or :windows required"))
                          map)))
         (a (intern "A" :isa.mips)))
    `(progn
       ,@(loop for n in sizes
               for fn = (intern (format nil "~A-READ~D" (symbol-name pfx) n) :isa.mips)
               collect `(defun ,fn (,a)
                          (declare (type (unsigned-byte ,addr-bits) ,a))
                          ,(mips-window-reader-body ws n a addr-bits fallback cpu))))))
