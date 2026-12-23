;;;; state.lisp - what a save state of the GameCube and the Wii holds, and what a run puts right after it loaded one.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A state has every global of the machine and the whole of guest memory, the stage's part of it as well: there the disc's
;;;; reader keeps its buffers and, for a compressed image, the image's tables. So a buffer's address and what it holds belong
;;;; to the state together. The image itself is the run's: its handle, its size, how it is compressed, and the tables of a
;;;; .wbfs, which are globals. After a load the reader's caches are dropped and a compressed image's tables read again, from
;;;; the image that this run has. It may be compressed another way than the one the state was made with, or not at all.
;;;;
;;;; The state itself is described in main.lisp (DEFINE-STATE), with its version: a change of what it holds raises that.
;;;;
;;;; Where the stage ends is the library's and not in a state: it is kept beside, and what is asked of the stage after a load
;;;; lies past both runs' parts.

(in-package :sys.gc)

(define-run-variables *di-fh* *di-size* *wii-common-key* *wii-key-read*
                      *wbfs-active* *wbfs-sec-shift* *wbfs-n-blocks* *wbfs-file-size* *wbfs-wlba*
                      *rvz-stride*)

(declaim (type u32 *stage-end*))
(defparameter *stage-end* 0)            ; where the stage ended when the state was saved

(defun state-note ()
  "a state is about to be saved"
  (setq *stage-end* lib::*stage-top*)
  nil)

(defun state-loaded ()
  "a state was loaded: the disc's reader over this run's image"
  (setq lib::*stage-top* (max lib::*stage-top* *stage-end*) *di-sec-cache* #xFFFFFFFF *rvz-cache* #xFFFFFFFF)
  (when (= *di-buf* 0) (setq *di-buf* (stage-alloc +di-buf-size+)))
  (when (= *di-hdr-buf* 0) (setq *di-hdr-buf* (stage-alloc #x440)))
  (when (and (>= *di-fh* 0) (/= *rvz-stride* 0))
    (when (= (rvz-open (wrap 32 *di-fh*) (the u64 (max 0 (host-file-size (wrap 32 *di-fh*))))) 0)
      (say 0 "gc: the compressed disc image could not be read again after the state was loaded: no disc")
      (di-unmount)))
  nil)
