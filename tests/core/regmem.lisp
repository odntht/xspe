;;;; regmem.lisp - register files in flat memory, values below a bound, and SET-REGISTERS (src/core/regs.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A chip whose rules name its memory: the halfwords of a RAM, most significant byte first, and its bytes under a view of
;;;; none (a file of its own further up). What a read and a write become, that they meet the memory that MEM-READ sees, and
;;;; what is refused. SET-REGISTERS: two registers change places, and of two writes to one register the last stays.

(in-package :core)

(defstruct (rmem (:conc-name rmem-)) (x 0 :type u32) (y 0 :type u32) (base #x3000 :type u32)
  (c (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3))))
(defregs rmem
  (ram :count 64 :width 16 :memory #x1000 :order :be :doc "halfwords") (same :count 64 :width 16 :alias (ram 0))
  (little :count 16 :width 32 :memory #x2000 :order :le) (bytes :count 16 :width 8 :memory 0 :order :be)
  (moved :count 16 :width 16 :memory (rmem-base cpu) :order :le)
  (x :width 8 :storage 32) (y :width 8 :storage 32 :below 192) (c :count 3 :width 8 :storage 32))
(defisa rmi :width 8 :word 16 :endian :big :state rmem)
(definsn rmi put "0001 n:6 ------" (set-reg ram n #x1234) (set-reg same (+ n 1) #x5678) (set-reg little 1 #xA1B2C3D4) (set-reg moved 2 #xBEEF))
(definsn rmi get "0010 n:6 ------" (set-registers ((c 0) (ldb (byte 8 8) (reg ram n))) ((c 1) (ldb (byte 8 0) (reg same (+ n 1)))) ((c 2) (ldb (byte 8 0) (reg little 1)))))
(definsn rmi swap "0011 ------------" (set-registers (x (reg y)) (y (reg x)) ((c i 3) (+ i 10))))
(definsn rmi twice "0100 ------------" (set-registers (x 1) ((c 1) 5) (x 2) ((c i 2) (+ i 20))))
(definsn rmi names "0101 ------------" (set-registers ((ram 5) #x1111) ((same 5) #x2222)) (set-registers ((same 6) #x3333) ((ram 6) #x4444)))
(define-executor rmi-step rmi)

(let ((s (make-rmem)))
  (flet ((show (what) (format t "~A: x ~D y ~D c ~A~%" what (rmem-x s) (rmem-y s) (map 'list #'identity (rmem-c s)))))
    (rmi-step s #x1140)
    (format t "memory: ~2,'0X~2,'0X ~4,'0X, ~2,'0X..~2,'0X, ~4,'0X~%" (mem-read 8 #x100A) (mem-read 8 #x100B) (mem-read 16 #x100C)
            (mem-read 8 #x2004) (mem-read 8 #x2007) (mem-read 16 #x3004 :le))
    (rmi-step s #x2140) (show "read back")
    (setf (rmem-x s) 7 (rmem-y s) 9)
    (rmi-step s #x3000) (show "changed places")
    (rmi-step s #x4000) (show "written twice")
    (rmi-step s #x5000) (format t "written twice, by two names: ~4,'0X ~4,'0X~%" (mem-read 16 #x100A) (mem-read 16 #x100C))))
(let ((*isa-context* 'rmem))
  (dolist (f '((reg ram 3) (reg bytes (+ a b)) (set-reg little n v) (reg moved n) (reg c 1))) (format t "~S -> ~S~%" f (macroexpand-1 f))))
(format t "limits: ~A~%" (mapcar (lambda (f) (list f (regs-limit 'rmem f))) '(x y c ram)))
(flet ((clash (a b) (let ((two (regs-in-one-place (list (make-regs-file 'rmem a) (make-regs-file 'rmem b))))) (if two (mapcar #'rf-name two) "apart"))))
  (format t "side by side: ~A~%" (clash '(a :count 4 :width 16 :memory 0 :order :le) '(b :count 4 :width 16 :memory 8 :order :le)))
  (format t "one byte over: ~A~%" (clash '(a :count 4 :width 16 :memory 0 :order :le) '(b :count 4 :width 8 :memory 7 :order :le))))
