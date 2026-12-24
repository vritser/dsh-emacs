;;; dsh-emacs-history.el --- Browse the chat transcript -*- lexical-binding: t; -*-

;; Copyright (C) 2025-2026
;; Author: dsh-emacs contributors
;; URL: https://github.com/vritser/dsh-emacs
;; Version: 0.8.0
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:

;; Older-page loading and navigation share the rendered transcript.  Reading
;; positions belong to windows; pagination belongs to the session buffer.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'dsh-emacs-server)
(require 'dsh-emacs-render)

(defvar dsh-emacs--buffer-subagent)
(defvar dsh-emacs--input-marker)
(declare-function dsh-emacs--seed-input-history "dsh-emacs-input"
                  (events session-id &optional older))

(declare-function dsh-emacs-fork-session "dsh-emacs-session"
                  (session-id &optional at-seq))

(defun dsh-emacs--code-block-region-at (pos)
  "Return (START . END) of the source-block body containing POS, or nil.
The renderer tags every fenced-block body with the text property
`dsh-emacs-markdown-source-block-body'; the label above the block is not
part of the body (RET on the label already copies there).  The region is
the property run at POS, found directly from POS with property-change
boundaries; POS must satisfy START <= POS < END (END is exclusive), so a
block's last character is inside while END itself is outside."
  (let ((prop 'dsh-emacs-markdown-source-block-body))
    (when (and (>= pos (point-min))
               (< pos (point-max))
               (get-text-property pos prop))
      (let ((start (or (previous-single-property-change
                        (1+ pos) prop nil (point-min))
                       (point-min)))
            (end (or (next-single-property-change
                      pos prop nil (point-max))
                     (point-max))))
        (when (and (<= start pos) (< pos end))
          (cons start end))))))

;;;###autoload
(defun dsh-emacs-copy-code-block ()
  "Copy the source-code block containing point to the kill ring.
Point may be anywhere inside a rendered fenced block; the block face and
`dsh-emacs-markdown-source-block-body' tag survive even after a propertized
copy into another buffer (e.g. an image viewport)."
  (interactive)
  (let* ((region (dsh-emacs--code-block-region-at (point)))
         (text (and region
                    (buffer-substring-no-properties (car region) (cdr region)))))
    (if text
        (progn (kill-new text) (message "Copied code block"))
      (user-error "Point is not inside a code block"))))

(defun dsh-emacs--assistant-message-region-at (pos)
  "Return (START . END) of the assistant message body at POS, or nil.
POS counts as inside when it carries the `dsh-emacs-assistant-message'
property, or sits on whitespace immediately after such a body (a message's
trailing separator carries no identity of its own)."
  (let* ((prop 'dsh-emacs-assistant-message)
         (at (cond
              ((get-text-property pos prop) pos)
              ((and (> pos (point-min))
                    (memq (char-after pos) '(?\s ?\t ?\n))
                    (get-text-property (1- pos) prop))
               (1- pos)))))
    (when at
      (cons (or (previous-single-property-change (1+ at) prop nil (point-min))
                (point-min))
            (or (next-single-property-change at prop nil (point-max))
                (point-max))))))

(defun dsh-emacs--assistant-message-bodies (&optional latest-only)
  "Return nonempty assistant replies in transcript order.
With LATEST-ONLY, stop after finding the most recent nonempty reply."
  (let ((prop 'dsh-emacs-assistant-message)
        (end (point-max))
        bodies)
    (while (and (> end (point-min)) (not (and latest-only bodies)))
      (let ((start (previous-single-property-change end prop nil (point-min))))
        (when (get-text-property start prop)
          (let ((body (string-trim (buffer-substring-no-properties start end))))
            (unless (string-empty-p body) (push body bodies))))
        (setq end start)))
    bodies))

;;;###autoload
(defun dsh-emacs-copy-assistant-message ()
  "Copy only the assistant messages of the current transcript."
  (interactive)
  (let ((bodies (dsh-emacs--assistant-message-bodies)))
    (if bodies
        (progn
          (kill-new (mapconcat #'identity bodies "\n\n"))
          (message "Copied %d assistant message%s"
                   (length bodies)
                   (if (= 1 (length bodies)) "" "s")))
      (user-error "No assistant messages in this transcript"))))

;;;###autoload
(defun dsh-emacs-copy-assistant-message-at-point ()
  "Copy the assistant message body containing point."
  (interactive)
  (let* ((region (dsh-emacs--assistant-message-region-at (point)))
         (body (and region
                    (string-trim (buffer-substring-no-properties
                                  (car region) (cdr region))))))
    (if (and body (not (string-empty-p body)))
        (progn (kill-new body) (message "Copied assistant message"))
      (user-error "Point is not inside an assistant message"))))

;;;###autoload
(defun dsh-emacs-copy-last-assistant-message ()
  "Copy the transcript's most recent assistant message."
  (interactive)
  (if-let* ((body (car (dsh-emacs--assistant-message-bodies t))))
      (progn (kill-new body) (message "Copied last assistant message"))
    (user-error "No assistant messages in this transcript")))

;;;###autoload
(defun dsh-emacs-copy-dwim ()
  "Copy the smallest transcript unit point means.
An active region copies verbatim; otherwise a code block at point, else
the assistant message containing point, else the transcript's most recent
assistant message."
  (interactive)
  (cond
   ((use-region-p)
    (kill-new (buffer-substring-no-properties (region-beginning) (region-end)))
    (message "Region copied"))
   ((dsh-emacs--code-block-region-at (point))
    (dsh-emacs-copy-code-block))
   ((dsh-emacs--assistant-message-region-at (point))
    (dsh-emacs-copy-assistant-message-at-point))
   (t
    (dsh-emacs-copy-last-assistant-message))))

(defun dsh-emacs-copy-transcript ()
  "Copy the current visible transcript to the clipboard."
  (interactive)
  (kill-new (buffer-substring-no-properties (point-min) (point-max)))
  (message "Transcript copied to clipboard"))

(defun dsh-emacs-fork-message-at-point ()
  "Fork this conversation through the committed assistant reply at point.
The new session includes this reply and excludes later events.  Uncommitted
streams, user messages and transcript controls are not fork boundaries."
  (interactive)
  (unless (and (derived-mode-p 'dsh-emacs-mode) dsh-emacs--buffer-session)
    (user-error "No chat session in this buffer"))
  (let* ((region (dsh-emacs--assistant-message-region-at (point)))
         (seq (and region (get-text-property (car region)
                                             'dsh-emacs-message-seq))))
    (unless (and (integerp seq) (>= seq 0))
      (user-error "Point is not on a committed assistant reply"))
    (dsh-emacs-fork-session dsh-emacs--buffer-session seq)))

(defun dsh-emacs-imenu-create-user-index ()
  "Build an Imenu index of loaded user questions, newest first.
Targets are advancing markers so a menu opened before an older page lands
still jumps to the original question.  Labels include line numbers to
identify repeated questions."
  (let ((line 1) (previous (point-min)) index)
    (save-excursion
      (goto-char (point-min))
      (while (< (point) (point-max))
        (when (get-text-property (point) 'dsh-emacs-user-message)
          (let* ((start (line-beginning-position))
                 (content (buffer-substring-no-properties
                           (point) (min (+ (point) 61) (line-end-position))))
                 (preview (if (> (length content) 60)
                              (concat (substring content 0 57) "...")
                            content)))
            ;; Count each intervening line once, even for very long chats.
            (cl-incf line (count-lines previous start))
            (setq previous start)
            ;; Forward scan plus `push' leaves the newest question first.
            (push (cons (format "%d: %s" line preview)
                        (copy-marker (point) t))
                  index)))
        (goto-char (next-single-property-change
                    (point) 'dsh-emacs-user-message nil (point-max)))))
    index))

