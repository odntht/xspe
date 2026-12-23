;; conflicting DEFOS-CALL prototypes for one C extern name must be refused
(in-package :core)
(defos-call os-conflict-a "conflict_fn" ((a s32)) s32)
(defos-call os-conflict-b "conflict_fn" ((a s32) (b s32)) s32)
(define-entry conflict_entry "conflict_entry" ()
  (+ (os-conflict-a 1) (os-conflict-b 1 2)))
