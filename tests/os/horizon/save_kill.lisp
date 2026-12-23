;; A save whose kit dies, or whose host refuses, in the middle of a commit, an open or a delete
;; (src/os/horizon/fs/files.lisp, FSS-COMMIT, FSS-OPEN-SAVE, FSS-DELETE-SAVE), on the reference's files in memory.
;; Each case runs once for every change that it makes to the host's files: the kit dies at that change (the change and
;; all after it do not happen), or the host refuses that change alone. Then the save is opened again, and it must hold
;; the last commit whole or the new one whole, no file missing, with nothing beside its folders. After
;; [SCARLETNX]'s tests/filesystem_service.c (filesystem_save_kill).
(in-package :os.horizon.fs)

(defparameter *base* "/nx/save/01000000000ab000/bcat")
(defparameter *beside* "/nx/save/01000000000ab000/device")   ; another save of the program
(setq *npdm-title* #x01000000000AB000)

(defun path (&rest parts) (apply #'concatenate 'string parts))
(defun starts-p (s pre) (and (>= (length s) (length pre)) (string= pre (subseq s 0 (length pre)))))

(defparameter *old* '(("a.bin" . "old a") ("b.bin" . "old b") ("dir/deep.bin" . "old deep")))
(defparameter *new* '(("a.bin" . "new a, longer") ("c.bin" . "new c") ("more/deep.bin" . "new deep")))

(defun files-under (top)
  "the files below the folder TOP, by name, each with its text"
  (let ((pre (path top "/")) (rows nil))
    (maphash (lambda (k v)
               (when (starts-p k pre) (push (cons (subseq k (length pre)) (map 'string #'code-char v)) rows)))
             *ref-nx-files*)
    (sort rows #'string< :key #'car)))

(defun names-in (top)
  "the names in the folder TOP"
  (sort (mapcar (lambda (n) n) (ref-nx-children top)) #'string<))

(defun put-all (top set) (dolist (f set) (ref-nx-fs-put (path top "/" (car f)) (cdr f))))

(defparameter *quiet* 24)      ; the lines of a save not opened and of old files left, as said already

(defun kit-starts ()
  "a new run of the kit on the files as they are"
  (setq *ref-nx-stop* nil *ref-nx-changes* 0)
  (dotimes (i 64) (setf (aref *ref-nx-handles* i) nil))
  (stage-reset)
  (fs-files-reset)
  (setq *fs-full* *quiet*))

(defun open-save () (fss-open-save 2 0))

(defun new-save ()
  "a save with one commit, *OLD*"
  (ref-nx-fs-reset)
  (kit-starts)
  (ref-nx-fs-put (path *base* "/.journaled") '())
  (put-all (path *base* "/0") *old*)
  (put-all (path *beside* "/0") *old*)
  (ref-nx-fs-put (path *beside* "/.journaled") '()))

(defun write-new ()
  "what the program does to its working copy: files changed, made and removed, with their folders"
  (dolist (f (files-under (path *base* "/1"))) (remhash (path *base* "/1/" (car f)) *ref-nx-files*))
  (remhash (path *base* "/1/dir") *ref-nx-dirs*)
  (put-all (path *base* "/1") *new*))

(defun what-is (set)
  (cond ((equal set *old*) "old") ((equal set *new*) "new") ((null set) "empty") (t (format nil "BROKEN ~S" set))))

(defun state ()
  "the save as the next run finds it: opened again, what it holds and what is left beside it"
  (kit-starts)
  (let* ((s (open-save))
         (committed (what-is (files-under (path *base* "/0"))))
         (working (what-is (files-under (path *base* "/1")))))
    (cond ((= s fs-none) "NOT OPENED")
          ((not (string= committed working)) (format nil "COPIES DIFFER: ~A and ~A" committed working))
          ((not (equal (names-in *base*) '(".journaled" "0" "1"))) (format nil "LEFT ~S" (names-in *base*)))
          ((not (equal (files-under (path *beside* "/0")) *old*)) "THE OTHER SAVE CHANGED")
          (t committed))))

(defun changes-of (prepare act)
  "how many changes of the host's files ACT makes after PREPARE"
  (funcall prepare)
  (setq *ref-nx-changes* 0)
  (funcall act)
  *ref-nx-changes*)

(defun runs (rows)
  "ROWS, a text for each change from 1, with equal neighbours put together"
  (let ((from 1) (n 1))
    (loop while rows
          do (let ((x (first rows)))
               (setq rows (rest rows))
               (when (or (null rows) (not (equal x (first rows))))
                 (format t "  ~2D to ~2D: ~A~%" from n x)
                 (setq from (+ n 1)))
               (setq n (+ n 1))))))

(defun each-change (what prepare act kind then)
  "ACT after PREPARE, once for each of its changes with the host stopped there as KIND says, then THEN's text"
  (let ((n (changes-of prepare act)))
    (format t "~A, ~D changes~%" what n)
    (runs (loop for i from 1 to n
                collect (progn (funcall prepare)
                               (setq *ref-nx-changes* 0 *ref-nx-stop* (list kind i))
                               (let ((r (funcall act))) (setq *ref-nx-stop* nil) (funcall then r)))))))

(defparameter *slot* fs-none)
(defun ready-to-commit () (new-save) (setq *slot* (open-save)) (write-new))
(defun commit () (fss-commit *slot*))

;; the two lines, once each
(setq *quiet* 0)
(new-save)
(setq *ref-nx-changes* 0 *ref-nx-stop* '(:from 1))
(dotimes (i 2) (open-save))
(kit-starts)
(ref-nx-fs-put (path *base* "/_/a.bin") "older a")
(setq *ref-nx-stop* '(:only 1))
(dotimes (i 2) (fss-close (open-save)))
(format t "a leftover that stayed is gone at the next open: ~A~%" (state))
(setq *quiet* 24)

;; the commit
(each-change "the kit dies in a commit" #'ready-to-commit #'commit :from (lambda (r) (declare (ignore r)) (state)))

;; ... and again in the open that finishes it or takes it back, at each of that one's changes
(let ((tried 0) (bad 0))
  (dotimes (i (changes-of #'ready-to-commit #'commit))
    (flet ((dead ()
             (ready-to-commit)
             (setq *ref-nx-changes* 0 *ref-nx-stop* (list :from (+ i 1)))
             (commit)
             (kit-starts)))
      (let ((want (progn (dead) (state))))
        (dotimes (j (changes-of #'dead #'open-save))
          (dead)
          (setq *ref-nx-changes* 0 *ref-nx-stop* (list :from (+ j 1)))
          (open-save)
          (setq tried (+ tried 1))
          (let ((got (state)))
            (unless (equal got want)
              (setq bad (+ bad 1))
              (format t "  dead at ~D of the commit, then at ~D of the open: ~A, not ~A~%" (+ i 1) (+ j 1) got want)))))))
  (format t "the kit dies in a commit and again in the next open: ~D cases, ~D wrong~%" tried bad))

;; a host that refuses one change: a commit that says it failed left the last commit, and works when it is tried again
(each-change "the host refuses one change of a commit" #'ready-to-commit #'commit :only
             (lambda (r)
               (let* ((now (what-is (files-under (path *base* "/0")))) (again (if (= r rc-ok) rc-ok (commit))))
                 (format nil "~A, 0/ is the ~A; ~Aafter a restart the ~A"
                         (if (= r rc-ok) "done" "refused") now
                         (if (= r rc-ok) "" (if (= again rc-ok) "a second commit is done; " "A SECOND COMMIT FAILS; "))
                         (state)))))

;; a save whose working copy cannot be made is not given to the program, and nothing of it is lost
(each-change "the host refuses one change of an open" #'new-save #'open-save :only
             (lambda (s) (format nil "~A; after a restart the ~A" (if (= s fs-none) "not opened" "opened") (state))))

;; the delete of a save
(each-change "the kit dies in a delete" #'new-save (lambda () (fss-delete-save 2 0 0)) :from
             (lambda (r)
               (declare (ignore r))
               (let ((s (state)))
                 (format nil "~A~A" s
                         (if (equal (names-in "/nx/save/01000000000ab000") '("bcat" "device")) "" " WITH A LEFTOVER BESIDE IT")))))