(defun dsh-emacs-goto-latest ()
  "Return this window to the draft and resume following new output.
Other windows keep their reading positions; the draft is left untouched."
  (interactive)
  (unless (and (markerp dsh-emacs--input-marker)
               (marker-buffer dsh-emacs--input-marker))
    (user-error "This buffer has no chat input"))
  (goto-char (point-max))
  (recenter -1))

(defcustom dsh-emacs-history-window 30
  "Maximum messages per history request, including the opening snapshot.
Opening a fresh chat completes only the latest round;
`dsh-emacs-history-rounds' controls manual older-history loads.  Long rounds
are completed with additional bounded requests.  A smaller batch reduces
per-response parsing work but requires more network round trips."
  :type 'integer
  :group 'dsh-emacs)

(defcustom dsh-emacs-history-rounds 3
  "Number of complete earlier human rounds fetched by
`dsh-emacs-load-older-history'.  A human round is a turn containing a
user-authored message; child- and goal-woken turns belong to the human round
that preceded them.  A partially visible oldest round counts as the first
round to complete.
A prefix argument overrides this value for one load.  Opening a fresh chat
always completes only the latest round, independently of this option."
  :type 'natnum
  :group 'dsh-emacs)

(defvar-local dsh-emacs--history-loading nil
  "Current round-loading request plist, or nil.
Its `:token' cons distinguishes late callbacks from canceled or superseded
loads, so mutating the request plist in place cannot make an in-flight
response look current.")

(defun dsh-emacs--history-load-active-p (request)
  "Return non-nil while REQUEST is this buffer's current round load."
  (eq (plist-get request :token)
      (plist-get dsh-emacs--history-loading :token)))

(defun dsh-emacs--load-older-history-page (buffer page-value)
  "Prepend one older history page, described by PAGE-VALUE, to BUFFER.
Runs as the `session/events' callback: renders the page above the currently
loaded transcript, keeps the loaded window viewport in place, extends the
pagination frontier, and seeds `M-p' recall from the page's user messages."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq dsh-emacs--history-loading nil)
      (let* ((page (dsh-protocol--struct #'dsh-protocol-history-page-p
                                         #'dsh-protocol-history-page--from-alist
                                         page-value))
             (entries (dsh-protocol-history-page-records page))
             (rendered 0)
             (cursor (dsh-protocol-history-page-oldest page)))
        (when (and entries (integerp cursor))
          (let ((saved-point (copy-marker (point) t))
                (views (cl-loop
                        for window in (get-buffer-window-list buffer nil t)
                        collect (list window
                                      (copy-marker (window-start window) t)
                                      (copy-marker (window-point window) t)
                                      (window-vscroll window t)
                                      (window-hscroll window)))))
            (unwind-protect
                (let ((dsh-emacs-ui--following-windows-function #'ignore))
                  (setq rendered (dsh-emacs-render-history-events
                                  entries dsh-emacs--history-earliest-seq)))
              ;; Insertion-type t keeps the old text even when a window starts
              ;; exactly at the prepend boundary.  Restore only views of this
              ;; buffer, without restoring the user's whole window layout.
              (goto-char saved-point)
              (set-marker saved-point nil)
              (pcase-dolist (`(,window ,start ,point ,vscroll ,hscroll) views)
                (when (and (window-live-p window)
                           (eq (window-buffer window) buffer))
                  (set-window-point window point)
                  (set-window-start window start t)
                  (set-window-vscroll window vscroll t)
                  (set-window-hscroll window hscroll))
                (set-marker start nil)
                (set-marker point nil)))))
        (if (and entries (integerp cursor))
            (progn
              (setq dsh-emacs--history-earliest-seq cursor)
              (setq dsh-emacs--history-has-more
                    (dsh-protocol-history-page-has-more page))
              (dsh-emacs--seed-input-history
               entries (or dsh-emacs--buffer-session
                           (dsh-emacs--active-session-id)) t)
              (let ((rounds (dsh-protocol-history-page-rounds page)))
                (message "%s%s"
                         (cond
                          (rounds
                           (format "Loaded rounds %d–%d (%d round%s)"
                                   (caar rounds) (car (car (last rounds)))
                                   (length rounds)
                                   (if (= (length rounds) 1) "" "s")))
                          (dsh-emacs--history-has-more
                           (format "Loaded %d history event%s (no round boundaries)"
                                   rendered (if (= rendered 1) "" "s")))
                          (t "Beginning of history"))
                         (cond
                          (dsh-emacs--history-has-more
                           "; C-c C-o loads earlier rounds")
                          (rounds "; beginning of history")
                          (t "")))))
          (setq dsh-emacs--history-has-more nil)
          (message "No older messages remain"))))))

