;;; dsh-benchmark.el --- Paired offline performance checks -*- lexical-binding: t; -*-
;; Package-Requires: ((emacs "28.1"))

;; emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- COMMAND
;;   replay [SOURCE]          one checked sample
;;   baseline DIR [SOURCE]    freeze sources and a sample in a new DIR
;;   compare DIR [SOURCE]     remeasure DIR against SOURCE in fresh processes
;; Prefix COMMAND with "motion ENGINE-DIR" to use the graphical replay.
;; stdout is JSON.  Exit 0 pass, 1 regression, 2 invalid run, 3 inconclusive.

(require 'cl-lib)
(require 'json)
(require 'subr-x)

(defconst dsh-bench--driver (file-truename load-file-name))
(defconst dsh-bench--worker
  (expand-file-name "dsh-replay.el" (file-name-directory dsh-bench--driver)))

(defvar dsh-bench--motion-dir nil
  "Directory containing motion-line.el for a graphical replay.")

(defconst dsh-bench--scenarios
  '((control ms cpu-ms conses renders) (hidden ms cpu-ms conses renders)
    (snapshot ms cpu-ms conses) (split ms cpu-ms conses pauses deferred)
    (stream ms cpu-ms conses pauses deferred))
  "Offline metrics to compare, all lower is better.")

(defconst dsh-bench--motion-scenarios
  '((animation cpu-ms redisplays gap-p95-ms)
    (typing cpu-ms redisplays gap-p95-ms key-p95-ms slow-key-pct
            first-chunk-ms conses gcs gc-ms)
    (background cpu-ms redisplays))
  "GUI metrics to compare, all lower is better.")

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
  "Copy the selected package sources into a fresh TARGET and hash them."
  (unless (file-regular-p (expand-file-name "dsh-emacs.el" source))
    (error "No dsh-emacs.el in %s" source))
  (make-directory target)
  (let ((files (directory-files source t "\\`dsh-emacs.*\\.el\\'")))
    (when dsh-bench--motion-dir
      (push (expand-file-name "motion-line.el" dsh-bench--motion-dir) files))
    (dsh-bench--digest
     (cl-loop for file in files
              for dest = (expand-file-name (file-name-nondirectory file) target)
              do (copy-file file dest)
              collect dest))))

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

