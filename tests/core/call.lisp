;;;; call.lisp - declared call effects and their side-effect validation (src/core/call.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(defconstant +tcall-running+ 1)
(defconstant +tcall-waiting+ 8)
(defconstant +tcall-halted+ 4)

(defstruct (tcall (:conc-name tcall-))
  (gpr (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (ls (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (256)))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (status 1 :type (unsigned-byte 32))
  (wait-ch 0 :type (unsigned-byte 8))
  (ch-val #xCAFEBABE :type (unsigned-byte 32))
  (ch-cnt 1 :type (unsigned-byte 32))
  (flags 0 :type (unsigned-byte 32)))

(defisa tcall :width 32 :endian :big :state tcall)
(defregs tcall
  (gpr :count 4 :width 32 :role :gpr)
  (flags :width 32 :role :flags :codes (z c) :fields ((z 0 1) (c 1 1))))
(defcontrol tcall :pc (tcall-pc cpu) :npc (tcall-npc cpu) :addr-width 8 :storage 16 :insn-bytes 4)
(defun tcall-wrote (cpu addr nbytes)
  (declare (type tcall cpu) (type u32 addr nbytes) (ignore cpu addr nbytes))
  nil)
(defmem tcall :order :big :addr-width 8 :space 8 :slot tcall-ls :write-hook tcall-wrote)

(defcall tcall-read (cpu tcall) ((ch u7)) u32
  (:memory nil
   :channels (:read (ch-val ch-cnt pc) :write (ch-cnt))
   :blocking (:stall t :halt nil :yield nil :slots (npc wait-ch status)
              :exit-mask (status +tcall-waiting+))
   :registers nil
   :flags nil
   :end-block t
   :doc "Read test channel.")
  (if (= (tcall-ch-cnt cpu) 0)
      (progn
        (setf (tcall-npc cpu) (tcall-pc cpu)
              (tcall-wait-ch cpu) ch
              (tcall-status cpu) (logior (logandc2 (tcall-status cpu) +tcall-running+) +tcall-waiting+))
        0)
      (progn
        (setf (tcall-ch-cnt cpu) 0)
        (tcall-ch-val cpu))))

(defcall tcall-write (cpu tcall) ((ch u7) (val u32)) nil
  (:memory (:read (:mem 8) :write (:mem 8) :space-hook t)
   :channels (:read (ch-cnt pc) :write (ch-val ch-cnt))
   :blocking (:stall t :halt t :yield nil :slots (npc wait-ch status)
              :exit-mask (status (logior +tcall-waiting+ +tcall-halted+)))
   :registers nil
   :flags (:read nil :write (flags))
   :end-block t
   :c-name "tcall_custom_write")
  (declare (ignore ch))
  (setf (tcall-ch-val cpu) val)
  nil)

;; every kind of place a body writes, each named by its declaration (CHECK-CALL-WRITES): a register file's slot
;; (:registers), a field of the flags file (:flags), the space the state holds (:memory 8) with its write hook,
;; the main memory (:memory :mem); through a function, a loop, an alias of a slot's array, a local function
(defun tcall-fill (cpu n)
  (declare (type tcall cpu) (type (unsigned-byte 32) n))
  (let ((g (tcall-gpr cpu)))
    (dotimes (i n) (setf (aref g (logand i 3)) i)))
  nil)

(defcall tcall-mix (cpu tcall) ((a u8) (v u32)) nil
  (:memory (:read nil :write (8 :mem))
   :channels nil
   :blocking nil
   :registers (:read nil :write (gpr))
   :flags (:read nil :write (z))
   :end-block nil
   :doc "Every kind of write, declared.")
  (flet ((flag (z) (setf (tcall-flags cpu) (logior (logandc2 (tcall-flags cpu) 1) z))))
    (tcall-fill cpu 4)
    (with-isa (tcall) (set-mem 8 a v))
    (mem-write 8 (+ #x100 a) v)
    (flag (if (= v 0) 1 0)))
  nil)

(let ((r (find-call 'tcall-read t))
      (w (find-call 'tcall-write t)))
  (format t "read c-name ~A bits ~S~%" (call-c-name r) (call-result-bits r))
  (format t "read mem ~S block ~S stall ~S halt ~S end ~S mask ~S~%"
          (list (call-reads-memory-p r) (call-writes-memory-p r) (call-space-hook-p r))
          (call-blocks-p r) (call-stalls-p r) (call-halts-p r)
          (call-end-block-p r) (call-exit-mask r))
  (format t "read writes-slots ~S~%" (mapcar #'symbol-name (call-writes-slots r)))
  (format t "write c-name ~A bits ~S~%" (call-c-name w) (call-result-bits w))
  (format t "write mem ~S block ~S stall ~S halt ~S hook ~S flags-w ~S~%"
          (list (call-reads-memory-p w) (call-writes-memory-p w) (call-space-hook-p w))
          (call-blocks-p w) (call-stalls-p w) (call-halts-p w)
          (call-space-hook-p w) (mapcar #'symbol-name (call-writes-flags w)))
  (format t "write mask ~S~%" (call-exit-mask w))
  (format t "entries ~S ~S~%"
          (cdr (assoc 'tcall-read *ctil-entries*))
          (cdr (assoc 'tcall-write *ctil-entries*))))

(let ((cpu (make-tcall :pc #x20)))
  (format t "read1 ~8,'0X status ~X cnt ~D~%" (tcall-read cpu 3) (tcall-status cpu) (tcall-ch-cnt cpu))
  (format t "read2 ~8,'0X status ~X wait ~D npc ~X~%"
          (tcall-read cpu 29) (tcall-status cpu) (tcall-wait-ch cpu) (tcall-npc cpu))
  (tcall-write cpu 5 #x12345678)
  (format t "write ~8,'0X~%" (tcall-ch-val cpu))
  (tcall-mix cpu 7 #x5A)
  (format t "mix gpr ~S ls ~X mem ~X flags ~D~%" (tcall-gpr cpu) (aref (tcall-ls cpu) 7) (mem-read 8 #x107)
          (tcall-flags cpu)))

;; what each body writes, read from it (CALL-WRITES): the place and the functions it is written through
(dolist (n '(tcall-read tcall-write tcall-mix))
  (format t "~(~A~) writes~%" n)
  (dolist (w (call-writes (find-call n t)))
    (format t "  ~A~@[ through ~{~(~A~)~^, ~}~]~%" (call-place-text (car w) 'tcall) (cdr w))))