(defun dsh-emacs-history--load-failed (request err)
  "Release REQUEST after ERR without canceling a newer load."
  (when (dsh-emacs--history-load-active-p request)
    (setq dsh-emacs--history-loading nil))
  (set-marker (plist-get request :point) nil)
  (if (eq (car err) 'quit)
      (signal (car err) (cdr err))
    (message "Could not load rounds: %s" (error-message-string err))))

(defun dsh-emacs-history--fetch-rounds (buffer request)
  "Continue REQUEST until its complete human rounds are in BUFFER.
Stage records without changing the transcript or its pagination cursor;
failed, canceled and superseded requests can therefore be retried safely."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (dsh-emacs--history-load-active-p request)
        (message "Loading older rounds… %d/%d rounds ready; C-c C-o cancels"
                 (length (plist-get request :rounds))
                 (plist-get request :target))
        (condition-case err
            (dsh-emacs--rpc-async
             "session/events"
             (dsh-protocol-history-page-request
              (plist-get request :session) (plist-get request :address)
              (plist-get request :through) (plist-get request :before)
              (plist-get request :limit)
              (- (plist-get request :target)
                 (length (plist-get request :rounds))))
             (lambda (ok value)
               (when (buffer-live-p buffer)
                 (with-current-buffer buffer
                   (when (dsh-emacs--history-load-active-p request)
                     (condition-case err
                         (dsh-emacs-history--consume-rounds-page
                          buffer request ok value)
                       ((error quit)
                        (dsh-emacs-history--load-failed request err))))))))
          ((error quit)
           (dsh-emacs-history--load-failed request err)))))))

