;;;; cli.lisp - the command line: options declared once, parsed and explained.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (define-options parse usage OPTION...) defines two functions: (PARSE)
;;;; reads the command line into the options' variables -> 0, or -1 after
;;;; saying what is wrong; (USAGE) prints a line per option. An option is
;;;;
;;;;   (:flag "--name" var "what")              VAR becomes 1
;;;;   (:number "--name" var "N" "what")        VAR becomes the next argument, a
;;;;                                            number (decimal or #x hex; a k,
;;;;                                            M or G suffix multiplies by 10^3,
;;;;                                            10^6, 10^9). After "what",
;;;;                                            :range (LO HI), :range (LO nil) for
;;;;                                            LO or more, or :one-of (A B ...)
;;;;                                            names the values it takes: any
;;;;                                            other is refused; :unit :mib reads
;;;;                                            a size in MiB as QEMU's -m does
;;;;                                            (a M, G or T suffix: MiB, GiB, TiB)
;;;;   (:setting "--name" "SETTING" "X" "what") the next argument becomes the
;;;;                                            platform setting SETTING, which
;;;;                                            the platform keeps for its
;;;;                                            resolutes (host-arg-setting,
;;;;                                            tools/ctil/resolute/common/setting.h)
;;;;   (:word "--name" var "X" "what" (W...))   VAR becomes the index of the next
;;;;                                            argument in the words W (strings);
;;;;                                            after them, :default "TEXT" what a
;;;;                                            refusal names as the default (else
;;;;                                            the first word)
;;;;   (:path "--name" var "X" "what")          VAR becomes the index of the next
;;;;                                            argument (a host path the machine
;;;;                                            reads with host-arg), arg-none
;;;;                                            when the option is not given; after
;;;;                                            "what", :needs (MODE...) names the
;;;;                                            modes (:mle, :lle) that need it
;;;;                                            (machine.lisp, "The options a mode
;;;;                                            needs")
;;;;   (:paths "--name" (v1 v2) "X Y" "what")    V1 and V2 become the indices of the
;;;;                                            next two arguments (host paths),
;;;;                                            arg-none when the option is not given
;;;;   (:path-range "--hda" "--hdz" var "X" "what")
;;;;                                            the names from the first to the
;;;;                                            second, their last letters a run
;;;;                                            (--hda, --hdb .. --hdz): each sets
;;;;                                            its element of the u32 array VAR
;;;;                                            (--hda element 0) as :path does;
;;;;                                            after "what", :rw RWVAR: each name
;;;;                                            and "-rw" (--hda-rw) sets the same
;;;;                                            element, and its element of the u32
;;;;                                            array RWVAR to 1 (the image written
;;;;                                            in place, src/dev/storage/blk)
;;;;   (:each "--name" fn "X" "what")          each time it is given, (FN I) with I
;;;;                                            the index of its value (the next
;;;;                                            argument): a repeatable option, its
;;;;                                            values the program's to keep. FN
;;;;                                            -> 0, or -1 after saying (with
;;;;                                            OPTION-ERROR) what is wrong
;;;;   (:path-opt "--name" var given "X" "what")
;;;;                                            GIVEN becomes 1; VAR the index of
;;;;                                            the next argument when there is one
;;;;                                            that is not an option (arg-none
;;;;                                            else): its value may be left out
;;;;   (:device "-device" "X" "what" (DRIVER...))
;;;;                                            QEMU's -device DRIVER[,PROP=VALUE]...:
;;;;                                            DRIVER is ("name" var "what" (PROP...)),
;;;;                                            VAR becomes 1 when it is named; PROP is
;;;;                                            ("name" var "what" :one-of (A B ...)) or
;;;;                                            :range (LO HI), VAR its number (decimal
;;;;                                            or 0x hex); a PROP not given keeps its
;;;;                                            VAR's own value (the default). Given
;;;;                                            again, a driver takes its new values
;;;;   (:arg var "X" "what")                    VAR becomes the index of the one
;;;;                                            argument that is not an option (a
;;;;                                            second one is refused)
;;;;   (:group "text")                          a line of the usage text: a title
;;;;                                            for the options after it
;;;;   (:refuse "--name" "why")                 an option this build left out
;;;;                                            (a switch off): refused with WHY,
;;;;                                            and no line of the usage text
;;;;   (:refuse-shorthand "--name" "why")       a shorthand the machine does not
;;;;                                            take (src/run/machine.lisp,
;;;;                                            "Shorthands"): refused with WHY, no
;;;;                                            line of the usage text, and never
;;;;                                            the option an unknown one is near
;;;;
;;;; Nothing wrong is taken silently: an option nobody declared, a value that
;;;; is missing, not a number or outside the option's values, and a second
;;;; argument are each refused in one line, the last the binary writes, on the
;;;; platform's error output (OPTION-ERROR), with the value given and, for an
;;;; unknown option, the declared one it is near.
;;;;
;;;; Everything is expanded at build time: an option's name is compared byte
;;;; by byte with the argument (ARG-IS), the usage text is one literal.

(in-package :run)

(defconstant arg-none #xFFFFFFFF)

(defmacro arg-is (i literal)
  "T when command-line argument I is the string LITERAL"
  (let ((v (gensym "I")))
    `(let ((,v ,i))
       (and ,@(loop for c across literal for k from 0
                    collect `(= (host-arg-byte ,v ,k) ,(char-code c)))
            (= (host-arg-byte ,v ,(length literal)) -1)))))

