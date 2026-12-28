;;; dsh-test-diff.el --- Native Diff context tests -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "28.1"))

(require 'dsh-test-support)
(require 'diff-mode)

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
