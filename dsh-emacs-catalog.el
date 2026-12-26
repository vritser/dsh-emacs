;;; dsh-emacs-catalog.el --- Session command and skill catalogs -*- lexical-binding: t; -*-

;; Copyright (C) 2025 vritser

;; Author: vritser
;; Version: 0.9.0
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:

;; The two slash catalogs share a lifetime.  A key is (KIND . SESSION-ID).
;; A request owns that key until it settles, is replaced or is invalidated.
;; The command and skill modules own the public options and entry points.

;;; Code:

(require 'cl-lib)
(require 'dsh-emacs-protocol)
(require 'dsh-emacs-server)

(defvar dsh-emacs-catalog--items nil
  "Alist of (KEY . ITEMS).  An empty catalog still has an entry.")

(defvar dsh-emacs-catalog--requests nil
  "Alist of (KEY . MODE) requests.  Each new cell is a unique identity.")

(defun dsh-emacs-catalog--get (kind session-id)
  "Return cached KIND items for SESSION-ID or the active session."
  (cdr (assoc (cons kind (or session-id (dsh-emacs--active-session-id)))
              dsh-emacs-catalog--items)))

(defun dsh-emacs-catalog--invalidate (kind session-id)
  "Drop KIND items and supersede outstanding reads for SESSION-ID."
  (let ((key (cons kind session-id)))
    (setq dsh-emacs-catalog--items
          (assoc-delete-all key dsh-emacs-catalog--items)
          dsh-emacs-catalog--requests
          (assoc-delete-all key dsh-emacs-catalog--requests))))

(defun dsh-emacs-catalog--disconnect ()
  "Drop all catalogs and outstanding request identities."
  (setq dsh-emacs-catalog--items nil
        dsh-emacs-catalog--requests nil))

(defun dsh-emacs-catalog--busy-p (key)
  "Whether existing work for KEY should suppress an asynchronous read.
Command prefetch may supersede a synchronous read while it waits on I/O.
Skills coalesce with either kind of read until an explicit refresh."
  (when-let* ((pending (assoc key dsh-emacs-catalog--requests)))
    (or (eq (cdr pending) 'async) (eq (car key) 'skills))))

(defun dsh-emacs-catalog--store (key value)
  "Decode a successful response VALUE and cache its items under KEY."
  (setf (alist-get key dsh-emacs-catalog--items nil nil #'equal)
        (pcase (car key)
          ('commands (mapcar #'dsh-protocol-command--from-alist
                             (dsh-protocol--list value)))
          ('skills (dsh-protocol-skill-list-skills
                    (dsh-protocol-skill-list--from-alist value))))))

(cl-defun dsh-emacs-catalog--fetch (kind session-id mode &optional callback)
  "Read KIND for SESSION-ID in MODE `sync' or `async'.
A synchronous read returns even an empty cache entry immediately.
An asynchronous read refreshes the entry and notifies CALLBACK unless
the origin disappeared or a newer read superseded this one."
  (let ((key (cons kind session-id)))
    (if (eq mode 'sync)
        (when-let* ((entry (assoc key dsh-emacs-catalog--items)))
          (cl-return-from dsh-emacs-catalog--fetch (cdr entry)))
      (dsh-emacs--server-capture-owner)
      (when (dsh-emacs-catalog--busy-p key)
        (cl-return-from dsh-emacs-catalog--fetch nil)))
    (pcase-let* ((`(,method . ,params)
                  (pcase kind
                    ('commands (cons "commands/list"
                                     (dsh-protocol-commands-list-request session-id)))
                    ('skills (cons "skills/list"
                                   (dsh-protocol-skills-list-request session-id)))))
                 (request (cons key mode)))
      (setq dsh-emacs-catalog--requests
            (cons request (assoc-delete-all key dsh-emacs-catalog--requests)))
      ;; Even a blocking read can yield to a timer or a process filter.
      ;; Remove only our own request, including on error or quit.
      (if (eq mode 'sync)
          (unwind-protect
              (pcase-let ((`(,ok . ,value) (dsh-emacs--rpc-request method params)))
                (cond
                 ((not (eq request (assoc key dsh-emacs-catalog--requests)))
                  (cdr (assoc key dsh-emacs-catalog--items)))
                 (ok (dsh-emacs-catalog--store key value))
                 (t (message "Failed to list %s: %s"
                             kind (dsh-emacs-rpc-error-text value))
                    nil)))
            (setq dsh-emacs-catalog--requests
                  (delq request dsh-emacs-catalog--requests)))
        (dsh-emacs--rpc-cache-read
         method params
         (lambda (ok value abandoned)
           (when (eq request (assoc key dsh-emacs-catalog--requests))
             (setq dsh-emacs-catalog--requests
                   (delq request dsh-emacs-catalog--requests))
             (let ((items (and ok (dsh-emacs-catalog--store key value))))
               (when (and (not abandoned) (functionp callback))
                 (condition-case nil
                     (funcall callback items)
                   (quit nil)))))))))))

(defun dsh-emacs-catalog--prefetch (kind session-id delay)
  "Schedule an uncached KIND read for SESSION-ID after DELAY seconds.
The timer belongs to the calling buffer and its current server."
  (let ((key (cons kind session-id)))
    (when (and session-id
               (not (assoc key dsh-emacs-catalog--items))
               (not (dsh-emacs-catalog--busy-p key)))
      (let ((origin (current-buffer))
            (owner (dsh-emacs--server-capture-owner)))
        (dsh-emacs--server-run-later
         delay nil
         (lambda ()
           ;; Completion or an explicit refresh may have filled the cache.
           (when (and (buffer-live-p origin)
                      (dsh-emacs--server-current-p (car owner) (cdr owner))
                      (not (assoc key dsh-emacs-catalog--items)))
             (with-current-buffer origin
               (let ((dsh-emacs--server-work-owner owner))
                 (dsh-emacs-catalog--fetch kind session-id 'async))))))))))

(defun dsh-emacs-catalog--refresh (kind session-id label)
  "Refresh KIND for SESSION-ID or the active session and report with LABEL."
  (let ((sid (or session-id (dsh-emacs--active-session-id))))
    (unless sid (user-error "Open or select a session first"))
    (dsh-emacs-catalog--invalidate kind sid)
    (dsh-emacs-catalog--fetch
     kind sid 'async
     (lambda (items)
       ;; Both a failure and a successful empty result deliver nil.
       (if (assoc (cons kind sid) dsh-emacs-catalog--items)
           (message "%ss refreshed: %d available" label (length items))
         (message "%s refresh failed (see *Messages*)" label))))))

(provide 'dsh-emacs-catalog)
;;; dsh-emacs-catalog.el ends here
