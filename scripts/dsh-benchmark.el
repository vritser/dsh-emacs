;;; dsh-benchmark.el --- Paired offline performance checks -*- lexical-binding: t; -*-
;; Package-Requires: ((emacs "28.1"))

;; emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- COMMAND
;;   replay [SOURCE]          one checked sample
;;   baseline DIR [SOURCE]    freeze sources and a sample in a new DIR
;;   compare DIR [SOURCE]     remeasure DIR against SOURCE in fresh processes
;; stdout is JSON.  Exit 0 pass, 1 regression, 2 invalid run, 3 inconclusive.

(require 'cl-lib)
(require 'json)
(require 'subr-x)

(defconst dsh-bench--driver (file-truename load-file-name))
(defconst dsh-bench--worker
  (expand-file-name "dsh-replay.el" (file-name-directory dsh-bench--driver)))

(defconst dsh-bench--scenarios
  '((control renders) (hidden renders) (snapshot)
    (split pauses deferred) (stream pauses deferred))
  "Each scenario's additional work counters, all lower is better.")

(defconst dsh-bench--order '(ab ba ba ab ab ba)
  "Run both sides once per pair, balancing who starts.")

(defun dsh-bench--digest (files)
  "Fingerprint FILES by basename and literal content, independent of path."
  (secure-hash
   'sha256
   (mapconcat
    (lambda (file)
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally file)
        (concat (file-name-nondirectory file) " "
                (secure-hash 'sha256 (current-buffer)))))
    files "\n")))

(defun dsh-bench--snapshot (source target)
  "Copy only package sources from SOURCE into a fresh TARGET and hash them."
  (unless (file-regular-p (expand-file-name "dsh-emacs.el" source))
    (error "No dsh-emacs.el in %s" source))
  (make-directory target)
  (dsh-bench--digest
   (cl-loop for name in (directory-files source nil "\\`dsh-emacs.*\\.el\\'")
            for file = (expand-file-name name target)
            do (copy-file (expand-file-name name source) file)
            collect file)))

(defun dsh-bench--read-json ()
  "Read exactly one JSON object from the current buffer."
  (goto-char (point-min))
  (let* ((json-object-type 'alist)
         (json-key-type 'symbol)
         (value (json-read)))
    (skip-chars-forward " \t\r\n")
    (unless (and (consp value) (eobp))
      (error "Invalid benchmark JSON"))
    value))

(defun dsh-bench--check (sample)
  "Reject incomplete or nonsensical SAMPLE data before comparison."
  (unless (alist-get 'environment sample)
    (error "Missing replay environment"))
  (pcase-dolist (`(,scenario . ,counters) dsh-bench--scenarios)
    (dolist (metric (append '(ms cpu-ms conses gcs gc-ms) counters))
      (let ((value (alist-get metric (alist-get scenario sample))))
        (unless (if (memq metric '(ms cpu-ms gc-ms))
                    (and (numberp value) (<= 0 value) (< value 1.0e+INF))
                  (wholenump value))
          (error "Invalid %s/%s value %S" scenario metric value)))))
  sample)

(defun dsh-bench--sample (dir)
  "Run the same replay script against only DIR in a new Emacs."
  (with-temp-buffer
    (let* ((default-directory (file-name-as-directory dir))
           (coding-system-for-read 'utf-8-unix)
           (status (call-process
                    (expand-file-name invocation-name invocation-directory)
                    nil t nil "-Q" "--batch" "-L" dir
                    "-l" dsh-bench--worker "-f" "dsh-bench-replay")))
      (unless (equal status 0)
        (error "Replay in %s exited %s\n%s" dir status (buffer-string)))
      (condition-case err
          (dsh-bench--check (dsh-bench--read-json))
        (error (error "Invalid replay in %s (%s)\n%s"
                      dir (error-message-string err) (buffer-string)))))))

(defun dsh-bench--median (values)
  "Return the median without reordering the recorded VALUES."
  (let* ((sorted (sort (copy-sequence values) #'<))
         (n (length sorted)))
    (/ (+ (nth (/ (1- n) 2) sorted) (nth (/ n 2) sorted)) 2.0)))

(defun dsh-bench--judge (metric a b)
  "Judge METRIC on the six corresponding A and B observations.
Require five pairs beyond both allowances for a directional claim.
Two to four slower pairs warrant investigation, even on a faster median."
  (unless (= (length a) (length b) (length dsh-bench--order))
    (error "Incomplete %s comparison" metric))
  (pcase-let* ((`(,relative ,floor)
                (pcase metric
                  ((or 'ms 'cpu-ms) '(0.20 1.0))
                  ('conses '(0.10 1000))
                  (_ '(0 0))))
               (delta (cl-mapcar #'- b a))
               (limits (mapcar (lambda (x) (max floor (* x relative))) a))
               (slower (cl-loop for d in delta for limit in limits
                                count (> d limit)))
               (faster (cl-loop for d in delta for limit in limits
                                count (< d (- limit)))))
    `((a . ,(dsh-bench--median a))
      (b . ,(dsh-bench--median b))
      (delta . ,(dsh-bench--median delta))
      (slower . ,slower) (faster . ,faster)
      (verdict . ,(cond ((>= slower 5) "regression")
                        ((>= faster 5) "improved")
                        ((>= slower 2) "inconclusive")
                        (t "stable"))))))

(defun dsh-bench--compare (a b environment)
  "Remeasure frozen trees A and B in the baseline ENVIRONMENT."
  (let (pairs rows verdicts)
    (dolist (order dsh-bench--order)
      (let* ((ab (eq order 'ab))
             (first (dsh-bench--sample (if ab a b)))
             (second (dsh-bench--sample (if ab b a))))
        (dolist (sample (list first second))
          (unless (equal environment (alist-get 'environment sample))
            (error "Replay environment differs from baseline")))
        (push `((order . ,(symbol-name order))
                (a . ,(if ab first second))
                (b . ,(if ab second first)))
              pairs)))
    (setq pairs (nreverse pairs))
    (pcase-dolist (`(,scenario . ,counters) dsh-bench--scenarios)
      (dolist (metric (append '(ms cpu-ms conses) counters))
        (let* ((values
                (lambda (side)
                  (cl-loop for pair in pairs
                           for sample = (alist-get side pair)
                           collect (alist-get metric (alist-get scenario sample)))))
               (row (dsh-bench--judge metric (funcall values 'a)
                                      (funcall values 'b))))
          (push (alist-get 'verdict row) verdicts)
          (push `((scenario . ,(symbol-name scenario))
                  (metric . ,(symbol-name metric)) ,@row)
                rows))))
    `((verdict . ,(cond ((member "regression" verdicts) "regression")
                        ((member "inconclusive" verdicts) "inconclusive")
                        (t "pass")))
      (metrics . ,(vconcat (nreverse rows)))
      (pairs . ,(vconcat pairs)))))

(defun dsh-bench--run (command source dir)
  "Run COMMAND on SOURCE, using DIR for baseline storage when applicable."
  (let* ((work (make-temp-file "dsh-bench-" t))
         (a (expand-file-name "a" work))
         (b (expand-file-name "b" work))
         (record (when dir (expand-file-name "baseline.json" dir)))
         (frozen (when dir (expand-file-name "source" dir))))
    (unwind-protect
        (let* ((suite (dsh-bench--digest (list dsh-bench--driver
                                               dsh-bench--worker)))
               (hash (dsh-bench--snapshot source b))
               (info `((suite . ,suite) (source . ,source) (sha256 . ,hash)
                       (utc . ,(format-time-string "%FT%TZ" nil t)))))
          (pcase command
            ("compare"
             (let* ((saved (with-temp-buffer
                             (insert-file-contents record)
                             (dsh-bench--read-json)))
                    (sample (dsh-bench--check (alist-get 'sample saved)))
                    (base (dsh-bench--snapshot frozen a)))
               (unless (equal suite (alist-get 'suite saved))
                 (error "Benchmark scripts have changed since capture"))
               (unless (equal base (alist-get 'sha256 saved))
                 (error "Frozen source differs from recorded baseline"))
               (append info `((baseline . ,base))
                       (dsh-bench--compare a b (alist-get 'environment sample)))))
            ((or "baseline" "replay")
             (when (and dir (file-exists-p dir))
               (error "Baseline directory exists: %s" dir))
             (let ((result (append info `((sample . ,(dsh-bench--sample b))))))
               (when dir
                 (make-directory dir)
                 (copy-directory b frozen)
                 (let ((coding-system-for-write 'utf-8-unix))
                   (with-temp-file record (insert (json-encode result) "\n"))))
               result))))
      (delete-directory work t))))

(defun dsh-bench-batch ()
  "Run the offline benchmark CLI and exit with the comparison status."
  (let* ((args (prog1 command-line-args-left (setq command-line-args-left nil)))
         (command (progn (when (equal (car args) "--") (pop args)) (pop args)))
         (dir (unless (equal command "replay") (pop args)))
         (root (expand-file-name ".." (file-name-directory dsh-bench--driver))))
    (condition-case err
        (progn
          (unless (and (or (equal command "replay")
                           (and dir (member command '("baseline" "compare"))))
                       (<= (length args) 1))
            (error "Expected replay [SOURCE] or baseline|compare DIR [SOURCE]"))
          (let* ((result (dsh-bench--run command
                                         (expand-file-name (or (car args) root))
                                         (and dir (expand-file-name dir))))
                 (verdict (alist-get 'verdict result))
                 (json-encoding-pretty-print t))
            (mapc (lambda (row)
                    (message "%-19s %12.3f -> %12.3f  %s"
                             (concat (alist-get 'scenario row) "/"
                                     (alist-get 'metric row))
                             (alist-get 'a row) (alist-get 'b row)
                             (alist-get 'verdict row)))
                  (alist-get 'metrics result))
            (when verdict (message "Overall %s" verdict))
            (princ (json-encode result))
            (terpri)
            (kill-emacs (pcase verdict
                          ("regression" 1) ("inconclusive" 3) (_ 0)))))
      (error
       (message "Benchmark failed: %s" (error-message-string err))
       (kill-emacs 2)))))

(provide 'dsh-benchmark)
;;; dsh-benchmark.el ends here
