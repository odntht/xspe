;;;; svc.lisp - LV2's calls, declared once for both sides of them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;;   (defsvc-decl NUMBER lisp-name "name" :ret type :args ((lisp-name type) ...))
;;;;
;;;; A type is u8 .. u64 or s8 .. s64, and VOID too for :ret; an address is a u32, as every address of an LV2 process is
;;;; below 4 GiB. (out TYPE) is the address, a u32, of a TYPE that LV2 writes: said for the calls that host.lisp makes, whose
;;;; LV2-CALL reads it. An argument's register is its place, r3 to r10; the result's is r3, an s32 sign-extended.
;;;;
;;;; Who reads a declaration:
;;;;   the guest's kernel   (deflv2 "name" body...), src/sys/ps3/lv2/abi.lisp: the number, the arguments, the result
;;;;   a kit on LV2         LV2_NR_name and LV2_ARGS_name of <build>/gen/lv2nums.h (tools/lv2/lv2nums.lisp): LV2_SC
;;;;                        (tools/ctil/resolute/lv2/lv2sc.h) refuses a call with another number of arguments
;;;; The names and types are those the guest's kernel had (src/sys/ps3/lv2/README.md has the sources).

(in-package :os.lv2)

(os:define-svc-table)

(defsvc-decl 22 -sys-process-exit "_sys_process_exit" :ret void :args ((status s32) (arg2 u32) (arg3 u32)))
(defsvc-decl 41 -sys-ppu-thread-exit "_sys_ppu_thread_exit" :ret void :args ((errorcode u64)))
(defsvc-decl 44 sys-ppu-thread-join "sys_ppu_thread_join" :ret s32 :args ((thread-id u32) (vptr u32)))
(defsvc-decl 52 -sys-ppu-thread-create "_sys_ppu_thread_create" :ret s32
  :args ((thread-id u32) (param u32) (arg u64) (arg2 u64) (prio s32) (stacksize u64) (flags u64) (threadname u32)))
(defsvc-decl 53 sys-ppu-thread-start "sys_ppu_thread_start" :ret s32 :args ((thread-id u32)))
(defsvc-decl 57 sys-ppu-thread-recover-page-fault "sys_ppu_thread_recover_page_fault" :ret s32 :args ((thread-id u32)))
(defsvc-decl 58 sys-ppu-thread-get-page-fault-context "sys_ppu_thread_get_page_fault_context" :ret s32
  :args ((thread-id u32) (ctxt u32)))
(defsvc-decl 100 sys-mutex-create "sys_mutex_create" :ret s32 :args ((mutex-id u32) (attr u32)))
(defsvc-decl 101 sys-mutex-destroy "sys_mutex_destroy" :ret s32 :args ((mutex-id u32)))
(defsvc-decl 102 sys-mutex-lock "sys_mutex_lock" :ret s32 :args ((mutex-id u32) (timeout u64)))
(defsvc-decl 104 sys-mutex-unlock "sys_mutex_unlock" :ret s32 :args ((mutex-id u32)))
(defsvc-decl 105 sys-cond-create "sys_cond_create" :ret s32 :args ((cond-id u32) (mutex-id u32) (attr u32)))
(defsvc-decl 106 sys-cond-destroy "sys_cond_destroy" :ret s32 :args ((cond-id u32)))
(defsvc-decl 107 sys-cond-wait "sys_cond_wait" :ret s32 :args ((cond-id u32) (timeout u64)))
(defsvc-decl 108 sys-cond-signal "sys_cond_signal" :ret s32 :args ((cond-id u32)))
(defsvc-decl 128 sys-event-queue-create "sys_event_queue_create" :ret s32
  :args ((equeue-id u32) (attr u32) (key u64) (size s32)))
(defsvc-decl 129 sys-event-queue-destroy "sys_event_queue_destroy" :ret s32 :args ((equeue-id u32) (mode s32)))
(defsvc-decl 130 sys-event-queue-receive "sys_event_queue_receive" :ret s32
  :args ((equeue-id u32) (event u32) (timeout u64)))
