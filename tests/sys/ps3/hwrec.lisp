;;;; hwrec.lisp - the PS3's lle PPU in blocks (src/rec/ppc.lisp, HW-CPU-BLOCK) against its interpreter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case runs one program twice from the same state through THREAD-RUN, the recompiler off and then on, and
;;;; prints what the interpreter left; the blocks must leave the same, to the instruction (a difference prints
;;;; both). That is what --deterministic promises. The run loop, the lookup, the links' cells, the invalidation and the
;;;; translator are the machine's own. The blocks' machine code is not run: HOST-CODE-RUN-CHAIN-WIDE is this file's,
;;;; which does what that code does with the words it was made of (BLOCK-WORDS), an instruction with a plan or an inline
;;;; access (NATIVE-P) with no hook and no way out of the run, the others through their entries (REC-STEP/name), and at
;;;; a block's end goes on through its two cells as the exit's code does. The machine code itself is ps3_hwmem's.

(in-package :sys.ps3.hw)

(defun out (what &rest vs)
  (format t "~A:" what)
  (dolist (v vs) (if (listp v) (dolist (x v) (format t " ~X" x)) (format t " ~X" v)))
  (terpri))

(defun native-p (name)
  "is an instruction of NAME taken as native code here? Those of the programs below that have a plan on x86-64, and
   the MSR's, which have none yet and could: a block must end after them all the same"
  (member name '("ADDI" "ORI" "B" "BC" "BCCTR" "MTCTR" "MTMSRD" "MTMSR" "MFMSR") :test #'string=))

(defvar *blocks-run* 0)
(defvar *longest* 0 "the instructions of the longest block run")
(defvar *links-followed* 0)
(defvar *runs* 0)
(defvar *on-link* nil "called with the state at each link followed: the other host thread, in the middle of a run")

