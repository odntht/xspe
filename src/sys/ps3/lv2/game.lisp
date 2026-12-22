;;;; game.lisp - cellGame (boot check, content paths, PARAM.SFO), the system cache.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The game's PARAM.SFO is the one the loader read from the disc (handed
;;;; over with HLE-SET-GAME-SFO) or else /dev_bdvd/PS3_GAME/PARAM.SFO through
;;;; the host. A boot from a disc is a disc game (category DG): content in
;;;; /dev_bdvd/PS3_GAME, game data in /dev_hdd0/game/<dir>.

(in-package :sys.ps3.lv2)

(defconstant cell_game_ret_ok 0)
(defconstant cell_game_ret_cancel 1)
(defconstant cell_game_ret_none 2)

(defconstant cell_game_error_notfound #x8002CB04)
(defconstant cell_game_error_broken #x8002CB05)
(defconstant cell_game_error_internal #x8002CB06)
(defconstant cell_game_error_param #x8002CB07)
(defconstant cell_game_error_noapp #x8002CB08)
(defconstant cell_game_error_access_error #x8002CB09)
(defconstant cell_game_error_nospace #x8002CB20)
(defconstant cell_game_error_notsupported #x8002CB21)
(defconstant cell_game_error_failure #x8002CB22)
(defconstant cell_game_error_busy #x8002CB23)
(defconstant cell_game_error_in_shutdown #x8002CB24)
(defconstant cell_game_error_invalid_id #x8002CB25)
(defconstant cell_game_error_exist #x8002CB26)
(defconstant cell_game_error_notpatch #x8002CB27)

(defconstant cell_game_gametype_disc 1)
(defconstant cell_game_gametype_hdd 2)
(defconstant cell_game_gametype_gamedata 3)
(defconstant cell_game_path_max 128)
(defconstant cell_game_dirname_size 32)
(defconstant cell_game_sizekb_notcalc -1)

;; the free space every size query reports: 40 GiB less 256 KiB, in KiB
(defconstant game-hdd-free-kb (- (* 40 1024 1024) 256))

(define-guest-struct cell-game-content-size
  (hdd-free-size-kb s32) (size-kb s32) (sys-size-kb s32))

;;; ---- PARAM.SFO (reader/writer in src/lib/psf.lisp) ----------------------------------

(defconstant sfo-max-size #x10000)

(declaim (type (unsigned-byte 32) *game-sfo* *game-sfo-size*))
(defparameter *game-sfo* 0)        ; guest copy of the game's PARAM.SFO
(defparameter *game-sfo-size* 0)   ; 0: not read yet

(defmacro sfo-build (dst &rest entries)
  `(lib:psf-build ,dst ,@entries))

(defun game-apply-sfo-video ()
  "apply the game's PARAM.SFO RESOLUTION bitmask to the initial video output mode, when present"
  (when (/= *game-sfo-size* 0)
    (let ((e (lib:psf-entry-bounded *game-sfo* *game-sfo-size* "RESOLUTION")))
      (declare (type u32 e))
      (when (and (/= e 0)
                 (= (lib:psf-format e) lib:psf-fmt-int)
                 (<= (+ (lib:le32 (+ *game-sfo* 12)) (lib:le32 (+ e 12)) 4)
                     *game-sfo-size*))
        (video-select-sfo-resolution (lib:psf-int *game-sfo* e)))))
  nil)

;; the platform's or the loader's way in: the game's PARAM.SFO, SIZE bytes
;; at guest EA (copied) -> 1, or 0 when it is not a PSF
(defun hle-set-game-sfo (ea size)
  (declare (type (unsigned-byte 32) ea size))
  (cond ((or (> size sfo-max-size) (/= (lib:psf-check ea size) lib:fmt-ok)) 0)
        (t (when (= *game-sfo* 0) (setq *game-sfo* (hle-alloc sfo-max-size 16)))
           (guest-copy *game-sfo* ea size)
           (setq *game-sfo-size* size)
           (game-apply-sfo-video)
           1)))

(defun game-read-file-sfo (path len dst max)
  "read the PARAM.SFO at the guest path PATH (LEN bytes) into the buffer DST
   (MAX bytes) -> its size, or 0 when there is no valid one"
  (declare (type (unsigned-byte 32) path len dst max))
  (let ((h (host-fs-open path len 0)))
    (if (< h 0)
        0
        (let* ((size (host-fs-size h))
               (n (if (and (> size 0) (<= size max)) (host-fs-read h dst size) 0)))
          (host-fs-close h)
          (if (and (> n 0) (= (lib:psf-check dst n) lib:fmt-ok)) n 0)))))

;; A game installed on the HDD (a PSN title, CATEGORY HG) runs from
;; /dev_hdd0/game/<dir>/USRDIR/EBOOT.BIN, and its PARAM.SFO is
;; /dev_hdd0/game/<dir>/PARAM.SFO. The loader, which sees where the
;; executable is, gives the directory's name; none means a disc game.
(declaim (type (unsigned-byte 32) *boot-dir* *boot-dir-len*))
(defparameter *boot-dir* 0)         ; guest buffer: the directory of a game booted from the HDD
(defparameter *boot-dir-len* 0)     ; 0: booted from the disc

(defun hle-set-game-dir (ea len)
  "the process is the game installed in /dev_hdd0/game/<the LEN bytes at EA> -> 1, or 0 for a
   name of no byte or of more than LV2's 31"
  (declare (type (unsigned-byte 32) ea len))
  (cond ((or (= len 0) (>= len cell_game_dirname_size)) 0)
        (t (when (= *boot-dir* 0) (setq *boot-dir* (hle-alloc cell_game_dirname_size 16)))
           (guest-copy *boot-dir* ea len)
           ;; its PARAM.SFO is another file than a disc's: read when present, or on first use
           (setq *boot-dir-len* len *game-sfo-size* 0)
           (when (game-sfo-ready) (game-apply-sfo-video))
           1)))

(defun game-boot-sfo-path (dst)
  "write the path of the booted game's PARAM.SFO at DST -> its length"
  (declare (type (unsigned-byte 32) dst))
  (if (= *boot-dir-len* 0)
      (fs-put-literal dst 0 "/dev_bdvd/PS3_GAME/PARAM.SFO")
      (let ((n (fs-put-literal dst 0 "/dev_hdd0/game/")))
        (guest-copy (+ dst n) *boot-dir* *boot-dir-len*)
        (fs-put-literal dst (+ n *boot-dir-len*) "/PARAM.SFO"))))

(defun game-sfo-ready ()
  "T when the game's PARAM.SFO is known (read from the disc, or from the game's directory on
   the HDD, on first use)"
  (when (= *game-sfo-size* 0)
    (let ((s (+ (fs-scratch) #x400)))
      (when (= *game-sfo* 0) (setq *game-sfo* (hle-alloc sfo-max-size 16)))
      (setq *game-sfo-size*
            (game-read-file-sfo s (game-boot-sfo-path s) *game-sfo* sfo-max-size))))
  (/= *game-sfo-size* 0))

;;; ---- content permission -------------------------------------------------------------
;;;; BootCheck, DataCheck or PatchCheck opens a check (MODE); ContentPermit
;;;; ends it and hands out the paths. Parameters are read in between.

(defconstant game-mode-none 0)
(defconstant game-mode-disc 1)
(defconstant game-mode-data 2)

(declaim (type (unsigned-byte 32) *game-mode* *game-dir* *game-dir-len* *game-exists*
               *data-sfo* *cur-sfo* *cur-sfo-size* *syscache-mounted*
               *game-can-create* *game-temp* *game-temp-count* *game-init*))
(defparameter *data-sfo* 0)         ; guest buffer: the PARAM.SFO of game data
(defparameter *cur-sfo* 0)          ; the PARAM.SFO of the open check
(defparameter *cur-sfo-size* 0)
(defparameter *game-mode* 0)
(defparameter *syscache-mounted* 0) ; cellSysCacheMount was called
(defparameter *game-dir* 0)         ; guest buffer: the game data directory name
(defparameter *game-dir-len* 0)     ; 0: the disc
(defparameter *game-exists* 0)
(defparameter *game-can-create* 0)  ; the open check is of game data: it may be created
(defparameter *game-temp* 0)        ; cellGameCreateGameData made the temporary directory
(defparameter *game-temp-count* 0)  ; temporary directories made, which names the next
(defparameter *game-init* 0)        ; guest buffer: the CellGameSetInitParams it was given
(defparameter *gd-stage* 0)         ; 0 idle, 1 waiting for cellGameDataCheckCreate(2) funcStat return
(defparameter *gd-ctx* 0)           ; guest working area for cellGameDataCheckCreate(2)
(defparameter *gd-ret-lr* 0)
(defparameter *gd-ret-thunk* 0)
(defparameter *gd-dir-len* 0)
(defparameter *gd-is-new* 0)
(declaim (type (unsigned-byte 32) *gd-stage* *gd-ctx* *gd-ret-lr* *gd-ret-thunk* *gd-dir-len* *gd-is-new*))

(defun game-reset ()
  (setq *game-sfo* 0 *game-sfo-size* 0 *boot-dir* 0 *boot-dir-len* 0 *game-mode* game-mode-none
        *game-dir* 0 *game-dir-len* 0 *game-exists* 0
        *data-sfo* 0 *cur-sfo* 0 *cur-sfo-size* 0 *syscache-mounted* 0
        *game-can-create* 0 *game-temp* 0 *game-temp-count* 0 *game-init* 0
        *gd-stage* 0 *gd-ctx* 0 *gd-ret-lr* 0 *gd-ret-thunk* 0 *gd-dir-len* 0 *gd-is-new* 0))

(defun game-use-disc-sfo ()
  (setq *cur-sfo* *game-sfo* *cur-sfo-size* *game-sfo-size*
        *game-exists* (if (/= *game-sfo-size* 0) 1 0)))

(defun game-write-size (size kb)
  (declare (type (unsigned-byte 32) size) (type (signed-byte 32) kb))
  (when (/= size 0)
    (guest-set cell-game-content-size hdd-free-size-kb size game-hdd-free-kb)
    (guest-set cell-game-content-size size-kb size (wrap 32 kb))
    (guest-set cell-game-content-size sys-size-kb size 0)))

(defhle "cellGame" "cellGameBootCheck" ((type u32) (attributes u32) (size u32) (dir-name u32))
  (when (or (= type 0) (= attributes 0)) (return-from hle cell_game_error_param))
  (when (/= *game-mode* game-mode-none) (return-from hle cell_game_error_busy))
  ;; a game booted from the HDD is of type HDD, and the check is of its own
  ;; directory, whose name the caller gets; else a disc game. RPCS3's
  ;; Modules/cellGame.cpp [RPCS3] (facts only). TODO: a patch (CATEGORY GD)
  ;; is a disc game with CELL_GAME_ATTRIBUTE_PATCH
  (mem-write 32 type (if (= *boot-dir-len* 0) cell_game_gametype_disc cell_game_gametype_hdd))
  (mem-write 32 attributes 0)
  (when (/= size 0)
    (game-write-size size cell_game_sizekb_notcalc)
    (guest-set cell-game-content-size sys-size-kb size 4))
  (game-sfo-ready)
  (game-use-disc-sfo)
  (cond ((= *boot-dir-len* 0) (setq *game-dir-len* 0))
        (t (when (= *game-dir* 0) (setq *game-dir* (hle-alloc cell_game_dirname_size 16)))
           (guest-copy *game-dir* *boot-dir* *boot-dir-len*)
           (setq *game-dir-len* *boot-dir-len*)
           (when (/= dir-name 0)
             (guest-copy dir-name *boot-dir* *boot-dir-len*)
             (mem-write 8 (+ dir-name *boot-dir-len*) 0))))
  ;; the disc, or the directory the game runs from, is there even when its
  ;; PARAM.SFO could not be read
  (setq *game-mode* game-mode-disc *game-exists* 1)
  cell_ok)

(defhle "cellGame" "cellGamePatchCheck" ((size u32) (reserved u32))
  ;; a disc boot is never a patch
  cell_game_error_notpatch)

(defun game-data-path (dst)
  "write /dev_hdd0/game/<dir> at DST -> its length"
  (declare (type (unsigned-byte 32) dst))
  (let ((n (fs-put-literal dst 0 "/dev_hdd0/game/")))
    (guest-copy (+ dst n) *game-dir* *game-dir-len*)
    (+ n *game-dir-len*)))

(defhle "cellGame" "cellGameDataCheck" ((type u32) (dir-name u32) (size u32))
  (when (or (< type cell_game_gametype_disc) (> type cell_game_gametype_gamedata)
            (and (/= type cell_game_gametype_disc) (= dir-name 0)))
    (return-from hle cell_game_error_param))
  (when (/= *game-mode* game-mode-none) (return-from hle cell_game_error_busy))
  (cond
    ((= type cell_game_gametype_disc)
     (game-sfo-ready)
     (game-use-disc-sfo)
     (setq *game-dir-len* 0))
    (t
     (let ((n (guest-strnlen dir-name cell_game_dirname_size)))
       (when (= *game-dir* 0) (setq *game-dir* (hle-alloc cell_game_dirname_size 16)))
       (guest-copy *game-dir* dir-name n)
       (setq *game-dir-len* n)
       (when (= *data-sfo* 0) (setq *data-sfo* (hle-alloc sfo-max-size 16)))
       (let* ((s (+ (fs-scratch) #x400))
              (len (fs-put-literal s (game-data-path s) "/PARAM.SFO")))
         ;; the game data's own PARAM.SFO is the one the check reads
         (setq *cur-sfo* *data-sfo*
               *cur-sfo-size* (game-read-file-sfo s len *data-sfo* sfo-max-size)
               *game-exists* (if (/= *cur-sfo-size* 0) 1 0))))))
  (setq *game-mode* game-mode-data
        *game-can-create* (if (= type cell_game_gametype_gamedata) 1 0))
  (game-write-size size (if (= *game-exists* 0) 0 cell_game_sizekb_notcalc))
  (if (= *game-exists* 0) cell_game_ret_none cell_ok))

;;; ---- creating game data -------------------------------------------------------------
;;;; After a DataCheck of game data that is not there, cellGameCreateGameData
;;;; makes a temporary directory /dev_hdd0/game/_GDATA_<n> with its USRDIR
;;;; and hands out both paths; the game fills it; cellGameContentPermit
;;;; writes its PARAM.SFO (CATEGORY GD, the TITLE, TITLE_ID and VERSION of
;;;; the init parameters) and renames it to the data's directory, whose
;;;; paths it then hands out. As RPCS3's cellGame.cpp does [RPCS3] (facts
;;;; only); <n> is a count here, so runs stay the same.

(define-guest-struct cell-game-set-init-params
  (title u8 128) (title-id u8 10) (reserved0 u8 2) (version u8 6) (reserved1 u8 66))

(defun game-temp-path (dst)
  "write /dev_hdd0/game/_GDATA_<count, 8 hex digits> at DST -> its length"
  (declare (type (unsigned-byte 32) dst))
  (let ((n (fs-put-literal dst 0 "/dev_hdd0/game/_GDATA_")))
    (dotimes (i 8)
      (let ((d (ldb (byte 4 (* 4 (- 7 i))) *game-temp-count*)))
        (mem-write 8 (+ dst n i) (+ d (if (< d 10) 48 55)))))
    (+ n 8)))

(defun game-put-path (dst src len)
  "copy the LEN-byte path at SRC to DST (CELL_GAME_PATH_MAX bytes), NUL-terminated"
  (declare (type (unsigned-byte 32) dst src len))
  (let ((n (min len (- cell_game_path_max 1))))
    (guest-copy dst src n)
    (mem-write 8 (+ dst n) 0)))

(defhle "cellGame" "cellGameCreateGameData" ((init u32) (tmp-content-info-path u32) (tmp-usrdir-path u32))
  (when (= init 0) (return-from hle cell_game_error_param))
  (when (or (= *game-mode* game-mode-none) (= *game-dir-len* 0)) (return-from hle cell_game_error_failure))
  (when (= *game-can-create* 0) (return-from hle cell_game_error_notsupported))
  (when (or (= *game-exists* 1) (= *game-temp* 1)) (return-from hle cell_game_error_exist))
  (setq *game-temp-count* (+ *game-temp-count* 1))
  (let* ((s (+ (fs-scratch) #x800)) (len (game-temp-path s)))
    ;; /dev_hdd0/game, the first 14 bytes, is always there on the console
    (host-fs-mkdir s 14)
    (when (< (host-fs-mkdir s len) 0) (return-from hle cell_game_error_access_error))
    (when (/= tmp-content-info-path 0) (game-put-path tmp-content-info-path s len))
    (let ((m (fs-put-literal s len "/USRDIR")))
      (when (< (host-fs-mkdir s m) 0) (return-from hle cell_game_error_access_error))
      (when (/= tmp-usrdir-path 0) (game-put-path tmp-usrdir-path s m))))
  (when (= *game-init* 0) (setq *game-init* (hle-alloc (guest-sizeof cell-game-set-init-params) 16)))
  (guest-copy *game-init* init (guest-sizeof cell-game-set-init-params))
  (setq *game-temp* 1)
  cell_ok)

(defun game-commit-temp ()
  "write the temporary directory's PARAM.SFO and make it the game data's
   directory -> CELL_OK, or CELL_GAME_ERROR_ACCESS_ERROR (said) when the
   host refuses"
  (let* ((s (+ (fs-scratch) #x800))
         (len (game-temp-path s))
         (cat (+ (fs-scratch) #xC00))
         (size (progn
                 (guest-write-literal cat "GD")
                 (sfo-build *data-sfo*
                   ("CATEGORY" :str cat 4)
                   ("TITLE" :str (+ *game-init* (guest-offset cell-game-set-init-params title)) 128)
                   ("TITLE_ID" :str (+ *game-init* (guest-offset cell-game-set-init-params title-id)) 16)
                   ("VERSION" :str (+ *game-init* (guest-offset cell-game-set-init-params version)) 8))))
         (m (fs-put-literal s len "/PARAM.SFO"))
         (h (host-fs-open s m (logior cell_fs_o_wronly cell_fs_o_creat cell_fs_o_trunc))))
    (when (>= h 0)
      (host-fs-write h *data-sfo* size)
      (host-fs-close h))
    (let* ((d (+ (fs-scratch) #xC00))
           (dlen (game-data-path d))
           (r (host-fs-rename s len d dlen)))
      (cond ((and (>= h 0) (= r 0)) cell_ok)
            (t (lib:say 1 "cellGame: the temporary game data " (text s len) " did not become "
                        (text d dlen) " (host " (dec (if (< h 0) h r)) "): CELL_GAME_ERROR_ACCESS_ERROR")
               cell_game_error_access_error)))))

(defhle "cellGame" "cellGameContentPermit" ((content-info-path u32) (usrdir-path u32))
  (when (or (= content-info-path 0) (= usrdir-path 0)) (return-from hle cell_game_error_param))
  (when (= *game-mode* game-mode-none) (return-from hle cell_game_error_failure))
  (let ((exists *game-exists*) (temp *game-temp*))
    (setq *game-mode* game-mode-none *game-exists* 0 *game-temp* 0 *game-can-create* 0)
    (when (= temp 1)
      (let ((err (game-commit-temp)))
        (when (/= err cell_ok) (return-from hle err)))
      (setq exists 1))
    (cond
      ((= exists 0)
       (mem-write 8 content-info-path 0)
       (mem-write 8 usrdir-path 0))
      ((= *game-dir-len* 0)
       (guest-write-literal content-info-path "/dev_bdvd/PS3_GAME")
       (guest-write-literal usrdir-path "/dev_bdvd/PS3_GAME/USRDIR"))
      (t
       (let ((n (game-data-path content-info-path)))
         (mem-write 8 (+ content-info-path n) 0)
         (let ((m (game-data-path usrdir-path)))
           (mem-write 8 (+ usrdir-path (fs-put-literal usrdir-path m "/USRDIR")) 0)))))
    cell_ok))

(defhle "cellGame" "cellGameGetParamInt" ((id s32) (value u32))
  (when (= value 0) (return-from hle cell_game_error_param))
  (when (= *game-mode* game-mode-none) (return-from hle cell_game_error_failure))
  (unless (or (= id 102) (= id 103) (= id 104))
    (return-from hle cell_game_error_invalid_id))
  (let ((e (case id
             (102 (lib:psf-entry-bounded *cur-sfo* *cur-sfo-size* "PARENTAL_LEVEL"))
             (103 (lib:psf-entry-bounded *cur-sfo* *cur-sfo-size* "RESOLUTION"))
             (t (lib:psf-entry-bounded *cur-sfo* *cur-sfo-size* "SOUND_FORMAT")))))
    (declare (type u32 e))
    (mem-write 32 value (if (= e 0) 0 (lib:psf-int *cur-sfo* e)))
    cell_ok))

(defun game-title-lang (n)
  "the entry address of TITLE_<n> (two digits), or 0"
  (declare (type (unsigned-byte 32) n))
  (let* ((s (fs-scratch)) (k (fs-put-literal s 0 "TITLE_")))
    (mem-write 8 (+ s k) (+ 48 (floor n 10)))
    (mem-write 8 (+ s k 1) (+ 48 (mod n 10)))
    (lib:psf-find-bounded *cur-sfo* *cur-sfo-size* s (+ k 2))))

(defhle "cellGame" "cellGameGetParamString" ((id s32) (buf u32) (bufsize u32))
  (when (or (= buf 0) (= bufsize 0)) (return-from hle cell_game_error_param))
  (when (= *game-mode* game-mode-none) (return-from hle cell_game_error_failure))
  (unless (or (and (>= id 0) (<= id 21)) (= id 100) (= id 101) (= id 105) (= id 106))
    (return-from hle cell_game_error_invalid_id))
  (let ((e (cond ((or (= id 0) (= id 1)) (lib:psf-entry-bounded *cur-sfo* *cur-sfo-size* "TITLE"))
                 ((and (>= id 2) (<= id 21)) (game-title-lang (- id 2)))
                 ((= id 100) (lib:psf-entry-bounded *cur-sfo* *cur-sfo-size* "TITLE_ID"))
                 ((= id 101) (lib:psf-entry-bounded *cur-sfo* *cur-sfo-size* "VERSION"))
                 ((= id 105) (lib:psf-entry-bounded *cur-sfo* *cur-sfo-size* "PS3_SYSTEM_VER"))
                 (t (lib:psf-entry-bounded *cur-sfo* *cur-sfo-size* "APP_VER")))))
    (declare (type u32 e))
    (lib:psf-copy-string *cur-sfo* e buf bufsize)
    cell_ok))

(defhle "cellGame" "cellGameGetSizeKB" ((size u32))
  (when (= size 0) (return-from hle cell_game_error_param))
  (mem-write 32 size 0)
  (when (= *game-mode* game-mode-none) (return-from hle cell_game_error_failure))
  ;; TODO: the size of the game data directory (the disc has none)
  cell_ok)

(defhle "cellGame" "cellGameGetDiscContentInfoUpdatePath" ((update-path u32))
  (if (= update-path 0) cell_game_error_param cell_ok))

;;; ---- the system's error dialog over the game's content ------------------------------------------
;;;; Broken game data, a broken HDD game or too little space, and with the _EXIT types the
;;;; application ended after it ([RPCS3] Modules/cellGame.cpp and cellMsgDialog.cpp, facts only).
;;;; As msgdlg.lisp's dialogs, it has no screen: its message goes to the log and the user answers
;;;; at once, so an _EXIT type asks the game to end (CELL_SYSUTIL_REQUEST_EXITGAME) as the
;;;; console's does when its OK is pressed.

(defconstant cell_game_errdialog_broken_gamedata 0)
(defconstant cell_game_errdialog_broken_hddgame 1)
(defconstant cell_game_errdialog_nospace 2)
(defconstant cell_game_errdialog_exit 100)          ; the same three, the application ended after

(defhle "cellGame" "cellGameContentErrorDialog" ((type s32) (need-kb s32) (dir-name u32))
  (let* ((exit (if (>= type cell_game_errdialog_exit) 1 0))
         (kind (- type (* exit cell_game_errdialog_exit)))
         (n (if (= dir-name 0) 0 (guest-strnlen dir-name cell_game_dirname_size))))
    (declare (type (unsigned-byte 1) exit) (type (signed-byte 32) kind) (type (unsigned-byte 32) n))
    (cond ((not (<= cell_game_errdialog_broken_gamedata kind cell_game_errdialog_nospace)) cell_game_error_param)
          ((= n cell_game_dirname_size) cell_game_error_param)
          (t (lib:say-on 0 "game: the system's error dialog, type " (dec type) ": ")
             (cond ((= kind cell_game_errdialog_broken_gamedata) (lib:say-on 0 "the game data is broken"))
                   ((= kind cell_game_errdialog_broken_hddgame) (lib:say-on 0 "the HDD game is broken"))
                   (t (lib:say-on 0 "not enough space, " (dec need-kb) " KB more needed")))
             (if (= dir-name 0)
                 (lib:say-on 0 ", no directory named")
                 (lib:say-on 0 ", directory " (text dir-name n)))
             (if (= exit 1) (lib:say 0 "; the game is asked to end") (lib:say 0 "; the game goes on"))
             (when (= exit 1) (sysutil-post-event cell_sysutil_request_exitgame 0))
             cell_ok))))

(defhle-todo "cellGame"
  "cellGameDeleteGameData" "cellGameSetParamString"
  "cellGameGetLocalWebContentPath"
  "cellGameThemeInstall" "cellGameThemeInstallFromBuffer")

;;; ---- the system cache (cellSysutil) ----------------------------------------------------
;;;; /dev_hdd1 is the game's cache. The first mount of a process reports a
;;;; fresh cache (the game fills it again); later mounts with the same id
;;;; find it in place. TODO: clear the files of the host directory.

(defconstant cell_syscache_ret_ok_cleared 0)
(defconstant cell_syscache_ret_ok_relayed 1)
(defconstant cell_syscache_error_param #x8002BC03)
(defconstant cell_syscache_id_size 32)

(define-guest-struct cell-sys-cache-param
  (cache-id u8 32) (get-cache-path u8 1024) (reserved u32))

(defhle "cellSysutil" "cellSysCacheMount" ((param u32))
  (when (= param 0) (return-from hle cell_syscache_error_param))
  (guest-write-literal (+ param (guest-offset cell-sys-cache-param get-cache-path)) "/dev_hdd1")
  (let ((relayed (and (= *syscache-mounted* 1)
                      (/= (guest-ref cell-sys-cache-param cache-id param) 0))))
    (setq *syscache-mounted* 1)
    (if relayed cell_syscache_ret_ok_relayed cell_syscache_ret_ok_cleared)))

(defhle "cellSysutil" "cellSysCacheClear" ()
  (if (= *syscache-mounted* 0) #x8002BC04 cell_ok))   ; CELL_SYSCACHE_ERROR_NOTMOUNTED

;;; ---- legacy game data utility (cellSysutil: cellGameDataCheckCreate / CheckCreate2) ----------
;;;; Pre-cellGame API used by SDK 2.x games ([RPCS3] Modules/cellGame.cpp and cellGame.h, facts
;;;; only). Checks /dev_hdd0/game/<dirName>/PARAM.SFO, populates CellGameDataStatGet (including
;;;; contentInfoPath and gameDataPath) and synchronously invokes funcStat(cbResult, statGet,
;;;; statSet) via hle-tail-call. On CELL_GAMEDATA_CBRESULT_OK, ensures the directory and USRDIR
;;;; exist and writes PARAM.SFO when statSet->setParam is non-null.

(defconstant cell_gamedata_ret_ok 0)
(defconstant cell_gamedata_error_cbresult #x8002B601)
(defconstant cell_gamedata_error_access_error #x8002B602)
(defconstant cell_gamedata_error_internal #x8002B603)
(defconstant cell_gamedata_error_param #x8002B604)
(defconstant cell_gamedata_cbresult_ok_cancel 1)
(defconstant cell_gamedata_cbresult_ok 0)
(defconstant cell_gamedata_isnewdata_no 0)
(defconstant cell_gamedata_isnewdata_yes 1)
(defconstant cell_gamedata_sizekb_notcalc -1)

(define-guest-struct cell-gamedata-cb-result
  (result s32) (err-need-size-kb s32) (invalid-msg u32) (reserved u32))

(define-guest-struct cell-gamedata-sys-param
  (title u8 128) (title-lang u8 2560) (title-id u8 10) (reserved0 u8 2)
  (data-version u8 6) (reserved1 u8 2) (parental-level u32) (attribute u32)
  (reserved2 u8 256))

(define-guest-struct cell-gamedata-stat-get
  (hdd-free-size-kb s32) (is-new-data u32)
  (content-info-path u8 1055) (game-data-path u8 1055) (pad0 u8 2)
  (size-kb s32) (sys-size-kb s32)
  (atime s64) (mtime s64) (ctime s64)
  (title u8 128) (title-lang u8 2560) (title-id u8 10) (param-reserved0 u8 2)
  (data-version u8 6) (param-reserved1 u8 2) (parental-level u32) (attribute u32)
  (param-reserved2 u8 256) (reserved u32))

(define-guest-struct cell-gamedata-stat-set
  (set-param u32) (reserved u32))

(defconstant gd-off-result   #x0000)
(defconstant gd-off-stat-set #x0040)
(defconstant gd-off-dir      #x0080)
(defconstant gd-off-stat-get #x0100)
(defconstant gd-ctx-size     #x1600)

(defun gd-dir-path (dst)
  "write /dev_hdd0/game/<dir> for the active CheckCreate into DST -> length"
  (declare (type (unsigned-byte 32) dst))
  (let ((n (fs-put-literal dst 0 "/dev_hdd0/game/")))
    (guest-copy (+ dst n) (+ *gd-ctx* gd-off-dir) *gd-dir-len*)
    (+ n *gd-dir-len*)))

(defun gd-finish (cpu code)
  (declare (type ppu cpu) (type (unsigned-byte 32) code))
  (setq *gd-stage* 0)
  (setf (ppu-npc cpu) *gd-ret-lr*
        (hle-gpr cpu 3) (wrap 64 (sext 32 code))))

(defun gd-after-stat (cpu)
  "finish cellGameDataCheckCreate(2) after funcStat returns"
  (declare (type ppu cpu))
  (let* ((res (sext 32 (guest-ref cell-gamedata-cb-result result (+ *gd-ctx* gd-off-result))))
         (set-param (guest-ref cell-gamedata-stat-set set-param (+ *gd-ctx* gd-off-stat-set))))
    (declare (type (signed-byte 32) res) (type (unsigned-byte 32) set-param))
    (cond
      ((< res 0) (gd-finish cpu cell_gamedata_error_cbresult))
      ((= res cell_gamedata_cbresult_ok_cancel) (gd-finish cpu cell_gamedata_ret_ok))
      (t
       (let* ((s (+ (fs-scratch) #x800))
              (dlen (gd-dir-path s)))
         (host-fs-mkdir s 14)
         (host-fs-mkdir s dlen)
         (let ((ulen (fs-put-literal s dlen "/USRDIR")))
           (host-fs-mkdir s ulen))
         (when (/= set-param 0)
           (when (= *data-sfo* 0) (setq *data-sfo* (hle-alloc sfo-max-size 16)))
           (let* ((cat (+ (fs-scratch) #xC00))
                  (size (progn
                          (guest-write-literal cat "GD")
                          (sfo-build *data-sfo*
                            ("ATTRIBUTE" :int (guest-ref cell-gamedata-sys-param attribute set-param))
                            ("CATEGORY" :str cat 4)
                            ("PARENTAL_LEVEL" :int (guest-ref cell-gamedata-sys-param parental-level set-param))
                            ("TITLE" :str (+ set-param (guest-offset cell-gamedata-sys-param title)) 128)
                            ("TITLE_ID" :str (+ set-param (guest-offset cell-gamedata-sys-param title-id)) 16)
                            ("VERSION" :str (+ set-param (guest-offset cell-gamedata-sys-param data-version)) 8))))
                  (plen (fs-put-literal s dlen "/PARAM.SFO"))
                  (h (host-fs-open s plen (logior cell_fs_o_wronly cell_fs_o_creat cell_fs_o_trunc))))
             (when (>= h 0)
               (host-fs-write h *data-sfo* size)
               (host-fs-close h)))))
       (gd-finish cpu cell_gamedata_ret_ok)))))

(defun gd-check-create (cpu thunk dir-name func-stat)
  (declare (type ppu cpu) (type (unsigned-byte 32) thunk dir-name func-stat))
  (cond
    ((/= *gd-stage* 0)
     (if (= (ppu-npc cpu) thunk)
         (gd-after-stat cpu)
         (setf (hle-gpr cpu 3) (wrap 64 (sext 32 cell_gamedata_error_internal)))))
    ((or (= dir-name 0) (= func-stat 0))
     (setf (hle-gpr cpu 3) (wrap 64 (sext 32 cell_gamedata_error_param))))
    (t
     (let ((n (guest-strnlen dir-name cell_game_dirname_size)))
       (when (or (= n 0) (= n cell_game_dirname_size))
         (setf (hle-gpr cpu 3) (wrap 64 (sext 32 cell_gamedata_error_param)))
         (return-from gd-check-create nil))
       (when (= *gd-ctx* 0) (setq *gd-ctx* (hle-alloc gd-ctx-size 128)))
       (when (= *gd-ctx* 0)
         (setf (hle-gpr cpu 3) (wrap 64 (sext 32 cell_gamedata_error_internal)))
         (return-from gd-check-create nil))
       (when (= *data-sfo* 0) (setq *data-sfo* (hle-alloc sfo-max-size 16)))
       (guest-fill *gd-ctx* gd-ctx-size 0)
       (guest-copy (+ *gd-ctx* gd-off-dir) dir-name n)
       (setq *gd-dir-len* n *gd-ret-lr* (ppu-lr cpu) *gd-ret-thunk* thunk)
       (let* ((sg (+ *gd-ctx* gd-off-stat-get))
              (res (+ *gd-ctx* gd-off-result))
              (ss (+ *gd-ctx* gd-off-stat-set))
              (s (+ (fs-scratch) #x400))
              (dlen (gd-dir-path s))
              (plen (fs-put-literal s dlen "/PARAM.SFO"))
              (sfo-sz (game-read-file-sfo s plen *data-sfo* sfo-max-size))
              (is-new (if (= sfo-sz 0) cell_gamedata_isnewdata_yes cell_gamedata_isnewdata_no)))
         (setq *gd-is-new* is-new)
         (guest-set cell-gamedata-stat-get hdd-free-size-kb sg game-hdd-free-kb)
         (guest-set cell-gamedata-stat-get is-new-data sg is-new)
         (let ((ci (+ sg (guest-offset cell-gamedata-stat-get content-info-path)))
               (gd (+ sg (guest-offset cell-gamedata-stat-get game-data-path))))
           (let ((cn (gd-dir-path ci)))
             (mem-write 8 (+ ci cn) 0))
           (let ((gn (gd-dir-path gd)))
             (mem-write 8 (+ gd (fs-put-literal gd gn "/USRDIR")) 0)))
         (guest-set cell-gamedata-stat-get size-kb sg
                    (if (= is-new cell_gamedata_isnewdata_yes) 0 (wrap 32 cell_gamedata_sizekb_notcalc)))
         (guest-set cell-gamedata-stat-get sys-size-kb sg 0)
         (let ((t0 (host-fs-mtime s dlen)))
           (when (>= t0 0)
             (guest-set cell-gamedata-stat-get atime sg t0)
             (guest-set cell-gamedata-stat-get mtime sg t0)
             (guest-set cell-gamedata-stat-get ctime sg t0)))
         (when (= is-new cell_gamedata_isnewdata_no)
           (lib:psf-copy-string *data-sfo* (lib:psf-entry-bounded *data-sfo* sfo-sz "TITLE")
                                (+ sg (guest-offset cell-gamedata-stat-get title)) 128)
           (lib:psf-copy-string *data-sfo* (lib:psf-entry-bounded *data-sfo* sfo-sz "TITLE_ID")
                                (+ sg (guest-offset cell-gamedata-stat-get title-id)) 10)
           (lib:psf-copy-string *data-sfo* (lib:psf-entry-bounded *data-sfo* sfo-sz "VERSION")
                                (+ sg (guest-offset cell-gamedata-stat-get data-version)) 6)
           (let ((a (lib:psf-entry-bounded *data-sfo* sfo-sz "ATTRIBUTE"))
                 (p (lib:psf-entry-bounded *data-sfo* sfo-sz "PARENTAL_LEVEL")))
             (when (/= a 0) (guest-set cell-gamedata-stat-get attribute sg (lib:psf-int *data-sfo* a)))
             (when (/= p 0) (guest-set cell-gamedata-stat-get parental-level sg (lib:psf-int *data-sfo* p)))))
         (setq *gd-stage* 1)
         (hle-tail-call cpu func-stat thunk res sg ss))))))

(defhle "cellSysutil" "cellGameDataCheckCreate"
    ((version u32) (dir-name u32) (err-dialog u32) (func-stat u32) (container u32))
  (:returns void)
  (declare (ignore version err-dialog container))
  (gd-check-create cpu (hle-thunk-address (hle-index "cellSysutil" "cellGameDataCheckCreate")) dir-name func-stat))

(defhle "cellSysutil" "cellGameDataCheckCreate2"
    ((version u32) (dir-name u32) (err-dialog u32) (func-stat u32) (container u32))
  (:returns void)
  (declare (ignore version err-dialog container))
  (gd-check-create cpu (hle-thunk-address (hle-index "cellSysutil" "cellGameDataCheckCreate2")) dir-name func-stat))
