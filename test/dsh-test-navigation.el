;;; dsh-test-navigation.el --- Chat transcript line-movement tests -*- lexical-binding: t; -*-
;; Package-Requires: ((emacs "28.1"))
(require 'dsh-test-support)

(defun dsh-emacs-test--line-move-chat (transcript input &optional welcome)
  "Build a visible chat buffer with TRANSCRIPT above INPUT.
When WELCOME is non-nil, keep the mode's welcome header above TRANSCRIPT
and place TRANSCRIPT before the prompt as a real session does.  Otherwise
erase the header and start directly with TRANSCRIPT.  Both variants use
the real end-of-buffer overlay from `dsh-emacs-modeline-setup'.  Return
the position where the editable input starts."
  (switch-to-buffer (current-buffer))
  (dsh-emacs-mode)
  (let ((inhibit-read-only t))
    (if welcome
        (progn
          (goto-char dsh-emacs--input-marker)
          (forward-line 0)
          (goto-char (point))
          (insert transcript)
          (goto-char dsh-emacs--input-marker)
          (insert input))
      (erase-buffer)
      (insert transcript)
      (insert (propertize "❯ " 'face 'dsh-emacs-input-prompt-face 'read-only t))
      (setq-local dsh-emacs--input-marker (point-marker))
      (insert input)))
  (set-buffer-modified-p nil)
  (dsh-emacs-modeline-setup)
  (redisplay t)
  (marker-position dsh-emacs--input-marker))

(ert-deftest dsh-emacs-test-navigation-chat-buttons ()
  "Skip disclosures and hidden actions, then return to the draft."
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (dsh-emacs-test--line-move-chat
       (concat (propertize "Question" 'dsh-emacs-user-message t) "\n"
               (make-text-button "Completed" nil 'dsh-emacs-work-details t) "\n"
               (make-text-button "View changes" nil) "\n"
               (make-text-button "Hidden" nil 'invisible t) "\n"
               (make-text-button "Copy" nil) "  "
               (make-text-button "Fork" nil) "\n")
       "" t)
      (goto-char dsh-emacs--input-marker)
      (execute-kbd-macro (kbd "TAB"))
      (should (looking-at "View changes"))
      (execute-kbd-macro (kbd "TAB"))
      (should (looking-at "Copy"))
      (execute-kbd-macro (kbd "<backtab>"))
      (should (looking-at "View changes"))
      (execute-kbd-macro (kbd "TAB TAB"))
      (should (looking-at "Fork"))
      (execute-kbd-macro (kbd "TAB"))
      (should (= (point) dsh-emacs--input-marker))
      (execute-kbd-macro "draft")
      (execute-kbd-macro (kbd "<backtab>"))
      (should (looking-at "Fork"))
      (execute-kbd-macro (kbd "TAB"))
      (should (= (point) (dsh-emacs--input-end)))
      (should (equal "draft" (dsh-emacs--get-input))))))

(ert-deftest dsh-emacs-test-navigation-chat-focus-and-cancel ()
  "Highlight the full button and return to the original draft offset."
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (dsh-emacs-test--line-move-chat
       (concat (make-text-button "Copy" nil) "  "
               (make-text-button "Fork" nil) "\n")
       "abc def" t)
      (goto-char (+ dsh-emacs--input-marker 3))
      (should (eq (key-binding (kbd "C-g")) #'keyboard-quit))
      (execute-kbd-macro (kbd "<backtab>"))
      (should (looking-at "Fork"))
      (let ((fork (point)))
        (should (eq (get-char-property fork 'face) 'highlight))
        (should (eq (get-char-property (+ fork 3) 'face) 'highlight))
        (should-not (eq (get-char-property (+ fork 4) 'face) 'highlight))
        (execute-kbd-macro (kbd "<backtab>"))
        (should (looking-at "Copy"))
        (should-not (eq (get-char-property fork 'face) 'highlight)))
      ;; Incoming transcript text moves the origin, including a draft offset.
      (dsh-emacs-render-info "Status" "New text")
      (execute-kbd-macro (kbd "C-g"))
      (should (= (point) (+ dsh-emacs--input-marker 3)))
      (should (equal (dsh-emacs--get-input) "abc def"))
      (should (eq (key-binding (kbd "C-g")) #'keyboard-quit))
      (execute-kbd-macro (kbd "<backtab>"))
      (let ((start (point)))
        (execute-kbd-macro (kbd "C-f"))
        (should-not (eq (get-char-property start 'face) 'highlight))
        (should (eq (key-binding (kbd "C-g")) #'keyboard-quit))))))

(ert-deftest dsh-emacs-test-navigation-chat-tab-window ()
  "Both directions wrap within the selected view of an older round."
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (dsh-emacs-test--line-move-chat
       (concat (make-text-button "Above" nil) "\n"
               (make-text-button "Copy" nil) "  "
               (make-text-button "Fork" nil) "\n"
               (make-text-button "Below" nil 'dsh-emacs-approval-frame t) "\n")
       "")
      (goto-char (point-min))
      (forward-line 1)
      (set-window-start nil (point))
      ;; Batch redisplay reports point-max even for a short window.
      (cl-letf* ((limit (line-beginning-position 2))
                 ((symbol-function 'window-end) (lambda (&rest _) limit)))
        (execute-kbd-macro (kbd "<backtab>"))
        (should (looking-at "Fork"))
        (execute-kbd-macro (kbd "TAB"))
        (should (looking-at "Copy"))
        (should (= (point) (window-start)))
        (execute-kbd-macro (kbd "TAB"))
        (should (looking-at "Fork"))))))

(ert-deftest dsh-emacs-test-navigation-chat-tab-prefers-continue ()
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (dsh-emacs-test--line-move-chat
       (concat (make-text-button "View changes" nil) "\n") "")
      (dsh-emacs-render-info "This turn failed" "Timed out" "failure-7")
      (dsh-emacs-render-continuation 7)
      (goto-char dsh-emacs--input-marker)
      (execute-kbd-macro (kbd "TAB"))
      (should (equal 7 (button-get (button-at (point)) 'dsh-emacs-failure-seq)))
      (should (eq (key-binding (kbd "RET")) #'push-button))
      (execute-kbd-macro (kbd "TAB"))
      (should (looking-at "View changes"))
      (execute-kbd-macro (kbd "<backtab>"))
      (should (equal 7 (button-get (button-at (point)) 'dsh-emacs-failure-seq)))
      (execute-kbd-macro (kbd "<backtab>"))
      (should (= (point) dsh-emacs--input-marker)))))

(ert-deftest dsh-emacs-test-navigation-transcript-lands-on-line-start ()
  "Up/down in the transcript land at each line's start, not at its end."
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (let* ((input-start (dsh-emacs-test--line-move-chat
                           "FIRST LINE\nSECOND LINE\n\nTHIRD LINE\n"
                           "draft here"))
             (input-end (dsh-emacs--input-end))
             (prompt-start (save-excursion
                             (goto-char input-start)
                             (line-beginning-position)))
             (third-start (save-excursion
                            (goto-char prompt-start)
                            (forward-line -1)
                            (line-beginning-position)))
             (blank-start (save-excursion
                            (goto-char third-start)
                            (forward-line -1)
                            (line-beginning-position)))
             (second-start (save-excursion
                             (goto-char blank-start)
                             (forward-line -1)
                             (line-beginning-position)))
             (first-start (point-min)))
        (ert-info ((format "first=%s second=%s blank=%s third=%s prompt=%s input=%s..%s"
                           first-start second-start blank-start third-start
                           prompt-start input-start input-end))
          ;; The chat keymap remaps vertical motion, so arrow keys and the
          ;; stock C-n/C-p bindings all run the line-start commands.
          (should (eq (key-binding (kbd "C-n")) #'dsh-emacs-next-line))
          (should (eq (key-binding (kbd "C-p")) #'dsh-emacs-previous-line))
          (should (eq (key-binding (kbd "<down>")) #'dsh-emacs-next-line))
          (should (eq (key-binding (kbd "<up>")) #'dsh-emacs-previous-line))
          ;; From column 5, down lands at the next line's start instead of
          ;; preserving column 5 (stock motion would land at SECOND LINE+5).
          (goto-char (+ first-start 5))
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) second-start))
          (should (zerop (current-column)))
          ;; Down then visits the blank line, the third line and the input.
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) blank-start))
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) third-start))
          (should (looking-at "THIRD LINE"))
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) input-start))
          ;; At the bottom, down stays at the input end instead of parking on
          ;; the structural phantom line.
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) input-end))
          ;; Up from the input end lands at the start of the short third line,
          ;; not at its end (the old goal-column behavior).
          (execute-kbd-macro (kbd "C-p"))
          (should (= (point) third-start))
          (should (zerop (current-column)))
          (execute-kbd-macro (kbd "C-p"))
          (should (= (point) blank-start))
          (execute-kbd-macro (kbd "C-p"))
          (should (= (point) second-start))
          (execute-kbd-macro (kbd "C-p"))
          (should (= (point) first-start))
          (should-error (execute-kbd-macro (kbd "C-p"))
                        :type 'beginning-of-buffer)
          (should (= (point) first-start))
          ;; Arrow keys run the same commands.
          (goto-char (+ first-start 5))
          (execute-kbd-macro (kbd "<down>"))
          (should (= (point) second-start))
          (execute-kbd-macro (kbd "<up>"))
          (should (= (point) first-start))
          ;; Prefix arguments move several lines, reverse direction or no-op.
          (execute-kbd-macro (kbd "C-u 2 C-n"))
          (should (= (point) blank-start))
          (execute-kbd-macro (kbd "C-u -1 C-n"))
          (should (= (point) second-start))
          (execute-kbd-macro (kbd "C-u 0 C-n"))
          (should (= (point) second-start))
          (goto-char first-start)
          (execute-kbd-macro (kbd "C-u -1 C-p"))
          (should (= (point) second-start))
          ;; An upward move from the middle of the top line lands at that
          ;; line's start before reporting the boundary.
          (goto-char (+ first-start 5))
          (should-error (execute-kbd-macro (kbd "C-p"))
                        :type 'beginning-of-buffer)
          (should (= (point) first-start)))))))

(ert-deftest dsh-emacs-test-navigation-composer-editing-keeps-column ()
  "Composer editing keeps its column; leaving the input lands at row start."
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (let* ((input-start (dsh-emacs-test--line-move-chat
                           "FIRST LINE\n"
                           "first input line\nsecond longer input line"))
             (input-end (dsh-emacs--input-end))
             (second-line (+ input-start (length "first input line") 1)))
        (ert-info ((format "input-start=%s second-line=%s input-end=%s"
                           input-start second-line input-end))
          ;; Up inside a multi-line draft preserves the editing column: the
          ;; prompt adds two columns, so screen column 5 on the second line is
          ;; buffer column 5 on the first line.
          (goto-char (+ second-line 5))
          (should (= (current-column) 5))
          (execute-kbd-macro (kbd "C-p"))
          (should (= (point) (+ input-start 3)))
          (should (= (current-column) 5))
          ;; Another Up leaves the input and lands at the transcript line start.
          (execute-kbd-macro (kbd "C-p"))
          (should (= (point) (point-min)))
          ;; Down from the transcript enters the composer at the edit start.
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) input-start))
          ;; Down inside the draft moves to the next line at the same column,
          ;; not to that line's beginning.
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) (+ second-line 2)))
          (should (= (current-column) 2))
          ;; Up from the second line at column 2 lands on the first input
          ;; line's prompt column 2, which is the editable input start.
          (execute-kbd-macro (kbd "C-p"))
          (should (= (point) input-start))
          ;; Down from the transcript into the draft starts the editing column
          ;; chain at the actual edit-start column, not at the transcript's
          ;; zero goal column.
          (goto-char (point-min))
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) input-start))
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) (+ second-line 2)))
          (should (= (current-column) 2))
          (should-error (execute-kbd-macro (kbd "C-u 9 C-p"))
                        :type 'beginning-of-buffer)
          (should (= (point) (point-min)))
          ;; Prefix moves past the bottom signal end-of-buffer without leaving
          ;; point on the phantom line below the input.
          (goto-char input-end)
          (should-error (execute-kbd-macro (kbd "C-u 2 C-n"))
                        :type 'end-of-buffer)
          (should (= (point) input-end)))))))

(ert-deftest dsh-emacs-test-navigation-option-and-goal-column-stock ()
  "Disabling line start or setting `goal-column' restores stock column motion."
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (let* ((input-start (dsh-emacs-test--line-move-chat
                           "FIRST LINE\nSECOND LINE\n"
                           "draft"))
             (second-start (save-excursion
                             (goto-char (point-min))
                             (forward-line 1)
                             (point))))
        (ert-info ((format "input-start=%s second-start=%s"
                           input-start second-start))
          ;; The default lands at the second line's beginning.
          (goto-char (+ (point-min) 5))
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) second-start))
          (should (zerop (current-column)))
          ;; The option restores stock column-preserving motion.
          (goto-char (+ (point-min) 5))
          (let ((dsh-emacs-line-move-to-line-start nil))
            (execute-kbd-macro (kbd "C-n")))
          (should (= (point) (+ second-start 5)))
          (should (= (current-column) 5))
          ;; An explicit goal column keeps stock behavior as well.
          (goto-char (+ (point-min) 5))
          (setq-local goal-column 5)
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) (+ second-start 5)))
          (should (= (current-column) 5)))))))

