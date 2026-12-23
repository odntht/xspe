;;;; sffs.lisp - a flash image made from the titles of the user's folder (--titles DIR --make-nand FILE).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The flash is 8000h clusters of eight pages, 2048 bytes and 64 spare ones each:
;;;;
;;;;   0000-003F  the first two boot stages: left erased here, as neither can be had from a title
;;;;   0040-7EFF  the files' clusters, each encrypted (AES-128-CBC, the IV zeros, the console's own key)
;;;;   7F00-7FFF  sixteen superblocks of sixteen clusters, in the clear; the one of the highest generation counts
;;;;
;;;; A superblock: "SFFS", its generation, a word 10h; at 000Ch a next-cluster number for each cluster; at 1000Ch 17FFh nodes
;;;; of 20h bytes: name (12), kind and permissions, attributes, first cluster or first child, next sibling, size, owner,
;;;; group, a word. A page's spare: FFh, then the code in the cluster's last two pages, the ECC in the last 16 bytes. The
;;;; code is the HMAC-SHA1 of 40h bytes that say whose cluster it is, and the cluster before it is encrypted (for a
;;;; superblock, all of it).
;;;;
;;;; Sources: [WIIBREW] Hardware/NAND (the regions, the superblock, the next-cluster numbers, the nodes, the code's 40h bytes);
;;;; [WIIQT] nandbin.cpp WriteCluster, WriteMetaData and nandspare.cpp fs_hmac_data, fs_hmac_meta (the places in the spare
;;;; bytes, the superblock's number at 12h). The folders, their owners and permissions, uid.sys and content.map are [DOLPHIN]'s
;;;; (IOS/ES/ES.cpp s_directories_to_create, NandUtils.cpp, Formats.cpp UIDSys and SharedContentMap). The word at 8 is 10h
;;;; after [WIIBREW]; [WIIQT] saw 0.
;;;;
;;;; A console has one file from its factory, setting.txt in the system menu's data folder: its area, model and serial number,
;;;; a line each, 256 bytes in all, each byte with the lowest 8 bits of a word that starts as 73B5DBFAh and turns left by one
;;;; bit a byte ([WIIBREW] setting.txt). The area has to be the installed menu's, so it is taken from the low five bits of the
;;;; menu's version ([WIIBREW] System Menu: 0, 1, 2 and 6). *The serial number is made up, all zeros but its last digit.* The
;;;; lines are [DOLPHIN]'s (Boot_BS2Emu.cpp, SettingsHandler.cpp).
;;;;
;;;; The keys are the made-up console's, from its one-time memory (*HW-OTP*, or --otp's). The file never goes over one that is
;;;; there. It is written from its start to its end and removed when that fails; one that a stopped run left is shorter, and
;;;; --nand refuses it by its size (nand.lisp).

(in-package :sys.gc)

(defconstant +fs-cluster+ #x4000)
(defconstant +fs-stored+ #x4200)        ; a cluster with its spare bytes
(defconstant +fs-first+ #x40)
(defconstant +fs-super+ #x7F00)
(defconstant +fs-clusters+ #x8000)
(defconstant +fs-super-size+ #x40000)
(defconstant +fs-nodes+ #x17FF)
(defconstant +fat-last+ #xFFFB)
(defconstant +fat-reserved+ #xFFFC)
(defconstant +fat-free+ #xFFFE)
(defconstant +node-none+ #xFFFF)
(defconstant +fs-first-uid+ #x1000)     ; uid.sys's first number, the system menu's

(declaim (type u32 *fs-block* *fs-plain* *fs-out* *fs-next* *fs-n* *fs-supers* *fs-failed*) (type s32 *fs-h*)
         (type (simple-array u8 (20)) *fs-code-key* *fs-code*) (type (simple-array u8 (16)) *fs-key*))
(defparameter *fs-block* 0)             ; the superblock
(defparameter *fs-plain* 0)             ; 40h bytes before a cluster, and it
(defparameter *fs-out* 0)               ; a cluster as it is stored
(defparameter *fs-next* 0)              ; the next free cluster
(defparameter *fs-n* 0)                 ; the nodes in use
(defparameter *fs-supers* 16)           ; superblocks written
(defparameter *fs-failed* 0)            ; 1: what is written so far is not to be kept (said)
(defparameter *fs-h* -1)
(defparameter *fs-code-key* (make-array 20 :element-type 'u8 :initial-element 0))
(defparameter *fs-code* (make-array 20 :element-type 'u8 :initial-element 0))
(defparameter *fs-key* (make-array 16 :element-type 'u8 :initial-element 0))
(define-run-variables *fs-block* *fs-plain* *fs-out* *fs-next* *fs-n* *fs-supers* *fs-failed* *fs-h* *fs-code-key* *fs-code*
                      *fs-key*)

(defun fs-fail () (setq *fs-failed* 1) nil)

;;; ---- clusters --------------------------------------------------------------------------------------------------

(declaim (notinline fs-store))
(defun fs-store (cl)
  "the cluster in *FS-OUT* into the file as CL"
  (declare (type u32 cl))
  (when (and (= *fs-failed* 0)
             (/= (host-file-write (wrap 32 *fs-h*) (* (the u64 cl) +fs-stored+) *fs-out* +fs-stored+) +fs-stored+))
    (say 0 "wii: --make-nand: the file could not be written past " (udec (* (the u64 cl) +fs-stored+))
         " bytes: is the disk full? It needs " (udec (* (the u64 +fs-clusters+) +fs-stored+)))
    (fs-fail))
  nil)

(defun fs-code-make (n)
  "the code of the 40h bytes at *FS-PLAIN* and the N that follow, or the superblock where N is its size"
  (declare (type u32 n))
  (hmac-sha1-start *fs-code-key* 20)
  (hmac-sha1-guest *fs-plain* #x40)
  (hmac-sha1-guest (if (= n +fs-super-size+) *fs-block* (+ *fs-plain* #x40)) n)
  (hmac-sha1-finish *fs-code*)
  nil)

(defun fs-put-cluster (cl from code)
  "the cluster at FROM as CL, each page with its spare bytes; with *FS-CODE* where CODE is 1"
  (declare (type u32 cl from) (type u8 code))
  (dotimes (p 8)
    (let* ((out (+ *fs-out* (* p 2112))) (sp (+ out 2048)))
      (declare (type u32 out sp))
      (dotimes (i 2048)
        (let ((b (mem-read 8 (+ from (* p 2048) i))))
          (setf (aref *flash-row* i) b)
          (mem-write 8 (+ out i) b)))
      (dotimes (i 48) (mem-write 8 (+ sp i) 0))
      (mem-write 8 sp #xFF)             ; a good block
      (when (= code 1)
        (cond ((= p 6)
               (dotimes (i 20) (mem-write 8 (+ sp 1 i) (aref *fs-code* i)))
               (dotimes (i 12) (mem-write 8 (+ sp 21 i) (aref *fs-code* i))))
              ((= p 7) (dotimes (i 8) (mem-write 8 (+ sp 1 i) (aref *fs-code* (+ 12 i)))))))
      (dotimes (q 4) (mem-write 32 (+ sp 48 (* 4 q)) (flash-ecc q)))))
  (fs-store cl)
  nil)

(defun fat-ea (cl) (declare (type u32 cl)) (+ *fs-block* #xC (* 2 cl)))
(defun node-ea (n) (declare (type u32 n)) (+ *fs-block* #x1000C (* 32 n)))

(defun fs-add-cluster (node index last)
  "the cluster in *FS-PLAIN* as the INDEX-th of NODE's file, after the cluster LAST -> its own number"
  (declare (type u32 node index last))
  (let ((cl *fs-next*) (n (node-ea node)) (s *fs-plain*))
    (declare (type u32 cl n s))
    (cond ((/= *fs-failed* 0) 0)
          ((>= cl +fs-super+)
           (say 0 "wii: --make-nand: the titles take more than the flash's " (udec (- +fs-super+ +fs-first+)) " clusters of 16 KiB")
           (fs-fail)
           0)
          (t (setq *fs-next* (+ cl 1))
             (if (= index 0) (mem-write 16 (+ n 14) cl) (mem-write 16 (fat-ea last) cl))
             (mem-write 16 (fat-ea cl) +fat-last+)
             (dotimes (i 16) (mem-write 32 (+ s (* 4 i)) 0))
             (mem-write 32 s (mem-read 32 (+ n 22)))
             (dotimes (i 12) (mem-write 8 (+ s 4 i) (mem-read 8 (+ n i))))
             (mem-write 32 (+ s 16) index)
             (mem-write 32 (+ s 20) node)
             (mem-write 32 (+ s 24) (mem-read 32 (+ n 28)))
             (fs-code-make +fs-cluster+)
             (aes-set-key-table *fs-key* 0 128)
             (aes-set-iv-zero)
             (aes-cbc-encrypt (+ s #x40) +fs-cluster+)
             (fs-put-cluster cl (+ s #x40) 1)
             cl))))

;;; ---- nodes -----------------------------------------------------------------------------------------------------

(defun fs-find (parent name n)
  "the child of PARENT with the N bytes at NAME as its name -> its node, or +NODE-NONE+"
  (declare (type u32 parent name n))
  (let ((k (mem-read 16 (+ (node-ea parent) 14))))
    (declare (type u32 k))
    (loop while (/= k +node-none+)
          do (let ((same 1))
               (declare (type u8 same))
               (dotimes (i 12)
                 (when (/= (mem-read 8 (+ (node-ea k) i)) (if (< i n) (mem-read 8 (+ name i)) 0)) (setq same 0)))
               (when (= same 1) (return))
               (setq k (mem-read 16 (+ (node-ea k) 16)))))
    k))

(defun fs-node (parent name n mode uid gid)
  "a new child of PARENT, the N bytes at NAME its name; MODE its kind (1 a file, 2 a folder) and who may read and write -> it"
  (declare (type u32 parent name n mode uid gid))
  (let* ((k *fs-n*) (e (node-ea k)))
    (declare (type u32 k e))
    (when (or (>= k +fs-nodes+) (> n 12))
      (say 0 "wii: --make-nand: the flash has no node for " (text name n) " (" (udec +fs-nodes+) " in all, names of 12 letters)")
      (fs-fail)
      (return-from fs-node 0))
    (setq *fs-n* (+ k 1))
    (dotimes (i 32) (mem-write 8 (+ e i) (if (< i n) (mem-read 8 (+ name i)) 0)))
    (mem-write 8 (+ e 12) mode)
    (mem-write 16 (+ e 14) (if (= (logand mode 3) 2) +node-none+ +fat-last+))
    (mem-write 16 (+ e 16) +node-none+)
    (mem-write 32 (+ e 22) uid)
    (mem-write 16 (+ e 26) gid)
    (when (/= k 0)
      (let ((at (+ (node-ea parent) 14)))
        (declare (type u32 at))
        (loop while (/= (mem-read 16 at) +node-none+) do (setq at (+ (node-ea (mem-read 16 at)) 16)))
        (mem-write 16 at k)))
    k))

(defconstant +fs-dir+ #xF2)             ; a folder, owner and group read and write, others neither
(defconstant +fs-dir-seen+ #xF6)        ; others read
(defconstant +fs-dir-all+ #xFE)
(defconstant +fs-dir-own+ #xC2)         ; the owner alone
(defconstant +fs-file+ #xF1)

(defmacro fs-dir (parent mode uid gid &rest pieces)
  "the folder of PARENT named by the PIECES (TITLE-PUT's), made if it is not there"
  (let ((p (gensym "PARENT")) (name (gensym "NAME")) (n (gensym "N")) (k (gensym "NODE")))
    `(let* ((,p ,parent) (,name (+ *title-work* 2048)) (,n (title-put ,name ,@pieces)) (,k (fs-find ,p ,name ,n)))
       (declare (type u32 ,p ,name ,n ,k))
       (if (= ,k +node-none+) (fs-node ,p ,name ,n ,mode ,uid ,gid) ,k))))

(defmacro fs-file ((parent size at n &rest pieces) &body read)
  "a file of SIZE bytes in PARENT, named by the PIECES: READ puts its bytes AT, N of them, where *FS-PLAIN* + 40h is"
  (let ((name (gensym "NAME")) (bytes (gensym "SIZE")) (node (gensym "NODE")) (last (gensym "LAST")) (index (gensym "INDEX"))
        (i (gensym "I")))
    `(let* ((,name (+ *title-work* 2048)) (,bytes ,size) (,at 0) (,node 0) (,last 0) (,index 0))
       (declare (type u32 ,name ,node ,last ,index) (type u64 ,bytes ,at))
       (setq ,node (fs-node ,parent ,name (title-put ,name ,@pieces) +fs-file+ 0 0))
       (mem-write 32 (+ (node-ea ,node) 18) (wrap 32 ,bytes))
       (loop while (and (< ,at ,bytes) (= *fs-failed* 0))
             do (let ((,n (wrap 32 (min +fs-cluster+ (- ,bytes ,at)))))
                  (declare (type u32 ,n))
                  (loop for ,i of-type u32 from (floor ,n 4) below (floor +fs-cluster+ 4)
                        do (mem-write 32 (+ *fs-plain* #x40 (* 4 ,i)) 0))
                  ,@read
                  (setq ,last (fs-add-cluster ,node ,index ,last) ,index (+ ,index 1) ,at (+ ,at ,n))))
       ,node)))

(defun fs-copy (from n)
  "N bytes at FROM into the cluster being made"
  (declare (type u32 from n))
  (dotimes (i n) (mem-write 8 (+ *fs-plain* #x40 i) (mem-read 8 (+ from i))))
  nil)

;;; ---- the files -------------------------------------------------------------------------------------------------

(defun fs-content (dir rec name)
  "the content of the loaded title's record REC as the file NAME (8 letters) .app of DIR, if it is what the title says"
  (declare (type u32 dir rec name))
  (when (= *fs-failed* 0)
    (if (= (title-content-right rec) 0)
        (progn
          (say 0 "wii: --make-nand: the content " (hex (title-content-id rec) 8) " of the title "
               (hex (aref *titles-hi* *title-slot*) 8) (hex (aref *titles-lo* *title-slot*) 8)
               " cannot be read, or is not what the title's metadata says it is")
          (fs-fail))
        (fs-file (dir (title-content-size rec) at n (name 8) ".app")
          (when (= (title-content-read rec at (+ *fs-plain* #x40) n) 0) (fs-fail)))))
  nil)

(defmacro setting-lines (at &rest lines)
  "the LINES, each a string, with their ends at AT -> the length"
  `(title-put ,at ,@(loop for l in lines collect (concatenate 'string l (string (code-char 13)) (string (code-char 10))))))

(defun fs-setting (dir)
  "setting.txt in DIR, the data folder of the loaded title, which is the system menu"
  (declare (type u32 dir))
  (let* ((version (mem-read 16 (+ *title-tmd* #x1DC))) (area (logand version 31)) (b (stage-alloc 256)) (n 0) (key #x73B5DBFA))
    (declare (type u32 version area b n key))
    (dotimes (i 64) (mem-write 32 (+ b (* 4 i)) 0))
    (macrolet ((lines (area video game code)
                 `(setting-lines b ,(concatenate 'string "AREA=" area) ,(concatenate 'string "MODEL=RVL-001(" area ")") "DVD=0"
                                 "MPCH=0x7FFE" ,(concatenate 'string "CODE=" code) "SERNO=000000001"
                                 ,(concatenate 'string "VIDEO=" video) ,(concatenate 'string "GAME=" game))))
      (setq n (case area
                (0 (lines "JPN" "NTSC" "JP" "LJH"))
                (1 (lines "USA" "NTSC" "US" "LU"))
                (2 (lines "EUR" "PAL" "EU" "LEH"))
                (6 (lines "KOR" "NTSC" "KR" "LKH"))
                (t 0))))
    (when (= n 0)
      (say 0 "wii: --make-nand: the system menu's version " (udec version) " names no area that is known (its low five bits "
           (udec area) ", known: 0, 1, 2, 6)")
      (fs-fail)
      (return-from fs-setting nil))
    (dotimes (i n)
      (mem-write 8 (+ b i) (logand (logxor (mem-read 8 (+ b i)) key) #xFF))
      (setq key (wrap 32 (logior (ash key 1) (ash key -31)))))
    (let ((node (fs-file (dir 256 at k "setting.txt") (fs-copy (+ b (wrap 32 at)) k))))
      (declare (type u32 node))
      (mem-write 8 (+ (node-ea node) 12) #xD5)))     ; everybody reads it *(inferred: more than one of the firmware's parts does)*
  nil)

(defun fs-titles (letters)
  "every title's ticket, metadata, own contents and empty data folder; LETTERS room for a number's eight"
  (declare (type u32 letters))
  (let ((tickets (fs-dir 0 +fs-dir+ 0 0 "ticket")) (titles (fs-dir 0 +fs-dir-seen+ 0 0 "title")))
    (declare (type u32 tickets titles))
    (dotimes (s *titles-n*)
      (when (and (= *fs-failed* 0) (= (title-load s) 1))
        (let ((lo (+ letters 8)) (gid (mem-read 16 (+ *title-tmd* #x198))) (dir 0) (content 0))
          (declare (type u32 lo gid dir content))
          (title-hex letters (aref *titles-hi* s) 0)
          (title-hex lo (aref *titles-lo* s) 0)
          (if (= *title-has-tik* 1)
              (let ((d (fs-dir tickets +fs-dir+ 0 0 (letters 8))))
                (declare (type u32 d))
                (fs-file (d +tik-size+ at n (lo 8) ".tik") (fs-copy (+ *title-tik* (wrap 32 at)) n)))
              (say 0 "wii: --make-nand: the title " (text letters 16) " has no ticket in the folder, and gets none"))
          (setq dir (fs-dir titles +fs-dir-seen+ 0 0 (letters 8)))
          (setq dir (fs-dir dir +fs-dir-seen+ 0 0 (lo 8)))
          (setq content (fs-dir dir +fs-dir+ 0 0 "content"))
          (let ((data (fs-dir dir +fs-dir-own+ (+ +fs-first-uid+ s) gid "data")))
            (declare (type u32 data))
            (when (and (= (aref *titles-hi* s) 1) (= (aref *titles-lo* s) 2)) (fs-setting data)))
          (fs-file (content *title-tmd-len* at n "title.tmd") (fs-copy (+ *title-tmd* (wrap 32 at)) n))
          (dotimes (i (title-count))
            (when (not (title-content-shared-p i))
              (title-hex letters (title-content-id i) 0)
              (fs-content content i letters)))))))
  nil)

(defun fs-shared (letters map)
  "the contents that titles share, each once, and their list; MAP room for it"
  (declare (type u32 letters map))
  (let ((dir (fs-dir 0 +fs-dir+ 0 0 "shared1")) (n 0))
    (declare (type u32 dir n))
    (loop
      (let ((rec (title-shared n)) (e (+ map (* 28 n))))
        (declare (type u32 rec e))
        (when (or (= rec +title-none+) (/= *fs-failed* 0)) (return))
        (title-hex letters n 0)
        (title-hex e n 0)
        (dotimes (i 20) (mem-write 8 (+ e 8 i) (mem-read 8 (+ (title-record rec) 16 i))))
        (fs-content dir rec letters)
        (setq n (+ n 1))))
    (fs-file (dir (* 28 n) at k "content.map") (fs-copy (+ map (wrap 32 at)) k)))
  nil)

(defun fs-build ()
  "the superblock's tree and the files' clusters"
  (let ((letters (stage-alloc 16)) (map (stage-alloc (* 28 +shared-max+))))
    (declare (type u32 letters map))
    (dotimes (i (floor +fs-super-size+ 4)) (mem-write 32 (+ *fs-block* (* 4 i)) 0))
    (dotimes (c +fs-clusters+)
      (mem-write 16 (fat-ea c) (if (or (< c +fs-first+) (>= c +fs-super+)) +fat-reserved+ +fat-free+)))
    (setq *fs-next* +fs-first+ *fs-n* 0)
    (fs-node 0 letters (title-put letters "/") #x16 0 0)
    (let ((sys (fs-dir 0 +fs-dir+ 0 0 "sys")))
      (declare (type u32 sys))
      (dotimes (s *titles-n*)
        (mem-write 32 (+ map (* 12 s)) (aref *titles-hi* s))
        (mem-write 32 (+ map (* 12 s) 4) (aref *titles-lo* s))
        (mem-write 32 (+ map (* 12 s) 8) (+ +fs-first-uid+ s)))
      (fs-file (sys (* 12 *titles-n*) at n "uid.sys") (fs-copy (+ map (wrap 32 at)) n)))
    (fs-titles letters)
    (fs-shared letters map)
    (fs-dir 0 +fs-dir-all+ 0 0 "shared2")
    (fs-dir 0 +fs-dir-all+ 0 0 "tmp")
    (fs-dir 0 +fs-dir+ 0 0 "import")
    (fs-dir 0 +fs-dir-all+ +fs-first-uid+ 1 "meta"))
  nil)

(declaim (notinline fs-erased))
(defun fs-erased (from to)
  "the clusters FROM to TO as an erased flash has them"
  (declare (type u32 from to))
  (dotimes (i (floor +fs-stored+ 4)) (mem-write 32 (+ *fs-out* (* 4 i)) #xFFFFFFFF))
  (loop for c of-type u32 from from below to do (fs-store c))
  nil)

(defun fs-super-write (k)
  "the superblock as the K-th, its generation K + 1"
  (declare (type u32 k))
  (let ((cl (+ +fs-super+ (* 16 k))))
    (declare (type u32 cl))
    (title-put *fs-block* "SFFS")
    (mem-write 32 (+ *fs-block* 4) (+ k 1))
    (mem-write 32 (+ *fs-block* 8) #x10)
    (dotimes (i 16) (mem-write 32 (+ *fs-plain* (* 4 i)) 0))
    (mem-write 32 (+ *fs-plain* 16) cl)
    (fs-code-make +fs-super-size+)
    (dotimes (i 16) (fs-put-cluster (+ cl i) (+ *fs-block* (* i +fs-cluster+)) (if (= i 15) 1 0))))
  nil)

(defun fs-write-all ()
  "the whole flash, in the order of its clusters"
  (dotimes (i 20) (setf (aref *fs-code-key* i) (ldb (byte 8 (* 8 (- 3 (mod i 4)))) (aref *hw-otp* (+ 17 (floor i 4))))))
  (dotimes (i 16) (setf (aref *fs-key* i) (ldb (byte 8 (* 8 (- 3 (mod i 4)))) (aref *hw-otp* (+ 22 (floor i 4))))))
  (fs-erased 0 +fs-first+)
  (fs-build)
  (fs-erased *fs-next* +fs-super+)
  (dotimes (k *fs-supers*) (fs-super-write k))
  nil)

(defun nand-make (path len)
  "the flash image of the folder's titles as the file of the LEN bytes at PATH -> 0, or -1 with the reason said"
  (declare (type u32 path len))
  (when (= *fs-block* 0)
    (setq *fs-block* (stage-alloc +fs-super-size+) *fs-plain* (stage-alloc (+ #x40 +fs-cluster+)) *fs-out* (stage-alloc +fs-stored+)))
  (let ((h (host-file-open path len)))
    (declare (type s32 h))
    (when (>= h 0) (host-file-close (wrap 32 h)))
    (cond ((= *titles-n* 0) (say 0 "wii: --make-nand: no title is there to put into it: --titles DIR") -1)
          ((>= h 0) (say 0 "wii: --make-nand: " (text path len) " is there already, and is not written over") -1)
          (t (setq *fs-failed* 0 *fs-h* (host-file-create path len))
             (when (< *fs-h* 0) (say 0 "wii: --make-nand: " (text path len) " could not be made") (return-from nand-make -1))
             (fs-write-all)
             (host-file-close (wrap 32 *fs-h*))
             (setq *fs-h* -1)
             (if (/= *fs-failed* 0)
                 (progn (host-file-remove path len) (say 0 "wii: --make-nand: no image is made") -1)
                 (progn
                   (say 0 "wii: --make-nand: " (udec *titles-n*) " titles, " (udec *fs-n*) " nodes, "
                        (udec (- *fs-next* +fs-first+)) " clusters of 16 KiB in " (text path len))
                   0))))))
