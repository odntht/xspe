;;;; i9f_scene.lisp - the size of rsxscene.lisp's picture for i9f_lanes.lisp: five tiles of the rasterizer by four.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (setf (get :rsx-scene :width) 160 (get :rsx-scene :height) 120))
