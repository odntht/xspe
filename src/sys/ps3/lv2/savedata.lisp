;;;; savedata.lisp - cellSaveData: list, auto and delete operations over host directories.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Save data of user 00000001 lives in /dev_hdd0/home/00000001/savedata/
;;;; <dirName>/ (below the host's sandbox root): the game's files and a
;;;; PARAM.SFO (TITLE, SUB_TITLE, DETAIL, SAVEDATA_DIRECTORY,
;;;; SAVEDATA_LIST_PARAM, ATTRIBUTE, PARENTAL_LEVEL, CATEGORY "SD").
;;;;
;;;; An operation is a dialogue with the game's callbacks: funcList (list
;;;; operations) sees the saves matching the game's prefixes, or funcFixed
;;;; (the fixed and list-auto operations) sees them and names the save itself
;;;; in fixedSet, which no dialog confirms; funcStat sees
;;;; the chosen save and may set its parameters, funcFile is called until
;;;; it finishes, each time naming one file to read, write or delete;
;;;; funcDone ends a delete. Each callback is a guest call: the HLE function
;;;; tail-calls it with its own thunk as the return address, so the
;;;; callback's return enters the function again, which goes on from the
;;;; stage it recorded (SD-STAGE), as cellSysutilCheckCallback does.
;;;;
;;;; The User calls (cellSaveDataUserAutoLoad and so on) are the same operations for a user the game names: 0, the
;;;; current one, or an id. There is one user here, 1: another's id is CELL_SAVEDATA_ERROR_NOUSER, one past 99999999
;;;; CELL_SAVEDATA_ERROR_PARAM (RPCS3's cellSaveData.cpp [RPCS3], facts only).
;;;;
;;;; There is no dialog: where the PS3 lets the user pick from the list,
;;;; the focused entry is taken (the new-data entry when the focus is on
;;;; it); an empty choice is a cancel (CELL_CANCEL). Writes go to the host
;;;; at once (the PS3 commits a save atomically at the end; TODO), and
;;;; secure files are plain files.

(in-package :sys.ps3.lv2)

(defconstant cell_savedata_error_cbresult #x8002B401)
(defconstant cell_savedata_error_access_error #x8002B402)
(defconstant cell_savedata_error_internal #x8002B403)
(defconstant cell_savedata_error_param #x8002B404)
(defconstant cell_savedata_error_nospace #x8002B405)
(defconstant cell_savedata_error_broken #x8002B406)
(defconstant cell_savedata_error_failure #x8002B407)
(defconstant cell_savedata_error_busy #x8002B408)
(defconstant cell_savedata_error_nouser #x8002B409)
(defconstant cell_savedata_error_sizeover #x8002B40A)
(defconstant cell_savedata_error_nodata #x8002B40B)
(defconstant cell_sysutil_userid_current 0)
(defconstant cell_sysutil_userid_max 99999999)
(defconstant sd-user 1)                 ; the console's one user, whose directory SD-BASE-PATH names
(defconstant cell_cancel 1)

(defconstant cell_savedata_cbresult_ok_last_noconfirm 2)
(defconstant cell_savedata_cbresult_ok_last 1)
(defconstant cell_savedata_cbresult_ok_next 0)
(defconstant cell_savedata_cbresult_err_invalid -5)

(defconstant cell_savedata_focuspos_dirname 0)
(defconstant cell_savedata_focuspos_listhead 1)
(defconstant cell_savedata_focuspos_listtail 2)
(defconstant cell_savedata_focuspos_latest 3)
(defconstant cell_savedata_focuspos_oldest 4)
(defconstant cell_savedata_focuspos_newdata 5)
(defconstant cell_savedata_iconpos_tail 1)
(defconstant cell_savedata_sorttype_modifiedtime 0)
(defconstant cell_savedata_sortorder_ascent 1)

(defconstant cell_savedata_fileop_read 0)
(defconstant cell_savedata_fileop_write 1)
(defconstant cell_savedata_fileop_delete 2)
(defconstant cell_savedata_fileop_write_notrunc 3)
(defconstant cell_savedata_filetype_securefile 0)
(defconstant cell_savedata_filetype_normalfile 1)
(defconstant cell_savedata_filetype_content_icon0 2)
(defconstant cell_savedata_filetype_content_icon1 3)
(defconstant cell_savedata_filetype_content_pic1 4)
(defconstant cell_savedata_filetype_content_snd0 5)
(defconstant cell_savedata_recreate_mask #xFFFEFFFF)

(defconstant cell_savedata_dirname_size 32)
(defconstant cell_savedata_filename_size 13)
(defconstant cell_savedata_prefix_size 256)
(defconstant cell_savedata_listitem_max 2048)
(defconstant savedata-sys-size-kb 35)

;; the operations (the PS3's numbering)
(defconstant sd-op-auto-save 0)
(defconstant sd-op-auto-load 1)
(defconstant sd-op-list-auto-save 2)
(defconstant sd-op-list-auto-load 3)
(defconstant sd-op-list-save 4)
(defconstant sd-op-list-load 5)
(defconstant sd-op-fixed-save 6)
(defconstant sd-op-fixed-load 7)
(defconstant sd-op-list-delete 13)
(defconstant sd-op-fixed-delete 14)

(defun sd-fixed-op-p (op)
  "the operations whose save funcFixed names"
  (declare (type (unsigned-byte 32) op))
  (or (= op sd-op-list-auto-save) (= op sd-op-list-auto-load) (= op sd-op-fixed-save) (= op sd-op-fixed-load)
      (= op sd-op-fixed-delete)))

(defun sd-delete-op-p (op)
  (declare (type (unsigned-byte 32) op))
  (or (= op sd-op-list-delete) (= op sd-op-fixed-delete)))

(defconstant cell_savedata_option_none 0)
(defconstant cell_savedata_option_noconfirm 1)

;;; ---- guest structures -------------------------------------------------------------

(define-guest-struct sd-set-list (sort-type u32) (sort-order u32) (dir-name-prefix u32) (reserved u32))
(define-guest-struct sd-set-buf
  (dir-list-max u32) (file-list-max u32) (reserved u32 6) (buf-size u32) (buf u32))
(define-guest-struct sd-cb-result
  (result s32) (progress-bar-inc u32) (err-need-size-kb s32) (invalid-msg u32) (userdata u32))
(define-guest-struct sd-list-get (dir-num u32) (dir-list-num u32) (dir-list u32) (reserved u8 64))
(define-guest-struct sd-dir-list (dir-name u8 32) (list-param u8 8) (reserved u8 8))
(define-guest-struct sd-list-set
  (focus-position u32) (focus-dir-name u32) (fixed-list-num u32) (fixed-list u32) (new-data u32)
  (reserved u32))
(define-guest-struct sd-list-new-data (icon-position u32) (dir-name u32) (icon u32) (reserved u32))
(define-guest-struct sd-fixed-set (dir-name u32) (new-icon u32) (option u32))
(define-guest-struct sd-sys-param
  (title u8 128) (sub-title u8 128) (detail u8 1024) (attribute u32) (parental-level u32)
  (list-param u8 8) (reserved u8 256))
(define-guest-struct sd-stat-get
  (hdd-free-size-kb s32) (is-new-data u32) (atime s64) (mtime s64) (ctime s64) (dir-name u8 32)
  (title u8 128) (sub-title u8 128) (detail u8 1024) (attribute u32) (parental-level u32)
  (list-param u8 8) (param-reserved u8 256)
  (bind u32) (size-kb s32) (sys-size-kb s32) (file-num u32) (file-list-num u32) (file-list u32)
  (reserved u8 64))
(define-guest-struct sd-file-stat
  (file-type u32) (reserved1 u8 4) (size u64) (atime s64) (mtime s64) (ctime s64)
  (file-name u8 13) (reserved2 u8 3))
(define-guest-struct sd-stat-set (set-param u32) (re-create-mode u32) (indicator u32))
(define-guest-struct sd-file-get (exc-size u32) (reserved u8 64))
(define-guest-struct sd-file-set
  (file-operation u32) (reserved u32) (file-type u32) (secure-file-id u8 16) (file-name u32)
  (file-offset u32) (file-size u32) (file-buf-size u32) (file-buf u32))
(define-guest-struct sd-done-get
  (exc-result s32) (dir-name u8 32) (size-kb s32) (hdd-free-size-kb s32) (reserved u8 64))

;;; ---- the working area -----------------------------------------------------------------
;;;; One HLE block holds the structures passed to the callbacks, the paths,
;;;; the PARAM.SFO being read or written and the list of saves found.

(defconstant sd-result #x0000)
(defconstant sd-list-get #x0040)
(defconstant sd-list-set #x0100)
(defconstant sd-stat-set #x0140)
(defconstant sd-file-get #x0180)
(defconstant sd-file-set #x0200)
(defconstant sd-done-get #x0240)
(defconstant sd-fixed-set #x02C0)
(defconstant sd-stat-get #x0400)
(defconstant sd-dirname #x0C00)       ; the chosen directory name, NUL-terminated
(defconstant sd-name #x0C40)          ; a name being looked at
(defconstant sd-dir-path #x1000)
(defconstant sd-file-path #x1400)
(defconstant sd-sfo #x2000)
(defconstant sd-sfo-max #x4000)
(defconstant sd-entries #x6000)       ; the saves found: name[32] list-param[8] sub-title[128] mtime
(defconstant sd-entry-size 176)
(defconstant sd-entry-max 128)
(defconstant sd-ctx-size #xC000)

(defconstant sd-stage-idle 0)
(defconstant sd-stage-list 1)
(defconstant sd-stage-stat 2)
(defconstant sd-stage-file 3)
(defconstant sd-stage-done 4)
(defconstant sd-stage-fixed 5)

(declaim (type (unsigned-byte 32) *sd-ctx* *sd-stage* *sd-op* *sd-set-list* *sd-set-buf*
               *sd-func-list* *sd-func-fixed* *sd-func-stat* *sd-func-file* *sd-func-done* *sd-entry-count*
               *sd-is-new* *sd-userdata-flag* *sd-ret-thunk*)
         (type (unsigned-byte 64) *sd-ret-lr*))
(defparameter *sd-ctx* 0)
(defparameter *sd-stage* 0)
(defparameter *sd-op* 0)
(defparameter *sd-set-list* 0)
(defparameter *sd-set-buf* 0)
(defparameter *sd-func-list* 0)
(defparameter *sd-func-fixed* 0)
(defparameter *sd-func-stat* 0)
(defparameter *sd-func-file* 0)
(defparameter *sd-func-done* 0)
(defparameter *sd-entry-count* 0)
(defparameter *sd-is-new* 0)
(defparameter *sd-userdata-flag* 0)   ; 1 for the functions with userdata (sizeKB counts sysSizeKB)
(defparameter *sd-ret-lr* 0)
(defparameter *sd-ret-thunk* 0)       ; the thunk of the function that started the operation

(defun savedata-reset ()
  (setq *sd-ctx* 0 *sd-stage* sd-stage-idle *sd-entry-count* 0))

(defun sd (offset)
  (declare (type (unsigned-byte 32) offset))
  (+ *sd-ctx* offset))

(defun sd-entry (i)
  (declare (type (unsigned-byte 32) i))
  (+ *sd-ctx* sd-entries (* i sd-entry-size)))

;;; ---- names and paths --------------------------------------------------------------

(defun sd-name-char-ok (c)
  (declare (type (unsigned-byte 8) c))
  (or (and (>= c 65) (<= c 90)) (and (>= c 48) (<= c 57)) (= c 45) (= c 95)))

(defun sd-dir-name-ok (ea)
  "T when the NUL-terminated guest string at EA is a valid save directory name"
  (declare (type (unsigned-byte 32) ea))
  (let ((n (guest-strnlen ea cell_savedata_dirname_size)) (ok 1))
    (declare (type (unsigned-byte 1) ok))
    (dotimes (i n) (unless (sd-name-char-ok (mem-read 8 (+ ea i))) (setq ok 0)))
    (and (> n 0) (< n cell_savedata_dirname_size) (= ok 1))))

(defun sd-dir-refused (op new-data ea)
  "say that the save directory name at EA (NEW-DATA 1: listSet's newData's), which SD-DIR-NAME-OK refused,
   refuses operation OP -> CELL_SAVEDATA_ERROR_PARAM"
  (declare (type (unsigned-byte 32) op new-data ea))
  (sd-say-op op)
  (if (= new-data 1) (lib:say-on 0 "newData's dirName") (lib:say-on 0 "dirName"))
  (if (= ea 0)
      (lib:say 0 " is 0: CELL_SAVEDATA_ERROR_PARAM")
      (lib:say 0 " \"" (text ea (guest-strnlen ea cell_savedata_dirname_size))
               "\" is not a save directory's name (1 to 31 of A-Z, 0-9, - and _): CELL_SAVEDATA_ERROR_PARAM"))
  cell_savedata_error_param)

(defun sd-base-path (dst)
  "/dev_hdd0/home/00000001/savedata at DST -> its length"
  (declare (type (unsigned-byte 32) dst))
  (fs-put-literal dst 0 "/dev_hdd0/home/00000001/savedata"))

(defun sd-save-path (dst name)
  "the directory of the save NAME (a NUL-terminated guest string) at DST -> its length"
  (declare (type (unsigned-byte 32) dst name))
  (let ((n (fs-put-literal dst (sd-base-path dst) "/")))
    (fs-put-string dst n name cell_savedata_dirname_size)))

(defun sd-file-path-of (name nlen)
  "the path of file NAME (NLEN bytes) of the chosen save, at SD-FILE-PATH -> its length"
  (declare (type (unsigned-byte 32) name nlen))
  (let* ((dst (sd sd-file-path))
         (n (fs-put-literal dst (sd-save-path dst (sd sd-dirname)) "/")))
    (guest-copy (+ dst n) name nlen)
    (+ n nlen)))

(defun sd-make-dirs ()
  "create the directories down to the chosen save's -> 0 or a host error"
  (let* ((p (sd sd-dir-path))
         (r 0))
    (declare (type (signed-byte 32) r))
    (host-fs-mkdir p (fs-put-literal p 0 "/dev_hdd0/home"))
    (host-fs-mkdir p (fs-put-literal p 0 "/dev_hdd0/home/00000001"))
    (host-fs-mkdir p (sd-base-path p))
    (setq r (host-fs-mkdir p (sd-save-path p (sd sd-dirname))))
    (if (= r host-fs-eexist) 0 r)))

(defun sd-read-param (name)
  "read PARAM.SFO of the save NAME into SD-SFO -> its size, 0 when absent"
  (declare (type (unsigned-byte 32) name))
  (let* ((p (sd sd-file-path))
         (n (fs-put-literal p (sd-save-path p name) "/PARAM.SFO")))
    (game-read-file-sfo p n (sd sd-sfo) sd-sfo-max)))

(defun sd-write-param (param)
  "write PARAM.SFO of the chosen save from the CellSaveDataSystemFileParam at
   PARAM -> 0 or a host error"
  (declare (type (unsigned-byte 32) param))
  (let* ((cat (sd sd-name))
         (size (progn
                 (guest-write-literal cat "SD")
                 (sfo-build (sd sd-sfo)
                   ("ATTRIBUTE" :int (guest-ref sd-sys-param attribute param))
                   ("CATEGORY" :str cat 4)
                   ("DETAIL" :str (+ param (guest-offset sd-sys-param detail)) 1024)
                   ("PARENTAL_LEVEL" :int (guest-ref sd-sys-param parental-level param))
                   ("SAVEDATA_DIRECTORY" :str (sd sd-dirname) 64)
                   ("SAVEDATA_LIST_PARAM" :str (+ param (guest-offset sd-sys-param list-param)) 9)
                   ("SUB_TITLE" :str (+ param (guest-offset sd-sys-param sub-title)) 128)
                   ("TITLE" :str (+ param (guest-offset sd-sys-param title)) 128))))
         (p (sd sd-file-path))
         (n (fs-put-literal p (sd-save-path p (sd sd-dirname)) "/PARAM.SFO"))
         (h (host-fs-open p n (logior cell_fs_o_wronly cell_fs_o_creat cell_fs_o_trunc))))
    (if (< h 0)
        h
        (let ((w (host-fs-write h (sd sd-sfo) size)))
          (host-fs-close h)
          (if (< w 0) -5 0)))))

;;; ---- calling the game back --------------------------------------------------------------

;; continue in the callback at OPD with ARGS; its return re-enters the
;; function that started the operation (through its thunk)
(defmacro sd-callback (cpu opd &rest args)
  `(hle-tail-call ,cpu ,opd *sd-ret-thunk* ,@args))

(defun sd-finish (cpu code)
  "end the operation: return CODE to the game"
  (declare (type ppu cpu) (type (unsigned-byte 32) code))
  (setq *sd-stage* sd-stage-idle)
  (setf (ppu-npc cpu) *sd-ret-lr*
        (hle-gpr cpu 3) (wrap 64 (sext 32 code))))

;;; What a refusal with CELL_SAVEDATA_ERROR_PARAM says: the operation, then the check that failed
;;; with the values it read, so a game's stop there names its cause.

(defun sd-say-op (op)
  "start a line about operation OP"
  (declare (type (unsigned-byte 32) op))
  (lib:say-on 0 "savedata: ")
  (cond ((= op sd-op-auto-save) (lib:say-on 0 "the auto save: "))
        ((= op sd-op-auto-load) (lib:say-on 0 "the auto load: "))
        ((= op sd-op-list-save) (lib:say-on 0 "the list save: "))
        ((= op sd-op-list-load) (lib:say-on 0 "the list load: "))
        ((= op sd-op-list-auto-save) (lib:say-on 0 "the list auto save: "))
        ((= op sd-op-list-auto-load) (lib:say-on 0 "the list auto load: "))
        ((= op sd-op-fixed-save) (lib:say-on 0 "the fixed save: "))
        ((= op sd-op-fixed-load) (lib:say-on 0 "the fixed load: "))
        ((= op sd-op-fixed-delete) (lib:say-on 0 "the fixed delete: "))
        (t (lib:say-on 0 "the list delete: ")))
  nil)

;; (sd-param op item...): say why operation OP is refused, ITEMs naming the values checked ->
;; CELL_SAVEDATA_ERROR_PARAM
(defmacro sd-param (op &rest items)
  `(progn (sd-say-op ,op) (lib:say 0 ,@items ": CELL_SAVEDATA_ERROR_PARAM") cell_savedata_error_param))

(defun sd-cb-error (code)
  "the operation's result for a callback's result CODE other than the answers its stage takes"
  (declare (type (signed-byte 32) code))
  (if (and (>= code cell_savedata_cbresult_err_invalid) (<= code 0))
      cell_savedata_error_cbresult
      (progn
        (sd-say-op *sd-op*)
        (case *sd-stage*
          (1 (lib:say-on 0 "funcList"))
          (2 (lib:say-on 0 "funcStat"))
          (3 (lib:say-on 0 "funcFile"))
          (5 (lib:say-on 0 "funcFixed"))
          (t (lib:say-on 0 "funcDone")))
        (lib:say 0 " answered " (dec code) ", none of 0 to 2 (OK_NEXT, OK_LAST, OK_LAST_NOCONFIRM) and the "
                 "errors -1 to -5: CELL_SAVEDATA_ERROR_PARAM")
        cell_savedata_error_param)))

(defun sd-result ()
  (guest-ref sd-cb-result result (sd sd-result)))

(defun sd-clear-result ()
  (guest-fill (sd sd-result) (guest-offset sd-cb-result userdata) 0))

;;; ---- the list ---------------------------------------------------------------------------

(defun sd-prefix-match (name prefix)
  "T when the NUL-terminated NAME starts with one of the '|'-separated
   prefixes of the guest string PREFIX"
  (declare (type (unsigned-byte 32) name prefix))
  (let ((plen (guest-strnlen prefix cell_savedata_prefix_size))
        (start 0) (found 0))
    (declare (type (unsigned-byte 32) start) (type (unsigned-byte 1) found))
    (dotimes (i (+ plen 1))
      (when (or (= i plen) (= (mem-read 8 (+ prefix i)) 124))   ; '|'
        (let ((ok (if (> i start) 1 0)))
          (declare (type (unsigned-byte 1) ok))
          (dotimes (j (- i start))
            (when (/= (mem-read 8 (+ name j)) (mem-read 8 (+ prefix start j))) (setq ok 0)))
          (when (= ok 1) (setq found 1)))
        (setq start (+ i 1))))
    (= found 1)))

(defun sd-entry-less (a b)
  "the sort order of the list (ascending) between entries A and B"
  (declare (type (unsigned-byte 32) a b))
  (let* ((ea (sd-entry a)) (eb (sd-entry b))
         (ta (sext 64 (mem-read 64 (+ ea 168)))) (tb (sext 64 (mem-read 64 (+ eb 168))))
         (cmp 0))
    (declare (type (signed-byte 32) cmp))
    ;; sub-titles compared bytewise
    (let ((i 0))
      (declare (type (unsigned-byte 32) i))
      (loop while (and (= cmp 0) (< i 128)) do
        (let ((x (mem-read 8 (+ ea 40 i))) (y (mem-read 8 (+ eb 40 i))))
          (cond ((< x y) (setq cmp -1))
                ((> x y) (setq cmp 1))
                ((= x 0) (setq i 128))))
        (setq i (+ i 1))))
    (if (= (guest-ref sd-set-list sort-type *sd-set-list*) cell_savedata_sorttype_modifiedtime)
        (or (< ta tb) (and (= ta tb) (< cmp 0)))
        (or (< cmp 0) (and (= cmp 0) (< ta tb))))))

(defun sd-swap-entries (a b)
  (declare (type (unsigned-byte 32) a b))
  (let ((tmp (sd-entry sd-entry-max)))
    (guest-copy tmp (sd-entry a) sd-entry-size)
    (guest-copy (sd-entry a) (sd-entry b) sd-entry-size)
    (guest-copy (sd-entry b) tmp sd-entry-size)))

(defun sd-sort-entries ()
  (let ((ascent (= (guest-ref sd-set-list sort-order *sd-set-list*) cell_savedata_sortorder_ascent)))
    (dotimes (i *sd-entry-count*)
      (let ((j i))
        (declare (type (unsigned-byte 32) j))
        (loop while (and (> j 0)
                         (if ascent (sd-entry-less j (- j 1)) (sd-entry-less (- j 1) j)))
              do (sd-swap-entries j (- j 1))
                 (setq j (- j 1)))))))

(defun sd-build-list ()
  "find the saves matching the list's prefixes: fill the entries and listGet"
  (let* ((base (sd sd-dir-path)) (blen (sd-base-path base))
         (name (sd sd-name)) (buf (guest-ref sd-set-buf buf *sd-set-buf*))
         (prefix (guest-ref sd-set-list dir-name-prefix *sd-set-list*))
         (all (and (= (mem-read 8 prefix) 0) (= *sd-op* sd-op-list-load)))
         (lg (sd sd-list-get)) (i 0))
    (declare (type (unsigned-byte 32) i))
    (guest-set sd-list-get dir-list lg buf)
    (setq *sd-entry-count* 0)
    (loop
      (let ((r (host-fs-dirent base blen i name (- cell_savedata_dirname_size 1))))
        (when (< r 0) (return))
        (setq i (+ i 1))
        (mem-write 8 (+ name (logand r #xFF)) 0)
        (when (and (logtest r host-fs-dirent-dir) (sd-dir-name-ok name)
                   (or all (sd-prefix-match name prefix)))
          (when (= (guest-ref sd-list-get dir-num lg) 0)
            (guest-fill buf (guest-ref sd-set-buf buf-size *sd-set-buf*) 0))
          (guest-set sd-list-get dir-num lg (+ (guest-ref sd-list-get dir-num lg) 1))
          (when (and (< *sd-entry-count* (guest-ref sd-set-buf dir-list-max *sd-set-buf*))
                     (< *sd-entry-count* sd-entry-max)
                     (> (sd-read-param name) 0))
            (let ((e (sd-entry *sd-entry-count*)) (sfo (sd sd-sfo)))
              (guest-fill e sd-entry-size 0)
              (guest-copy e name (guest-strnlen name cell_savedata_dirname_size))
              (lib:psf-copy-string sfo (lib:psf-entry-bounded sfo sd-sfo-max "SAVEDATA_LIST_PARAM") (+ e 32) 8)
              (lib:psf-copy-string sfo (lib:psf-entry-bounded sfo sd-sfo-max "SUB_TITLE") (+ e 40) 128)
              (let* ((p (sd sd-file-path)) (t0 (host-fs-mtime p (sd-save-path p name))))
                (mem-write 64 (+ e 168) (wrap 64 (max 0 t0))))
              (setq *sd-entry-count* (+ *sd-entry-count* 1)))))))
    (guest-set sd-list-get dir-list-num lg *sd-entry-count*)
    (sd-sort-entries)
    (dotimes (k *sd-entry-count*)
      (let ((d (+ buf (* k (guest-sizeof sd-dir-list)))))
        (guest-copy d (sd-entry k) 32)
        (guest-copy (+ d 32) (+ (sd-entry k) 32) 8)))))

(defun sd-entry-named (name)
  "the index of the entry called NAME (a guest string), or -1"
  (declare (type (unsigned-byte 32) name))
  (let ((found -1))
    (declare (type (signed-byte 32) found))
    (dotimes (i *sd-entry-count*)
      (let ((e (sd-entry i)) (same 1) (j 0))
        (declare (type (unsigned-byte 1) same) (type (unsigned-byte 32) j))
        (loop while (and (= same 1) (< j cell_savedata_dirname_size)) do
          (let ((x (mem-read 8 (+ e j))))
            (cond ((/= x (mem-read 8 (+ name j))) (setq same 0))
                  ((= x 0) (setq j cell_savedata_dirname_size))))
          (setq j (+ j 1)))
        (when (and (= same 1) (< found 0)) (setq found i))))
    found))

(defun sd-keep-fixed-list (ls)
  "keep the entries the game listed in listSet's fixedList, in their order"
  (declare (type (unsigned-byte 32) ls))
  (let ((n (guest-ref sd-list-set fixed-list-num ls))
        (fl (guest-ref sd-list-set fixed-list ls))
        (kept 0))
    (declare (type (unsigned-byte 32) kept))
    (dotimes (i *sd-entry-count*)
      (let ((listed 0) (e (sd-entry i)))
        (declare (type (unsigned-byte 1) listed))
        (dotimes (k n)
          (let ((d (+ fl (* k (guest-sizeof sd-dir-list)))) (same 1) (j 0))
            (declare (type (unsigned-byte 1) same) (type (unsigned-byte 32) j))
            (loop while (and (= same 1) (< j cell_savedata_dirname_size)) do
              (let ((x (mem-read 8 (+ e j))))
                (cond ((/= x (mem-read 8 (+ d j))) (setq same 0))
                      ((= x 0) (setq j cell_savedata_dirname_size))))
              (setq j (+ j 1)))
            (when (= same 1) (setq listed 1))))
        (when (= listed 1)
          (when (/= kept i) (guest-copy (sd-entry kept) e sd-entry-size))
          (setq kept (+ kept 1)))))
    (setq *sd-entry-count* kept)))

(defun sd-focus (ls)
  "the entry the user would confirm: an index, *SD-ENTRY-COUNT* or -2 for
   the new data, -1 for none"
  (declare (type (unsigned-byte 32) ls))
  (let ((n *sd-entry-count*) (nd (guest-ref sd-list-set new-data ls)))
    (case (guest-ref sd-list-set focus-position ls)
      (0 (let ((f (guest-ref sd-list-set focus-dir-name ls)))
           (if (= f 0) -1 (sd-entry-named f))))
      ((1 3) (if (= n 0) -1 0))          ; TODO: LATEST/OLDEST by time
      ((2 4) (if (= n 0) -1 (- n 1)))
      (5 (cond ((/= nd 0) -2)
               ((= n 0) -1)
               (t 0)))
      (otherwise -3))))

;;; ---- the steps ------------------------------------------------------------------------

(defun sd-file-type (name len)
  "the file type of a save file called NAME (LEN bytes)"
  (declare (type (unsigned-byte 32) name len))
  (cond ((and (= len 9) (guest-bytes= name "ICON0.PNG")) cell_savedata_filetype_content_icon0)
        ((and (= len 9) (guest-bytes= name "ICON1.PAM")) cell_savedata_filetype_content_icon1)
        ((and (= len 8) (guest-bytes= name "PIC1.PNG")) cell_savedata_filetype_content_pic1)
        ((and (= len 8) (guest-bytes= name "SND0.AT3")) cell_savedata_filetype_content_snd0)
        (t cell_savedata_filetype_normalfile)))

(defun sd-system-file (name len)
  (declare (type (unsigned-byte 32) name len))
  (and (= len 9) (or (guest-bytes= name "PARAM.SFO") (guest-bytes= name "PARAM.PFD"))))

(defun sd-stat (cpu)
  "fill statGet for the chosen save and call funcStat"
  (declare (type ppu cpu))
  (let* ((sg (sd sd-stat-get)) (sfo (sd sd-sfo))
         (size (sd-read-param (sd sd-dirname)))
         (dir (sd sd-dir-path)) (dlen (sd-save-path dir (sd sd-dirname)))
         (buf (guest-ref sd-set-buf buf *sd-set-buf*))
         (list-max (guest-ref sd-set-buf file-list-max *sd-set-buf*))
         (name (sd sd-name)) (bytes 0) (i 0))
    (declare (type (unsigned-byte 64) bytes) (type (unsigned-byte 32) i))
    (setq *sd-is-new* (if (= size 0) 1 0))
    (guest-fill sg (guest-sizeof sd-stat-get) 0)
    (guest-set sd-stat-get hdd-free-size-kb sg game-hdd-free-kb)
    (guest-set sd-stat-get is-new-data sg *sd-is-new*)
    (let ((t0 (host-fs-mtime dir dlen)))
      (when (>= t0 0)
        (guest-set sd-stat-get atime sg t0)
        (guest-set sd-stat-get mtime sg t0)
        (guest-set sd-stat-get ctime sg t0)))
    (guest-copy (+ sg (guest-offset sd-stat-get dir-name)) (sd sd-dirname) cell_savedata_dirname_size)
    (when (= *sd-is-new* 0)
      (lib:psf-copy-string sfo (lib:psf-entry-bounded sfo size "TITLE") (+ sg (guest-offset sd-stat-get title)) 128)
      (lib:psf-copy-string sfo (lib:psf-entry-bounded sfo size "SUB_TITLE") (+ sg (guest-offset sd-stat-get sub-title)) 128)
      (lib:psf-copy-string sfo (lib:psf-entry-bounded sfo size "DETAIL") (+ sg (guest-offset sd-stat-get detail)) 1024)
      (lib:psf-copy-string sfo (lib:psf-entry-bounded sfo size "SAVEDATA_LIST_PARAM") (+ sg (guest-offset sd-stat-get list-param)) 8)
      (let ((a (lib:psf-entry-bounded sfo size "ATTRIBUTE")) (p (lib:psf-entry-bounded sfo size "PARENTAL_LEVEL")))
        (when (/= a 0) (guest-set sd-stat-get attribute sg (lib:psf-int sfo a)))
        (when (/= p 0) (guest-set sd-stat-get parental-level sg (lib:psf-int sfo p))))
      (guest-fill buf (guest-ref sd-set-buf buf-size *sd-set-buf*) 0))
    (guest-set sd-stat-get file-list sg buf)
    ;; the files, in name order
    (loop
      (let ((r (host-fs-dirent dir dlen i name 255)))
        (when (< r 0) (return))
        (setq i (+ i 1))
        (let ((len (logand r #xFF)))
          (unless (or (logtest r host-fs-dirent-dir) (sd-system-file name len) (> len 12))
            (let* ((fp (sd sd-file-path))
                   (flen (+ (fs-put-literal fp dlen "/") len))
                   (fsize (progn (guest-copy fp dir dlen)
                                 (guest-copy (+ fp dlen 1) name len)
                                 (max 0 (host-fs-stat fp flen))))
                   (n (guest-ref sd-stat-get file-num sg)))
              (guest-set sd-stat-get file-num sg (+ n 1))
              (setq bytes (+ bytes (* 1024 (ceiling fsize 1024))))
              (when (< (guest-ref sd-stat-get file-list-num sg) list-max)
                (let ((fs (+ buf (* (guest-ref sd-stat-get file-list-num sg) (guest-sizeof sd-file-stat))))
                      (t0 (max 0 (host-fs-mtime fp flen))))
                  (guest-set sd-stat-get file-list-num sg (+ (guest-ref sd-stat-get file-list-num sg) 1))
                  (guest-set sd-file-stat file-type fs (sd-file-type name len))
                  (guest-set sd-file-stat size fs fsize)
                  (guest-set sd-file-stat atime fs t0)
                  (guest-set sd-file-stat mtime fs t0)
                  (guest-set sd-file-stat ctime fs t0)
                  (guest-copy (+ fs (guest-offset sd-file-stat file-name)) name len))))))))
    (guest-set sd-stat-get sys-size-kb sg savedata-sys-size-kb)
    (guest-set sd-stat-get size-kb sg
               (if (= *sd-is-new* 1)
                   0
                   (wrap 32 (+ (floor bytes 1024) (if (= *sd-userdata-flag* 1) savedata-sys-size-kb 0)))))
    (sd-clear-result)
    (guest-fill (sd sd-stat-set) (guest-sizeof sd-stat-set) 0)
    (setq *sd-stage* sd-stage-stat)
    (sd-callback cpu *sd-func-stat* (sd sd-result) sg (sd sd-stat-set))))

(defun sd-call-file (cpu)
  (declare (type ppu cpu))
  (guest-fill (sd sd-file-set) (guest-sizeof sd-file-set) 0)
  (guest-fill (+ (sd sd-file-get) 4) 64 0)
  (sd-clear-result)
  (setq *sd-stage* sd-stage-file)
  (sd-callback cpu *sd-func-file* (sd sd-result) (sd sd-file-get) (sd sd-file-set)))

(defun sd-after-stat (cpu)
  (declare (type ppu cpu))
  (let ((r (sd-result)) (ss (sd sd-stat-set)))
    (cond
      ((or (= r cell_savedata_cbresult_ok_last) (= r cell_savedata_cbresult_ok_last_noconfirm))
       (sd-finish cpu cell_ok))
      ((/= r cell_savedata_cbresult_ok_next) (sd-finish cpu (sd-cb-error r)))
      (t
       (let* ((param (guest-ref sd-stat-set set-param ss)) (given (guest-ref sd-stat-set re-create-mode ss))
              (mode (logand given cell_savedata_recreate_mask)))
         (cond
           ((and (/= param 0) (> (guest-ref sd-sys-param attribute param) 1))
            (sd-finish cpu (sd-param *sd-op* "setParam's attribute " (udec (guest-ref sd-sys-param attribute param))
                                     " is none of 0 and 1")))
           ((and (/= param 0) (> (guest-ref sd-sys-param parental-level param) 11))
            (sd-finish cpu (sd-param *sd-op* "setParam's parental level "
                                     (udec (guest-ref sd-sys-param parental-level param)) " is past 11")))
           ((and (= param 0) (= *sd-is-new* 1))
            (sd-finish cpu (sd-param *sd-op* "funcStat gave setParam 0 for a new save, which is made from it")))
           ((and (= param 0) (>= mode 2))
            (sd-finish cpu (sd-param *sd-op* "funcStat gave setParam 0 with reCreateMode " (hex given 8)
                                     ", which makes the save again from it")))
           ((> mode 3)
            (sd-finish cpu (sd-param *sd-op* "reCreateMode " (hex given 8) " is none of 0 to 3 (bit 16 aside)")))
           (t
            ;; TODO: RECREATE_YES deletes the save's files first
            (when (/= param 0)
              (when (or (/= (sd-make-dirs) 0) (/= (sd-write-param param) 0))
                (sd-finish cpu cell_savedata_error_access_error)
                (return-from sd-after-stat nil)))
            (guest-set sd-file-get exc-size (sd sd-file-get) 0)
            (sd-call-file cpu))))))))

(defun sd-file-op (fset)
  "carry out the file operation of fileSet at FSET -> CELL_OK or an error"
  (declare (type (unsigned-byte 32) fset))
  (let* ((type (guest-ref sd-file-set file-type fset))
         (op (guest-ref sd-file-set file-operation fset))
         (fname (guest-ref sd-file-set file-name fset))
         (fg (sd sd-file-get))
         (name (sd sd-name)) (len 0))
    (declare (type (unsigned-byte 32) len))
    ;; the file's name
    (cond
      ((or (= type cell_savedata_filetype_securefile) (= type cell_savedata_filetype_normalfile))
       (when (= fname 0)
         (return-from sd-file-op (sd-param *sd-op* "fileSet's fileName is 0 for a file of type " (udec type))))
       (setq len (guest-strnlen fname cell_savedata_filename_size))
       (when (= len 0) (return-from sd-file-op (sd-param *sd-op* "fileSet's fileName is empty")))
       (when (>= len cell_savedata_filename_size)
         (return-from sd-file-op (sd-param *sd-op* "fileSet's fileName \"" (text fname len)
                                           "...\" is longer than 12 bytes")))
       (when (sd-system-file fname len)
         (return-from sd-file-op (sd-param *sd-op* "fileSet's fileName \"" (text fname len)
                                           "\" is the system's own file")))
       (dotimes (i len)
         (when (= (mem-read 8 (+ fname i)) ascii-slash)
           (return-from sd-file-op (sd-param *sd-op* "fileSet's fileName \"" (text fname len) "\" has a /"))))
       (guest-copy name fname len))
      ((= type cell_savedata_filetype_content_icon0) (setq len (fs-put-literal name 0 "ICON0.PNG")))
      ((= type cell_savedata_filetype_content_icon1) (setq len (fs-put-literal name 0 "ICON1.PAM")))
      ((= type cell_savedata_filetype_content_pic1) (setq len (fs-put-literal name 0 "PIC1.PNG")))
      ((= type cell_savedata_filetype_content_snd0) (setq len (fs-put-literal name 0 "SND0.AT3")))
      (t (return-from sd-file-op (sd-param *sd-op* "fileSet's fileType " (udec type) " is none of 0 to 5"))))
    (let* ((plen (sd-file-path-of name len)) (path (sd sd-file-path))
           (off (guest-ref sd-file-set file-offset fset))
           (size (guest-ref sd-file-set file-size fset))
           (buf (guest-ref sd-file-set file-buf fset))
           (bufsize (guest-ref sd-file-set file-buf-size fset)))
      (when (and (/= op cell_savedata_fileop_delete) (< bufsize size))
        (return-from sd-file-op (sd-param *sd-op* "fileSet's fileBufSize " (udec bufsize) " is below its fileSize "
                                          (udec size))))
      (when (and (/= op cell_savedata_fileop_delete) (= buf 0) (/= bufsize 0))
        (return-from sd-file-op (sd-param *sd-op* "fileSet's fileBuf is 0 with fileBufSize " (udec bufsize))))
      (case op
        (0 ; read
         (let ((h (host-fs-open path plen cell_fs_o_rdonly)))
           (when (< h 0) (return-from sd-file-op cell_savedata_error_failure))
           (let ((fsize (host-fs-size h)))
             (cond ((<= fsize off) (host-fs-close h) cell_savedata_error_failure)
                   (t (host-fs-seek h off 0)
                      (let ((n (host-fs-read h buf size)))
                        (host-fs-close h)
                        (guest-set sd-file-get exc-size fg (wrap 32 (max 0 n)))
                        cell_ok))))))
        ((1 3) ; write, write without truncating
         (let ((h (host-fs-open path plen (logior cell_fs_o_wronly cell_fs_o_creat))))
           (when (< h 0) (return-from sd-file-op cell_savedata_error_access_error))
           (host-fs-seek h off 0)
           (let ((n (host-fs-write h buf size)))
             ;; WRITE ends the file after the data written
             (when (and (= op cell_savedata_fileop_write) (>= n 0))
               (host-fs-ftruncate h (+ off n)))
             (host-fs-close h)
             (guest-set sd-file-get exc-size fg (wrap 32 (max 0 n)))
             cell_ok)))
        (2 ; delete
         (guest-set sd-file-get exc-size fg 0)
         (if (< (host-fs-unlink path plen) 0) cell_savedata_error_failure cell_ok))
        (otherwise (sd-param *sd-op* "fileSet's fileOperation " (udec op) " is none of 0 to 3"))))))

(defun sd-after-file (cpu)
  (declare (type ppu cpu))
  (let ((r (sd-result)))
    (cond
      ((or (= r cell_savedata_cbresult_ok_last) (= r cell_savedata_cbresult_ok_last_noconfirm))
       (sd-finish cpu cell_ok))
      ((/= r cell_savedata_cbresult_ok_next) (sd-finish cpu (sd-cb-error r)))
      (t
       (let ((e (sd-file-op (sd sd-file-set))))
         (if (/= e cell_ok)
             (sd-finish cpu e)
             (sd-call-file cpu)))))))

(defun sd-delete-chosen ()
  "delete the chosen save's files and directory; fill doneGet"
  (let* ((dg (sd sd-done-get)) (dir (sd sd-dir-path)) (dlen (sd-save-path dir (sd sd-dirname)))
         (name (sd sd-name)) (bytes 0))
    (declare (type (unsigned-byte 64) bytes))
    (guest-fill dg (guest-sizeof sd-done-get) 0)
    (guest-copy (+ dg (guest-offset sd-done-get dir-name)) (sd sd-dirname) cell_savedata_dirname_size)
    (guest-set sd-done-get hdd-free-size-kb dg game-hdd-free-kb)
    (if (/= (host-fs-stat dir dlen) host-fs-eisdir)
        (guest-set sd-done-get exc-result dg cell_savedata_error_nodata)
        (progn
          ;; entry 0 again each time: the directory shrinks
          (loop
            (let ((r (host-fs-dirent dir dlen 0 name 255)))
              (when (< r 0) (return))
              (let* ((fp (sd sd-file-path)) (len (logand r #xFF)))
                (guest-copy fp dir dlen)
                (mem-write 8 (+ fp dlen) ascii-slash)
                (guest-copy (+ fp dlen 1) name len)
                (let ((s (host-fs-stat fp (+ dlen 1 len))))
                  (when (> s 0) (setq bytes (+ bytes (* 1024 (ceiling s 1024))))))
                (when (< (host-fs-unlink fp (+ dlen 1 len)) 0) (return)))))
          (host-fs-rmdir dir dlen)
          (guest-set sd-done-get size-kb dg (wrap 32 (floor bytes 1024)))))))

(defun sd-after-list (cpu)
  (declare (type ppu cpu))
  (let ((r (sd-result)) (ls (sd sd-list-set)))
    (cond
      ((or (= r cell_savedata_cbresult_ok_last) (= r cell_savedata_cbresult_ok_last_noconfirm))
       (sd-finish cpu cell_ok))
      ((/= r cell_savedata_cbresult_ok_next) (sd-finish cpu (sd-cb-error r)))
      ((> (guest-ref sd-list-set fixed-list-num ls) cell_savedata_listitem_max)
       (sd-finish cpu (sd-param *sd-op* "listSet's fixedListNum " (udec (guest-ref sd-list-set fixed-list-num ls))
                                " is past 2048")))
      ((and (/= (guest-ref sd-list-set fixed-list-num ls) 0) (= (guest-ref sd-list-set fixed-list ls) 0))
       (sd-finish cpu (sd-param *sd-op* "listSet's fixedList is 0 with fixedListNum "
                                (udec (guest-ref sd-list-set fixed-list-num ls)))))
      (t
       (sd-keep-fixed-list ls)
       (let ((f (sd-focus ls)) (nd (guest-ref sd-list-set new-data ls)))
         (declare (type (signed-byte 32) f))
         (cond
           ((= f -3)
            (sd-finish cpu (sd-param *sd-op* "listSet's focusPosition " (udec (guest-ref sd-list-set focus-position ls))
                                     " is none of 0 to 5")))
           ((and (= *sd-op* sd-op-list-delete) (/= nd 0))
            (sd-finish cpu (sd-param *sd-op* "listSet's newData " (hex nd 8)
                                     " is given to a delete, which makes no save")))
           ((or (= f -1) (and (< f 0) (= *sd-op* sd-op-list-delete))) (sd-finish cpu cell_cancel))
           ((< f 0)
            ;; the new-data entry
            (let ((d (guest-ref sd-list-new-data dir-name nd)))
              (cond ((or (= d 0) (not (sd-dir-name-ok d)))
                     (sd-finish cpu (sd-dir-refused *sd-op* 1 d)))
                    (t (guest-fill (sd sd-dirname) cell_savedata_dirname_size 0)
                       (guest-copy (sd sd-dirname) d (guest-strnlen d cell_savedata_dirname_size))
                       (sd-stat cpu)))))
           (t
            (guest-fill (sd sd-dirname) cell_savedata_dirname_size 0)
            (guest-copy (sd sd-dirname) (sd-entry f) cell_savedata_dirname_size)
            (if (= *sd-op* sd-op-list-delete)
                (progn
                  (sd-delete-chosen)
                  (sd-clear-result)
                  (setq *sd-stage* sd-stage-done)
                  (sd-callback cpu *sd-func-done* (sd sd-result) (sd sd-done-get)))
                (progn
                  (when (/= (guest-ref sd-list-get dir-num (sd sd-list-get)) 0)
                    (guest-fill (guest-ref sd-set-buf buf *sd-set-buf*)
                                (guest-ref sd-set-buf buf-size *sd-set-buf*) 0))
                  (sd-stat cpu))))))))))

;; funcFixed names the save in fixedSet: OK_LAST or OK_LAST_NOCONFIRM ends the operation with CELL_OK,
;; a name that is none is refused, option NONE would ask the user to confirm and is taken as
;; a yes (no dialog), NOCONFIRM goes on; a delete then deletes and calls funcDone, the others go to funcStat
;; ([RPCS3] cellSaveData.cpp, savedata_op's funcFixed; facts only).
(defun sd-after-fixed (cpu)
  (declare (type ppu cpu))
  (let* ((r (sd-result)) (fs (sd sd-fixed-set)) (d (guest-ref sd-fixed-set dir-name fs))
         (opt (guest-ref sd-fixed-set option fs)))
    (cond
      ((or (= r cell_savedata_cbresult_ok_last) (= r cell_savedata_cbresult_ok_last_noconfirm))
       (sd-finish cpu cell_ok))
      ((/= r cell_savedata_cbresult_ok_next) (sd-finish cpu (sd-cb-error r)))
      ((or (= d 0) (not (sd-dir-name-ok d))) (sd-finish cpu (sd-dir-refused *sd-op* 0 d)))
      ((> opt cell_savedata_option_noconfirm)
       (sd-finish cpu (sd-param *sd-op* "fixedSet's option " (udec opt) " is none of 0 (NONE) and 1 (NOCONFIRM)")))
      (t
       (guest-fill (sd sd-dirname) cell_savedata_dirname_size 0)
       (guest-copy (sd sd-dirname) d (guest-strnlen d cell_savedata_dirname_size))
       (if (= *sd-op* sd-op-fixed-delete)
           (progn
             (sd-delete-chosen)
             (sd-clear-result)
             (setq *sd-stage* sd-stage-done)
             (sd-callback cpu *sd-func-done* (sd sd-result) (sd sd-done-get)))
           (progn
             (when (/= (guest-ref sd-list-get dir-num (sd sd-list-get)) 0)
               (guest-fill (guest-ref sd-set-buf buf *sd-set-buf*) (guest-ref sd-set-buf buf-size *sd-set-buf*) 0))
             (sd-stat cpu)))))))

(defun sd-after-done (cpu)
  (declare (type ppu cpu))
  (let ((r (sd-result)))
    ;; OK_NEXT would keep the list open for another deletion: no dialog, done
    (if (or (= r cell_savedata_cbresult_ok_next) (= r cell_savedata_cbresult_ok_last)
            (= r cell_savedata_cbresult_ok_last_noconfirm))
        (sd-finish cpu cell_ok)
        (sd-finish cpu (sd-cb-error r)))))

;;; ---- entry points ----------------------------------------------------------------------
;;;; Every operation's function both starts it (SD-STAGE idle) and receives
;;;; the returns of its callbacks (any other stage, entered through its own
;;;; thunk; a call from elsewhere meanwhile is busy).

(defun sd-continue (cpu)
  "go on after a callback returned"
  (declare (type ppu cpu))
  (case *sd-stage*
    (1 (sd-after-list cpu))
    (2 (sd-after-stat cpu))
    (3 (sd-after-file cpu))
    (5 (sd-after-fixed cpu))
    (t (sd-after-done cpu))))

(defun sd-begin (cpu thunk op flag user set-list set-buf func-list func-stat func-file func-done userdata func-fixed)
  "check the arguments and set the operation up -> CELL_OK, or an error to return"
  (declare (type ppu cpu)
           (type (unsigned-byte 32) thunk op flag user set-list set-buf func-list func-stat func-file
                 func-done userdata func-fixed))
  (cond
    ((= set-buf 0) (sd-param op "setBuf is 0"))
    ((and (not (sd-delete-op-p op)) (or (= func-stat 0) (= func-file 0)))
     (sd-param op "funcStat " (hex func-stat 8) " and funcFile " (hex func-file 8) " are both needed"))
    ((and (sd-delete-op-p op) (= func-done 0)) (sd-param op "funcDone is 0"))
    ((and (sd-fixed-op-p op) (or (= set-list 0) (= func-fixed 0)))
     (sd-param op "setList " (hex set-list 8) " and funcFixed " (hex func-fixed 8) " are both needed"))
    ((and (/= op sd-op-auto-save) (/= op sd-op-auto-load) (not (sd-fixed-op-p op))
          (or (= set-list 0) (= func-list 0)))
     (sd-param op "setList " (hex set-list 8) " and funcList " (hex func-list 8) " are both needed"))
    ((> user cell_sysutil_userid_max) (sd-param op "userId " (udec user) " is past " (udec cell_sysutil_userid_max)))
    ((/= *sd-stage* sd-stage-idle) cell_savedata_error_busy)
    ((and (/= user cell_sysutil_userid_current) (/= user sd-user))
     (sd-say-op op)
     (lib:say 0 "user " (udec user) " is not on this console, its one user is " (udec sd-user)
              ": CELL_SAVEDATA_ERROR_NOUSER")
     cell_savedata_error_nouser)
    (t
     (when (= *sd-ctx* 0) (setq *sd-ctx* (hle-alloc sd-ctx-size 128)))
     (if (= *sd-ctx* 0)
         cell_savedata_error_internal
         (progn
           (guest-fill *sd-ctx* sd-entries 0)
           (setq *sd-op* op *sd-userdata-flag* flag *sd-set-list* set-list *sd-set-buf* set-buf
                 *sd-func-list* func-list *sd-func-fixed* func-fixed *sd-func-stat* func-stat *sd-func-file* func-file
                 *sd-func-done* func-done *sd-ret-lr* (ppu-lr cpu) *sd-ret-thunk* thunk)
           (guest-set sd-cb-result userdata (sd sd-result) userdata)
           cell_ok)))))

;; (define-savedata-entry name op flag (params...) [:user-name name] [:module name] [:user id] set-list set-buf
;;   func-list func-stat func-file func-done userdata dir-name): an operation's function, and with :USER-NAME its
;;   twin for a user the game names, whose id goes in after the version, or first where there is no version
(defmacro define-savedata-entry (name op flag params &rest keys &key user-name (module "cellSysutil") (user 0)
                                                        (set-list 0) (set-buf 0) (func-list 0) (func-stat 0)
                                                        (func-file 0) (func-done 0) (userdata 0) (dir-name 0)
                                                        (func-fixed 0))
  `(progn
     (defhle ,module ,name ,params
       (:returns void)
       (let ((thunk (hle-thunk-address (hle-index ,module ,name))))
         (if (/= *sd-stage* sd-stage-idle)
             (if (= (ppu-npc cpu) thunk)
                 (sd-continue cpu)
                 (setf (hle-gpr cpu 3) (wrap 64 (sext 32 cell_savedata_error_busy))))
             (let ((e (sd-begin cpu thunk ,op ,flag ,user ,set-list ,set-buf ,func-list ,func-stat ,func-file
                                ,func-done ,userdata ,func-fixed)))
               (cond
                 ((/= e cell_ok) (setf (hle-gpr cpu 3) (wrap 64 (sext 32 e))))
                 ((or (= ,op sd-op-auto-save) (= ,op sd-op-auto-load))
                  (if (or (= ,dir-name 0) (not (sd-dir-name-ok ,dir-name)))
                      (setf (hle-gpr cpu 3) (wrap 64 (sext 32 (sd-dir-refused ,op 0 ,dir-name))))
                      (progn
                        (guest-fill (sd sd-dirname) cell_savedata_dirname_size 0)
                        (guest-copy (sd sd-dirname) ,dir-name (guest-strnlen ,dir-name cell_savedata_dirname_size))
                        (sd-stat cpu))))
                 ((sd-fixed-op-p ,op)
                  (sd-build-list)
                  (sd-clear-result)
                  (guest-fill (sd sd-fixed-set) (guest-sizeof sd-fixed-set) 0)
                  (setq *sd-stage* sd-stage-fixed)
                  (sd-callback cpu *sd-func-fixed* (sd sd-result) (sd sd-list-get) (sd sd-fixed-set)))
                 (t
                  (sd-build-list)
                  (sd-clear-result)
                  (setq *sd-stage* sd-stage-list)
                  (sd-callback cpu *sd-func-list* (sd sd-result) (sd sd-list-get) (sd sd-list-set))))))))
     ,@(when user-name
         (let ((version (and (eq (first (first params)) 'version) (list (first params)))))
           (setq keys (copy-list keys))
           (remf keys :user-name)
           `((define-savedata-entry ,user-name ,op ,flag
                 (,@version (user-id u32) ,@(if version (rest params) params))
               :user user-id ,@keys))))))

(define-savedata-entry "cellSaveDataListSave2" sd-op-list-save 1
    ((version u32) (set-list u32) (set-buf u32) (func-list u32) (func-stat u32) (func-file u32)
     (container u32) (userdata u32))
  :user-name "cellSaveDataUserListSave"
  :set-list set-list :set-buf set-buf :func-list func-list :func-stat func-stat :func-file func-file
  :userdata userdata)

(define-savedata-entry "cellSaveDataListLoad2" sd-op-list-load 1
    ((version u32) (set-list u32) (set-buf u32) (func-list u32) (func-stat u32) (func-file u32)
     (container u32) (userdata u32))
  :user-name "cellSaveDataUserListLoad"
  :set-list set-list :set-buf set-buf :func-list func-list :func-stat func-stat :func-file func-file
  :userdata userdata)

(define-savedata-entry "cellSaveDataListSave" sd-op-list-save 0
    ((version u32) (set-list u32) (set-buf u32) (func-list u32) (func-stat u32) (func-file u32)
     (container u32))
  :set-list set-list :set-buf set-buf :func-list func-list :func-stat func-stat :func-file func-file)

(define-savedata-entry "cellSaveDataListLoad" sd-op-list-load 0
    ((version u32) (set-list u32) (set-buf u32) (func-list u32) (func-stat u32) (func-file u32)
     (container u32))
  :set-list set-list :set-buf set-buf :func-list func-list :func-stat func-stat :func-file func-file)

(define-savedata-entry "cellSaveDataAutoSave2" sd-op-auto-save 1
    ((version u32) (dir-name u32) (err-dialog u32) (set-buf u32) (func-stat u32) (func-file u32)
     (container u32) (userdata u32))
  :user-name "cellSaveDataUserAutoSave"
  :dir-name dir-name :set-buf set-buf :func-stat func-stat :func-file func-file :userdata userdata)

(define-savedata-entry "cellSaveDataAutoLoad2" sd-op-auto-load 1
    ((version u32) (dir-name u32) (err-dialog u32) (set-buf u32) (func-stat u32) (func-file u32)
     (container u32) (userdata u32))
  :user-name "cellSaveDataUserAutoLoad"
  :dir-name dir-name :set-buf set-buf :func-stat func-stat :func-file func-file :userdata userdata)

(define-savedata-entry "cellSaveDataAutoSave" sd-op-auto-save 0
    ((version u32) (dir-name u32) (err-dialog u32) (set-buf u32) (func-stat u32) (func-file u32)
     (container u32))
  :dir-name dir-name :set-buf set-buf :func-stat func-stat :func-file func-file)

(define-savedata-entry "cellSaveDataAutoLoad" sd-op-auto-load 0
    ((version u32) (dir-name u32) (err-dialog u32) (set-buf u32) (func-stat u32) (func-file u32)
     (container u32))
  :dir-name dir-name :set-buf set-buf :func-stat func-stat :func-file func-file)

;; the fixed and list-auto operations: funcFixed names the save ([RPCS3] cellSaveData.cpp, the signatures)
(define-savedata-entry "cellSaveDataFixedSave2" sd-op-fixed-save 1
    ((version u32) (set-list u32) (set-buf u32) (func-fixed u32) (func-stat u32) (func-file u32)
     (container u32) (userdata u32))
  :user-name "cellSaveDataUserFixedSave"
  :set-list set-list :set-buf set-buf :func-fixed func-fixed :func-stat func-stat :func-file func-file
  :userdata userdata)

(define-savedata-entry "cellSaveDataFixedLoad2" sd-op-fixed-load 1
    ((version u32) (set-list u32) (set-buf u32) (func-fixed u32) (func-stat u32) (func-file u32)
     (container u32) (userdata u32))
  :user-name "cellSaveDataUserFixedLoad"
  :set-list set-list :set-buf set-buf :func-fixed func-fixed :func-stat func-stat :func-file func-file
  :userdata userdata)

(define-savedata-entry "cellSaveDataFixedSave" sd-op-fixed-save 0
    ((version u32) (set-list u32) (set-buf u32) (func-fixed u32) (func-stat u32) (func-file u32)
     (container u32))
  :set-list set-list :set-buf set-buf :func-fixed func-fixed :func-stat func-stat :func-file func-file)

(define-savedata-entry "cellSaveDataFixedLoad" sd-op-fixed-load 0
    ((version u32) (set-list u32) (set-buf u32) (func-fixed u32) (func-stat u32) (func-file u32)
     (container u32))
  :set-list set-list :set-buf set-buf :func-fixed func-fixed :func-stat func-stat :func-file func-file)

(define-savedata-entry "cellSaveDataListAutoSave" sd-op-list-auto-save 1
    ((version u32) (err-dialog u32) (set-list u32) (set-buf u32) (func-fixed u32) (func-stat u32)
     (func-file u32) (container u32) (userdata u32))
  :user-name "cellSaveDataUserListAutoSave"
  :set-list set-list :set-buf set-buf :func-fixed func-fixed :func-stat func-stat :func-file func-file
  :userdata userdata)

(define-savedata-entry "cellSaveDataListAutoLoad" sd-op-list-auto-load 1
    ((version u32) (err-dialog u32) (set-list u32) (set-buf u32) (func-fixed u32) (func-stat u32)
     (func-file u32) (container u32) (userdata u32))
  :user-name "cellSaveDataUserListAutoLoad"
  :set-list set-list :set-buf set-buf :func-fixed func-fixed :func-stat func-stat :func-file func-file
  :userdata userdata)

(define-savedata-entry "cellSaveDataFixedDelete" sd-op-fixed-delete 1
    ((set-list u32) (set-buf u32) (func-fixed u32) (func-done u32) (container u32) (userdata u32))
  :user-name "cellSaveDataUserFixedDelete"
  :set-list set-list :set-buf set-buf :func-fixed func-fixed :func-done func-done :userdata userdata)

;; exported by the cellSaveData library, not cellSysutil
(define-savedata-entry "cellSaveDataListDelete" sd-op-list-delete 1
    ((set-list u32) (set-buf u32) (func-list u32) (func-done u32) (container u32) (userdata u32))
  :user-name "cellSaveDataUserListDelete" :module "cellSaveData"
  :set-list set-list :set-buf set-buf :func-list func-list :func-done func-done :userdata userdata)

(defhle-todo "cellSysutil"
  "cellSaveDataDelete2" "cellSaveDataDelete" "cellSaveDataEnableOverlay" "cellSaveDataGetEnableOverlay")

(defhle-todo "cellSaveData"
  "cellSaveDataUserGetListItem" "cellSaveDataGetListItem"
  "cellSaveDataFixedExport" "cellSaveDataFixedImport" "cellSaveDataListExport"
  "cellSaveDataListImport" "cellSaveDataUserFixedExport" "cellSaveDataUserFixedImport"
  "cellSaveDataUserListExport" "cellSaveDataUserListImport")