(defsvc-decl 141 sys-timer-usleep "sys_timer_usleep" :ret s32 :args ((usec u64)))
(defsvc-decl 145 sys-time-get-current-time "sys_time_get_current_time" :ret s32 :args ((sec u32) (nsec u32)))
(defsvc-decl 147 sys-time-get-timebase-frequency "sys_time_get_timebase_frequency" :ret u64)
(defsvc-decl 165 sys-spu-thread-get-exit-status "sys_spu_thread_get_exit_status" :ret s32 :args ((id u32) (status u32)))
(defsvc-decl 169 sys-spu-initialize "sys_spu_initialize" :ret s32 :args ((max-usable u32) (max-raw u32)))
(defsvc-decl 170 sys-spu-thread-group-create "sys_spu_thread_group_create" :ret s32
  :args ((id u32) (num u32) (prio s32) (attr u32)))
(defsvc-decl 171 sys-spu-thread-group-destroy "sys_spu_thread_group_destroy" :ret s32 :args ((id u32)))
(defsvc-decl 172 sys-spu-thread-initialize "sys_spu_thread_initialize" :ret s32
  :args ((thread u32) (group u32) (spu-num u32) (img u32) (attr u32) (arg u32)))
(defsvc-decl 173 sys-spu-thread-group-start "sys_spu_thread_group_start" :ret s32 :args ((id u32)))
(defsvc-decl 177 sys-spu-thread-group-terminate "sys_spu_thread_group_terminate" :ret s32 :args ((id u32) (value s32)))
(defsvc-decl 178 sys-spu-thread-group-join "sys_spu_thread_group_join" :ret s32
  :args ((id u32) (cause u32) (status u32)))
(defsvc-decl 184 sys-spu-thread-write-snr "sys_spu_thread_write_snr" :ret s32 :args ((id u32) (number u32) (value u32)))
(defsvc-decl 190 sys-spu-thread-write-spu-mb "sys_spu_thread_write_spu_mb" :ret s32 :args ((id u32) (value u32)))
(defsvc-decl 327 sys-mmapper-enable-page-fault-notification "sys_mmapper_enable_page_fault_notification" :ret s32
  :args ((start-addr u32) (event-queue-id u32)))
(defsvc-decl 329 sys-mmapper-free-shared-memory "sys_mmapper_free_shared_memory" :ret s32 :args ((mem-id u32)))
(defsvc-decl 330 sys-mmapper-allocate-address "sys_mmapper_allocate_address" :ret s32
  :args ((size u64) (flags u64) (alignment u64) (alloc-addr u32)))
(defsvc-decl 331 sys-mmapper-free-address "sys_mmapper_free_address" :ret s32 :args ((addr u32)))
(defsvc-decl 332 sys-mmapper-allocate-shared-memory "sys_mmapper_allocate_shared_memory" :ret s32
  :args ((ipc-key u64) (size u64) (flags u64) (mem-id u32)))
(defsvc-decl 334 sys-mmapper-map-shared-memory "sys_mmapper_map_shared_memory" :ret s32
  :args ((addr u32) (mem-id u32) (flags u64)))
(defsvc-decl 335 sys-mmapper-unmap-shared-memory "sys_mmapper_unmap_shared_memory" :ret s32
  :args ((addr u32) (mem-id u32)))
(defsvc-decl 337 sys-mmapper-search-and-map "sys_mmapper_search_and_map" :ret s32
  :args ((start-addr u32) (mem-id u32) (flags u64) (alloc-addr u32)))
