;;;; devregbox.lisp - the devices of the DEFDEVREG tests: one with each kind of field, one in a struct and one derived from it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(defvar *said* nil "what the actions did, the last first")

;;; a device whose registers are globals: one of each kind
(defdevice box :size #x40 :lanes t :rest #xDEAD)
(defdevreg box plain #x00 :reset 5)
(defdevreg box kept #x04 :keep #x00FF00FE)
(defdevreg box status #x08 :reset #x100
  :fields ((mode 0 2) (busy 8 1 :ro) (error 4 1 :w1c) (level 12 4 :is 9) (go 8 1 :act ((push (list :go v old) *said*)))
           (stop 15 1 :act ((push :stop *said*))))
  :write ((push :written *said*)))
(defdevreg box mask #x0C :fields ((lines 0 3 :clear-set 8) (flag 7 1 :clear-set 0)))
(defdevreg box length #x10 :keep 0 :read #x7F :write ((push (list :length v) *said*)))
(defdevreg box secret #x14 :access :wo)
(defdevreg box count #x18 :access :ro :write ((push (list :count v old) *said*)))
(defvar *ticks* 0)
(defdevreg box ticks #x1C :access :ro :read *ticks* :moves t)
(defdevreg box timing (#x20 :count 3 :stride 8) :keep #xF)
(defdevreg box pair (#x24 :count 2 :stride 8) :access :wo :keep 0 :write ((push (list :pair i v) *said*)))
(defdevreg box pairs #x38 :fields ((kept 0 4 :clear-set 0 :keep) (cleared 8 2 :clear-by 30) (open 4 1 :clear-set 16)))
(defdevreg box taken #x3C :access :ro :slot t :read (let ((was (devreg box taken))) (setf (devreg box taken) 1) was) :read-acts t
  :write ((push (list :taken v written) *said*)))
(define-device-access box)

;;; fields of a register of which there are several
(defdevice bank :size 8)
(defdevreg bank word (0 :count 2) :fields ((half 8 8)))
(define-device-access bank)

;;; registers in a struct, and a device derived from it
(defdevice port :size #x10 :state (port-regs p))
(defdevreg port control #x00 :fields ((on 0) (rate 4 4)))
(defdevreg port data #x04 :read (+ 1 (devreg port data)) :write ((setf (devreg port level) (+ old v))))
(defdevreg port level #x08 :access :ro)
(define-device-access port)

(defdevice wide-port :size #x20 :include port :state (wide-port-regs p))
(defdevreg wide-port control #x00 :replaces t :fields ((on 0) (rate 4 8)))
(defdevreg wide-port extra #x10 :reset #x77)
(define-device-access wide-port)
