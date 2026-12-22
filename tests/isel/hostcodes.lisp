;;;; hostcodes.lisp - a host whose instructions write condition codes beside their result (host.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host is made for the test: CCH, 16-bit registers and SR, which holds two condition codes (DEFREGS
;;;; :codes) and a control field, LVL. An instruction that writes a code beside its result is a tile that
;;;; clobbers SR; one that writes LVL or the whole of SR beside it is none, nor is one that reads a code. CCS
;;;; is the same with :codes (): its ADD is no tile. As a guest, CCH's ADD keeps its codes: they are results.
;;;;
;;;; Then the case that must never pass: a value that needs a code after a tile that clobbered it. The host's
;;;; own tiles have no plan for it. A table with a tile that reads the code has one, and it is wrong, since
;;;; its inner ADD writes SR before RDC reads it: CODE-READER names that tile, and INSN-HOST refuses the
;;;; table (hostcodesbad.lisp, loaded after this file by isel_hostcodes_refused).

(defpackage :isa.cch (:use :cl :core))
(in-package :isa.cch)

(defmacro def-cch (name &rest codes)
  (flet ((sym (s) (intern (concatenate 'string (symbol-name name) "-" s))))
    `(progn
       (defstruct (,name (:conc-name ,(sym "")))
         (gpr (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
          :type (simple-array (unsigned-byte 16) (8)))
         (sr 0 :type (unsigned-byte 16))
         (pc 0 :type (unsigned-byte 16))
         (npc 2 :type (unsigned-byte 16)))
       (defisa ,name :width 16 :endian :big :state ,name)
       (defregs ,name (gpr :count 8 :width 16 :role :gpr)
         (sr :width 16 :role :flags ,@codes :fields ((c 0) (z 1) (lvl 4 3))))
       (defcontrol ,name :pc (,(sym "PC") cpu) :npc (,(sym "NPC") cpu) :addr-width 16 :insn-bytes 2))))

(def-cch cch :codes (c z))
(def-cch ccs :codes ())

(definsn ccs add "0001 rd:3 ra:3 rb:3 ..."
  (let ((x (+ (reg gpr ra) (reg gpr rb))))
    (set-reg gpr rd (wrap 16 x))
    (set-reg-fields sr c (bit-at x 16) z (b2i (= (wrap 16 x) 0)))))

(definsn cch add "0001 rd:3 ra:3 rb:3 ..."
  (let ((x (+ (reg gpr ra) (reg gpr rb))))
    (set-reg gpr rd (wrap 16 x))
    (set-reg-fields sr c (bit-at x 16) z (b2i (= (wrap 16 x) 0)))))
(definsn cch xor "0010 rd:3 ra:3 rb:3 ..." (set-reg gpr rd (logxor (reg gpr ra) (reg gpr rb))))
;; a call: the sum beside a write of the control field
(definsn cch call "0011 rd:3 ra:3 rb:3 ..."
  (set-reg gpr rd (wrap 16 (+ (reg gpr ra) (reg gpr rb))))
  (set-reg-field sr lvl 2))
;; the whole register written beside the difference
(definsn cch subr "0100 rd:3 ra:3 rb:3 ..."
  (set-reg gpr rd (wrap 16 (- (reg gpr ra) (reg gpr rb))))
  (set-reg sr (reg gpr rb)))
;; readers of a code, and an instruction with no result but codes
(definsn cch adc "0101 rd:3 ra:3 rb:3 ..."
  (set-reg gpr rd (wrap 16 (+ (reg gpr ra) (reg gpr rb) (reg-field sr c)))))
(definsn cch rdc "0110 rd:3 ........." (set-reg gpr rd (reg-field sr c)))
(definsn cch tst "0111 ra:3 ........." (set-reg-fields sr c 0 z (b2i (= (reg gpr ra) 0))))

(in-package :isel)

(defparameter *cch-read-tile*
  '(:op isa.cch::rdc :rkind :i64 :params nil :okinds nil :body (:flag isa.cch::sr isa.cch::c) :traps nil)
  "a tile that reads a condition code, as no instruction of a host gives it")

(let ((*print-pretty* nil) (isa 'isa.cch::cch))
  (dolist (i (isa-insn-list isa))
    (let ((tl (insn-tile-of isa (insn-name i))))
      (format t "~(~A~): ~A~%" (insn-name i)
              (if tl (format nil "tile ~(~S~), clobbers ~(~S~)" (getf tl :body) (getf tl :clobbers)) "no tile"))))
  (format t "add with no field in :codes: ~A~%" (if (insn-tiles 'isa.cch::ccs) "tile" "no tile"))
  (format t "add as a guest: ~A~%"
          (if (insn-result (find-insn isa 'isa.cch::add)) "its codes were lost" "more than one result"))
  (let* ((host (insn-host isa))
         (own (funcall (host-entry host :tiles)))
         (bad (append own (list *cch-read-tile*)))
         (goal '(wrap 16 (+ (wrap 16 (+ (:reg a) (:reg b))) (:flag isa.cch::sr isa.cch::c)))))
    (flet ((plan (tiles)
             (with-isel-host ((list* :tiles (lambda () tiles) host))
               (let ((*uwidth-leaf* (lambda (x) (and (consp x) (case (car x) (:reg 16) (:flag 1))))))
                 (multiple-value-bind (cost plan) (cover goal :i64 nil (make-hash-table :test 'equal))
                   (if cost (format nil "~(~S~)" plan) "none"))))))
      (format t "a sum plus a code, the host's tiles: plan ~A~%" (plan own))
      (format t "with a tile that reads the code, unchecked: plan ~A~%" (plan bad))
      (format t "code-reader of the host's tiles: ~(~S~); with that tile: ~(~S~)~%"
              (multiple-value-list (code-reader own))
              (multiple-value-bind (tl name) (code-reader bad) (list (getf tl :op) name))))))