(defmacro setting-is (name literal)
  "T when the platform setting NAME was given the value LITERAL"
  `(and ,@(loop for c across literal for k from 0
                collect `(= (host-setting-byte ,name ,k) ,(char-code c)))
        (= (host-setting-byte ,name ,(length literal)) -1)))

(defun arg-length (i)
  "the length of command-line argument I, or -1 when there is none"
  (declare (type u32 i))
  (if (= (host-arg-byte i 0) -2)
      -1
      (let ((n 0))
        (declare (type u32 n))
        (loop while (>= (host-arg-byte i n) 0) do (setq n (+ n 1)))
        n)))

(declaim (type u32 *path-arg-len*))
(defparameter *path-arg-len* 0)

(defun stage-path-arg (i)
  "command-line argument I staged, a path -> its address, its length in *PATH-ARG-LEN* (0 when I is ARG-NONE)"
  (declare (type u32 i))
  (let ((p (stage-alloc 4096)))
    (setq *path-arg-len* (if (= i arg-none) 0 (wrap 32 (max 0 (host-arg i p 4096)))))
    p))

(defun digit-value (c base)
  "the value of character code C as a digit of BASE, or 255"
  (declare (type s32 c) (type u8 base))
  (let ((d (cond ((and (>= c 48) (<= c 57)) (- c 48))
                 ((and (>= c 97) (<= c 102)) (- c 87))
                 ((and (>= c 65) (<= c 70)) (- c 55))
                 (t 255))))
    (if (< d base) d 255)))

(defconstant arg-bad-number #xFFFFFFFFFFFFFFFF)

(defun arg-number (i)
  "command-line argument I as a number (decimal, or hex after #x or 0x;
   a k, M or G suffix multiplies by 10^3, 10^6, 10^9) -> ARG-BAD-NUMBER
   when it is not one"
  (declare (type u32 i))
  (let ((k 0) (base 10) (v 0) (digits 0))
    (declare (type u32 k digits) (type u8 base) (type u64 v))
    (when (and (or (= (host-arg-byte i 0) 35) (= (host-arg-byte i 0) 48))   ; "#x", "0x"
               (= (host-arg-byte i 1) 120))
      (setq k 2 base 16))
    (loop
      (let ((d (digit-value (host-arg-byte i k) base)))
        (when (= d 255) (return))
        (when (> v (floor (- arg-bad-number 16) base)) (return-from arg-number arg-bad-number))
        (setq v (+ (* v base) d) k (+ k 1) digits (+ digits 1))))
    (let* ((c (host-arg-byte i k))
           (scale (cond ((= c 107) 1000) ((= c 77) 1000000) ((= c 71) 1000000000) (t 1))))
      (declare (type u64 scale))
      (when (> scale 1) (setq k (+ k 1)))
      (if (or (= digits 0) (/= (host-arg-byte i k) -1) (> v (floor (- arg-bad-number 1) scale)))
          arg-bad-number
          (* v scale)))))

