;;;; staterun.lisp - whether a run writes the user's save files is the run's and in no save state (save.lisp), after
;;;; savechip.lisp: a state made with --saves must not turn the writing on in a run without it, nor for a file that this
;;;; run leaves as it is. First the names that are kept out. Then the card's file: a run with a --save-size, or one with
;;;; no option and no file, whose chip is a guess, makes a state (its variables here are those of save.lisp that a state
;;;; holds), and runs with no --save-size load it, before or after the game's first command to the chip. The game
;;;; writes a byte, and the vertical blank writes the file or not: how many bytes it would have, 0 when it is not
;;;; written. A file of another size stays; with none, one of the state's size is made, but not from a guess.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.nds)

(format t "in no save state: ~{~A~^ ~}~%"
        (sort (mapcar #'symbol-name (remove-duplicates *ctil-state-except*)) #'string<))

(defvar *written* 0)
(setf (symbol-function 'save-file-flush)
      (lambda (k path len ea n) (declare (ignore k path len ea)) (setq *written* n) 0))
(defvar *in-state*
  (remove-if (lambda (s) (member s *ctil-state-except*))
             '(*save-dirty* *save-hold* *save-told* *save-sure* *save-wrote* *save-ask* *save-cmd* *save-status*
               *save-size* *save-pos* *save-addr* *save-chip* *save-block*)))
(defun t-first () (t-byte #x06 0))
(defun t-game-writes () (t-first) (t-start #x02 32 2) (t-byte #xA5 0))
(defun t-run (size file)
  "a run with --saves, --save-size=SIZE (0 none) and a file of FILE bytes"
  (setq *opt-save-size* size *written* 0)
  (save-reset)
  (setq *save-size* file))
(defun t-load (state) (dolist (s state) (setf (symbol-value (car s)) (cdr s))))

(board-power-on)
(setq *arm7-lle* 1 *card-size* #x1000)
(io-reset)
(setq *exmemcnt* #xE880)               ; the card's slot the ARM7's
(board-cpu-switch 1)
(setq *opt-saves* 1)
(dotimes (i 4) (mem-write 8 (+ +card-base+ 12 i) 65))      ; a game code that can be in a file's name
(defun t-state (size)
  "a state of a run with no file and --save-size=SIZE (0 none), its last write not in the file yet"
  (t-run size 0)
  (t-game-writes)
  (mapcar (lambda (s) (cons s (symbol-value s))) *in-state*))
(defun t-loads (state file)
  (dolist (first '(nil t))
    (format t "a file of ~D bytes, the state loaded ~A the game's first command:~%" file (if first "after" "before"))
    (t-run 0 file)
    (when first (t-first))
    (t-load state)
    (saves-flush)
    (format t "  the write the state had: ~D~%" *written*)
    (setq *written* 0)
    (t-game-writes)
    (saves-flush)
    (format t "  the game's next write: ~D~%" *written*)))
(format t "a state with --save-size=8192~%")
(let ((state (t-state 8192))) (dolist (file '(5000 8192 65536 0)) (t-loads state file)))
(format t "a state with --save-size=65536~%")
(t-loads (t-state 65536) 0)
(format t "a state whose chip is a guess~%")
(t-loads (t-state 0) 0)
