;;; dsh-test-diff.el --- Turn and native Diff tests -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "28.1"))

(require 'dsh-test-support)
(require 'diff-mode)

(defconst dsh-test-diff--text
  '((kind . "text") (path . "src/a b.txt") (display . "a b.txt")
    (before . t) (after . t) (coarse . :json-false)
    (hunks . [((oldStart . 2) (oldLines . 3) (newStart . 2) (newLines . 3)
               (lines . [" before" "-wrong" "+right" " after"]))
              ((oldStart . 10) (oldLines . 1) (newStart . 10) (newLines . 1)
               (lines . ["-```" "+end"]))])))

(defun dsh-test-diff--summary (cwd &rest extra)
  "Return a decoded summary in CWD with EXTRA files after the first."
  (dsh-protocol-workspace-changes-summary--from-alist
   `((cwd . ,cwd) (turn . 4) (added . 3) (deleted . 2)
     (total . ,(+ 1 (length extra)))
     (files . ,(vconcat [((path . "src/a b.txt") (display . "a b.txt")
                          (added . 2) (deleted . 2))]
                        extra)))))

(ert-deftest dsh-emacs-test-diff-native-source-resolution ()
  :tags '(dsh-unit)
  (let* ((dir (make-temp-file "dsh-diff-" t))
         (file (expand-file-name "src/a b.txt" dir))
         diff)
    (save-window-excursion
      (unwind-protect
          (cl-letf (((default-value 'diff-refine) 'font-lock)
                    ((symbol-function 'dsh-emacs--http-get)
                     (lambda (_url callback &optional _quiet)
                       (funcall callback dsh-test-diff--text))))
            (make-directory (file-name-directory file))
            (with-temp-file file (insert "first\nbefore\nright\nafter\n"))
            (let ((summary (dsh-test-diff--summary dir)))
              (setq diff (dsh-emacs-render--open-diff "origin" 77 summary))
              (should (eq diff (dsh-emacs-render--open-diff
                                "origin" 77 summary 0))))
            (should (eq diff (current-buffer)))
            (should (eq major-mode 'diff-mode))
            (should buffer-read-only)
            (should-not diff-refine)
            (should (eq (default-value 'diff-refine) 'font-lock))
            (should (eq (key-binding (kbd "RET")) #'diff-goto-source))
            (should-not (eq (key-binding "c") #'dsh-emacs-add-context-dwim))
            (should (search-forward "--- src/a b.txt\n+++ src/a b.txt"))
            (search-forward "+right")
            (should (file-equal-p (diff-find-file-name nil t) file))
            (should-not (buffer-modified-p)))
        (when (buffer-live-p diff) (kill-buffer diff))
        (delete-directory dir t)))))

(ert-deftest dsh-emacs-test-diff-quote-to-origin-and-refuse-shell ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--chat-buffers (make-hash-table :test #'equal))
        (dsh-emacs--current-session "other")
        (summary (dsh-test-diff--summary
                  "/tmp/" '((path . "b") (display . "b") (added . 1) (deleted . 0))))
        (files (list dsh-test-diff--text
                     '((kind . "text") (path . "b") (display . "b")
                       (before . :json-false) (after . t) (coarse . :json-false)
                       (hunks . [((oldStart . 1) (oldLines . 0) (newStart . 1)
                                  (newLines . 1) (lines . ["+outside"]))]))))
        dsh-emacs--current-buffer diff)
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (dsh-emacs-mode)
        (dsh-emacs-modeline-setup)
        (setq dsh-emacs--buffer-session "origin")
        (goto-char dsh-emacs--input-marker)
        (insert "!echo hi")
        (let ((chat (current-buffer)))
          (puthash "origin" chat dsh-emacs--chat-buffers)
          (unwind-protect
              (cl-letf (((symbol-function 'dsh-emacs--http-get)
                         (lambda (_url callback &optional _quiet)
                           (funcall callback (pop files))))
                        ((symbol-function 'dsh-emacs--project-root)
                         (lambda () (ert-fail "Unexpected project lookup"))))
                (setq diff (dsh-emacs-render--open-diff "origin" 88 summary))
                (should-not (string-match-p "diff --git" (buffer-string)))
                (should (string-match-p "outside" (buffer-string)))
                (search-forward "+right")
                (let ((transient-mark-mode t))
                  (set-mark (- (point) 6))
                  (should (equal (dsh-emacs-input--diff-snapshot 'region 4)
                                 "[src/a b.txt · turn 4 · region]\n```diff\n+right\n```\n"))
                  (set-mark (point-max))
                  (should (string-prefix-p
                           "[Multiple files · turn 4 · region]\n"
                           (dsh-emacs-input--diff-snapshot 'region 4)))
                  (deactivate-mark))
                (let ((pos (point)))
                  (should-error (call-interactively #'dsh-emacs-add-context-dwim)
                                :type 'user-error)
                  (should (eq diff (current-buffer)))
                  (should (= (point) pos)))
                (with-current-buffer chat
                  (should (equal (dsh-emacs--get-input) "!echo hi"))
                  (dsh-emacs--replace-input "draft"))
                (call-interactively #'dsh-emacs-add-context-dwim)
                (should (eq chat (current-buffer)))
                (should (equal (dsh-emacs--get-input)
                               (concat "draft\n[src/a b.txt · turn 4 · hunk]\n"
                                       "```diff\n@@ -2,3 +2,3 @@\n before\n"
                                       "-wrong\n+right\n after\n```\n")))
                (dsh-emacs--replace-input "")
                (with-current-buffer diff
                  (call-interactively #'dsh-emacs-add-context-diff))
                (should (equal (dsh-emacs--get-input)
                               (concat "[src/a b.txt · turn 4 · file diff]\n"
                                       "````diff\n--- src/a b.txt\n+++ src/a b.txt\n"
                                       "@@ -2,3 +2,3 @@\n before\n-wrong\n+right\n after\n"
                                       "@@ -10,1 +10,1 @@\n-```\n+end\n````\n"))))
            (when (buffer-live-p diff) (kill-buffer diff))))))))

