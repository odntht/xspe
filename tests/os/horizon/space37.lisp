;; The build model of a Switch build for a host that cannot give the console's 512 GiB (cmake/guestspace.cmake, the
;; least space, 37 bits), for the tests of a smaller space: loaded right after core, as hlebuild.lisp is
(in-package :core)
(defmodel build :family build :role :build :machine :nx :mode :hle :features () :guest-space-bits 37)