(defsvc-decl 348 sys-memory-allocate "sys_memory_allocate" :ret s32 :args ((size u64) (flags u64) (alloc-addr u32)))
(defsvc-decl 351 sys-memory-get-page-attribute "sys_memory_get_page_attribute" :ret s32 :args ((addr u32) (attr u32)))
(defsvc-decl 352 sys-memory-get-user-memory-size "sys_memory_get_user_memory_size" :ret s32 :args ((mem-info u32)))
(defsvc-decl 403 sys-tty-write "sys_tty_write" :ret s32 :args ((ch s32) (buf u32) (len u32) (pwritelen u32)))
(defsvc-decl 668 sys-rsx-memory-allocate "sys_rsx_memory_allocate" :ret s32
  :args ((mem-handle u32) (mem-addr u32) (size u64) (flags u64) (a5 u64) (a6 u64) (a7 u64)))
(defsvc-decl 670 sys-rsx-context-allocate "sys_rsx_context_allocate" :ret s32
  :args ((context-id u32) (lpar-dma-control u32) (lpar-driver-info u32) (lpar-reports u32) (mem-ctx u64)
         (system-mode u64)))
(defsvc-decl 671 sys-rsx-context-free "sys_rsx_context_free" :ret s32 :args ((context-id u32)))
(defsvc-decl 672 sys-rsx-context-iomap "sys_rsx_context_iomap" :ret s32
  :args ((context-id u32) (io u64) (ea u64) (size u64) (flags u64)))
(defsvc-decl 674 sys-rsx-context-attribute "sys_rsx_context_attribute" :ret s32
  :args ((context-id u32) (package-id u32) (a3 u64) (a4 u64) (a5 u64) (a6 u64)))
(defsvc-decl 675 sys-rsx-device-map "sys_rsx_device_map" :ret s32 :args ((dev-addr u32) (a2 u32) (dev-id u32)))
(defsvc-decl 677 sys-rsx-attribute "sys_rsx_attribute" :ret s32
  :args ((pkg-id u32) (a2 u32) (a3 u32) (a4 u32) (a5 u32)))
(defsvc-decl 801 sys-fs-open "sys_fs_open" :ret s32
  :args ((path u32) (flags s32) (fd (out s32)) (mode s32) (arg u32) (size u64)))
(defsvc-decl 802 sys-fs-read "sys_fs_read" :ret s32 :args ((fd u32) (buf u32) (nbytes u64) (nread (out u64))))
(defsvc-decl 803 sys-fs-write "sys_fs_write" :ret s32 :args ((fd u32) (buf u32) (nbytes u64) (nwrite (out u64))))
(defsvc-decl 804 sys-fs-close "sys_fs_close" :ret s32 :args ((fd u32)))
(defsvc-decl 805 sys-fs-opendir "sys_fs_opendir" :ret s32 :args ((path u32) (fd (out s32))))
(defsvc-decl 806 sys-fs-readdir "sys_fs_readdir" :ret s32
  :args ((fd u32) (dir (out cell-fs-dirent)) (nread (out u64))))
(defsvc-decl 807 sys-fs-closedir "sys_fs_closedir" :ret s32 :args ((fd u32)))
(defsvc-decl 808 sys-fs-stat "sys_fs_stat" :ret s32 :args ((path u32) (sb (out cell-fs-stat))))
(defsvc-decl 809 sys-fs-fstat "sys_fs_fstat" :ret s32 :args ((fd u32) (sb (out cell-fs-stat))))
(defsvc-decl 811 sys-fs-mkdir "sys_fs_mkdir" :ret s32 :args ((path u32) (mode s32)))
(defsvc-decl 812 sys-fs-rename "sys_fs_rename" :ret s32 :args ((from u32) (to u32)))
(defsvc-decl 814 sys-fs-unlink "sys_fs_unlink" :ret s32 :args ((path u32)))
(defsvc-decl 818 sys-fs-lseek "sys_fs_lseek" :ret s32
  :args ((fd u32) (offset s64) (whence u32) (pos (out u64))))
(defsvc-decl 820 sys-fs-fsync "sys_fs_fsync" :ret s32 :args ((fd u32)))
(defsvc-decl 834 sys-fs-chmod "sys_fs_chmod" :ret s32 :args ((path u32) (mode s32)))
