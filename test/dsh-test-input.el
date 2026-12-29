;;; dsh-test-input.el --- Input tests -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "28.1"))

(require 'dsh-test-support)

(ert-deftest dsh-emacs-test-input-context-explicit-editor-scopes ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (emacs-lisp-mode)
    (setq buffer-file-name (expand-file-name "example.el"))
    (insert ";; Header\n\n(defun demo ()\n  (+ 1 2))\n\n;; Tail")
    (goto-char (point-min))
    (search-forward "+ 1")
    (let ((transient-mark-mode t)
          (source (current-buffer))
          (draft (generate-new-buffer " *dsh-context-draft*")))
      (set-mark (- (point) 3))
      (save-window-excursion
        (unwind-protect
            (cl-letf (((symbol-function 'dsh-emacs--select-context-target)
                       (lambda (_owner _dir) draft)))
              (with-current-buffer draft (dsh-emacs-draft-mode))
              (call-interactively #'dsh-emacs-add-context-region)
              (should (equal (buffer-string)
                             "[example.el:4-4 · region · modified]\n```\n+ 1\n```\n"))
              (erase-buffer)
              (with-current-buffer source
                (call-interactively #'dsh-emacs-add-context-defun))
              (should (equal (buffer-string)
                             (concat "[example.el:3-4 · defun · modified]\n"
                                     "```\n(defun demo ()\n  (+ 1 2))\n```\n")))
              (erase-buffer)
              (with-current-buffer source
                (narrow-to-region (line-beginning-position) (point-max))
                (call-interactively #'dsh-emacs-add-context-buffer))
              (should (equal (buffer-string)
                             (concat "[example.el:4-6 · buffer · modified]\n"
                                     "```\n  (+ 1 2))\n\n;; Tail\n```\n"))))
          (kill-buffer draft))))))

(ert-deftest dsh-emacs-test-input-context-prose-paragraph ()
  :tags '(dsh-unit)
  (dolist (mode '(text-mode org-mode))
    (with-temp-buffer
      (funcall mode)
      (setq buffer-file-name (expand-file-name "notes.org"))
      (insert "First\n\n  第二段\n  continued\n\nLast")
      (goto-char (point-min))
      (search-forward "第二段")
      (let ((expected (concat "[notes.org:3-4 · paragraph · modified]\n"
                              "```\n  第二段\n  continued\n```\n"))
            (transient-mark-mode t)
            (pos (point)))
        (should (equal (dsh-emacs-input--context-snapshot nil) expected))
        (set-mark (- (point) 3))
        (should (equal (dsh-emacs-input--context-snapshot nil 'paragraph)
                       expected))
        (should (= (point) pos))
        (should (equal (dsh-emacs-input--context-snapshot nil)
                       "[notes.org:3-3 · region · modified]\n```\n第二段\n```\n"))))))

(ert-deftest dsh-emacs-test-input-context-missing-scope-stays-at-source ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (insert "  \n\n")
    (let ((source (current-buffer))
          (pos (point)))
      (cl-letf (((symbol-function 'dsh-emacs--select-context-target)
                 (lambda (&rest _) (ert-fail "Unexpected chat selection"))))
        (dolist (command '(dsh-emacs-add-context-region
                           dsh-emacs-add-context-paragraph
                           dsh-emacs-add-context-defun
                           dsh-emacs-add-context-hunk
                           dsh-emacs-add-context-diff
                           dsh-emacs-add-context-reply))
          (should-error (call-interactively command) :type 'user-error)
          (should (eq source (current-buffer)))
          (should (= pos (point))))
        (emacs-lisp-mode)
        (insert ";; No definition here")
        (should-error (dsh-emacs-add-context-defun) :type 'user-error)))))

(ert-deftest dsh-emacs-test-input-context-chat-paragraph-and-reply ()
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (dsh-emacs-mode)
      (dsh-emacs-modeline-setup)
      (setq dsh-emacs--buffer-session "source")
      (dsh-emacs-render-user-message
       '((seq . 1) (data . ((content . [((type . "text") (text . "Question"))])))))
      (dsh-emacs-render-assistant-message
       '((seq . 2) (data . ((turn . 1) (step . 1)
                            (message . ((content . [((type . "text")
                                                     (text . "Alpha\n\nBeta 1\nBeta 2"))])))))))
      (dsh-emacs-render-assistant-message
       '((seq . 3) (data . ((turn . 1) (step . 2)
                            (message . ((content . [((type . "text")
                                                     (text . "Unrelated"))])))))))
      (goto-char dsh-emacs--input-marker)
      (insert "draft")
      (goto-char (point-min))
      (search-forward "Question")
      (cl-letf (((symbol-function 'dsh-emacs--project-root)
                 (lambda () (ert-fail "Unexpected project lookup")))
                ((symbol-function 'dsh-emacs--select-context-target)
                 (lambda (&rest _) (ert-fail "Unexpected chat selection"))))
        (should-error (dsh-emacs-add-context-reply) :type 'user-error)
        (should-error (dsh-emacs-add-context-dwim) :type 'user-error)
        (search-forward "Beta 1")
        (let ((pos (point))
              (transient-mark-mode t)
              (paragraph "draft\n> Beta 1\n> Beta 2\n\n"))
          (call-interactively #'dsh-emacs-add-context-dwim)
          (should (equal (dsh-emacs--get-input) paragraph))
          (call-interactively (key-binding (kbd "M-,")))
          (should (= (point) pos))
          (set-mark (- pos 4))
          (call-interactively #'dsh-emacs-add-context-reply)
          (should (= (point) (dsh-emacs--input-end)))
          (insert "Why?")
          (should (equal (dsh-emacs--get-input)
                         (concat paragraph "> Alpha\n>\n> Beta 1\n> Beta 2\n\nWhy?")))
          (call-interactively (key-binding (kbd "M-,")))
          (should (= (point) pos)))))))

(ert-deftest dsh-emacs-test-input-context-region-inside-one-reply ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((transient-mark-mode t)
          (inhibit-read-only t))
      (goto-char (point-min))
      (insert (propertize "First\n  Second\n" 'dsh-emacs-assistant-message 1
                          'read-only t)
              (propertize "Other" 'dsh-emacs-assistant-message 2))
      (goto-char (point-min))
      (set-mark (+ (point) 2))
      (search-forward "Sec")
      (should (equal-including-properties
               (dsh-emacs-input--context-snapshot nil)
               "> rst\n>   Sec\n\n"))
      ;; The exclusive end can be the start of the next reply.
      (forward-line)
      (exchange-point-and-mark)
      (should (equal (dsh-emacs-input--context-snapshot nil 'region)
                     "> rst\n>   Second\n\n"))
      (set-mark (+ (mark) 5))
      (should (string-suffix-p " · region]\n```\nrst\n  Second\nOther\n```\n"
                               (dsh-emacs-input--context-snapshot nil))))))

(ert-deftest dsh-emacs-test-input-context-region-defun-and-buffer ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (emacs-lisp-mode)
    (setq buffer-file-name (expand-file-name "src/example.el"))
    (insert ";; Header\n\n(defun demo ()\n  (message \"你好\"))\n\n;; End")
    (goto-char (point-min))
    (search-forward "你好")
    (let ((transient-mark-mode t))
      (set-mark (- (point) 2))
      (put-text-property (mark) (point) 'face 'bold)
      (should (equal-including-properties
               (dsh-emacs-input--context-snapshot default-directory)
               "[src/example.el:4-4 · region · modified]\n```\n你好\n```\n")))
    (deactivate-mark)
    (should (equal (dsh-emacs-input--context-snapshot default-directory)
                   (concat "[src/example.el:3-4 · defun · modified]\n```\n"
                           "(defun demo ()\n  (message \"你好\"))\n```\n")))
    (goto-char (point-max))
    (should (equal (dsh-emacs-input--context-snapshot default-directory)
                   (concat "[src/example.el:1-6 · buffer · modified]\n```\n"
                           (buffer-string) "\n```\n")))))

(ert-deftest dsh-emacs-test-input-context-respects-narrowing-and-fences ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (insert "hidden\n```\nx\n```\nhidden")
    (narrow-to-region 8 18)
    (should (equal (dsh-emacs-input--context-snapshot nil)
                   (concat "[" (buffer-name) ":2-4 · buffer]\n"
                           "````\n```\nx\n```\n````\n")))))

(ert-deftest dsh-emacs-test-input-context-empty-or-declined-before-routing ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (should-error (dsh-emacs-input--context-snapshot nil) :type 'user-error)
    (insert (make-string 40000 ?x))
    (let (asked)
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (prompt) (setq asked prompt) nil)))
        (should-error (dsh-emacs-input--context-snapshot nil) :type 'user-error)
        (should (string-match-p "40000" asked))))))

(ert-deftest dsh-emacs-test-input-context-reuses-draft-outside-nested-project ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--server-generation 12345)
        (starts 0) draft)
    (save-window-excursion
      (unwind-protect
          (cl-letf (((symbol-function 'dsh-emacs--project-root)
                     (lambda (&optional dir)
                       (directory-file-name (or dir default-directory))))
                    ((symbol-function 'dsh-emacs-server-ensure-async)
                     (lambda (_callback)
                       (cl-incf starts)
                       (setq draft (current-buffer)))))
            (with-temp-buffer
              (dsh-emacs-draft-mode)
              (setq default-directory dsh-emacs-test-directory)
              (insert "nested worktree")
              (with-temp-buffer
                (setq default-directory dsh-emacs-test-root)
                (insert "first")
                (let ((source (current-buffer)))
                  (call-interactively #'dsh-emacs-add-context-dwim)
                  (should (= 1 starts))
                  (should (eq (current-buffer) draft))
                  (should (derived-mode-p 'dsh-emacs-draft-mode))
                  (insert "question")
                  (with-current-buffer source
                    (erase-buffer)
                    (insert "second")
                    (dsh-emacs-add-context-dwim))
                  (should (= 1 starts))
                  (should (string-match-p "first\n```\nquestion\n" (buffer-string)))
                  (should (string-suffix-p "second\n```\n" (buffer-string)))))
              (should (equal (buffer-string) "nested worktree"))))
        (when (buffer-live-p draft) (kill-buffer draft))))))

(ert-deftest dsh-emacs-test-input-context-chooses-chat-and-preserves-draft ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--server-generation 12345)
        (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
        dsh-emacs--current-session dsh-emacs--current-buffer
        (files '(((file . "/tmp/a") (name . "a") (bytes . 12))))
        choices)
    (save-window-excursion
      (with-temp-buffer
        (dsh-emacs-draft-mode)
        (let ((other (buffer-name)))
          (with-temp-buffer
            (dsh-emacs-mode)
            (dsh-emacs-modeline-setup)
            (setq dsh-emacs--buffer-session "chosen"
                  dsh-emacs--pending-attachments files)
            (puthash "chosen" (current-buffer) dsh-emacs--chat-buffers)
            (goto-char dsh-emacs--input-marker)
            (insert "Ask ")
            (dsh-emacs-reference--insert-at-point "@[topic](dsh-session:one)")
            (goto-char (point-min))
            (let ((chat (current-buffer)))
              (with-temp-buffer
                (insert "quoted")
                (cl-letf (((symbol-function 'dsh-emacs--project-root) #'ignore)
                          ((symbol-function 'completing-read)
                           (lambda (_prompt entries &rest _)
                             (setq choices entries)
                             (buffer-name chat))))
                  (call-interactively #'dsh-emacs-add-context-dwim))
                (should (eq (current-buffer) chat)))
              (should (assoc other choices))
              (should (eq chat (cdr (assoc (buffer-name chat) choices)))))
            (should (string-prefix-p "Ask @[topic](dsh-session:one)\n["
                                     (dsh-emacs--get-input)))
            (should (string-suffix-p "quoted\n```\n" (dsh-emacs--get-input)))
            (should (= (point) (1- (point-max))))
            (should (eq files (dsh-emacs-pending-attachments)))
            (undo-boundary)
            (undo)
            (should (equal (dsh-emacs--get-input) "Ask @[topic](dsh-session:one)"))
            (should (equal (buffer-substring-no-properties
                            dsh-emacs--input-marker (dsh-emacs--input-end))
                           "Ask @topic"))))
        (should (zerop (buffer-size)))))))

(ert-deftest dsh-emacs-test-input-context-protects-shell-drafts ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-draft-mode)
    (dolist (script '("!" " \n!git status"))
      (erase-buffer)
      (insert script)
      (should-error (dsh-emacs-input--append-context "data") :type 'user-error)
      (should (equal (buffer-string) script)))))

(ert-deftest dsh-emacs-test-input-context-refuses-shell-draft-without-navigating ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--server-generation 12345)
        draft source)
    (save-window-excursion
      (delete-other-windows)
      (unwind-protect
          (progn
            (setq draft (generate-new-buffer " *dsh-test-shell-draft*"))
            (with-current-buffer draft
              (dsh-emacs-draft-mode)
              (setq default-directory dsh-emacs-test-root)
              (insert "!echo hi"))
            (setq source (generate-new-buffer " *dsh-test-context-source*"))
            (switch-to-buffer source)
            (setq default-directory dsh-emacs-test-root)
            (insert "source text")
            (cl-letf (((symbol-function 'dsh-emacs--project-root)
                       (lambda (&optional dir)
                         (directory-file-name (or dir default-directory)))))
              (should-error (call-interactively #'dsh-emacs-add-context-dwim)
                            :type 'user-error))
            (should (eq (current-buffer) source))
            (should (equal (buffer-string) "source text"))
            (with-current-buffer draft
              (should (equal (buffer-string) "!echo hi"))))
        (when (buffer-live-p source) (kill-buffer source))
        (when (buffer-live-p draft) (kill-buffer draft))))))

(ert-deftest dsh-emacs-test-input-context-remote-requires-explicit-target ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-base-url "https://dsh.example.org")
        (dsh-emacs--server-generation 12345)
        asked)
    (with-temp-buffer
      (dsh-emacs-draft-mode)
      (insert "remote draft")
      (with-temp-buffer
        (insert "local source")
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt entries &rest _)
                     (setq asked (length entries))
                     "")))
          (should-error (dsh-emacs-add-context-dwim) :type 'user-error)))
      (should (equal 1 asked))
      (should (equal "remote draft" (buffer-string))))))

(ert-deftest dsh-emacs-test-input-owner-load-and-consumption ()
  :tags '(dsh-unit)
  (pcase-let ((`(,status . ,output)
               (dsh-test--fresh-process
                '(progn
                   (require 'ert)
                   (let ((before pre-command-hook))
                     (require 'dsh-emacs-input)
                     (should-not (featurep 'dsh-emacs))
                     (should (equal pre-command-hook before))
                     (should-not
                      (advice-member-p #'dsh-emacs--composer-kill-region
                                       'kill-region)))
                   (with-temp-buffer
                     (insert "prefix ")
                     (setq dsh-emacs--input-marker (point-marker))
                     (insert "draft")
                     (should (equal (dsh-emacs--get-input) "draft"))
                     (dsh-emacs--clear-input)
                     (should (equal (buffer-string) "prefix "))
                     (should (equal dsh-emacs--undo-consumed "draft"))
                     (dsh-emacs--replace-input "replacement")
                     (should (equal (dsh-emacs--get-input) "replacement")))))))
    (ert-info (output)
      (should (equal status 0))
      (should (equal output "")))))

(defun dsh-emacs-test--read-char-insert-command ()
  "Read one interactive character, then insert it."
  (interactive)
  (insert (format "%c" (read-char "pick: "))))

(defun dsh-emacs-test--unlisted-insert-command ()
  "An insertion command the pre-command route does not name."
  (interactive)
  (insert "X"))

(defun dsh-emacs-test--user-echo-count (needle)
  "Count transcript user blocks whose body contains NEEDLE.
Blocks are located by the `dsh-emacs-user-message' property, so a restored
input-area draft (which carries no such property) is not counted."
  (let ((prop 'dsh-emacs-user-message)
        (pos (point-min))
        (n 0))
    (while (< pos (point-max))
      (let ((start (if (get-text-property pos prop)
                       pos
                     (next-single-property-change pos prop nil (point-max)))))
        (if (or (null start) (>= start (point-max)))
            (setq pos (point-max))
          (let ((end (or (next-single-property-change start prop nil (point-max))
                         (point-max))))
            (when (string-match-p
                   (regexp-quote needle)
                   (buffer-substring-no-properties start end))
              (setq n (1+ n)))
            (setq pos end)))))
    n))


;; --- Test 16: buffer modes ---
(ert-deftest dsh-emacs-test-input-dsh-emacs-mode-activates ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (ert-info ((format "%s" "dsh-emacs-mode activates"))
      (should (eq major-mode 'dsh-emacs-mode)))
    (ert-info ((format "%s" "input-marker variable exists"))
      (should (local-variable-p 'dsh-emacs--input-marker)))
    (ert-info ((format "%s" "input-marker marker created"))
      (should dsh-emacs--input-marker))))

;; --- Test 17: input area is writable ---
(ert-deftest dsh-emacs-test-input-input-area-writable ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    ;; New sessions install the structural end-of-buffer overlay after the input area.  Inserting at the
    ;; marker must still work even though the prompt itself is read-only.
    (dsh-emacs-modeline-setup)
    (goto-char dsh-emacs--input-marker)
    (insert "test input")
    (should (string= (buffer-substring-no-properties
                      dsh-emacs--input-marker (point-max))
                     "test input\n"))
    (should (string= (dsh-emacs--get-input) "test input"))))

;; --- Test 17b: the input area does not inherit the prompt's accent face ---
(ert-deftest dsh-emacs-test-input-input-prompt-carries-face ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (let* ((pos (marker-position dsh-emacs--input-marker))
           (prompt-face (get-text-property (1- pos) 'face)))
      ;; Precondition: the ❯ prompt itself carries the accent face.
      (ert-info ((format "%s" "input-prompt-carries-face"))
        (should prompt-face))
      ;; Typing runs `insert-and-inherit' (Emacs 31 `self-insert-command'),
      ;; which copies the previous character's face.  The prompt's
      ;; `rear-nonsticky' list must exclude `face', otherwise manual input
      ;; turns blue while pasted/completed text stays default colored.
      (goto-char pos)
      (insert-and-inherit "t")
      (ert-info ("Input rejects prompt face inheritance")
        (should-not (get-text-property pos 'face))))))

;; --- Test 27e: telega-style scroll discipline (chatbuf buffer-local) ---
(ert-deftest dsh-emacs-test-input-chat-buffer-scroll-discipline ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (ert-info ((format "%s" "chat-buffer-scroll-discipline"))
      (should (and (local-variable-p 'scroll-conservatively (current-buffer))
                   (= 101 scroll-conservatively)
                   (= 0 (or next-screen-context-lines -1))
                   scroll-error-top-bottom)))))

(ert-deftest dsh-emacs-test-input-reveal-scrolls-only-the-chats-window ()
  :tags '(dsh-unit)
  (let* ((config (current-window-configuration))
         (chat (generate-new-buffer " *t-reveal-chat*"))
         (other (generate-new-buffer " *t-reveal-other*"))
         calls)
    (unwind-protect
        (progn
          (with-current-buffer chat
            (dsh-emacs-mode)
            (dsh-emacs-modeline-setup)
            (goto-char dsh-emacs--input-marker)
            (insert "draft"))
          (set-window-buffer (selected-window) other)
          (let ((chat-window (split-window (selected-window))))
            (set-window-buffer chat-window chat)
            (with-current-buffer chat
              (let ((this-command 'self-insert-command))
                (goto-char (dsh-emacs--input-end))
                (cl-letf (((symbol-function 'pos-visible-in-window-p)
                           (lambda (&rest _) nil))
                          ((symbol-function 'recenter)
                           (lambda (&rest args)
                             (push (list (current-buffer) (selected-window)
                                         (window-buffer (selected-window))
                                         args)
                                   calls))))
                  (ert-info ((format "%s"
                                     "typing-updates-only-a-window-showing-the-chat"))
                    (dsh-emacs--reveal-input-when-typing)
                    (should-not calls)
                    (set-window-buffer (selected-window) chat)
                    (dsh-emacs--reveal-input-when-typing)
                    (should (equal calls
                                   (list (list chat (selected-window) chat
                                               '(-1)))))))))))
      (set-window-configuration config)
      (when (buffer-live-p chat) (kill-buffer chat))
      (when (buffer-live-p other) (kill-buffer other)))))

;; --- Test 24: the input anchor occupies its own line (before the bottom
;; structural line) ---
(ert-deftest dsh-emacs-test-input-input-anchor-keeps-own-line ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    ;; The anchor prompt line always ends with a newline and sits right before
    ;; the end-of-buffer newline, so point-max never falls inside the editable input.
    (let ((mode-line-start (overlay-start dsh-emacs--modeline-overlay)))
      (ert-info ((format "%s" "input-anchor-keeps-own-line"))
        (should (and (eq (char-before mode-line-start) ?\n)
                     ;; the anchor prompt is on its own line, before the end-of-buffer newline
                     (save-excursion
                       (goto-char dsh-emacs--input-marker)
                       (eq (char-after (line-beginning-position)) ?❯))))))))

;; --- Test 33: cursor locked to the editable input area ---
(ert-deftest dsh-emacs-test-input-cursor-can-move-up-into-history ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((inhibit-read-only t))
      (save-excursion
        (goto-char (point-min))
        (insert "user  hello\n")
        (put-text-property (point-min) (1- (point)) 'read-only t)))
    (let ((dsh-emacs--current-buffer (current-buffer)))
      (dsh-emacs--ensure-input-marker)
      (let ((mpos (marker-position dsh-emacs--input-marker)))
        ;; Moving up into the read-only transcript to read → should be allowed (the cursor
        ;; stays put)
        (goto-char (point-min))
        (dsh-emacs--lock-cursor-to-input)
        (ert-info ((format "%s" "cursor-can-move-up-into-history"))
          (should (= (point) (point-min))))
        ;; Cursor trying to move below the input area → should be clamped to the input
        ;; area end
        (goto-char (point-max))
        (dsh-emacs--lock-cursor-to-input)
        (let ((input-end (dsh-emacs--input-end)))
          (ert-info ((format "%s" "cursor-cannot-move-below-input"))
            (should (>= (point) mpos)))))
      ;; Typing directly from the read-only history area → should be routed back to the
      ;; input area (avoids text-read-only)
      (let ((this-command 'self-insert-command))
        (goto-char (point-min))
        (dsh-emacs--route-typing-to-input)
        (ert-info ((format "%s" "typing-in-history-routes-to-input"))
          (should (= (point) (marker-position dsh-emacs--input-marker))))))))

;; --- Test 33c: typing from below the input area, and standard insert commands
;; (RET/TAB/insert-char), route back to the editable draft ---
(ert-deftest dsh-emacs-test-input-route-typing-from-below-and-standard-inserts ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (goto-char dsh-emacs--input-marker)
    (insert "draft")
    (let ((marker (marker-position dsh-emacs--input-marker))
          (input-end (dsh-emacs--input-end)))
      ;; Below the input area (a stray click on the separator): continue at
      ;; the end of the draft, not at its start.
      (goto-char (point-max))
      (let ((this-command 'self-insert-command))
        (dsh-emacs--route-typing-to-input))
      (ert-info ((format "%s" "typing-below-input-routes-to-draft-end"))
        (should (= (point) input-end)))
      ;; Inside the editable draft typing must stay where the cursor is.
      (goto-char (+ marker 2))
      (let ((this-command 'self-insert-command)
            (inside (point)))
        (dsh-emacs--route-typing-to-input)
        (ert-info ((format "%s" "typing-inside-draft-keeps-point"))
          (should (= (point) inside))))
      ;; RET/TAB/insert-char from the transcript route like typing does.
      (dolist (command '(newline indent-for-tab-command insert-char))
        (goto-char (point-min))
        (let ((this-command command))
          (dsh-emacs--route-typing-to-input))
        (ert-info ((format "%s" (format "route-%s-from-history" command)))
          (should (= (point) marker)))))))

;; --- Test 33e: routed newline commands survive the read-only prompt space ---
;; electric-indent's post-self-insert cleanup and `newline-and-indent' both
;; call `delete-horizontal-space'; without a clamp they try to delete the
;; read-only `❯ ' space and fail before the newline lands.
(ert-deftest dsh-emacs-test-input-routed-newlines-keep-the-prompt-space ()
  :tags '(dsh-unit)
  (let ((electric-was electric-indent-mode))
    (unwind-protect
        (progn
          (electric-indent-mode 1)
          (dolist (command '(newline newline-and-indent
                             electric-newline-and-maybe-indent))
            (with-temp-buffer
              (dsh-emacs-mode)
              (dsh-emacs-modeline-setup)
              (let ((inhibit-read-only t))
                (goto-char (point-min))
                (insert "user  old\n")
                (put-text-property (point-min) (1- (point)) 'read-only t))
              (dsh-emacs--ensure-input-marker)
              (let ((marker (marker-position dsh-emacs--input-marker)))
                (goto-char (point-min))
                (let ((this-command command))
                  (dsh-emacs--route-typing-to-input))
                (let ((this-command command))
                  (call-interactively command))
                (ert-info ((format "%s" (format "routed-%s-keeps-prompt-space"
                                                command)))
                  (should (eq (char-before marker) ?\s))
                  (should (equal (buffer-substring-no-properties
                                  marker (1+ marker))
                                 "\n")))))))
      (electric-indent-mode (if electric-was 1 -1)))))

;; Unlisted commands retain the transcript's standard read-only behavior.
(ert-deftest dsh-emacs-test-input-unlisted-command-keeps-history-read-only ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (goto-char (+ (point-min) 2))
    (should-error (command-execute 'dsh-emacs-test--unlisted-insert-command)
                  :type 'text-read-only)
    (should (string-empty-p (dsh-emacs--get-input)))))

;; Explicit extensions route before the command reads interactive input.
(ert-deftest dsh-emacs-test-input-configured-command-reads-once ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-composer-typing-commands
         (cons 'dsh-emacs-test--read-char-insert-command
               dsh-emacs-composer-typing-commands)))
    (with-temp-buffer
      (dsh-emacs-mode)
      (goto-char (+ (point-min) 2))
      (let ((this-command 'dsh-emacs-test--read-char-insert-command)
            (unread-command-events '(?a ?b)))
        (dsh-emacs--route-typing-to-input)
        (command-execute this-command)
        (should (equal (dsh-emacs--get-input) "a"))
        (should (equal unread-command-events '(?b)))))))

(ert-deftest dsh-emacs-test-input-insert-register-from-history-lands-in-input ()
  :tags '(dsh-unit)
  (let ((register-alist '((?a . "hello"))))
    (with-temp-buffer
      (dsh-emacs-mode)
      (goto-char (+ (point-min) 2))
      (let ((this-command 'insert-register)
            (unread-command-events '(?a ?b)))
        (dsh-emacs--route-typing-to-input)
        (call-interactively 'insert-register)
        (should (equal (dsh-emacs--get-input) "hello"))
        (should (equal unread-command-events '(?b)))))))

;; --- Test 33d: submitted text is trimmed like the web composer ---
(ert-deftest dsh-emacs-test-input-pending-submissions-settle-independently ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "pending-prompts")
    (let ((dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
          (clear-input (symbol-function 'dsh-emacs--clear-input))
          (origin (current-buffer))
          callbacks)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (_method _params callback) (push callback callbacks)))
                ((symbol-function 'dsh-emacs--clear-input)
                 (lambda ()
                   ;; Registration precedes consuming the user's input.
                   (should dsh-emacs--pending-submissions)
                   (funcall clear-input))))
        ;; The direct plain path is also used by queue Send Now.
        (dsh-emacs--submit-literal "same text")
        (dsh-emacs--submit-literal "same text" :mode 'queue)
        (should (= (length dsh-emacs--pending-submissions) 2))
        (with-temp-buffer
          (funcall (cadr callbacks) nil '((message . "rejected")))
          (should-not dsh-emacs--pending-submissions))
        (should (= (length dsh-emacs--pending-submissions) 1))
        (should (equal (dsh-emacs--get-input) "same text"))
        (dsh-emacs--replace-input "newer draft")
        ;; A repeated old callback cannot settle the remaining submission
        ;; or roll back a newer draft, even with identical message text.
        (funcall (cadr callbacks) nil '((message . "duplicate")))
        (should (= (length dsh-emacs--pending-submissions) 1))
        (should (equal (dsh-emacs--get-input) "newer draft"))
        (with-temp-buffer (funcall (car callbacks) t '((accepted . t))))
        (should (eq (current-buffer) origin))
        (should-not dsh-emacs--pending-submissions)
        (should (equal (dsh-emacs--get-input) "newer draft"))))))

(ert-deftest dsh-emacs-test-input-pending-submission-releases-on-nonlocal-exit ()
  :tags '(dsh-unit)
  (dolist (mode '(plain deferred command))
    (dolist (stage '(start callback))
      (dolist (failure '(error quit))
        (with-temp-buffer
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "pending-error")
          (let ((dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
                (dsh-emacs--input-history nil)
                callback result)
            (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                       (lambda (_method _params cb)
                         (if (eq stage 'start)
                             (signal failure '("startup failure"))
                           (setq callback cb))))
                      ((symbol-function 'dsh-emacs--restore-draft)
                       (lambda (&rest _)
                         (should dsh-emacs--pending-submissions)
                         (signal failure '("rollback failure")))))
              (setq result
                    (condition-case err
                        (progn
                          (pcase mode
                            ('plain (dsh-emacs--submit-literal "text"))
                            ('deferred (dsh-emacs--submit-literal "text" :mode 'queue))
                            ('command (dsh-emacs--submit-dispatch "/unknown")))
                          (when (eq stage 'callback)
                            (should dsh-emacs--pending-submissions)
                            (funcall callback nil '((message . "rejected")))))
                      ((error quit) (car err))))
              (should (eq result
                          (unless (and (eq mode 'command)
                                       (eq stage 'callback) (eq failure 'quit))
                            failure)))
              (should-not dsh-emacs--pending-submissions))))))))

(ert-deftest dsh-emacs-test-input-pending-submission-closed-origin ()
  :tags '(dsh-unit)
  (let ((origin (generate-new-buffer " *pending-closed*"))
        callback restored)
    (unwind-protect
        (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method _params cb) (setq callback cb)))
                  ((symbol-function 'dsh-emacs--restore-draft)
                   (lambda (&rest _) (setq restored t))))
          (with-current-buffer origin
            (dsh-emacs-mode)
            (setq-local dsh-emacs--buffer-session "pending-closed")
            (dsh-emacs--submit-literal "text")
            (should dsh-emacs--pending-submissions))
          (kill-buffer origin)
          (with-temp-buffer
            (insert "other buffer")
            (funcall callback nil '((message . "late failure")))
            (should-not restored)
            (should-not dsh-emacs--pending-submissions)
            (should (equal (buffer-string) "other buffer"))))
      (when (buffer-live-p origin) (kill-buffer origin)))))

(ert-deftest dsh-emacs-test-input-continuation-follows-failure-and-inbox ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq dsh-emacs--buffer-session "recover" dsh-emacs--event-ready t)
    (let ((dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs-events--host-ready t)
          (dsh-emacs--sessions
           (list (dsh-protocol-session--from-alist '((sessionId . "recover"))))))
      (puthash "recover" (current-buffer) dsh-emacs--chat-buffers)
      (dsh-emacs-events--host-control-baseline
       nil '((projections (recover (asOfSeq . 12)
                                   (values (conversationContinuation . 10))))))
      (dsh-emacs-render-event
       '((type . "turn/end") (seq . 6)
         (data (reason (kind . "error") (error . "Old")))))
      (should-not (string-match-p "Continue" (buffer-string)))
      (dsh-emacs-render-event
       '((type . "turn/end") (seq . 10)
         (data (reason (kind . "error") (error . "Latest")))))
      (dsh-emacs-events--apply-snapshot-projections "recover" '((asOfSeq . 11)))
      (should (string-match-p "This turn failed .*Continue\nLatest" (buffer-string)))
      (dsh-emacs-events--host-session-status "recover" t)
      (should-not (string-match-p "Continue" (buffer-string)))
      (should-error (dsh-emacs-continue-generation) :type 'user-error)
      (dsh-emacs-events--host-session-status "recover" nil)
      (should (string-match-p "Continue" (buffer-string)))
      (dolist (inbox '(((next-turn . [((id . "q") (source (kind . "agent")))]))
                       ((next-step . [((id . "s") (source (kind . "user")))]))))
        (dsh-emacs-events--host-apply-projection
         nil `((sessionId . "recover") (key . "inbox") (value . ,inbox)))
        (should-not (string-match-p "Continue" (buffer-string)))
        (should-error (dsh-emacs-continue-generation) :type 'user-error))
      (dsh-emacs-events--host-apply-projection
       nil '((sessionId . "recover") (key . "inbox")
             (value (next-step . [((id . "ctx") (source (kind . "context")))]))))
      (should (string-match-p "Continue" (buffer-string)))
      (dsh-emacs-events--host-control-baseline
       nil '((projections (recover (asOfSeq . 15) (values)))))
      (should-not (string-match-p "Continue" (buffer-string)))
      (dsh-emacs-events--apply-snapshot-projections
       "recover" '((asOfSeq . 16) (values (conversationContinuation . 10))))
      (should (string-match-p "Continue" (buffer-string)))
      (should-error (dsh-emacs-continue-generation 6) :type 'user-error)
      (let ((dsh-emacs--buffer-subagent
             (dsh-protocol-subagent-address-create "p" "recover" "continuable")))
        (should-error (dsh-emacs-continue-generation) :type 'user-error))
      (dsh-emacs-events--host-item
       nil '((type . "projection") (sessionId . "recover") (seq . 17)
             (changes . [((key . "conversationContinuation") (val . nil))])))
      (should-not (string-match-p "Continue" (buffer-string)))
      (should-error (dsh-emacs-continue-generation) :type 'user-error))))

(ert-deftest dsh-emacs-test-input-continue-failed-generation ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq dsh-emacs--buffer-session "retry-chat" dsh-emacs--event-ready t)
    (let ((dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs-events--host-ready t)
          (dsh-emacs--sessions nil)
          (dsh-emacs--input-history '("original"))
          (dsh-emacs--pending-attachments '((:name "unsent")))
          (dsh-emacs-enable-notifications nil)
          requests callback)
      (puthash "retry-chat" (current-buffer) dsh-emacs--chat-buffers)
      (dsh-emacs--replace-input "draft")
      (dsh-emacs-render-event
       '((type . "turn/end") (seq . 7)
         (data (reason (kind . "error") (error . "Timed out")))))
      (should-not (string-match-p "Continue" (buffer-string)))
      (dsh-emacs-events--host-item
       nil '((type . "projection") (sessionId . "retry-chat") (seq . 9)
             (changes . [((key . "conversationContinuation") (val . 7))])))
      (goto-char (point-min))
      (search-forward "Continue")
      (backward-char)
      (should (button-at (point)))
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method args cb)
                   (push (cons method (alist-get 'request args)) requests)
                   (setq callback cb)))
                ((symbol-function 'dsh-emacs--client-time-zone) (lambda () "UTC"))
                ((symbol-function 'dsh-emacs-events-ensure-follow) #'ignore))
        (call-interactively (key-binding (kbd "RET")))
        (should (= 1 (length requests)))
        (should (equal (caar requests) "session/prompt"))
        (let ((first (alist-get 'requestId (cdar requests))))
          (should (stringp first))
          (should (equal (cdar requests)
                         `((requestId . ,first) (sessionId . "retry-chat")
                           (mode . "queue") (content . []) (clientTimeZone . "UTC"))))
          (should-error (dsh-emacs-continue-generation) :type 'user-error)
          (should-not (string-match-p "Continue" (buffer-string)))
          (funcall callback nil '((message . "unavailable")))
          (should-not dsh-emacs--turn-awaiting)
          (should (string-match-p "Continue" (buffer-string)))
          (dsh-emacs-continue-generation)
          (let ((second (alist-get 'requestId (cdar requests))))
            (should-not (equal first second))
            (dsh-emacs-render-event '((type . "turn/start") (seq . 10)))
            (dsh-emacs-render-event
             `((type . "user/message") (seq . 11)
               (data (id . "empty") (content . [])
                     (source (kind . "retry") (rpcId . ,second)))))
            (dsh-emacs-render-event
             '((type . "turn/end") (seq . 12) (data (reason (kind . "done")))))
            (funcall callback nil '((message . "lost reply")))))
        (should (string-match-p "Continuation requested" (buffer-string)))
        (should-not (string-match-p "Continue" (buffer-string)))
        (should-not dsh-emacs--turn-awaiting)
        (should-not dsh-emacs--pending-submissions)
        (should-not dsh-emacs--pending-user-echoes)
        (should-not dsh-emacs--ml-busy)
        (should (equal (dsh-emacs--get-input) "draft"))
        (should (equal (dsh-emacs-pending-attachments) '((:name "unsent"))))
        (should (equal dsh-emacs--input-history '("original")))))))

(ert-deftest dsh-emacs-test-input-submit-trims-message ()
  :tags '(dsh-unit)
  (dolist (mode '(nil queue))
    (with-temp-buffer
      (dsh-emacs-mode)
      (dsh-emacs-modeline-setup)
      (setq-local dsh-emacs--buffer-session "trim-session")
      (let ((draft "  hello  \n")
            (dsh-emacs--input-history nil)
            (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
            sent callback)
        (dsh-emacs--replace-input draft)
        (cl-letf (((symbol-function 'dsh-emacs-subagent-require) #'ignore)
                  ((symbol-function 'dsh-emacs--busy-p) #'ignore)
                  ((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method params cb)
                     (setq sent params callback cb))))
          (dsh-emacs--submit-prompt draft nil mode)
          (let* ((request (alist-get 'request sent))
                 (part (aref (alist-get 'content request) 0)))
            (should (equal (alist-get 'text part) "hello")))
          (should (string-empty-p (dsh-emacs--get-input)))
          (funcall callback nil '((message . "offline")))
          (should (equal (dsh-emacs--get-input) draft)))))))

;; --- Test 33b: cursor clamped at the bottom of the input area — multi-line
;; input is unaffected, and it is independent of the global current-buffer (with
;; multiple sessions, that points at the last opened session) ---
(ert-deftest dsh-emacs-test-input-cursor-clamped-at-input-area-end ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *t33b-chat*"))
         (other (generate-new-buffer " *t33b-other*")))
    (unwind-protect
        (progn
          (with-current-buffer chat
            (dsh-emacs-mode)
            (dsh-emacs-modeline-setup)
            ;; Simulates multiple sessions: the global current-buffer points at another
            ;; session
            (setq dsh-emacs--current-buffer other))
          (with-current-buffer chat
            (let ((inhibit-read-only t))
              (goto-char dsh-emacs--input-marker)
              (insert "line one\nline two\nline three"))
            (let ((input-end (dsh-emacs--input-end)))
              ;; Out of bounds (M-> / clicking the bottom area) → clamped back to the input
              ;; area
              ;; end
              (goto-char (point-max))
              (dsh-emacs--lock-cursor-to-input)
              (ert-info ((format "%s" "cursor-clamped-at-input-area-end"))
                (should (= (point) input-end)))
              ;; Cursor position inside multi-line input does not move (unaffected)
              (goto-char dsh-emacs--input-marker)
              (forward-line 1)
              (let ((mid (point)))
                (dsh-emacs--lock-cursor-to-input)
                (ert-info ((format "%s" "cursor-stays-inside-multi-line-input"))
                  (should (= (point) mid))))
              ;; Stopping exactly at the input area end → not falsely clamped
              (goto-char input-end)
              (dsh-emacs--lock-cursor-to-input)
              (ert-info ((format "%s" "cursor-at-input-end-not-moved"))
                (should (= (point) input-end))))))
      (kill-buffer chat)
      (kill-buffer other))))

;; --- Test 33c: no-stop zone at the input line (`❯ ' icon and to its left); the
;; cursor is pulled back to the edit start ---
(ert-deftest dsh-emacs-test-input-cursor-prompt-zone-line-start-clamped ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--current-buffer (current-buffer)))
      (let* ((mpos (marker-position dsh-emacs--input-marker))
             (line-start (save-excursion
                           (goto-char mpos)
                           (line-beginning-position))))
        ;; Line start (where `C-a' lands, left of the icon) → pulled to the edit start
        (goto-char line-start)
        (dsh-emacs--lock-cursor-to-input)
        (ert-info ((format "%s" "cursor-prompt-zone-line-start-clamped"))
          (should (= (point) mpos)))
        ;; The icon characters themselves (the two characters before the edit start) →
        ;; pulled to the edit start
        (goto-char (- mpos 2))
        (dsh-emacs--lock-cursor-to-input)
        (ert-info ((format "%s" "cursor-prompt-glyph-clamped"))
          (should (= (point) mpos)))
        ;; Stopping exactly at the edit start → not falsely clamped
        (goto-char mpos)
        (dsh-emacs--lock-cursor-to-input)
        (ert-info ((format "%s" "cursor-edit-start-not-moved"))
          (should (= (point) mpos)))
        ;; Transcript area (above the no-stop zone) → not falsely clamped
        (goto-char (point-min))
        (let ((p (point)))
          (dsh-emacs--lock-cursor-to-input)
          (ert-info ((format "%s" "cursor-transcript-above-untouched"))
            (should (= (point) p))))))))

;; --- Test 33d: input marker repair locates by `❯ ' rather than a fixed skip ---
;; When the queue prefix shares the prompt face with the prompt, the anchor lands
;; at the start of the prefix; the repair must land after `❯ ', not blindly skip
;; forward 2 characters into the prefix.
(ert-deftest dsh-emacs-test-input-prompt-anchor-moves-to-prefix-start ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((inhibit-read-only t))
      (goto-char (dsh-emacs-render--input-anchor-pos))
      (insert (propertize "[next: fix] " 'face 'dsh-emacs-input-prompt-face
                          'read-only t))
      (let ((expect (marker-position dsh-emacs--input-marker)))
        (ert-info ((format "%s" "prompt-anchor-moves-to-prefix-start"))
          (should (= (dsh-emacs-render--input-anchor-pos) (- expect 14))))
        (setq dsh-emacs--input-marker nil)
        (dsh-emacs--ensure-input-marker)
        (ert-info ((format "%s" "marker-repaired-after-prompt-glyph"))
          (should (= (marker-position dsh-emacs--input-marker) expect)))))))

;; --- Test 33e: the input-area cursor must not land on a phantom line below the
;; input line (torn modeline overlay) ---
;; User report (split window): the cursor ran below the input line and could not be
;; moved back; the root cause is that when the modeline structural overlay is torn,
;; `dsh-emacs--input-end' falls back to point-max — and point-max is exactly the
;; phantom line below the input line (after the separating newline), so below-clamp
;; becomes a no-op and the cursor stays stuck below the input line until a reopen /
;; refresh rebuilds the overlay.
;; Invariant: even if the overlay disappears while the separating newline remains,
;; `dsh-emacs--input-end' must not equal point-max; when the cursor sits at
;; point-max (the phantom line), lock must pull it back to the input line.
(ert-deftest dsh-emacs-test-input-input-end-torn-overlay-not-phantom ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (goto-char dsh-emacs--input-marker)
    (insert "uuu123")
    ;; Tears the overlay but keeps the separating newline after it (simulating
    ;; split-window follow/overlay churn).
    (when dsh-emacs--modeline-overlay
      (delete-overlay dsh-emacs--modeline-overlay)
      (setq dsh-emacs--modeline-overlay nil))
    ;; The separating newline remains → the input end must not fall back to the
    ;; phantom-line point-max.
    (let* ((end (dsh-emacs--input-end))
           (pmax (point-max))
           (input-line (save-excursion
                         (goto-char (marker-position dsh-emacs--input-marker))
                         (line-number-at-pos))))
      (ert-info ((format "%s" "input-end-torn-overlay-not-phantom"))
        (should (and (< end pmax)
                     (eq (char-after end) ?\n))))
      ;; Cursor sits at point-max (the phantom line) → lock must pull it back to the
      ;; input line.
      (goto-char pmax)
      (let ((below (line-number-at-pos (point))))
        (dsh-emacs--lock-cursor-to-input)
        (ert-info ((format "%s" "cursor-torn-overlay-clamped-to-input-line"))
          (should (and (= (point) end)
                       (< (line-number-at-pos (point)) below)
                       (= (line-number-at-pos (point)) input-line))))))))

;; --- Test 44: a chat buffer never shows modified / closing never prompts to
;; save ---
(ert-deftest dsh-emacs-test-input-chat-buffer-insert-keeps-unmodified ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (insert "hello")
    (ert-info ((format "%s" "chat-buffer-insert-keeps-unmodified"))
      (should (not (buffer-modified-p))))))

;; Transcript edits clear the modified flag without forcing mode-line layout.
(ert-deftest dsh-emacs-test-input-chat-edits-do-not-invalidate-the-mode-line ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((invalidations 0)
          (set-modified (symbol-function 'set-buffer-modified-p)))
      (cl-letf (((symbol-function 'set-buffer-modified-p)
                 (lambda (flag)
                   (cl-incf invalidations)
                   (funcall set-modified flag))))
        (insert "hello")
        (put-text-property (- (point) 5) (point) 'face 'bold))
      (ert-info ((format "%s" "chat-edits-do-not-invalidate-the-mode-line"))
        (should (zerop invalidations))
        (should (not (buffer-modified-p)))))))

(ert-deftest dsh-emacs-test-input-kill-query-fn-clears-modified-allows-kill ()
  :tags '(dsh-unit)
  (let ((buf (get-buffer-create " *dsh-mod-test*")))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (dsh-emacs-mode)
            (insert "x"))
          ;; After external code force-marks the buffer modified, the kill query path
          ;; still lets it through. Contract: only a t from the query function allows the
          ;; kill (returning nil silently blocks it — that was the root cause of the
          ;; previous "cannot close" regression, see test 44b).
          (with-current-buffer buf
            (set-buffer-modified-p t)
            (let ((ret (dsh-emacs--chat-buffer-clear-modified)))
              (ert-info ((format "%s" "kill-query-fn-clears-modified-allows-kill"))
                (should (and (eq ret t) (not (buffer-modified-p)))))))
          ;; Restore the after-change invariant: insertions after a clear still leave the
          ;; buffer unmodified
          (with-current-buffer buf
            (insert "y")
            (ert-info ((format "%s" "chat-buffer-reinsert-stays-clean"))
              (should (not (buffer-modified-p))))))
      (when (buffer-live-p buf) (kill-buffer buf)))))

;; --- Test 44b: the real kill path — the query returns t and the buffer really
;; gets killed ---
(ert-deftest dsh-emacs-test-input-chat-buffer-kill-buffer-succeeds ()
  :tags '(dsh-unit)
  (let ((buf (get-buffer-create " *dsh-kill-test*")))
    (with-current-buffer buf
      (dsh-emacs-mode)
      (insert "x"))
    (let ((res (kill-buffer buf)))
      (ert-info ((format "%s" "chat-buffer-kill-buffer-succeeds"))
        (should (and (eq res t) (not (buffer-live-p buf))))))))

;; --- Test 46: send-or-stop interrupts when busy (session/cancel) and sends
;; when idle ---
(ert-deftest dsh-emacs-test-input-send-or-stop-busy-interrupts-via-cancel ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--input-history nil)
        (dsh-emacs--input-history-pos nil)
        (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
        (dsh-emacs--current-session "sess-cancel")
        (buf (generate-new-buffer " *dsh-interrupt-test*"))
        (calls nil))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (method params _cb)
                       (push (list method params) calls))))
            ;; Busy → pressing C-c C-c again sends session/cancel instead of queueing a
            ;; new message
            (setq-local dsh-emacs--ml-busy t)
            (dsh-emacs-send-or-stop)
            (let* ((call (car calls))
                   (req (cdr (assq 'request (cadr call)))))
              (ert-info ((format "%s" "send-or-stop-busy-interrupts-via-cancel"))
                (should (and (string= "session/cancel" (car call))
                             (string= "sess-cancel"
                                      (cdr (assq 'sessionId req)))))))
            ;; Idle + text present → send session/prompt
            (setq-local dsh-emacs--ml-busy nil)
            (setq calls nil)
            (dsh-emacs--replace-input "hello there")
            (dsh-emacs-send-or-stop)
            (let* ((call (car calls))
                   (req (cdr (assq 'request (cadr call))))
                   (content (cdr (assq 'content req)))
                   (part (and content (aref content 0))))
              (ert-info ((format "%s" "send-or-stop-idle-sends-prompt"))
                (should (and (string= "session/prompt" (car call))
                             (string= "hello there" (cdr (assq 'text part)))))))
            ;; Idle + empty text → no request is sent at all
            (setq calls nil)
            (dsh-emacs--replace-input "   ")
            (dsh-emacs-send-or-stop)
            (ert-info ((format "%s" "send-or-stop-idle-empty-noop"))
              (should (null calls)))))
      (kill-buffer buf))))

;; Regression: undo immediately after sending restores the cleared draft.
(ert-deftest dsh-emacs-test-input-undo-send-has-undo-information ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "undo-submit")
    (let ((dsh-emacs--current-session "undo-submit")
          (dsh-emacs--input-history nil)
          (dsh-emacs--input-history-pos nil)
          (dsh-emacs--input-history-by-session (make-hash-table :test #'equal)))
      (goto-char dsh-emacs--input-marker)
      (insert "draft to send")
      (undo-boundary)
      (run-hooks 'pre-command-hook)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (&rest _) nil))
                ((symbol-function 'dsh-emacs-server-ensure) #'ignore)
                ((symbol-function 'dsh-emacs--busy-p) (lambda () nil)))
        (dsh-emacs-send-or-stop))
      (undo-boundary)
      (let ((last-command 'dsh-emacs-send-or-stop) (this-command 'undo)
            (pending-undo-list nil)
            (undo-equiv-table (make-hash-table :test 'eq))
            (transcript (buffer-substring-no-properties
                         (point-min) dsh-emacs--input-marker)))
        (run-hooks 'pre-command-hook)
        (ert-info ((format "%s" "undo-send-has-undo-information"))
          (should (condition-case nil (progn (undo) t) (user-error nil))))
        (run-hooks 'post-command-hook)
        (ert-info ((format "%s" "undo-send-restores-draft-without-changing-echo"))
          (should (equal (dsh-emacs--get-input) "draft to send"))
          (should (= (point) (dsh-emacs--input-end)))
          (should (equal transcript (buffer-substring-no-properties
                                     (point-min) dsh-emacs--input-marker))))))))

;; --- Test 52g: undo/redo covers the input area, never the transcript ---
;; A chat buffer is a live view: rendered messages, tool cards and streamed
;; bodies must stay out of the undo history (undo binds `inhibit-read-only'
;; itself, so the transcript's read-only property cannot protect it), while
;; typing after `❯ ' stays undoable.
(ert-deftest dsh-emacs-test-input-undo-transcript-write-not-recorded ()
  :tags '(dsh-unit)
  (let ((buf (generate-new-buffer " *dsh-undo*")))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          ;; A programmatic transcript write leaves no undo entry at all
          (dsh-emacs-render--insert-chat-message
           "agent reply" 'dsh-emacs-assistant-body-face
           (dsh-emacs-render--input-insert-point) nil 'assistant)
          (ert-info ((format "%s" "undo-transcript-write-not-recorded"))
            (should (null buffer-undo-list)))
          ;; Typing in the input is recorded and undoable (the command loop
          ;; closes the group with an undo boundary after every command)
          (goto-char (dsh-emacs--input-end))
          (insert "draft")
          (undo-boundary)
          (ert-info ((format "%s" "undo-input-edit-recorded"))
            (should (consp buffer-undo-list)))
          (let ((last-command nil) (this-command nil) (pending-undo-list nil)
                (undo-equiv-table (make-hash-table :test 'eq)))
            (undo)
            (ert-info ((format "%s" "undo-clears-the-draft-not-the-transcript"))
              (should (and (string= "" (dsh-emacs--get-input))
                           (string-match-p "agent reply" (buffer-string)))))
            (undo-redo 1)
            (ert-info ((format "%s" "undo-redo-restores-the-draft"))
              (should (and (string= "draft" (dsh-emacs--get-input))
                           (string-match-p "agent reply" (buffer-string)))))))
      (kill-buffer buf))))

;; --- Test 52h: a transcript write rebuilds the input's undo history ---
;; Undo entries hold absolute positions that Emacs does not adjust when text
;; lands elsewhere, so a message rendered above the input leaves the records
;; made for the draft pointing at transcript text.  The stale flag is set by
;; `after-change-functions' and acted on by `pre-command-hook' before the
;; command can use such a record.
(ert-deftest dsh-emacs-test-input-undo-stale-flagged-after-transcript-write ()
  :tags '(dsh-unit)
  (let ((buf (generate-new-buffer " *dsh-undo-shift*")))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (goto-char (dsh-emacs--input-end))
          (insert "first draft")
          (dsh-emacs-render--insert-chat-message
           "streamed reply" 'dsh-emacs-assistant-body-face
           (dsh-emacs-render--input-insert-point) nil 'assistant)
          (ert-info ((format "%s" "undo-stale-flagged-after-transcript-write"))
            (should dsh-emacs--undo-stale))
          ;; `pre-command-hook' runs this before the command can use a record
          (run-hooks 'pre-command-hook)
          (ert-info ((format "%s" "undo-history-rebuilt-around-the-input"))
            (should (and (null dsh-emacs--undo-stale)
                         (equal (list nil (cons (marker-position dsh-emacs--input-marker)
                                                (dsh-emacs--input-end)))
                                buffer-undo-list))))
          (let ((last-command nil) (this-command nil) (pending-undo-list nil)
                (undo-equiv-table (make-hash-table :test 'eq)))
            (undo)
            (ert-info ((format "%s" "undo-after-transcript-write-spares-the-transcript"))
              (should (and (string= "" (dsh-emacs--get-input))
                           (string-match-p "streamed reply" (buffer-string)))))
            (run-hooks 'post-command-hook)
            ;; Undo removed the draft: point is its (now empty) end
            (ert-info ((format "%s" "undo-leaves-point-at-the-input-start"))
              (should (= (point) (marker-position dsh-emacs--input-marker))))
            ;; Repairing the draft must also move the cursor back for typing:
            ;; `undo' parks point at the restored region's start on its own.
            (undo-redo 1)
            (run-hooks 'post-command-hook)
            (ert-info ((format "%s" "redo-parks-point-after-the-restored-draft"))
              (should (and (string= "first draft" (dsh-emacs--get-input))
                           (= (point) (dsh-emacs--input-end)))))))
      (kill-buffer buf))))

;; --- Test 52i: typing after a rebuild is undoable step by step ---
(ert-deftest dsh-emacs-test-input-undo-after-rebuild-drops-the-last-typing ()
  :tags '(dsh-unit)
  (let ((buf (generate-new-buffer " *dsh-undo-steps*")))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (goto-char (dsh-emacs--input-end))
          (insert "draft")
          (dsh-emacs-render--insert-chat-message
           "reply" 'dsh-emacs-assistant-body-face
           (dsh-emacs-render--input-insert-point) nil 'assistant)
          (dsh-emacs--reset-undo-history)
          ;; Typing after the rebuild records normal granular entries
          (goto-char (dsh-emacs--input-end))
          (insert " more")
          (undo-boundary)
          (let ((last-command nil) (this-command nil) (pending-undo-list nil)
                (undo-equiv-table (make-hash-table :test 'eq)))
            (undo)
            (ert-info ((format "%s" "undo-after-rebuild-drops-the-last-typing"))
              (should (string= "draft" (dsh-emacs--get-input))))
            (run-hooks 'post-command-hook)
            (undo-redo 1)
            (run-hooks 'post-command-hook)
            (ert-info ((format "%s" "redo-parks-point-after-the-typing-it-restores"))
              (should (and (string= "draft more" (dsh-emacs--get-input))
                           (= (point) (dsh-emacs--input-end)))))))
      (kill-buffer buf))))

;; --- Test 96: submit-prompt dispatches slash commands ---
(ert-deftest dsh-emacs-test-input-submit-plain-sends-session-prompt ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--input-history nil)
        (dsh-emacs--input-history-pos nil)
        (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
        (dsh-emacs--current-session "sess-slash")
        (buf (generate-new-buffer " *dsh-slash-submit*"))
        (calls nil))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (method params cb)
                       (push (list method params) calls)
                       (if (string= method "commands/execute")
                           (let ((line (cdr (assq 'line params))))
                             (if (equal line "/frobnicate")
                                 (funcall cb t nil)
                               (funcall cb t '((commandId . "c9")
                                               (result . ((kind . "success")
                                                          (text . "done")))))))
                         (funcall cb t '((accepted . t))))))
                    ((symbol-function 'dsh-emacs--ml-busy-set)
                     (lambda (&rest _) nil))
                    ((symbol-function 'dsh-emacs-events-connect)
                     (lambda (_c) nil))
                    ((symbol-function 'dsh-emacs-events--watchdog-start)
                     (lambda () nil)))
            ;; Plain message → session/prompt (the original path is unchanged)
            (dsh-emacs--submit-prompt "hi")
            (let* ((call (car calls))
                   (content (cdr (assq 'content
                                       (cdr (assq 'request (cadr call))))))
                   (part (and content (aref content 0))))
              (ert-info ((format "%s" "submit-plain-sends-session-prompt"))
                (should (and (string= "session/prompt" (car call))
                             (string= "hi" (cdr (assq 'text part)))))))
            ;; Known command → commands.execute, and session/prompt is no longer sent
            (setq calls nil)
            (dsh-emacs--submit-prompt "/compact")
            (let* ((call (car calls))
                   (params (cadr call)))
              (ert-info ((format "%s" "submit-slash-routes-to-execute"))
                (should (and (string= "commands/execute" (car call))
                             (string= "/compact" (cdr (assq 'line params)))
                             ;; Attachment-less command still carries the required
                             ;; 0.1.5 field as an empty tagged array.
                             (equal (cdr (assq 'submittedAttachments params)) [])
                             (null (assq 'images params))
                             (= (length calls) 1)))))
            ;; Slash command with attachments: the attachments go into the tagged
            ;; `submittedAttachments', not into session/prompt's content (the caption text
            ;; still stays in the command line).  The staged list holds one entry
            ;; per attachment — a bare media-type alist would read as two
            ;; dotted pairs, not as one attachment.
            (setq calls nil)
            (dsh-emacs--submit-prompt
             "/compact"
             '(((mediaType . "image/png") (data . "eA=="))))
            (let* ((call (car calls))
                   (params (cadr call)))
              (ert-info ((format "%s" "submit-slash-carries-tagged-attachment"))
                (should (string= "commands/execute" (car call)))
                (should (= (length calls) 1))
                (should (equal (append (cdr (assq 'submittedAttachments params)) nil)
                               '(((type . "image") (mediaType . "image/png")
                                  (data . "eA==")))))))
            ;; Not found in the registry → falls back to a plain message (same semantics as
            ;; the browser)
            (setq calls nil)
            (dsh-emacs--submit-prompt "/frobnicate")
            (let* ((prompt-call (car calls))
                   (content (cdr (assq 'content
                                       (cdr (assq 'request (cadr prompt-call))))))
                   (part (and content (aref content 0))))
              (ert-info ((format "%s" "submit-unknown-slash-falls-back-to-plain"))
                (should (and (= (length calls) 2)
                             (string= "session/prompt" (car prompt-call))
                             (string= "commands/execute" (car (cadr calls)))
                             (string= "/frobnicate" (cdr (assq 'text part)))))))))
      (kill-buffer buf))))

;; --- Test 96b: a slash submit clears the input area immediately (without
;; waiting for the RPC round trip) ---
(ert-deftest dsh-emacs-test-input-submit-slash-clears-and-records-immediately ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--input-history nil)
        (dsh-emacs--input-history-pos nil)
        (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
        (dsh-emacs--current-session "sess-clear")
        (buf (generate-new-buffer " *dsh-slash-clear*"))
        )
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (setq dsh-emacs--input-history-pos 0)   ; pretend to be in browse state
          (goto-char (point-max))
          (insert "/compact ")
          ;; the rpc never calls back (the real url-retrieve round trip never returns /
          ;; offline): the input must still be cleared and the history recorded ---
          ;; clearing no longer depends on the callback.
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (_m _p _cb) nil)))
            (dsh-emacs--submit-prompt (dsh-emacs--get-input)))
          (ert-info ((format "%s" "submit-slash-clears-and-records-immediately"))
            (should (and (string-empty-p (dsh-emacs--get-input))
                         (string= "/compact" (car dsh-emacs--input-history))
                         (null dsh-emacs--input-history-pos)))))
      (kill-buffer buf))))

;; --- Test 96c: slash transport failure → restore the original text (and do not
;; overwrite new input) ---
(ert-deftest dsh-emacs-test-input-submit-slash-restores-on-transport-failure ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--input-history nil)
        (dsh-emacs--input-history-pos nil)
        (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
        (dsh-emacs--current-session "sess-fail")
        (buf (generate-new-buffer " *dsh-slash-fail*"))
        (captured nil)
        )
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (goto-char (point-max))
          (insert "/compact")
          ;; Transport failure (ok=nil): the input area is still empty → restore the
          ;; original text for an easy retry
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (_m _p cb) (setq captured cb)
                       (funcall cb nil "boom"))))
            (dsh-emacs--submit-prompt "/compact"))
          (ert-info ((format "%s" "submit-slash-restores-on-transport-failure"))
            (should (string= "/compact" (dsh-emacs--get-input))))
          ;; The callback arrives late, after the user typed new content → do not overwrite
          (goto-char (point-max))
          (insert "/new-typed")
          (funcall captured nil "boom")
          (ert-info ((format "%s" "submit-slash-failure-keeps-new-typing"))
            (should (string-match-p "new-typed" (dsh-emacs--get-input)))))
      (kill-buffer buf))))

;; --- Test 96d: slash submit history is recorded only once (both the miss
;; fallback and the accepted path) ---
(ert-deftest dsh-emacs-test-input-submit-slash-miss-records-history-once ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--input-history nil)
        (dsh-emacs--input-history-pos nil)
        (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
        (dsh-emacs--current-session "sess-hist")
        (buf (generate-new-buffer " *dsh-slash-hist*"))
        )
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          ;; Not found in the registry → falls back to a plain message: history is recorded
          ;; once only, at submit time
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (method _p cb)
                       (if (string= method "commands/execute")
                           (funcall cb t nil)
                         (funcall cb t '((accepted . t)))))))
            (dsh-emacs--submit-prompt "/frobnicate"))
          (ert-info ((format "%s" "submit-slash-miss-records-history-once"))
            (should (= 1 (cl-count "/frobnicate" dsh-emacs--input-history
                                   :test #'string=))))
          (setq dsh-emacs--input-history nil)
          ;; Accepted: history is likewise recorded only once (at submit time)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (method _p cb)
                       (if (string= method "commands/execute")
                           (funcall cb t '((commandId . "c9")
                                           (result . ((kind . "success")))))
                         (funcall cb t '((accepted . t)))))))
            (dsh-emacs--submit-prompt "/compact"))
          (ert-info ((format "%s" "submit-slash-admit-records-history-once"))
            (should (= 1 (cl-count "/compact" dsh-emacs--input-history
                                   :test #'string=)))))
      (kill-buffer buf))))

;; --- Test 98p: the plain send path clears the input area on submit,
;; failure restores the draft, no double send on repeated presses ---
;; Regression: `dsh-emacs--submit-literal' originally cleared the input area
;; only in the RPC success callback --- pressing C-c C-c again during the
;; RPC round trip (busy still nil) would send the same message again
;; verbatim (double send), and the success callback's clear would wipe a
;; draft typed during the round trip. Fix: clear on submit (same feel as
;; the command/deferred paths), on transport failure restore the original
;; text only when the input area is still empty, and success no longer
;; touches the input area.
(ert-deftest dsh-emacs-test-input-plain-submit-clears-input-immediately ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--input-history nil)
        (dsh-emacs--input-history-pos nil)
        (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
        (dsh-emacs--current-session "sess-plain-clear")
        (buf (generate-new-buffer " *dsh-plain-submit-clear*"))
        (cb nil))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "sess-plain-clear")
          (dsh-emacs--ml-busy-clear)
          ;; Scenario 1: clear on submit (without waiting for the RPC to return);
          ;; on failure with the input area still empty → restore the original text
          (goto-char dsh-emacs--input-marker)
          (insert "draft one")
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (_method _params callback) (setq cb callback))))
            (dsh-emacs--submit-literal "draft one"))
          (ert-info ((format "%s" "plain-submit-clears-input-immediately"))
            (should (string-empty-p (dsh-emacs--get-input))))
          (ert-info ((format "%s" "plain-submit-echoes-before-rpc"))
            (should (= 1 (dsh-emacs-test--user-echo-count "draft one"))))
          (funcall cb nil '((error . "boom")))
          (ert-info ((format "%s" "plain-submit-failure-restores-draft"))
            (should (string= "draft one" (dsh-emacs--get-input))))
          (ert-info ((format "%s" "plain-submit-failure-rolls-back-echo"))
            (should (= 0 (dsh-emacs-test--user-echo-count "draft one"))))
          (ert-info ((format "%s" "plain-submit-failure-drops-echo-entry"))
            (should (null dsh-emacs--pending-user-echoes)))
          ;; Scenario 2: failure must not overwrite a draft typed during the round
          ;; trip
          (dsh-emacs--clear-input)
          (setq cb nil)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (_method _params callback) (setq cb callback))))
            (dsh-emacs--submit-literal "draft two"))
          (insert "newer draft")
          (funcall cb nil '((error . "boom")))
          (ert-info ((format "%s" "plain-submit-failure-keeps-newer-draft"))
            (should (string= "newer draft" (dsh-emacs--get-input))))
          (dsh-emacs-input-history-back)
          (should (equal (dsh-emacs--get-input) "draft two"))
          (dsh-emacs-input-history-forward)
          (should (equal (dsh-emacs--get-input) "newer draft"))
          (ert-info ((format "%s" "plain-submit-failure-rolls-back-echo-two"))
            (should (= 0 (dsh-emacs-test--user-echo-count "draft two"))))
          ;; Scenario 3: the success path leaves the echo on screen (the
          ;; canonical `user/message' consumes the pending entry) and never
          ;; touches a draft typed during the round trip
          (dsh-emacs--clear-input)
          (setq cb nil)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (_method _params callback) (setq cb callback))))
            (dsh-emacs--submit-literal "draft three"))
          (insert "typed during flight")
          (funcall cb t '((ok . t)))
          (ert-info ((format "%s" "plain-submit-success-keeps-newer-draft"))
            (should (string= "typed during flight" (dsh-emacs--get-input))))
          (ert-info ((format "%s" "plain-submit-success-keeps-echo"))
            (should (= 1 (dsh-emacs-test--user-echo-count "draft three"))))
          (dsh-emacs--ml-busy-clear))
      (when (buffer-live-p buf) (kill-buffer buf)))))

(ert-deftest dsh-emacs-test-input-stream-confirmation-survives-lost-reply ()
  :tags '(dsh-unit)
  (dolist (order '(before-end after-end))
    (with-temp-buffer
      (dsh-emacs-mode)
      (setq-local dsh-emacs--buffer-session "lost-reply")
      (let (id reply notices)
        (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method args callback)
                     (setq reply callback
                           id (alist-get 'requestId (alist-get 'request args)))))
                  ((symbol-function 'dsh-emacs-events-ensure-follow) #'ignore)
                  ((symbol-function 'dsh-emacs-notify--post)
                   (lambda (_session text) (push text notices))))
          (dsh-emacs--submit-literal "sent" :history-recorded t)
          (dsh-emacs-events--dispatch-event
           (current-buffer) '((type . "turn/start") (seq . 1)))
          (dsh-emacs-events--dispatch-event
           (current-buffer)
           `((type . "user/message") (seq . 2)
             (data . ((source . ((kind . "user") (rpcId . ,(copy-sequence id))))
                      (content . [((type . "text") (text . "sent"))])))))
          (should dsh-emacs--pending-submissions)
          (when (eq order 'before-end) (funcall reply nil nil))
          (dsh-emacs-events--dispatch-event
           (current-buffer) '((type . "turn/end") (seq . 3)))
          (when (eq order 'after-end) (funcall reply nil nil))
          (should (equal "" (dsh-emacs--get-input)))
          (should (= 1 (dsh-emacs-test--user-echo-count "sent")))
          (should (equal notices '("✓ Run finished")))
          (should-not dsh-emacs--ml-busy)
          (should-not dsh-emacs--turn-awaiting)
          (should-not dsh-emacs--pending-submissions))))))

(ert-deftest dsh-emacs-test-input-unconfirmed-reply-can-still-roll-back ()
  :tags '(dsh-unit)
  (dolist (evidence '(early-end foreign anonymous page))
    (with-temp-buffer
      (dsh-emacs-mode)
      (setq-local dsh-emacs--buffer-session "unconfirmed")
      (let (id reply)
        (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method args callback)
                     (setq reply callback
                           id (alist-get 'requestId (alist-get 'request args)))))
                  ((symbol-function 'dsh-emacs-notify--post) #'ignore))
          (dsh-emacs--submit-literal "local" :history-recorded t)
          (dsh-emacs-render-event '((type . "turn/start") (seq . 10)))
          (pcase evidence
            ('early-end (dsh-emacs-render-event '((type . "turn/end") (seq . 11))))
            ('page
             (dsh-emacs-render-history-events
              `(((type . "event")
                 (event . ((type . "user/message") (seq . 1)
                           (data . ((source . ((kind . "user") (rpcId . ,id)))
                                    (content . [((type . "text") (text . "old"))])))))))
              10))
            (_
             (dsh-emacs-render-event
              `((type . "user/message") (seq . 11)
                (data . ((source . ((kind . "user")
                                    (rpcId . ,(and (eq evidence 'foreign) "other"))))
                         (content . [((type . "text") (text . "other"))])))))))
          (funcall reply nil nil)
          (should (equal "local" (dsh-emacs--get-input)))
          (should (zerop (dsh-emacs-test--user-echo-count "local")))
          (should-not dsh-emacs--pending-user-echoes)
          (should-not dsh-emacs--turn-awaiting))))))

(ert-deftest dsh-emacs-test-input-echo-confirms-only-its-request ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "echo-race")
    (let (calls)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (_method args callback)
                   (push (cons (alist-get 'requestId (alist-get 'request args))
                               callback)
                         calls)))
                ((symbol-function 'dsh-emacs-events-ensure-follow) #'ignore))
        (dotimes (_ 2)
          (dsh-emacs--submit-literal "same" :history-recorded t))
        (funcall (cdar calls) t nil)
        (dsh-emacs-events--dispatch-event
         (current-buffer)
         `((type . "user/message") (seq . 1)
           (data . ((source . ((kind . "user")
                               (rpcId . ,(copy-sequence (caar calls)))))
                    (content . [((type . "text") (text . "same"))])))))
        (funcall (cdadr calls) nil "rejected")
        (should (= 1 (dsh-emacs-test--user-echo-count "same")))
        (should-not dsh-emacs--pending-user-echoes)))))

(ert-deftest dsh-emacs-test-input-foreign-echo-cannot-confirm-local-text ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "foreign-echo")
    (let (request)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (_method args _callback)
                   (setq request (alist-get 'requestId (alist-get 'request args))))))
        (dsh-emacs--submit-literal "same" :history-recorded t)
        (dsh-emacs-events--dispatch-event
         (current-buffer)
         '((type . "user/message") (seq . 1)
           (data . ((source . ((kind . "user") (rpcId . "foreign")))
                    (content . [((type . "text") (text . "same"))])))))
        (should (= 2 (dsh-emacs-test--user-echo-count "same")))
        (dsh-emacs-events--dispatch-event
         (current-buffer)
         '((type . "user/message")
           (data . ((source . ((kind . "user")))
                    (content . [((type . "text") (text . "same"))])))))
        (should (= 3 (dsh-emacs-test--user-echo-count "same")))
        (should (= 1 (length dsh-emacs--pending-user-echoes)))
        (dsh-emacs-events--dispatch-event
         (current-buffer)
         `((type . "user/message") (seq . 2)
           (data . ((source . ((kind . "user") (rpcId . ,request)))
                    (content . [((type . "text") (text . "normalized"))])))))
        (should-not dsh-emacs--pending-user-echoes)
        (should (zerop (dsh-emacs-test--user-echo-count "normalized")))))))

(ert-deftest dsh-emacs-test-input-early-turn-end-keeps-later-submit ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "early-end")
    (let (callbacks)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (_method _args callback) (push callback callbacks)))
                ((symbol-function 'dsh-emacs-events-ensure-follow) #'ignore)
                ((symbol-function 'dsh-emacs-notify--post) #'ignore))
        (dsh-emacs--submit-literal "first" :history-recorded t)
        (dsh-emacs-events--dispatch-event
         (current-buffer) '((type . "turn/start") (seq . 1)))
        (dsh-emacs--submit-literal "later" :history-recorded t)
        ;; A turn can fail before publishing either a claim or a message.
        (dsh-emacs-events--dispatch-event
         (current-buffer) '((type . "turn/end") (seq . 2)))
        (funcall (cadr callbacks) t nil)
        (should-not dsh-emacs--ml-busy)
        (should (length= dsh-emacs--pending-user-echoes 1))
        (should (= 1 (dsh-emacs-test--user-echo-count "first")))
        (funcall (car callbacks) t nil)
        (should dsh-emacs--ml-busy)
        (should (= 1 (length dsh-emacs--turn-awaiting)))))))

(ert-deftest dsh-emacs-test-input-turn-end-retires-only-admitted-prompts ()
  :tags '(dsh-unit)
  (dolist (source '(message claim))
    (with-temp-buffer
      (dsh-emacs-mode)
      (setq-local dsh-emacs--buffer-session "turn-race")
      (let ((seq 0) calls notices)
        (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method args callback)
                     (push (cons (alist-get 'requestId (alist-get 'request args))
                                 callback)
                           calls)))
                  ((symbol-function 'dsh-emacs-events-ensure-follow) #'ignore)
                  ((symbol-function 'dsh-emacs-notify--post)
                   (lambda (_session text) (push text notices))))
          (cl-labels
              ((emit (type &optional data)
                 (dsh-emacs-events--dispatch-event
                  (current-buffer)
                  `((type . ,type) (seq . ,(cl-incf seq)) (data . ,data))))
               (turn (id)
                 (let ((message `((id . ,(concat "msg-" id))
                                  (source . ((kind . "user") (rpcId . ,id)))
                                  (content . [((type . "text") (text . "same"))]))))
                   (when (eq source 'claim)
                     (emit "agent/inbox/spliced"
                           `((target . "next-turn") (start . 0)
                             (inserted . [,message]))))
                   (emit "turn/start")
                   (if (eq source 'claim)
                       (emit "agent/inbox/spliced"
                             '((target . "next-turn") (start . 0)
                               (removedCount . 1) (inserted . [])))
                     (emit "user/message" message))
                   (emit "turn/end"))))
            (dotimes (_ 2)
              (dsh-emacs--submit-literal "same" :history-recorded t))
            (turn (caar calls))
            (should (equal dsh-emacs--turn-awaiting (list (caadr calls))))
            (funcall (cdar calls) t nil)
            (should-not dsh-emacs--ml-busy)
            (turn "foreign")
            (should (= (length notices) 1))
            (funcall (cdadr calls) t nil)
            (should dsh-emacs--ml-busy)
            (turn (caadr calls))
            (should-not dsh-emacs--turn-awaiting)
            (should-not dsh-emacs--pending-user-echoes)
            ;; Only the message route also paints the foreign author's row.
            (should (= (if (eq source 'message) 3 2)
                       (dsh-emacs-test--user-echo-count "same")))
            (should-not dsh-emacs--ml-busy)
            (should (equal notices '("✓ Run finished" "✓ Run finished")))))))))

(ert-deftest dsh-emacs-test-input-cancel-reply-cannot-finish-a-turn ()
  :tags '(dsh-unit)
  (dolist (order '(late early rejected))
    (ert-info ((format "Cancel reply: %s" order))
      (with-temp-buffer
        (dsh-emacs-mode)
        (setq-local dsh-emacs--buffer-session "cancel-race")
        (let (cancel notices)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (method _args callback)
                       (pcase method
                         ("session/prompt" (funcall callback t nil))
                         ("session/cancel" (setq cancel callback))
                         (_ (ert-fail method)))))
                    ((symbol-function 'dsh-emacs-events-ensure-follow) #'ignore)
                    ((symbol-function 'dsh-emacs-notify--post)
                     (lambda (_session text) (push text notices))))
            (dsh-emacs--submit-literal "first" :history-recorded t)
            (dsh-emacs-events--dispatch-event
             (current-buffer) '((type . "turn/start") (seq . 1)))
            (dsh-emacs-interrupt-turn)
            (unless (eq order 'late)
              (funcall cancel (eq order 'early) nil))
            (should dsh-emacs--ml-busy)
            (dsh-emacs-events--dispatch-event
             (current-buffer)
             `((type . "turn/end") (seq . 2)
               (data . ((reason . ((kind . ,(if (eq order 'rejected)
                                                "completed" "aborted"))))))))
            (should-not dsh-emacs--ml-busy)
            (should-not dsh-emacs--turn-awaiting)
            (dsh-emacs--submit-literal "second" :history-recorded t)
            (dsh-emacs-events--dispatch-event
             (current-buffer) '((type . "turn/start") (seq . 3)))
            (when (eq order 'late) (funcall cancel t nil))
            (should dsh-emacs--ml-busy)
            (should (length= dsh-emacs--turn-awaiting 1))
            (should (equal notices (when (eq order 'rejected)
                                     '("✓ Run finished"))))
            (dsh-emacs-events--dispatch-event
             (current-buffer) '((type . "turn/end") (seq . 4)
                                (data . ((reason . ((kind . "completed")))))))
            (should-not dsh-emacs--ml-busy)
            (should-not dsh-emacs--turn-awaiting)
            (should (equal notices (if (eq order 'rejected)
                                       '("✓ Run finished" "✓ Run finished")
                                     '("✓ Run finished"))))))))))

(ert-deftest dsh-emacs-test-input-interrupt-key-is-a-command ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "interrupt-key")
    (let (method request)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (m args _callback)
                   (setq method m request args))))
        (call-interactively
         (lookup-key dsh-emacs-mode-map (kbd "C-c C-b")))
        (should (equal method "session/cancel"))
        (should (equal (alist-get 'sessionId (alist-get 'request request))
                       "interrupt-key"))))))

(ert-deftest dsh-emacs-test-input-interrupted-turn-keeps-other-prompt ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "overlap")
    (let (requests notices)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method args callback)
                   (when (equal method "session/prompt")
                     (push (alist-get 'requestId (alist-get 'request args))
                           requests))
                   (funcall callback t nil)))
                ((symbol-function 'dsh-emacs-events-ensure-follow) #'ignore)
                ((symbol-function 'dsh-emacs-notify--post)
                 (lambda (_session text) (push text notices))))
        (dsh-emacs--submit-literal "A" :history-recorded t)
        (dsh-emacs--submit-literal "B" :history-recorded t)
        (dsh-emacs-events--dispatch-event
         (current-buffer) '((type . "turn/start") (seq . 1)))
        (dsh-emacs-events--dispatch-event
         (current-buffer)
         `((type . "user/message") (seq . 2)
           (data . ((source . ((kind . "user") (rpcId . ,(cadr requests))))
                    (content . [((type . "text") (text . "A"))])))))
        (dsh-emacs-interrupt-turn)
        (dsh-emacs-events--dispatch-event
         (current-buffer) '((type . "turn/end") (seq . 3)
                            (data . ((reason . ((kind . "aborted")))))))
        (should (equal dsh-emacs--turn-awaiting (list (car requests))))
        (should-not notices)
        ;; B can fail before the host records its user message.
        (dsh-emacs-events--dispatch-event
         (current-buffer) '((type . "turn/start") (seq . 4)))
        (dsh-emacs-events--dispatch-event
         (current-buffer) '((type . "turn/end") (seq . 5)
                            (data . ((reason . ((kind . "error")
                                                (error . "Limit reached")))))))
        (should-not dsh-emacs--turn-awaiting)
        (should-not dsh-emacs--pending-user-echoes)
        (should (= 1 (dsh-emacs-test--user-echo-count "B")))
        (should (equal notices '("✗ Run failed — Limit reached")))
        (should (string-match-p "Limit reached" (buffer-string)))))))

(ert-deftest dsh-emacs-test-input-plain-submit-out-of-order ()
  :tags '(dsh-unit)
  (dolist (failed '(first second))
    (with-temp-buffer
      (dsh-emacs-mode)
      (setq-local dsh-emacs--buffer-session "overlap")
      (let ((dsh-emacs--input-history nil)
            (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
            callbacks busy)
        (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method _args callback) (push callback callbacks)))
                  ((symbol-function 'dsh-emacs-events-ensure-follow) #'ignore)
                  ((symbol-function 'dsh-emacs--ml-busy-set)
                   (lambda (state) (setq busy state))))
          (dsh-emacs--submit-literal "first")
          (dsh-emacs--submit-literal "second")
          ;; Equal IDs can survive a copy without preserving object identity.
          (setq dsh-emacs--turn-awaiting
                (mapcar #'copy-sequence dsh-emacs--turn-awaiting))
          (when (eq failed 'first) (setq callbacks (nreverse callbacks)))
          (funcall (car callbacks) nil "rejected")
          (should (= 1 (length dsh-emacs--turn-awaiting)))
          (funcall (cadr callbacks) t nil)
          (should busy)
          (should (equal (gethash "overlap" dsh-emacs--input-history-by-session)
                         '("second" "first"))))))))

;; --- Test 98p2: a consumed echo is never rolled back by a later same-text
;; --- failure ---
;; Once the canonical `user/message' takes over an optimistic echo, its
;; rollback record must retire with the pending entry.  A stale record left
;; behind made a later FAILED re-send of the same text delete the accepted
;; block instead of its own echo.
(ert-deftest dsh-emacs-test-input-echo-consume-setup ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--input-history nil)
        (dsh-emacs--input-history-pos nil)
        (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
        (buf (generate-new-buffer " *dsh-echo-consume*"))
        (cbs nil))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "sess-echo-consume")
          (dsh-emacs--ml-busy-clear)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (_m _p callback) (push callback cbs))))
            (dsh-emacs--submit-literal "dup"))
          (ert-info ((format "%s" "echo-consume-setup"))
            (should (= 1 (dsh-emacs-test--user-echo-count "dup")))
            (should (= 1 (length dsh-emacs--pending-user-echoes))))
          ;; The canonical event takes over: pending + rollback record retire,
          ;; the block stays on screen.
          (dsh-emacs-events--dispatch-event
           buf `((type . "user/message") (seq . 1)
                 (data . ((source . ((kind . "user")
                                     (rpcId . ,(car dsh-emacs--turn-awaiting))))
                          (content . [((type . "text") (text . "dup"))])))))
          (ert-info ((format "%s" "echo-consume-drops-rollback-record"))
            (should (null dsh-emacs--pending-user-echoes))
            (should (= 1 (dsh-emacs-test--user-echo-count "dup"))))
          ;; Re-send the same text under its OWN callback capture — the first
          ;; submit's callback belongs to the consumed entry — and fail it: it
          ;; deletes its own echo and leaves the accepted block untouched.
          (setq cbs nil)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (_m _p callback) (push callback cbs))))
            (dsh-emacs--submit-literal "dup"))
          (ert-info ((format "%s" "echo-consume-second-echo"))
            (should (= 2 (dsh-emacs-test--user-echo-count "dup"))))
          (funcall (car cbs) nil '((error . "boom")))
          (ert-info ((format "%s" "echo-consume-failure-deletes-own-echo-only"))
            (should (= 1 (dsh-emacs-test--user-echo-count "dup")))
            (should (null dsh-emacs--pending-user-echoes)))
          (dsh-emacs--ml-busy-clear))
      (when (buffer-live-p buf) (kill-buffer buf)))))

;; --- Test 98p2b: a failed duplicate submit rolls back its OWN echo ---
;; A failed send can only roll back its own entry.  Looking up the first
;; matching text would delete the older block when the newer send fails.
(ert-deftest dsh-emacs-test-input-echo-identity-setup ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--input-history nil)
        (dsh-emacs--input-history-pos nil)
        (dsh-emacs--input-history-by-session (make-hash-table :test #'equal))
        (buf (generate-new-buffer " *dsh-echo-identity*"))
        (cbs nil)
        (ids nil))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "sess-echo-identity")
          (dsh-emacs--ml-busy-clear)
          (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                     (lambda (_method args callback)
                       (push (alist-get 'requestId (alist-get 'request args)) ids)
                       (push callback cbs))))
            (dsh-emacs--submit-literal "dup")
            (dsh-emacs--submit-literal "dup"))
          (ert-info ((format "%s" "echo-identity-setup"))
            (should (= 2 (length dsh-emacs--pending-user-echoes)))
            (should (= 2 (dsh-emacs-test--user-echo-count "dup"))))
          ;; `cbs' is newest-first, so the second submit's callback fails first.
          (funcall (car cbs) nil '((error . "boom")))
          (ert-info ((format "%s" "echo-identity-failure-rolls-back-own-entry"))
            (should (equal (mapcar #'car dsh-emacs--pending-user-echoes)
                           (list (cadr ids))))
            (should (= 1 (dsh-emacs-test--user-echo-count "dup"))))
          (dsh-emacs--ml-busy-clear))
      (when (buffer-live-p buf) (kill-buffer buf)))))

(ert-deftest dsh-emacs-test-input-kill-line-at-input-end-deletes-nothing ()
  :tags '(dsh-unit)
  (dsh-emacs--composer-delete-guard-install)
  (let ((canon "@[My Talk](dsh-session:ab12_CD)"))
    (with-temp-buffer
      (setq-local dsh-emacs--input-marker (point-min-marker))
      (setq-local dsh-emacs--modeline-overlay nil)
      ;; Cursor at the input end: nothing to delete, so input and chip stay and
      ;; the separator newline survives
      (insert "@My Talk")
      (dsh-emacs-reference--mention-chip (point-min) (point) canon 'session nil)
      (insert "\n")                   ; structural separator newline (mode-line)
      (goto-char (1- (point-max)))
      (kill-line)
      (ert-info ((format "%s" "kill-line-at-input-end-deletes-nothing"))
        (should (and (string= (buffer-substring-no-properties (point-min) (point-max))
                              "@My Talk\n")
                     (get-text-property (point-min) 'dsh-emacs-reference-chip))))
      ;; Cursor mid-input: C-k deletes only after point ("ay @My Talk"), keeping
      ;; the "s" before the cursor
      (erase-buffer)
      (insert "say ")
      (let ((chip-start (point)))
        (insert "@My Talk")
        (dsh-emacs-reference--mention-chip chip-start (point) canon 'session nil))
      (insert "\n")
      (goto-char (1+ (point-min)))    ; cursor inside "say " (after 's')
      (kill-line)
      (ert-info ((format "%s" "kill-line-at-input-middle-keeps-point-prefix"))
        (should (and (string= (buffer-substring-no-properties (point-min) (point-max))
                              "s\n")
                     (eq (char-before (point-max)) ?\n)))))))

;; --- M-d (kill-word) / C-d at the input end must not eat the structural
;; separator newline ---
;; Root cause: the structural newline at the input's end is deletable text; a
;; forward `kill-word' / `C-d' at the end removed it, input-end fell back to
;; point-max, the phantom line became the "editable end", the below-clamp
;; stopped working and the cursor was stranded below the input line.
;; `dsh-emacs--composer-delete-guard-install' clips forward deletes at the
;; input boundary (kill-region clip / delete-forward-char cap), so no delete
;; command crosses the newline.
;; Invariant: a forward word/char delete at the input end never removes the
;; separator newline and the cursor locks back onto the input line.
(ert-deftest dsh-emacs-test-input-backward-word-kill-boundary ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (goto-char dsh-emacs--input-marker)
    (insert "hello world")
    (let ((assert-end (lambda (label)
                        (let ((sep (eq (char-before (point-max)) ?\n)))
                          (dsh-emacs--lock-cursor-to-input)
                          (ert-info ((format "%s" label))
                            (should (and sep
                                         (= (point) (dsh-emacs--input-end)))))))))
      (goto-char (dsh-emacs--input-end))
      (condition-case nil (kill-word 1) (error nil))
      (funcall assert-end "word-kill-at-input-end-keeps-separator")
      (goto-char (dsh-emacs--input-end))
      (condition-case nil (delete-forward-char 1) (error nil))
      (funcall assert-end "delete-forward-at-input-end-keeps-separator")
      ;; normal editing still works: forward kill-word from the start of the last
      ;; word must delete only that word and leave the separator newline intact.
      (goto-char (- (dsh-emacs--input-end) (length "world")))
      (kill-word 1)
      (ert-info ((format "%s" "word-kill-mid-last-word-keeps-separator"))
        (should (and (string= (buffer-substring-no-properties
                               (marker-position dsh-emacs--input-marker) (point-max))
                              "hello \n")
                     (eq (char-before (point-max)) ?\n)))))))

(ert-deftest dsh-emacs-test-input-c-d-at-input-end-keeps-separator ()
  :tags '(dsh-unit)
  (dsh-emacs--composer-delete-guard-install)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (goto-char dsh-emacs--input-marker)
    (insert "draft")
    (let ((before (buffer-string)))
      (goto-char (dsh-emacs--input-end))
      (call-interactively (key-binding (kbd "C-d")))
      (ert-info ((format "%s" "c-d-at-input-end-keeps-separator"))
        (should (equal (dsh-emacs--get-input) "draft"))
        (should (eq (char-before (point-max)) ?\n))
        (should (equal (buffer-string) before)))
      (dsh-emacs--lock-cursor-to-input)
      (should (= (point) (dsh-emacs--input-end)))
      (goto-char (+ dsh-emacs--input-marker 2))
      (call-interactively (key-binding (kbd "C-d")))
      (ert-info ((format "%s" "c-d-inside-input-deletes-forward"))
        (should (equal (dsh-emacs--get-input) "drft"))
        (should (eq (char-before (point-max)) ?\n))))))

(ert-deftest dsh-emacs-test-input-c-d-heals-separator-deleted-before-reload ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--deferred-mode-line-redisplay t))
    (with-temp-buffer
      (dsh-emacs-mode)
      (dsh-emacs-modeline-setup)
      (goto-char dsh-emacs--input-marker)
      (insert "draft")
      (goto-char (dsh-emacs--input-end))
      ;; Damage left in a live buffer by the old global delete-char advice.
      (delete-char 1)
      (insert "next")
      (goto-char (point-max))
      (should (eq (char-before (point-max)) ?t))
      (should (equal (dsh-emacs--get-input) "draftnext"))
      (let ((this-command (key-binding (kbd "C-d"))))
        (call-interactively this-command))
      (run-hooks 'post-command-hook)
      (ert-info ((format "%s" "c-d-repaired-after-damage"))
        (should (equal (dsh-emacs--get-input) "draftnext"))
        (should (eq (char-before (point-max)) ?\n))
        (should (= (point) (dsh-emacs--input-end)))
        (should (eq this-command 'dsh-emacs--repair-composer-separator)))
      (dsh-emacs--lock-cursor-to-input)
      (should (eq (char-before (point-max)) ?\n))
      (should (equal (buffer-substring-no-properties
                      (dsh-emacs--input-end) (point-max))
                     "\n")))))

(ert-deftest dsh-emacs-test-input-repair-missing-separator ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (goto-char dsh-emacs--input-marker)
    (insert "draft")
    ;; A pre-remap C-d removed the separator and stranded point at point-max.
    (let ((inhibit-read-only t))
      (goto-char (dsh-emacs--input-end))
      (delete-region (point) (1+ (point))))
    (goto-char (point-max))
    (should-not (eq (char-before (point-max)) ?\n))
    (should (dsh-emacs--repair-composer-separator))
    (ert-info ((format "%s" "repair-restores-separator-under-point"))
      (should (equal (dsh-emacs--get-input) "draft"))
      (should (eq (char-before (point-max)) ?\n))
      (should (= (point) (dsh-emacs--input-end)))
      (should (= (overlay-start dsh-emacs--modeline-overlay) (point-max))))
    (should-not (dsh-emacs--repair-composer-separator))
    (should (eq (char-before (point-max)) ?\n))))

;; Backward word kills must stop at the editable start, including drafts
;; consisting only of punctuation and counts that would reach the transcript.
(ert-deftest dsh-emacs-test-input-backward-word-kill-input-boundary-case-case ()
  :tags '(dsh-unit)
  (dolist (example '(("~/" 1 "" "~/")
                     ("../" 1 "" "../")
                     ("   " 1 "" "   ")
                     ("~/docs" 1 "~/" "docs")
                     ("~/docs" 2 "" "~/docs")
                     ("~/" 5 "" "~/")
                     ("alpha beta" 1 "alpha " "beta")
                     ("" 1 "" "previous kill")))
    (pcase-let ((`(,draft ,count ,expected ,killed) example))
      (with-temp-buffer
        (dsh-emacs-mode)
        (dsh-emacs-modeline-setup)
        (goto-char dsh-emacs--input-marker)
        (insert draft)
        (let ((header (buffer-substring (point-min) dsh-emacs--input-marker))
              (kill-ring '("previous kill"))
              (last-command nil)
              failure)
          (condition-case err
              (backward-kill-word count)
            (error (setq failure err)))
          (ert-info ((format "%s" (format "backward-word-kill-input-boundary-%S-%s" draft count)))
            (should (null failure))
            (should (equal (dsh-emacs--get-input) expected))
            (should (equal (car kill-ring) killed))
            (should (equal-including-properties
                     header (buffer-substring (point-min) dsh-emacs--input-marker)))
            (should (eq (char-before (point-max)) ?\n))
            (should (= (point) (dsh-emacs--input-end)))))))))

;; Crossing both boundaries must preserve the transcript and separator for
;; either region direction; the kill ring receives only the editable draft.
(ert-deftest dsh-emacs-test-input-composer-kill-clips-both-boundaries-case ()
  :tags '(dsh-unit)
  (dolist (backward '(nil t))
    (with-temp-buffer
      (dsh-emacs-mode)
      (dsh-emacs-modeline-setup)
      (goto-char dsh-emacs--input-marker)
      (insert "draft")
      (let ((header (buffer-substring (point-min) dsh-emacs--input-marker))
            (start (- dsh-emacs--input-marker 2))
            (end (point-max))
            (kill-ring nil)
            (last-command nil))
        (goto-char (if backward start end))
        (kill-region (if backward end start) (if backward start end))
        (ert-info ((format "%s" (format "composer-kill-clips-both-boundaries-%s" backward)))
          (should (equal (dsh-emacs--get-input) ""))
          (should (equal (car kill-ring) "draft"))
          (should (equal-including-properties
                   header (buffer-substring (point-min) dsh-emacs--input-marker)))
          (should (eq (char-before (point-max)) ?\n))
          (should (= (point) dsh-emacs--input-marker)))))))

(ert-deftest dsh-emacs-test-input-backward-word-kill-non-chat-unchanged ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (insert "hello world")
    (let ((kill-ring nil)
          (last-command nil))
      (backward-kill-word 1)
      (ert-info ((format "%s" "backward-word-kill-non-chat-unchanged"))
        (should (equal (buffer-string) "hello "))
        (should (equal (car kill-ring) "world"))))))

(ert-deftest dsh-emacs-test-input-delete-guard-repairs-missing-advice ()
  :tags '(dsh-unit)
  (dsh-emacs--composer-delete-guard-install)
  (unwind-protect
      (progn
        (advice-remove 'kill-region #'dsh-emacs--composer-kill-region)
        (dsh-emacs--composer-delete-guard-install)
        (should (advice-member-p #'dsh-emacs--composer-kill-region 'kill-region)))
    (unless (advice-member-p #'dsh-emacs--composer-kill-region 'kill-region)
      (advice-add 'kill-region :around #'dsh-emacs--composer-kill-region))))

(provide 'dsh-test-input)
;;; dsh-test-input.el ends here
