;;;; wait.lisp - how work reaches an SPU and how one knows that it is done, in core's shared vocabulary (DEFAPICALL).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/hostisa.md. An SPU runs what lies in its own local store: code and data are moved there by DMA, a word starts the
;;;; work, a word says that it is done. The resources: MAIN (main memory), LS (the local store), MAILBOX, SIGNAL and LINE,
;;;; the three ways a word can take from the PPU to the SPU. LINE is a line of main memory that the SPU reads (GETLLAR)
;;;; until its first word is another one; the PPU reads the answer from a line that the SPU writes.
;;;;
;;;; :after is in nanoseconds, measured on a PS3 of system software 4.92 on 2026-12-22 (tests/lv2/sputrip.c, one SPU, the
;;;; PPU doing nothing else): for the three ways the mean from the PPU's word to its sight of the answer, of 2,000 (the
;;;; least: 1340, 1365 and 350); for a DMA half of 4 KiB in and 4 KiB back with both waits, of 500.

(in-package :isa.spu)

;; the PPU's side
(defapicall :spu "sys_spu_thread_write_spu_mb" :kind :issue :operands ((job :u32)) :writes (mailbox) :gives answer :after 1460)
(defapicall :spu "sys_spu_thread_write_snr" :kind :issue :operands ((job :u32)) :writes (signal) :gives answer :after 1469)
(defapicall :spu "store to the line" :kind :issue :operands ((job :u32)) :writes (line) :gives answer :after 607)
(defapicall :spu "load of the answer" :kind :poll :takes answer)
;; the group's program comes by a DMA of LV2's own loader on the SPU: its source must be memory that an SPU may read
(defapicall :spu "sys_spu_thread_group_start" :kind :issue :reads (main) :writes (ls) :gives ended)
(defapicall :spu "sys_spu_thread_group_join" :kind :wait :takes ended :on :kernel)

;; the SPU's side (mfc.lisp, chan.lisp)
(defapicall :spu "GET" :kind :issue :operands ((n :bytes)) :reads (main) :writes (ls) :gives moved :after 314)
(defapicall :spu "PUT" :kind :issue :operands ((n :bytes)) :reads (ls) :writes (main) :gives moved :after 314)
(defapicall :spu "MFC_RdTagStat" :kind :wait :takes moved :on :fence)
(defapicall :spu "SPU_RdInMbox" :kind :wait :reads (mailbox) :on :queue)
(defapicall :spu "SPU_RdSigNotify1" :kind :wait :reads (signal) :on :queue)
(defapicall :spu "GETLLAR" :kind :poll :reads (line))
