;;;; elfout.lisp - an ELF64 relocatable object for x86-64 or AArch64, written into guest memory: code, data, symbols,
;;;; relocations.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The ahead-of-time output's object file (Liz's C1 (b) on #214: our own
;;;; writer, no assembler): what the cbcx86 pair's code becomes so that the
;;;; system's linker puts it beside the resolutes. One object has .text,
;;;; .data and .bss, a symbol table and the relocations of .text and .data
;;;; ([ELF64] the System V ABI's gABI, and its AMD64 supplement [X86PSABI] or
;;;; the Arm ELF for the Arm 64-bit Architecture [AAELF64] for the relocation
;;;; types).
;;;;
;;;;   (elf-reset text data strtab text-room data-room strtab-room machine)
;;;;                                        an empty object, its .text, .data and
;;;;                                        string table built in guest memory at
;;;;                                        those addresses, each with its room,
;;;;                                        for MACHINE (+em-x86-64+, +em-aarch64+)
;;;;   (elf-text-byte b) (elf-data-byte b)  append a byte -> its offset
;;;;   (elf-bss n align)                    N zeroed bytes at ALIGN -> their offset
;;;;   (elf-symbol name len section value size kind global)
;;;;                                        the LEN bytes at guest address NAME its
;;;;                                        name -> its index: SECTION +elf-text+,
;;;;                                        +elf-data+, +elf-bss+ or +elf-undef+
;;;;                                        (a name another object defines: the
;;;;                                        host's); KIND +elf-func+ or +elf-object+
;;;;   (elf-reloc section offset symbol type addend)
;;;;                                        at OFFSET of SECTION (+elf-text+ or
;;;;                                        +elf-data+): +r-x86-64-64+ the symbol's
;;;;                                        address + ADDEND in 8 bytes,
;;;;                                        +r-x86-64-plt32+ a call's 4 bytes,
;;;;                                        +r-x86-64-pc32+ a relative address's;
;;;;                                        AArch64's +r-aarch64-abs64+, a BL's
;;;;                                        +r-aarch64-call26+, an ADRP's page
;;;;                                        +r-aarch64-adr-prel-pg-hi21+ and the
;;;;                                        ADD after it +r-aarch64-add-abs-lo12-nc+
;;;;   (elf-write ea room)                  the object at guest address EA, in ROOM
;;;;                                        bytes -> its size
;;;;
;;;; Every count has its room: the caller's for the bytes, a fixed one for the
;;;; symbols and relocations (+elf-max-...+). Past it nothing more is stored, but
;;;; the count goes on, so that elf-write says once, for each room that was too
;;;; small and for the object's own, what was needed and the room, writes nothing
;;;; and answers 0.

(defpackage :elfout
  (:use :cl :core)
  (:export #:elf-reset #:elf-text-byte #:elf-data-byte #:elf-bss #:elf-symbol #:elf-reloc #:elf-write #:elf-exec-write
           #:coff-write #:pe-exec-write #:macho-write #:elf-arch-fact
           #:+elf-text+ #:+elf-data+ #:+elf-bss+ #:+elf-undef+ #:+elf-func+ #:+elf-object+
           #:+r-x86-64-64+ #:+r-x86-64-pc32+ #:+r-x86-64-plt32+ #:+r-aarch64-abs64+ #:+r-aarch64-call26+
           #:+r-aarch64-jump26+ #:+r-aarch64-adr-prel-pg-hi21+ #:+r-aarch64-add-abs-lo12-nc+
           #:+r-riscv-64+ #:+r-riscv-call-plt+ #:+r-riscv-pcrel-hi20+ #:+r-riscv-pcrel-lo12-i+
           #:+r-ppc64-addr64+ #:+r-ppc64-rel24+ #:+r-ppc64-rel16-lo+ #:+r-ppc64-rel16-ha+
           #:+em-x86-64+ #:+em-aarch64+ #:+em-riscv+ #:+em-ppc64+
           #:*elf-ntext* #:*elf-ndata*
           #:dwarf-active-p #:dwarf-reset #:dwarf-parse-trailer #:dwarf-record-block
           #:dwarf-record-func #:dwarf-append-exe #:dwarf-append-so))

(in-package :elfout)

(defconstant +elf-text+ 1)
(defconstant +elf-data+ 2)
(defconstant +elf-bss+ 3)
(defconstant +elf-undef+ 0)
(defconstant +elf-func+ 2)
(defconstant +elf-object+ 1)
(defconstant +r-x86-64-64+ 1)
(defconstant +r-x86-64-pc32+ 2)
(defconstant +r-x86-64-plt32+ 4)
(defconstant +r-aarch64-abs64+ 257)
(defconstant +r-aarch64-adr-prel-pg-hi21+ 275)
(defconstant +r-aarch64-add-abs-lo12-nc+ 277)
(defconstant +r-aarch64-jump26+ 282)
(defconstant +r-aarch64-call26+ 283)
(defconstant +r-riscv-64+ 2)
(defconstant +r-riscv-call-plt+ 19)
(defconstant +r-riscv-pcrel-hi20+ 23)
(defconstant +r-riscv-pcrel-lo12-i+ 24)
(defconstant +r-ppc64-rel24+ 10)
(defconstant +r-ppc64-addr64+ 38)
(defconstant +r-ppc64-rel16-lo+ 250)
(defconstant +r-ppc64-rel16-ha+ 252)
(defconstant +em-ppc64+ 21)
(defconstant +em-x86-64+ 62)
(defconstant +em-aarch64+ 183)
(defconstant +em-riscv+ 243)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun elf-arch-fact (host key)
    "the ELF64 fact KEY of recompiler host HOST (derived from core:defabi-relocs via core:abi-of-host)"
    (core:abi-reloc-elf (core:abi-of-host host) key)))

(defconstant +elf-max-syms+ (ash 1 17))
(defconstant +elf-max-relocs+ (ash 1 20))

(defmacro declare-elf-tables ()
  `(declaim (type u64 *elf-text* *elf-data* *elf-strtab* *elf-text-room* *elf-data-room* *elf-strtab-room*
                  *elf-ntext* *elf-ndata* *elf-nstrtab*)
            (type u32 *elf-nbss* *elf-bss-align* *elf-nsyms* *elf-nrel*) (type u16 *elf-machine*)
            (type (simple-array u32 (,+elf-max-syms+)) *elf-sym-name* *elf-sym-file*)
            (type (simple-array u8 (,+elf-max-syms+)) *elf-sym-info* *elf-sym-sec*)
            (type (simple-array u64 (,+elf-max-syms+)) *elf-sym-value* *elf-sym-size*)
            (type (simple-array u32 (,+elf-max-relocs+)) *elf-rel-sym*)
            (type (simple-array u16 (,+elf-max-relocs+)) *elf-rel-type*)
            (type (simple-array u8 (,+elf-max-relocs+)) *elf-rel-sec*)
            (type (simple-array u64 (,+elf-max-relocs+)) *elf-rel-offset* *elf-rel-addend*)))
(declare-elf-tables)
(defparameter *elf-text* 0 "the guest address where .text is built")
(defparameter *elf-data* 0 "where .data is")
(defparameter *elf-strtab* 0 "where the string table is")
(defparameter *elf-text-room* 0 "the bytes .text may take from *elf-text*")
(defparameter *elf-data-room* 0)
(defparameter *elf-strtab-room* 0)
(defparameter *elf-ntext* 0)
(defparameter *elf-ndata* 0)
(defparameter *elf-nbss* 0)
(defparameter *elf-bss-align* 1)
(defparameter *elf-nstrtab* 1)
(defparameter *elf-nsyms* 1)
(defparameter *elf-nrel* 0)
(defparameter *elf-machine* +em-x86-64+ "the object's e_machine, and the executable's (elfexe.lisp)")
(declaim (type u8 *elf-failed*))
(defparameter *elf-failed* 0 "1 once something did not fit: elf-write says what and refuses the object")
(defparameter *elf-sym-name* (make-array +elf-max-syms+ :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *elf-sym-info* (make-array +elf-max-syms+ :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *elf-sym-sec* (make-array +elf-max-syms+ :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *elf-sym-value* (make-array +elf-max-syms+ :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *elf-sym-size* (make-array +elf-max-syms+ :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *elf-rel-offset* (make-array +elf-max-relocs+ :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *elf-rel-sym* (make-array +elf-max-relocs+ :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *elf-rel-type* (make-array +elf-max-relocs+ :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *elf-rel-sec* (make-array +elf-max-relocs+ :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *elf-rel-addend* (make-array +elf-max-relocs+ :element-type '(unsigned-byte 64) :initial-element 0))

(defun elf-full (what n room)
  "WHAT needed N, and its room is ROOM: said once, by elf-write, when N is past it"
  (declare (type string what) (type u64 n room))
  (when (> n room)
    (host-write-string "elfout: ")
    (host-write-string what)
    (host-write-string " needed ")
    (host-write-udec n)
    (host-write-string ", past their room of ")
    (host-write-udec room)
    (host-newline))
  nil)

(defun elf-reset (text data strtab text-room data-room strtab-room machine)
  (declare (type u64 text data strtab text-room data-room strtab-room) (type u16 machine))
  (setq *elf-machine* machine)
  (setq *elf-text* text *elf-data* data *elf-strtab* strtab
        *elf-text-room* text-room *elf-data-room* data-room *elf-strtab-room* strtab-room)
  (setq *elf-ntext* 0 *elf-ndata* 0 *elf-nbss* 0 *elf-bss-align* 1 *elf-nstrtab* 1 *elf-nsyms* 1 *elf-nrel* 0
        *elf-failed* 0)
  (mem-write 8 *elf-strtab* 0)
  nil)

(defun elf-text-byte (b)
  (declare (type u8 b))
  (if (< *elf-ntext* *elf-text-room*)
      (mem-write 8 (+ *elf-text* *elf-ntext*) b)
      (setq *elf-failed* 1))
  (setq *elf-ntext* (+ *elf-ntext* 1))
  (- *elf-ntext* 1))

(defun elf-data-byte (b)
  (declare (type u8 b))
  (if (< *elf-ndata* *elf-data-room*)
      (mem-write 8 (+ *elf-data* *elf-ndata*) b)
      (setq *elf-failed* 1))
  (setq *elf-ndata* (+ *elf-ndata* 1))
  (- *elf-ndata* 1))

(defun elf-bss (n align)
  (declare (type u32 n align))
  (let ((at (* align (ceiling *elf-nbss* align))))
    (setq *elf-nbss* (+ at n) *elf-bss-align* (max *elf-bss-align* align))
    at))

(defun elf-string (ea len)
  "the LEN bytes at guest address EA and a zero into the string table -> their offset"
  (declare (type u64 ea) (type u32 len))
  (let ((at *elf-nstrtab*))
    (if (> (+ at len 1) *elf-strtab-room*)
        (setq *elf-failed* 1)
        (progn (dotimes (i len) (mem-write 8 (+ *elf-strtab* at i) (mem-read 8 (+ ea i))))
               (mem-write 8 (+ *elf-strtab* at len) 0)))
    (setq *elf-nstrtab* (+ at len 1))
    at))

(defun elf-symbol (name len section value size kind global)
  (declare (type u64 name value size) (type u32 len) (type u8 section kind global))
  (let ((k *elf-nsyms*))
    (when (>= k +elf-max-syms+)
      (setq *elf-failed* 1 *elf-nsyms* (+ k 1))
      (return-from elf-symbol 0))
    (setf (aref *elf-sym-name* k) (elf-string name len)
          (aref *elf-sym-info* k) (logior (ash (if (= global 1) 1 0) 4) (if (= section +elf-undef+) 0 kind))
          (aref *elf-sym-sec* k) section
          (aref *elf-sym-value* k) value
          (aref *elf-sym-size* k) size)
    (setq *elf-nsyms* (+ k 1))
    k))

(defun elf-reloc (section offset symbol type addend)
  (declare (type u8 section) (type u16 type) (type u64 offset addend) (type u32 symbol))
  (let ((k *elf-nrel*))
    (when (>= k +elf-max-relocs+)
      (setq *elf-failed* 1 *elf-nrel* (+ k 1))
      (return-from elf-reloc nil))
    (setf (aref *elf-rel-sec* k) section (aref *elf-rel-offset* k) offset (aref *elf-rel-sym* k) symbol
          (aref *elf-rel-type* k) type (aref *elf-rel-addend* k) addend)
    (setq *elf-nrel* (+ k 1))
    nil))

;;; ---- the file --------------------------------------------------------------------------
;;; Sections: 0 null, 1 .text, 2 .data, 3 .bss, 4 .symtab, 5 .strtab, 6 .rela.text, 7 .rela.data,
;;; 8 .shstrtab, 9 .note.GNU-stack (empty: the stack is not executable, which a linker otherwise takes
;;; an object without it to ask). The symbol table holds the null symbol, then the locals, then the globals (gABI): the
;;; symbols are written in that order, an index map turning the caller's into the file's.

(defmacro elf-put (n ea v)
  (let ((g-ea (gensym "EA")) (g-v (gensym "V")))
    `(let ((,g-ea ,ea) (,g-v ,v))
       (declare (type u64 ,g-ea ,g-v))
       (dotimes (i ,n) (mem-write 8 (+ ,g-ea i) (ldb (byte 8 (* 8 i)) ,g-v))))))

