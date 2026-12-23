;;;; rspref.lisp - the RSP's vector instructions against a plain reading of what each does to one lane (mips_rspref).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The description (rspvu.lisp) says each instruction as maps over whole vectors and slices of the accumulator. Here
;;;; each is said once more as [AETHER64]'s src/rsp/rsp_vu.c says it, one lane at a time in plain integers: the
;;;; accumulator one signed number of 48 bits, a flag one bit. Both run on edge values and random ones, with every
;;;; element, and all of the vector unit's state is compared. The loads and stores the same way, one byte at a time.

(in-package :isa.mips)

(defvar *rr-cpu* (make-mips))
(defvar *rr-seed* 20261223)
(defun rr-rand (n)
  (setq *rr-seed* (ldb (byte 64 0) (+ (* *rr-seed* 6364136223846793005) 1442695040888963407)))
  (mod (ash *rr-seed* -33) n))
(defparameter *rr-edges* '(0 1 2 31 32 #xFFFF #xFFFE #x7FFF #x7FFE #x8000 #x8001 #x4000 #xC000 #x00FF #xFFE0))
(defun rr-lane () (if (< (rr-rand 3) 2) (nth (rr-rand (length *rr-edges*)) *rr-edges*) (rr-rand 65536)))
(defun rr-lanes () (loop repeat 8 collect (rr-lane)))
(defun rr-near (lanes)
  "LANES again, some negated, complemented, one more, or new: the pairs a compare or a clip test turns on"
  (mapcar (lambda (x) (ldb (byte 16 0) (case (rr-rand 5) (0 x) (1 (- x)) (2 (lognot x)) (3 (1+ x)) (t (rr-lane))))) lanes))
(defun rr-vector (lanes) (let ((v 0)) (dolist (x lanes v) (setq v (logior (ash v 16) x)))))
(defun rr-list (v) (loop for n below 8 collect (ldb (byte 16 (* 16 (- 7 n))) v)))

(defun s16 (x) (sext 16 x))
(defun u16 (x) (ldb (byte 16 0) x))
(defun s48 (x) (sext 48 (ldb (byte 48 0) x)))
(defun clamp16 (x) (u16 (max -32768 (min 32767 x))))

;; one lane: the state ACC (signed, 48 bits), CO NE (VCO's bits), CL CH (VCC's), CE (VCE's) -> the lane of vd and the new ones
(defvar *acc*) (defvar *co*) (defvar *ne*) (defvar *cl*) (defvar *ch*) (defvar *ce*)
(defun low (x) (setq *acc* (s48 (logior (logandc2 *acc* #xFFFF) (u16 x)))) (u16 x)) ; "acc_lo = res"
(defun clamp-u (a) (let ((h (ash a -16))) (cond ((< h 0) 0) ((> h 32767) #xFFFF) (t h))))
(defun clamp-l (a) (let ((h (ash a -16))) (cond ((< h -32768) 0) ((> h 32767) #xFFFF) (t (u16 a)))))
(defun bit-of (test) (if test 1 0))

(defun rr-one (op vs s tv)
  "instruction OP on the lanes S and TV (unsigned); VS the field"
  (let* ((ss (s16 s)) (ts (s16 tv)))
    (flet ((product (p clamp &optional more) (setq *acc* (s48 (if more (+ *acc* p) p))) (funcall clamp *acc*))
           (hi (a) (clamp16 (ash a -16)))
           (choose (c) (setq *cl* (bit-of c) *ch* 0 *co* 0 *ne* 0) (low (if c s tv))))
      (ecase op
        (vmulf (product (+ (* ss ts 2) 32768) #'hi)) (vmulu (product (+ (* ss ts 2) 32768) #'clamp-u))
        (vmacf (product (* ss ts 2) #'hi t)) (vmacu (product (* ss ts 2) #'clamp-u t))
        (vmudl (product (ash (* s tv) -16) #'clamp-l)) (vmadl (product (ash (* s tv) -16) #'clamp-l t))
        (vmudm (product (* ss tv) #'hi)) (vmadm (product (* ss tv) #'hi t))
        (vmudn (product (* s ts) #'clamp-l)) (vmadn (product (* s ts) #'clamp-l t))
        (vmudh (product (* ss ts 65536) #'hi)) (vmadh (product (* ss ts 65536) #'hi t))
        ((vrndp vrndn) (when (if (eq op 'vrndp) (>= *acc* 0) (< *acc* 0)) (setq *acc* (s48 (+ *acc* (if (oddp vs) (* ts 65536) ts))))) (hi *acc*))
        (vmulq (let ((a (* ss ts 65536))) (setq *acc* (s48 (if (< a 0) (+ a (* 31 65536)) a)))) (logand (hi (ash *acc* -1)) #xFFF0))
        (vmacq (cond ((logbitp 21 *acc*)) ((< *acc* 0) (setq *acc* (s48 (+ *acc* (* 32 65536))))) ((>= *acc* (* 32 65536)) (setq *acc* (s48 (- *acc* (* 32 65536))))))
         (logand (hi (ash *acc* -1)) #xFFF0))
        ((vadd vsub) (let ((r (if (eq op 'vadd) (+ ss ts *co*) (- ss ts *co*)))) (low r) (setq *co* 0 *ne* 0) (clamp16 r)))
        (vaddc (let ((r (+ s tv))) (setq *co* (ash r -16) *ne* 0) (low r)))
        (vsubc (let ((r (- s tv))) (setq *co* (bit-of (< r 0)) *ne* (bit-of (/= r 0))) (low r)))
        (vabs (let ((r (cond ((< ss 0) (- ts)) ((= ss 0) 0) (t ts)))) (low r) (clamp16 r)))
        (vlt (choose (or (< ss ts) (and (= ss ts) (= *co* 1) (= *ne* 1))))) (vge (choose (or (> ss ts) (and (= ss ts) (not (and (= *co* 1) (= *ne* 1)))))))
        (veq (choose (and (= ss ts) (= *ne* 0)))) (vne (choose (or (/= ss ts) (= *ne* 1))))
        (vmrg (setq *co* 0 *ne* 0) (low (if (= *cl* 1) s tv)))
        (vch (let ((sign (< (logxor ss ts) 0)))
               (if sign
                   (let ((sum (+ ss ts)))
                     (setq *cl* (bit-of (<= sum 0)) *ch* (bit-of (< ts 0)) *ce* (bit-of (= sum -1)) *ne* (bit-of (not (or (= sum 0) (= sum -1)))) *co* 1)
                     (low (if (<= sum 0) (- ts) s)))
                   (let ((diff (- ss ts)))
                     (setq *cl* (bit-of (< ts 0)) *ch* (bit-of (>= diff 0)) *ce* 0 *ne* (bit-of (/= diff 0)) *co* 0)
                     (low (if (>= diff 0) tv s))))))
        (vcl (prog1 (if (= *co* 1)
                        (progn (when (= *ne* 0)
                                 (let* ((sum (+ s tv)) (carry (> sum #xFFFF)) (zero (= (u16 sum) 0)))
                                   (setq *cl* (bit-of (if (= *ce* 1) (or zero (not carry)) (and zero (not carry)))))))
                               (low (if (= *cl* 1) (- tv) s)))
                        (progn (when (= *ne* 0) (setq *ch* (bit-of (>= s tv))))
                               (low (if (= *ch* 1) tv s))))
               (setq *co* 0 *ne* 0 *ce* 0)))
        (vcr (prog1 (if (< (logxor ss ts) 0)
                        (progn (setq *ch* (bit-of (< ts 0)) *cl* (bit-of (<= (+ ss ts 1) 0))) (low (if (= *cl* 1) (lognot tv) s)))
                        (progn (setq *cl* (bit-of (< ts 0)) *ch* (bit-of (>= (- ss ts) 0))) (low (if (= *ch* 1) tv s))))
               (setq *co* 0 *ne* 0 *ce* 0)))
        (vand (low (logand s tv))) (vnand (low (lognot (logand s tv)))) (vor (low (logior s tv)))
        (vnor (low (lognot (logior s tv)))) (vxor (low (logxor s tv))) (vnxor (low (lognot (logxor s tv))))))))

(defun rr-element (e n)
  "the lane of vt that lane N takes: \"0-1 use every lane as-is; 2-3 replicate even or odd lanes in pairs; 4-7 replicate one lane
   per half; 8-15 broadcast lane e-8\""
  (cond ((< e 2) n) ((< e 4) (+ (* 2 (floor n 2)) (- e 2))) ((< e 8) (+ (* 4 (floor n 4)) (- e 4))) (t (- e 8))))

(defun rr-bits (flags) (loop for f in flags for n from 0 sum (ash f n)))

(defun rr-wrong (op as rounds)
  "how many of ROUNDS states OP leaves otherwise than the reading of AS does"
  (let ((cpu *rr-cpu*) (wrong 0))
    (dotimes (round rounds wrong)
      (let* ((e (mod round 16)) (vs (1+ (rr-rand 4))) (vd (if (= (rr-rand 4) 0) vs 7)) (a (rr-lanes)) (b (if (= (rr-rand 2) 0) (rr-near a) (rr-lanes)))
             (acc (loop repeat 8 collect (case (rr-rand 3) (0 (s48 (ash (rr-rand 65536) 32))) (1 (s16 (rr-lane))) (t (s48 (logior (ash (rr-lane) 32) (ash (rr-lane) 16) (rr-lane)))))))
             (co (rr-rand 65536)) (cc (rr-rand 65536)) (ce (rr-rand 256)) (out nil))
        (setf (aref (mips-rspvr cpu) vs) (rr-vector a) (aref (mips-rspvr cpu) 9) (rr-vector b) (mips-rspvco cpu) co (mips-rspvcc cpu) cc (mips-rspvce cpu) ce
              (mips-rspacch cpu) (rr-vector (mapcar (lambda (x) (u16 (ash x -32))) acc)) (mips-rspaccm cpu) (rr-vector (mapcar (lambda (x) (u16 (ash x -16))) acc))
              (mips-rspaccl cpu) (rr-vector (mapcar #'u16 acc)))
        (dotimes (n 8)
          (let ((*acc* (nth n acc)) (*co* (ldb (byte 1 n) co)) (*ne* (ldb (byte 1 (+ n 8)) co)) (*cl* (ldb (byte 1 n) cc)) (*ch* (ldb (byte 1 (+ n 8)) cc)) (*ce* (ldb (byte 1 n) ce)))
            (let ((r (rr-one as vs (nth n a) (nth (rr-element e n) b)))) (push (list r *acc* *co* *ne* *cl* *ch* *ce*) out))))
        (setq out (reverse out))
        (rsp-execute cpu (car (mips-assemble :rsp `((,op ,vd ,vs 9 ,e)) 0)))
        (unless (and (equal (rr-list (aref (mips-rspvr cpu) vd)) (mapcar #'first out))
                     (equal (rr-list (mips-rspacch cpu)) (mapcar (lambda (o) (u16 (ash (second o) -32))) out))
                     (equal (rr-list (mips-rspaccm cpu)) (mapcar (lambda (o) (u16 (ash (second o) -16))) out))
                     (equal (rr-list (mips-rspaccl cpu)) (mapcar (lambda (o) (u16 (second o))) out))
                     (= (mips-rspvco cpu) (logior (rr-bits (mapcar #'third out)) (ash (rr-bits (mapcar #'fourth out)) 8)))
                     (= (mips-rspvcc cpu) (logior (rr-bits (mapcar #'fifth out)) (ash (rr-bits (mapcar #'sixth out)) 8)))
                     (= (mips-rspvce cpu) (rr-bits (mapcar #'seventh out))))
          (incf wrong))))))

(let ((ops '(vmulf vmulu vmacf vmacu vmudl vmadl vmudm vmadm vmudn vmadn vmudh vmadh vrndp vrndn vmulq vmacq vadd vsub vaddc vsubc vabs vlt vge veq vne
             vmrg vch vcl vcr vand vnand vor vnor vxor vnxor)) (bad 0))
  (dolist (op ops)
    (let ((wrong (rr-wrong op op 160)))
      (unless (= wrong 0) (incf bad wrong) (format t "~(~A~): ~D of 160 wrong~%" op wrong))))
  (format t "~D instructions, 160 states each: ~D wrong~%" (length ops) bad)
  ;; a reading that is nearly right is told apart
  (dolist (pair '((vmadn vmadm) (vlt vge) (vch vcr) (vrndp vrndn) (vmulf vmulu)))
    (format t "~(~A read as ~A~): ~:[not told apart~;told apart~]~%" (first pair) (second pair) (< 0 (rr-wrong (first pair) (second pair) 160)))))

;; the loads and stores that take a row of bytes: which byte of DMEM goes to which of vt, (register byte . DMEM offset) ...
(defun rr-bytes (op a e)
  (let ((k (mod a 16)))
    (ecase op
      ((lbv lsv llv ldv) (loop for i below (ecase op (lbv 1) (lsv 2) (llv 4) (ldv 8)) when (< (+ e i) 16) collect (cons (+ e i) (+ a i))))
      ((sbv ssv slv sdv) (loop for i below (ecase op (sbv 1) (ssv 2) (slv 4) (sdv 8)) collect (cons (mod (+ e i) 16) (+ a i))))
      (lqv (loop for i below (- 16 k) when (< (+ e i) 16) collect (cons (+ e i) (+ a i))))
      (lrv (loop for i below k for b = (+ (- 16 k) e i) when (< b 16) collect (cons b (+ (- a k) i))))
      (sqv (loop for i below (- 16 k) collect (cons (mod (+ e i) 16) (+ a i))))
      (srv (loop for i below k collect (cons (mod (+ e i (- 16 k)) 16) (+ (- a k) i)))))))
(let ((cpu *rr-cpu*) (bad 0) (ops '(lbv lsv llv ldv lqv lrv sbv ssv slv sdv sqv srv)))
  (flet ((byte-of (v b) (ldb (byte 8 (* 8 (- 15 b))) v)))
    (dolist (op ops)
      (dotimes (round 160)
        (let* ((e (if (< (rr-rand 2) 1) 0 (rr-rand 16))) (off (- (rr-rand 5) 2)) (scale (ecase op ((lbv sbv) 1) ((lsv ssv) 2) ((llv slv) 4) ((ldv sdv) 8) ((lqv lrv sqv srv) 16)))
               (base (if (= (rr-rand 3) 0) (+ 4064 (rr-rand 64)) (rr-rand 4096))) (a (+ base (* off scale))) (v (rr-vector (rr-lanes)))
               (mem (loop for i below 4096 collect (rr-rand 256))) (want v) (after (copy-list mem)))
          (loop for x in mem for i from 0 do (set-dmem8 i x))
          (setf (aref (mips-gpr cpu) 3) (ldb (byte 32 0) base) (aref (mips-rspvr cpu) 5) v)
          (loop for (b . m) in (rr-bytes op a e)
                do (if (member op '(lbv lsv llv ldv lqv lrv))
                       (setq want (dpb (nth (mod m 4096) mem) (byte 8 (* 8 (- 15 b))) want))
                       (setf (nth (mod m 4096) after) (byte-of v b))))
          (rsp-execute cpu (car (mips-assemble :rsp `((,op 5 ,e ,off 3)) 0)))
          (unless (and (= want (aref (mips-rspvr cpu) 5)) (loop for x in after for i from 0 always (= x (dmem8 i)))) (incf bad)))))
    (format t "~D loads and stores, 160 states each: ~D wrong~%" (length ops) bad)))

;; At DMEM's end: each of the 23 loads and stores at its last 16 addresses and at the 16 after them, which wrap to its
;; start, with every element. The 16 bytes before DMEM and the 16 behind it stay as they were: behind it lies the
;; program's memory. The twelve that RR-BYTES knows are held to it as well.
(let ((cpu *rr-cpu*) (runs 0) (bad 0) (outside 0) (known '(lbv lsv llv ldv lqv lrv sbv ssv slv sdv sqv srv)) (window (append (loop for i from 4056 below 4096 collect i) (loop for i below 32 collect i)))
      (mem (make-array 4096 :initial-element 0)))
  (flet ((byte-of (v b) (ldb (byte 8 (* 8 (- 15 b))) v)) (guard (i) (ldb (byte 8 0) (+ 85 (* 37 i)))))
    (loop for i from 1 to 16 do (mem-write 8 (- +rsp-dmem+ i) (guard i)) (mem-write 8 (+ +rsp-dmem+ 4095 i) (guard (+ i 16))))
    (dolist (op (append known '(lpv luv lhv lfv ltv spv suv shv sfv swv stv)))
      (loop for a from 4080 below 4112
            do (dotimes (e 16)
                 (let* ((v (rr-vector (rr-lanes))) (want v))
                   (dolist (i window) (let ((x (rr-rand 256))) (setf (aref mem i) x) (set-dmem8 i x)))
                   (setf (aref (mips-gpr cpu) 3) a (aref (mips-rspvr cpu) 5) v)
                   (when (member op known)
                     (loop for (b . m) in (rr-bytes op a e)
                           do (if (member op '(lbv lsv llv ldv lqv lrv))
                                  (setq want (dpb (aref mem (mod m 4096)) (byte 8 (* 8 (- 15 b))) want))
                                  (setf (aref mem (mod m 4096)) (byte-of v b)))))
                   (rsp-execute cpu (car (mips-assemble :rsp `((,op ,(if (member op '(ltv stv)) 0 5) ,e 0 3)) 0)))
                   (incf runs)
                   (when (member op known)
                     (unless (and (= want (aref (mips-rspvr cpu) 5)) (loop for i in window always (= (aref mem i) (dmem8 i)))) (incf bad)))
                   (unless (loop for i from 1 to 16 always (and (= (mem-read 8 (- +rsp-dmem+ i)) (guard i)) (= (mem-read 8 (+ +rsp-dmem+ 4095 i)) (guard (+ i 16)))))
                     (incf outside))))))
    (format t "at DMEM's end: ~D runs, ~D wrong, ~D touch a byte outside~%" runs bad outside)))
