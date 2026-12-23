;; The build model of a Switch 2 build with the least address space its regions fit in (cmake/guestspace.cmake, 38
;; bits), for ounce_getinfo_space: tests/os/horizon/space37.lisp has the Switch's
(in-package :core)
(defmodel build :family build :role :build :machine :ounce :mode :hle :features () :guest-space-bits 38)