;; the section names, each | a zero byte: .text at 1, .data 7, .bss 13, .symtab 18, .strtab 26, .rela.text 34,
;; .rela.data 45, .shstrtab 56, .note.GNU-stack 66
(defconstant +elf-shstrtab+ "|.text|.data|.bss|.symtab|.strtab|.rela.text|.rela.data|.shstrtab|.note.GNU-stack|")
(defconstant +elf-shstrtab-len+ (length +elf-shstrtab+))

;; the names' bytes at EA, written out when the writer is built (a string has no run-time form)
(defmacro elf-put-shstrtab (ea)
  `(progn ,@(loop for c across +elf-shstrtab+ for i from 0
                  collect `(mem-write 8 (+ ,ea ,i) ,(if (char= c #\|) 0 (char-code c))))))

(defparameter *elf-sym-file* (make-array +elf-max-syms+ :element-type '(unsigned-byte 32) :initial-element 0))

(defun elf-align (x a) (declare (type u64 x a)) (* a (ceiling x a)))

(defun elf-shdr (ea name type flags off size link info align entsize)
  (declare (type u64 ea name type flags off size link info align entsize))
  (elf-put 4 ea name) (elf-put 4 (+ ea 4) type) (elf-put 8 (+ ea 8) flags) (elf-put 8 (+ ea 16) 0)
  (elf-put 8 (+ ea 24) off) (elf-put 8 (+ ea 32) size) (elf-put 4 (+ ea 40) link) (elf-put 4 (+ ea 44) info)
  (elf-put 8 (+ ea 48) align) (elf-put 8 (+ ea 56) entsize)
  nil)

(defun elf-size ()
  "the object's bytes: the header, the sections' bytes, the symbols, the strings, the relocations, the names and
   the section headers, each at its alignment"
  (let* ((off-data (elf-align (+ 64 *elf-ntext*) 16)) (off-sym (elf-align (+ off-data *elf-ndata*) 8))
         (off-rt (elf-align (+ off-sym (* 24 *elf-nsyms*) *elf-nstrtab*) 8))
         (off-sh (+ off-rt (* 24 *elf-nrel*))))
    (declare (type u64 off-data off-sym off-rt off-sh))
    (+ (elf-align (+ off-sh +elf-shstrtab-len+) 8) (* 10 64))))

(defun elf-write (ea room)
  "the object at guest address EA, in ROOM bytes -> its size in bytes, 0 when something did not fit, said once
   then: each room too small, with what it needed"
  (declare (type u64 ea room))
  (let ((size (elf-size)))
    (declare (type u64 size))
    (when (or (= *elf-failed* 1) (> size room))
      (elf-full ".text's bytes" *elf-ntext* *elf-text-room*)
      (elf-full ".data's bytes" *elf-ndata* *elf-data-room*)
      (elf-full "the string table's bytes" *elf-nstrtab* *elf-strtab-room*)
      (elf-full "the symbols" *elf-nsyms* +elf-max-syms+)
      (elf-full "the relocations" *elf-nrel* +elf-max-relocs+)
      (elf-full "the object's bytes" size room)
      (return-from elf-write 0)))
  (let* ((ntext *elf-ntext*) (ndata *elf-ndata*) (nsyms *elf-nsyms*)
         (nloc 1) (off-text 64) (off-data (elf-align (+ off-text ntext) 16))
         (off-sym (elf-align (+ off-data ndata) 8)) (off-str (+ off-sym (* 24 nsyms)))
         (nreltext 0) (nreldata 0))
    (declare (type u64 nloc off-text off-data off-sym off-str nreltext nreldata))
    ;; the file's order: the null symbol, the locals, the globals
    (setf (aref *elf-sym-file* 0) 0)
    (loop for k from 1 below nsyms
          unless (logbitp 4 (aref *elf-sym-info* k))
            do (setf (aref *elf-sym-file* k) nloc) (setq nloc (+ nloc 1)))
    (let ((g nloc))
      (declare (type u64 g))
      (loop for k from 1 below nsyms
            when (logbitp 4 (aref *elf-sym-info* k))
              do (setf (aref *elf-sym-file* k) g) (setq g (+ g 1))))
    (dotimes (k *elf-nrel*)
      (if (= (aref *elf-rel-sec* k) +elf-text+) (setq nreltext (+ nreltext 1)) (setq nreldata (+ nreldata 1))))
    (let* ((off-rt (elf-align (+ off-str *elf-nstrtab*) 8)) (off-rd (+ off-rt (* 24 nreltext)))
           (off-sh (+ off-rd (* 24 nreldata))) (off-shdr (elf-align (+ off-sh +elf-shstrtab-len+) 8)))
      (declare (type u64 off-rt off-rd off-sh off-shdr))
      ;; the header
      (dotimes (i (+ off-shdr (* 10 64))) (mem-write 8 (+ ea i) 0))
      (elf-put 4 ea #x464C457F)
      (mem-write 8 (+ ea 4) 2) (mem-write 8 (+ ea 5) 1) (mem-write 8 (+ ea 6) 1)
      (elf-put 2 (+ ea 16) 1) (elf-put 2 (+ ea 18) *elf-machine*) (elf-put 4 (+ ea 20) 1)
      (elf-put 8 (+ ea 40) off-shdr) (elf-put 2 (+ ea 52) 64) (elf-put 2 (+ ea 58) 64) (elf-put 2 (+ ea 60) 10)
      (when (= *elf-machine* +em-riscv+) (elf-put 4 (+ ea 48) 4))        ; EF_RISCV_FLOAT_ABI_DOUBLE
      (elf-put 2 (+ ea 62) 8)
      ;; the sections' bytes
      (dotimes (i ntext) (mem-write 8 (+ ea off-text i) (mem-read 8 (+ *elf-text* i))))
      (dotimes (i ndata) (mem-write 8 (+ ea off-data i) (mem-read 8 (+ *elf-data* i))))
      (loop for k from 1 below nsyms
            do (let ((at (+ ea off-sym (* 24 (aref *elf-sym-file* k)))))
                 (declare (type u64 at))
                 (elf-put 4 at (aref *elf-sym-name* k))
                 (mem-write 8 (+ at 4) (aref *elf-sym-info* k))
                 (elf-put 2 (+ at 6) (aref *elf-sym-sec* k))
                 (elf-put 8 (+ at 8) (aref *elf-sym-value* k))
                 (elf-put 8 (+ at 16) (aref *elf-sym-size* k))))
      (dotimes (i *elf-nstrtab*) (mem-write 8 (+ ea off-str i) (mem-read 8 (+ *elf-strtab* i))))
      (let ((t-at off-rt) (d-at off-rd))
        (declare (type u64 t-at d-at))
        (dotimes (k *elf-nrel*)
          (let ((at (if (= (aref *elf-rel-sec* k) +elf-text+) t-at d-at)))
            (elf-put 8 (+ ea at) (aref *elf-rel-offset* k))
            (elf-put 8 (+ ea at 8) (logior (ash (aref *elf-sym-file* (aref *elf-rel-sym* k)) 32) (aref *elf-rel-type* k)))
            (elf-put 8 (+ ea at 16) (aref *elf-rel-addend* k))
            (if (= (aref *elf-rel-sec* k) +elf-text+) (setq t-at (+ t-at 24)) (setq d-at (+ d-at 24))))))
      (elf-put-shstrtab (+ ea off-sh))
      (let ((sh (+ ea off-shdr)))
        (declare (type u64 sh))
        (elf-shdr (+ sh 64) 1 1 6 off-text ntext 0 0 16 0)               ; .text, AX
        (elf-shdr (+ sh 128) 7 1 3 off-data ndata 0 0 8 0)               ; .data, WA
        (elf-shdr (+ sh 192) 13 8 3 off-data *elf-nbss* 0 0 *elf-bss-align* 0) ; .bss, WA, no bytes
        (elf-shdr (+ sh 256) 18 2 0 off-sym (* 24 nsyms) 5 nloc 8 24)    ; .symtab
        (elf-shdr (+ sh 320) 26 3 0 off-str *elf-nstrtab* 0 0 1 0)       ; .strtab
        (elf-shdr (+ sh 384) 34 4 #x40 off-rt (* 24 nreltext) 4 1 8 24)  ; .rela.text
        (elf-shdr (+ sh 448) 45 4 #x40 off-rd (* 24 nreldata) 4 2 8 24)  ; .rela.data
        (elf-shdr (+ sh 512) 56 3 0 off-sh +elf-shstrtab-len+ 0 0 1 0)  ; .shstrtab
        (elf-shdr (+ sh 576) 66 1 0 off-sh 0 0 0 1 0))                  ; .note.GNU-stack, no flags
      (+ off-shdr (* 10 64)))))

;; Optional DWARF hooks overridden by tools/cbcaot/dwarf.lisp when loaded.
(declaim (notinline dwarf-active-p dwarf-reset dwarf-parse-trailer dwarf-record-block
                    dwarf-record-func dwarf-append-exe dwarf-append-so))
(defun dwarf-active-p () 0)
(defun dwarf-reset () nil)
(defun dwarf-parse-trailer (at end) (declare (type u64 at end) (ignore at end)) nil)
(defun dwarf-record-block (w0 n text-at block-len ipos)
  (declare (type u32 w0 n text-at block-len) (type (simple-array u32 (64)) ipos)
           (ignore w0 n text-at block-len ipos))
  nil)
(defun dwarf-record-func (name-ea name-len w0 text-off)
  (declare (type u64 name-ea) (type u32 name-len w0 text-off)
           (ignore name-ea name-len w0 text-off))
  nil)
(defun dwarf-append-exe (ea size room text-vaddr ftext ntext)
  (declare (type u64 ea size room text-vaddr ftext) (type u32 ntext)
           (ignore ea room text-vaddr ftext ntext))
  size)
(defun dwarf-append-so (ea off-shstr off-shdr off-text text-size total-size room)
  (declare (type u64 ea off-shstr off-shdr off-text total-size room) (type u32 text-size)
           (ignore ea off-shstr off-shdr off-text text-size room))
  total-size)
