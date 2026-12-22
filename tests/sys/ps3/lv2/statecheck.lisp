;; A save state records the HLE function list its trap indices mean (count
;; and hash, dispatch.lisp): one from this list loads; one from a list with a
;; function more, or one with no list, is refused; a load that failed puts
;; the running machine's list back. Only relative facts are printed: the
;; build's own count and hash change with every HLE function added.
(in-package :sys.ps3.lv2)

(hle-reset)

(defun fake-load (n h)
  "the globals a state file would put in place: its list N functions, hash H"
  (setf (aref *hle-table* 0) n (aref *hle-table* 1) h))

(check "after a boot, the list recorded is this build's" (hle-state-list-check) 0)
(check "the hash is the list's" (= (hle-list-hash (hle-fn-list)) hle-table-hash) t)

;; a state from the same list
(hle-state-before-load)
(fake-load hle-function-count hle-table-hash)
(check "a state from this list loads" (list (hle-state-list-check) (hle-state-after-load 0)) (list 0 0))

;; a state from a build with one function more: the list with a function added at its start, every index after it
;; one higher
(let* ((extra (make-hle-fn-info :module "cellExtra" :name "cellExtraFunction" :nid (compute-nid "cellExtraFunction")
                                :index 0))
       (h (hle-list-hash (cons extra (hle-fn-list)))))
  (check "one function more changes the hash" (= h hle-table-hash) nil)
  (hle-state-before-load)
  (fake-load (+ hle-function-count 1) h)
  (check "a state from a list with one function more is another list" (hle-state-list-check) 1))

;; a state saved before the list was recorded: none in the file
(hle-state-before-load)
(check "a state with no list has none" (hle-state-list-check) 2)

;; a load that failed (no such file): the running machine's list again
(hle-reset)
(hle-state-before-load)
(check "a failed load gives its result back" (hle-state-after-load -2) -2)
(check "and the list recorded is the running machine's again" (hle-state-list-check) 0)

;; an encrypted file (EDAT, SDAT) that is open: its keys are not in a state, so main.lisp refuses a save while there is one
(check "no encrypted file is open" (fs-edata-open-n) 0)
(setf (aref *fs-fd-host* 3) 7 (aref *fs-fd-disc* 3) fs-fd-edata
      (aref *fs-fd-host* 4) 8 (aref *fs-fd-disc* 4) 0)
(check "one is, beside a plain file" (fs-edata-open-n) 1)
(setf (aref *fs-fd-host* 3) -1 (aref *fs-fd-disc* 3) 0 (aref *fs-fd-host* 4) -1)
(check "closed again" (fs-edata-open-n) 0)