(defun dsh-emacs-history--consume-rounds-page (buffer request ok value)
  "Consume one `session/events' VALUE for REQUEST in BUFFER.
Stage it and either fetch more until the human-round target is met or publish
the kept range.  Signals on transport, identity, ordering or budget errors."
  (unless (and ok (listp value))
    (error "History request failed: %s" (dsh-emacs-rpc-error-text value)))
  (unless (and (equal dsh-emacs--buffer-session (plist-get request :session))
               (equal dsh-emacs--buffer-subagent (plist-get request :address))
               (equal dsh-emacs--history-earliest-seq
                      (plist-get request :frontier)))
    (error "History changed while loading; retry from the current view"))
  (let* ((page (dsh-protocol-history-page--from-alist value))
         (records (dsh-protocol-history-page-records page))
         (oldest (dsh-protocol-history-page-oldest page))
         (newest (dsh-protocol-history-page-newest page))
         (more (dsh-protocol-history-page-has-more page))
         (all (append records (plist-get request :records)))
         (rounds (dsh-protocol-history-human-rounds all))
         (target (plist-get request :target)))
    (when (or (and more (null records))
              (and oldest (>= newest (plist-get request :before))))
      (error "History page did not move backwards"))
    (setf (plist-get request :records) all
          (plist-get request :rounds) rounds)
    (if (and more (< (length rounds) target))
        (progn
          (setf (plist-get request :before) oldest)
          (dsh-emacs-history--fetch-rounds buffer request))
      (dsh-emacs-history--publish-rounds-page
       buffer request page all rounds))))