(ert-deftest dsh-emacs-test-diff-fetch-by-event-and-index ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-base-url "http://127.0.0.1:5555")
         (summary (dsh-test-diff--summary
                   "/tmp"
                   '((path . "image") (display . "image") (binary . t)
                     (added . 0) (deleted . 0))
                   '((path . "big") (display . "big") (oversized . t)
                     (added . 0) (deleted . 0))
                   '((path . "gone") (display . "gone") (added . 0) (deleted . 1))))
         (url "http://127.0.0.1:5555/api/changes.diff?sessionId=a%26b&seq=39&index=")
         (chat (current-buffer))
         requests diff)
    (save-window-excursion
      (unwind-protect
          (cl-letf (((symbol-function 'dsh-emacs--http-get)
                     (lambda (address callback &optional quiet)
                       (should quiet)
                       (push (cons address callback) requests))))
            (setq diff (dsh-emacs-render--open-diff "a&b" 39 summary))
            (should (equal (mapcar #'car requests) (list (concat url "0"))))
            (funcall (cdar requests) dsh-test-diff--text)
            (should (equal (mapcar #'car requests)
                           (list (concat url "3") (concat url "0"))))
            (search-forward "+right")
            (let ((pos (point)))
              ;; Loading a later file must not disturb the reader's position.
              (save-restriction
                (narrow-to-region (point-min) pos)
                (funcall (cdar requests)
                         '((kind . "text") (path . "gone") (display . "gone")
                           (before . t) (after . :json-false) (coarse . t)
                           (hunks . [((oldStart . 1) (oldLines . 1)
                                      (newStart . 1) (newLines . 0)
                                      (lines . ["-bye"]))]))))
              (should (= (point) pos))
              (with-current-buffer chat
                (should (eq diff (dsh-emacs-render--open-diff "a&b" 39 summary))))
              (should (= 2 (length requests)))
              (should (= (point) pos)))
            (should (search-forward "Binary file"))
            (should (search-forward "File too large"))
            (should (search-forward "Coarse diff"))
            (should (search-forward "--- gone\n+++ /dev/null\n@@ -1,1 +0,0 @@\n-bye"))
            (should-not (buffer-modified-p)))
        (when (buffer-live-p diff) (kill-buffer diff))))))

(ert-deftest dsh-emacs-test-diff-file-button-fetches-only-its-index ()
  :tags '(dsh-unit)
  (let ((summary (dsh-test-diff--summary
                  "/tmp"
                  '((path . "pic") (display . "pic") (binary . t)
                    (added . 0) (deleted . 0))
                  '((path . "lib/a b.txt") (display . "a b.txt")
                    (added . 2) (deleted . 2))))
        (last-command-event ?\r)
        requests diff)
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (dsh-emacs-mode)
        (setq-local dsh-emacs--buffer-session "origin")
        (dsh-emacs-ui-update-fragment
         (dsh-emacs-render--changes-row 4 63 summary) :expanded t)
        (goto-char (point-min))
        (search-forward "pic")
        (should (equal (get-text-property (1- (point)) 'dsh-emacs-reference-ref)
                       '(file . "/tmp/pic")))
        ;; Both text files have the same display name.
        (search-forward "a b.txt")
        (backward-char)
        (unwind-protect
            (cl-letf (((symbol-function 'dsh-emacs--http-get)
                       (lambda (url callback &optional _quiet)
                         (push url requests)
                         (funcall callback (cons '(path . "lib/a b.txt")
                                                 dsh-test-diff--text)))))
              (call-interactively (key-binding (kbd "RET")))
              (setq diff (current-buffer))
              (should (eq major-mode 'diff-mode))
              (should (= 1 (length requests)))
              (should (string-suffix-p "sessionId=origin&seq=63&index=2"
                                       (car requests)))
              (should (looking-at-p "--- lib/a b.txt"))
              (should-not (string-match-p "src/\\|Binary file" (buffer-string)))
              (should (eq diff (dsh-emacs-render--open-diff "origin" 63 summary 2)))
              (should (= 1 (length requests)))
              (call-interactively (key-binding "g"))
              (should (equal requests (make-list 2 (car requests))))
              (should (string-prefix-p "[lib/a b.txt · turn 4 · file diff]"
                                       (dsh-emacs-input--diff-snapshot nil 4))))
          (when (buffer-live-p diff) (kill-buffer diff)))))))

(ert-deftest dsh-emacs-test-diff-refresh-and-stale-replies ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--server-generation 765)
        callbacks diff)
    (save-window-excursion
      (unwind-protect
          (cl-letf (((symbol-function 'dsh-emacs--http-get)
                     (lambda (_url callback &optional _quiet)
                       (push callback callbacks))))
            (setq diff (dsh-emacs-render--open-diff
                        "origin" 81 (dsh-test-diff--summary "/tmp")))
            (should (eq (key-binding "g") #'revert-buffer))
            (call-interactively (key-binding "g"))
            (funcall (cadr callbacks) dsh-test-diff--text)
            (should (zerop (buffer-size)))
            (funcall (car callbacks) nil)
            (should (search-forward "File diff unavailable: src/a b.txt"))
            (call-interactively (key-binding "g"))
            (funcall (car callbacks)
                     (cons '(path . "wrong.txt") dsh-test-diff--text))
            (should (search-forward "File diff unavailable: src/a b.txt"))
            (should-not (string-match-p "right" (buffer-string)))
            (call-interactively (key-binding "g"))
            (funcall (car callbacks)
                     '((path . "src/a b.txt") (display . "a b.txt") (kind . "text")
                       (before . :json-false) (after . t) (coarse . :json-false)
                       (hunks . [((oldStart . 1) (oldLines . 0) (newStart . 1)
                                  (newLines . 1) (lines . ["+created"]))])))
            (should (search-forward (concat "--- /dev/null\n+++ src/a b.txt\n"
                                            "@@ -0,0 +1,1 @@\n+created")))
            (cl-incf dsh-emacs--server-generation)
            (should-error (dsh-emacs-add-context-dwim) :type 'user-error)
            (should-error (call-interactively (key-binding "g")) :type 'user-error)
            (should (string-match-p "created" (buffer-string)))
            (should (= 4 (length callbacks))))
        (when (buffer-live-p diff) (kill-buffer diff))))))

(ert-deftest dsh-emacs-test-diff-missing-file-does-not-join-next-patch ()
  :tags '(dsh-unit)
  (let* ((second '((path . "second") (display . "second")
                   (added . 1) (deleted . 0)))
         (summary (dsh-test-diff--summary "/tmp" second))
         (files (dsh-protocol-workspace-changes-summary-files summary)))
    (with-temp-buffer
      (diff-mode)
      (dsh-emacs-render--insert-file-diff (car files) nil)
      (dsh-emacs-render--insert-file-diff
       (cadr files)
       (dsh-protocol-workspace-diff--from-alist
        `(,@second (kind . "text") (before . :json-false) (after . t)
          (coarse . :json-false)
          (hunks . [((oldStart . 1) (oldLines . 0) (newStart . 1)
                     (newLines . 1) (lines . ["+new"]))]))))
      (search-forward "+++ second")
      (should (equal (dsh-emacs-input--diff-snapshot nil 4)
                     (concat "[second · turn 4 · file diff]\n```diff\n"
                             "--- /dev/null\n+++ second\n@@ -0,0 +1,1 @@\n+new\n```\n"))))))

(ert-deftest dsh-emacs-test-diff-native-commands ()
  :tags '(dsh-unit)
  (let* ((hunk "@@ -2,1 +2,1 @@\n-wrong\n+right\n")
         (file (concat "diff --git a/a b/a\n--- a/a\n+++ b/a\n" hunk
                       "@@ -9,1 +9,1 @@\n-late\n+final\n"))
         (draft (generate-new-buffer " *dsh-diff-draft*")))
    (save-window-excursion
      (unwind-protect
          (with-temp-buffer
            (insert file "diff --git a/b b/b\n--- a/b\n+++ b/b\n"
                    "@@ -3,1 +3,1 @@\n-different\n+unrelated\n")
            (diff-mode)
            (goto-char (point-min))
            (with-current-buffer draft (dsh-emacs-draft-mode))
            (let ((source (current-buffer))
                  (transient-mark-mode t))
              (cl-letf (((symbol-function 'dsh-emacs--select-context-target)
                         (lambda (_owner _dir) draft)))
                (should-error (dsh-emacs-add-context-hunk) :type 'user-error)
                (search-forward "+++ b/a")
                (put-text-property (- (point) 3) (point) 'read-only t)
                (search-forward "+right")
                (set-mark (- (point) 3))
                (call-interactively #'dsh-emacs-add-context-hunk)
                (should (equal-including-properties
                         (buffer-string)
                         (concat "[b/a · hunk]\n```diff\n" hunk "```\n")))
                (erase-buffer)
                (with-current-buffer source
                  (call-interactively #'dsh-emacs-add-context-diff))
                (should (equal (buffer-string)
                               (concat "[" (buffer-name source)
                                       " · file diff]\n```diff\n" file "```\n"))))))
        (kill-buffer draft)))))

(provide 'dsh-test-diff)
;;; dsh-test-diff.el ends here