(defvar *words* (make-hash-table :test 'equal) "(the drops of every block so far . a block's entry) -> its words")

(defun block-words (slot cpu)
  "the words the block in SLOT was made of: memory's at its first run, which its translation comes right before"
  (let ((key (cons rec::*rec-gen* (aref rec::*rec-entry* slot))) (pa (logand (aref rec::*rec-hw-pa* slot) #xFFFFFFFF)))
    (declare (ignorable cpu))
    (or (gethash key *words*)
        (setf (gethash key *words*)
              (loop for i below (aref rec::*rec-len* slot) collect (phys-read (+ pa (* 4 i)) 4))))))

(defun native-run (cpu w)
  "the instruction W at CPU's pc run as native code runs it, whatever memory holds there by now"
  (let* ((pa (hw-code-block-p cpu (ppu-pc cpu))) (now (host-wmem-read32 pa)))
    (host-wmem-write32 pa (bswap 32 w))
    (isa.ppc::ppu-step cpu)
    (when (= (host-wmem-read32 pa) (bswap 32 w)) (host-wmem-write32 pa now))))

(defun block-run (slot cpu base)
  "the block in SLOT, BASE instructions of its run before it -> its instructions, and t when it ended at its exit"
  (setq *blocks-run* (+ *blocks-run* 1) *longest* (max *longest* (aref rec::*rec-len* slot)))
  (let ((n 0))
    (dolist (w (block-words slot cpu) (values n t))
      (let* ((insn (find (isa.ppc:ppu-decode w) (isa-insn-list 'isa.ppc::ppu) :key #'insn-index))
             (name (and insn (symbol-name (insn-name insn))))
             (leave (cond ((null insn) (rec::rec-step cpu w (+ base n)))
                          ((native-p name) (native-run cpu w) nil)
                          (t (funcall (symbol-function (find-symbol (concatenate 'string "REC-STEP/" name) :rec))
                                      cpu w (+ base n))))))
        (setq n (+ n 1))
        (when leave (return (values n nil)))))))

(defun chain-run (entry cpu left)
  "HOST-CODE-RUN-CHAIN-WIDE: the block at ENTRY and those its exits' cells name, within LEFT instructions"
  (let* ((pc (if (logbitp 63 (ppu-msr cpu)) (ppu-pc cpu) (wrap 32 (ppu-pc cpu)))) (total 0)
         (slot (rec::rec-slot (rec::rec-hw-key pc (hw-code-block-p cpu pc)))))
    (unless (= (aref rec::*rec-entry* slot) entry) (error "no block at ~X has the entry ~D" pc entry))
    (setq rec::*ref-chain-last* rec::+code-full+ rec::*ref-chain-native* 0 *runs* (+ *runs* 1))
    (loop
      (multiple-value-bind (n normal) (block-run slot cpu total)
        (setq total (+ total n))
        (unless normal (return total))
        (let ((cell (aref rec::*rec-cell* slot)) (key (logxor (ppu-pc cpu) (ppu-link-ctx cpu))) (to nil))
          (when (= cell rec::+code-full+) (return total))
          ;; the two ways: the cell whose pc is the key's goes on where its length fits what is left; else the run
          ;; loop is told which cell to fill
          (dotimes (w 2)
            (let ((c (+ cell w)))
              (when (and (null to) (/= (aref rec::*ref-link-entry* c) 0) (= (aref rec::*ref-link-pc* c) key))
                (setq to (if (<= (+ total (aref rec::*ref-link-len* c)) left) c :no-room)))))
          (when (or (null to) (eq to :no-room))
            (setq rec::*ref-chain-last*
                  (cond ((eq to :no-room) rec::+code-full+)
                        ((= (aref rec::*ref-link-entry* cell) 0) cell)
                        (t (+ cell 1))))
            (return total))
          (when *on-link* (funcall *on-link* cpu))
          (setq *links-followed* (+ *links-followed* 1)
                slot (- (aref rec::*rec-cell-to* to) 1)))))))
(setf (symbol-function 'rec::host-code-run-chain-wide) #'chain-run)

;;; ---- a program run both ways

(defconstant +at+ #x4000)
(defconstant +hv+ #x9000000000000000)           ; SF HV, real mode, EE clear
(defconstant +b-self+ #x48000000)

(defun place (words &optional (at +at+))
  (loop for w in words for a from at by 4 do (phys-write a 4 w)))

(defun set-dec (c v)
  "the decrementer loaded with V at tick 0, as mtspr does it"
  (setf (aref (ppu-spr c) isa.ppc::+spr-dec+) v (ppu-dec-tb c) 0 (ppu-dec-due c) (isa.ppc::ppc64-dec-deadline v 0)))
(defun set-hdec (c v)
  (setf (aref (ppu-spr c) isa.ppc::+spr-hdec+) v (ppu-hdec-tb c) 0
        (ppu-hdec-due c) (isa.ppc::ppc64-dec-deadline v 0)))

(defun left (c)
  "what a run leaves, for the comparison"
  (list :pc (ppu-pc c) :msr (ppu-msr c) :srr0 (aref (ppu-spr c) 26) :srr1 (aref (ppu-spr c) 27)
        :hsrr0 (aref (ppu-spr c) isa.ppc::+spr-hsrr0+) :dar (aref (ppu-spr c) 19)
        :r3 (aref (ppu-gpr c) 3) :r4 (aref (ppu-gpr c) 4) :r5 (aref (ppu-gpr c) 5)
        :insns *insns* :interrupts *intrs* :faults *faults* :named *unassigned-last-pc*))

(defun run-one (rec words n setup)
  (let ((c (aref *threads* 0)))
    (hw-flush-counts)
    (cpu-reset)
    (setq rec::*rec-enabled* rec *ticks* 0 *slice-i* 0 *insns* 0)
    (place (list +b-self+) #x380)
    (place (list +b-self+) #x700)
    (place (list +b-self+) #x900)
    (place (list +b-self+) #x980)
    (place words)
    (dotimes (r 32) (setf (aref (ppu-gpr c) r) 0))
    (setf (ppu-pc c) +at+ (ppu-msr c) +hv+)
    (set-dec c #x7FFFFFFF)
    (set-hdec c #x7FFFFFFF)
    (funcall setup c)
    (thread-run 0 n)
    (hw-flush-counts)
    (left c)))

(defun both (what words n setup &rest shown)
  "WORDS at 4000h for N ticks after SETUP, both ways; prints of what the interpreter left the values SHOWN"
  (let ((i (run-one 0 words n setup)) (ran *blocks-run*) (b (run-one 1 words n setup)))
    (when (= ran *blocks-run*) (out "no block ran" what))
    (if (equal i b)
        (progn (format t "~A:" what)
               (dolist (k shown) (format t " ~(~A~) ~X" k (getf i k)))
               (terpri))
        (progn (format t "~A: DIFFER~%  interpreter ~X~%  blocks      ~X~%" what i b)))))

(defun gpr (c r v) (setf (aref (ppu-gpr c) r) v))
(defun nops (n) (loop repeat n collect #x38630001))             ; addi r3,r3,1

;;; ---- the interrupts at the interpreter's instruction

(defun timer-cases ()
  ;; 30 additions and a branch back, the decrementer negative from tick 40 * (V + 1) on
  (let ((words (append (nops 30) (list #x4BFFFF88))))
    (dolist (v '(0 1 2 3 9))
      (both (format nil "the decrementer at ~D, EE set" v) words 600
            (lambda (c) (setf (ppu-msr c) (logior +hv+ #x8000)) (set-dec c v)) :srr0 :r3))
    (both "the decrementer at 2, EE clear" words 600
          (lambda (c) (set-dec c 2)) :pc :r3 :interrupts)
    (dolist (hdice '(1 0))
      (both (format nil "the hypervisor's at 3, HDICE ~D, problem state, EE clear" hdice) words 600
            (lambda (c) (set-hdec c 3)
              (setf (ppu-msr c) (logior +hv+ #x4000) (aref (ppu-spr c) isa.ppc::+spr-lpcr+) hdice))
            :pc :hsrr0 :r3 :interrupts)))
  ;; an interrupt that waits, EE set and cleared again by mtmsrd with L = 1 in one straight run
  (both "a waiting decrementer, mtmsrd sets EE and clears it 3 on"
        (append (nops 4) (list #x7C810164) (nops 2) (list #x7CA10164) (nops 4) (list +b-self+)) 60
        (lambda (c) (gpr c 4 #x8002) (set-dec c #xFFFFFFFF)) :srr0 :r3 :interrupts)
  ;; the same bit by mtmsr
  (both "the same by mtmsr"
        (append (nops 4) (list #x7C810124) (nops 2) (list #x7CA10124) (nops 4) (list +b-self+)) 60
        (lambda (c) (gpr c 4 #x8002) (set-dec c #xFFFFFFFF)) :srr0 :r3 :interrupts)
  ;; 45 loads and then mftb: 46 ticks on is 1 of the time base
  (both "mftb 46 instructions into a run"
        (append (list #x7C8C42E6) (loop repeat 45 collect #x80C70000) (list #x7CAC42E6 +b-self+)) 100
        (lambda (c) (gpr c 7 #x5000)) :r4 :r5))

;;; ---- faults, pages, the count

(defun edge-cases ()
  ;; ld r8,0(r9) with DR set and no SLB entry: a data segment interrupt at 380h
  (both "a load that faults 5 into a run"
        (append (nops 5) (list #xE9090000) (nops 5) (list +b-self+)) 8
        (lambda (c) (gpr c 9 #x123456789000) (setf (ppu-msr c) (logior +hv+ #x10))) :srr0 :dar :r3 :insns)
  (both "a word that is no instruction 5 into a run" (append (nops 5) (list 0) (nops 5)) 20 (lambda (c) c)
        :srr0 :r3 :insns :faults)
  ;; lwz r6,0(r7) where no unit answers
  (both "a device's read 4 into a run: the pc its message names"
        (append (nops 4) (list #x80C70000) (nops 4) (list +b-self+)) 20 (lambda (c) (gpr c 7 #x2F000000000)) :named)
  (setq *hw-mmio-written* 0)
  (phys-read #x2F000000000 4)
  (out "a device was reached, a read, and the block is left after it" *hw-mmio-written*)
  (setq *longest* 0)
  (both "a run over a page's end" (list #x48000FF4) 100
        (lambda (c) (declare (ignore c)) (place (append (nops 12) (list +b-self+)) #x4FF4)) :pc :r3)
  (out "its longest block, of the 13 instructions from 4FF4h" *longest*)
  ;; the sample every 2^24 instructions, which a block may pass
  (let ((*fmt-verbose* 3))
    (setq *insns* 0)
    (run-one 1 (append (nops 30) (list #x4BFFFF88)) 40 (lambda (c) (declare (ignore c)) (setq *insns* #xFFFFF5)))))

;;; ---- runs of several blocks, linked

(defun b-to (from to) (logior #x48000000 (logand (- to from) #x3FFFFFC)))

(defun chain-cases ()
  (setq *links-followed* 0)
  ;; three blocks in a ring, 5 + 8 + 4 instructions, the decrementer due in each of them as V moves
  (let ((ring (append (nops 4) (list (b-to #x4010 #x4040)) (nops 11) (nops 7) (list (b-to #x405C #x4080))
                      (nops 8) (nops 3) (list (b-to #x408C #x4000)))))
    (dolist (v '(5 6 7 8))
      (both (format nil "a ring of three blocks, the decrementer at ~D" v) ring 900
            (lambda (c) (setf (ppu-msr c) (logior +hv+ #x8000)) (set-dec c v)) :srr0 :r3 :insns)))
  ;; the ring's middle block reads the time base
  (both "mftb in the second block of a run"
        (append (nops 4) (list (b-to #x4010 #x4040)) (nops 11) (nops 6) (list #x7CAC42E6 (b-to #x405C #x4000))) 1000
        (lambda (c) (declare (ignore c))) :r5 :r3)
  ;; MSR[EE] set for three instructions of each turn, by an instruction taken as native
  (both "a ring that opens EE for 3 instructions, the decrementer at 9"
        (append (nops 4) (list #x7C810164) (nops 2) (list #x7CA10164) (nops 4) (list (b-to #x4030 #x4000))) 900
        (lambda (c) (gpr c 4 #x8002) (set-dec c 9)) :srr0 :r3 :interrupts)
  ;; the key an exit compares holds the address space in its bits 40 to 59: a cell that loses them links nothing, and
  ;; only the speed shows it
  (let ((filled (count-if-not #'zerop rec::*ref-link-entry* :end rec::*rec-cells*)))
    (out "links filled, and followed" (if (> filled 5) "yes" filled)
         (if (> *links-followed* 100) "yes" *links-followed*))))

;;; ---- translated code: what a link may take for the same address

(defun map-ea (slot ea vsid pa)
  "EA's segment in SLB entry SLOT with VSID, and its page at PA in the hash table at 40000h"
  (let ((c (aref *threads* 0)))
    (isa.ppc::slb64-write c (logior (ash vsid 12) #x400) (logior (logand ea #xFFFFFFFFF0000000) (ash 1 27) slot))
    (let* ((page (logand (ash ea -12) #xFFFF)) (g (+ #x40000 (* 128 (logand (logxor vsid page) #x7FF)))))
      (loop for p from g by 16
            when (= (logand (phys-read p 8) 1) 0)
              do (phys-write p 8 (logior (ash (logior (ash vsid 5) (ash (logand ea #xFFFFFFF) -23)) 7) 1))
                 (phys-write (+ p 8) 8 (logior pa #x192))
                 (return)))))

(defun virtual-run (rec again)
  "supervisor code at C000000000001000h (SLB entry 0) that branches to D000000000002000h (entry 1) and back, 20 turns
   and more, then entry 1's segment given another VSID, whose page holds other code; AGAIN what is done between"
  (let ((c (aref *threads* 0)) (k #xC000000000001000) (m #xD000000000002000))
    (cpu-reset)
    (setq rec::*rec-enabled* rec *ticks* 0 *slice-i* 0 *insns* 0)
    (loop for a from #x40000 below #x80000 by 8 do (phys-write a 8 0))
    (setf (aref (ppu-spr c) isa.ppc::+spr-sdr1+) #x40000)
    (isa.ppc::ppc64-tlb-flush c)
    (map-ea 0 k #x111 #x10000)
    (map-ea 1 m #x222 #x20000)
    ;; mtctr r10; bctr, and from there mtctr r11; bctr
    (place (list #x38630001 #x7D4903A6 #x4E800420) #x10000)
    (place (list #x38840001 #x7D6903A6 #x4E800420) #x20000)
    (place (list #x38A50001 #x7D6903A6 #x4E800420) #x30000)
    (dotimes (r 32) (setf (aref (ppu-gpr c) r) 0))
    (gpr c 10 m) (gpr c 11 k)
    (setf (ppu-pc c) k (ppu-msr c) (logior (ash 1 63) #x30))
    (set-dec c #x7FFFFFFF) (set-hdec c #x7FFFFFFF)
    (thread-run 0 120)
    (funcall again c)
    (map-ea 1 m #x333 #x30000)
    (thread-run 0 60)
    (hw-flush-counts)
    (left c)))

(defun virtual-cases ()
  (dolist (x (list (list "a segment given another VSID by slbmte: r3, r4, r5" (lambda (c) c))
                   (list "slbie first" (lambda (c) (isa.ppc::slb64-invalidate c #xD000000000000000)))
                   (list "slbia first" (lambda (c) (isa.ppc::slb64-invalidate-all c)))))
    (let ((i (virtual-run 0 (second x))) (b (virtual-run 1 (second x))))
      (if (equal i b)
          (out (first x) (getf i :r3) (getf i :r4) (getf i :r5))
          (format t "~A: DIFFER~%  interpreter ~S~%  blocks      ~S~%" (first x) i b)))))

;;; ---- code that is written over

(defun code-cases ()
  ;; r5 (addi r3,r3,100) stored over the instruction 2 after the store, in the block that runs
  (both "a store over its own block" (list #x90A70000 #x38630001 #x38630001 +b-self+) 20
        (lambda (c) (gpr c 5 #x38630100) (gpr c 7 (+ +at+ 8))) :r3)
  (let ((c (aref *threads* 0)) (t1 (aref *threads* 1)))
    (flet ((again () (setf (ppu-pc c) +at+ (ppu-msr c) +hv+ (aref (ppu-gpr c) 3) 0)
             (thread-run 0 10) (aref (ppu-gpr c) 3)))
      (run-one 1 (list #x38630001 +b-self+) 10 (lambda (c) c))
      (out "a block run again: r3" (again))
      (let ((w *hw-code-writes*))
        (phys-write (+ +at+ #x200) 4 1)
        (out "a store elsewhere in its page: r3, lines dropped" (again) (- *hw-code-writes* w)))
      (phys-write +at+ 4 #x38630002)
      (out "written over by a store: r3" (again))
      (place (list #x90A70000 +b-self+) #x6000)
      (setf (ppu-pc t1) #x6000 (ppu-msr t1) +hv+ (aref (ppu-gpr t1) 5) #x38630003 (aref (ppu-gpr t1) 7) +at+)
      (thread-run 1 4)
      (out "by the other thread: r3" (again))
      (lv1-ohci-reset)
      (dev.usb.core:usb-hc-wr32 *lv1-ohci* (+ #x80000000 +at+) (bswap 32 #x38630004))
      (out "by the USB controller's DMA, 32 bits: r3" (again))
      (dev.usb.core:usb-hc-wr8 *lv1-ohci* (+ #x80000000 +at+ 3) 5)
      (out "8 bits: r3" (again)))))

(defun page-list-cases ()
  "a block dropped alone (its page's count moved since it was made) and made again in the slot it had: its page's list
   still names the page's other blocks, which a store into the page drops"
  (let ((c (aref *threads* 0)) (at '(#x6000 #x6040 #x6080)))
    (run-one 1 (list +b-self+) 2 (lambda (c) c))
    (rec::rec-reset)
    (dolist (a at) (place (list #x38630001 +b-self+) a))
    (flet ((look (a more)
             (let ((pa (hw-code-block-p c a)))
               (rec::rec-hw-lookup a (rec::rec-hw-key a pa) (ash pa -12)
                                   (logior pa (ash (+ (aref *hw-page-gen* (ash pa -12)) more) 32)))))
           (held (a)
             (let ((k (rec::rec-hw-key a a))) (= (aref rec::*rec-tag* (rec::rec-slot k)) (+ k 1)))))
      (let ((slots (mapcar (lambda (a) (look a 0)) at)))
        (out "a block of three in a page made again: in the slot it had, the three in the table"
             (if (= (look (second at) 1) (second slots)) 1 0) (count-if #'held at)))
      (phys-write (first at) 4 #x38630002)
      (rec::rec-hw-check-dirty)
      (out "the page written: of its blocks in the table (expect 0)" (count-if #'held at)))))

;;; ---- both threads at once, a host thread each

(defun smp-code-cases ()
  (setq *smp-on* 1)
  (let ((c (aref *threads* 0)) (t1 (aref *threads* 1)))
    (flet ((again () (setf (ppu-pc c) +at+ (ppu-msr c) +hv+ (aref (ppu-gpr c) 3) 0)
             (thread-run 0 10) (aref (ppu-gpr c) 3)))
      ;; a store that looked for a block's mark before the other thread set it, and wrote after that one read the word
      (run-one 1 (list #x38630001 +b-self+) 10 (lambda (c) c))
      (host-wmem-write32 +at+ (bswap 32 #x38630007))
      (let ((before (again)))
        (place (list #x7C003FAC +b-self+) #x6000)               ; icbi 0,r7
        (setf (ppu-pc t1) #x6000 (ppu-msr t1) +hv+ (aref (ppu-gpr t1) 7) +at+)
        (thread-run 1 2)
        (out "a store that passed a block being made: r3 before the other thread's icbi (either), after it (expect 7)"
             before (again)))))
  (setq *smp-on* 0))

(defun flush-cases ()
  "a flush by the other thread: this one's run ends at its next link, nothing looked up before is entered after it, and
   the thread that flushed waits for no more than that"
  (setq *smp-on* 1)
  (let ((ring (append (nops 4) (list (b-to #x4010 #x4040)) (nops 11) (nops 7) (list (b-to #x405C #x4000))))
        (run 0) (after 0))
    (setq *links-followed* 0
          *on-link* (lambda (c)
                      (declare (ignore c))
                      (cond ((and (= run 0) (> *links-followed* 20)) (setq run *runs*) (hw-kick 0))
                            ((= run *runs*) (setq after (+ after 1))))))
    (both "a ring whose run the other thread ends" ring 900 (lambda (c) (declare (ignore c))) :pc :r3 :insns)
    (setq *on-link* nil)
    (out "links that run followed after it" after))
  ;; the page of the code moves, with tlbie, after its block was looked up and before it is entered
  (let ((c (aref *threads* 0)) (k #xC000000000001000) (look (symbol-function 'rec::rec-hw-lookup)) (armed nil))
    (virtual-run 1 (lambda (c) c))
    (place (list #x38C60001 +b-self+) #x10000)
    (place (list #x38E70001 +b-self+) #x30000)
    (setf (symbol-function 'rec::rec-hw-lookup)
          (lambda (&rest a)
            (let ((slot (apply look a)))
              (when armed
                (setq armed nil)
                (loop for p from #x40000 below #x80000 by 16
                      do (when (= (logand (phys-read (+ p 8) 8) #xFFFFF000) #x10000)
                           (phys-write (+ p 8) 8 #x30192)))
                (ppu-tlb-invalidated (aref *threads* 1)))
              slot)))
    (setf (ppu-pc c) k)
    (thread-run 0 4)
    (setf (ppu-pc c) k armed t (aref (ppu-gpr c) 6) 0 (aref (ppu-gpr c) 7) 0)
    (thread-run 0 4)
    (setf (symbol-function 'rec::rec-hw-lookup) look)
    (out "a page moved between a block's lookup and its run: additions of the old page, of the new (expect 0 1)"
         (aref (ppu-gpr c) 6) (aref (ppu-gpr c) 7)))
  ;; the wait: thread 1 is inside, and comes out at the third look
  (let ((pause (symbol-function 'hw-pause)) (looks 0) (w (aref *hw-flush-waits* 0)))
    (setf (symbol-function 'hw-pause)
          (lambda (n) (declare (ignore n)) (setq looks (+ looks 1)) (when (= looks 3) (hw-run-move 1))))
    (hw-run-move 1)
    (setf (ppu-link-ctx (aref *threads* 1)) 0)
    (hw-flush-wait 0)
    (out "a flush while the other thread is inside: looks, its links end (1), counted" looks
         (if (= (ppu-link-ctx (aref *threads* 1)) +link-ctx-none+) 1 0) (- (aref *hw-flush-waits* 0) w))
    (hw-flush-wait 0)
    (out "and while it is outside: looks more, counted more" (- looks 3) (- (aref *hw-flush-waits* 0) w 1))
    (setf (symbol-function 'hw-pause) pause))
  ;; who has to wait: tlbie, and not slbie, which is the thread's own
  (dolist (x '((#x7C001A64 "tlbie") (#x7C001B64 "slbie")))
    (let ((n (+ (aref *hw-flushes* 0) (aref *hw-flushes* 1))))
      (run-one 0 (list (first x) +b-self+) 4 (lambda (c) (declare (ignore c))))
      (out (format nil "~A: flushes of both threads" (second x))
           (- (+ (aref *hw-flushes* 0) (aref *hw-flushes* 1)) n))))
  (setq *smp-on* 0))

(mem-reset)
(timer-cases)
(edge-cases)
(chain-cases)
(virtual-cases)
(code-cases)
(page-list-cases)
(smp-code-cases)
(flush-cases)
