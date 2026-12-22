;;;; insnword.lisp - the instruction word read as its fields, lane maps, a raise beside a store.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Instructions added to the test ISA of tests/core/nisa.lisp (opcodes 1110 and 1111, which it
;;;; leaves free), each as CANON gives it (INSN-CANON), and what SYMEXEC finds it writes with the
;;;; static tests (on the fields) taken as guards, as a guest's front reads it (GUEST-EFFECTS):
;;;;  - WBIT and WFLD read the word INSN: a bit the encoding fixes is its constant, a bit of a field
;;;;    is that field's (CANON-INSN-WORD), so the raise on it is a static guard; a bit the encoding
;;;;    does not decode stays a read of INSN, which is known when the word is translated as the
;;;;    fields are (GUEST-FIELD-WIDTHS names it where the body reads it), so its raise is a static
;;;;    guard too;
;;;;  - LMAP is a lane map whose lane variable is named as a field (E): the binding list is no call
;;;;    (no write of an effect E), and LCAP's read of the field E by the word, inside that map, stays
;;;;    the field (the lane variable is named afresh);
;;;;  - STK stores, or raises by its size field: the raise is the branch left out, the store kept;
;;;;  - STN stores a halfword once or its bytes one by one by its field N (2 and 3 raise): the test on
;;;;    N chooses how many times it stores, so its store is :UNKNOWN to SYMEXEC, which names the test
;;;;    (*SX-COUNT-TESTS*), and a guest's front plans it at each value of N (GUEST-FRONT,
;;;;    FRONT-SPLIT-FIELDS): a case for N 0 and one for N 1, each with its own (= n k) guard, and none
;;;;    for the values that raise;
;;;;  - STL stores a byte for each bit of its field D: no store is left out for a guard, D has a case for
;;;;    each value, and the one for 0 stores nothing.

(in-package :core)

(definsn nrm wbit "1111 rd:3 ra:3 s:2 0100" (if (= (bit-at insn 5) 1) (raise :illegal) (set-reg gpr rd (reg gpr ra))))
(definsn nrm wfld "1110 rd:3 ra:3 k:2 .000"
  (if (= (bit-at insn 3) 1) (raise :illegal) (set-reg gpr rd (wrap 32 (+ (reg gpr ra) (bit-field insn 0 3) (bit-field insn 4 2) (bit-field insn 2 3))))))
(definsn nrm lmap "1111 rd:3 ra:3 e:2 0001"
  (set-reg wide (wrap 2 rd) (vlanes-le 16 4 (e) (lane-le 16 (reg wide (wrap 2 ra)) e))))
(definsn nrm lcap "1111 rd:3 ra:3 e:2 0010"
  (set-reg wide (wrap 2 rd) (vlanes-le 16 4 (e) (+ (lane-le 16 (reg wide (wrap 2 ra)) e) (bit-field insn 4 2)))))
(definsn nrm stk "1111 ra:3 rb:3 k:2 0011"
  (case k (0 (set-mem 32 (reg gpr ra) (reg gpr rb))) (t (raise :illegal))))
(definsn nrm stn "1111 ra:3 rb:3 n:2 0101"
  (case n
    (0 (set-mem 16 (reg gpr ra) (reg gpr rb)))
    (1 (set-mem 8 (reg gpr ra) (ash (reg gpr rb) -8)) (set-mem 8 (wrap 16 (+ (reg gpr ra) 1)) (reg gpr rb)))
    (t (raise :illegal))))
(definsn nrm stl "1111 ra:3 rb:3 d:2 0110"
  (when (logbitp 0 d) (set-mem 8 (reg gpr ra) (reg gpr rb)))
  (when (logbitp 1 d) (set-mem 8 (wrap 16 (+ (reg gpr ra) 1)) (ash (reg gpr rb) -8))))

(in-package :isel)

(defun tidy (x)
  "X with uninterned symbols named G1 G2 ... in order"
  (let ((seen nil))
    (labels ((walk (y)
               (cond ((and (symbolp y) y (null (symbol-package y)))
                      (or (cdr (assoc y seen))
                          (let ((g (make-symbol (format nil "G~D" (1+ (length seen))))))
                            (push (cons y g) seen) g)))
                     ((consp y) (cons (walk (car y)) (walk (cdr y))))
                     (t y))))
      (walk x))))

(let ((*print-pretty* nil))
  (dolist (name '(wbit wfld lmap lcap stk))
    (let* ((insn (find-insn 'core::nrm (intern (symbol-name name) :core)))
           (body (insn-canon insn))
           (*field-widths* (guest-field-widths 'core::nrm insn))
           (*assume* (guest-assumptions insn))
           (*static-test-p* #'static-p)
           (*static-guards* nil)
           (writes (symexec body)))
      (format t "~(~A~): ~S~%" name (tidy body))
      (format t "  writes ~S~%" (tidy (reverse writes)))
      (format t "  guards ~S~%" (tidy (reverse *static-guards*))))))

;; STN and STL: the tests that choose how many times each stores, then the front's cases
(dolist (name '(core::stn core::stl))
  (let* ((*print-pretty* nil)
         (insn (find-insn 'core::nrm name))
         (*field-widths* (guest-field-widths 'core::nrm insn))
         (*pure-fns* (guest-readers 'core::nrm))
         (*static-test-p* #'static-p))
    (let* ((*assume* (guest-assumptions insn))
           (*static-guards* nil)
           (*sx-count-tests* (list nil))
           (writes (symexec (insn-canon insn))))
      (format t "~(~A~): writes ~S~%" name (tidy (reverse writes)))
      (format t "  count tests ~S~%" (tidy (car *sx-count-tests*))))
    (dolist (item (funcall (guest-front 'core::nrm nil) insn))
      (format t "  case ~S~%    effects ~S~%    guards ~S~%"
              (first item) (tidy (second item)) (tidy (funcall (third item)))))))
