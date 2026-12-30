;;; dsh-gui.el --- GUI display regression tests -*- lexical-binding: t; -*-

;; Copyright (C) 2025-2026
;; Author: dsh-emacs contributors
;; Keywords: tools
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:

;; Run from the repository root in a separate graphical Emacs:
;;   DSH_GUI_TEST_LOG=/tmp/dsh-gui.log emacs -Q -l "$PWD/test/dsh-gui.el" \
;;     -f dsh-emacs-gui-test-start
;; The runner writes ERT diagnostics to the log and exits 0 on success, 1 on
;; failure.  It requires a real GUI, but no dsh server or model provider.
;; Loading this file only defines the tests and runner; it never starts them.

;;; Code:

(add-to-list 'load-path
             (expand-file-name ".." (file-name-directory load-file-name)))
(require 'ert)
(require 'face-remap)
(require 'dsh-emacs)

(ert-deftest dsh-emacs-gui-question-waits-for-minibuffer-exit ()
  "Deliver a question during an unrelated read, then answer the real reader."
  (skip-unless (display-graphic-p))
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "chat")
    (let* ((chat (current-buffer))
           (dsh-emacs--question-queue nil)
           (dsh-emacs--interaction-active nil)
           (dsh-emacs-enable-notifications nil)
           (dsh-emacs-events--client-id "owner")
           (minibuffer-exit-hook nil)
           (unread-command-events nil)
           prompts replies
           (minibuffer-setup-hook
            (list (lambda ()
                    (push (cons (minibuffer-depth) (minibuffer-prompt)) prompts)
                    (if (equal (minibuffer-prompt) "Unrelated: ")
                        (progn
                          (dsh-emacs--question-requested
                           chat "event" "chat" '(((id . "q") (question . "Name?"))))
                          (insert "draft"))
                      (insert "answer"))
                    (setq unread-command-events (list ?\r))))))
      (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                 (lambda (client event outcome callback)
                   (push (list client event outcome) replies)
                   (funcall callback t nil))))
        (with-timeout (5 (ert-fail "Question reader did not finish"))
          (should (equal (read-string "Unrelated: ") "draft"))
          (while (not replies) (accept-process-output nil 0.05)))
        (should (equal (mapcar #'car prompts) '(1 1)))
        (should (string-match-p (regexp-quote "Name?") (cdar prompts)))
        (should (equal replies
                       '(("owner" "event"
                          ((kind . "result")
                           (value (answers . [((id . "q") (selected . [])
                                               (custom . "answer"))])))))))
        (should-not dsh-emacs--question-queue)
        (should-not (memq #'dsh-emacs--interaction-minibuffer-exit
                          minibuffer-exit-hook))))))

(ert-deftest dsh-emacs-gui-question-reopens-after-chat-kill ()
  "Close a chat under a live reader, then select an option on reopening."
  (skip-unless (display-graphic-p))
  (let* ((chat (generate-new-buffer " *dsh original chat*"))
         (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
         (dsh-emacs--question-queue nil)
         (dsh-emacs--interaction-active nil)
         (dsh-emacs-enable-notifications nil)
         (dsh-emacs-events--client-id "client")
         (unread-command-events nil)
         (reader (symbol-function 'completing-read-multiple))
         prompts replies reader-error
         (minibuffer-setup-hook
          (cons (lambda ()
                  (push (minibuffer-prompt) prompts)
                  (if (buffer-live-p chat)
                      (run-at-time 0 nil #'kill-buffer chat)
                    (setq unread-command-events (list ?2 ?\r))))
                minibuffer-setup-hook)))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer chat)
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "s")
          (puthash "s" chat dsh-emacs--chat-buffers)
          (cl-letf (((symbol-function 'completing-read-multiple)
                     (lambda (&rest args)
                       (condition-case err
                           (apply reader args)
                         (error
                          (setq reader-error err)
                          (signal (car err) (cdr err))))))
                    ((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (client id outcome callback)
                       (push (list client id outcome) replies)
                       (funcall callback t nil))))
            (with-timeout (5 (ert-fail "Question reader did not close or resume"))
              (dsh-emacs--question-requested
               chat "event" "s" '(((id . "q") (question . "Color?")
                                   (options . [((label . "Red")) ((label . "Blue"))]))))
              (should-not (buffer-live-p chat))
              (should-not (active-minibuffer-window))
              (should-not reader-error)
              (should-not replies)
              (with-temp-buffer
                (switch-to-buffer (current-buffer))
                (dsh-emacs-mode)
                (setq-local dsh-emacs--buffer-session "s")
                (puthash "s" (current-buffer) dsh-emacs--chat-buffers)
                (let ((dsh-emacs-events--dispatching t))
                  (dsh-emacs-events--follow-snapshot (current-buffer) '((cursor . 0))))
                (should (= 1 (length prompts)))
                (while (not replies) (accept-process-output nil 0.05))))
            (should (= 2 (length prompts)))
            (should (equal (car prompts) (cadr prompts)))
            (should (equal replies
                           '(("client" "event"
                              ((kind . "result")
                               (value (answers . [((id . "q")
                                                   (selected . ["Blue"]))])))))))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

(ert-deftest dsh-emacs-gui-hold-question-without-answering ()
  "Hold a blocking deadline inside a real reader and keep the typed answer."
  (skip-unless (display-graphic-p))
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--event-ready t)
    (let ((dsh-emacs--question-queue nil)
          (dsh-emacs--question-deadlines nil)
          (dsh-emacs--interaction-active nil)
          (dsh-emacs--event-process 'socket)
          (dsh-emacs-enable-notifications nil)
          (unread-command-events nil)
          methods typed prefix)
      (cl-letf (((symbol-function 'dsh-emacs-events-open-stream)
                 (lambda (_proc _method _args _name handler)
                   (funcall handler '((remainingMs . 30000)))
                   "watch"))
                ((symbol-function 'dsh-emacs-events-close-stream) #'ignore)
                ((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method _args done)
                   (push method methods)
                   (funcall done t t)
                   (when (equal method "userQuestions/holdTimeout")
                     (setq typed (minibuffer-contents)
                           prefix (overlay-get
                                   (plist-get (dsh-emacs--question-clock) :overlay)
                                   'before-string))))))
        (let ((minibuffer-setup-hook
               (list (lambda ()
                       (insert "draft")
                       (setq unread-command-events (listify-key-sequence
                                                    (kbd "C-c C-t RET")))))))
          (with-timeout (5 (ert-fail "Timed reader stalled"))
            (dsh-emacs--question-requested
             (current-buffer) "event" "s" '(((id . "q") (question . "Name?")))
             nil "deadline")))
        (should (equal typed "draft"))
        (should (string-match-p "No deadline" prefix))
        (should (equal methods '("$events/result" "userQuestions/holdTimeout")))
        (should-not dsh-emacs--question-deadlines)))))

(ert-deftest dsh-emacs-gui-pinned-session-keeps-status-dot ()
  "Show a pushpin only in the workspace row and retain both status dots."
  (skip-unless (and (display-graphic-p) (image-type-available-p 'svg)))
  (let ((dsh-emacs--sessions
         (list (dsh-protocol-session--from-alist
                '((sessionId . "a") (cwd . "/tmp") (running . t)))))
        (dsh-emacs--workspaces nil)
        (dsh-emacs--pinned-sessions nil)
        (dsh-emacs-session-pin-display 'both))
    (dsh-emacs-events--host-set-pinned '("a"))
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (dsh-emacs-session--render)
        (goto-char (point-min))
        (search-forward "● ")
        (should (equal '(:pinned "a") (get-text-property (point) 'dsh-emacs-row-id)))
        (should (eq 'dsh-emacs-status-running-face
                    (get-text-property (- (point) 2) 'face)))
        (should-not (get-text-property (point) 'display))
        (search-forward "● ")
        (should (equal "a" (get-text-property (point) 'dsh-emacs-row-id)))
        (should (eq 'dsh-emacs-status-running-face
                    (get-text-property (- (point) 2) 'face)))
        (let ((image (get-text-property (point) 'display)))
          (should (eq 'svg (plist-get (cdr image) :type)))
          (should (> (car (image-size image t)) 0)))))))

(ert-deftest dsh-emacs-gui-goal-row-short-goal-stays-on-one-visual-line ()
  "Text scaling must not wrap short goals through expanded padding."
  (should (display-graphic-p))
  (let* ((frame (selected-frame))
         (width (frame-width frame))
         (height (frame-height frame))
         (text-scale-mode-step 1.2)
         (goal (dsh-protocol-goal-projection--from-alist
                '((goal . ((objective . "short") (phase . "active")))))))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (set-frame-size frame 80 20)
          (with-temp-buffer
            (switch-to-buffer (current-buffer))
            (setq-local truncate-lines nil)
            (setq-local word-wrap t)
            (should (= (window-text-width) 80))
            (dolist (scale '(0 1))
              (text-scale-set scale)
              (dolist (actions '(t nil))
                (ert-info ((format "text-scale=%s, inline-actions=%S"
                                   scale actions))
                  (let ((dsh-emacs-composer-goal-actions actions))
                    (erase-buffer)
                    (insert (dsh-emacs-composer--render-row goal) "\nNEXT\n")
                    (goto-char (point-min))
                    (should (search-forward "Ongoing Goal" (line-end-position) t))
                    (should (search-forward "short" (line-end-position) t))
                    (goto-char (point-min))
                    (set-window-start (selected-window) (point-min))
                    (redisplay t)
                    ;; A buffer newline is not proof of a single visual line.
                    ;; One screen row must reach NEXT, not wrapped goal text.
                    (let ((next-line (1+ (line-end-position))))
                      (should (= (vertical-motion 1) 1))
                      (should (= (point) next-line))
                      (should (looking-at "NEXT$")))))))))
      (set-frame-size frame width height))))

(ert-deftest dsh-emacs-gui-history-rounds-and-readers ()
  "Visit requested rounds unless point moved; retain independent readers."
  (should (display-graphic-p))
  (save-window-excursion
    (dolist (trim-header '(nil t))
      (with-temp-buffer
        (dsh-emacs-mode)
        (switch-to-buffer (current-buffer))
        (delete-other-windows)
        (setq-local dsh-emacs--buffer-session "gui-history")
        (let ((dsh-emacs-max-buffer-size nil))
          (dsh-emacs-render-history-events
           `(((type . "event")
              (event . ((type . "user/message") (seq . 20)
                        (data . ((content . [((type . "text")
                                              (text . "CURRENT QUESTION"))]))))))
             ((type . "event")
              (event . ((type . "assistant/message") (seq . 21)
                        (data . ((message . ((content . [((type . "text")
                                                          (text . ,(mapconcat
                                                                    (lambda (n) (format "line %d" n))
                                                                    (number-sequence 1 100) "\n")))])))))))))))
        (setq dsh-emacs--history-earliest-seq 20
              dsh-emacs--history-cursor 21
              dsh-emacs--history-has-more t)
        (goto-char (point-max))
        (insert "KEEP DRAFT")
        (when trim-header
          (let ((inhibit-read-only t))
            (delete-region (point-min)
                           (text-property-any (point-min) (point-max)
                                              'dsh-emacs-transcript-block t))))
        (let* ((first (selected-window))
               (second (split-window-below))
               (boundary (dsh-emacs-render--history-prepend-marker))
               (inside (save-excursion
                         (goto-char (point-min))
                         (search-forward "line 30")
                         (copy-marker (line-beginning-position) t)))
               (page '((records . [((type . "event")
                                    (event . ((type . "turn/start") (seq . 9)
                                              (data . ((turn . 1))))))
                                   ((type . "event")
                                    (event . ((type . "user/message") (seq . 10)
                                              (data . ((content . [((type . "text")
                                                                    (text . "OLDER QUESTION"))]))))))
                                   ((type . "event")
                                    (event . ((type . "tool/call") (seq . 11)
                                              (data . ((callId . "history-tool")
                                                       (name . "shell")
                                                       (arguments . "{\"command\":\"pwd\"}"))))))])
                       (hasMore . :json-false))))
          (set-window-buffer second (current-buffer))
          (set-window-start first boundary t)
          (set-window-point first boundary)
          (set-window-start second inside t)
          (set-window-point second inside)
          (redisplay t)
          (let (reply)
            (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                       (lambda (method args callback &rest _)
                         (should (equal method "session/events"))
                         (should (= (alist-get 'minTurns
                                               (alist-get 'turnWindow
                                                          (alist-get 'request args))) 1))
                         (setq reply callback))))
              (execute-kbd-macro (kbd "C-u 1 C-c C-o")))
            ;; A user's movement during an asynchronous request takes priority
            ;; over visiting the newly loaded range, even at the prepend edge.
            (when trim-header (forward-char 1))
            (let ((dsh-emacs-max-buffer-size 80))
              (funcall reply t page)))
          (redisplay t)
          (if trim-header
              (progn
                (should (= (window-start first) boundary))
                (should (= (window-point first) (1+ boundary))))
            (should (looking-at "[ \t\n]*OLDER QUESTION"))
            (should (= (window-start first) (point)))
            (should (< (point) boundary)))
          (should (= (window-start second) inside))
          (should (= (window-point second) inside))
          (execute-kbd-macro (kbd "C-c >"))
          (redisplay t)
          (should (= (point) (point-max)))
          (should (equal (dsh-emacs-render--following-windows) (list first)))
          (dsh-emacs-ui-update-fragment
           `((:namespace-id . "gui") (:block-id . "live")
             (:label-left . "Live tool")
             (:body . ,(mapconcat #'number-to-string (number-sequence 1 80) "\n")))
           :expanded t :insert-before (dsh-emacs-render--input-insert-point))
          (redisplay t)
          (should (pos-visible-in-window-p (1- (point-max)) first))
          (should (= (window-start second) inside))
          (should (= (window-point second) inside))
          (let ((dsh-emacs-max-buffer-size 80)
                (before (buffer-string)))
            (dsh-emacs-render--trim-buffer)
            (should (equal-including-properties before (buffer-string))))
          (should (equal (buffer-substring-no-properties dsh-emacs--input-marker
                                                         (point-max)) "KEEP DRAFT"))
          (set-marker boundary nil)
          (set-marker inside nil))))))

(defun dsh-emacs-gui-test--line-move-chat (transcript input)
  "Build a visible chat buffer with TRANSCRIPT above INPUT.
Return the position where the editable input starts.  The real
end-of-buffer overlay is installed by `dsh-emacs-modeline-setup', so the
phantom line and bottom clamping match an opened chat."
  (switch-to-buffer (get-buffer-create "*dsh-gui-line-move*"))
  (let ((inhibit-read-only t))
    (dsh-emacs-mode)
    (erase-buffer)
    (setq-local dsh-emacs--buffer-session "gui-line-move")
    (insert transcript)
    (insert (propertize "❯ " 'face 'dsh-emacs-input-prompt-face 'read-only t))
    (setq-local dsh-emacs--input-marker (point-marker))
    (insert input))
  (set-buffer-modified-p nil)
  (dsh-emacs-modeline-setup)
  (redisplay t)
  (marker-position dsh-emacs--input-marker))

(ert-deftest dsh-emacs-gui-chat-tab-selected-window ()
  "Tab through a reply in one window while another shows the composer."
  (skip-unless (display-graphic-p))
  (save-window-excursion
    (delete-other-windows)
    (let* ((gap (make-string (frame-height) ?\n))
           (footer (dsh-emacs-render--reply-footer-label
                    1 '(:reply-seq 3 :text "Original reply") '(copy fork) nil))
           (input (dsh-emacs-gui-test--line-move-chat
                   (concat (make-text-button "Above" nil) gap footer gap
                           (make-text-button "Below" nil) "\n")
                   ""))
           (other (split-window-below))
           (interprogram-cut-function nil)
           (kill-ring nil))
      (set-window-point other input)
      (goto-char (point-min))
      (search-forward "Copy")
      (forward-line -1)
      (recenter 2)
      (redisplay t)
      (should (pos-visible-in-window-p input other))
      (should-not (pos-visible-in-window-p input))
      (let ((top (window-start))
            (origin (point)))
        (execute-kbd-macro (kbd "<backtab>"))
        (should (looking-at "Fork"))
        (should (eq (get-char-property (+ (point) 3) 'face (selected-window))
                    'highlight))
        (should-not (eq (get-char-property (point) 'face other) 'highlight))
        (execute-kbd-macro (kbd "<tab>"))
        (should (looking-at "Copy"))
        (execute-kbd-macro (kbd "RET"))
        (should (equal (car kill-ring) "Original reply"))
        (redisplay t)
        (should (equal (get-char-property (point) 'display (selected-window))
                       "Copied"))
        (should-not (get-char-property (point) 'display other))
        (execute-kbd-macro (kbd "C-g"))
        (should (= (point) origin))
        (should (eq (key-binding (kbd "C-g")) #'keyboard-quit))
        (should-not (eq (get-char-property (point) 'face) 'highlight))
        (should (= top (window-start)))
        (should (= input (window-point other)))))))

(ert-deftest dsh-emacs-gui-chat-line-move-to-line-start ()
  "Display rows wrap with word-wrap; up/down land on each row's start."
  (skip-unless (display-graphic-p))
  (let* ((frame (selected-frame))
         (width (frame-width frame))
         (height (frame-height frame)))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (set-frame-size frame 80 30)
          (with-temp-buffer
            ;; Build the first logical line from short words that exactly fill
            ;; the row up to a space, followed by a word that cannot fit; the
            ;; continuation row therefore starts at a display-derived point.
            (let* ((w (window-body-width))
                   (n (max 4 (/ (- w 1) 5)))
                   (row-text (mapconcat #'identity (make-list n "word") " "))
                   (continuation "ABCDEFGHIJKLMNOPQRST")
                   (row-length (length row-text))
                   (continuation-start (+ (point-min) row-length 1))
                   (blank-start (+ continuation-start (length continuation) 1))
                   (short-start (1+ blank-start))
                   (input-start
                    (dsh-emacs-gui-test--line-move-chat
                     (concat row-text " " continuation "\n\nSECOND LINE\n")
                     "draft here"))
                   (input-end (dsh-emacs--input-end)))
              (ert-info ((format "w=%s row-text=%s continuation-start=%s blank=%s short=%s input=%s..%s"
                                 w row-length continuation-start blank-start
                                 short-start input-start input-end))
                ;; Up from the end of the draft lands at the short line's
                ;; start, not at the line end where goal-column motion lands.
                (goto-char input-end)
                (execute-kbd-macro (kbd "C-p"))
                (should (= (point) short-start))
                (should (zerop (current-column)))
                (execute-kbd-macro (kbd "C-p"))
                (should (= (point) blank-start))
                ;; The continuation row of the wrapped paragraph is its own
                ;; stop, at its visual row start.
                (execute-kbd-macro (kbd "C-p"))
                (should (= (point) continuation-start))
                (execute-kbd-macro (kbd "C-p"))
                (should (= (point) (point-min)))
                ;; Down from the middle of the first row lands at the start of
                ;; the continuation row, then on the blank and short lines.
                (goto-char (+ (point-min) 3))
                (execute-kbd-macro (kbd "<down>"))
                (should (= (point) continuation-start))
                (execute-kbd-macro (kbd "C-n"))
                (should (= (point) blank-start))
                (execute-kbd-macro (kbd "C-n"))
                (should (= (point) short-start))
                (execute-kbd-macro (kbd "C-n"))
                (should (= (point) input-start))
                (execute-kbd-macro (kbd "C-n"))
                (should (= (point) input-end))
                ;; With the option off, stock column-preserving motion keeps
                ;; the visual column across the wrap instead of landing at the
                ;; continuation row's start.
                (let ((dsh-emacs-line-move-to-line-start nil))
                  (goto-char (+ (point-min) 5))
                  (execute-kbd-macro (kbd "C-n"))
                  (should (= (point) (+ continuation-start 5)))
                  (should (> (current-column) 0))))))
          ;; Composer editing keeps column-preserving motion in the real
          ;; display path; leaving the input lands at the transcript start.
          (with-temp-buffer
            (let* ((input-start
                    (dsh-emacs-gui-test--line-move-chat
                     "FIRST LINE\n"
                     "first input line\nsecond longer input line"))
                   (second-line (+ input-start (length "first input line") 1)))
              (goto-char second-line)
              (execute-kbd-macro (kbd "C-p"))
              (should (= (point) input-start))
              (should (= (current-column) 2))
              (execute-kbd-macro (kbd "C-p"))
              (should (= (point) (point-min)))))
          ;; Stock editing goal memory survives a short middle line and a
          ;; bottom clamp across the wrapper commands.
          (with-temp-buffer
            (let* ((input-start
                    (dsh-emacs-gui-test--line-move-chat
                     "" "abcdefghij\nxy\nklmnopqrst"))
                   (row1col8 (+ input-start 6)))
              (goto-char row1col8)
              (execute-kbd-macro (kbd "<down> <up>"))
              (should (= (point) row1col8))
              (should (= (current-column) 8))
              (goto-char row1col8)
              (let ((dsh-emacs-line-move-to-line-start nil))
                (execute-kbd-macro (kbd "<down> <up>"))
                (should (= (point) row1col8))
                (should (= (current-column) 8)))))
          (with-temp-buffer
            (let* ((input-start
                    (dsh-emacs-gui-test--line-move-chat
                     "" "abcdefghij\nklmnopqrst"))
                   (row2 (+ input-start (length "abcdefghij") 1))
                   (row2-end (+ row2 (length "klmnopqrst"))))
              (goto-char row2-end)
              (execute-kbd-macro (kbd "<down> <down> <up>"))
              (should (= (current-column) 10))
              (should (= (point) (+ input-start 8))))))
      (set-frame-size frame width height))))

(ert-deftest dsh-emacs-gui-chat-line-move-wrapped-first-row ()
  "An unbroken wrapped first draft row does not trap upward motion."
  (skip-unless (display-graphic-p))
  (let* ((frame (selected-frame))
         (width (frame-width frame))
         (height (frame-height frame)))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (set-frame-size frame 80 30)
          (with-temp-buffer
            (let* ((long (apply #'concat
                                (make-list 6 "abcdefghijklmnopqrstuvwxyz")))
                   (input-start
                    (dsh-emacs-gui-test--line-move-chat
                     "FIRST LINE\nSECOND LINE\n" "abc\ndef\nghi")))
              (goto-char (1+ input-start))
              (kill-new (concat long "\n"))
              (let ((interprogram-paste-function nil))
                (execute-kbd-macro (kbd "C-y")))
              ;; Climb to the first editable position.  Depending on the
              ;; font, the unbroken line may use more than two display rows.
              (let ((limit 30))
                (while (and (> (point) input-start) (> limit 0))
                  (execute-kbd-macro (kbd "C-p"))
                  (setq limit (1- limit))))
              (should (= (point) input-start))
              ;; The next Up must leave the composer, not clamp back to the
              ;; editable start behind the prompt.
              (execute-kbd-macro (kbd "C-p"))
              (should (= (point) 12))
              (should (looking-at "SECOND LINE"))
              ;; Prefix arguments skip the phantom prompt-row stop too.
              (goto-char input-start)
              (execute-kbd-macro (kbd "C-u 2 C-p"))
              (should (= (point) 1))
              (should (looking-at "FIRST LINE")))))
      (set-frame-size frame width height))))

(defun dsh-emacs-gui-test-run-and-exit ()
  "Run GUI display tests, write their log, then exit this Emacs process."
  (let ((log (or (getenv "DSH_GUI_TEST_LOG")
                 (expand-file-name "dsh-emacs-gui-test.log"
                                   temporary-file-directory)))
        (message-log-max t)
        (inhibit-message t)
        (failed t)
        (exit-code 1))
    (unwind-protect
        (progn
          (condition-case err
              (progn
                (unless (and (not noninteractive) (display-graphic-p))
                  (error "GUI display tests require a graphical Emacs"))
                (let ((stats (ert-run-tests-batch "^dsh-emacs-gui-")))
                  (setq failed
                        (> (ert-stats-completed-unexpected stats) 0))))
            (error (message "GUI display tests failed: %S" err)))
          (with-temp-file log
            (insert (with-current-buffer (messages-buffer) (buffer-string))))
          (unless failed (setq exit-code 0)))
      (kill-emacs exit-code))))

(defun dsh-emacs-gui-test-start ()
  "Schedule GUI tests after startup and exit with their result.
Use only in a separate test process; see the invocation in this file."
  (unless (and (not noninteractive) (display-graphic-p))
    (error "GUI display tests require a graphical Emacs; omit --batch"))
  (run-with-idle-timer 0 nil #'dsh-emacs-gui-test-run-and-exit))

;;; dsh-gui.el ends here
