;;; dsh-test-session.el --- Session tests -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "28.1"))

(require 'dsh-test-support)

(ert-deftest dsh-emacs-test-session-reading-dots-refresh-both-rows ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (let ((dsh-emacs--sessions
           (dsh-emacs-test--session-items '(((sessionId . "chat") (cwd . "/tmp")))))
          (dsh-emacs--workspaces nil)
          (dsh-emacs--archived-sessions nil)
          (dsh-emacs-session-recents-limit 1)
          (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
          (dsh-emacs-events--readings (make-hash-table :test #'equal)))
      (dolist (case '((0 :json-false dsh-emacs-status-unread-face)
                      (0 t dsh-emacs-error-face)
                      (1 t dsh-emacs-status-idle-face)))
        (pcase-let ((`(,read ,failed ,face) case))
          (puthash "chat" (dsh-protocol-reading--from-alist
                           `((sessionId . "chat") (completedTurn . 1)
                             (readTurn . ,read) (failed . ,failed)))
                   dsh-emacs-events--readings)
          (dsh-emacs-session--render)
          (goto-char (point-min))
          (dotimes (_ 2)
            (search-forward "●")
            (should (eq (get-text-property (1- (point)) 'face) face))))))))

(ert-deftest dsh-emacs-test-session-root-dot-follows-running-children ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (pcase-let* ((dsh-emacs--sessions
                  (dsh-emacs-test--session-items
                   '(((sessionId . "root") (running . t))
                     ((sessionId . "a") (origin . "subagent") (running . t))
                     ((sessionId . "b") (origin . "subagent") (running . t)))))
                 (`(,root ,a ,b) dsh-emacs--sessions)
                 (dsh-emacs--workspaces nil)
                 (dsh-emacs--archived-sessions nil)
                 (dsh-emacs--pinned-sessions nil)
                 (dsh-emacs-session-recents-limit 1)
                 (dsh-emacs-workspaces-collapsed-by-default nil)
                 (dsh-emacs--subagent-host-live t)
                 (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
                 (dsh-emacs-events--readings (make-hash-table :test #'equal))
                 (cell (dsh-protocol-subagent-cell--from-alist
                        '((key . subagentCatalog) (seq . 1)
                          (value . [((id . "a")) ((id . "b"))])))))
      (puthash "root" (list :cells (list (cons 'catalog cell)))
               dsh-emacs--subagent-catalogs)
      (cl-flet ((check (face)
                  (dsh-emacs-session--render)
                  (dolist (id '((:recents "root") "root"))
                    (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-row-id id))
                    (search-forward "●" (line-end-position))
                    (should (eq (get-text-property (1- (point)) 'face) face)))))
        (setq dsh-emacs-session--expanded-subagents '("root"))
        (check 'dsh-emacs-status-running-face)
        (setf (dsh-protocol-session-running root) nil)
        (check 'dsh-emacs-status-running-face)
        (should-not (dsh-protocol-session-running root))
        (setq dsh-emacs-session--expanded-subagents nil)
        (puthash "root"
                 (dsh-protocol-reading--from-alist
                  '((sessionId . "root") (completedTurn . 3) (readTurn . 2)))
                 dsh-emacs-events--readings)
        (setf (dsh-protocol-session-running a) nil)
        (check 'dsh-emacs-status-running-face)
        (setq dsh-emacs--subagent-host-live nil)
        (check 'dsh-emacs-status-unread-face)
        (setq dsh-emacs--subagent-host-live t)
        (check 'dsh-emacs-status-running-face)
        (setf (dsh-protocol-session-running b) nil)
        (check 'dsh-emacs-status-unread-face)
        (setf (dsh-protocol-session-running root) t)
        (check 'dsh-emacs-status-running-face)))))

(ert-deftest dsh-emacs-test-session-manual-reading-round-trip ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-events--readings nil) sent)
    (with-temp-buffer
      (insert (propertize "session" 'dsh-emacs-session-id "s"))
      (goto-char (point-min))
      (should-error (dsh-emacs-session-toggle-unread) :type 'user-error)
      (setq dsh-emacs-events--readings (make-hash-table :test #'equal))
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method args callback)
                   (should (equal "sessionStatus/mark" method))
                   (push args sent)
                   (funcall callback t nil))))
        (call-interactively (lookup-key dsh-emacs-session-mode-map "m"))
        (should (equal (car sent) '((sessionId . "s") (action (type . "unread")))))
        (should (eq (dsh-emacs-session--compute-status "s" nil) 'idle))
        (puthash "s" (dsh-protocol-reading--from-alist
                      '((sessionId . "s") (completedTurn . 9)
                        (readTurn . 9) (manualUnread . t)))
                 dsh-emacs-events--readings)
        (should (eq (dsh-emacs-session--compute-status "s" nil) 'unread))
        (dsh-emacs-session-toggle-unread)
        (should (equal (car sent)
                       '((sessionId . "s") (action (type . "read") (throughTurn . 9)))))))))

(ert-deftest dsh-emacs-test-session-ack-only-displayed-completion ()
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (dsh-emacs-mode)
      (switch-to-buffer (current-buffer))
      (setq dsh-emacs--buffer-session "s")
      (let ((dsh-emacs-events--readings (make-hash-table :test #'equal))
            (dsh-emacs--reading-timer nil)
            focused visible sent)
        (puthash "s" (dsh-protocol-reading--from-alist
                      '((sessionId . "s") (completedTurn . 7) (readTurn . 4)
                        (manualUnread . t)))
                 dsh-emacs-events--readings)
        (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) focused))
                  ((symbol-function 'pos-visible-in-window-p) (lambda (&rest _) visible))
                  ((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (method args _callback) (push (cons method args) sent)))
                  ((symbol-function 'dsh-emacs--schedule-reading) #'ignore))
          (dsh-emacs-render-info "This turn failed" "Timed out")
          (setq dsh-emacs--completed-turn 6 focused t visible t)
          (dsh-emacs--acknowledge-visible)
          (dsh-emacs-render-event
           '((type . "turn/end") (seq . 32) (data (turn . 7) (reason (kind . "done")))))
          (setq visible nil)
          (dsh-emacs--acknowledge-visible)
          (setq visible t focused nil)
          (dsh-emacs--acknowledge-visible)
          (should-not sent)
          (setq focused t)
          (dsh-emacs--acknowledge-visible)
          (dsh-emacs--acknowledge-visible)
          (should (equal sent
                         '(("sessionStatus/mark" (sessionId . "s")
                            (action (type . "acknowledge") (throughTurn . 7)))))))))))

(ert-deftest dsh-emacs-test-session-origin-visibility-and-command-guards ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--sessions
          (mapcar #'dsh-protocol-session--from-alist
                  '(((sessionId . "fork"))
                    ((sessionId . "replacement") (origin . "rewind")
                     (parentSessionId . "source"))
                    ((sessionId . "aside") (origin . "side")
                     (parentSessionId . "source"))
                    ((sessionId . "child") (origin . "subagent")
                     (parentSessionId . "root")))))
         (dsh-emacs--archived-sessions nil)
         (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal)))
    (should (equal (mapcar #'dsh-protocol-session-session-id
                           (cl-remove-if-not #'dsh-emacs-session--visible-p
                                             dsh-emacs--sessions))
                   '("fork" "replacement")))
    (should-not (dsh-emacs-session--ancestors "replacement"))
    (should (equal (dsh-emacs-session--ancestors "aside") '("source")))
    (dolist (id '("fork" "replacement" "aside"))
      (should-not (dsh-emacs-subagent-require 'mutate id)))
    (should-error (dsh-emacs-subagent-require 'mutate "child") :type 'user-error)))

(defun dsh-test--goto-marker (marker)
  "Move the buffer point and the selected window's point onto MARKER's line.
A real GUI moves both together; tests that only `goto-char' would leave the
window's own point behind, which the session list now preserves per window."
  (goto-char (point-min))
  (search-forward marker)
  (beginning-of-line)
  (when (eq (window-buffer (selected-window)) (current-buffer))
    (set-window-point (selected-window) (point))))

(load (expand-file-name "scripts/render-report.el" dsh-emacs-test-root) nil t)

(ert-deftest dsh-emacs-test-session-repaint-keeps-undo-disabled ()
  :tags '(dsh-unit)
  (cl-letf (((symbol-function 'dsh-emacs-events-host-connect) #'ignore)
            ((symbol-function 'dsh-emacs-events--host-maybe-disconnect) #'ignore))
    (with-temp-buffer
      ;; Temporary buffers start with undo disabled, unlike *dsh-sessions*.
      (buffer-enable-undo)
      (let ((dsh-emacs--sessions nil)
            (dsh-emacs--workspaces nil))
        (dsh-emacs-session-mode)
        (setq dsh-emacs--sessions
              (dsh-emacs-test--session-items '(((sessionId . "new")))))
        (dsh-emacs-session--render)
        (should (dsh-emacs-session--row-pos 'dsh-emacs-session-id "new"))
        (should (eq buffer-undo-list t))))))

(ert-deftest dsh-emacs-test-session-repaint-after-last-removal ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let ((dsh-emacs--sessions-buffer (buffer-name))
          (dsh-emacs--connection-session-status 'loading)
          (dsh-emacs--sessions nil)
          (dsh-emacs--workspaces nil)
          (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
          (dsh-emacs-events--host-process nil))
      (dsh-emacs-events--host-repaint)
      (should (zerop (buffer-size)))
      (dolist (status '(ready failed loading))
        (setq dsh-emacs--connection-session-status status
              dsh-emacs--sessions
              (dsh-emacs-test--session-items '(((sessionId . "last")))))
        (dsh-emacs-events--host-repaint)
        (should (dsh-emacs-session--row-pos 'dsh-emacs-row-id "last"))
        (dsh-emacs-events--host-session-removed "last")
        (should-not (dsh-emacs-session--row-pos 'dsh-emacs-row-id "last"))
        (should (string-match-p "No sessions" (buffer-string)))))))

(ert-deftest dsh-emacs-test-session-live-summary-repaints-once ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (let ((dsh-emacs--sessions-buffer (buffer-name))
          (dsh-emacs--sessions nil)
          (dsh-emacs--subagent-summary-request nil)
          (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs--connection-session-status 'ready)
          (renders 0))
      (setq major-mode 'dsh-emacs-session-mode)
      (cl-letf (((symbol-function 'dsh-emacs-session--render)
                 (lambda () (cl-incf renders))))
        (dsh-emacs-events--host-session-added '((sessionId . "live")))
        (should (= renders 1))
        (dsh-emacs-events--host-session-status "live" t)
        (should (= renders 2))
        (dsh-emacs-events--host-session-removed "live")
        (should (= renders 3))))))

(ert-deftest dsh-emacs-test-session-directory-supersedes-parent-refresh ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--sessions nil)
        (dsh-emacs--sessions-buffer (generate-new-buffer-name " *absent*"))
        (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
        (dsh-emacs--connection-session-status 'ready)
        (dsh-emacs--host-refresh-depth 0)
        (dsh-emacs--host-refresh-frames nil)
        (dsh-emacs--session-list-fetch-generation 0)
        (dsh-emacs--subagent-host-live t)
        (dsh-emacs--subagent-summary-request nil)
        replies)
    (cl-letf (((symbol-function 'dsh-emacs-events--host-needed-p) #'ignore)
              ((symbol-function 'dsh-emacs--rpc-async)
               (lambda (method _args reply)
                 (should (equal method "session/list"))
                 (push reply replies))))
      (dsh-emacs-subagent--refresh-summaries)
      (dsh-emacs-list-sessions--fetch)
      (should (length= replies 2))
      (funcall (car replies) t
               '((items . [((sessionId . "parent") (running . t)
                            (agentAvailable . :json-false))])))
      (funcall (cadr replies) t
               '((items . [((sessionId . "parent") (running . :json-false)
                            (agentAvailable . t))
                           ((sessionId . "removed"))])))
      (should-not (dsh-emacs--chat-session-item "removed"))
      (let ((parent (dsh-emacs--chat-session-item "parent")))
        (should (dsh-protocol-session-running parent))
        (should (eq :unavailable (dsh-protocol-session-agent-available parent)))))))

(ert-deftest dsh-emacs-test-session-directory-updates-open-child ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "child"
                dsh-emacs--buffer-subagent
                (dsh-protocol-subagent-address-create "parent" "child" "continuable"))
    (let ((dsh-emacs--sessions nil)
          (dsh-emacs--sessions-buffer (generate-new-buffer-name " *absent*"))
          (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs--connection-session-status 'ready)
          (dsh-emacs--host-refresh-depth 0)
          (dsh-emacs--host-refresh-frames nil)
          (dsh-emacs--session-list-fetch-generation 0)
          (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
          (dsh-emacs--subagent-host-live t)
          (dsh-emacs--subagent-summary-request nil)
          replies)
      (puthash "child" (current-buffer) dsh-emacs--chat-buffers)
      (dsh-emacs--subagent-input-update)
      (should buffer-read-only)
      (cl-letf (((symbol-function 'dsh-emacs-events--host-needed-p) #'ignore)
                ((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (_method _args reply) (push reply replies))))
        (dsh-emacs-list-sessions--fetch)
        (funcall (pop replies) t
                 '((items . [((sessionId . "parent") (agentAvailable . t))])))
        (should-not buffer-read-only)
        ;; A directory in flight can supply the same availability read.
        (dsh-emacs-list-sessions--fetch)
        (dsh-emacs-subagent--refresh-summaries)
        (should (length= replies 1))
        (funcall (pop replies) t '((items . [])))
        (should buffer-read-only)))))

(ert-deftest dsh-emacs-test-session-abandoned-directory-releases-refresh ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--sessions nil)
        (dsh-emacs--sessions-buffer nil)
        (dsh-emacs--connection-session-status 'unknown)
        (dsh-emacs--subagent-host-live nil)
        (dsh-emacs--host-refresh-depth 0)
        (dsh-emacs--host-refresh-frames nil)
        (dsh-emacs--session-list-fetch-generation 0)
        (owner (generate-new-buffer " *cache-owner*"))
        (create (symbol-function 'get-buffer-create))
        reply)
    (unwind-protect
        (cl-letf (((symbol-function 'get-buffer-create)
                   (lambda (name &rest args)
                     (if (equal name " *dsh-session-cache*") owner
                       (apply create name args))))
                  ((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method _args cb) (setq reply cb))))
          (dsh-emacs-list-sessions--fetch)
          (should (= 1 dsh-emacs--host-refresh-depth))
          (kill-buffer owner)
          (should (zerop dsh-emacs--host-refresh-depth))
          (should (eq dsh-emacs--connection-session-status 'failed))
          (funcall reply t '((items . [((sessionId . "stale"))])))
          (should-not dsh-emacs--sessions))
      (when (buffer-live-p owner) (kill-buffer owner)))))

(ert-deftest dsh-emacs-test-session-list-fetch-startup-unwinds-once ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--connection-session-status 'unknown)
        (dsh-emacs--sessions nil)
        (dsh-emacs--sessions-buffer nil)
        (dsh-emacs--host-refresh-depth 0)
        (dsh-emacs--host-refresh-frames nil)
        (dsh-emacs--session-list-fetch-generation 0)
        (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
        first)
    (cl-letf (((symbol-function 'dsh-emacs-events--host-needed-p) #'ignore)
              ((symbol-function 'dsh-emacs--rpc-async)
               (lambda (_method _params callback)
                 (if first (error "startup failure") (setq first callback)))))
      (dsh-emacs-list-sessions--fetch)
      (should-error (dsh-emacs-list-sessions--fetch))
      (should (= 1 dsh-emacs--host-refresh-depth))
      (should (eq 'failed dsh-emacs--connection-session-status))
      (funcall first t '((items . [])))
      (should (= 0 dsh-emacs--host-refresh-depth))
      (setq first nil)
      (dsh-emacs-list-sessions--fetch)
      (dsh-emacs-events--host-frame-record '(:apply-title "s" "live"))
      (funcall first t '((items . [((sessionId . "s"))])))
      (should (equal "live" (dsh-emacs--chat-title "s")))
      (should-not dsh-emacs--host-refresh-frames)
      (should (zerop dsh-emacs--host-refresh-depth)))))

;; --- Test 10: session list functions exist ---
(ert-deftest dsh-emacs-test-session-session-render-function-exists ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "session--render function exists"))
    (should (fboundp 'dsh-emacs-session--render))))

(ert-deftest dsh-emacs-test-session-session-shorten-cwd-function-exists ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "session--shorten-cwd function exists"))
    (should (fboundp 'dsh-emacs-session--shorten-cwd))))

(ert-deftest dsh-emacs-test-session-open-session-at-point-function-exists ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "open-session-at-point function exists"))
    (should (fboundp 'dsh-emacs-open-session-at-point))))

(ert-deftest dsh-emacs-test-session-open-live-buffer-preserves-state ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--chat-buffers (make-hash-table :test #'equal))
        (dsh-emacs--current-session nil)
        (dsh-emacs--current-buffer nil)
        (dsh-emacs--sessions nil)
        (ready-count 0)
        (connect-count 0)
        chat)
    (save-window-excursion
      (unwind-protect
          (cl-letf (((symbol-function 'dsh-emacs-server-ensure)
                     (lambda () (cl-incf ready-count)))
                    ((symbol-function 'dsh-emacs--link-session-preset) #'ignore)
                    ((symbol-function 'dsh-emacs-command-catalog-prefetch) #'ignore)
                    ((symbol-function 'dsh-emacs-skill-prefetch) #'ignore)
                    ((symbol-function 'dsh-emacs-reference-prefetch) #'ignore)
                    ((symbol-function 'dsh-emacs-events-connect)
                     (lambda (_buf) (cl-incf connect-count))))
            (let ((dsh-emacs--sessions
                   (dsh-emacs-test--session-items
                    '(((sessionId . "other")) ((sessionId . "sess-reuse"))))))
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (_prompt entries &rest _) (caadr entries))))
                (call-interactively #'dsh-emacs-open-session))
              (should (equal "sess-reuse" dsh-emacs--current-session)))
            (setq chat dsh-emacs--current-buffer)
            (with-current-buffer chat
              (let ((inhibit-read-only t))
                (goto-char (point-min))
                (insert "Existing transcript\n"))
              (goto-char dsh-emacs--input-marker)
              (insert "Unsent draft")
              (backward-char 3)
              (setq dsh-emacs--anchor-seq 42)
              (let ((text (buffer-string))
                    (pos (point))
                    (tick (buffer-chars-modified-tick))
                    (input-marker dsh-emacs--input-marker)
                    (tool-states dsh-emacs--tool-states))
                (setq dsh-emacs--current-session "another-session"
                      dsh-emacs--current-buffer nil)
                (with-temp-buffer
                  (insert (propertize "Session row"
                                      'dsh-emacs-session-id "sess-reuse"))
                  (goto-char (point-min))
                  (switch-to-buffer (current-buffer))
                  (dsh-emacs-open-session-at-point))
                (should (eq (window-buffer (selected-window)) chat))
                (should (eq dsh-emacs--current-buffer chat))
                (should (equal dsh-emacs--current-session "sess-reuse"))
                (should (equal-including-properties (buffer-string) text))
                (should (= (point) pos))
                (should (= (buffer-chars-modified-tick) tick))
                (should (eq dsh-emacs--input-marker input-marker))
                (should (eq dsh-emacs--tool-states tool-states))
                (should (= dsh-emacs--anchor-seq 42))
                (should (= ready-count 1))
                (should (= connect-count 1)))))
        (when (buffer-live-p chat) (kill-buffer chat))))))

(ert-deftest dsh-emacs-test-session-session-cwd-is-absolute ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-default-cwd "~/"))
    (ert-info ((format "%s" "session-cwd-is-absolute"))
      (should (file-name-absolute-p (dsh-emacs--absolute-cwd nil))))))

(ert-deftest dsh-emacs-test-session-session-time-formats-milliseconds ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "session-time-formats-milliseconds"))
    (should (stringp (dsh-emacs-session--compact-time (* (float-time) 1000))))))

;; --- Test: session list time column alignment — padded by display width (CJK
;; takes 2 columns) ---
(ert-deftest dsh-emacs-test-session-session-pad-right-aligns-wide-characters ()
  :tags '(dsh-unit)
  (let* ((ascii (dsh-emacs-session--pad-right "hello" 45))
         (cjk (dsh-emacs-session--pad-right "自动摘要名称" 45))
         (trunc (dsh-emacs-session--pad-right
                 (make-string 60 ?x) 45)))
    (ert-info ((format "%s" "session-pad-right-aligns-wide-characters"))
      (should (and (= 45 (string-width ascii))
                   (= 45 (string-width cjk))
                   (= 45 (string-width trunc))
                   (not (equal ascii cjk)))))))

(ert-deftest dsh-emacs-test-session-pin-rejection-preserves-order ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (let ((dsh-emacs--pinned-sessions nil)
          feedback)
      (dsh-emacs-events--host-set-pinned '("a" "b"))
      (insert (propertize "chat" 'dsh-emacs-session-id "a"))
      (goto-char (point-min))
      (cl-letf (((symbol-function 'dsh-emacs-events--host-baselines-ready-p)
                 (lambda () t))
                ((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (_method _args callback)
                   (funcall callback nil "denied")))
                ((symbol-function 'message)
                 (lambda (fmt &rest args)
                   (setq feedback (apply #'format fmt args)))))
        (dsh-emacs-session-toggle-pin))
      (should (equal feedback "Could not update pin: denied"))
      (should (= 0 (gethash "a" dsh-emacs--pinned-sessions)))
      (should (= 1 (gethash "b" dsh-emacs--pinned-sessions))))))

(ert-deftest dsh-emacs-test-session-toggle-pin-follows-shortcut ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--sessions
         (dsh-emacs-test--session-items '(((sessionId . "a") (cwd . "/tmp")))))
        (dsh-emacs--workspaces
         (list (dsh-protocol-workspace--from-alist
                '((workspaceId . "w") (title . "Project") (sessionIds . ["a"])))))
        (dsh-emacs--pinned-sessions (make-hash-table :test #'equal))
        (dsh-emacs--archived-sessions nil)
        (dsh-emacs-session-pin-display 'both)
        (dsh-emacs-session-recents-limit 1)
        (dsh-emacs-session-jump-target 'recents)
        (dsh-emacs-workspaces-collapsed-by-default t)
        (ready nil) sent)
    (with-temp-buffer
      (cl-letf (((symbol-function 'dsh-emacs-events--host-baselines-ready-p)
                 (lambda () ready))
                ((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method args callback)
                   (should (equal args '((request (sessionId . "a")))))
                   (push method sent)
                   (funcall callback t '((pinnedSessionIds . ["stale"]))))))
        (dsh-emacs-session--render)
        (should-error (dsh-emacs-session-toggle-pin) :type 'user-error)
        (setq ready t)
        (call-interactively (lookup-key dsh-emacs-session-mode-map "p"))
        (should (equal sent '("workspace/pinSession")))
        (should (zerop (hash-table-count dsh-emacs--pinned-sessions)))
        (dsh-emacs-events--host-set-pinned '("a"))
        (dsh-emacs-session--render)
        (should (equal (get-text-property (point) 'dsh-emacs-row-id) '(:pinned "a")))
        (should (equal (get-text-property (point) 'dsh-emacs-workspace-id) "w"))
        (should (search-forward "[Project]" (line-end-position) t))
        (should-not (dsh-emacs-session--row-pos 'dsh-emacs-row-id :recents))
        (dsh-emacs-collapse-workspaces)
        (setq dsh-emacs-session--auto-jump-session "a")
        (dsh-emacs-session--render)
        (should (equal (get-text-property (point) 'dsh-emacs-row-id) '(:pinned "a")))
        (should (dsh-emacs-session--workspace-collapsed-p "w"))
        (let ((dsh-emacs-session-jump-target 'workspace))
          (setq dsh-emacs-session--auto-jump-session "a")
          (cl-letf (((symbol-function 'display-graphic-p) #'ignore))
            (dsh-emacs-session--render))
          (should (equal (get-text-property (point) 'dsh-emacs-row-id) "a"))
          (should (search-forward "● PIN " (line-end-position) t)))
        (dsh-emacs-expand-workspaces)
        (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-row-id :pinned))
        (should-error (dsh-emacs-session-toggle-pin) :type 'user-error)
        (forward-line 1)
        (dsh-emacs-session-toggle-pin)
        (should (equal sent '("workspace/unpinSession" "workspace/pinSession")))
        (dsh-emacs-events--host-set-pinned nil)
        (dsh-emacs-session--render)
        (should (equal (get-text-property (point) 'dsh-emacs-row-id) '(:recents "a")))
        (should-not (dsh-emacs-session--row-pos 'dsh-emacs-row-id :pinned))))))

(ert-deftest dsh-emacs-test-session-pin-views ()
  :tags '(dsh-unit)
  (let ((sessions (dsh-emacs-test--session-items
                   '(((sessionId . "a") (updatedAt . 1))
                     ((sessionId . "b") (updatedAt . 5))
                     ((sessionId . "c") (updatedAt . 4))
                     ((sessionId . "d") (updatedAt . 3))
                     ((sessionId . "e") (updatedAt . 2))
                     ((sessionId . "hidden") (origin . "side")))))
        (workspaces (list (dsh-protocol-workspace--from-alist
                           '((workspaceId . "w") (title . "W")
                             (sessionIds . ["a" "b" "c"])))))
        (dsh-emacs--archived-sessions nil)
        (dsh-emacs--pinned-sessions nil)
        (dsh-emacs-session-recents-limit 1))
    (dsh-emacs-events--host-set-pinned '("hidden" "e" "a" "b" "missing"))
    (dolist (case '((both nil (("Pinned" "e" "a" "b") ("Recents" "c")
                              ("W" "a" "b" "c") ("Ungrouped" "e" "d")))
                    (group nil (("Pinned" "e" "a" "b") ("Recents" "c")
                                ("W" "b" "c" "a") ("Ungrouped" "d" "e")))
                    (workspace nil (("Recents" "b") ("W" "a" "b" "c")
                                    ("Ungrouped" "e" "d")))
                    (nil nil (("Recents" "b") ("W" "b" "c" "a")
                              ("Ungrouped" "d" "e")))
                    (both "w" (("W" "a" "b" "c")))
                    (group "w" (("W" "b" "c" "a")))))
      (pcase-let ((`(,dsh-emacs-session-pin-display
                     ,dsh-emacs-session--filter-ws-id ,expected) case))
        (should
         (equal expected
                (cl-loop for group in (dsh-emacs-session--group-sessions
                                       sessions workspaces)
                         collect (cons (plist-get group :label)
                                       (mapcar #'dsh-protocol-session-session-id
                                               (plist-get group :sessions))))))))))

(ert-deftest dsh-emacs-test-session-recents-membership ()
  :tags '(dsh-unit)
  (let* ((sessions
          (dsh-emacs-test--session-items
           (cl-loop for n from 1 to 25
                    collect `((sessionId . ,(number-to-string n))
                              (updatedAt . ,n)))))
         (workspaces
          (list (dsh-protocol-workspace--from-alist
                 '((workspaceId . "ws") (title . "Project")
                   (sessionIds . ["22" "20"])))))
         (dsh-emacs--archived-sessions (make-hash-table :test #'equal))
         (dsh-emacs--current-session "22")
         (dsh-emacs-session--filter-ws-id nil))
    (puthash "25" t dsh-emacs--archived-sessions)
    (setf (dsh-protocol-session-blank (nth 23 sessions)) t
          (dsh-protocol-session-origin (nth 22 sessions)) "subagent"
          (dsh-protocol-session-blank (nth 21 sessions)) t)
    (dolist (limit '(10 15 20))
      (let* ((dsh-emacs-session-recents-limit limit)
             (groups (dsh-emacs-session--group-sessions sessions workspaces)))
        (should (eq (plist-get (car groups) :group-id) :recents))
        (should (equal (mapcar #'dsh-protocol-session-session-id
                               (plist-get (car groups) :sessions))
                       (mapcar #'number-to-string
                               (number-sequence 22 (- 23 limit) -1))))
        ;; Shortcuts do not remove sessions from their owning workspace.
        (should (equal (mapcar #'dsh-protocol-session-session-id
                               (plist-get (cadr groups) :sessions))
                       '("22" "20")))))
    (let* ((dsh-emacs-session-recents-limit 15)
           (dsh-emacs-session--filter-ws-id "ws")
           (groups (dsh-emacs-session--group-sessions sessions workspaces)))
      (should (equal (mapcar (lambda (g) (plist-get g :label)) groups)
                     '("Project")))
      (should (equal (mapcar #'dsh-protocol-session-session-id
                             (plist-get (car groups) :sessions))
                     '("22" "20")))
      (let ((dsh-emacs-session--filter-ws-id nil))
        (should (eq (plist-get
                     (car (dsh-emacs-session--group-sessions sessions workspaces))
                     :group-id)
                    :recents))))
    (let ((dsh-emacs-session-recents-limit 0))
      (should (equal (mapcar (lambda (g) (plist-get g :label))
                             (dsh-emacs-session--group-sessions
                              sessions workspaces))
                     '("Project" "Ungrouped"))))
    (should-not (dsh-emacs-session--group-sessions nil nil))
    (should (equal (mapcar #'dsh-protocol-session-session-id sessions)
                   (mapcar #'number-to-string (number-sequence 1 25))))))

(ert-deftest dsh-emacs-test-session-recents-show-workspace-context ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 15)
         (dsh-emacs-session-recents-show-workspace t)
         (dsh-emacs-workspaces-collapsed-by-default nil)
         (dsh-emacs--archived-sessions nil)
         (dsh-emacs--current-session nil)
         (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
         (dsh-emacs--sessions
          (dsh-emacs-test--session-items
           '(((sessionId . "a") (projections (values (title . "One"))))
             ((sessionId . "b") (projections (values (title . "Two"))))
             ((sessionId . "c") (projections (values (title . "Three")))))))
         (dsh-emacs--workspaces
          (mapcar #'dsh-protocol-workspace--from-alist
                  '(((workspaceId . "named") (title . "Project")
                     (sessionIds . ["a"]))
                    ((workspaceId . "path") (path . "/tmp/another-project/")
                     (sessionIds . ["b"]))))))
    (save-window-excursion
      (with-temp-buffer
        (set-window-buffer (selected-window) (current-buffer))
        ;; Renames and option changes must update previously cached rows.
        (dolist (state '(("Project" t) ("Renamed" t)
                         ("Renamed" nil) ("Renamed" t)))
          (pcase-let ((`(,title ,show-workspace) state))
            (setq dsh-emacs-session-recents-show-workspace show-workspace)
            (setf (dsh-protocol-workspace-title (car dsh-emacs--workspaces)) title)
            (dsh-emacs-session--render)
            (dolist (entry `(("a" ,title "named")
                             ("b" "another-project" "path")
                             ("c" "Ungrouped" nil)))
              (pcase-let ((`(,id ,label ,workspace-id) entry))
                (goto-char (dsh-emacs-session--row-pos
                            'dsh-emacs-row-id (list :recents id)))
                (forward-char 6) ; indentation, disclosure and status dot
                (should (eq (not (null (looking-at
                                        (regexp-quote (concat "[" label "] ")))))
                            show-workspace))
                (should (eq (get-text-property (point) 'face)
                            (if show-workspace 'dsh-emacs-muted-face
                              'dsh-emacs-session-title-face)))
                (should (equal (dsh-emacs-session-id-at-point) id))
                (should (equal (dsh-emacs-workspace-id-at-point) workspace-id))
                (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-row-id id))
                (should-not (string-match-p
                             (regexp-quote (concat "[" label "] "))
                             (buffer-substring-no-properties
                              (line-beginning-position) (line-end-position))))))))))))

(ert-deftest dsh-emacs-test-session-recents-row-identity-and-commands ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 15)
         (dsh-emacs-workspaces-collapsed-by-default nil)
         (dsh-emacs--archived-sessions nil)
         (dsh-emacs--current-session nil)
         (dsh-emacs--sessions
          (dsh-emacs-test--session-items
           '(((sessionId . "a") (updatedAt . 20)
              (projections (values (title . "甲会话"))))
             ((sessionId . "b") (updatedAt . 10)
              (projections (values (title . "乙会话")))))))
         (dsh-emacs--workspaces
          (list (dsh-protocol-workspace--from-alist
                 '((workspaceId . "ws") (title . "Project")
                   (sessionIds . ["a" "b"])))))
         (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
         (cell (dsh-protocol-subagent-cell--from-alist
                '((key . subagentCatalog) (seq . 1)
                  (value . [((id . "child") (label . "Child")
                             (mode . "one-shot"))])))))
    (puthash "a" (list :state 'error
                       :cells (list (cons 'catalog cell)))
             dsh-emacs--subagent-catalogs)
    (save-window-excursion
      (with-temp-buffer
        (setq dsh-emacs-session--expanded-subagents '("a"))
        (set-window-buffer (selected-window) (current-buffer))
        (dsh-emacs-session--render)
        (should (string-match-p "▾ Recents  (2)" (buffer-string)))
        (should (equal (get-text-property (point) 'dsh-emacs-row-id)
                       '(:recents "a")))
        (should (equal (dsh-emacs-workspace-id-at-point) "ws"))
        (should (equal (dsh-emacs-workspace-title-at-point) "Project"))
        (let (opened)
          (cl-letf (((symbol-function 'dsh-emacs-open-session)
                     (lambda (id) (setq opened id))))
            (dsh-emacs-open-session-at-point))
          (should (equal opened "a")))
        (goto-char (dsh-emacs-session--row-pos
                    'dsh-emacs-row-id '(:recents "child")))
        (let (opened)
          (cl-letf (((symbol-function 'dsh-emacs-open-subagent)
                     (lambda (parent entry &optional _other)
                       (setq opened (list parent
                                          (dsh-protocol-subagent-entry-id entry))))))
            (dsh-emacs-open-session-at-point))
          (should (equal opened '("a" "child"))))
        (let* ((recent (copy-marker (point)))
               (original (copy-marker (dsh-emacs-session--row-pos
                                       'dsh-emacs-row-id "child")))
               (other (split-window-right)))
          (unwind-protect
              (progn
                (set-window-buffer other (current-buffer))
                (set-window-point other original)
                (setf (dsh-protocol-session-updated-at
                       (cadr dsh-emacs--sessions)) 30
                       (dsh-protocol-session-title-value
                        (car dsh-emacs--sessions)) "新的甲会话")
                (dsh-emacs-session--render)
                (should (equal (get-text-property (point) 'dsh-emacs-row-id)
                               '(:recents "child")))
                (should (equal (get-text-property (window-point other)
                                                  'dsh-emacs-row-id)
                               "child"))
                (should (equal (get-text-property recent 'dsh-emacs-row-id)
                               '(:recents "child")))
                (should (equal (get-text-property original 'dsh-emacs-row-id)
                               "child"))
                (should (dsh-emacs-session--row-pos
                         'dsh-emacs-row-id '(:recents (subagents "a"))))
                (should (dsh-emacs-session--row-pos
                         'dsh-emacs-row-id '(subagents "a")))
                (let ((warm (buffer-string)))
                  (setq dsh-emacs-session--row-cache nil)
                  (dsh-emacs-session--render)
                  (should (dsh-test-equal-text-p warm (buffer-string))))
                ;; Folding one occurrence leaves the original subtree intact.
                (goto-char (dsh-emacs-session--row-pos
                            'dsh-emacs-row-id :recents))
                (dsh-emacs-open-session-at-point)
                (should (eq (get-text-property (point) 'dsh-emacs-row-id)
                            :recents))
                (should-not (dsh-emacs-session--row-pos
                             'dsh-emacs-row-id '(:recents "child")))
                (should (equal (get-text-property original 'dsh-emacs-row-id)
                               "child"))
                (dsh-emacs-session--render)
                (should (dsh-emacs-session--workspace-collapsed-p :recents)))
            (set-marker recent nil)
            (set-marker original nil)))))))

(ert-deftest dsh-emacs-test-session-jump-target ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--archived-sessions (make-hash-table :test #'equal))
        (dsh-emacs--current-session nil)
        (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
        (dsh-emacs--sessions
         (dsh-emacs-test--session-items
          '(((sessionId . "a") (updatedAt . 20))
            ((sessionId . "b") (updatedAt . 10)))))
        (dsh-emacs--workspaces
         (list (dsh-protocol-workspace--from-alist
                '((workspaceId . "ws") (title . "Project")
                  (sessionIds . ["a" "b"]))))))
    (dolist (preference '(workspace recents))
      (dolist (limit '(0 1))
        (dolist (session '("a" "b"))
          (let ((dsh-emacs-session-jump-target preference)
                (dsh-emacs-session-recents-limit limit))
            (with-temp-buffer
              (dsh-emacs-session--render)
              (dsh-emacs-collapse-workspaces)
              (setq dsh-emacs-session--auto-jump-session session)
              (dsh-emacs-session--render)
              (let* ((recent-p (and (eq preference 'recents)
                                    (= limit 1) (equal session "a")))
                     (row (if recent-p (list :recents session) session)))
                (should (equal (get-text-property (point) 'dsh-emacs-row-id)
                               row))
                (should-not dsh-emacs-session--auto-jump-session)
                (should-not (dsh-emacs-session--workspace-collapsed-p
                             (if recent-p :recents "ws")))
                (when (= limit 1)
                  (should (dsh-emacs-session--workspace-collapsed-p
                           (if recent-p "ws" :recents))))
                ;; Changing the preference does not redirect a refresh.
                (let ((dsh-emacs-session-jump-target
                       (if (eq preference 'workspace) 'recents 'workspace)))
                  (dsh-emacs-session--render)
                  (should (equal (get-text-property (point) 'dsh-emacs-row-id)
                                 row)))))))))))

(ert-deftest dsh-emacs-test-session-recents-fold-and-rank-changes ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-session-recents-limit 1)
        (dsh-emacs-workspaces-collapsed-by-default t)
        (dsh-emacs--archived-sessions (make-hash-table :test #'equal))
        (dsh-emacs--current-session nil)
        (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
        (dsh-emacs--sessions
         (dsh-emacs-test--session-items
          '(((sessionId . "a") (updatedAt . 20))
            ((sessionId . "b") (updatedAt . 10)))))
        (dsh-emacs--workspaces
         (list (dsh-protocol-workspace--from-alist
                '((workspaceId . "ws") (title . "Project")
                  (sessionIds . ["a" "b"]))))))
    (with-temp-buffer
      (dsh-emacs-session--render)
      (should-not (dsh-emacs-session--workspace-collapsed-p :recents))
      (should (dsh-emacs-session--workspace-collapsed-p "ws"))
      (should (equal (get-text-property (point) 'dsh-emacs-row-id)
                     '(:recents "a")))
      (dsh-emacs-collapse-workspaces)
      (should-not (dsh-emacs-session--row-pos 'dsh-emacs-session-id "a"))
      ;; An explicit open reveals Recents without unfolding its workspace.
      (setq dsh-emacs-session--auto-jump-session "a")
      (dsh-emacs-session--render)
      (should (equal (get-text-property (point) 'dsh-emacs-row-id)
                     '(:recents "a")))
      (should (dsh-emacs-session--workspace-collapsed-p "ws"))
      (should-not dsh-emacs-session--auto-jump-session)
      (dsh-emacs-expand-workspaces)
      (should (dsh-emacs-session--row-pos 'dsh-emacs-row-id "a"))
      ;; Rank eviction follows the old neighboring header, not the duplicate.
      (setf (dsh-protocol-session-updated-at (cadr dsh-emacs--sessions)) 30)
      (dsh-emacs-session--render)
      (should (equal (get-text-property (point) 'dsh-emacs-row-id) "ws"))
      (should-not (dsh-emacs-session--row-pos
                   'dsh-emacs-row-id '(:recents "a")))
      (should (dsh-emacs-session--row-pos
               'dsh-emacs-row-id '(:recents "b")))
      (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-row-id "b"))
      (dsh-emacs-session--render)
      (should (equal (get-text-property (point) 'dsh-emacs-row-id) "b"))
      ;; Archiving removes both occurrences and promotes the next recent.
      (puthash "b" t dsh-emacs--archived-sessions)
      (dsh-emacs-session--render)
      (should-not (dsh-emacs-session--row-pos 'dsh-emacs-session-id "b"))
      (should (dsh-emacs-session--row-pos
               'dsh-emacs-row-id '(:recents "a")))
      (let ((dsh-emacs-session-recents-limit 0))
        (dsh-emacs-session--render)
        (should-not (string-match-p "Recents" (buffer-string)))
        (should (dsh-emacs-session--row-pos 'dsh-emacs-row-id "a"))))))

(ert-deftest dsh-emacs-test-session-recents-live-activity-survives-refresh ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 15)
         (dsh-emacs-workspaces-collapsed-by-default nil)
         (dsh-emacs--archived-sessions nil)
         (dsh-emacs--current-session nil)
         (dsh-emacs--workspaces nil)
         (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
         (dsh-emacs--host-refresh-depth 0)
         (dsh-emacs--host-refresh-frames nil)
         (dsh-emacs--sessions
          (dsh-emacs-test--session-items
           (cl-loop for n from 1 to 16
                    collect `((sessionId . ,(format "s%d" n))
                              (updatedAt . ,n)))))
         (snapshot (mapcar #'copy-dsh-protocol-session dsh-emacs--sessions)))
    (dsh-test--with-displayed-buffer
      (setq major-mode 'dsh-emacs-session-mode)
      (let ((dsh-emacs--sessions-buffer (buffer-name)))
        (dsh-emacs-session--render)
        (should-not (dsh-emacs-session--row-pos
                     'dsh-emacs-row-id '(:recents "s1")))
        (dsh-emacs-events--host-refresh-begin)
        (dsh-emacs-events--host-refresh-begin)
        (dsh-emacs-events--host-item
         nil '((type . "emit") (event . "api-session/activity")
               (args . ["s1" 100])))
        (should (= 100 (dsh-protocol-session-updated-at
                        (dsh-emacs--chat-session-item "s1"))))
        (should (equal (get-text-property
                        (dsh-emacs-session--first-row-pos t) 'dsh-emacs-row-id)
                       '(:recents "s1")))
        (should (dsh-emacs-session--row-pos 'dsh-emacs-row-id "s1"))
        ;; The event repaint preserves the focused occurrence.
        (should (equal (get-text-property (point) 'dsh-emacs-row-id)
                       '(:recents "s16")))
        (dsh-emacs-events--host-item
         nil (dsh-protocol-core-item--from-alist
              '((type . "emit") (event . "api-session/activity")
                (args . ["s2" 200]))))
        ;; An older frame cannot undo the last activity or change cache order.
        (dsh-emacs-events--host-item
         nil '((type . "emit") (event . "api-session/activity")
               (args . ["s1" 90])))
        (should (= 100 (dsh-protocol-session-updated-at
                        (dsh-emacs--chat-session-item "s1"))))
        (should (equal (dsh-protocol-session-session-id
                        (car dsh-emacs--sessions)) "s2"))
        (setq dsh-emacs--sessions snapshot)
        (dsh-emacs-events--host-refresh-drain)
        (should (= 1 dsh-emacs--host-refresh-depth))
        (should (= 3 (length dsh-emacs--host-refresh-frames)))
        (dsh-emacs-events--host-refresh-drain)
        (should (= 100 (dsh-protocol-session-updated-at
                        (dsh-emacs--chat-session-item "s1"))))
        (should (= 200 (dsh-protocol-session-updated-at
                        (dsh-emacs--chat-session-item "s2"))))
        (should (equal (get-text-property
                        (dsh-emacs-session--first-row-pos t) 'dsh-emacs-row-id)
                       '(:recents "s2")))
        (should (dsh-emacs-session--row-pos
                 'dsh-emacs-row-id '(:recents "s1")))
        (should-not dsh-emacs--host-refresh-frames)
        (should (= 0 dsh-emacs--host-refresh-depth))))))

;; Workspace-only folding tests disable Recents; shortcut navigation has its
;; own coverage so a visible shortcut cannot mask a missing workspace row.

;; --- Test 51: session list workspace filtering ---
(ert-deftest dsh-emacs-test-session-session-filter-restricts-workspace ()
  :tags '(dsh-unit)
  (let* ((sessions (list (list (cons 'sessionId "s1") (cons 'updatedAt 100)
                               (cons 'projections
                                     (list (cons 'values (list (cons 'title "Alpha"))))))
                         (list (cons 'sessionId "s2") (cons 'updatedAt 200)
                               (cons 'projections
                                     (list (cons 'values (list (cons 'title "Beta"))))))
                         (list (cons 'sessionId "s3") (cons 'updatedAt 300)
                               (cons 'projections
                                     (list (cons 'values (list (cons 'title "Gamma"))))))))
         (workspaces (list (list (cons 'workspaceId "w1") (cons 'title "WS A")
                                 (cons 'sessionIds ["s1" "s2"]))))
         (sessions-s (dsh-emacs-test--session-items sessions))
         (workspaces-s (mapcar #'dsh-protocol-workspace--from-alist workspaces)))
    ;; Filter to w1: both Recents and Ungrouped are suppressed.
    ;; Note: the `filtered' initializer must be evaluated after the filter
    ;; binding exists, hence let* here (let evaluates initializers before
    ;; binding, reading the old value)
    (let* ((dsh-emacs--archived-sessions nil)
           (dsh-emacs-session--filter-ws-id "w1")
           (filtered (dsh-emacs-session--group-sessions sessions-s workspaces-s)))
      (ert-info ((format "%s" "session-filter-restricts-workspace"))
        (should (= 1 (length filtered)))
        (should (equal "WS A" (plist-get (car filtered) :label)))
        (should (= 2 (length (plist-get (car filtered) :sessions))))))
    ;; No filter: both WS A and Ungrouped buckets present
    (let* ((dsh-emacs--archived-sessions nil)
           (dsh-emacs-session--filter-ws-id nil)
           (grouped (dsh-emacs-session--group-sessions sessions-s workspaces-s)))
      (ert-info ((format "%s" "session-group-keeps-ungrouped"))
        (should (and (= 3 (length grouped))
                     (cl-some (lambda (g) (equal "WS A" (plist-get g :label))) grouped)
                     (cl-some (lambda (g) (equal "Ungrouped" (plist-get g :label))) grouped)))))
    ;; Render level: Recents and sessions outside the workspace disappear.
    (let ((buf (generate-new-buffer " *dsh-filter-render*")))
      (unwind-protect
          (with-current-buffer buf
            (let ((dsh-emacs--sessions sessions-s)
                  (dsh-emacs--workspaces workspaces-s)
                  (dsh-emacs--archived-sessions nil)
                  (dsh-emacs-session--filter-ws-id "w1")
                  (dsh-emacs-session--filter-ws-title "WS A"))
              (dsh-emacs-session--render)
              (let ((txt (buffer-substring-no-properties
                          (point-min) (point-max))))
                ;; Rows sorted by recency (Beta before Alpha); match the whole span
                ;; to avoid order dependence
                (ert-info ((format "%s" "session-filter-render-hides-recents"))
                  (should (and (string-match-p "Filter: WS A" txt)
                               (string-match-p "Alpha" txt)
                               (string-match-p "Beta" txt)
                               (not (string-match-p "Gamma" txt))
                               (not (dsh-emacs-session--row-pos
                                     'dsh-emacs-row-id :recents))))))))
        (kill-buffer buf)))))

;; --- Test 51b: session list workspace collapse survives redraw ---
(ert-deftest dsh-emacs-test-session-workspace-fold-tab-keybinding ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "workspace-fold-tab-keybinding"))
    (should (eq (lookup-key dsh-emacs-session-mode-map (kbd "TAB"))
                #'dsh-emacs-session-toggle))))

(ert-deftest dsh-emacs-test-session-workspace-fold-keeps-header-focused ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 0)
         (sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "s1") (cons 'updatedAt 100)
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title "Alpha")))))))))
         (workspaces (list (dsh-protocol-workspace--from-alist
                            (list (cons 'workspaceId "w1")
                                  (cons 'title "WS A")
                                  (cons 'sessionIds ["s1"])))))
         (buf (generate-new-buffer " *dsh-workspace-fold*")))
    (unwind-protect
        (with-current-buffer buf
          (let ((dsh-emacs--sessions sessions)
                (dsh-emacs--workspaces workspaces)
                (dsh-emacs--archived-sessions nil))
            (dsh-emacs-session--render)
            (dsh-test--goto-marker "WS A")
            (dsh-emacs-session-toggle-workspace)
            (ert-info ((format "%s" "workspace-fold-keeps-header-focused"))
              (should (equal (dsh-emacs-workspace-id-at-point) "w1")))
            (let ((folded (buffer-substring-no-properties
                           (point-min) (point-max))))
              (ert-info ((format "%s" "workspace-fold-hides-session"))
                (should (and (string-match-p "▸ WS A  (1)" folded)
                             (not (string-match-p "Alpha" folded))))))
            (dsh-emacs-session--render)
            (let ((refreshed (buffer-substring-no-properties
                              (point-min) (point-max))))
              (ert-info ((format "%s" "workspace-fold-survives-render"))
                (should (and (string-match-p "▸ WS A  (1)" refreshed)
                             (not (string-match-p "Alpha" refreshed))))))
            (dsh-test--goto-marker "WS A")
            (dsh-emacs-open-session-at-point)
            (ert-info ((format "%s" "workspace-ret-expands"))
              (should (string-match-p "Alpha"
                                      (buffer-substring-no-properties
                                       (point-min) (point-max)))))))
      (kill-buffer buf))))

(ert-deftest dsh-emacs-test-session-ungrouped-fold-hides-session ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 0)
         (sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "loose")
                                (cons 'updatedAt 100)
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title
                                                              "Loose")))))))))
         (buf (generate-new-buffer " *dsh-ungrouped-fold*")))
    (unwind-protect
        (with-current-buffer buf
          (let ((dsh-emacs--sessions sessions)
                (dsh-emacs--workspaces nil)
                (dsh-emacs--archived-sessions nil))
            (dsh-emacs-session--render)
            (goto-char (point-min))
            (search-forward "Ungrouped")
            (beginning-of-line)
            (dsh-emacs-session-toggle-workspace)
            (let ((folded (buffer-substring-no-properties
                           (point-min) (point-max))))
              (ert-info ((format "%s" "ungrouped-fold-hides-session"))
                (should (and (string-match-p "▸ Ungrouped  (1)" folded)
                             (not (string-match-p "Loose" folded))))))))
      (kill-buffer buf))))

;; --- Test 51c: opening the list auto-jumps to the active session ---
;; Two sessions in one workspace: "active" is the older one, so a plain
;; render parks point on "other" (newest first).  Only the pending
;; `dsh-emacs-session--auto-jump-session' target moves it.
(ert-deftest dsh-emacs-test-session-session-row-pos-absent-session ()
  :tags '(dsh-unit)
  (let* ((sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "other") (cons 'updatedAt 200)
                                (cons 'cwd "/tmp/ws-a")
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title "Other"))))))
                          (list (cons 'sessionId "active") (cons 'updatedAt 100)
                                (cons 'cwd "/tmp/ws-a")
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title
                                                              "Active")))))))))
         (workspaces (list (dsh-protocol-workspace--from-alist
                            (list (cons 'workspaceId "w1")
                                  (cons 'title "WS A")
                                  (cons 'sessionIds ["other" "active"])))))
         (buf (generate-new-buffer " *dsh-auto-jump*")))
    (unwind-protect
        (with-current-buffer buf
          (let ((dsh-emacs--sessions sessions)
                (dsh-emacs--workspaces workspaces)
                (dsh-emacs--archived-sessions nil))
            (dsh-emacs-session--render)
            (ert-info ((format "%s" "session-row-pos-absent-session"))
              (should (null (dsh-emacs-session--row-pos 'dsh-emacs-session-id "nope"))))
            (ert-info ((format "%s" "session-row-pos-picks-row"))
              (should (equal "other"
                             (get-text-property
                              (dsh-emacs-session--row-pos 'dsh-emacs-session-id "other")
                              'dsh-emacs-session-id))))
            (dsh-emacs-session--render)
            (ert-info ((format "%s" "session-render-parks-on-newest"))
              (should (equal "other" (dsh-emacs-session-id-at-point))))
            (setq dsh-emacs-session--auto-jump-session "active")
            (dsh-emacs-session--render)
            (ert-info ((format "%s" "auto-jump-lands-on-target"))
              (should (equal "active" (dsh-emacs-session-id-at-point))))
            (ert-info ((format "%s" "auto-jump-target-cleared"))
              (should (null dsh-emacs-session--auto-jump-session)))
            ;; A pending target outranks the active `w' workspace filter.
            (setq dsh-emacs-session--filter-ws-id "w1"
                  dsh-emacs-session--filter-ws-title "WS A"
                  dsh-emacs-session--auto-jump-session "active")
            (dsh-emacs-session--render)
            (ert-info ((format "%s" "auto-jump-clears-hiding-filter"))
              (should (and (null dsh-emacs-session--filter-ws-id)
                           (equal "active" (dsh-emacs-session-id-at-point)))))))
      (kill-buffer buf))))

;; --- Test 51d: a target inside a folded group expands just that group ---
(ert-deftest dsh-emacs-test-session-auto-jump-fold-hides-rows ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 0)
         (sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "a1") (cons 'updatedAt 100)
                                (cons 'cwd "/tmp/ws-a")
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title "A1"))))))
                          (list (cons 'sessionId "b1") (cons 'updatedAt 100)
                                (cons 'cwd "/tmp/ws-b")
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title
                                                              "B1")))))))))
         (workspaces (list (dsh-protocol-workspace--from-alist
                            (list (cons 'workspaceId "w1")
                                  (cons 'title "WS A")
                                  (cons 'sessionIds ["a1"])))
                           (dsh-protocol-workspace--from-alist
                            (list (cons 'workspaceId "w2")
                                  (cons 'title "WS B")
                                  (cons 'sessionIds ["b1"])))))
         (buf (generate-new-buffer " *dsh-auto-jump-fold*")))
    (unwind-protect
        (with-current-buffer buf
          (let ((dsh-emacs--sessions sessions)
                (dsh-emacs--workspaces workspaces)
                (dsh-emacs--archived-sessions nil))
            (dsh-emacs-session--render)
            (dsh-emacs-collapse-workspaces)
            (ert-info ((format "%s" "auto-jump-fold-hides-rows"))
              (should (not (string-match-p
                            "A1" (buffer-substring-no-properties (point-min) (point-max))))))
            (setq dsh-emacs-session--auto-jump-session "a1")
            (dsh-emacs-session--render)
            (let ((text (buffer-substring-no-properties (point-min) (point-max))))
              (ert-info ((format "%s" "auto-jump-expands-target-group"))
                (should (equal "a1" (dsh-emacs-session-id-at-point)))
                (should (string-match-p "A1" text))
                (should (not (string-match-p "B1" text)))
                (should (null dsh-emacs-session--auto-jump-session))))))
      (kill-buffer buf))))

;; --- Test 51e: each window showing the list keeps its own row ---
;; A render erases the buffer, which clamps every window's point to the
;; start; the row each window was on has to be captured and put back, not
;; just the current buffer's point.
(ert-deftest dsh-emacs-test-session-window-row-survives-render ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 0)
         (sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "s1") (cons 'updatedAt 300)
                                (cons 'cwd "/tmp/ws-a")
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title "One"))))))
                          (list (cons 'sessionId "s2") (cons 'updatedAt 200)
                                (cons 'cwd "/tmp/ws-a")
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title "Two"))))))
                          (list (cons 'sessionId "s3") (cons 'updatedAt 100)
                                (cons 'cwd "/tmp/ws-a")
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title
                                                              "Three")))))))))
         (workspaces (list (dsh-protocol-workspace--from-alist
                            (list (cons 'workspaceId "w1")
                                  (cons 'title "WS A")
                                  (cons 'sessionIds ["s1" "s2" "s3"])))))
         (buf (generate-new-buffer " *dsh-window-rows*")))
    (unwind-protect
        (with-current-buffer buf
          (let ((dsh-emacs--sessions sessions)
                (dsh-emacs--workspaces workspaces)
                (dsh-emacs--archived-sessions nil))
            (dsh-emacs-session--render)
            ;; Show the list in a window: `set-window-point' is a no-op on a
            ;; window that displays some other buffer.
            (set-window-buffer (selected-window) (current-buffer))
            (dsh-emacs-session--render)
            ;; the selected window's own point, as the focused window's would be
            (set-window-point (selected-window)
                              (dsh-emacs-session--row-pos 'dsh-emacs-session-id
                                                          "s3"))
            (dsh-emacs-session--render)
            (ert-info ((format "%s" "window-row-survives-render"))
              (should (equal "s3"
                             (get-text-property (window-point (selected-window))
                                                'dsh-emacs-session-id))))
            ;; a window parked on a group header comes back to that header
            (set-window-point (selected-window)
                              (or (dsh-emacs-session--row-pos
                                   'dsh-emacs-workspace-group-id "w1")
                                  (point-min)))
            (dsh-emacs-session--render)
            (ert-info ((format "%s" "window-header-row-survives-render"))
              (should (equal "w1"
                             (get-text-property (window-point (selected-window))
                                                'dsh-emacs-workspace-group-id))))
            ;; a row that is gone (collapsed group) leaves the window at the top
            (set-window-point (selected-window)
                              (dsh-emacs-session--row-pos 'dsh-emacs-session-id
                                                          "s3"))
            (setq dsh-emacs-session--workspace-fold-overrides '(("w1" . t)))
            (dsh-emacs-session--render)
            (ert-info ((format "%s" "window-row-gone-falls-back-to-top"))
              (should (equal "w1"
                             (get-text-property (window-point (selected-window))
                                                'dsh-emacs-workspace-group-id))))))
      (kill-buffer buf))))

;; --- Test 51f: a refresh keeps the scroll position (no visible re-flow) ---
;; The window point may sit outside the viewport; the viewport itself must
;; come back exactly where it was, or every background refresh scrolls the
;; list under the user.
(ert-deftest dsh-emacs-test-session-refresh-keeps-scroll-position ()
  :tags '(dsh-unit)
  (let* ((sessions (dsh-emacs-test--session-items
                    (cl-loop for i from 1 to 60
                             collect (list (cons 'sessionId (format "s%02d" i))
                                           (cons 'updatedAt (+ 1000 i))
                                           (cons 'cwd "/tmp/ws-a")
                                           (cons 'projections
                                                 (list (cons 'values
                                                             (list (cons 'title
                                                                         (format "T%02d"
                                                                                 i))))))))))
         (workspaces (list (dsh-protocol-workspace--from-alist
                            (list (cons 'workspaceId "w1")
                                  (cons 'title "WS A")
                                  (cons 'sessionIds
                                        (vconcat (cl-loop for i from 1 to 60
                                                          collect (format "s%02d" i))))))))
         (buf (generate-new-buffer " *dsh-scroll-keep*")))
    (unwind-protect
        (with-current-buffer buf
          (let ((dsh-emacs--sessions sessions)
                (dsh-emacs--workspaces workspaces)
                (dsh-emacs--archived-sessions nil))
            (dsh-emacs-session-mode)
            (set-window-buffer (selected-window) (current-buffer))
            (dsh-emacs-session--render)
            (let ((p10 (dsh-emacs-session--row-pos 'dsh-emacs-session-id "s10"))
                  (p45 (dsh-emacs-session--row-pos 'dsh-emacs-session-id "s45")))
              ;; NOFORCE: redisplay may adjust this start to keep point visible.
              ;; Batch checks only the requested start, before any redisplay.
              (set-window-point (selected-window) p10)
              (set-window-start (selected-window) p45 t)
              (let ((before-start (window-start (selected-window)))
                    (before-row
                     (get-text-property (window-start (selected-window))
                                        'dsh-emacs-row-id)))
                (dsh-emacs-session--render)
                (ert-info ((format "%s" "refresh-keeps-scroll-position"))
                  (should (equal before-start (window-start (selected-window))))
                  (should (equal before-row
                                 (get-text-property (window-start (selected-window))
                                                    'dsh-emacs-row-id))))))))
      (kill-buffer buf))))

;; A reordered focus can leave the old viewport.  Forcing that viewport
;; makes GUI redisplay move point to its middle; a batch window does not
;; redisplay, so also check the NOFORCE contract at the Emacs boundary.
(ert-deftest dsh-emacs-test-session-session-reorder-preserves-point-over-forced-viewport ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--sessions
         (cl-loop for i below 70 collect
                  (dsh-protocol-session--from-alist
                   `((sessionId . ,(format "focus-%d" i))
                     (updatedAt . ,(- 1000 i))
                     (projections (values (title . ,(format "Focus %d" i))))))))
        (dsh-emacs--workspaces nil)
        (dsh-emacs--archived-sessions nil)
        (hl-line-overlay-buffer nil)
        (hl-line-sticky-flag nil))
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (cl-letf (((symbol-function 'dsh-emacs-events-host-connect) #'ignore))
          (dsh-emacs-session-mode))
        (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-session-id "focus-55"))
        (set-window-start
         (selected-window)
         (dsh-emacs-session--row-pos 'dsh-emacs-session-id "focus-50") t)
        (hl-line-highlight)
        (let ((overlay hl-line-overlay)
              (window (overlay-get hl-line-overlay 'window))
              (set-start (symbol-function 'set-window-start))
              starts)
          (setf (dsh-protocol-session-updated-at (nth 55 dsh-emacs--sessions)) 2000)
          (cl-letf (((symbol-function 'set-window-start)
                     (lambda (win pos &optional noforce)
                       (push noforce starts)
                       (funcall set-start win pos noforce))))
            (dsh-emacs-session--render))
          (ert-info ((format "%s" "session-reorder-preserves-point-over-forced-viewport"))
            (should (equal (dsh-emacs-session-id-at-point) "focus-55"))
            (should (equal starts '(t))))
          (ert-info ((format "%s" "session-reorder-refreshes-existing-line-highlight"))
            (should (eq overlay hl-line-overlay))
            (should (= (overlay-start overlay) (line-beginning-position)))
            (should (= (overlay-end overlay) (line-beginning-position 2)))
            (should (eq (overlay-get overlay 'window) window))))))))

;; A partial first paint can already have the user's global line highlight.
;; Inserting later rows at its end stretches that second overlay until the
;; next command, even when the list's own local overlay has been corrected.
(ert-deftest dsh-emacs-test-session-session-first-load-keeps-both-highlights-on-one-row ()
  :tags '(dsh-unit)
  (let* ((sessions
          (cl-loop for i below 3 collect
                   (dsh-protocol-session--from-alist
                    `((sessionId . ,(format "initial-%d" i))
                      (updatedAt . ,(- 100 i))
                      (projections (values (title . ,(format "Initial %d" i))))))))
         (dsh-emacs--sessions (list (car sessions)))
         (dsh-emacs--workspaces nil)
         (dsh-emacs--archived-sessions nil)
         (global-hl-line-mode t)
         (global-hl-line-overlays nil)
         (global-hl-line-sticky-flag nil)
         (hl-line-overlay-buffer nil))
    (save-window-excursion
      (with-temp-buffer
        ;; Emacs 31 excludes space-prefixed internal buffers from global hl-line.
        (rename-buffer "*dsh-initial-highlight-test*" t)
        (switch-to-buffer (current-buffer))
        (cl-letf (((symbol-function 'dsh-emacs-events-host-connect) #'ignore)
                  ((symbol-function 'dsh-emacs-session--auto-refresh-start) #'ignore))
          (dsh-emacs-session-mode))
        (global-hl-line-highlight)
        (let ((overlay global-hl-line-overlay)
              (window (overlay-get global-hl-line-overlay 'window)))
          (setq dsh-emacs--sessions sessions)
          (dsh-emacs-session--render)
          (ert-info ((format "%s" "session-first-load-keeps-both-highlights-on-one-row"))
            (should (equal (dsh-emacs-session-id-at-point) "initial-0"))
            (should (eq overlay global-hl-line-overlay))
            (should (eq (overlay-get overlay 'window) window))
            (should (= (overlay-start overlay) (line-beginning-position)))
            (should (= (overlay-end overlay) (line-beginning-position 2)))
            (should (= (overlay-start hl-line-overlay) (line-beginning-position)))
            (should (= (overlay-end hl-line-overlay) (line-beginning-position 2)))))))))

;; Removing the focused row must not send every view to workspace one.
;; Include middle/end removals and a workspace with no session rows.
(ert-deftest dsh-emacs-test-session-removed-row-keeps-nearby-focus-case ()
  :tags '(dsh-unit)
  (dolist (scenario '(("b1" "b2" session)
                      ("c2" "c1" session)
                      ("empty" "wc" workspace)))
    (let* ((dsh-emacs--sessions
            (cl-loop for id in '("a1" "b1" "b2" "c1" "c2")
                     for time downfrom 100 collect
                     (dsh-protocol-session--from-alist
                      `((sessionId . ,id) (updatedAt . ,time)))))
           (dsh-emacs--workspaces
            (mapcar #'dsh-protocol-workspace--from-alist
                    '(((workspaceId . "wa") (title . "A") (sessionIds . ["a1"]))
                      ((workspaceId . "wb") (title . "B") (sessionIds . ["b1" "b2"]))
                      ((workspaceId . "empty") (title . "Empty") (sessionIds . []))
                      ((workspaceId . "wc") (title . "C") (sessionIds . ["c1" "c2"])))))
           (dsh-emacs--archived-sessions (make-hash-table :test #'equal))
           (removed (nth 0 scenario))
           (expected (nth 1 scenario)))
      (save-window-excursion
        (with-temp-buffer
          (switch-to-buffer (current-buffer))
          (cl-letf (((symbol-function 'dsh-emacs-events-host-connect) #'ignore))
            (dsh-emacs-session-mode))
          (setq-local dsh-emacs-session--workspace-fold-default nil)
          (dsh-emacs-session--render)
          (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-row-id removed))
          (hl-line-highlight)
          (let ((other (split-window-below)))
            (set-window-point other
                              (dsh-emacs-session--row-pos 'dsh-emacs-row-id "b2"))
            (if (eq (nth 2 scenario) 'session)
                (puthash removed t dsh-emacs--archived-sessions)
              (setq dsh-emacs--workspaces
                    (cl-remove removed dsh-emacs--workspaces
                               :key #'dsh-protocol-workspace-workspace-id :test #'equal)))
            (dsh-emacs-session--render)
            (ert-info ((format "%s" (format "removed-row-keeps-nearby-focus-%s" removed)))
              (should (equal (get-text-property (point) 'dsh-emacs-row-id) expected))
              (should (equal (get-text-property (overlay-start hl-line-overlay)
                                                'dsh-emacs-row-id) expected))
              (should (equal (get-text-property (window-point other) 'dsh-emacs-row-id) "b2")))
            ;; A second projection/refresh must retain the fallback choice.
            (dsh-emacs-session--render)
            (ert-info ((format "%s" (format "removed-row-fallback-survives-refresh-%s" removed)))
              (should (equal (get-text-property (point) 'dsh-emacs-row-id) expected)))))))))

;; --- Test 51i: re-opening the list keeps the user's folded groups ---
;; Re-running the major mode on every open runs `kill-all-local-variables',
;; which wipes the buffer's fold overrides and workspace filter — a group the
;; user folded with TAB (or collapsed with `dsh-emacs-collapse-workspaces')
;; came back expanded on the next `C-c C-l'.
(ert-deftest dsh-emacs-test-session-reopen-keeps-folded-group ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-session-recents-limit 0)
        (dsh-emacs--current-session "s1")
        (dsh-emacs--archived-sessions nil))
    (unwind-protect
        (cl-letf (((symbol-function 'dsh-emacs-list-sessions) #'ignore)
                  ((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (&rest _) nil))
                  ((symbol-function 'dsh-emacs-events-host-connect) #'ignore)
                  ((symbol-function 'dsh-emacs-events-host-disconnect) #'ignore))
          (let ((dsh-emacs--sessions
                 (dsh-emacs-test--session-items
                  (list (list (cons 'sessionId "s1") (cons 'updatedAt 20)
                              (cons 'cwd "/tmp/ws-a")
                              (cons 'projections
                                    (list (cons 'values
                                                (list (cons 'title "One"))))))
                        (list (cons 'sessionId "s2") (cons 'updatedAt 10)
                              (cons 'cwd "/tmp/ws-b")
                              (cons 'projections
                                    (list (cons 'values
                                                (list (cons 'title
                                                            "Two")))))))))
                (dsh-emacs--workspaces
                 (list (dsh-protocol-workspace--from-alist
                        (list (cons 'workspaceId "w1")
                              (cons 'title "WS A")
                              (cons 'sessionIds ["s1"])))
                       (dsh-protocol-workspace--from-alist
                        (list (cons 'workspaceId "w2")
                              (cons 'title "WS B")
                              (cons 'sessionIds ["s2"]))))))
            (dsh-emacs-list-sessions-display)
            ;; the user folds WS B
            (with-current-buffer dsh-emacs--sessions-buffer
              (goto-char (point-min))
              (search-forward "WS B")
              (beginning-of-line)
              (dsh-emacs-session-toggle-workspace))
            ;; ... and re-opens the list
            (dsh-emacs-list-sessions-display)
            (ert-info ((format "%s" "reopen-keeps-folded-group"))
              (should (with-current-buffer dsh-emacs--sessions-buffer
                        (dsh-emacs-session--workspace-collapsed-p "w2"))))
            (ert-info ((format "%s" "reopen-keeps-folded-session-hidden"))
              (should (not (string-match-p
                            "Two"
                            (with-current-buffer dsh-emacs--sessions-buffer
                              (buffer-substring-no-properties (point-min)
                                                              (point-max)))))))))
      (when (get-buffer dsh-emacs--sessions-buffer)
        (kill-buffer dsh-emacs--sessions-buffer)))))

(ert-deftest dsh-emacs-test-session-workspace-fold-default-collapsed ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 0)
         (sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "default-loose")
                                (cons 'updatedAt 100)
                                (cons 'projections
                                      (list (cons 'values
                                                  (list (cons 'title
                                                              "Default Loose")))))))))
         (buf (generate-new-buffer " *dsh-workspace-fold-default*")))
    (unwind-protect
        (with-current-buffer buf
          (let ((dsh-emacs--sessions sessions)
                (dsh-emacs--workspaces nil)
                (dsh-emacs--archived-sessions nil)
                (dsh-emacs-workspaces-collapsed-by-default t))
            (dsh-emacs-session--render)
            (ert-info ((format "%s" "workspace-fold-default-collapsed"))
              (should (not (string-match-p
                            "Default Loose"
                            (buffer-substring-no-properties (point-min) (point-max))))))
            (dsh-emacs-expand-workspaces)
            (ert-info ((format "%s" "workspace-expand-workspaces-shows-session"))
              (should (string-match-p
                       "Default Loose"
                       (buffer-substring-no-properties (point-min) (point-max)))))
            (dsh-emacs-collapse-workspaces)
            (ert-info ((format "%s" "workspace-collapse-workspaces-hides-session"))
              (should (not (string-match-p
                            "Default Loose"
                            (buffer-substring-no-properties
                             (point-min) (point-max))))))))
      (kill-buffer buf))))

;; --- Test 60: subagent sessions do not enter a group ---
;; The server marks subagent sessions with origin: "subagent"; they
;; must not appear in the session list (including the Ungrouped bucket).
(ert-deftest dsh-emacs-test-session-subagent-session-hidden-from-list ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--archived-sessions nil)
         (sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "s1")
                                (cons 'origin "subagent")
                                (cons 'updatedAt 100))
                          (list (cons 'sessionId "s2")
                                (cons 'updatedAt 200)))))
         (workspaces nil))
    ;; No workspace: subagent must be dropped, only s2 enters Ungrouped
    (let ((grouped (dsh-emacs-session--group-sessions sessions workspaces)))
      (let* ((ungrouped (cl-find-if (lambda (g) (equal "Ungrouped" (plist-get g :label))) grouped))
             (members (and ungrouped (plist-get ungrouped :sessions)))
             (ids (mapcar #'dsh-protocol-session-session-id members)))
        (ert-info ((format "%s" "subagent-session-hidden-from-list"))
          (should (and (= (length grouped) 2)
                       (equal ids '("s2")))))))))

;; --- Test 61: blank sessions keep only the current session ---
;; dsh web's sessionVisible rule: not subagent, not archived,
;; and (not blank or is current). The three Untitled (blank) ones
;; should be hidden, but the currently open blank one is kept.
(ert-deftest dsh-emacs-test-session-blank-hidden-except-current ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--archived-sessions nil)
         (dsh-emacs--current-session "s-blank-open")
         (sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "s-a")
                                (cons 'blank t)
                                (cons 'updatedAt 300))
                          (list (cons 'sessionId "s-blank-open")
                                (cons 'blank t)
                                (cons 'updatedAt 200))
                          (list (cons 'sessionId "s-b")
                                (cons 'blank :json-false)
                                (cons 'updatedAt 100))))))
    (let* ((grouped (dsh-emacs-session--group-sessions sessions nil))
           (ungrouped (cl-find-if (lambda (g) (equal "Ungrouped"
                                                     (plist-get g :label)))
                                  grouped))
           (members (and ungrouped (plist-get ungrouped :sessions)))
           (ids (sort (mapcar #'dsh-protocol-session-session-id members)
                      #'string<)))
      ;; s-a (blank, not current) is hidden; s-blank-open (blank but
      ;; current) and s-b (not blank) are kept
      (ert-info ((format "%s" "blank-hidden-except-current"))
        (should (and (equal ids '("s-b" "s-blank-open"))
                     (not (member "s-a" ids))))))))

;; --- Test 62: an empty workspace stays visible and sessions can
;; be created from it ---
;; After blank filtering a workspace may have no members; an empty
;; group must still appear in the list (rendering the New Session
;; line), and `c' (dsh-emacs-new-session) on it should pass
;; workspaceId rather than cwd.
(ert-deftest dsh-emacs-test-session-empty-workspace-stays-visible ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--archived-sessions nil)
         (dsh-emacs--current-session nil)
         (empty-ws (mapcar #'dsh-protocol-workspace--from-alist
                           (list (list (cons 'workspaceId "w-empty")
                                       (cons 'title "Empty WS")
                                       (cons 'path "/tmp/dsh-empty-ws")
                                       (cons 'sessionIds [])))))
         (sessions nil))
    ;; 1) Grouping: an empty workspace is still in the result
    (let* ((grouped (dsh-emacs-session--group-sessions sessions empty-ws))
           (ws-group (cl-find-if (lambda (g)
                                   (equal "w-empty"
                                          (plist-get g :workspace-id)))
                                 grouped)))
      (ert-info ((format "%s" "empty-workspace-stays-visible"))
        (should (and ws-group
                     (equal "Empty WS" (plist-get ws-group :label))
                     (null (plist-get ws-group :sessions))))))
    ;; 2) Rendering: the empty group shows the New Session line, and
    ;; that line carries the workspace-id property
    (let ((buf (generate-new-buffer " *dsh-empty-ws-render*")))
      (unwind-protect
          (with-current-buffer buf
            (let ((dsh-emacs--sessions sessions)
                  (dsh-emacs--workspaces empty-ws)
                  (dsh-emacs--archived-sessions nil)
                  (dsh-emacs-session--filter-ws-id nil)
                  (dsh-emacs-session--filter-ws-title nil))
              (dsh-emacs-session--render)
              (let ((txt (buffer-substring-no-properties
                          (point-min) (point-max))))
                ;; Locate the New Session line of the empty workspace and check
                ;; that it carries workspace-id
                (goto-char (point-min))
                (let ((found nil))
                  (while (and (not found)
                              (search-forward "New Session" nil t))
                    (when (dsh-emacs-workspace-id-at-point)
                      (setq found t))
                    (when (get-text-property (1- (point))
                                             'dsh-emacs-workspace-id)
                      (setq found t)))
                  (ert-info ((format "%s" "empty-workspace-renders-new-session"))
                    (should (and found (string-match-p "Empty WS" txt))))))))
        (kill-buffer buf)))
    ;; 3) new-session on a workspace line should pass workspaceId, and
    ;; the new session's default-directory immediately aligns with the
    ;; workspace path (magit et al. locate the project this way).
    (let ((calls nil)
          (draft nil)
          (ready nil)
          (buf (generate-new-buffer " *dsh-empty-ws-create*")))
      (unwind-protect
          (with-current-buffer buf
            (insert "  New Session\n")
            (put-text-property (point-min) (point-max)
                               'dsh-emacs-workspace-id "w-empty")
            (goto-char (point-min))
            (cl-letf (((symbol-function 'dsh-emacs-server-ensure-async)
                       (lambda (callback) (setq ready callback)))
                      ((symbol-function 'dsh-emacs--rpc-async)
                       (lambda (method params cb)
                         (push (list method params) calls)
                         (funcall cb t `((sessionId . ,(cdr (assq 'sessionId
                                                                  (cdr (assq 'request params)))))))))
                      ((symbol-function 'pop-to-buffer)
                       (lambda (buffer &rest _) buffer))
                      ((symbol-function 'dsh-emacs--activate-chat-buffer)
                       (lambda (sid buffer &optional _address)
                         (puthash sid buffer dsh-emacs--chat-buffers)
                         (with-current-buffer buffer
                           (setq-local dsh-emacs--buffer-session sid)
                           (dsh-emacs--chat-buffer-sync sid)
                           (dsh-emacs-mode))))
                      ((symbol-value 'dsh-emacs--current-buffer) buf)
                      (dsh-emacs--workspaces empty-ws))
              (setq draft (call-interactively #'dsh-emacs-new-session))
              (should (functionp ready))
              (should-not calls)
              (with-current-buffer draft
                (should (derived-mode-p 'dsh-emacs-draft-mode))
                (should dsh-emacs--creation-pending))
              (funcall ready nil)
              (should (= (length calls) 1))
              (let* ((call (car calls))
                     (params (cadr call)))
                (ert-info ((format "%s" "new-session-in-workspace-uses-workspace-id"))
                  (should (and (string= "session/create" (car call))
                               (string= "w-empty"
                                        (cdr (assq 'workspaceId (cdr (assq 'request params)))))
                               (null (assq 'cwd (cdr (assq 'request params)))))))
                ;; The new session buffer's default-directory should be the workspace path
                (ert-info ((format "%s" "new-workspace-session-sets-default-directory"))
                  (should (or (null (cdr (assq 'workspaceId (cdr (assq 'request params)))))
                              (string-suffix-p "/tmp/dsh-empty-ws"
                                               (directory-file-name
                                                (buffer-local-value
                                                 'default-directory draft)))))))))
        (when (buffer-live-p draft) (kill-buffer draft))
        (kill-buffer buf)))))

;; --- Test 62b: redraw keeps the session line under point (no jump
;; back to top between events/refreshes) ---
(ert-deftest dsh-emacs-test-session-session-render-keeps-focused-row ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--archived-sessions nil)
         (dsh-emacs--current-session nil)
         (dsh-emacs-session--filter-ws-id nil)
         (dsh-emacs-session--filter-ws-title nil)
         (sessions (dsh-emacs-test--session-items
                    (list (list (cons 'sessionId "s-one")
                                (cons 'blank :json-false)
                                (cons 'cwd "/tmp/x")
                                (cons 'updatedAt 300))
                          (list (cons 'sessionId "s-two")
                                (cons 'blank :json-false)
                                (cons 'cwd "/tmp/y")
                                (cons 'updatedAt 200))
                          (list (cons 'sessionId "s-three")
                                (cons 'blank :json-false)
                                (cons 'cwd "/tmp/z")
                                (cons 'updatedAt 100)))))
         (old-sessions dsh-emacs--sessions)
         (old-ws dsh-emacs--workspaces)
         (buf (generate-new-buffer " *dsh-sess-restore*")))
    (unwind-protect
        (with-current-buffer buf
          (let ((dsh-emacs--sessions sessions)
                (dsh-emacs--workspaces nil))
            (dsh-emacs-session--render)
            ;; Put point on the s-two line
            (goto-char (point-min))
            (catch 'found
              (while (not (eobp))
                (when (equal "s-two" (dsh-emacs-session-id-at-point))
                  (throw 'found t))
                (forward-line 1)))
            (let ((expect (dsh-emacs-session-id-at-point)))
              ;; After redraw point should still be on the same session line
              (dsh-emacs-session--render)
              (ert-info ((format "%s" "session-render-keeps-focused-row"))
                (should (equal expect (dsh-emacs-session-id-at-point)))))))
      (kill-buffer buf))
    (setq dsh-emacs--sessions old-sessions
          dsh-emacs--workspaces old-ws)))

;; --- Test 98p3: wire `false' booleans never read as running ---
;; `json-read' decodes JSON false as the truthy symbol `:json-false'.  Keeping
;; it in the session struct made `dsh-emacs--busy-p' report an IDLE session as
;; running, so every idle `C-c C-c' was routed to the queue path — the message
;; showed first as the blue Next Message preview and only then entered the
;; transcript, instead of the plain send's immediate transcript echo.
(ert-deftest dsh-emacs-test-session-session-wire-false-normalizes-to-nil ()
  :tags '(dsh-unit)
  (let* ((idle (dsh-protocol-session--from-alist
                '((sessionId . "s-idle") (running . :json-false)
                  (blank . :json-false))))
         (busy (dsh-protocol-session--from-alist
                '((sessionId . "s-run") (running . t) (blank . t)))))
    (ert-info ((format "%s" "session-wire-false-normalizes-to-nil"))
      (should (null (dsh-protocol-session-running idle)))
      (should (null (dsh-protocol-session-blank idle))))
    (ert-info ((format "%s" "session-wire-true-normalizes-to-t"))
      (should (eq t (dsh-protocol-session-running busy))))))

(ert-deftest dsh-emacs-test-session-idle-row-is-not-busy ()
  :tags '(dsh-unit)
  (let ((buf (generate-new-buffer " *dsh-busy-false*")))
    (unwind-protect
        (with-current-buffer buf
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "s-idle")
          (dsh-emacs--ml-busy-clear)
          (setq dsh-emacs--sessions
                (list (dsh-protocol-session--from-alist
                       '((sessionId . "s-idle") (running . :json-false)))))
          (ert-info ((format "%s" "idle-row-is-not-busy"))
            (should (null (dsh-emacs--busy-p))))
          (setf (dsh-protocol-session-running (car dsh-emacs--sessions)) t)
          (ert-info ((format "%s" "running-row-is-busy"))
            (should (dsh-emacs--busy-p))))
      (when (buffer-live-p buf) (kill-buffer buf)))))

(ert-deftest dsh-emacs-test-session-approval-repaints-live-rows ()
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (cl-letf (((symbol-function 'dsh-emacs-events-host-connect) #'ignore)
              ((symbol-function 'dsh-emacs-events--host-maybe-disconnect) #'ignore))
      (dsh-test--with-displayed-buffer
        (let ((dsh-emacs--sessions-buffer (buffer-name))
              (dsh-emacs--sessions
               (dsh-emacs-test--session-items '(((sessionId . "a") (running . t)))))
              (dsh-emacs--workspaces nil)
              (dsh-emacs--archived-sessions nil)
              (dsh-emacs--pinned-sessions nil)
              (dsh-emacs--approval-queue nil)
              (dsh-emacs-enable-notifications nil)
              (dsh-emacs-session-recents-limit 1))
          (dsh-emacs-session-mode)
          (with-temp-buffer
            (dolist (id '("a1" "a2"))
              (dsh-emacs--approval-requested
               (current-buffer) id "a"
               '((toolName . "tool"))))
            (with-current-buffer dsh-emacs--sessions-buffer
              (should (= 2 (how-many "\\[Approval\\]" (point-min) (point-max))))
              (should (text-property-any (point-min) (point-max)
                                         'face 'dsh-emacs-status-running-face)))
            (dsh-emacs--approval-cancelled "a1")
            (with-current-buffer dsh-emacs--sessions-buffer
              (should (string-match-p "\\[Approval\\]" (buffer-string))))
            (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                       (lambda (_client _event _decision callback)
                         (funcall callback t nil))))
              (button-activate (next-button (point-min)))))
          (should-not (string-match-p "\\[Approval\\]" (buffer-string))))))))

;; --- Test 120: session state comes from the running flag, do not invent an
;; interactive state from the wire ---
;; `projections.values.sessionStats.pendingInteraction' does not exist on the
;; session-list wire (never did in 0.1.2 either), so a session that waits on a
;; tool approval must NOT be reported as approval/pending from session data:
;; the only honest list state is running vs idle.
(ert-deftest dsh-emacs-test-session-session-status-ignores-absent-interaction-projection ()
  :tags '(dsh-unit)
  (let* ((with-bogus (dsh-protocol-session--from-alist
                      '((sessionId . "s-status")
                        (running . :json-false)
                        (projections . ((values . ((sessionStats . ((pendingInteraction . "approval"))))))))))
         (running (dsh-protocol-session--from-alist
                   '((sessionId . "s-status2") (running . t)))))
    (ert-info ((format "%s" "session-status-ignores-absent-interaction-projection"))
      (dolist (row (list with-bogus running))
        (should (eq (dsh-emacs-session--compute-status
                     (dsh-protocol-session-session-id row)
                     (dsh-protocol-session-running row))
                    (if (eq row running) 'running 'idle))))
      (should (not (fboundp 'dsh-protocol-session-pending-interaction))))))

;; Visual row reuse must preserve mutable inputs and current command targets.
(ert-deftest dsh-emacs-test-session-session-row-cache ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs-session-recents-limit 0)
         (now 1000.0)
         (title (copy-sequence "Original title"))
         (dsh-emacs--sessions
          (list (dsh-protocol-session--from-alist
                 `((sessionId . "cached-a") (updatedAt . 1000)
                   (projections (values (title . ,title)))))
                (dsh-protocol-session--from-alist
                 '((sessionId . "cached-b") (updatedAt . 1000)
                   (projections (values (title . "Second")))))))
         (dsh-emacs--workspaces nil)
         (dsh-emacs--archived-sessions nil)
         (dsh-emacs--current-session nil)
         (dsh-emacs-workspaces-collapsed-by-default nil)
         (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal)))
    (with-temp-buffer
      (cl-letf (((symbol-function 'float-time) (lambda (&optional _) now)))
        (cl-labels
            ((check (label builds)
               (let ((report (dsh-render-report-measure #'dsh-emacs-session--render)))
                 (ert-info ((format "%s" (concat "session-row-cache-" label)))
                   (should (= builds (plist-get report :session-row-builds))))))
             (row () (dsh-emacs-session--row-pos 'dsh-emacs-session-id "cached-a")))
          (check "cold-builds-every-row" 2)
          (check "warm-builds-no-rows" 0)
          (setcar dsh-emacs--sessions (copy-dsh-protocol-session
                                       (car dsh-emacs--sessions)))
          (setf (dsh-protocol-session-context-window (car dsh-emacs--sessions)) 128000)
          (check "metadata-only-replacement-reuses-layout" 0)
          (ert-info ((format "%s" "session-row-cache-publishes-current-object-in-padding"))
            (should (eq (get-text-property (+ (row) 35) 'dsh-emacs-session)
                        (car dsh-emacs--sessions))))
          (aset title 0 ?X)
          (check "in-place-title-mutation-rebuilds-one" 1)
          (ert-info ((format "%s" "session-row-cache-shows-mutated-title"))
            (should (string-match-p "Xriginal title" (buffer-string))))
          (put-text-property 0 1 'help-echo 'changed-property title)
          (check "title-property-change-rebuilds-one" 1)
          (ert-info ((format "%s" "session-row-cache-retains-title-properties"))
            (should (text-property-any (point-min) (point-max) 'help-echo 'changed-property)))
          (setf (dsh-protocol-session-running (car dsh-emacs--sessions)) t)
          (check "status-only-change-rebuilds-one" 1)
          (ert-info ((format "%s" "session-row-cache-status-face-updates"))
            (should (eq (get-text-property (+ (row) 4) 'face) 'dsh-emacs-status-running-face)))
          (setq now 1061.0)
          (check "unchanged-timestamps-age" 2)
          (ert-info ((format "%s" "session-row-cache-time-bucket-updates"))
            (should (string-match-p "1m" (buffer-string))))
          (setq dsh-emacs--current-session "cached-a")
          (setf (dsh-protocol-session-blank (car dsh-emacs--sessions)) t)
          (check "blank-title-rebuilds-one" 1)
          (ert-info ((format "%s" "session-row-cache-blank-title-shown"))
            (should (string-match-p "New Session" (buffer-string))))
          (setf (dsh-protocol-session-blank (car dsh-emacs--sessions)) nil
                (dsh-protocol-session-title-value (car dsh-emacs--sessions)) nil
                (dsh-protocol-session-cwd (car dsh-emacs--sessions)) "/tmp/fallback")
          (check "fallback-title-rebuilds-one" 1)
          (let ((warm (buffer-string)))
            (setq dsh-emacs-session--row-cache nil)
            (check "explicit-cold-render-rebuilds" 2)
            (ert-info ((format "%s" "session-row-cache-cold-and-warm-output-identical"))
              (should (dsh-test-equal-text-p warm (buffer-string)))))
          (let ((inhibit-read-only t))
            (goto-char (+ (row) 5))
            (delete-char 1)
            (insert "!")
            (put-text-property (+ (row) 35) (+ (row) 36) 'dsh-emacs-subagent 'stale))
          (check "warm-render-repairs-external-edits" 0)
          (ert-info ((format "%s" "session-row-cache-repairs-text-and-command-properties"))
            (should (not (string-match-p "!" (buffer-string))))
            (should (null (get-text-property (+ (row) 35) 'dsh-emacs-subagent))))
          (let ((cache dsh-emacs-session--row-cache) escaped)
            (cl-letf (((symbol-function 'dsh-emacs-session--update-rows)
                       (lambda (_) (error "Publication failed"))))
              (condition-case err
                  (dsh-emacs-session--render)
                (error (setq escaped err))))
            (ert-info ((format "%s" "session-row-cache-failed-publication-keeps-previous-cache"))
              (should (equal escaped '(error "Publication failed")))
              (should (eq cache dsh-emacs-session--row-cache))))
          (setq dsh-emacs--sessions (list (car dsh-emacs--sessions)))
          (check "removed-row-is-pruned" 0)
          (ert-info ((format "%s" "session-row-cache-holds-only-visible-rows"))
            (should (= (hash-table-count dsh-emacs-session--row-cache) 1))
            (should (null (gethash "cached-b" dsh-emacs-session--row-cache))))
          (let ((cache dsh-emacs-session--row-cache))
            (with-temp-buffer
              (check "other-list-buffer-starts-cold" 1)
              (ert-info ((format "%s" "session-row-cache-buffer-ownership-is-independent"))
                (should (not (eq cache dsh-emacs-session--row-cache))))))
          (setq dsh-emacs-session--workspace-fold-overrides '((:ungrouped . t)))
          (check "fold-hides-and-prunes-rows" 0)
          (ert-info ((format "%s" "session-row-cache-folded-cache-is-empty"))
            (should (= (hash-table-count dsh-emacs-session--row-cache) 0)))
          (setq dsh-emacs-session--workspace-fold-overrides nil)
          (check "unfold-rebuilds-pruned-row" 1)
          (setq dsh-emacs--sessions nil)
          (check "empty-list-prunes-all-rows" 0)
          (ert-info ((format "%s" "session-row-cache-empty-list-cache-is-empty"))
            (should (= (hash-table-count dsh-emacs-session--row-cache) 0))))))))

;; A visual hit never skips child traversal, notices or navigation metadata.
(ert-deftest dsh-emacs-test-session-session-row-cache-2 ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--sessions
          (dsh-emacs-test--session-items '(((sessionId . "cache-root")))))
         (workspace (dsh-protocol-workspace--from-alist
                     '((workspaceId . "cache-ws") (title . "Workspace")
                       (sessionIds . ["cache-root"]))))
         (dsh-emacs--workspaces (list workspace))
         (dsh-emacs--archived-sessions nil)
         (dsh-emacs--current-session nil)
         (dsh-emacs-workspaces-collapsed-by-default nil)
         (dsh-emacs--subagent-host-live t)
         (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
         (cell (dsh-protocol-subagent-cell--from-alist
                '((key . subagentCatalog) (seq . 1)
                  (value . [((id . "cache-child") (label . "Child")
                             (mode . "one-shot"))])))))
    (puthash "cache-root" (list :cells (list (cons 'catalog cell)))
             dsh-emacs--subagent-catalogs)
    (with-temp-buffer
      (setq dsh-emacs-session--expanded-subagents '("cache-root" "cache-child"))
      (cl-labels ((check (label builds)
                    (let ((report (dsh-render-report-measure #'dsh-emacs-session--render)))
                      (ert-info ((format "%s" (concat "session-row-cache-" label)))
                        (should (= builds (plist-get report :session-row-builds))))))
                  (child-pos () (dsh-emacs-session--row-pos
                                 'dsh-emacs-session-id "cache-child")))
        ;; Recents and workspace roots have different labels; children share
        ;; their unchanged visual row between the two occurrences.
        (check "cold-child-layout" 3)
        (setf (dsh-protocol-subagent-cell-value cell)
              (list (copy-dsh-protocol-subagent-entry
                     (car (dsh-protocol-subagent-cell-value cell)))))
        (check "equal-child-replacement-reuses-layout" 0)
        (setf (dsh-protocol-workspace-title workspace) "Renamed workspace")
        (check "workspace-rename-rebuilds-recent-prefix" 1)
        (ert-info ((format "%s" "session-row-cache-current-child-and-workspace-metadata"))
          (should (eq (cdr (get-text-property (child-pos) 'dsh-emacs-subagent))
                      (car (dsh-protocol-subagent-cell-value cell))))
          (should (equal (get-text-property (child-pos) 'dsh-emacs-workspace-title)
                         "Renamed workspace")))
        (setf (dsh-protocol-subagent-entry-mode
               (car (dsh-protocol-subagent-cell-value cell))) "continuable")
        (check "child-mode-change" 1)
        (ert-info ((format "%s" "session-row-cache-current-child-mode"))
          (should (string-match-p "unknown" (buffer-string))))
        (push (dsh-protocol-session--from-alist
               '((sessionId . "cache-child") (origin . "subagent")
                 (parentSessionId . "cache-root") (running . t)))
              dsh-emacs--sessions)
        (check "child-activity-updates-child-and-both-root-dots" 3)
        (ert-info ((format "%s" "session-row-cache-current-child-activity"))
          (should (string-match-p "running" (buffer-string)))
          (save-excursion
            (goto-char (point-min))
            (search-forward "running")
            (should (eq (get-text-property (- (point) 7) 'face)
                        'dsh-emacs-status-running-face)))
          (should (eq (get-text-property (child-pos) 'dsh-emacs-session)
                      (car dsh-emacs--sessions))))
        (puthash "cache-child"
                 (list :cells
                       (list (cons 'catalog
                                   (dsh-protocol-subagent-cell--from-alist
                                    '((key . subagentCatalog) (seq . 1)
                                      (value . [((id . "cache-grandchild")
                                                 (label . "Grandchild")
                                                 (mode . "one-shot"))]))))))
                 dsh-emacs--subagent-catalogs)
        (check "cached-root-still-traverses-new-grandchild" 2)
        (ert-info ((format "%s" "session-row-cache-new-grandchild-direct-parent"))
          (should (equal (car (get-text-property
                               (dsh-emacs-session--row-pos 'dsh-emacs-session-id "cache-grandchild")
                               'dsh-emacs-subagent))
                         "cache-child")))
        (puthash "cache-root"
                 (plist-put (gethash "cache-root" dsh-emacs--subagent-catalogs)
                            :state 'error)
                 dsh-emacs--subagent-catalogs)
        (check "cached-root-still-renders-notice" 0)
        (ert-info ((format "%s" "session-row-cache-error-notice-visible"))
          (should (string-match-p "Cannot load subagents" (buffer-string))))
        (setq dsh-emacs-session--expanded-subagents nil)
        (check "collapse-updates-disclosure-and-prunes-descendants" 2)
        (ert-info ((format "%s" "session-row-cache-hidden-descendants-pruned"))
          (should (= (hash-table-count dsh-emacs-session--row-cache) 2)))))))

(ert-deftest dsh-emacs-test-session-row-publication ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (insert (propertize "same row\n" 'dsh-emacs-row-id "row"
                        'dsh-emacs-subagent 'stale))
    (setq dsh-emacs-session--row-cache (make-hash-table :test #'equal))
    (let ((target (current-buffer))
          (old-cache dsh-emacs-session--row-cache)
          (marker (copy-marker 3)))
      (unwind-protect
          (with-temp-buffer
            (insert (propertize "same row\n" 'dsh-emacs-row-id "row"
                                'dsh-emacs-workspace-id "new-workspace"))
            (setq dsh-emacs-session--row-cache
                  (make-hash-table :test #'equal))
            (let ((source (current-buffer))
                  (expected (buffer-string))
                  (new-cache dsh-emacs-session--row-cache))
              (with-current-buffer target
                ;; Identical text still needs fresh command metadata.  A
                ;; failed property update must leave the old cache published.
                (cl-letf (((symbol-function 'set-text-properties)
                           (lambda (&rest _) (error "Property update failed"))))
                  (should-error (dsh-emacs-session--update-rows source)
                                :type 'error))
                (should (eq dsh-emacs-session--row-cache old-cache))
                (dsh-emacs-session--update-rows source)
                (should (dsh-test-equal-text-p (buffer-string) expected))
                (should (eq dsh-emacs-session--row-cache new-cache))
                (should (= marker 3))
                (should (eq (marker-buffer marker) target)))))
        (set-marker marker nil)))))

(ert-deftest dsh-emacs-test-session-reorder-multibyte-rows-preserves-markers ()
  :tags '(dsh-unit)
  ;; Moving the last row across multibyte text used to enter the broken
  ;; non-adjacent transpose-regions path in Emacs 28 through 30 (bug#70122).
  (let ((rows (list (propertize "a:\n" 'dsh-emacs-row-id "a")
                    (propertize "b: ℓ₀\n" 'dsh-emacs-row-id "b")
                    (propertize "v: scaling\n" 'dsh-emacs-row-id "v"))))
    (with-temp-buffer
      (insert (apply #'concat rows))
      (let ((target (current-buffer))
            (first (copy-marker 1))
            (middle (copy-marker 7 t))
            (last (copy-marker 10)))
        (unwind-protect
            (with-temp-buffer
              (insert (nth 2 rows) (nth 0 rows) (nth 1 rows))
              (let ((source (current-buffer)))
                (with-current-buffer target
                  (dsh-emacs-session--update-rows source)
                  (should (equal (buffer-string) "v: scaling\na:\nb: ℓ₀\n"))
                  (should (= first 12))
                  (should (= middle 18))
                  (should (= last 1))
                  (should (eq (char-after middle) ?ℓ))
                  (should (equal (get-text-property first 'dsh-emacs-row-id) "a"))
                  (should (equal (get-text-property middle 'dsh-emacs-row-id) "b"))
                  (should (equal (get-text-property last 'dsh-emacs-row-id) "v")))))
          (dolist (marker (list first middle last))
            (set-marker marker nil)))))))

;; --- Concurrent session-list fetches settle on the newest response ---
(defun dsh-emacs-test--session-list-race (newest-first &optional latest-fails)
  "Run two overlapping `session/list' fetches and describe the settled state.
Request A starts first and returns only the \"old\" session; request B starts
second and returns both \"old\" and the newer \"new\" session.  NEWEST-FIRST
selects whether B's response callback runs before A's (the out-of-order
case) or after it.  LATEST-FAILS makes B's response an error.  The returned
plist carries the installed cache, how many workspace refreshes fired, the
leftover refresh depth, and the messages emitted, so a test can assert the
span balanced and failures were reported."
  (let ((callbacks nil)
        (messages nil)
        (workspace-refreshes 0)
        (dsh-emacs--sessions nil)
        (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
        (dsh-emacs--sessions-buffer nil)
        (dsh-emacs--host-refresh-depth 0)
        (dsh-emacs--host-refresh-frames nil)
        (dsh-emacs--session-list-fetch-generation 0)
        (old-snapshot (list (cons 'items
                                  (vector (list (cons 'sessionId "old")
                                                (cons 'updatedAt 1))))))
        (new-snapshot (list (cons 'items
                                  (vector (list (cons 'sessionId "new")
                                                (cons 'updatedAt 2))
                                          (list (cons 'sessionId "old")
                                                (cons 'updatedAt 1)))))))
    (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
               (lambda (_method _params callback)
                 (push callback callbacks)))
              ((symbol-function 'dsh-emacs-list-workspaces)
               (lambda ()
                 (setq workspace-refreshes (1+ workspace-refreshes))))
              ((symbol-function 'dsh-emacs-events--host-needed-p)
               (lambda (&optional _) t))
              ((symbol-function 'message)
               (lambda (format-string &rest args)
                 (push (apply #'format format-string args) messages))))
      (dsh-emacs-list-sessions--fetch)
      (dsh-emacs-list-sessions--fetch)
      (setq callbacks (nreverse callbacks))
      (let ((a-callback (nth 0 callbacks))
            (b-callback (nth 1 callbacks)))
        (if newest-first
            (progn
              (funcall b-callback (not latest-fails)
                       (if latest-fails nil new-snapshot))
              (funcall a-callback t old-snapshot))
          (funcall a-callback t old-snapshot)
          (funcall b-callback (not latest-fails)
                   (if latest-fails nil new-snapshot)))))
    (list :sessions dsh-emacs--sessions
          :workspace-refreshes workspace-refreshes
          :depth dsh-emacs--host-refresh-depth
          :messages (nreverse messages))))

(ert-deftest dsh-emacs-test-session-list-fetch-newest-wins-out-of-order ()
  :tags '(dsh-unit)
  (let ((result (dsh-emacs-test--session-list-race t)))
    (ert-info ((format "%s" "session-list-fetch-newest-wins-out-of-order"))
      ;; B's newer response landed first, then A's stale one; the stale
      ;; snapshot must not roll "new" back out of the cache.
      (should (equal '("new" "old")
                     (mapcar #'dsh-protocol-session-session-id
                             (plist-get result :sessions))))
      ;; Only the latest request may trigger the workspace refresh.
      (should (= 1 (plist-get result :workspace-refreshes)))
      (should (= 0 (plist-get result :depth))))))

(ert-deftest dsh-emacs-test-session-list-fetch-newest-wins-in-order ()
  :tags '(dsh-unit)
  (let ((result (dsh-emacs-test--session-list-race nil)))
    (ert-info ((format "%s" "session-list-fetch-newest-wins-in-order"))
      ;; A's superseded response arrives first: it must neither install nor
      ;; refresh workspaces, and B's snapshot is the one left in the cache.
      (should (equal '("new" "old")
                     (mapcar #'dsh-protocol-session-session-id
                             (plist-get result :sessions))))
      (should (= 1 (plist-get result :workspace-refreshes)))
      (should (= 0 (plist-get result :depth))))))

(ert-deftest dsh-emacs-test-session-list-fetch-latest-failure-keeps-cache ()
  :tags '(dsh-unit)
  (let ((result (dsh-emacs-test--session-list-race t t)))
    (ert-info ((format "%s" "session-list-fetch-latest-failure-keeps-cache"))
      ;; The latest request failed: report it, but leave the cache alone and
      ;; never let the superseded success that lands afterwards install.
      (should-not (plist-get result :sessions))
      (should (= 0 (plist-get result :workspace-refreshes)))
      (should (= 0 (plist-get result :depth)))
      (should (equal '("Failed to fetch session list: no response")
                     (plist-get result :messages))))))

;; --- Session cache index, session-list view and lookup hot paths ---

(ert-deftest dsh-emacs-test-session-index-is-persistent-across-lookups ()
  :tags '(dsh-unit)
  (let* ((items (dsh-emacs-test--session-items
                 (cl-loop for i below 50 collect
                          `((sessionId . ,(format "index-%d" i))))))
         (dsh-emacs--sessions items)
         (table (dsh-emacs--sessions-index))
         (accessor-calls 0))
    (ert-info ((format "%s" "session-index-persistent-table"))
      (should (eq table dsh-emacs--sessions-by-id))
      (should (eq table (dsh-emacs--sessions-index)))
      (should (= 50 (hash-table-count table))))
    (let ((original (symbol-function 'dsh-protocol-session-session-id)))
      (cl-letf (((symbol-function 'dsh-protocol-session-session-id)
                 (lambda (session)
                   (cl-incf accessor-calls)
                   (funcall original session))))
        (dotimes (i 500)
          (let ((n (mod (* i 7) 50)))
            (should (eq (dsh-emacs--chat-session-item (format "index-%d" n))
                        (nth n items)))))))
    (ert-info ((format "%s" "session-index-hit-does-not-scan-list"))
      (should (zerop accessor-calls)))))

(ert-deftest dsh-emacs-test-session-index-tracks-rebindings-lazily ()
  :tags '(dsh-unit)
  (let* ((outer (dsh-emacs-test--session-items
                 '(((sessionId . "outer-a")) ((sessionId . "outer-b")))))
         (inner (dsh-emacs-test--session-items '(((sessionId . "inner-a")))))
         (dsh-emacs--sessions outer))
    (should (eq (dsh-emacs--chat-session-item "outer-a") (nth 0 outer)))
    ;; A dynamically let-bound list is indexed for its extent and the outer
    ;; list is visible again after the binding unwinds.
    (let ((dsh-emacs--sessions inner))
      (should (eq (gethash "inner-a" (dsh-emacs--sessions-index)) (car inner)))
      (should-not (gethash "outer-a" dsh-emacs--sessions-by-id))
      (should (eq (dsh-emacs--chat-session-item "inner-a") (car inner)))
      (should-not (dsh-emacs--chat-session-item "outer-a"))
      (dsh-emacs--sessions-add
       (car (dsh-emacs-test--session-items '(((sessionId . "inner-b"))))))
      (should (eq (gethash "inner-b" dsh-emacs--sessions-by-id)
                  (dsh-emacs--chat-session-item "inner-b"))))
    (should (eq (gethash "outer-a" (dsh-emacs--sessions-index)) (nth 0 outer)))
    (should-not (gethash "inner-a" dsh-emacs--sessions-by-id))
    (should-not (gethash "inner-b" dsh-emacs--sessions-by-id))
    (should (eq (dsh-emacs--chat-session-item "outer-a") (nth 0 outer)))
    (should-not (dsh-emacs--chat-session-item "inner-a"))
    (should-not (dsh-emacs--chat-session-item "inner-b"))
    ;; Plain setq replacement must not leave the old index visible.
    (let ((replacement
           (dsh-emacs-test--session-items '(((sessionId . "replaced"))))))
      (setq dsh-emacs--sessions replacement)
      (should (eq (gethash "replaced" (dsh-emacs--sessions-index))
                  (car replacement)))
      (should-not (gethash "outer-a" dsh-emacs--sessions-by-id))
      (should (eq (dsh-emacs--chat-session-item "replaced") (car replacement)))
      (should-not (dsh-emacs--chat-session-item "outer-a")))
    ;; Replacing the head object in place (as row-cache tests and the render
    ;; report do) must return the new object, not the stale indexed one.
    (let ((copy (copy-dsh-protocol-session (car dsh-emacs--sessions))))
      (setcar dsh-emacs--sessions copy)
      (should (eq (dsh-emacs--chat-session-item "replaced") copy))
      (should (eq (gethash "replaced" dsh-emacs--sessions-by-id) copy)))))

(ert-deftest dsh-emacs-test-session-index-tracks-cache-mutations ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--sessions nil)
        (dsh-emacs--sessions-buffer (generate-new-buffer-name " *absent-index*"))
        (dsh-emacs--workspaces nil)
        (dsh-emacs--subagent-summary-request nil)
        (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal)))
    (dsh-emacs--apply-session-list
     '((items . [((sessionId . "alpha")) ((sessionId . "beta"))])))
    (should (eq (dsh-emacs--chat-session-item "alpha")
                (car dsh-emacs--sessions)))
    (should (eq (dsh-emacs--chat-session-item "beta")
                (cadr dsh-emacs--sessions)))
    ;; The parent-refresh merge updates rows in place and inserts new ones.
    (dsh-emacs--apply-session-list
     '((items . [((sessionId . "beta") (running . t))
                 ((sessionId . "gamma"))]))
     (make-hash-table :test 'equal))
    (should (dsh-protocol-session-running
             (dsh-emacs--chat-session-item "beta")))
    (should (eq (dsh-emacs--chat-session-item "gamma")
                (car dsh-emacs--sessions)))
    (should (equal (mapcar #'dsh-protocol-session-session-id dsh-emacs--sessions)
                   '("gamma" "alpha" "beta")))
    ;; A full directory replacement drops every id absent from the new list.
    (dsh-emacs--apply-session-list
     '((items . [((sessionId . "delta")) ((sessionId . "beta"))])))
    (should-not (dsh-emacs--chat-session-item "alpha"))
    (should-not (dsh-emacs--chat-session-item "gamma"))
    (should (eq (dsh-emacs--chat-session-item "delta")
                (car dsh-emacs--sessions)))
    ;; New-session placeholder insertion goes through the same index.
    (dsh-emacs--cache-new-session "epsilon")
    (should (eq (dsh-emacs--chat-session-item "epsilon")
                (car dsh-emacs--sessions)))
    ;; Promotion/reorder and removal keep list and lookup consistent.
    (dsh-emacs--sessions-promote (dsh-emacs--chat-session-item "delta"))
    (should (eq (car dsh-emacs--sessions)
                (dsh-emacs--chat-session-item "delta")))
    (should (equal (mapcar #'dsh-protocol-session-session-id dsh-emacs--sessions)
                   '("delta" "epsilon" "beta")))
    (dsh-emacs--sessions-remove "delta")
    (should-not (dsh-emacs--chat-session-item "delta"))
    (should (equal (mapcar #'dsh-protocol-session-session-id dsh-emacs--sessions)
                   '("epsilon" "beta")))
    (dsh-emacs--sessions-install nil)
    (should-not (dsh-emacs--chat-session-item "epsilon"))
    (should-not dsh-emacs--sessions)))

(ert-deftest dsh-emacs-test-session-index-tracks-live-session-events ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--sessions nil)
        (dsh-emacs--sessions-buffer (generate-new-buffer-name " *absent-live-index*"))
        (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
        (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
        (dsh-emacs--subagent-host-live nil)
        (dsh-emacs--subagent-summary-request nil)
        (dsh-emacs--connection-session-status 'ready)
        (dsh-emacs-events--readings nil))
    (dsh-emacs-events--host-session-added '((sessionId . "one") (updatedAt . 1)))
    (dsh-emacs-events--host-session-added '((sessionId . "two") (updatedAt . 2)))
    (should (eq (car dsh-emacs--sessions)
                (dsh-emacs--chat-session-item "two")))
    (should (eq (cadr dsh-emacs--sessions)
                (dsh-emacs--chat-session-item "one")))
    (dsh-emacs-events--host-session-status "one" t)
    (should (dsh-protocol-session-running (dsh-emacs--chat-session-item "one")))
    (dsh-emacs-events--host-session-activity "one" 99)
    (should (eq (car dsh-emacs--sessions)
                (dsh-emacs--chat-session-item "one")))
    (should (= 99 (dsh-protocol-session-updated-at
                   (dsh-emacs--chat-session-item "one"))))
    (should (eq (cadr dsh-emacs--sessions)
                (dsh-emacs--chat-session-item "two")))
    (dsh-emacs-events--host-session-removed "two")
    (should-not (dsh-emacs--chat-session-item "two"))
    (should (eq (car dsh-emacs--sessions)
                (dsh-emacs--chat-session-item "one")))
    (should (= 1 (length dsh-emacs--sessions)))))

(ert-deftest dsh-emacs-test-session-pin-image-cached-row-cache-first ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (let* ((dsh-emacs--sessions
            (dsh-emacs-test--session-items
             '(((sessionId . "p1") (updatedAt . 100))
               ((sessionId . "p2") (updatedAt . 99))
               ((sessionId . "p3") (updatedAt . 98)))))
           (dsh-emacs--workspaces nil)
           (dsh-emacs--archived-sessions nil)
           (dsh-emacs--pinned-sessions (make-hash-table :test 'equal))
           (dsh-emacs--current-session nil)
           (dsh-emacs-session-recents-limit 0)
           (dsh-emacs-session-pin-display 'both)
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (foreground "gray")
           (create-calls 0)
           (foregrounds nil))
      (puthash "p1" 0 dsh-emacs--pinned-sessions)
      (puthash "p2" 1 dsh-emacs--pinned-sessions)
      (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                ((symbol-function 'image-type-available-p)
                 (lambda (type) (eq type 'svg)))
                ((symbol-function 'face-foreground)
                 (lambda (&rest _) foreground))
                ((symbol-function 'create-image)
                 (lambda (file type data &rest props)
                   (cl-incf create-calls)
                   (push (plist-get props :foreground) foregrounds)
                   (list 'fake-image create-calls))))
        (dsh-emacs-session--render)
        ;; Both pinned rows share one cached image object per foreground.
        (should (= 1 create-calls))
        ;; Warm render: the row cache is hit, so the pin image is reused.
        (dsh-emacs-session--render)
        (should (= 1 create-calls))
        ;; Even with the image cache cold, a warm row-cache hit resolves its
        ;; logical inputs before building any image.
        (setq dsh-emacs-session--pin-image-cache nil)
        (dsh-emacs-session--render)
        (should (= 1 create-calls))
        ;; A foreground change is a new display input: both pinned rows
        ;; rebuild their layout but share one fresh image object.
        (setq foreground "blue")
        (dsh-emacs-session--render)
        (should (= 2 create-calls))
        (should (equal (nreverse foregrounds) '("gray" "blue")))
        (dsh-emacs-session--render)
        (should (= 2 create-calls))))))

(ert-deftest dsh-emacs-test-session-stale-row-properties-repaired ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (let* ((dsh-emacs--sessions
            (dsh-emacs-test--session-items
             '(((sessionId . "k1") (updatedAt . 100))
               ((sessionId . "k2") (updatedAt . 99)))))
           (dsh-emacs--workspaces nil)
           (dsh-emacs--archived-sessions nil)
           (dsh-emacs--pinned-sessions nil)
           (dsh-emacs--current-session nil)
           (dsh-emacs-session-recents-limit 0)
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal)))
      (dsh-emacs-session--render)
      (let ((row (dsh-emacs-session--row-pos 'dsh-emacs-session-id "k1")))
        (put-text-property row (+ row 2) 'dsh-emacs-subagent 'stale)
        (dsh-emacs-session--render)
        (should (null (get-text-property row 'dsh-emacs-subagent)))))))

(ert-deftest dsh-emacs-test-session-focus-locates-rows-through-index ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (let* ((a (dsh-emacs-test--session-items
               (cl-loop for i below 60 collect
                        `((sessionId . ,(format "a-%d" i))
                          (updatedAt . ,(* 1000 (+ 100 i)))))))
           (b (dsh-emacs-test--session-items
               (cl-loop for i below 60 collect
                        `((sessionId . ,(format "b-%d" i))
                          (updatedAt . ,(* 1000 (+ 200 i)))))))
           (dsh-emacs--sessions (append a b))
           (dsh-emacs--workspaces
            (list (dsh-protocol-workspace--from-alist
                   `((workspaceId . "wa") (title . "A") (path . "/a")
                     (sessionIds . ,(vconcat (mapcar #'dsh-protocol-session-session-id a)))))
                  (dsh-protocol-workspace--from-alist
                   `((workspaceId . "wb") (title . "B") (path . "/b")
                     (sessionIds . ,(vconcat (mapcar #'dsh-protocol-session-session-id b)))))))
           (dsh-emacs--archived-sessions nil)
           (dsh-emacs--pinned-sessions nil)
           (dsh-emacs--current-session nil)
           (dsh-emacs-session-recents-limit 0)
           (dsh-emacs-session-pin-display 'both)
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (row-pos-calls 0)
           (original (symbol-function 'dsh-emacs-session--row-pos)))
      (dsh-emacs-session--render)
      (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-session-id "b-30"))
      (dsh-emacs-session--render)
      ;; Folding B hides the focused row; focus falls back to the header that
      ;; survives nearest in row order.  Locating candidates must not rescan
      ;; the whole buffer once per candidate.
      (setq dsh-emacs-session--workspace-fold-overrides '(("wb" . t)))
      (cl-letf (((symbol-function 'dsh-emacs-session--row-pos)
                 (lambda (&rest args)
                   (cl-incf row-pos-calls)
                   (apply original args))))
        (dsh-emacs-session--render))
      (ert-info ((format "%s: row-pos calls=%d" "focus-collapse-uses-index" row-pos-calls))
        (should (<= row-pos-calls 1)))
      (should (null (dsh-emacs-session--row-pos 'dsh-emacs-session-id "b-30")))
      (should (equal (get-text-property (point) 'dsh-emacs-row-id) "wb"))
      ;; Archiving just the focused session in an expanded group lands on its
      ;; nearest surviving neighbor, still without repeated buffer scans.
      (setq dsh-emacs-session--workspace-fold-overrides nil)
      (dsh-emacs-session--render)
      (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-session-id "b-30"))
      (dsh-emacs-session--render)
      (let ((archived (make-hash-table :test 'equal)))
        (puthash "b-30" t archived)
        (setq dsh-emacs--archived-sessions archived
              row-pos-calls 0)
        (cl-letf (((symbol-function 'dsh-emacs-session--row-pos)
                   (lambda (&rest args)
                     (cl-incf row-pos-calls)
                     (apply original args))))
          (dsh-emacs-session--render))
        (ert-info ((format "%s: row-pos calls=%d" "focus-neighbor-uses-index" row-pos-calls))
          (should (<= row-pos-calls 1)))
        (should (equal (get-text-property (point) 'dsh-emacs-row-id) "b-29"))))))

(ert-deftest dsh-emacs-test-session-pin-image-retries-after-failure ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-session--pin-image-cache nil)
        (calls 0))
    (cl-letf (((symbol-function 'create-image)
               (lambda (&rest _)
                 (setq calls (1+ calls))
                 (when (> calls 1) (list 'fake-pin)))))
      (ert-info ((format "%s" "failed-pin-image-is-not-cached"))
        (should-not (dsh-emacs-session--pin-image "gray"))
        (should (equal (dsh-emacs-session--pin-image "gray") '(fake-pin)))
        (should (equal (dsh-emacs-session--pin-image "gray") '(fake-pin)))
        (should (= calls 2))
        (should (= 1 (hash-table-count dsh-emacs-session--pin-image-cache)))))))

(ert-deftest dsh-emacs-test-session-code-block-region-boundaries ()
  :tags '(dsh-unit)
  (let ((prop 'dsh-emacs-markdown-source-block-body))
    (with-temp-buffer
      (insert "head\n")
      (let ((r1-start (point)))
        (insert "alpha\nbeta\n")
        (put-text-property r1-start (point) prop t)
        (let ((r1 (cons r1-start (point))))
          (insert "gap\n")
          (let ((r2-start (point)))
            (insert "gamma\n")
            (put-text-property r2-start (point) prop t)
            (let ((r2 (cons r2-start (point))))
              (insert "tail\n")
              (dolist (pos (number-sequence (point-min) (point-max)))
                (let ((expected (cond
                                 ((and (<= (car r1) pos) (< pos (cdr r1))) r1)
                                 ((and (<= (car r2) pos) (< pos (cdr r2))) r2))))
                  (ert-info ((format "%s at %d" "code-block-region-boundary" pos))
                    (should (equal expected
                                   (dsh-emacs--code-block-region-at pos)))))))))))
    ;; Adjacent runs with distinct non-nil values stay separate regions.
    (with-temp-buffer
      (insert "xxaaaaYYbbbbzz")
      (put-text-property 3 7 prop t)
      (put-text-property 9 13 prop 'other)
      (dolist (pos (number-sequence (point-min) (point-max)))
        (let ((expected (cond ((and (<= 3 pos) (< pos 7)) (cons 3 7))
                              ((and (<= 9 pos) (< pos 13)) (cons 9 13)))))
          (ert-info ((format "%s at %d" "code-block-region-distinct-values" pos))
            (should (equal expected (dsh-emacs--code-block-region-at pos)))))))
    ;; A buffer with no tagged block never reports one, including at point-max.
    (with-temp-buffer
      (insert "plain transcript\n")
      (dolist (pos (number-sequence (point-min) (point-max)))
        (should (null (dsh-emacs--code-block-region-at pos)))))
    ;; A run ending at point-max includes the last character, not point-max.
    (with-temp-buffer
      (insert "whole block")
      (put-text-property (point-min) (point-max) prop t)
      (should (equal (cons (point-min) (point-max))
                     (dsh-emacs--code-block-region-at (point-min))))
      (should (equal (cons (point-min) (point-max))
                     (dsh-emacs--code-block-region-at (1- (point-max)))))
      (should (null (dsh-emacs--code-block-region-at (point-max)))))))

(ert-deftest dsh-emacs-test-session-code-block-region-probes-locally ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (let (last-region)
      (dotimes (i 120)
        (insert (format "prose %d\n" i))
        (let ((start (point)))
          (insert (format "(message %d)\n" i))
          (put-text-property start (point)
                             'dsh-emacs-markdown-source-block-body t)
          (when (= i 119)
            (setq last-region (cons start (point))))))
      (insert "tail prose\n")
      (let ((probes 0)
            (original (symbol-function 'get-text-property)))
        (cl-letf (((symbol-function 'get-text-property)
                   (lambda (&rest args)
                     (cl-incf probes)
                     (apply original args))))
          (should (equal last-region
                         (dsh-emacs--code-block-region-at
                          (+ (car last-region) 2)))))
        (ert-info ((format "%s: %d property probes" "code-block-lookup-is-local" probes))
          (should (<= probes 2)))))))

(ert-deftest dsh-emacs-test-session-switch-table-precomputes-candidates ()
  :tags '(dsh-unit)
  (let* ((vec (vconcat (cl-loop for i below 40 collect
                                (cons (format "Session %d title" i)
                                      (format "id-%d" i)))))
         (raw-empty (dsh-emacs--switch-candidates vec "" 10))
         (raw-full (dsh-emacs--switch-candidates vec "x" 10))
         (calls 0)
         (original (symbol-function 'dsh-emacs--switch-candidates)))
    (cl-letf (((symbol-function 'dsh-emacs--switch-candidates)
               (lambda (v string limit)
                 (cl-incf calls)
                 (funcall original v string limit))))
      (let ((table (dsh-emacs--switch-table vec 10)))
        (ert-info ((format "%s: %d candidate scans" "switch-table-precomputes" calls))
          (should (= 2 calls)))
        (should (equal (all-completions "" table) raw-empty))
        (should (equal (all-completions "Session" table) raw-full))
        (should (equal (all-completions "Session 1" table)
                       (cl-remove-if-not
                        (lambda (label) (string-prefix-p "Session 1" label))
                        raw-full)))
        (should (equal (all-completions "missing" table) nil))
        ;; Repeated keystrokes reuse the fixed universes: no fresh scans and
        ;; the same bounded/full answers.
        (dotimes (_ 5)
          (should (= 10 (length (all-completions "" table))))
          (should (= 40 (length (all-completions "Session" table)))))
        (ert-info ((format "%s: %d candidate scans" "switch-table-no-per-keypress-scan" calls))
          (should (= 2 calls)))))))


(ert-deftest dsh-emacs-test-session-activity-status-repaint-coalesced ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let* ((dsh-emacs--sessions-buffer (buffer-name))
           (dsh-emacs--sessions
            (dsh-emacs-test--session-items
             (cl-loop for i below 8 collect
                      `((sessionId . ,(format "c-%d" i))
                        (updatedAt . ,(* 1000 (+ 10 i)))))))
           (dsh-emacs--workspaces nil)
           (dsh-emacs--archived-sessions nil)
           (dsh-emacs--pinned-sessions nil)
           (dsh-emacs--current-session nil)
           (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (dsh-emacs--subagent-summary-request nil)
           (dsh-emacs--subagent-host-live nil)
           (dsh-emacs--connection-session-status 'ready)
           (dsh-emacs-events--readings nil)
           (dsh-emacs-events--defer-host-repaint nil)
           (dsh-emacs-events--host-repaint-timer nil)
           (dsh-emacs-events--host-repaint-pending-buffer nil)
           (dsh-emacs-events--host-repaint-pending-ids nil)
           (dsh-emacs-events--host-repaint-last nil)
           (dsh-emacs-events--host-repaint-interval 60)
           (dsh-emacs-session-recents-limit 0)
           (dsh-emacs-session-pin-display 'both)
           (renders 0)
           (refresh (symbol-function 'dsh-emacs-session--refresh-rows))
           batches
           (render (symbol-function 'dsh-emacs-session--render)))
      (unwind-protect
          (progn
            (dsh-emacs-session--render)
            (cl-letf (((symbol-function 'dsh-emacs-session--refresh-rows)
                       (lambda (ids)
                         (push (sort (copy-sequence ids) #'string<) batches)
                         (funcall refresh ids)))
                      ((symbol-function 'dsh-emacs-session--render)
                       (lambda ()
                         (cl-incf renders)
                         (funcall render))))
              ;; The first activity repaints immediately (leading edge).
              (dsh-emacs-events--host-session-activity "c-3" 50000)
              (ert-info ((format "%s" "activity-leading-edge-repaints"))
                (should (= 1 renders)))
              (should (eq (car dsh-emacs--sessions)
                          (dsh-emacs--chat-session-item "c-3")))
              ;; A second activity inside the window only arms one trailing
              ;; repaint; the cached row moves immediately but the buffer waits.
              (dsh-emacs-events--host-session-activity "c-5" 60000)
              (ert-info ((format "%s" "second-activity-coalesced"))
                (should (= 1 renders))
                (should (timerp dsh-emacs-events--host-repaint-timer)))
              (should (eq (car dsh-emacs--sessions)
                          (dsh-emacs--chat-session-item "c-5")))
              ;; Flushing the pending timer paints the latest state once.
              (dsh-emacs-events--host-repaint-flush)
              (ert-info ((format "%s" "trailing-flush-repaints-once"))
                (should (= 2 renders))
                (should-not dsh-emacs-events--host-repaint-timer))
              (should (equal (get-text-property
                              (dsh-emacs-session--first-row-pos t)
                              'dsh-emacs-session-id)
                             "c-5"))
              ;; Immediately after a flush, a new burst coalesces again.
              (dsh-emacs-events--host-session-activity "c-7" 70000)
              (ert-info ((format "%s" "post-flush-burst-coalesced"))
                (should (= 2 renders))
                (should (timerp dsh-emacs-events--host-repaint-timer)))
              ;; A non-coalescible repaint supersedes the pending timer and
              ;; immediately paints the newest cached state.
              (dsh-emacs-events--host-session-removed "c-0")
              (ert-info ((format "%s" "sync-repaint-supersedes-pending"))
                (should (= 3 renders))
                (should-not dsh-emacs-events--host-repaint-timer))
              (should-not (dsh-emacs-session--row-pos
                           'dsh-emacs-session-id "c-0"))
              (should (equal (get-text-property
                              (dsh-emacs-session--first-row-pos t)
                              'dsh-emacs-session-id)
                             "c-7"))
              ;; Status events coalesce the same way: the first paints, the
              ;; next within the window arms a trailing repaint only.
              (setq renders 0)
              (dsh-emacs-events--host-session-status "c-1" t)
              (ert-info ((format "%s" "status-leading-edge-repaints"))
                (should (zerop renders))
                (should (equal batches '(("c-1")))))
              (should (dsh-protocol-session-running
                       (dsh-emacs--chat-session-item "c-1")))
              (dsh-emacs-events--host-session-status "c-2" t)
              (ert-info ((format "%s" "second-status-coalesced"))
                (should (equal batches '(("c-1"))))
                (should (timerp dsh-emacs-events--host-repaint-timer)))
              (should (dsh-protocol-session-running
                       (dsh-emacs--chat-session-item "c-2")))
              (dsh-emacs-events--host-session-status "c-3" t)
              (dsh-emacs-events--host-session-status "c-2" nil)
              (dsh-emacs-events--host-repaint-flush)
              (should (equal batches '(("c-2" "c-3") ("c-1"))))
              ;; An immediate title inherits pending status changes.
              (dsh-emacs-events--host-session-status "c-2" t)
              (dsh-emacs-events--host-session-status "c-3" nil)
              (dsh-emacs-events--host-item
               nil '((type . "projection") (sessionId . "c-4")
                     (changes . [((key . "title") (val . "Renamed"))])))
              (should (equal (car batches) '("c-2" "c-3" "c-4")))
              (should-not dsh-emacs-events--host-repaint-timer)
              (should (zerop renders))
              ;; A pending reorder takes precedence over a row change.
              (dsh-emacs-events--host-session-status "c-1" nil)
              (dsh-emacs-events--host-session-activity "c-2" 80000)
              (dsh-emacs-events--host-item
               nil '((type . "projection") (sessionId . "c-5")
                     (changes . [((key . "title") (val . "Changed"))])))
              (should (= 1 renders))
              (should (equal (get-text-property
                              (dsh-emacs-session--first-row-pos t)
                              'dsh-emacs-session-id)
                             "c-2"))
              (dsh-emacs-events--host-session-status "c-1" t)
              (dsh-emacs-events--host-session-status "c-2" nil)
              (should (timerp dsh-emacs-events--host-repaint-timer))
              ;; Disconnect cancels the pending timer instead of firing a
              ;; stale repaint later.
              (dsh-emacs-events-host-disconnect)
              (ert-info ((format "%s" "disconnect-cancels-pending-repaint"))
                (should-not dsh-emacs-events--host-repaint-timer)
                (should-not dsh-emacs-events--host-repaint-pending-buffer)
                (should-not dsh-emacs-events--host-repaint-pending-ids)
                (should (= 1 renders))))
        (when (fboundp 'dsh-emacs-events--host-repaint-cancel)
          (dsh-emacs-events--host-repaint-cancel)))))))


(ert-deftest dsh-emacs-test-session-slow-repaint-keeps-followup-coalesced ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let* ((dsh-emacs--sessions-buffer (buffer-name))
           (dsh-emacs--sessions
            (dsh-emacs-test--session-items
             '(((sessionId . "t-0") (updatedAt . 100))
               ((sessionId . "t-1") (updatedAt . 200)))))
           (dsh-emacs--workspaces nil)
           (dsh-emacs--archived-sessions nil)
           (dsh-emacs--pinned-sessions nil)
           (dsh-emacs--current-session nil)
           (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (dsh-emacs--subagent-summary-request nil)
           (dsh-emacs--subagent-host-live nil)
           (dsh-emacs--connection-session-status 'ready)
           (dsh-emacs-events--readings nil)
           (dsh-emacs-events--defer-host-repaint nil)
           (dsh-emacs-events--host-repaint-timer nil)
           (dsh-emacs-events--host-repaint-pending-buffer nil)
           (dsh-emacs-events--host-repaint-last nil)
           (dsh-emacs-events--host-repaint-interval 1.0)
           (dsh-emacs-session-recents-limit 0)
           (now 100.0)
           (renders 0)
           (render (symbol-function 'dsh-emacs-session--render)))
      (unwind-protect
          (progn
            (dsh-emacs-session--render)
            (cl-letf (((symbol-function 'float-time) (lambda () now))
                      ((symbol-function 'dsh-emacs-session--render)
                       (lambda ()
                         (cl-incf renders)
                         (funcall render)
                         ;; A paint slower than the window must not absorb
                         ;; the coalescing window for the next update.
                         (setq now (+ now 2.0)))))
              (dsh-emacs-events--host-session-activity "t-1" 30000)
              (should (= 1 renders))
              (dsh-emacs-events--host-session-activity "t-0" 40000)
              (should (= 1 renders))
              (should (timerp dsh-emacs-events--host-repaint-timer))))
        (when (fboundp 'dsh-emacs-events--host-repaint-cancel)
          (dsh-emacs-events--host-repaint-cancel))))))

(ert-deftest dsh-emacs-test-session-coalesced-repaint-timer-fires ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let* ((dsh-emacs--sessions-buffer (buffer-name))
           (dsh-emacs--sessions
            (dsh-emacs-test--session-items
             '(((sessionId . "t-0") (updatedAt . 100))
               ((sessionId . "t-1") (updatedAt . 200)))))
           (dsh-emacs--workspaces nil)
           (dsh-emacs--archived-sessions nil)
           (dsh-emacs--pinned-sessions nil)
           (dsh-emacs--current-session nil)
           (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (dsh-emacs--subagent-summary-request nil)
           (dsh-emacs--subagent-host-live nil)
           (dsh-emacs--connection-session-status 'ready)
           (dsh-emacs-events--readings nil)
           (dsh-emacs-events--defer-host-repaint nil)
           (dsh-emacs-events--host-repaint-timer nil)
           (dsh-emacs-events--host-repaint-pending-buffer nil)
           (dsh-emacs-events--host-repaint-last nil)
           (dsh-emacs-session-recents-limit 0)
           (renders 0)
           (render (symbol-function 'dsh-emacs-session--render)))
      (unwind-protect
          (progn
            (dsh-emacs-session--render)
            (cl-letf (((symbol-function 'dsh-emacs-session--render)
                       (lambda ()
                         (cl-incf renders)
                         (funcall render))))
              (dsh-emacs-events--host-session-activity "t-1" 30000)
              (dsh-emacs-events--host-session-activity "t-0" 40000)
              (should (= 1 renders))
              (should (timerp dsh-emacs-events--host-repaint-timer))
              ;; Wait for the real timer to clear its pending state.  A
              ;; single sit-for can return before Emacs dispatches it.
              (let ((deadline (+ (float-time) 1)))
                (while (and dsh-emacs-events--host-repaint-timer
                            (< (float-time) deadline))
                  (accept-process-output nil 0.01)))
              (ert-info ((format "%s: renders=%d" "timer-repaint-fires-once" renders))
                (should (= 2 renders))
                (should-not dsh-emacs-events--host-repaint-timer)
                (should-not dsh-emacs-events--host-repaint-pending-buffer))
              (should (equal (get-text-property
                              (dsh-emacs-session--first-row-pos t)
                              'dsh-emacs-session-id)
                             "t-0")))
        (when (fboundp 'dsh-emacs-events--host-repaint-cancel)
          (dsh-emacs-events--host-repaint-cancel)))))))

(ert-deftest dsh-emacs-test-session-mode-change-cancels-list-timers ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (let ((dsh-emacs-session-auto-refresh-interval 60)
          (dsh-emacs--sessions-buffer (buffer-name))
          (dsh-emacs--sessions nil)
          (dsh-emacs--connection-session-status 'ready)
          (dsh-emacs-events--host-repaint-timer nil)
          (dsh-emacs-events--host-repaint-pending-buffer nil)
          (dsh-emacs-events--host-repaint-last nil)
          refresh repaint)
      (cl-letf (((symbol-function 'dsh-emacs-events-host-connect) #'ignore)
                ((symbol-function 'dsh-emacs-events-host-disconnect) #'ignore))
        (unwind-protect
            (progn
              (dsh-emacs-session-mode)
              (setq refresh dsh-emacs-session--auto-refresh-timer
                    dsh-emacs-events--host-repaint-last (float-time))
              (dsh-emacs-events--host-repaint t)
              (setq repaint dsh-emacs-events--host-repaint-timer)
              (should (memq refresh timer-list))
              (should (memq repaint timer-list))
              (fundamental-mode)
              (should-not (memq refresh timer-list))
              (should-not (memq repaint timer-list))
              (should-not dsh-emacs-events--host-repaint-pending-buffer)
              ;; Later status updates and creation callbacks still see the
              ;; same buffer name, but the list no longer owns its contents.
              (let ((inhibit-read-only t))
                (erase-buffer)
                (insert "scratch"))
              (setq dsh-emacs-events--host-repaint-last (float-time))
              (dsh-emacs-events--host-repaint t)
              (should-not dsh-emacs-events--host-repaint-timer)
              (dsh-emacs--cache-new-session "late")
              (should (dsh-emacs--chat-session-item "late"))
              (should (equal (buffer-string) "scratch")))
          (when refresh (cancel-timer refresh))
          (dsh-emacs-events--host-repaint-cancel))))))

(ert-deftest dsh-emacs-test-session-mode-change-releases-host-ownership ()
  :tags '(dsh-unit)
  (dolist (keep-chat '(nil t))
    (let ((dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs--connection-status 'initial)
          (dsh-emacs--connection-attempt nil)
          (dsh-emacs--approval-queue nil)
          (disconnects 0))
      (when keep-chat (puthash "other" (current-buffer) dsh-emacs--chat-buffers))
      (with-temp-buffer
        (let ((dsh-emacs--sessions-buffer (buffer-name)))
          (cl-letf (((symbol-function 'dsh-emacs-events-host-connect) #'ignore)
                    ((symbol-function 'dsh-emacs-events-host-disconnect)
                     (lambda () (cl-incf disconnects)))
                    ((symbol-function 'dsh-emacs-session--render) #'ignore))
            (dsh-emacs-session-mode)
            (should (dsh-emacs-events--host-needed-p))
            (fundamental-mode)
            (should (= disconnects (if keep-chat 0 1)))
            (clrhash dsh-emacs--chat-buffers)
            (should-not (dsh-emacs-events--host-needed-p))))))))

(ert-deftest dsh-emacs-test-session-dead-list-has-no-owner-or-repaint ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--sessions-buffer (generate-new-buffer " *dsh-stale-list*"))
        (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
        (dsh-emacs--connection-status 'initial)
        (dsh-emacs--connection-attempt nil)
        (dsh-emacs--approval-queue nil))
    (kill-buffer dsh-emacs--sessions-buffer)
    (should-not (dsh-emacs-events--host-needed-p))
    (should-not (dsh-emacs-events--host-repaint t))))

(ert-deftest dsh-emacs-test-session-kill-buffer-cancels-pending-repaint ()
  :tags '(dsh-unit)
  (let* ((name (generate-new-buffer-name " *dsh-coalesce-kill*"))
         (buffer (get-buffer-create name))
         (dsh-emacs--sessions-buffer name)
         (dsh-emacs--sessions
          (dsh-emacs-test--session-items
           '(((sessionId . "k-0") (updatedAt . 100))
             ((sessionId . "k-1") (updatedAt . 200)))))
         (dsh-emacs--workspaces nil)
         (dsh-emacs--archived-sessions nil)
         (dsh-emacs--pinned-sessions nil)
         (dsh-emacs--current-session nil)
         (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
         (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
         (dsh-emacs--subagent-summary-request nil)
         (dsh-emacs--subagent-host-live nil)
         (dsh-emacs--connection-session-status 'ready)
         (dsh-emacs-events--readings nil)
         (dsh-emacs-events--defer-host-repaint nil)
         (dsh-emacs-events--host-repaint-timer nil)
         (dsh-emacs-events--host-repaint-pending-buffer nil)
         (dsh-emacs-events--host-repaint-last nil)
         (dsh-emacs-session-recents-limit 0)
         (dsh-emacs-session-pin-display 'both))
    (unwind-protect
        (save-window-excursion
          (set-window-buffer (selected-window) buffer)
          (cl-letf (((symbol-function 'dsh-emacs-events-host-connect) #'ignore)
                    ((symbol-function 'dsh-emacs-events--host-maybe-disconnect)
                     #'ignore))
            (with-current-buffer buffer
              (dsh-emacs-session-mode)
              (dsh-emacs-events--host-session-activity "k-1" 30000)
              (dsh-emacs-events--host-session-activity "k-0" 40000)
              (should (timerp dsh-emacs-events--host-repaint-timer))
              (should (eq dsh-emacs-events--host-repaint-pending-buffer
                          buffer)))
            (kill-buffer buffer)
            (ert-info ((format "%s" "kill-cancels-pending-repaint"))
              (should-not dsh-emacs-events--host-repaint-timer)
              (should-not dsh-emacs-events--host-repaint-pending-buffer))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (when (fboundp 'dsh-emacs-events--host-repaint-cancel)
        (dsh-emacs-events--host-repaint-cancel)))))


(ert-deftest dsh-emacs-test-session-hidden-updates-paint-on-return ()
  :tags '(dsh-unit)
  (save-window-excursion
    (with-temp-buffer
      (setq major-mode 'dsh-emacs-session-mode)
      (let* ((dsh-emacs--sessions-buffer (buffer-name))
             (dsh-emacs--sessions
              (dsh-emacs-test--session-items
               '(((sessionId . "s") (projections (values (title . "Before")))))))
             (dsh-emacs--workspaces nil)
             (dsh-emacs-session-recents-limit 0)
             (dsh-emacs-events--host-repaint-last nil)
             (dsh-emacs-events--host-repaint-timer nil)
             (dsh-emacs-events--host-repaint-pending-buffer nil)
             (render (symbol-function 'dsh-emacs-session--render))
             (paints 0))
        (dsh-emacs-session--render)
        (should (string-match-p "Before" (buffer-string)))
        (cl-letf (((symbol-function 'dsh-emacs-session--render)
                   (lambda (&rest args)
                     (cl-incf paints)
                     (apply render args))))
          (dolist (title '("Intermediate" "Latest"))
            (dsh-emacs-events--host-item
             nil `((type . "projection") (sessionId . "s")
                   (changes . [((key . "title") (val . ,title))]))))
          (should (equal "Latest" (dsh-protocol-session-title-value
                                   (car dsh-emacs--sessions))))
          (should (zerop paints))
          (should-not dsh-emacs-events--host-repaint-timer)
          ;; Returning via a regular buffer switch bypasses the list command.
          (set-window-buffer (selected-window) (current-buffer))
          (dotimes (_ 2)
            (run-hook-with-args 'pre-redisplay-functions (selected-window)))
          (should (= paints 1))
          (should (string-match-p "Latest" (buffer-string)))
          (should-not (string-match-p "Before" (buffer-string))))))))

(ert-deftest dsh-emacs-test-session-hidden-trailing-paint-waits-for-display ()
  :tags '(dsh-unit)
  (let ((other (window-buffer)))
    (dsh-test--with-displayed-buffer
      (setq major-mode 'dsh-emacs-session-mode)
      (let ((dsh-emacs--sessions-buffer (buffer-name))
            (dsh-emacs--sessions
             (dsh-emacs-test--session-items '(((sessionId . "a")))))
            (dsh-emacs-events--host-repaint-interval 60)
            (dsh-emacs-events--host-repaint-last (float-time))
            (dsh-emacs-events--host-repaint-timer nil)
            (dsh-emacs-events--host-repaint-pending-buffer nil))
        (unwind-protect
            (progn
              (dsh-emacs-events--host-repaint t)
              (should (timerp dsh-emacs-events--host-repaint-timer))
              (set-window-buffer (selected-window) other)
              (dsh-emacs-events--host-repaint-flush)
              (should-not dsh-emacs-events--host-repaint-timer)
              (should (zerop (buffer-size)))
              (set-window-buffer (selected-window) (current-buffer))
              ;; A command can arrive before the next redisplay.
              (run-hooks 'pre-command-hook)
              (should (dsh-emacs-session--row-pos 'dsh-emacs-session-id "a"))
              (let ((tick (buffer-modified-tick)))
                (run-hook-with-args 'pre-redisplay-functions (selected-window))
                (should (= tick (buffer-modified-tick)))))
          (dsh-emacs-events--host-repaint-cancel))))))

(ert-deftest dsh-emacs-test-session-incremental-title-occurrences ()
  :tags '(dsh-unit)
  (dolist (shortcut '(:recents :pinned))
    (dsh-test--with-displayed-buffer
      (setq major-mode 'dsh-emacs-session-mode)
      (let* ((dsh-emacs--sessions-buffer (buffer-name))
             (dsh-emacs--sessions
              (dsh-emacs-test--session-items
               '(((sessionId . "one") (updatedAt . 200))
                 ((sessionId . "two") (updatedAt . 100)))))
             (dsh-emacs--workspaces
              (list (dsh-protocol-workspace--from-alist
                     '((workspaceId . "ws") (title . "目录")
                       (sessionIds . ["one" "two"])))))
             (dsh-emacs-session-recents-limit 1)
             (dsh-emacs--pinned-sessions (make-hash-table :test #'equal))
             (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
             (dsh-emacs-session-pin-display 'both)
             (visit (symbol-function 'dsh-emacs-session--render-session))
             (other (split-window-below))
             visits)
        (when (eq shortcut :pinned)
          (puthash "one" 1 dsh-emacs--pinned-sessions))
        (dsh-emacs-session--render)
        (goto-char (dsh-emacs-session--row-pos 'dsh-emacs-row-id
                                               (list shortcut "one")))
        (set-window-point other (dsh-emacs-session--row-pos 'dsh-emacs-row-id "two"))
        (let ((departure (copy-marker (window-point other) t))
              (unchanged (gethash "two" dsh-emacs-session--row-cache)))
          (cl-letf (((symbol-function 'dsh-emacs-session--render-session)
                     (lambda (session &rest args)
                       (push (dsh-protocol-session-session-id session) visits)
                       (apply visit session args))))
            (dsh-emacs-events--host-item
             nil '((type . "projection") (sessionId . "one")
                   (changes . [((key . "title") (val . "First"))
                               ((key . "title") (val . "新的标题"))]))))
          (should (equal visits '("one" "one")))
          (should (eq unchanged (gethash "two" dsh-emacs-session--row-cache)))
          (should (equal (get-text-property (point) 'dsh-emacs-row-id)
                         (list shortcut "one")))
          (should (equal (get-text-property departure 'dsh-emacs-session-id) "two"))
          (should (= departure (window-point other)))
          (should (= 2 (how-many "新的标题" (point-min) (point-max))))
          (let ((actual (buffer-string)))
            (setq dsh-emacs-session--row-cache nil)
            (dsh-emacs-session--render)
            (should (dsh-test-equal-text-p actual (buffer-string)))))))))

(ert-deftest dsh-emacs-test-session-incremental-child-status ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let* ((dsh-emacs--sessions-buffer (buffer-name))
           (dsh-emacs--sessions
            (dsh-emacs-test--session-items
             '(((sessionId . "root") (updatedAt . 200))
               ((sessionId . "kid") (origin . "subagent"))
               ((sessionId . "other") (updatedAt . 100)))))
           (dsh-emacs--workspaces nil)
           (dsh-emacs-session-recents-limit 1)
           (dsh-emacs--subagent-catalogs (make-hash-table :test #'equal))
           (dsh-emacs--subagent-host-live t)
           (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
           (dsh-emacs-events--host-repaint-interval 0)
           (dsh-emacs-events--host-repaint-last nil)
           (visit (symbol-function 'dsh-emacs-session--render-session)))
      (puthash "root" (list :cells
                            (list (cons 'catalog
                                        (dsh-protocol-subagent-cell--from-alist
                                         '((key . "subagentCatalog") (seq . 1)
                                           (value . [((id . "kid"))]))))))
               dsh-emacs--subagent-catalogs)
      (dolist (expanded '(nil ("root")))
        (setq dsh-emacs-session--expanded-subagents expanded)
        (dsh-emacs-session--render)
        ;; Activity timestamps never change child order or detail.
        (let ((tick (buffer-modified-tick))
              (time (if expanded 300 200)))
          (dsh-emacs-events--host-session-activity "kid" time)
          (should (= (dsh-protocol-session-updated-at
                      (dsh-emacs--chat-session-item "kid")) time))
          (should (= tick (buffer-modified-tick))))
        (let (visits)
          (cl-letf (((symbol-function 'dsh-emacs-session--render-session)
                     (lambda (session &rest args)
                       (push (dsh-protocol-session-session-id session) visits)
                       (apply visit session args))))
            (dsh-emacs-events--host-session-status "kid" (null expanded)))
          (should (= 2 (cl-count "root" visits :test #'equal)))
          (should (= (if expanded 2 0) (cl-count "kid" visits :test #'equal)))
          (should-not (member "other" visits)))
        (let ((actual (buffer-string)))
          (setq dsh-emacs-session--row-cache nil)
          (dsh-emacs-session--render)
          (should (dsh-test-equal-text-p actual (buffer-string)))))
      ;; A normal root has no origin.  Do not search every child catalog
      ;; to process its own status, or rebuild its expanded descendants.
      (let (visits)
        (cl-letf (((symbol-function 'dsh-emacs-subagent--catalog-owner)
                   (lambda (_) (ert-fail "Unnecessary catalog search")))
                  ((symbol-function 'dsh-emacs-session--render-session)
                   (lambda (session &rest args)
                     (push (dsh-protocol-session-session-id session) visits)
                     (apply visit session args))))
          (dsh-emacs-events--host-session-status "root" t))
        (should (equal visits '("root" "root")))))))

(ert-deftest dsh-emacs-test-session-incremental-membership-and-repair ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let ((dsh-emacs--sessions-buffer (buffer-name))
          (dsh-emacs--sessions
           (dsh-emacs-test--session-items
            '(((sessionId . "draft") (blank . t) (updatedAt . 200))
              ((sessionId . "chat") (updatedAt . 100)))))
          (dsh-emacs--current-session "chat")
          (dsh-emacs--workspaces nil)
          (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs-session-recents-limit 1))
      (dsh-emacs-session--render)
      (should-not (dsh-emacs-session--row-pos 'dsh-emacs-session-id "draft"))
      ;; Changing chats can expose or hide a blank session between paints.
      (setq dsh-emacs--current-session "draft")
      (dsh-emacs-events--host-repaint nil '("chat"))
      (should (dsh-emacs-session--row-pos 'dsh-emacs-row-id '(:recents "draft")))
      (setq dsh-emacs--current-session "chat")
      (dsh-emacs-events--host-repaint nil '("chat"))
      (should-not (dsh-emacs-session--row-pos 'dsh-emacs-session-id "draft"))
      ;; A first title also changes membership.
      (dsh-emacs-events--host-item
       nil '((type . "projection") (sessionId . "draft")
             (changes . [((key . "title") (val . "First\nTitle"))])))
      (should (= 2 (how-many "First Title" (point-min) (point-max))))
      (dsh-emacs-events--host-item
       nil '((type . "projection") (sessionId . "draft")
             (changes . [((key . "title") (val . "Published"))])))
      (should (= 2 (how-many "Published" (point-min) (point-max))))
      (should (zerop (how-many "Title" (point-min) (point-max))))
      ;; A stale property outside the requested row forces repair.
      (let ((pos (dsh-emacs-session--row-pos 'dsh-emacs-row-id "draft")))
        (put-text-property pos (1+ pos) 'dsh-emacs-session-id "stale")
        (dsh-emacs-events--host-repaint nil '("chat"))
        (should (equal "draft" (get-text-property pos 'dsh-emacs-session-id)))))))

(ert-deftest dsh-emacs-test-session-local-archive-invalidates-rows ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let ((dsh-emacs--sessions-buffer (buffer-name))
          (dsh-emacs--sessions
           (dsh-emacs-test--session-items
            '(((sessionId . "arch") (updatedAt . 200))
              ((sessionId . "other") (updatedAt . 100)))))
          (dsh-emacs--sessions-by-id nil)
          (dsh-emacs--sessions-by-id-state nil)
          (dsh-emacs--host-refresh-depth 0)
          (dsh-emacs-workspaces-collapsed-by-default nil)
          (dsh-emacs--workspaces nil)
          (dsh-emacs--archived-sessions nil)
          (dsh-emacs--current-session nil)
          (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs--pinned-sessions (make-hash-table :test #'equal))
          (dsh-emacs-session-recents-limit 0)
          (dsh-emacs-events--host-repaint-last nil)
          (dsh-emacs-events--host-repaint-timer nil)
          (dsh-emacs-events--host-repaint-pending-buffer nil)
          (dsh-emacs-events--host-repaint-pending-ids nil)
          reply)
      (dsh-emacs-session--render)
      (should (dsh-emacs-session--row-pos 'dsh-emacs-session-id "arch"))
      (cl-letf (((symbol-function 'dsh-emacs-subagent-require) #'ignore)
                ((symbol-function 'dsh-emacs-server-ensure) #'ignore)
                ((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method _args callback)
                   (should (equal method "workspace/archiveSession"))
                   (setq reply callback)))
                ((symbol-function 'dsh-emacs-list-sessions) #'ignore))
        (dsh-emacs-archive-session "arch")
        (should reply)
        (funcall reply t '((archivedSessionIds . ["arch"]))))
      (should-not (dsh-emacs-session--row-pos 'dsh-emacs-session-id "arch"))
      ;; A later targeted update must not preserve the locally hidden row.
      (dsh-emacs-events--host-item
       nil '((type . "projection") (sessionId . "other")
             (changes . [((key . "title") (val . "Other renamed"))])))
      (should-not (dsh-emacs-session--row-pos 'dsh-emacs-session-id "arch"))
      (should (dsh-emacs-session--row-pos 'dsh-emacs-session-id "other"))
      (should (string-match-p "Other renamed" (buffer-string))))))

(ert-deftest dsh-emacs-test-session-local-workspace-order-invalidates-rows ()
  :tags '(dsh-unit)
  (dsh-test--with-displayed-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let ((dsh-emacs--sessions-buffer (buffer-name))
          (dsh-emacs--sessions
           (dsh-emacs-test--session-items
            '(((sessionId . "a") (updatedAt . 200))
              ((sessionId . "b") (updatedAt . 100)))))
          (dsh-emacs--workspaces
           (list (dsh-protocol-workspace--from-alist
                  '((workspaceId . "w-a") (title . "WS A")
                    (path . "/tmp/dsh-a") (sessionIds . ["a"])))
                 (dsh-protocol-workspace--from-alist
                  '((workspaceId . "w-b") (title . "WS B")
                    (path . "/tmp/dsh-b") (sessionIds . ["b"])))))
          (dsh-emacs--sessions-by-id nil)
          (dsh-emacs--sessions-by-id-state nil)
          (dsh-emacs--host-refresh-depth 0)
          (dsh-emacs-workspaces-collapsed-by-default nil)
          (dsh-emacs--archived-sessions nil)
          (dsh-emacs--current-session nil)
          (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs--pinned-sessions (make-hash-table :test #'equal))
          (dsh-emacs-session--filter-ws-id nil)
          (dsh-emacs-session--filter-ws-title nil)
          (dsh-emacs-session-recents-limit 0)
          (dsh-emacs-events--host-repaint-last nil)
          (dsh-emacs-events--host-repaint-timer nil)
          (dsh-emacs-events--host-repaint-pending-buffer nil)
          (dsh-emacs-events--host-repaint-pending-ids nil)
          reply)
      (dsh-emacs-session--render)
      (let ((text (buffer-string)))
        (should (and (string-match-p "WS A" text)
                     (string-match-p "WS B" text)
                     (< (string-match-p "WS A" text)
                        (string-match-p "WS B" text)))))
      (cl-letf (((symbol-function 'dsh-emacs-server-ensure) #'ignore)
                ((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method _args callback)
                   (should (equal method "workspace/insertBefore"))
                   (setq reply callback)))
                ((symbol-function 'dsh-emacs-list-workspaces) #'ignore))
        (dsh-emacs-move-workspace "w-b" "w-a")
        (should reply)
        (funcall reply t '((workspaceIds . ["w-b" "w-a"]))))
      (let ((text (buffer-string)))
        (should (< (string-match-p "WS B" text)
                   (string-match-p "WS A" text))))
      ;; The local order must survive an unrelated targeted row refresh.
      (dsh-emacs-events--host-item
       nil '((type . "projection") (sessionId . "b")
             (changes . [((key . "title") (val . "Beta renamed"))])))
      (let ((text (buffer-string)))
        (should (string-match-p "Beta renamed" text))
        (should (< (string-match-p "WS B" text)
                   (string-match-p "WS A" text)))))))

(provide 'dsh-test-session)
;;; dsh-test-session.el ends here