(defun arg-mib (i)
  "command-line argument I as a memory size in MiB, as QEMU's -m reads it: a decimal number of MiB, or with
   a suffix M, G or T (or m, g, t) of MiB, GiB or TiB -> ARG-BAD-NUMBER when it is not one"
  (declare (type u32 i))
  (let ((k 0) (v 0) (digits 0))
    (declare (type u32 k digits) (type u64 v))
    (loop
      (let ((d (digit-value (host-arg-byte i k) 10)))
        (when (= d 255) (return))
        (when (> v #xFFFFFFFF) (return-from arg-mib arg-bad-number))
        (setq v (+ (* v 10) d) k (+ k 1) digits (+ digits 1))))
    (let* ((c (logior (host-arg-byte i k) 32))
           (scale (cond ((= c 109) 1) ((= c 103) 1024) ((= c 116) 1048576) (t 0))))
      (declare (type u64 scale))
      (cond ((= scale 0) (setq scale 1))
            (t (setq k (+ k 1))))
      (if (or (= digits 0) (/= (host-arg-byte i k) -1))
          arg-bad-number
          (* v scale)))))

(defmacro arg-word-at (i k literal)
  "T when command-line argument I has the string LITERAL at byte K"
  (let ((v (gensym "I")) (s (gensym "K")))
    `(let ((,v ,i) (,s ,k))
       (declare (type u32 ,v ,s))
       (and ,@(loop for c across literal for j from 0
                    collect `(= (host-arg-byte ,v (+ ,s ,j)) ,(char-code c)))))))

(declaim (type u32 *arg-end*))
(defparameter *arg-end* 0 "ARG-NUMBER-FROM's end: the byte after the number")

