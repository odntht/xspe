;;;; lv2.lisp - LV2 syscalls: process, tty, timebase, memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PPU's sc runs (lv2-syscall cpu) (dispatch.lisp), which calls the
;;;; DEFLV2 of the number in r11. Threads, synchronization, events and
;;;; time have their own files (thread.lisp, sync.lisp, event.lisp,
;;;; timer.lisp); the scheduler (sched.lisp) polls *HLE-STOP*.

;;; ---- run-loop requests ---------------------------------------------------------

(in-package :sys.ps3.lv2)

(defconstant hle-stop-none 0)
(defconstant hle-stop-thread 1)    ; the current PPU thread exited
(defconstant hle-stop-process 2)   ; the process exited

(declaim (type (unsigned-byte 32) *hle-stop*))
(defparameter *hle-stop* 0)

(defun hle-process-exit (status)
  (declare (type (signed-byte 32) status))
  (setq *hle-stop* hle-stop-process)
  (host-process-exit status))

;;; ---- process -------------------------------------------------------------------

;; a game is the process 0x01000500 of a retail console, started by the
;; system process 0x01000300
(defconstant process-pid #x01000500)
(defconstant process-ppid #x01000300)

;; first word of the executable's SELF supplemental control flags (type 1), 0 for a plain ELF
(declaim (type (unsigned-byte 32) *process-ctrl-flags*))
(defparameter *process-ctrl-flags* 0)

(defun process-root-p ()
  "T when the executable's SELF control flags grant root permission (bits 30..31)"
  (logtest *process-ctrl-flags* #xC0000000))

(defun process-debug-p ()
  "T when the executable's SELF control flags grant debug permission (bits 29, 31)"
  (logtest *process-ctrl-flags* #xA0000000))

(defun process-debug-or-root-p ()
  "T when the executable's SELF control flags grant root or debug permission (bits 29..31)"
  (logtest *process-ctrl-flags* #xE0000000))

(deflv2 "_sys_process_exit" ; status arg2 arg3
  ;; no result
  (hle-process-exit status))

(deflv2-todo
  (3 "sys_process_exit3")
  (26 "_sys_process_exit2"))

;;; ---- the process's exception handler ------------------------------------------------
;;; Syscall 988 gives LV2 a handler for the exceptions of the process's PPU
;;; threads (a game's crash reporter). RPCS3's lv2/lv2.cpp has the number
;;; with part of its name (sys_dbg_..._ppu_exception_handler), does nothing
;;; for it and answers CELL_OK [RPCS3] (facts only); the word "register" of
;;; the name here and the arguments are *(unverified)*. An exception of a
;;; PPU thread ends the run, and the kit says which, so no handler is ever
;;; called: the call is answered and the handler not kept.

(deflv2 988 "sys_dbg_register_ppu_exception_handler" ()
  cell_ok)

;; Debug-console-only syscall called by liblv2dbg_for_cex.sprx: retail consoles
;; answer CELL_ENOSYS.
(deflv2 956 "sys_dbg_mat_set_condition" ()
  cell_enosys)

;;; ---- tty -----------------------------------------------------------------------

(deflv2 "sys_tty_write" ; ch buf len pwritelen
  (if (or (< ch 0) (> ch 15))
      cell_einval
      (let ((n (if (and (< len #x80000000) (> len 0)) (host-tty-write ch buf len) 0)))
        (when (/= pwritelen 0) (mem-write 32 pwritelen n))
        cell_ok)))

(deflv2-todo (402 "sys_tty_read"))

;;; ---- system manager (sys_sm) and console temperature -----------------------------
;;; sys_sm_* syscalls govern system-manager parameters, external power/thermal
;;; events, LEDs, buzzer, shop mode and shutdown/reboot ([RPCS3] lv2/sys_sm.cpp,
;;; facts only). sys_game_get_temperature (383) answers the temperature of the
;;; CPU (SEL 0) or the RSX (SEL 1) in whole degrees Celsius in the word's top
;;; byte (what PKGi PS3 reads: temp >> 24, and 70 or more is high). There is no
;;; console here: the answer is a made-up 50, said once.

(deflv2 377 "sys_sm_set_shop_mode" ((mode s32))
  cell_ok)

(deflv2 378 "sys_sm_get_ext_event2" ((a1 u32) (a2 u32) (a3 u32) (a4 u64))
  (cond ((and (/= a4 0) (/= a4 1)) cell_einval)
        ((or (= a1 0) (= a2 0) (= a3 0)) cell_efault)
        (t (mem-write 64 a1 0)
           (mem-write 64 a2 0)
           (mem-write 64 a3 0)
           cell_eagain)))

(deflv2 379 "sys_sm_shutdown" ((op u16) (param u32) (size u64))
  (cond ((not (process-root-p)) cell_enosys)
        ((or (= op #x100) (= op #x1100) (= op #x200) (= op #x1200))
         (hle-process-exit 0)
         cell_ok)
        ((or (= op #x8201) (= op #x8202) (= op #x8204)) cell_enotsup)
        (t cell_einval)))

(deflv2 380 "sys_sm_get_params" ((a u32) (b u32) (c u32) (d u32))
  (cond ((or (= a 0) (= b 0) (= c 0) (= d 0)) cell_efault)
        (t (mem-write 8 a 0)
           (mem-write 8 b 0)
           (mem-write 32 c #x200)
           (mem-write 64 d 7)
           cell_ok)))

(defconstant game-temperature-celsius 50)
(declaim (type (unsigned-byte 1) *temperature-said*))
(defparameter *temperature-said* 0)

(defun temperature-reset () (setq *temperature-said* 0))

(deflv2 383 "sys_game_get_temperature" ((sel u32) (temperature u32))
  (cond ((> sel 1)
         (host-write-string "lv2: sys_game_get_temperature: no sensor ") (host-write-udec sel)
         (host-write-string " (0 the CPU, 1 the RSX)") (host-newline)
         cell_einval)
        ((= temperature 0) cell_efault)
        (t (when (= *temperature-said* 0)
             (setq *temperature-said* 1)
             (host-write-string "lv2: sys_game_get_temperature answers a made-up ")
             (host-write-udec game-temperature-celsius)
             (host-write-string " C for the CPU and the RSX (no console to read)") (host-newline))
           (mem-write 32 temperature (ash game-temperature-celsius 24))
           cell_ok)))

(deflv2 386 "sys_sm_control_led" ((led u8) (action u8))
  cell_ok)

(deflv2 388 "sys_sm_ring_buzzer2" ((packet u64) (a1 u64) (a2 u64))
  cell_ok)

(deflv2 392 "sys_sm_ring_buzzer" ((packet u64) (a1 u64) (a2 u64))
  cell_ok)

(deflv2 393 "sys_sm_get_hw_config" ((res u32) (hw-config u32))
  (cond ((not (process-root-p)) cell_enosys)
        (t (when (/= res 0) (mem-write 8 res 0))
           (when (/= hw-config 0) (mem-write 64 hw-config 0))
           cell_ok)))

;;; ---- time ----------------------------------------------------------------------

(defconstant timebase-frequency 79800000)

(deflv2 "sys_time_get_timebase_frequency"
  ;; a u64
  timebase-frequency)

;;; ---- memory --------------------------------------------------------------------

(defconstant sys_memory_page_size_64k #x200)
(defconstant sys_memory_page_size_1m #x400)

(define-guest-struct sys-memory-info
  (total-user-memory u32)
  (available-user-memory u32))

;; the bytes of user memory the mmapper's memory objects and the memory
;; containers hold (mmapper.lisp)
(declaim (type (unsigned-byte 32) *mm-used*))
(defparameter *mm-used* 0)

;; the memory containers' sizes together, and the bytes of the user arena that
;; sys_memory_allocate_from_container gave out of them (mmapper.lisp): those
;; bytes are in the arena's used bytes and in the containers' sizes, so the
;; free user memory counts them once
(declaim (type (unsigned-byte 32) *mc-total* *mc-alloc*))
(defparameter *mc-total* 0)
(defparameter *mc-alloc* 0)

(defun user-memory-free ()
  "the bytes of user memory neither sys_memory_allocate nor the mmapper nor a container holds"
  (- (arena-size *user-arena*) (- (arena-used-bytes *user-arena*) *mc-alloc*) *mm-used*))

(defun user-arena-set-size (size)
  "set the user arena's capacity in bytes (64 KiB granules, up to 256 MiB) and reset it"
  (declare (type (unsigned-byte 32) size))
  (setf (arena-count *user-arena*) (min arena-max-granules (ash size -16)))
  (arena-reset *user-arena*))

;; each granule of user memory: 1 when the allocation holding it asked for 1 MiB pages (sys_memory_get_page_attribute)
(declaim (type (simple-array (unsigned-byte 8) (4096)) *user-page-1m*))
(defparameter *user-page-1m* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0))

;; each granule of user memory: the object slot + 1 of the container the allocation holding it came from
;; (sys_memory_allocate_from_container), 0 for sys_memory_allocate's; sys_memory_free gives its bytes back to it
(declaim (type (simple-array (unsigned-byte 16) (4096)) *user-page-cont*))
(defparameter *user-page-cont* (make-array 4096 :element-type '(unsigned-byte 16) :initial-element 0))

(defun user-memory-take (size align cont alloc-addr)
  "SIZE bytes of the user arena at ALIGN for sys_memory_allocate (CONT 0) or a container's (CONT its slot + 1),
   the address to ALLOC-ADDR: CELL_OK, or CELL_ENOMEM when the arena has no such block"
  (declare (type (unsigned-byte 64) size) (type (unsigned-byte 32) align cont alloc-addr))
  (let ((a (arena-alloc *user-arena* size align)))
    (if (= a 0)
        cell_enomem
        (let ((g (ash (- a (arena-base *user-arena*)) -16)))
          (declare (type (unsigned-byte 32) g))
          (dotimes (k (ash (+ size #xFFFF) -16))
            (setf (aref *user-page-1m* (+ g k)) (if (= align #x100000) 1 0)
                  (aref *user-page-cont* (+ g k)) cont))
          (mem-write 32 alloc-addr a)
          cell_ok))))

(defun memory-page-align (flags)
  "the alignment of sys_memory_allocate's FLAGS (its page size), or 0 for flags it refuses"
  (declare (type (unsigned-byte 64) flags))
  (cond ((or (= flags 0) (= flags sys_memory_page_size_1m)) #x100000)
        ((= flags sys_memory_page_size_64k) #x10000)
        (t 0)))

(deflv2 "sys_memory_allocate" ; size flags alloc-addr
  (let ((align (memory-page-align flags)))
    (cond ((= size 0) cell_ealign)
          ((= align 0) cell_einval)
          ((/= (mod size align) 0) cell_ealign)
          ((> size (user-memory-free)) cell_enomem)
          ((= alloc-addr 0) cell_efault)
          (t (user-memory-take size align 0 alloc-addr)))))

;; sys_memory_free (349) and sys_memory_allocate_from_container (350): mmapper.lisp, beside the containers

;; the total leaves out the containers' memory, the available bytes the memory nothing holds (RPCS3's
;; lv2/sys_memory.cpp, sys_memory_get_user_memory_size [RPCS3], facts only)
(deflv2 "sys_memory_get_user_memory_size" ; mem-info
  (if (= mem-info 0)
      cell_efault
      (progn
        (guest-set sys-memory-info total-user-memory mem-info (- (arena-size *user-arena*) *mc-total*))
        (guest-set sys-memory-info available-user-memory mem-info (user-memory-free))
        cell_ok)))

;; sys_memory_get_user_memory_stat (353): returns CELL_OK ([RPCS3] lv2/sys_memory.cpp, facts only).
(deflv2 353 "sys_memory_get_user_memory_stat" ((mem-stat u32))
  (if (= mem-stat 0) cell_efault cell_ok))
