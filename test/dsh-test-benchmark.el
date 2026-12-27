;;; dsh-test-benchmark.el --- Offline performance checks -*- lexical-binding: t; -*-
;; Package-Requires: ((emacs "28.1"))

(require 'dsh-test-support)
(eval-and-compile
  (let ((load-path (cons (expand-file-name "scripts" dsh-emacs-test-root)
                         load-path)))
    (require 'dsh-benchmark)
    (require 'dsh-motion-replay)
    (require 'dsh-replay)))

(ert-deftest dsh-emacs-test-benchmark-motion-samples ()
  :tags '(dsh-unit)
  ;; Count gaps between moving frames only, excluding the wrap and holds.
  (should (equal (dsh-bench--moving-gaps
                  '((7 . 0) (8 . 1) (10 . 3) (45 . 7) (54 . 8)
                    (8 . 9) (9 . 10)))
                 '(2000 4000 1000)))
  (should (= 19 (dsh-bench--p95 (number-sequence 1 20))))
  (let ((dsh-bench--motion-dir "engine")
        (dsh-bench--scenarios dsh-bench--motion-scenarios))
    (should-error
     (dsh-bench--check '((environment (gui . "ns"))
                         (animation (cpu-ms . 1) (redisplays . 2)
                                    (gap-p95-ms . 60))
                         (typing (cpu-ms . 1) (redisplays . 2)
                                 (gap-p95-ms . 70))
                         (background (cpu-ms . 1) (redisplays . 2)))))
    (pcase-dolist (`(,metric ,base ,limit)
                   '((key-p95-ms 10 18) (gap-p95-ms 80 96)
                     (redisplays 100 115) (cpu-ms 1 13)))
      (let ((a (make-list 6 base)))
        (should (equal "stable" (alist-get 'verdict
                                           (dsh-bench--judge
                                            metric a (make-list 6 limit)))))
        (should (equal "regression" (alist-get 'verdict
                                               (dsh-bench--judge
                                                metric a (make-list 6 (1+ limit))))))))))

(ert-deftest dsh-emacs-test-benchmark-freezes-motion-line-on-both-sides ()
  :tags '(dsh-unit)
  (let* ((root (make-temp-file "dsh-motion-test-" t))
         (dir (expand-file-name "base" root))
         (engine (expand-file-name "motion-line.el" root))
         (dsh-bench--motion-dir root)
         seen)
    (unwind-protect
        (cl-letf (((symbol-function 'dsh-bench--gui-process)
                   (lambda (_emacs source)
                     (push (with-temp-buffer
                             (insert-file-contents (expand-file-name
                                                    "motion-line.el" source))
                             (buffer-string)) seen)
                     (insert (json-encode
                              (cons '(environment (gui . "test"))
                                    (cl-loop for (phase . metrics)
                                             in dsh-bench--motion-scenarios
                                             collect (cons phase
                                                           (cl-loop for m in metrics
                                                                    collect (cons m 1)))))))
                     0)))
          (with-temp-file (expand-file-name "dsh-emacs.el" root) (insert "; DSH"))
          (with-temp-file engine (insert "a"))
          (dsh-bench--run "baseline" root dir)
          (with-temp-file engine (insert "b"))
          (should (equal "pass" (alist-get 'verdict
                                           (dsh-bench--run "compare" root dir))))
          (should (equal "aabbabaababba" (apply #'concat (reverse seen))))
          (with-temp-file (expand-file-name "source/motion-line.el" dir)
            (insert "modified"))
          (should-error (dsh-bench--run "compare" root dir))
          (should (= 13 (length seen))))
      (delete-directory root t))))

(ert-deftest dsh-emacs-test-benchmark-paired-thresholds ()
  :tags '(dsh-unit)
  (let ((a '(10 10 10 10 10 10)))
    (pcase-dolist (`(,values ,expected)
                   '(((12 12 12 12 12 90) "stable")
                     ((13 13 13 10 10 10) "inconclusive")
                     ((13 13 13 13 13 10) "regression")
                     ((7 7 7 7 7 11) "improved")))
      (should (equal expected (alist-get 'verdict
                                         (dsh-bench--judge 'ms a values)))))
    (should-error (dsh-bench--judge 'ms a '(1 2)))
    (should-error (dsh-bench--judge 'ms nil nil)))
  (let ((zero (make-list 6 0)) (one (make-list 6 1)))
    (should (equal "stable" (alist-get 'verdict (dsh-bench--judge 'ms zero one))))
    (should (equal "regression"
                   (alist-get 'verdict (dsh-bench--judge 'renders zero one)))))
  (let* ((a '(10 10 100 100 20 20))
         (b '(11 11 101 101 10 10))
         (row (dsh-bench--judge 'ms a b)))
    (should (= 20 (alist-get 'a row)))
    (should (= 11 (alist-get 'b row)))
    (should (= 1 (alist-get 'delta row)))
    (should (equal a '(10 10 100 100 20 20)))))

(ert-deftest dsh-emacs-test-benchmark-comparison-keeps-sides-and-worst-result ()
  :tags '(dsh-unit)
  (let* ((dsh-bench--scenarios '((hidden ms cpu-ms conses renders)))
         (env '((emacs . "test")))
         (fast `((environment . ,env)
                 (hidden (ms . 1) (cpu-ms . 1) (conses . 1) (renders . 2))))
         (slow `((environment . ,env)
                 (hidden (ms . 100) (cpu-ms . 100) (conses . 1) (renders . 0))))
         order)
    (cl-letf (((symbol-function 'dsh-bench--sample)
               (lambda (dir) (push dir order) (if (eq dir 'a) slow fast))))
      (let* ((report (dsh-bench--compare 'a 'b env))
             (rows (alist-get 'metrics report))
             (second (aref (alist-get 'pairs report) 1)))
        (should (equal (reverse order) '(a b b a b a a b a b b a)))
        (should (equal "ba" (alist-get 'order second)))
        (should (equal slow (alist-get 'a second)))
        (should (equal fast (alist-get 'b second)))
        (should (equal "improved" (alist-get 'verdict (aref rows 0))))
        (should (equal "regression" (alist-get 'verdict (aref rows 3))))
        (should (equal "regression" (alist-get 'verdict report))))
      (should-error (dsh-bench--compare 'a 'b '((emacs . "other")))))))

(ert-deftest dsh-emacs-test-benchmark-rejects-lost-callbacks ()
  :tags '(dsh-unit)
  (let ((filter (symbol-function 'dsh-emacs-events--filter)))
    (cl-letf (((symbol-function 'dsh-emacs-events--filter)
               (lambda (proc bytes)
                 (funcall filter proc bytes)
                 (dsh-emacs-events--resume-reads proc))))
      (should-error (dsh-bench--text 'split)))
    (cl-letf (((symbol-function 'dsh-emacs-events--filter)
               (lambda (proc bytes)
                 (funcall filter proc bytes)
                 (let ((state dsh-emacs--streaming-assistant))
                   (when-let* ((timer (plist-get state :timer)))
                     (cancel-timer timer)
                     (setf (plist-get state :timer) nil))
                   ;; Model an unpublished write even on slice-flushing trees.
                   (push "" (plist-get state :pending))))))
      (should-error (dsh-bench--text 'stream)))))

(ert-deftest dsh-emacs-test-benchmark-capture-and-replay ()
  :tags '(dsh-unit)
  (let* ((work (make-temp-file "dsh-bench-test-" t))
         (dir (expand-file-name "base" work))
         (saved (expand-file-name "baseline.json" dir))
         (source (expand-file-name "source/dsh-emacs.el" dir)))
    (unwind-protect
        (let* ((record (dsh-bench--run "baseline" dsh-emacs-test-root dir))
               (sample (alist-get 'sample record)))
          (should (equal record (with-temp-buffer
                                  (insert-file-contents saved)
                                  (dsh-bench--read-json))))
          (should (= 0 (alist-get 'renders (alist-get 'control sample))))
          (should (= 48 (alist-get 'pauses (alist-get 'stream sample))))
          (should (= 0 (alist-get 'deferred (alist-get 'split sample))))
          (should (> (alist-get 'conses (alist-get 'snapshot sample)) 0))
          (should-error (dsh-bench--run "baseline" dsh-emacs-test-root dir))
          (with-temp-file source (insert "(error \"Unexpected load\")\n"))
          (should (string-match-p
                   "Frozen source differs"
                   (error-message-string
                    (should-error (dsh-bench--run
                                   "compare" dsh-emacs-test-root dir)))))
          (setf (alist-get 'ms (alist-get 'stream sample)) -1)
          (should-error (dsh-bench--check sample))
          (should-error (dsh-bench--check '((environment (emacs . "test"))))))
      (delete-directory work t))))

(ert-deftest dsh-emacs-test-benchmark-cli-status ()
  :tags '(dsh-unit)
  (pcase-dolist (`(,verdict ,status)
                 '(("pass" 0) ("regression" 1) ("inconclusive" 3)))
    (pcase-let ((`(,exit . ,output)
                 (dsh-test--fresh-process
                  `(progn
                     (load ,dsh-bench--driver nil t)
                     (let ((command-line-args-left '("--" "compare" "saved")))
                       (cl-letf (((symbol-function 'dsh-bench--run)
                                  (lambda (&rest _) '((verdict . ,verdict)))))
                         (dsh-bench-batch)))))))
      (should (equal exit status))
      (should (string-match-p (concat "Overall " verdict) output))))
  (should (equal 2 (car (dsh-test--fresh-process
                         `(progn
                            (load ,dsh-bench--driver nil t)
                            (let ((command-line-args-left '("--" "compare")))
                              (dsh-bench-batch))))))))

(provide 'dsh-test-benchmark)
;;; dsh-test-benchmark.el ends here