(defun arg-number-from (i k)
  "the number (decimal, or hex after 0x or #x) at byte K of command-line argument I, ended by a comma or the
   argument's end -> ARG-BAD-NUMBER when there is none or it is too large for 32 bits; *ARG-END* the byte after it"
  (declare (type u32 i k))
  (let ((at k) (base 10) (v 0) (digits 0))
    (declare (type u32 at digits) (type u8 base) (type u64 v))
    (when (and (or (= (host-arg-byte i at) 35) (= (host-arg-byte i at) 48)) (= (host-arg-byte i (+ at 1)) 120))
      (setq at (+ at 2) base 16))
    (loop
      (let ((d (digit-value (host-arg-byte i at) base)))
        (when (= d 255) (return))
        (setq v (+ (* v base) d) at (+ at 1) digits (+ digits 1))
        (when (> v #xFFFFFFFF) (return-from arg-number-from arg-bad-number))))
    (setq *arg-end* at)
    (let ((c (host-arg-byte i at)))
      (if (or (= digits 0) (not (or (= c 44) (= c -1)))) arg-bad-number v))))

(defun device-usage (o)
  "the usage lines of a :device option, at build time"
  (let ((s (usage-line (second o) (third o) (fourth o))))
    (dolist (d (fifth o) s)
      (setq s (concatenate 'string s (format nil "      ~A: ~A~%" (first d) (third d))))
      (dolist (p (fourth d))
        (setq s (concatenate 'string s (format nil "        ~A=N  ~A~%" (first p) (third p))))))))

(defun device-parse (o i parse)
  "the parse clause of a :device option, at build time: the driver's name, then each PROP=VALUE after a comma"
  (let ((a (gensym "A")) (k (gensym "K")) (opt (second o)))
    `((arg-is ,i ,opt)
      (when (= (host-arg-byte (+ ,i 1) 0) -2)
        (option-error (host-write-string ,(format nil "~A needs a driver (~A), and the command line ends after it" opt (third o))))
        (return -1))
      (let ((,a (+ ,i 1)) (,k 0))
        (declare (type u32 ,a ,k))
        (cond
          ,@(loop for d in (fifth o)
                  collect
                  (let ((name (first d)))
                    `((and (arg-word-at ,a 0 ,name)
                           (or (= (host-arg-byte ,a ,(length name)) 44) (= (host-arg-byte ,a ,(length name)) -1)))
                      (setq ,(second d) 1 ,k ,(length name))
                      (loop while (= (host-arg-byte ,a ,k) 44) do
                        (setq ,k (+ ,k 1))
                        (cond
                          ,@(loop for p in (fourth d)
                                  collect
                                  (let* ((pn (format nil "~A=" (first p)))
                                         (one-of (getf (nthcdr 3 p) :one-of)) (range (getf (nthcdr 3 p) :range))
                                         (values (cond (one-of (format nil "~{~A~^, ~}"
                                                                     (mapcar (lambda (x) (if (> x 255) (format nil "0x~(~X~)" x) (format nil "~D" x)))
                                                                             one-of)))
                                                       (range (format nil "~D to ~D" (first range) (second range)))
                                                       (t "a number"))))
                                    `((arg-word-at ,a ,k ,pn)
                                      (let ((n (arg-number-from ,a (+ ,k ,(length pn)))))
                                        (declare (type u64 n))
                                        (when (or (= n arg-bad-number)
                                                  ,@(when one-of `((not (or ,@(mapcar (lambda (x) `(= n ,x)) one-of)))))
                                                  ,@(when range `((< n ,(first range)) (> n ,(second range)))))
                                          (option-error
                                            (host-write-string ,(format nil "~A ~A: ~A takes ~A, in '" opt name (first p) values))
                                            (say-arg ,a)
                                            (host-write-string "'"))
                                          (return-from ,parse -1))
                                        (setq ,(second p) n ,k *arg-end*)))))
                          (t (option-error
                               (host-write-string ,(format nil "~A ~A takes the properties ~{~A~^, ~}, in '" opt name
                                                           (mapcar #'first (fourth d))))
                               (say-arg ,a)
                               (host-write-string "'"))
                             (return-from ,parse -1))))
                      (unless (= (host-arg-byte ,a ,k) -1)
                        (option-error (host-write-string ,(format nil "~A ~A: a property is PROP=VALUE after a comma, in '" opt name))
                                      (say-arg ,a) (host-write-string "'"))
                        (return-from ,parse -1)))))
          (t (option-error
               (host-write-string ,(format nil "~A takes the drivers ~{~A~^, ~}, and was given '" opt (mapcar #'first (fifth o))))
               (say-arg ,a)
               (host-write-string "'"))
             (return-from ,parse -1))))
      (setq ,i (+ ,i 2)))))

(defun say-arg (i)
  "print command-line argument I"
  (declare (type u32 i))
  (let ((k 0))
    (declare (type u32 k))
    (loop
      (let ((c (host-arg-byte i k)))
        (when (< c 0) (return))
        (host-write-char c)
        (setq k (+ k 1))))))

(defmacro option-error (&rest body)
  "say an error of the command line: BODY writes it, between the binary's name and where the options are listed,
   as one line of the platform's error output"
  `(progn
     (host-console-error 1)
     (host-write-string "kit: ")
     ,@body
     (host-write-string "; kit --help lists the options")
     (host-newline)
     (host-console-error 0)
     nil))

(defmacro arg-near (i length literal)
  "how near command-line argument I, of LENGTH bytes, is to the string LITERAL: the bytes they share at their
   starts and at their ends when the rest of the longer one is at most 2 bytes and they share more than the
   two dashes, else 0"
  (let ((v (gensym "I")) (a (gensym "A")) (head (gensym "HEAD")) (tail (gensym "TAIL"))
        (n (length literal)))
    (let ((heads n) (tails n))
      (loop for k from (- n 1) downto 0
            do (setq heads `(if (= (host-arg-byte ,v ,k) ,(char-code (char literal k))) ,heads ,k)))
      ;; J bytes agree at the ends so far: the next one back
      (loop for j from (- n 1) downto 0
            do (setq tails `(if (and (> ,a ,j)
                                     (= (host-arg-byte ,v (- ,a ,(+ j 1))) ,(char-code (char literal (- n 1 j)))))
                                ,tails
                                ,j)))
      `(let* ((,v ,i) (,a ,length) (,head ,heads) (,tail ,tails))
         (declare (type u32 ,v ,a ,head ,tail))
         (if (and (> ,head 2) (>= (+ ,head ,tail 2) (max ,a ,n)))
             (+ ,head ,tail)
             0)))))

(defun range-names (first last)
  "the option names from FIRST to LAST, the same but their last letters, at build time: (\"--hda\" .. \"--hdz\")"
  (let ((stem (subseq first 0 (1- (length first)))))
    (assert (and (= (length first) (length last)) (string= stem (subseq last 0 (1- (length last))))
                 (char<= (char first (1- (length first))) (char last (1- (length last))))))
    (loop for c from (char-code (char first (1- (length first)))) to (char-code (char last (1- (length last))))
          collect (format nil "~A~C" stem (code-char c)))))

(defun usage-line (option meta what)
  "the usage line of an option, at build time"
  (let ((left (if meta (format nil "~A ~A" option meta) option)))
    (format nil "  ~22A ~A~%" left what)))

(defun number-values (o)
  "what a :number option's declaration says of its values, at build time -> (TEST TEXT): TEST a form over N
   that is true when N is not one of them, TEXT the words for them; nil when it takes any number"
  (let ((range (getf (nthcdr 5 o) :range)) (one-of (getf (nthcdr 5 o) :one-of)))
    (cond ((and range (null (second range)))
           (list `(< n ,(first range)) (format nil "~D or more" (first range))))
          (range
           (list `(or (< n ,(first range)) (> n ,(second range)))
                 (format nil "~D to ~D" (first range) (second range))))
          (one-of
           (list `(not (or ,@(mapcar (lambda (v) `(= n ,v)) one-of)))
                 (format nil "~{~D~^ or ~}" one-of)))
          (t nil))))

(defun word-list (words)
  "WORDS (strings) as \"a, b or c\", at build time"
  (let ((s "") (n (length words)))
    (loop for w in words for k from 0
          do (setq s (concatenate 'string s (cond ((= k 0) "") ((= k (- n 1)) " or ") (t ", ")) w)))
    s))

(defun word-default (o) "a :word option's default as its usage says it: :default, else its first word"
  (getf (nthcdr 6 o) :default (first (sixth o))))

(defmacro define-options (parse usage &rest options)
  (let ((i (intern "I")) (text "")
        (named (remove-if (lambda (o) (member (first o) '(:arg :group))) options))
        (near-ones (remove-if (lambda (o) (member (first o) '(:arg :group :refuse-shorthand))) options)))
    (dolist (o options)
      (setq text (concatenate 'string text
                              (ecase (first o)
                                (:flag (usage-line (second o) nil (fourth o)))
                                (:number (usage-line (second o) (fourth o) (fifth o)))
                                (:word (usage-line (second o) (fourth o) (fifth o)))
                                ;; a setting's line names its variable too: either sets it
                                (:setting (usage-line (second o) (fourth o)
                                                      (format nil "~A [KIT_~A]" (fifth o) (third o))))
                                (:path (usage-line (second o) (fourth o) (fifth o)))
                                (:paths (usage-line (second o) (fourth o) (fifth o)))
                                (:path-range
                                 (concatenate 'string
                                              (usage-line (format nil "~A..~A" (second o) (third o)) (fifth o) (sixth o))
                                              (if (getf (nthcdr 6 o) :rw)
                                                  (usage-line (format nil "~A-rw..~A-rw" (second o) (third o)) (fifth o)
                                                              "the same, the image written in place: no overlay")
                                                  "")))
                                (:path-opt (usage-line (second o) (format nil "[~A]" (fifth o)) (sixth o)))
                                (:each (usage-line (second o) (fourth o) (format nil "~A (repeatable)" (fifth o))))
                                (:rest (usage-line (second o) (fourth o) (fifth o)))
                                (:device (device-usage o))
                                ;; "IMAGE: what it is" in a declaration: the name is the line's start already
                                (:arg (let* ((what (fourth o)) (name (format nil "~A: " (third o)))
                                             (at (mismatch name what)))
                                        (usage-line (third o) nil
                                                    (if (or (null at) (= at (length name))) (subseq what (length name)) what))))
                                (:group (format nil "~A~%" (second o)))
                                (:refuse "")
                                (:refuse-shorthand "")))))
    (let ((positional (find :arg options :key #'first)))
      `(progn
         (defun ,usage ()
           (host-write-string ,text)
           nil)
         (defun ,parse ()
           (let ((,i 0))
             (declare (type u32 ,i))
             (loop
               (when (= (host-arg-byte ,i 0) -2)
                 (return 0))
               (cond
                 ,@(loop for o in named
                         when (eq (first o) :path-range)
                           append (loop for name in (range-names (second o) (third o)) for k from 0
                                        collect `((arg-is ,i ,name)
                                                  (when (= (host-arg-byte (+ ,i 1) 0) -2)
                                                    (option-error
                                                      (host-write-string ,(format nil "~A needs a value (~A), and the command line ends after it"
                                                                                  name (fifth o))))
                                                    (return -1))
                                                  (setf (aref ,(fourth o) ,k) (+ ,i 1))
                                                  ,@(when (getf (nthcdr 6 o) :rw)
                                                      `((setf (aref ,(getf (nthcdr 6 o) :rw) ,k) 0)))
                                                  (setq ,i (+ ,i 2))))
                           and append (when (and (eq (first o) :path-range) (getf (nthcdr 6 o) :rw))
                                        (loop for name in (range-names (second o) (third o)) for k from 0
                                              collect `((arg-is ,i ,(format nil "~A-rw" name))
                                                        (when (= (host-arg-byte (+ ,i 1) 0) -2)
                                                          (option-error
                                                            (host-write-string ,(format nil "~A-rw needs a value (~A), and the command line ends after it"
                                                                                        name (fifth o))))
                                                          (return -1))
                                                        (setf (aref ,(fourth o) ,k) (+ ,i 1)
                                                              (aref ,(getf (nthcdr 6 o) :rw) ,k) 1)
                                                        (setq ,i (+ ,i 2)))))
                         else
                         collect
                         (ecase (first o)
                           (:flag `((arg-is ,i ,(second o)) (setq ,(third o) 1 ,i (+ ,i 1))))
                           (:number
                            (let* ((limits (number-values o)) (outside (first limits)) (values (second limits)))
                              `((arg-is ,i ,(second o))
                                (when (= (host-arg-byte (+ ,i 1) 0) -2)
                                  (option-error
                                    (host-write-string ,(format nil "~A needs a number, and the command line ends after it"
                                                                (second o))))
                                  (return -1))
                                (let ((n (,(if (eq (getf (nthcdr 5 o) :unit) :mib) 'arg-mib 'arg-number) (+ ,i 1))))
                                  (declare (type u64 n))
                                  (when (= n arg-bad-number)
                                    (option-error
                                      (host-write-string ,(format nil "~A needs a number, and was given '" (second o)))
                                      (say-arg (+ ,i 1))
                                      (host-write-string "'"))
                                    (return -1))
                                  ,@(when outside
                                      `((when ,outside
                                          (option-error
                                            (host-write-string ,(format nil "~A takes ~A, and was given " (second o) values))
                                            (say-arg (+ ,i 1)))
                                          (return -1))))
                                  (setq ,(third o) n ,i (+ ,i 2))))))
                           (:word
                            `((arg-is ,i ,(second o))
                              (when (= (host-arg-byte (+ ,i 1) 0) -2)
                                (option-error
                                  (host-write-string ,(format nil "~A needs ~A, and the command line ends after it"
                                                              (second o) (word-list (sixth o)))))
                                (return -1))
                              (cond
                                ,@(loop for w in (sixth o) for k from 0
                                        collect `((arg-is (+ ,i 1) ,w) (setq ,(third o) ,k)))
                                (t (option-error
                                     (host-write-string ,(format nil "~A takes ~A (default ~A), and was given '" (second o)
                                                                 (word-list (sixth o)) (word-default o)))
                                     (say-arg (+ ,i 1))
                                     (host-write-string "'"))
                                   (return -1)))
                              (setq ,i (+ ,i 2))))
                           (:path
                            `((arg-is ,i ,(second o))
                              (when (= (host-arg-byte (+ ,i 1) 0) -2)
                                (option-error
                                  (host-write-string ,(format nil "~A needs a value (~A), and the command line ends after it"
                                                              (second o) (fourth o))))
                                (return -1))
                              (setq ,(third o) (+ ,i 1) ,i (+ ,i 2))))
                           (:each
                            `((arg-is ,i ,(second o))
                              (when (= (host-arg-byte (+ ,i 1) 0) -2)
                                (option-error
                                  (host-write-string ,(format nil "~A needs a value (~A), and the command line ends after it"
                                                              (second o) (fourth o))))
                                (return -1))
                              (when (/= (,(third o) (+ ,i 1)) 0)
                                (return -1))
                              (setq ,i (+ ,i 2))))
                           (:path-opt
                            `((arg-is ,i ,(second o))
                              (setq ,(fourth o) 1)
                              (if (or (= (host-arg-byte (+ ,i 1) 0) -2) (= (host-arg-byte (+ ,i 1) 0) 45))
                                  (setq ,(third o) arg-none ,i (+ ,i 1))
                                  (setq ,(third o) (+ ,i 1) ,i (+ ,i 2)))))
                           (:paths
                            `((arg-is ,i ,(second o))
                              (when (or (= (host-arg-byte (+ ,i 1) 0) -2) (= (host-arg-byte (+ ,i 2) 0) -2))
                                (option-error
                                  (host-write-string ,(format nil "~A needs two values (~A), and the command line ends before them"
                                                              (second o) (fourth o))))
                                (return -1))
                              (setq ,(first (third o)) (+ ,i 1) ,(second (third o)) (+ ,i 2) ,i (+ ,i 3))))
                           ;; (:rest "--" VAR "ARGS" "what"): the arguments after it are the program's, the first
                           ;; one's index in VAR (arg-none when it gave none); the kit reads no option past it
                           (:rest
                            `((arg-is ,i ,(second o))
                              (setq ,i (+ ,i 1))
                              (unless (= (host-arg-byte ,i 0) -2)
                                (setq ,(third o) ,i))
                              (loop (when (= (host-arg-byte ,i 0) -2) (return)) (setq ,i (+ ,i 1)))))
                           (:device (device-parse o i parse))
                           (:refuse
                            `((arg-is ,i ,(second o))
                              (option-error (host-write-string ,(third o)))
                              (return -1)))
                           (:refuse-shorthand
                            `((arg-is ,i ,(second o))
                              (option-error (host-write-string ,(third o)))
                              (return -1)))
                           (:setting
                            `((arg-is ,i ,(second o))
                              (when (/= (host-arg-setting ,(third o) (+ ,i 1)) 0)
                                (option-error
                                  (host-write-string ,(format nil "~A needs a value (~A), and the command line ends after it"
                                                              (second o) (fourth o))))
                                (return -1))
                              (setq ,i (+ ,i 2))))))
                 ((= (host-arg-byte ,i 0) 45)                 ; "-": an option nobody declared
                  (let ((best 0) (which 0) (len (arg-length ,i)))
                    (declare (type u32 best which len))
                    ,@(loop for o in near-ones for k from 1
                            collect `(let ((near (arg-near ,i len ,(second o))))
                                       (declare (type u32 near))
                                       (when (> near best) (setq best near which ,k))))
                    (option-error
                      (host-write-string "unknown option ")
                      (say-arg ,i)
                      (case which
                        ,@(loop for o in near-ones for k from 1
                                collect `(,k (host-write-string ,(format nil " (did you mean ~A?)" (second o)))))
                        (otherwise nil))))
                  (return -1))
                 (t
                  ,(if positional
                       `(progn
                          (when (/= ,(second positional) arg-none)
                            (option-error
                              (host-write-string ,(format nil "a second ~A, '" (third positional)))
                              (say-arg ,i)
                              (host-write-string "', after '")
                              (say-arg ,(second positional))
                              (host-write-string ,(format nil "': one ~A is taken, and an option's value goes right after the option"
                                                          (third positional))))
                            (return -1))
                          (setq ,(second positional) ,i ,i (+ ,i 1)))
                       `(progn (option-error
                                 (host-write-string "unexpected argument '")
                                 (say-arg ,i)
                                 (host-write-string "'"))
                               (return -1))))))))))))
