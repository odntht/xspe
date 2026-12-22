;; nisa: a small ISA written in the normalized vocabulary (docs/norm.md), for
;; the core's tests (core_norm, lower_norm): every form of each topic used
;; once, evaluated and lowered

(in-package :core)

(defstruct (nrm (:conc-name nrm-))
  (gpr (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (wide (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (4)))
  (vi (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))
  (acc 0 :type (unsigned-byte 32))
  (flags 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 8))
  (badaddr 0 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 16))
  (npc 1 :type (unsigned-byte 16))
  (nnpc 2 :type (unsigned-byte 16))
  (taken 0 :type (unsigned-byte 1))
  (xr (make-array 2 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (2))))

(defisa nrm :width 16 :endian :big :state nrm)

;;; topic 9: the ISA's model: features and properties, resolved at transpile time
(defmodel nrm-a :family nrm :isa nrm :doc "the test ISA's model" :features (:fast :mul) :xw 32)

;;; topic 1: register files
(defregs nrm
  (gpr :count 8 :width 32 :zero 0 :role :gpr)     ; r0 hard-wired to 0
  (wide :count 4 :width 64)
  (vi :count 4 :width 16 :zero-reads 0)           ; vi0 reads 0 whatever it holds
  (acc :width 32)
  ;; a width the model gives: 32 bits held in 64-bit slots
  (xr :count 2 :width (model-value :xw) :storage 64)
  ;; topic 2: a flags register, fields at their positions; CRF two 4-bit
  ;; fields from the most significant, as PowerPC's CR
  (flags :width 32 :role :flags :codes (c z n v crf)
         :fields ((c 0) (z 1) (n 2) (v 3) (crf 28 4 :count 2 :stride -4))))

(definsn nrm li "0001 rd:3 imm:9" (set-reg gpr rd imm))
(definsn nrm lui "0011 rd:3 imm:9" (set-reg gpr rd (wrap 32 (ash imm 23))))
(definsn nrm add "0010 rd:3 ra:3 rb:3 000" (set-reg gpr rd (wrap 32 (+ (reg gpr ra) (reg gpr rb)))))
(definsn nrm addz "0010 rd:3 ra:3 rb:3 001" (set-reg gpr rd (wrap 32 (+ (reg0 gpr ra) (reg gpr rb)))))
(definsn nrm sxw "0010 rd:3 ra:3 ... 010" (set-reg-ext wide (wrap 2 rd) 32 (reg gpr ra) :sign))
(definsn nrm zxw "0010 rd:3 ra:3 ... 011" (set-reg-ext wide (wrap 2 rd) 32 (reg gpr ra) :zero))
(definsn nrm kpw "0010 rd:3 ra:3 ... 100" (set-reg-ext wide (wrap 2 rd) 16 (reg gpr ra) :keep))
(definsn nrm mvi "0010 rd:3 ra:3 ... 101" (set-reg vi (wrap 2 rd) (wrap 16 (reg gpr ra))))
(definsn nrm rvi "0010 rd:3 ra:3 ... 110" (set-reg gpr rd (reg vi (wrap 2 ra))))
(definsn nrm mac "0010 rd:3 ra:3 ... 111" (set-reg acc (reg gpr ra)) (set-reg gpr rd (reg acc)))

;;; topic 3: exceptions, by meaning, mapped once
(defexceptions nrm
  :place (nrm-exc cpu)
  :record ((:address (nrm-badaddr cpu) 32))
  :kinds ((:illegal 1) (:overflow 2) (:trap 3)
          (:address-error (:load 4) (:store 5))))

;; an overflow trap: nothing written when it raises
(definsn nrm addo "0101 rd:3 ra:3 rb:3 000"
  (if (= (add-overflow 32 (reg gpr ra) (reg gpr rb)) 1)
      (raise :overflow)
      (set-reg gpr rd (wrap 32 (+ (reg gpr ra) (reg gpr rb))))))
