;;;; bus370.lisp - S/370 instructions on a machine's storage (bus.lisp): a page fault leaves nothing half done.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A segment- or page-translation exception nullifies an instruction: it has changed nothing, and runs again from its
;;;; start once the page is there ([S370POP] 5-9, 5-12). MOVE LONG and COMPARE LOGICAL LONG go on from the byte they
;;;; reached (7-25). Each instruction below that has more than one byte of operand runs with DAT on, on random operands
;;;; at the end of a page, some of them overlapping: once with every page there, and once with pages missing, each
;;;; given at its fault. Before a page is given, the registers, the condition code and the storage must be as they were;
;;;; at the end both runs must agree. Then the instruction-length code of a fetch that faults (6-8).

(in-package :isa.s390)

(defvar *b3-seed* 1)
(defun b3-random (n)
  (setq *b3-seed* (logand (+ (* *b3-seed* 1103515245) 12345) #x7fffffff))
  (mod (ash *b3-seed* -8) n))

(defun b3-check (label got want)
  (unless (equal got want) (error "FAIL ~A: got ~X want ~X" label got want)))

;; pages 0 to 7 are themselves; 8 and 9 are at 18000 and 1A000, 10 and 11 at 1C000 and 1E000
(defun b3-frame (page) (if (< page 8) (* page #x1000) (+ #x18000 (* (- page 8) #x2000))))
(defun b3-page (page there)
  (s390-store 16 (+ #x6000 (* 2 page)) (logior (ash (b3-frame page) -8) (if there 0 8))))

(defun b3-cpu ()
  (let ((cpu (make-s390)))
    (setf (s390-psw-hi cpu) (logior (ash 1 51) (ash 1 58))     ; the EC mode, DAT on
          (s390-amode cpu) 24
          (s390-msize cpu) #x40000
          (aref (s390-cr cpu) 0) #x00800000                    ; 4K pages, 64K segments
          (aref (s390-cr cpu) 1) #x00005000)
    (s390-store 32 #x5000 #xF0006000)
    (dotimes (page 16) (b3-page page (< page 12)))
    cpu))

(defun b3-registers (cpu)
  (append (coerce (s390-g cpu) 'list) (coerce (s390-cr cpu) 'list) (list (s390-cc cpu) (s390-pc cpu))))
(defun b3-storage (&optional near)
  "the four pages' doublewords; only those near the ends of a 2K block, where the operands are, when NEAR"
  (loop for page from 8 to 11
        append (loop for i below 512 when (or (not near) (< (logand (+ i 16) 255) 32))
                     collect (s390-load 64 (+ (b3-frame page) (* 8 i))))))

(defun b3-put (address bytes)
  "BYTES at the virtual ADDRESS"
  (loop for b in bytes for a from address do (s390-store 8 (+ (b3-frame (ash a -12)) (logand a #xFFF)) b)))

(defun b3-packed (n)
  "a packed field of N bytes, small enough for a product or a quotient"
  (append (loop repeat (- n 1) for z = (b3-random 3)
                collect (if (= z 0) 0 (logior (ash (b3-random 10) 4) (b3-random 10))))
          (list (logior (ash (b3-random 10) 4) (+ 10 (b3-random 6))))))

(defun b3-case (name k)
  "instruction NAME, its registers and its storage set -> (form . registers)"
  (let* ((edge (+ #x9000 (- (b3-random 24)))) (n (+ 1 (b3-random 40))) (n1 (+ 1 (b3-random 16))) (n2 (+ 1 (b3-random 16)))
         (a1 (if (= (b3-random 4) 0) (+ #x8800 (- (b3-random 24))) edge))       ; a 2K block of the same page too
         (a2 (if (= (b3-random 3) 0) (+ a1 (- (b3-random 12) 6)) (+ #xB000 (- (b3-random 24)))))
         (random (loop repeat 64 collect (b3-random 256)))
         (r (loop for i below 16 collect (+ (ash (b3-random 65536) 16) (b3-random 65536)))))
    (flet ((ss (&rest more) `(,name ,@more :b1 1 :d1 0 :b2 2 :d2 0)))
      (setf (nth 1 r) a1 (nth 2 r) a2)
      (dolist (page '(8 9 10 11)) (dotimes (i 512) (s390-store 64 (+ (b3-frame page) (* 8 i)) (+ (* i #x0101010101010101) page k))))
      (b3-put a2 random)
      (b3-put a1 (reverse random))
      (cons
       (ecase name
         ((lm) `(lm :r1 ,(b3-random 16) :r2 ,(b3-random 16) :b1 1 :d1 0))
         ((stm) `(stm :r1 ,(b3-random 16) :r2 ,(b3-random 16) :b1 1 :d1 0))
         ((lctl stctl) `(,name :r1 4 :r2 ,(+ 4 (b3-random 9)) :b1 1 :d1 0))
         ((stcm clm icm) `(,name :r1 3 :m2 ,(b3-random 16) :b1 1 :d1 0))
         ((mvc nc oc xc mvn mvz) (ss :l (- n 1)))
         ((tr) (when (= (b3-random 2) 0)                       ; a table over the page's end, some of it never used
                 (setf (nth 2 r) (- #xB000 128))
                 (dotimes (i 256) (b3-put (+ (- #xB000 128) i) (list (logand (* i 7) 255))))
                 (b3-put a1 (loop repeat 64 collect (b3-random (if (= (b3-random 2) 0) 128 256)))))
          (ss :l (- n 1)))
         ((mvo pack unpk) (ss :l1 (- n1 1) :l2 (- n2 1)))
         ((ed edmk) (b3-put a1 (cons #x40 (loop repeat 40 collect (nth (b3-random 6) '(#x20 #x20 #x20 #x21 #x22 #x6B)))))
          (unless (< (abs (- a1 a2)) 64)
            (b3-put a2 (loop repeat 40 collect (logior (ash (b3-random 10) 4) (if (= (b3-random 5) 0) 12 (b3-random 10))))))
          (ss :l (- n 1)))
         ((ap sp zap cp) (b3-put a1 (b3-packed n1)) (b3-put a2 (b3-packed n2)) (ss :l1 (- n1 1) :l2 (- n2 1)))
         ((mp dp) (let ((n2 (+ 1 (b3-random 5))))
                    (b3-put a2 (b3-packed n2))
                    (b3-put a1 (append (loop repeat (+ n2 (if (eq name 'dp) 1 0)) collect 0) (b3-packed 6)))
                    (ss :l1 (+ n2 5 (if (eq name 'dp) 1 0)) :l2 (- n2 1))))
         ((srp) (b3-put a1 (b3-packed n1)) (setf (nth 2 r) (b3-random 64)) `(srp :l1 ,(- n1 1) :m2 5 :b1 1 :d1 0 :b2 2 :d2 0))
         ((mvcl clcl) (setf (nth 4 r) a1 (nth 5 r) (b3-random 3000) (nth 6 r) a2 (nth 7 r) (+ (ash #x5A 24) (b3-random 3000)))
          (when (and (eq name 'clcl) (= (b3-random 2) 0))      ; equal for a long way
            (loop for page in '(8 9 10 11) do (dotimes (i 512) (s390-store 64 (+ (b3-frame page) (* 8 i)) 0))))
          `(,name :r1 4 :r2 6)))
       r))))

(defun b3-run (label form registers missing)
  "FORM on REGISTERS with the pages MISSING given as they fault -> (faults registers storage exception)"
  (let ((cpu (b3-cpu)) (faults 0) (long (member (first form) '(mvcl clcl))))
    (s390-write-code #x1000 (s390-assemble (list form) #x1000))
    (loop for v in registers for i from 0 do (setf (aref (s390-g cpu) i) v))
    (setf (s390-cc cpu) 1 (s390-pc cpu) #x1000)
    (dolist (page missing) (b3-page page nil))
    (loop
      (let ((before (unless long (list (b3-registers cpu) (b3-storage t)))))
        (s370-step cpu)
        (unless (= (s390-exc cpu) +exc-page+) (return))
        (unless long
          (unless (equal before (list (b3-registers cpu) (b3-storage t)))
            (error "FAIL ~A: ~S changed something before its page fault at ~X" label form (s390-tea cpu))))
        (b3-check label (s390-pc cpu) #x1000)
        (when (> (incf faults) 8) (error "FAIL ~A: ~S faults for ever" label form))
        (b3-page (ash (s390-tea cpu) -12) t)
        (setf (s390-exc cpu) 0)))
    (list faults (b3-registers cpu) (b3-storage) (s390-exc cpu))))

(dolist (name '(lm stm lctl stctl stcm clm icm mvc nc oc xc mvn mvz tr mvo pack unpk ed edmk ap sp zap cp mp dp srp mvcl clcl))
  (let ((faults 0) (raised 0))
    (dotimes (k 24)
      (setq *b3-seed* (+ 1 (* 1000 k)))
      (let* ((c (b3-case name k)) (start (b3-storage)) (all (b3-run name (car c) (cdr c) nil)))
        (flet ((restore () (loop for v in start for i from 0
                                 do (multiple-value-bind (page w) (floor i 512) (s390-store 64 (+ (b3-frame (+ 8 page)) (* 8 w)) v)))))
          (restore)
          (let ((some (b3-run name (car c) (cdr c) '(8 9 10 11))))
            (incf faults (first some))
            (when (/= (fourth all) 0) (incf raised))
            (b3-check (list name k 'faults-without) (first all) 0)
            (b3-check (list name k (car c) 'exception) (fourth some) (fourth all))
            (when (= (fourth all) 0)
              (b3-check (list name k (car c) 'registers) (second some) (second all))
              (unless (equal (third some) (third all)) (error "FAIL ~A ~D: ~S leaves another storage after its faults" name k (car c))))))))
    (format t "~(~A~): 24 cases, ~D page faults, ~D ended by another exception~%" name faults raised)))

;; MOVE LONG onto bytes it has still to move: condition code 3, nothing moved (7-25)
(let ((cpu (b3-cpu)))
  (b3-put #x8000 '(1 2 3 4 5 6 7 8))
  (loop for (r v) in '((4 #x8002) (5 6) (6 #x8000) (7 6)) do (setf (aref (s390-g cpu) r) v))
  (s390-write-code #x1000 (s390-assemble '((mvcl :r1 4 :r2 6)) #x1000))
  (setf (s390-pc cpu) #x1000)
  (s370-step cpu)
  (b3-check 'mvcl-overlap-cc (s390-cc cpu) 3)
  (b3-check 'mvcl-overlap (s390-load 64 #x18000) #x0102030405060708))

;; the fetch: ILC 1 and the instruction's own address for a page fault, the address moved on for an addressing
;; exception, and a specification exception at an odd address (6-8, 6-26)
(let ((cpu (b3-cpu)))
  (s390-store 64 104 (logior (ash 1 51) (ash 1 58) #x1000))    ; the program new PSW
  (loop for (what pc code old) in '((page #xC000 #x11 #xC000) (odd #x1001 6 #x1003))
        do (setf (s390-psw-hi cpu) (logior (ash 1 51) (ash 1 58)) (s390-pc cpu) pc (s390-exc cpu) 0)
           (s370-step cpu)
           (s370-program-interrupt cpu)
           (b3-check (list what 'code) (s390-load 16 142) code)
           (b3-check (list what 'ilc) (s390-load 16 140) 2)
           (b3-check (list what 'address) (s390-load 32 44) old))
  (setf (s390-psw-hi cpu) (ash 1 51) (s390-pc cpu) #x50000)    ; DAT off, past the storage's end
  (s370-step cpu)
  (s370-program-interrupt cpu)
  (b3-check 'addressing-code (s390-load 16 142) 5)
  (b3-check 'addressing-ilc (s390-load 16 140) 2)
  (b3-check 'addressing-address (s390-load 32 44) #x50002))

(format t "PASS s390_bus370~%")