(defun dsh-emacs-history--publish-rounds-page (buffer request page all rounds)
  "Publish the kept human ROUNDS from ALL records for REQUEST in BUFFER.
At most the requested number of human rounds is kept, and the page starts at
the oldest kept human round's `turn/start'; leading child or goal turns are
deferred to the next page."
  (let* ((target (plist-get request :target))
         (kept (if (>= (length rounds) target)
                   (last rounds target)
                 rounds))
         (start (car kept))
         (start-seq (and start (nth 1 start)))
         (start-record (and start (nth 2 start)))
         (trimmed (and start-record (memq start-record all)))
         (oldest (dsh-protocol-history-page-oldest page))
         (more (dsh-protocol-history-page-has-more page)))
    (when trimmed
      (setq more (or more (not (eq trimmed all)))
            all trimmed
            oldest start-seq))
    (let* ((window (plist-get request :window))
           (point (plist-get request :point))
           (visit (and (window-live-p window)
                       (eq window (selected-window))
                       (eq (window-buffer window) buffer)
                       (= (window-point window) point))))
      (dsh-emacs--load-older-history-page
       buffer
       (dsh-protocol--make-history-page
        :records all
        :oldest (or oldest (plist-get request :before))
        :has-more more
        :rounds kept))
      (when (and visit all)
        (push-mark (marker-position point) t)
        (when-let* ((start (dsh-emacs-render--history-prepend-marker)))
          (goto-char start)
          (recenter 0)
          (set-marker start nil)))
      (set-marker point nil))))

(defun dsh-emacs-load-older-history (&optional rounds)
  "Load ROUNDS complete earlier human rounds, default
`dsh-emacs-history-rounds'.  A human round is a turn containing a user-authored
message, so child- and goal-woken turns are loaded with the round that
preceded them.  With a prefix argument, use that many rounds.  A partial
oldest round counts as the first round to complete.  Long rounds are fetched
in bounded batches;
the transcript changes only when the requested range or session start is
reached.  Invoke again while loading to cancel without moving the cursor.
The initiating window visits the newly loaded range if its point has not
moved during the request; other windows retain their reading positions."
  (interactive (list (and current-prefix-arg
                          (prefix-numeric-value current-prefix-arg))))
  (cond
   ((not (bound-and-true-p dsh-emacs--buffer-session))
    (user-error "Older history is only available inside a chat buffer"))
   (dsh-emacs--history-loading
    (set-marker (plist-get dsh-emacs--history-loading :point) nil)
    (setq dsh-emacs--history-loading nil)
    (message "History loading canceled; no rounds added"))
   ((not (and (boundp 'dsh-emacs--input-marker)
              (markerp dsh-emacs--input-marker)))
    (message "This chat buffer has no transcript to extend"))
   ((null dsh-emacs--history-earliest-seq)
    (message "No earlier history is known for this session yet"))
   ((not dsh-emacs--history-has-more)
    (message "No older rounds remain"))
   ((null dsh-emacs--history-cursor)
    (message "This session has no history cursor yet"))
   (t
    (dsh-emacs-history--start-load (or rounds dsh-emacs-history-rounds) t))))

(defun dsh-emacs-history--start-load (count &optional visit)
  "Fetch COUNT complete rounds before this buffer's history frontier.
When VISIT is non-nil, visit the new range if the initiating window has not
moved.  Automatic opening loads leave all reading and draft positions alone."
  (unless (and (integerp count) (> count 0))
    (user-error "Round count must be a positive integer"))
  (unless (and (integerp dsh-emacs-history-window) (> dsh-emacs-history-window 0))
    (user-error "History batch size must be a positive integer"))
  (setq dsh-emacs--history-loading
        (list :token (list 'dsh-emacs-history-load)
              :target count :before dsh-emacs--history-earliest-seq
              :frontier dsh-emacs--history-earliest-seq
              :through dsh-emacs--history-cursor :session dsh-emacs--buffer-session
              :address dsh-emacs--buffer-subagent :limit dsh-emacs-history-window
              :point (copy-marker (point) t)
              :window (and visit (get-buffer-window (current-buffer) t))
              :records nil :rounds nil))
  (dsh-emacs-history--fetch-rounds (current-buffer) dsh-emacs--history-loading))

(provide 'dsh-emacs-history)
;;; dsh-emacs-history.el ends here