(definsn nrm teq "0101 ... ra:3 rb:3 001"
  (when (= (reg gpr ra) (reg gpr rb)) (raise :trap)))
;; an address error recording the address
(definsn nrm chka "0101 ... ra:3 ... 010"
  (when (/= (wrap 2 (reg gpr ra)) 0) (raise :address-error :address (reg gpr ra) :access :store)))

;;; topic 4: control flow, with a branch delay slot; an instruction is one
;;; address unit, a relative target counts from the delay slot (as MIPS's)
(defcontrol nrm :pc (nrm-pc cpu) :npc (nrm-npc cpu) :nnpc (nrm-nnpc cpu) :taken (nrm-taken cpu)
  :delay 1 :addr-width 16 :insn-bytes 1 :rel-base :next)

(definsn nrm addi "1010 rd:3 imm:9" (set-reg gpr rd (wrap 32 (+ (reg gpr rd) (sext 9 imm)))))
(definsn nrm bnz "0110 ra:3 off:9"
  (when (/= (reg gpr ra) 0) (branch-to (pc-rel (sext 9 off)))))
;; branch-likely: the delay slot runs only when taken
(definsn nrm bnzl "0111 ra:3 off:9"
  (if (/= (reg gpr ra) 0) (branch-to (pc-rel (sext 9 off))) (nullify)))
(definsn nrm jal "1000 rd:3 target:9"
  (set-reg gpr rd (wrap 32 (link-address)))
  (branch-to target))
(definsn nrm sync "1001 000000000000" (end-block))

;; the loop of the test program at BASE: r2 <- 3 + 2 + 1 with r3 counting
;; the delay slots run: 3 (bnz's), 0 (bnzl not taken), 1 (jal's) * 10
(defun nrm-flow (base)
  (list (nrm-enc 'li :rd 3 :imm 0)
        (nrm-enc 'li :rd 1 :imm 3)
        (nrm-enc 'li :rd 2 :imm 0)
        (nrm-enc 'add :rd 2 :ra 2 :rb 1)            ; base+3
        (nrm-enc 'addi :rd 1 :imm (ldb (byte 9 0) -1))
        (nrm-enc 'bnz :ra 1 :off (ldb (byte 9 0) -3)) ; to base+3 (from the slot, base+6)
        (nrm-enc 'addi :rd 3 :imm 1)                ; slot: runs 3 times
        (nrm-enc 'bnzl :ra 0 :off 5)                ; not taken: the slot is skipped
        (nrm-enc 'addi :rd 3 :imm 100)
        (nrm-enc 'jal :rd 6 :target (+ base 12))    ; r6 <- base+11
        (nrm-enc 'addi :rd 3 :imm 10)               ; slot: runs
        (nrm-enc 'addi :rd 3 :imm 50)               ; jumped over
        (nrm-enc 'sync)
        ;; topic 6
        (nrm-enc 'undv)                             ; V undefined: the reference writes 0
        (nrm-enc 'mch :rd 7)
        ;; topic 8
        (nrm-enc 'lui :rd 2 :imm #x123)             ; #x91800000
        (nrm-enc 'addi :rd 2 :imm #x34)             ; #x91800034
        (nrm-enc 'lui :rd 1 :imm 1)                 ; #x00800000
        (nrm-enc 'addi :rd 1 :imm #x100)            ; - 256: #x007FFF00, address #xFF00 (16 bits)
        (nrm-enc 'stw :ra 1 :rb 2)
        (nrm-enc 'ldw :rd 3 :ra 1)                  ; #x91800034
        (nrm-enc 'ldbe :rd 4 :ra 1)                 ; #x34008091
        (nrm-enc 'ldb :rd 5 :ra 1)                  ; #x34: the low byte first
        (nrm-enc 'addi :rd 1 :imm 2)
        (nrm-enc 'ldw :rd 6 :ra 1)                  ; misaligned: an address error
        ;; topic 9
        (nrm-enc 'fast :rd 4)                       ; r4 <- 32
        (nrm-enc 'which :rd 5)                      ; r5 <- 2 + 20 + 100
        (nrm-enc 'sxx :rd 1 :ra 2)                  ; xr1 <- #x91800034 (32 bits: no extension)
        (ldb (byte 16 0) (logior #xD000 (ash 6 9) 1))))  ; slow's word: illegal in this model

;;; topic 6: an undefined flag, and a value the model chooses
(definsn nrm undv "1011 000000000000" (set-reg-field flags v (undefined 1)))
(definsn nrm mch "1011 rd:3 000000001" (set-reg gpr rd (model-choice 7 "this test's model gives 7")))

;;; topic 8: memory, little-endian, 16-bit addresses
(defmem nrm :order :le :addr-width 16)

(definsn nrm ldw "1100 rd:3 ra:3 ... 000"
  (let ((a (reg gpr ra)))
    (if (/= (wrap 2 a) 0)
        (raise :address-error :address a :access :load)
        (set-reg gpr rd (mem 32 a)))))
(definsn nrm stw "1100 ... ra:3 rb:3 001" (set-mem 32 (reg gpr ra) (reg gpr rb)))
(definsn nrm ldbe "1100 rd:3 ra:3 ... 010" (set-reg gpr rd (mem-read 32 (ea (reg gpr ra)) :be)))
(definsn nrm ldb "1100 rd:3 ra:3 ... 011" (set-reg gpr rd (mem 8 (reg gpr ra))))

;;; topic 9: instructions and values by the model
(definsn nrm fast "1101 rd:3 000000000" (:feature :fast)
  (set-reg gpr rd (model-value :xw)))
(definsn nrm slow "1101 rd:3 000000001" (:feature :slow)   ; the model lacks :slow: no instruction
  (set-reg gpr rd 1))
(definsn nrm which "1101 rd:3 000000010"
  (set-reg gpr rd (+ (feature-case (:slow 1) (:mul 2) (t 3))
                     (model-case (:other 10) (:nrm-a 20) (t 30))
                     (if (model-has :fast) 100 0))))
;; a 32-bit result sign-extended into the model's width (32 here: a plain write)
(definsn nrm sxx "1101 rd:3 ra:3 ... 011" (set-reg-ext xr (wrap 1 rd) 32 (reg gpr ra) :sign))

;;; topic 2: flags as registers
(definsn nrm adds "0100 rd:3 ra:3 rb:3 000"
  (let* ((a (reg gpr ra)) (b (reg gpr rb)) (r (wrap 32 (+ a b))))
    (set-reg gpr rd r)
    (set-reg-fields flags c (carry-out 32 a b) z (b2i (= r 0)) n (bit-at r 31) v (add-overflow 32 a b))))
;; a partial write: Z only, C N V kept
(definsn nrm incz "0100 rd:3 ... ... 001"
  (let ((r (wrap 32 (+ (reg gpr rd) 1))))
    (set-reg gpr rd r)
    (set-reg-field flags z (b2i (= r 0)))))
;; a field of an array, by a register's value
(definsn nrm scr "0100 ... ra:3 rb:3 010" (set-reg-field flags (crf (wrap 1 (reg gpr rb))) (wrap 4 (reg gpr ra))))
(definsn nrm rfz "0100 rd:3 ... ... 011" (set-reg gpr rd (reg-field flags z)))
(definsn nrm rcr "0100 rd:3 ra:3 ... 100" (set-reg gpr rd (reg-field flags crf (wrap 1 (reg gpr ra)))))
(definsn nrm rfl "0100 rd:3 ... ... 101" (set-reg gpr rd (reg flags)))

(defun nrm-illegal (cpu insn)
  (declare (type nrm cpu) (type (unsigned-byte 16) insn) (ignore insn))
  (with-isa (nrm) (raise :illegal)))
(define-executor nrm-execute nrm :illegal nrm-illegal)

(defun nrm-enc (name &rest fields) (apply #'isa-encode 'nrm name fields))

;; a test program: (word ...) run in order
(defparameter *nrm-prog0*
  (list (nrm-enc 'li :rd 1 :imm 300)
        (nrm-enc 'li :rd 2 :imm #x1FF)
        (nrm-enc 'add :rd 3 :ra 1 :rb 2)
        (nrm-enc 'li :rd 0 :imm 7)                  ; dropped: r0 stays 0
        (nrm-enc 'add :rd 4 :ra 0 :rb 1)            ; 0 + 300
        (nrm-enc 'addz :rd 5 :ra 0 :rb 2)           ; (r0|0) + 511
        (nrm-enc 'li :rd 6 :imm 0)
        (nrm-enc 'add :rd 6 :ra 6 :rb 2)
        (nrm-enc 'add :rd 6 :ra 6 :rb 6)
        (nrm-enc 'lui :rd 7 :imm #x1FF)             ; #xFF800000
        (nrm-enc 'sxw :rd 1 :ra 7)                  ; wide1 = #xFFFFFFFFFF800000
        (nrm-enc 'zxw :rd 2 :ra 7)                  ; wide2 = #x00000000FF800000
        (nrm-enc 'sxw :rd 3 :ra 7)
        (nrm-enc 'kpw :rd 3 :ra 1)                  ; wide3 = #xFFFFFFFFFF80012C
        (nrm-enc 'mvi :rd 0 :ra 1)                  ; vi0 <- 300, but reads 0
        (nrm-enc 'mvi :rd 1 :ra 1)
        (nrm-enc 'rvi :rd 1 :ra 0)                  ; r1 <- vi0 = 0
        (nrm-enc 'rvi :rd 2 :ra 1)                  ; r2 <- vi1 = 300
        (nrm-enc 'mac :rd 4 :ra 3)                  ; acc <- r3, r4 <- acc
        ;; topic 2
        (nrm-enc 'adds :rd 1 :ra 7 :rb 7)           ; #xFF000000: C 1 N 1 V 0 Z 0
        (nrm-enc 'rfl :rd 2)                        ; r2 <- flags = 5
        (nrm-enc 'li :rd 3 :imm #x1FF)
        (nrm-enc 'incz :rd 3)                       ; Z 0, C N V kept
        (nrm-enc 'li :rd 3 :imm 0)
        (nrm-enc 'adds :rd 3 :ra 3 :rb 0)           ; 0 + 0: Z 1, C N V 0
        (nrm-enc 'rfz :rd 5)                        ; r5 <- 1
        (nrm-enc 'li :rd 6 :imm 1)
        (nrm-enc 'li :rd 1 :imm #xA)
        (nrm-enc 'scr :ra 1 :rb 6)                  ; CRF[1] (bits 24-27) <- A
        (nrm-enc 'li :rd 1 :imm #x13)
        (nrm-enc 'scr :ra 1 :rb 0)                  ; CRF[0] (bits 28-31) <- 3
        (nrm-enc 'rcr :rd 6 :ra 6)                  ; r6 <- CRF[1] = A
        (nrm-enc 'rfl :rd 7)                        ; r7 <- flags = #x3A000002
        ;; topic 3
        (nrm-enc 'lui :rd 1 :imm #x100)             ; #x80000000
        (nrm-enc 'addo :rd 2 :ra 1 :rb 1)           ; overflow: r2 kept
        (nrm-enc 'addo :rd 3 :ra 5 :rb 5)           ; 1 + 1 = 2
        (nrm-enc 'teq :ra 3 :rb 4)                  ; no trap
        (nrm-enc 'teq :ra 0 :rb 0)                  ; trap
        (nrm-enc 'chka :ra 3)                       ; 2: misaligned, BadAddr <- 2
        #xFFFF))                                    ; illegal

(defparameter *nrm-prog* (append *nrm-prog0* (nrm-flow (length *nrm-prog0*))))
