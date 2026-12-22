;;;; proc.lisp - LV2 process syscalls that look at the whole process: ids, object counts, parameters.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after the object table (sync.lisp), the file descriptors
;;;; (fs.lisp, fsdir.lisp) and the game's PARAM.SFO (game.lisp), which
;;;; these read.

(in-package :sys.ps3.lv2)

;;; ---- ids (the numbers: lv2.lisp) --------------------------------------------------

(deflv2 1 "sys_process_getpid" ()
  process-pid)

(deflv2 18 "sys_process_getppid" ()
  process-ppid)

;;; ---- objects -------------------------------------------------------------------
;;;; The object types of sys_process_get_number_of_object are the tags of
;;;; the objects' ids (sync.lisp obj-tag), plus the ones the HLE has no
;;;; objects of.

(defconstant sys_mem_object #x08)
(defconstant sys_intr_tag_object #x0A)
(defconstant sys_intr_service_handle_object #x0B)
(defconstant sys_trace_object #x21)
(defconstant sys_spuimage_object #x22)
(defconstant sys_prx_object #x23)
(defconstant sys_spuport_object #x24)
(defconstant sys_overlay_object #x25)
(defconstant sys_fs_fd_object #x73)

(defun process-object-count (type)
  "the number of live objects of TYPE (an id tag), or -1 for an unknown type"
  (declare (type (unsigned-byte 32) type))
  (cond
    ((= type sys_fs_fd_object)
     (let ((n 0))
       (dotimes (i fs-fd-max) (when (>= (aref *fs-fd-host* i) 0) (setq n (+ n 1))))
       (dotimes (i fs-dir-max) (when (/= (aref *fs-dir-open* i) 0) (setq n (+ n 1))))
       n))
    ((= type sys_prx_object) (prx-count))
    ((or (= type sys_intr_tag_object) (= type sys_intr_service_handle_object)
         (= type sys_trace_object) (= type sys_spuimage_object)
         (= type sys_spuport_object) (= type sys_overlay_object))
     0)
    (t
     (let ((n 0) (known 0))
       (dotimes (kind obj-kinds)
         (when (and (/= kind obj-free) (= (obj-tag kind) type)) (setq known 1)))
       (dotimes (i obj-max)
         (when (and (/= (aref *obj-kind* i) obj-free) (= (obj-tag (aref *obj-kind* i)) type))
           (setq n (+ n 1))))
       (if (= known 1) n -1)))))

(deflv2 12 "sys_process_get_number_of_object" ((type u32) (nump u32))
  (let ((n (process-object-count type)))
    (cond ((< n 0) cell_einval)
          ((= nump 0) cell_efault)
          (t (mem-write 32 nump n) cell_ok))))

;;; ---- memory an SPU may reserve ---------------------------------------------------
;;;; sys_process_is_spu_lock_line_reservation_address (14): may an SPU of
;;;; the kinds FLAGS names take a lock line reservation (getllar) at ADDR?
;;;; A library asks before it shares a line of its objects with its SPU
;;;; side. The answer goes by the 256 MiB region of the address; the checks
;;;; and codes follow RPCS3's lv2/sys_process.cpp
;;;; (process_is_spu_lock_line_reservation_address) and the flags its
;;;; lv2/sys_memory.h [RPCS3] (facts only):
;;;;   - no flag, or one that is not an SPU's: CELL_EINVAL;
;;;;   - the PPU stacks (0xD): CELL_EPERM;
;;;;   - the SPU threads' own area (0xF): CELL_EPERM for a raw SPU;
;;;;   - a region with no memory of the process: CELL_EINVAL.
;;;; The regions with memory here are the ones the mmapper keeps for the
;;;; machine below 0x50000000 (main memory, the HLE's objects, the user
;;;; memory, the RSX context), the RSX's local memory (0xC), the raw SPUs'
;;;; (0xE) and the mmapper's areas. The HLE has no sys_vm areas, which LV2
;;;; refuses with CELL_EPERM.

(defconstant sys_memory_access_right_raw_spu 1)
(defconstant sys_memory_access_right_spu_thr 2)

(deflv2 14 "sys_process_is_spu_lock_line_reservation_address" ((addr u32) (flags u64))
  (let ((region (ash addr -28)))
    (cond ((or (= flags 0)
               (/= (logand flags (logior sys_memory_access_right_raw_spu sys_memory_access_right_spu_thr)) flags))
           cell_einval)
          ((= region #xD) cell_eperm)
          ((= region #xF) (if (logtest flags sys_memory_access_right_raw_spu) cell_eperm cell_ok))
          ((or (< region 5) (= region #xC) (= region #xE)) cell_ok)
          ((< (mm-area-of addr) mm-area-max) cell_ok)
          (t cell_einval))))

;;; ---- parameters ----------------------------------------------------------------

;; the sdk_version of the executable's sys_process_param (the loader sets
;; it; 0xFFFFFFFF, SYS_PROCESS_PARAM_SDK_VERSION_UNKNOWN, without one)
(declaim (type (unsigned-byte 32) *process-sdk-version*))
(defparameter *process-sdk-version* #xFFFFFFFF)

(deflv2 25 "sys_process_get_sdk_version" ((pid u32) (version u32))
  (cond ((/= pid process-pid) cell_esrch)
        ((= version 0) cell_efault)
        (t (mem-write 32 version *process-sdk-version*) cell_ok)))

;; the program authority ID of the executable's SELF, from its program identification header (the
;; loader sets it; 0 for a plain ELF)
(declaim (type (unsigned-byte 64) *process-authid*))
(defparameter *process-authid* 0)

;; sys_ss_access_control_engine: package 2 writes the process's program authority ID at A2; packages 1
;; and 3 are a debug or root process's, CELL_ENOSYS for a game; any other package is 0x8001051D
;; ([RPCS3] lv2/sys_ss.cpp, facts only). The firmware's libsysmodule asks it at its start.
(defconstant ss-error-package #x8001051D)

(deflv2 871 "sys_ss_access_control_engine" ((pkg u64) (a2 u64) (a3 u64))
  (cond ((= pkg 1)
         (cond ((not (process-debug-or-root-p)) cell_enosys)
               ((/= a2 process-pid) cell_esrch)
               ((= a3 0) cell_efault)
               (t (mem-write 64 (wrap 32 a3) *process-authid*) cell_ok)))
        ((= pkg 2)
         (if (= a2 0)
             cell_efault
             (progn (mem-write 64 (wrap 32 a2) *process-authid*) cell_ok)))
        ((= pkg 3)
         (if (process-debug-or-root-p) cell_ok cell_enosys))
        (t (lib:say 1 "lv2: sys_ss_access_control_engine of package " (hex pkg 16)
                    ", none of 1, 2 and 3: 8001051D")
           ss-error-package)))

;; sys_ss_random_number_generator: package 2 fills SIZE bytes at BUF from LV2's generator (the same
;; sequence as sys_get_random_number's, prx4user.lisp), 0x10000000 at most; package 1 is a root process's,
;; CELL_ENOSYS for a game; any other package is SYS_SS_RNG_ERROR_INVALID_PKG ([RPCS3] lv2/sys_ss.cpp and
;; sys_ss.h, facts only).
(defconstant ss-rng-error-invalid-pkg #x80010500)
(defconstant ss-rng-error-enomem #x80010501)
(defconstant ss-rng-error-efault #x80010509)
(defconstant ss-rng-max #x10000000)

(deflv2 865 "sys_ss_random_number_generator" ((pkg u64) (buf u32) (size u64))
  (cond ((= pkg 2)
         (cond ((> size ss-rng-max)
                (lib:say 1 "lv2: sys_ss_random_number_generator of " (udec size) " bytes, past its "
                         (udec ss-rng-max) ": 80010501")
                ss-rng-error-enomem)
               ((and (= buf 0) (> size 0)) ss-rng-error-efault)
               (t (random-fill buf size 1) cell_ok)))
        ((= pkg 1)
         (cond ((not (process-root-p)) cell_enosys)
               ((= buf 0) ss-rng-error-efault)
               (t (guest-fill buf #x18 0) cell_ok)))
        (t (lib:say 1 "lv2: sys_ss_random_number_generator of package " (hex pkg 16) ", none of 1 and 2: 80010500")
           ss-rng-error-invalid-pkg)))

;; sys_ss_secure_rtc (866): secure RTC command dispatch ([RPCS3] lv2/sys_ss.cpp, facts only).
(deflv2 866 "sys_ss_secure_rtc" ((cmd u64) (a2 u64) (a3 u64) (a4 u64))
  (cond ((= cmd #x3001)
         (if (/= a3 #x20) ss-rng-error-invalid-pkg cell_ok))
        ((= cmd #x3002)
         (if (> a2 1)
             ss-rng-error-invalid-pkg
             (progn
               (when (/= a3 0)
                 (mem-write 64 (wrap 32 a3) (floor (* (clock-now) 798) 10)))
               (when (/= a4 0)
                 (mem-write 64 (wrap 32 a4) 0))
               cell_ok)))
        ((= cmd #x3003) cell_ok)
        (t ss-rng-error-invalid-pkg)))

;; Synthetic placeholder IDs for sys_ss_appliance_info_manager / sys_ss_get_open_psid (no real hardware keys).
(defun ss-write-open-psid (buf)
  (declare (type (unsigned-byte 32) buf))
  (mem-write 64 buf #x0000000000000001)
  (mem-write 64 (+ buf 8) #x0000000000000001)
  nil)

(defun ss-appliance-info (code buf)
  "sys_ss_appliance_info_manager (867) and sys_ss_get_console_id (870) ([RPCS3] lv2/sys_ss.cpp, facts only)"
  (declare (type (unsigned-byte 32) code buf))
  (cond ((not (process-root-p)) cell_enosys)
        ((= buf 0) cell_efault)
        ((= code #x19002)
         (guest-fill buf 16 0)
         (mem-write 8 (+ buf 15) #x89)
         cell_ok)
        ((= code #x19003)
         (mem-write 64 buf #x000000010089000B)
         (mem-write 64 (+ buf 8) #x1400000000000001)
         cell_ok)
        ((= code #x19004)
         (mem-write 64 buf #x0001008500070004)
         cell_ok)
        ((= code #x19005)
         (ss-write-open-psid buf)
         cell_ok)
        (t cell_ok)))

(deflv2 867 "sys_ss_appliance_info_manager" ((code u32) (buf u32))
  (ss-appliance-info code buf))

(deflv2 870 "sys_ss_get_console_id" ((buf u32))
  (ss-appliance-info #x19003 buf))

(deflv2 872 "sys_ss_get_open_psid" ((psid u32))
  (if (= psid 0)
      cell_efault
      (progn (ss-write-open-psid psid) cell_ok)))

(deflv2 873 "sys_ss_get_cache_of_product_mode" ((ptr u32))
  (if (= ptr 0)
      cell_einval
      (progn (mem-write 8 ptr #xFF) cell_ok)))

(deflv2 874 "sys_ss_get_cache_of_flash_ext_flag" ((flag u32))
  (if (= flag 0)
      cell_efault
      (progn (mem-write 64 flag #xFE) cell_ok)))

(deflv2 875 "sys_ss_get_boot_device" ((dev u32))
  (if (= dev 0)
      cell_einval
      (progn (mem-write 64 dev #x190) cell_ok)))

;; 64 bytes: 0, then the TITLE_ID of the game's PARAM.SFO; a process
;; started without one (from /app_home) has none to give
(defconstant process-paramsfo-size #x40)

(deflv2 30 "_sys_process_get_paramsfo" ((buf u32))
  (let ((e (if (= *game-sfo-size* 0) 0 (lib:psf-entry-bounded *game-sfo* *game-sfo-size* "TITLE_ID"))))
    (declare (type u32 e))
    (cond ((= e 0) cell_enoent)
          ((= buf 0) cell_efault)
          (t (guest-fill buf process-paramsfo-size 0)
             (lib:psf-copy-string *game-sfo* e (+ buf 1) 10)
             cell_ok))))
