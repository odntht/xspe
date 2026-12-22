;;;; saves.lisp - the Game Boy Advance's save memory in its file (save.lisp), after onefile.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.gba)

(setq *fmt-verbose* 0 *opt-saves* 1 *save-kind* +save-sram+)
(put-literal (+ +rom-base+ #xAC) "TEST")   ; the game's code, the file's name
(lib::save-cases +save-base+ (save-size)
                 (lambda ()
                   (dotimes (i +save-max+) (mem-write 8 (+ +save-base+ i) #xFF :le))
                   (setq *board-stop* 0 *save-dirty* 0)
                   (saves-open)
                   (- *board-stop*))
                 (lambda (wrote) (when (= wrote 1) (setq *save-dirty* 1)) (saves-flush)))