(defun dsh-bench--key-summary (keys)
  "Return nearest-rank P95 and percentage exceeding 20 ms for KEYS."
  (let ((n (length keys)))
    (list (nth (1- (ceiling (* 95 n) 100)) (sort (append keys nil) #'<))
          (/ (* 100.0 (cl-count-if (lambda (ms) (> ms 20)) keys)) n))))

(defun dsh-bench--check (sample)
  "Reject incomplete or nonsensical SAMPLE data before comparison."
  (unless (alist-get 'environment sample)
    (error "Missing replay environment"))
  (pcase-dolist (`(,scenario . ,metrics) dsh-bench--scenarios)
    (dolist (metric (append metrics (unless dsh-bench--motion-dir '(gcs gc-ms))))
      (let ((value (alist-get metric (alist-get scenario sample))))
        (unless (if (memq metric '(ms cpu-ms gc-ms gap-p95-ms key-p95-ms
                                      first-chunk-ms slow-key-pct))
                    (and (numberp value) (<= 0 value) (< value 1.0e+INF))
                  (wholenump value))
          (error "Invalid %s/%s value %S" scenario metric value)))))
  (when dsh-bench--motion-dir
    (unless (equal "t" (alist-get 'focus (alist-get 'environment sample)))
      (error "Replay requires a focused frame"))
    (let* ((typing (alist-get 'typing sample))
           (keys (alist-get 'keys-ms typing))
           (timer (alist-get 'timer-ms typing))
           (queue (alist-get 'queue-ms typing))
           (exec (alist-get 'exec-ms typing)))
      (dolist (times (list keys timer queue exec))
        (unless (and (vectorp times) (= (length times) 28)
                     (cl-every (lambda (ms)
                                 (and (numberp ms) (<= 0 ms) (< ms 1.0e+INF)))
                               times))
          (error "Expected 28 nonnegative key timings")))
      (dotimes (i 28)
        (unless (< (abs (- (aref keys i) (aref timer i)
                           (aref queue i) (aref exec i))) 0.01)
          (error "Inconsistent timing for key %d" (1+ i))))
      (pcase-let ((`(,p95 ,slow) (dsh-bench--key-summary keys)))
        (unless (and (= p95 (alist-get 'key-p95-ms typing))
                     (< (abs (- slow (alist-get 'slow-key-pct typing))) 1e-6))
          (error "Key statistics differ from measured delays")))))
  sample)

(defun dsh-bench--gui-process (emacs dir)
  "Run a bounded graphical EMACS against DIR and read its result file.
GUI builds need not send their output to the parent's pipe."
  (let* ((process-environment (copy-sequence process-environment))
         (out (make-temp-file (expand-file-name "motion-" dir)))
         (deadline (+ (float-time) 30))
         process)
    (unwind-protect
        (progn
          (setenv "DSH_BENCH_RESULT" out)
          (setq process
                (make-process :name "dsh-motion-benchmark" :noquery t
                              :connection-type 'pipe :buffer (current-buffer)
                              :sentinel #'ignore
                              :command (list emacs "-Q" "--no-splash" "-L" dir
                                             "-l" dsh-bench--worker
                                             "-f" "dsh-bench-motion-replay")))
          (while (process-live-p process)
            (when (> (float-time) deadline)
              (error "GUI replay timed out in %s: %s" dir (buffer-string)))
            (accept-process-output process 0.1))
          (when (> (file-attribute-size (file-attributes out)) 0)
            (erase-buffer)
            (insert-file-contents out))
          (process-exit-status process))
      (when (process-live-p process) (delete-process process))
      (delete-file out))))

(defun dsh-bench--sample (dir)
  "Run the same replay script against only DIR in a new Emacs."
  (with-temp-buffer
    (let* ((default-directory (file-name-as-directory dir))
           (coding-system-for-read 'utf-8-unix)
           (emacs (expand-file-name invocation-name invocation-directory))
           (status (if dsh-bench--motion-dir
                       (dsh-bench--gui-process emacs dir)
                     (call-process emacs nil t nil "-Q" "--batch" "-L" dir
                                   "-l" dsh-bench--worker "-f" "dsh-bench-replay"))))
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

(defun dsh-bench--limit (metric base)
  "Absolute allowance for METRIC given its BASE value."
  (pcase metric
    ('redisplays (max 4 (* 0.15 base)))
    ('gap-p95-ms (max 12 (* 0.20 base)))
    ((or 'key-p95-ms 'key-pooled-p95-ms) (max 8 (* 0.30 base)))
    ((or 'slow-key-pct 'slow-key-pooled-pct) 5)
    ('first-chunk-ms (max 8 (* 0.20 base)))
    ((guard (and dsh-bench--motion-dir (memq metric '(cpu-ms gc-ms))))
     (max 12 (* 0.20 base)))
    ((or 'ms 'cpu-ms) (max 1.0 (* 0.20 base)))
    ('conses (max 1000 (* 0.10 base)))
    (_ 0)))

(defun dsh-bench--judge (metric a b)
  "Judge METRIC on the six corresponding A and B observations.
Require five pairs beyond both allowances for a directional claim.
Two to four slower pairs warrant investigation, even on a faster median."
  (unless (= (length a) (length b) (length dsh-bench--order))
    (error "Incomplete %s comparison" metric))
  (let* ((delta (cl-mapcar #'- b a))
         (limits (mapcar (lambda (x) (dsh-bench--limit metric x)) a))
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
    (pcase-dolist (`(,scenario . ,metrics) dsh-bench--scenarios)
      (dolist (metric metrics)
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
    (when dsh-bench--motion-dir
      ;; Several late keys can belong to a single stall.  Pooling can
      ;; flag that stall, but cannot establish a repeatable regression.
      (let ((pooled
             (lambda (side)
               (dsh-bench--key-summary
                (cl-loop for pair in pairs
                         for typing = (alist-get 'typing (alist-get side pair))
                         append (append (alist-get 'keys-ms typing) nil))))))
        (cl-loop for metric in '(key-pooled-p95-ms slow-key-pooled-pct)
                 for base in (funcall pooled 'a)
                 for value in (funcall pooled 'b)
                 for delta = (- value base)
                 for verdict = (if (> delta (dsh-bench--limit metric base))
                                   "inconclusive" "stable")
                 do (push verdict verdicts)
                 (push `((scenario . "typing") (metric . ,(symbol-name metric))
                         (a . ,base) (b . ,value) (delta . ,delta)
                         (verdict . ,verdict))
                       rows))))
    `((verdict . ,(cond ((member "regression" verdicts) "regression")
                        ((member "inconclusive" verdicts) "inconclusive")
                        (t "pass")))
      (metrics . ,(vconcat (nreverse rows)))
      (pairs . ,(vconcat pairs)))))

(defun dsh-bench--run (command source dir)
  "Run COMMAND on SOURCE, using DIR for baseline storage when applicable."
  (let* ((dsh-bench--worker
          (if dsh-bench--motion-dir
              (expand-file-name "dsh-motion-replay.el"
                                (file-name-directory dsh-bench--driver))
            dsh-bench--worker))
         (dsh-bench--scenarios (if dsh-bench--motion-dir
                                   dsh-bench--motion-scenarios
                                 dsh-bench--scenarios))
         (work (make-temp-file "dsh-bench-" t))
         (a (expand-file-name "a" work))
         (b (expand-file-name "b" work))
         (record (when dir (expand-file-name "baseline.json" dir)))
         (frozen (when dir (expand-file-name "source" dir))))
    (unwind-protect
        (let* ((suite (dsh-bench--digest (list dsh-bench--driver
                                               dsh-bench--worker)))
               (hash (dsh-bench--snapshot source b))
               (info `((suite . ,suite) (source . ,source) (sha256 . ,hash)
                       ,@(when dsh-bench--motion-dir
                           `((motion-line . ,(expand-file-name dsh-bench--motion-dir))))
                       (utc . ,(format-time-string "%FT%TZ" nil t)))))
          (pcase command
            ("compare"
             (let* ((saved (with-temp-buffer
                             (insert-file-contents record)
                             (dsh-bench--read-json)))
                    (sample (dsh-bench--check (alist-get 'sample saved)))
                    (base (let ((dsh-bench--motion-dir
                                 (and dsh-bench--motion-dir frozen)))
                            (dsh-bench--snapshot frozen a))))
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
         (_separator (when (equal (car args) "--") (pop args)))
         (dsh-bench--motion-dir
          (when (equal (car args) "motion") (pop args) (pop args)))
         (command (pop args))
         (dir (unless (equal command "replay") (pop args)))
         (root (expand-file-name ".." (file-name-directory dsh-bench--driver))))
    (condition-case err
        (progn
          (unless (and (or (equal command "replay")
                           (and dir (member command '("baseline" "compare"))))
                       (<= (length args) 1))
              (error "Expected [motion ENGINE] replay or baseline|compare DIR, then optional SOURCE"))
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
