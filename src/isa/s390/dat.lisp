;;;; dat.lisp - S/370 storage: dynamic address translation, prefixing, key protection, reference and change bits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What an S/370 storage access does ([S370POP] chapter 3, "Storage"), for the
;;;; model's instructions and the machine's bus (bus.lisp):
;;;;
;;;;   virtual --DAT--> real --prefixing--> absolute (the flat memory's address)
;;;;
;;;;   * DAT is on in the EC mode with PSW bit 5 ([S370POP] 3-21). The translation
;;;;     format, CR0 bits 8-12, chooses 2K or 4K pages and 64K or 1M segments
;;;;     (3-23); CR1 holds the segment table's length and origin. A segment-table
;;;;     entry is 4 bytes (PTL bits 0-3, page-table origin bits 8-28, I bit 31), a
;;;;     page-table entry 2 bytes (the PFRA, the I bit, bits that must be zero), 3-25
;;;;     and 3-26. An invalid entry is a segment- or page-translation exception
;;;;     (codes 16, 17), a table length exceeded one too; a bad format a
;;;;     translation-specification exception (18). The faulting address goes to
;;;;     TEA (stored at real 144 by the interruption, psw.lisp). This model has no
;;;;     TLB: every access walks the tables, which PURGE TLB then has nothing to
;;;;     purge ([S370POP] 3-28: a TLB is an implementation's choice).
;;;;   * Prefixing swaps real 0-4095 with the 4K block at the prefix (3-12).
;;;;   * An absolute address at or past the main storage's size (msize, when not
;;;;     0) is an addressing exception (5).
;;;;   * Key-controlled protection (3-7): a store with a PSW key other than 0
;;;;     whose key differs from the block's ACC is a protection exception (4); a
;;;;     fetch too when the block's F bit is one. Low-address protection (CR0 bit
;;;;     3) refuses stores to real 0-511 in any key (3-10).
;;;;   * Each access sets the block's reference bit, each store its change bit
;;;;     (3-6): MVS's paging reads them (ISK, RRB).
;;;;
;;;; A key is held for each 2K block of the first 16 MiB in the state (state.lisp):
;;;; ACC in bits 7..4, F bit 3, R bit 2, C bit 1 (ISK's bits 24-30 shifted right by 0).
;;;; The functions answer +NO-ADDR+ after setting the exception (s390-exc) and TEA.

(in-package :isa.s390)

(defconstant +no-addr+ #xFFFFFFFF)
(defconstant +acc-fetch+ 0)
(defconstant +acc-store+ 1)
(defconstant +acc-ifetch+ 2)

(defconstant +key-f+ 8)
(defconstant +key-r+ 4)
(defconstant +key-c+ 2)

;;; ---- the PSW's bits, MSB-0 as the manual numbers them ([S370POP] 4-6, 4-8) ----------------

(defmacro psw-bit (n) `(bit-at (s390-psw-hi cpu) ,(- 63 n)))
(defmacro cr32-bit (r n) `(bit-at (aref (s390-cr cpu) ,r) ,(- 31 n)))

(defmacro privileged ()
  "in an instruction's body: the privileged-operation exception in the problem state (PSW bit 15 in
   every format up to ESA/390, [S370POP] 4-6)"
  `(when (= (psw-bit 15) 1) (raise :privileged)))

(defun s370-ec-p (cpu)
  "true in the EC mode (PSW bit 12)"
  (declare (type s390 cpu))
  (= (bit-at (s390-psw-hi cpu) 51) 1))

(defun s370-dat-p (cpu)
  "true when DAT is on: the EC mode with PSW bit 5"
  (declare (type s390 cpu))
  (and (s370-ec-p cpu) (= (bit-at (s390-psw-hi cpu) 58) 1)))

(defun s370-psw-key (cpu)
  "the PSW key, bits 8-11"
  (declare (type s390 cpu))
  (the (unsigned-byte 4) (bit-field (s390-psw-hi cpu) 52 4)))

;;; ---- real and absolute ---------------------------------------------------------------------

(defun s370-absolute (cpu ra)
  "the absolute address of real address RA: prefixing ([S370POP] 3-12)"
  (declare (type s390 cpu) (type (unsigned-byte 32) ra))
  (let ((blk (logand ra #xFFFFF000)) (px (s390-px cpu)))
    (the (unsigned-byte 32)
         (cond ((= blk 0) (logior px (logand ra #xFFF)))
               ((= blk px) (logand ra #xFFF))
               (t ra)))))

(defun s370-in-storage-p (cpu aa)
  "true when absolute address AA is in the main storage"
  (declare (type s390 cpu) (type (unsigned-byte 32) aa))
  (or (= (s390-msize cpu) 0) (< aa (s390-msize cpu))))

(defun s370-real-read (cpu ra n)
  "the N-bit big-endian value at real address RA, for the translation tables and interruptions: no
   key check, the reference bit set; +NO-ADDR+'s exception (addressing) is the caller's to raise"
  (declare (type s390 cpu) (type (unsigned-byte 32) ra) (type (unsigned-byte 8) n))
  (let ((aa (s370-absolute cpu ra)))
    (declare (type (unsigned-byte 32) aa))
    (setf (aref (s390-keys cpu) (logand (ash aa -11) 8191))
          (logior (aref (s390-keys cpu) (logand (ash aa -11) 8191)) +key-r+))
    (the (unsigned-byte 64)
         (cond ((= n 16) (mem-read 16 aa :be))
               ((= n 32) (mem-read 32 aa :be))
               (t (mem-read 64 aa :be))))))

(defun s370-real-write (cpu ra n v)
  "store the N-bit value V big-endian at real address RA (interruptions): no key check, R and C set"
  (declare (type s390 cpu) (type (unsigned-byte 32) ra) (type (unsigned-byte 8) n) (type (unsigned-byte 64) v))
  (let ((aa (s370-absolute cpu ra)))
    (declare (type (unsigned-byte 32) aa))
    (setf (aref (s390-keys cpu) (logand (ash aa -11) 8191))
          (logior (aref (s390-keys cpu) (logand (ash aa -11) 8191)) +key-r+ +key-c+))
    (cond ((= n 8) (mem-write 8 aa v))
          ((= n 16) (mem-write 16 aa v :be))
          ((= n 32) (mem-write 32 aa v :be))
          (t (mem-write 64 aa v :be))))
  nil)

;;; ---- dynamic address translation ([S370POP] 3-21 to 3-34) ---------------------------------

;; the results of a table walk, for LOAD REAL ADDRESS: the code (0 translated, 1 segment invalid,
;; 2 page invalid, 3 the segment table's length exceeded, 6 the page table's, 4 a
;; translation-specification exception, 5 an addressing exception on a table entry) and the address
;; (the real address, or the entry's)
(defconstant +walk-ok+ 0)
(defconstant +walk-seg-invalid+ 1)
(defconstant +walk-page-invalid+ 2)
(defconstant +walk-length+ 3)
(defconstant +walk-spec+ 4)
(defconstant +walk-addressing+ 5)
(defconstant +walk-pt-length+ 6)

(defun s370-walk (cpu va)
  "walk the tables for virtual address VA (24 bits) -> (logior (ash code 32) address); see the codes
   above. The tables are in real storage; the segment table is CR1's"
  (declare (type s390 cpu) (type (unsigned-byte 32) va))
  (let* ((cr0 (logand (aref (s390-cr cpu) 0) #xFFFFFFFF))
         (cr1 (logand (aref (s390-cr cpu) 1) #xFFFFFFFF))
         (tf (bit-field cr0 19 5))                        ; CR0 bits 8-12
         (va24 (logand va #xFFFFFF)))
    (declare (type (unsigned-byte 32) cr0 cr1 va24) (type (unsigned-byte 5) tf))
    ;; 10000: 4K pages, 64K segments; 10010: 4K, 1M; 01000: 2K, 64K; 01010: 2K, 1M (3-23)
    (unless (or (= tf #b10000) (= tf #b10010) (= tf #b01000) (= tf #b01010))
      (return-from s370-walk (ash +walk-spec+ 32)))
    (let* ((p4k (= (bit-at tf 4) 1))
           (s1m (= (bit-at tf 1) 1))
           (sx (if s1m (ash va24 -20) (ash va24 -16)))     ; segment index
           (pstl (bit-field cr1 24 8))
           (psto (logand cr1 #x00FFFFC0))
           (ste-a (wrap 32 (+ psto (* sx 4)))))
      (declare (type (unsigned-byte 32) sx pstl psto ste-a))
      ;; the segment table holds (PSTL + 1) x 16 entries
      (when (> (ash sx -4) pstl)
        (return-from s370-walk (logior (ash +walk-length+ 32) ste-a)))
      (unless (s370-in-storage-p cpu (s370-absolute cpu ste-a))
        (return-from s370-walk (logior (ash +walk-addressing+ 32) ste-a)))
      (let ((ste (wrap 32 (s370-real-read cpu ste-a 32))))
        (declare (type (unsigned-byte 32) ste))
        (when (= (bit-at ste 0) 1)
          (return-from s370-walk (logior (ash +walk-seg-invalid+ 32) ste-a)))
        ;; bits 4-7 and 29-30 must be zero (no segment protection, no common segments)
        (unless (and (= (bit-field ste 24 4) 0) (= (bit-field ste 1 2) 0))
          (return-from s370-walk (ash +walk-spec+ 32)))
        (let* ((ptl (bit-field ste 28 4))
               (pto (logand ste #x00FFFFF8))
               (bits (if s1m (if p4k 8 9) (if p4k 4 5)))   ; the page index's width
               (px (bit-field va24 (if p4k 12 11) bits))
               (pte-a (wrap 32 (+ pto (* px 2)))))
          (declare (type (unsigned-byte 32) ptl pto px pte-a) (type (unsigned-byte 8) bits))
          ;; the page table holds (PTL + 1) sixteenths of its largest size: the page index's leftmost
          ;; four bits against PTL
          (when (> (ash px (- 4 bits)) ptl)
            (return-from s370-walk (logior (ash +walk-pt-length+ 32) pte-a)))
          (unless (s370-in-storage-p cpu (s370-absolute cpu pte-a))
            (return-from s370-walk (logior (ash +walk-addressing+ 32) pte-a)))
          (let ((pte (wrap 16 (s370-real-read cpu pte-a 16))))
            (declare (type (unsigned-byte 16) pte))
            (if p4k
                ;; PFRA bits 0-11, I bit 12, bits 13-14 zero, bit 15 not checked
                (cond ((= (bit-at pte 3) 1) (logior (ash +walk-page-invalid+ 32) pte-a))
                      ((/= (bit-field pte 1 2) 0) (ash +walk-spec+ 32))
                      (t (logior (ash (logand pte #xFFF0) 8) (logand va24 #xFFF))))
                ;; PFRA bits 0-12, I bit 13, bit 14 zero
                (cond ((= (bit-at pte 2) 1) (logior (ash +walk-page-invalid+ 32) pte-a))
                      ((/= (bit-at pte 1) 0) (ash +walk-spec+ 32))
                      (t (logior (ash (ash pte -3) 11) (logand va24 #x7FF)))))))))))

(defun s370-translate (cpu va)
  "virtual VA -> its real address, or +NO-ADDR+ with the exception set (16, 17, 18 or 5) and TEA"
  (declare (type s390 cpu) (type (unsigned-byte 32) va))
  (let* ((w (s370-walk cpu va)) (code (ash w -32)))
    (declare (type (unsigned-byte 64) w code))
    (if (= code +walk-ok+)
        (the (unsigned-byte 32) (logand w #xFFFFFFFF))
        (progn
          (setf (s390-tea cpu) (logand va #xFFFFFF)
                (s390-exc cpu) (cond ((= code +walk-seg-invalid+) +exc-segment+)
                                     ((= code +walk-page-invalid+) +exc-page+)
                                     ;; a length exceeded is the exception of the table whose length it is
                                     ((= code +walk-length+) +exc-segment+)
                                     ((= code +walk-pt-length+) +exc-page+)
                                     ((= code +walk-addressing+) +exc-addressing+)
                                     (t +exc-xlate-spec+)))
          +no-addr+))))

;;; ---- an access by the CPU ------------------------------------------------------------------

(defun s370-real-of (cpu va)
  "the real address of VA as the CPU now translates it, or #xFFFFFFFF; no exception is set (a machine's
   messages)"
  (declare (type s390 cpu) (type (unsigned-byte 32) va))
  (the (unsigned-byte 32)
       (if (s370-dat-p cpu)
           (let ((w (s370-walk cpu va)))
             (declare (type (unsigned-byte 64) w))
             (if (= (ash w -32) +walk-ok+) (logand w #xFFFFFFFF) #xFFFFFFFF))
           va)))

(defun s370-access (cpu a acc)
  "the absolute address of the CPU's access ACC (+acc-fetch+, +acc-store+, +acc-ifetch+) at logical
   address A, its block's R (and C) bits set; or +NO-ADDR+ with the exception set. One 2K block: an
   access that crosses one is the caller's to split"
  (declare (type s390 cpu) (type (unsigned-byte 64) a) (type (unsigned-byte 8) acc))
  (let* ((la (logand a #xFFFFFF))
         (ra (if (s370-dat-p cpu) (s370-translate cpu la) la)))
    (declare (type (unsigned-byte 32) la ra))
    (when (= ra +no-addr+) (return-from s370-access +no-addr+))
    (let ((aa (s370-absolute cpu ra)))
      (declare (type (unsigned-byte 32) aa))
      (unless (s370-in-storage-p cpu aa)
        (setf (s390-exc cpu) +exc-addressing+)
        (return-from s370-access +no-addr+))
      (let* ((bi (logand (ash aa -11) 8191))
             (k (aref (s390-keys cpu) bi))
             (pk (s370-psw-key cpu))
             (store (= acc +acc-store+)))
        (declare (type (unsigned-byte 8) k) (type (unsigned-byte 4) pk))
        ;; low-address protection (CR0 bit 3) and key-controlled protection ([S370POP] 3-7, 3-10)
        (when (or (and store (< la 512) (= (cr32-bit 0 3) 1))
                  (and (/= pk 0) (/= pk (ash k -4)) (or store (/= (logand k +key-f+) 0))))
          (setf (s390-exc cpu) +exc-protection+)
          (return-from s370-access +no-addr+))
        (setf (aref (s390-keys cpu) bi) (logior k +key-r+ (if store +key-c+ 0)))
        aa))))

(defun s370-vread (cpu a n acc)
  "the N-bit (8, 16, 32, 64) big-endian value at logical address A for the CPU, or 0 with the
   exception set; an access that crosses a 2K block is done a byte at a time"
  (declare (type s390 cpu) (type (unsigned-byte 64) a) (type (unsigned-byte 8) n acc))
  (let ((nb (ash n -3)))
    (declare (type (unsigned-byte 8) nb))
    (if (> (+ (logand a #x7FF) nb) #x800)
        (let ((v 0))
          (declare (type (unsigned-byte 64) v))
          (dotimes (i nb)
            (let ((aa (s370-access cpu (wrap 64 (+ a i)) acc)))
              (declare (type (unsigned-byte 32) aa))
              (when (= aa +no-addr+) (return-from s370-vread 0))
              (setq v (wrap 64 (logior (ash v 8) (mem-read 8 aa))))))
          v)
        (let ((aa (s370-access cpu a acc)))
          (declare (type (unsigned-byte 32) aa))
          (the (unsigned-byte 64)
               (cond ((= aa +no-addr+) 0)
                     ((= n 8) (mem-read 8 aa))
                     ((= n 16) (mem-read 16 aa :be))
                     ((= n 32) (mem-read 32 aa :be))
                     (t (mem-read 64 aa :be))))))))

(defun s370-vwrite (cpu a n v)
  "store the N-bit value V big-endian at logical address A for the CPU; nothing stored, the exception
   set, when an access exception is found (a crossing access checks both blocks first)"
  (declare (type s390 cpu) (type (unsigned-byte 64) a v) (type (unsigned-byte 8) n))
  (let ((nb (ash n -3)))
    (declare (type (unsigned-byte 8) nb))
    (if (> (+ (logand a #x7FF) nb) #x800)
        (let ((last (wrap 64 (+ a (- nb 1)))))
          (declare (type (unsigned-byte 64) last))
          (when (or (= (s370-access cpu a +acc-store+) +no-addr+)
                    (= (s370-access cpu last +acc-store+) +no-addr+))
            (return-from s370-vwrite nil))
          (dotimes (i nb)
            (mem-write 8 (s370-access cpu (wrap 64 (+ a i)) +acc-store+)
                       (bit-field v (* 8 (- nb 1 i)) 8))))
        (let ((aa (s370-access cpu a +acc-store+)))
          (declare (type (unsigned-byte 32) aa))
          (cond ((= aa +no-addr+) nil)
                ((= n 8) (mem-write 8 aa v))
                ((= n 16) (mem-write 16 aa v :be))
                ((= n 32) (mem-write 32 aa v :be))
                (t (mem-write 64 aa v :be))))))
  nil)

(defun s370-probe (cpu a len acc)
  "check that the LEN bytes (1 to 4096) at logical address A may be accessed (ACC), before an
   instruction changes storage: 0, or 1 with the exception set. The architecture recognises the
   access exceptions of an operand of up to 4K before any of it is stored ([S370POP] 6-28,
   \"Recognition of Access Exceptions\"); every 2K block of the operand is tried"
  (declare (type s390 cpu) (type (unsigned-byte 64) a) (type (unsigned-byte 32) len) (type (unsigned-byte 8) acc))
  (if (or (= len 0) (and (not (s370-dat-p cpu)) (= (s370-psw-key cpu) 0) (= (s390-msize cpu) 0)))
      0
      (let ((p (logand a #xFFFFFF)) (end (wrap 64 (+ (logand a #xFFFFFF) len -1))))
        (declare (type (unsigned-byte 64) p end))
        (loop
          (when (= (s370-access cpu (logand p #xFFFFFF) acc) +no-addr+) (return-from s370-probe 1))
          (when (= (ash p -11) (ash end -11)) (return))
          (setq p (wrap 64 (logand (+ p #x800) (lognot #x7FF))))
          (when (> p end) (setq p end)))
        0)))

;;; An instruction that an access exception ends must have changed nothing: a segment- or page-translation
;;; exception nullifies it, and it runs again from its start ([S370POP] 5-9 to 5-12). One whose operands each lie in
;;; one 2K block finds every exception at its first bytes, before it changes anything. The forms below are for the
;;; others, before the first change. Without a machine's bus (the ISA's tests) every access is allowed, and they are
;;; nothing.

(defmacro crosses-block-p (a len)
  "true when the LEN bytes at logical address A are not in one 2K block"
  `(> (+ (logand ,a #x7FF) ,len) #x800))

(defmacro probe-operand (a len acc)
  "leave the instruction with the exception when an operand of LEN bytes (0 to 4096) at A that crosses a 2K block may
   not be accessed whole"
  (if *s390-bus-on*
      (let ((av (gensym "A")) (n (gensym "N")))
        `(let ((,av ,a) (,n ,len))
           (when (and (crosses-block-p ,av ,n) (/= (s370-probe cpu ,av ,n ,acc) 0)) (return-from s390-sem 0))))
      nil))

(defmacro probe-store (a len) "PROBE-OPERAND of an operand that is stored" `(probe-operand ,a ,len +acc-store+))
(defmacro probe-fetch (a len) "PROBE-OPERAND of an operand that is fetched" `(probe-operand ,a ,len +acc-fetch+))

(defmacro try-fetch (a)
  "in a trial execution ([S370POP] 5-12): leave the instruction with the exception when byte A may not be fetched"
  (if *s390-bus-on*
      `(when (= (s370-access cpu ,a +acc-fetch+) +no-addr+) (return-from s390-sem 0))
      nil))

(defmacro try-unit (started (a1 acc1 more1) (a2 acc2 more2) &body save)
  "in an interruptible instruction (MVCL, CLCL), before each byte of the operands at A1 and A2: at the first (STARTED
   0) and at a new 2K block of either, leave the instruction when one that has bytes left (MORE1, MORE2) may not be
   accessed (ACC1, ACC2), with SAVE's registers at the byte reached, where it then goes on ([S370POP] 5-10, 7-25)"
  (if *s390-bus-on*
      `(when (or (= (logand ,a1 #x7FF) 0) (= (logand ,a2 #x7FF) 0) (= ,started 0))
         (setq ,started 1)
         (when (or (and ,more2 (= (s370-access cpu ,a2 ,acc2) +no-addr+))
                   (and ,more1 (= (s370-access cpu ,a1 ,acc1) +no-addr+)))
           ,@save
           (return-from s390-sem 0)))
      `(setq ,started 1)))
