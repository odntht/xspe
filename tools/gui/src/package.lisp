;;;; Cross-bar frontend, loaded after the kit libraries.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(defpackage :gui.xmb
  (:use :cl :core :lib)
  (:export #:make-xmb #:xmb-init #:xmb-event #:xmb-frame #:with-xmb-window
           #:config-get #:config-put #:config-save #:folder-at
           #:ui-category #:ui-panel #:ui-row #:ui-folders #:ui-status
           #:ui-pad #:ui-launch-pending #:ui-launch-game #:ui-launch-machine
           #:ui-launch-argv-len #:ui-launch-exec #:ui-launch-code
           #:make-touch-pad #:tp-mode #:tp-visible #:tp-buttons #:tp-prev
           #:tp-pressed #:tp-active #:touch-set-mode #:touch-hit
           #:touch-button-bit #:touch-button-key #:touch-update #:touch-pad-bits
           #:touch-draw-rgba #:touch-draw-rgba-sized
           #:xmb-select-game #:xmb-set-launch-out #:xmb-write-launch
           #:xmb-dispatch-launch #:xmb-pointer))
