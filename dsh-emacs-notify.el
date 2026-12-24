;;; dsh-emacs-notify.el --- Desktop notifications for dsh-emacs -*- lexical-binding: t; -*-

;; Copyright (C) 2025, 2026 vritser
;; Author: vritser
;; Version: 0.8.0
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:
;; Turn completion, questions, approvals and Plan reviews share one visibility
;; check and the same desktop backends.  The coordinator validates the action
;; and chooses how to reopen the session when a notification is clicked.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'dsh-emacs-server)
(require 'dsh-emacs-directory)

(declare-function dsh-emacs-notify--open "dsh-emacs"
                  (session-id instance generation &optional endpoint-key))
(declare-function notifications-notify "notifications" (&rest params))
(declare-function ns-do-applescript "ns-win" (script))
(declare-function w32-notification-notify "w32fns.c" (&rest params))

(defcustom dsh-emacs-enable-notifications t
  "Notify on completion, failure or an interaction that needs attention.
Stopped runs stay silent.  Notifications appear only while the chat is
not visible on a focused frame."
  :type 'boolean
  :group 'dsh-emacs-render)

(defun dsh-emacs-notify--visible-p (&optional buffer)
  "Return non-nil when BUFFER (default current) is visible on a focused frame."
  (cl-some (lambda (window)
             (eq t (frame-focus-state (window-frame window))))
           (get-buffer-window-list (or buffer (current-buffer)) nil t)))

(defun dsh-emacs-notify--server-p ()
  "Return non-nil when this Emacs is serving emacsclient."
  (and (boundp 'server-process)
       (processp server-process)
       (process-live-p server-process)))

(defun dsh-emacs-notify--post (session-id body &optional buffer)
  "Post BODY for SESSION-ID unless its chat is already visible.
Check the visibility of BUFFER, which defaults to the current buffer.
A click reopens that chat through D-Bus on GNU/Linux or through
`terminal-notifier' plus a running emacsclient server on macOS."
  (when (and dsh-emacs-enable-notifications
             (not (dsh-emacs-notify--visible-p buffer)))
    (let* ((owner (dsh-emacs--server-capture-owner))
           (instance dsh-emacs--connection-instance)
           (generation (car owner))
           (endpoint-key (secure-hash 'sha256 (cdr owner)))
           (session (and (stringp session-id)
                         (not (string-empty-p session-id))
                         session-id))
           (title (or (and session (dsh-emacs--chat-title session))
                      (buffer-name (or buffer (current-buffer)))))
           notifier client)
      (setq title (replace-regexp-in-string "[[:cntrl:]]" " " title)
            body (replace-regexp-in-string "[[:cntrl:]]" " " body))
      (condition-case err
          (cond
           ((fboundp 'w32-notification-notify)
            (w32-notification-notify :title title :body body))
           ((and session
                 (eq system-type 'darwin)
                 (dsh-emacs-notify--server-p)
                 (setq notifier (executable-find "terminal-notifier"))
                 (setq client (executable-find "emacsclient")))
            (let ((form (format "(dsh-emacs-notify--open %S %S %S %S)"
                                session instance generation endpoint-key)))
              (start-process
               "dsh-notification" nil notifier
               "-title" title "-message" body "-group" (concat "dsh-" session)
               "-activate" "org.gnu.Emacs"
               "-execute" (concat (shell-quote-argument client)
                                  " --eval " (shell-quote-argument form)))))
           ((fboundp 'ns-do-applescript)
            (ns-do-applescript
             (format "display notification %S with title %S" body title)))
           ((and (eq system-type 'darwin) (executable-find "osascript"))
            (start-process "dsh-notification" nil "osascript" "-e"
                           (format "display notification %S with title %S"
                                   body title)))
           ((and (featurep 'dbusbind)
                 (ignore-errors (require 'notifications nil t))
                 (fboundp 'notifications-notify))
            (apply #'notifications-notify
                   :title title :body body :app-name "dsh-emacs"
                   (when session
                     (list :actions '("default" "Open session")
                           :on-action
                           (lambda (_id action)
                             (when (equal action "default")
                               (dsh-emacs-notify--open
                                session instance generation endpoint-key)))))))
           ((executable-find "notify-send")
            (start-process "dsh-notification" nil "notify-send" title body))
           (t (message "dsh: %s — %s" title body)))
        (error (message "dsh: %s — %s (%s)" title body
                        (error-message-string err)))))))

(provide 'dsh-emacs-notify)
;;; dsh-emacs-notify.el ends here