(ert-deftest dsh-emacs-test-navigation-real-mode-geometry ()
  "Real welcome header and end overlay keep boundary errors on valid lines."
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (let* ((input-start (dsh-emacs-test--line-move-chat
                           "FIRST LINE\nSECOND LINE\n" "draft here" t))
             (input-end (dsh-emacs--input-end))
             (first-start (save-excursion
                            (goto-char (point-min))
                            (search-forward "FIRST LINE")
                            (match-beginning 0)))
             (second-start (save-excursion
                             (goto-char first-start)
                             (forward-line 1)
                             (point))))
        (ert-info ((format "first=%s second=%s input=%s..%s point-max=%s"
                           first-start second-start input-start input-end
                           (point-max)))
          ;; The welcome header sits above the transcript, and the structural
          ;; newline plus overlay closes the buffer below the input.
          (should (> first-start (point-min)))
          (should (= (point-max) (1+ input-end)))
          ;; Down from the transcript overshoots to the phantom line before
          ;; signaling; the error must leave point at the input end.
          (goto-char first-start)
          (should-error (execute-kbd-macro (kbd "C-u 9 C-n"))
                        :type 'end-of-buffer)
          (should (= (point) input-end))
          (should (= (dsh-emacs--input-end) input-end))
          ;; `dsh-emacs--input-end' does not depend on point being away from
          ;; the beginning of the buffer.
          (goto-char (point-min))
          (should (= (dsh-emacs--input-end) input-end))
          ;; Up from the first transcript row crosses the two welcome rows and
          ;; then reports the top boundary at the header start.
          (goto-char first-start)
          (execute-kbd-macro (kbd "C-p C-p"))
          (should (= (point) (point-min)))
          (should-error (execute-kbd-macro (kbd "C-p"))
                        :type 'beginning-of-buffer)
          (should (= (point) (point-min)))
          ;; With the overlay in place, a two-row down from the last transcript
          ;; row clamps at the input end without an error.
          (goto-char second-start)
          (execute-kbd-macro (kbd "C-u 2 C-n"))
          (should (= (point) input-end))
          ;; One down from the last transcript row enters the input at the
          ;; edit start, not the prompt icon.
          (goto-char second-start)
          (execute-kbd-macro (kbd "C-n"))
          (should (= (point) input-start)))))))

(ert-deftest dsh-emacs-test-navigation-editing-goal-memory ()
  "Editing motion keeps stock goal-column memory across wrapper commands."
  :tags '(dsh-unit)
  (save-window-excursion
    (dolist (option '(t nil))
      (dolist (visual '(t nil))
        (with-temp-buffer
          ;; The short middle row clamps the goal column; moving back up must
          ;; restore the original editing column rather than the clamped one.
          (let* ((input-start (dsh-emacs-test--line-move-chat
                               "" "abcdefghij\nxy\nklmnopqrst"))
                 (row1col8 (+ input-start 6)))
            (goto-char row1col8)
            (should (= (current-column) 8))
            (let ((dsh-emacs-line-move-to-line-start option)
                  (line-move-visual visual))
              (execute-kbd-macro (kbd "<down> <up>"))
              (ert-info ((format "option=%s visual=%s point=%s col=%s"
                                 option visual (point) (current-column)))
                (should (= (point) row1col8))
                (should (= (current-column) 8))))))))
))

(provide 'dsh-test-navigation)
;;; dsh-test-navigation.el ends here
