;;; dsh-emacs-queue.el --- Pending-input queue (queue/steer) for dsh-emacs -*- lexical-binding: t; -*-

;; Copyright (C) 2025 vritser

;; Author: vritser
;; Version: 0.8.0
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:

;; Client-side mirror of the dsh agent inbox: input sent while a turn is
;; running either queues as the next turn (`session/prompt' mode "queue")
;; or steers the running agent before its next step (mode "steer").  The
;; host publishes the authoritative snapshot as the `inbox' session
;; projection on the core connection's `session/control' logical stream
;; (every session's cell in the generation baseline, then a `projection'
;; frame on each inbox splice).  Each snapshot replaces the local mirror,
;; including optimistic updates made between frames.  dsh 0.1.7
;; deleted the dedicated `session/queue' frames that carried the same state
;; through 0.1.6; the `inbox' projection predates them and is still
;; published, so this source works against 0.1.5+ servers.

;; Emacs-native interaction (no panels, no overlays):
;;   - the echo area flashes transient feedback on enqueue / steer /
;;     consumption, derived from the frame diff;
;;   - `dsh-emacs-list-queue' (C-c C-q) opens one completion list:
;;     RET or C-c s sends now, C-c e edits, C-c d deletes, C-c x
;;     deletes all;
;;   - Composer displays the next visible pending item on its own read-only
;;     row above the input; this module owns selection and transient gating.

;;; Code:
(defvar dsh-emacs--buffer-subagent)
(defvar dsh-emacs--buffer-session)
(declare-function dsh-emacs-subagent-require "dsh-emacs-subagent"
                  (action &optional session-id))

(require 'cl-lib)
(require 'dsh-emacs-protocol)
(require 'dsh-emacs-server)
(require 'dsh-emacs-ui)

;; Lazy boundary with same-package modules (see AGENTS.md): dsh-emacs.el
;; assembles this module, which calls back into its symbols through
;; declare-function at runtime, avoiding a top-level require cycle.
(declare-function dsh-emacs--active-session-id "dsh-emacs" ())
(declare-function dsh-emacs--busy-p "dsh-emacs" ())
(declare-function dsh-emacs--submit-literal "dsh-emacs" (message &rest args))
(declare-function dsh-emacs--submit-track "dsh-emacs" (start callback &optional step))
(declare-function dsh-emacs--confirm-prompt "dsh-emacs" (request-id))
(declare-function dsh-emacs--refresh-continuation "dsh-emacs" (&optional update))
(declare-function dsh-emacs--push-input-history "dsh-emacs-input" (text))
(declare-function dsh-emacs-composer-render "dsh-emacs-composer" ())

;;; ---------------------------------------------------------------------------
;;; State mirror (buffer-local, replaced wholesale by mux frames)
;;; ---------------------------------------------------------------------------

(defvar-local dsh-emacs--queue-items nil
  "Pending inbox items of this chat's session, in delivery order.
List of `dsh-protocol-queue-item'; replaced wholesale by every
`inbox' projection frame (the host snapshot is authoritative).")

(defvar-local dsh-emacs--queue-process nil
  "The mux process the current mirror was seeded from.
A frame from a different process means a fresh connection whose first
`inbox' projection frame is the connect-time snapshot: apply it silently,
without enqueue/steer/consumption echoes.")

(defvar-local dsh-emacs-queue--removals nil
  "Local (ITEM-ID . OPERATION) marks that suppress consumption feedback.
A delete waits for disappearance.  A steer waits for the item to leave
the queued list.  Each request owns its mark until then or until failure.")

(defvar-local dsh-emacs-queue--submits nil
  "Newest-first pending prompts, each with its own preview and timeout.
For an empty inbox, :suppress is `echo' during a turn and `echo-and-row'
while idle.  With an earlier item, only the preview needs tracking.")

(defun dsh-emacs-queue--discard-submit (entry)
  "Cancel ENTRY's timeout and remove it from the pending prompts."
  (let ((timer (plist-get entry :timer)))
    (when (timerp timer) (cancel-timer timer)))
  (setq dsh-emacs-queue--submits (delq entry dsh-emacs-queue--submits)))

(defun dsh-emacs-queue--retire-submit (request-id)
  "Drop a rejected or expired REQUEST-ID and refresh its preview."
  (when-let* ((entry (cl-find request-id dsh-emacs-queue--submits
                              :key (lambda (it) (plist-get it :id))
                              :test #'equal)))
    (dsh-emacs-queue--discard-submit entry)
    (dsh-emacs-queue--schedule-paint)))

(defun dsh-emacs-queue--track-submit (request-id &optional text)
  "Track REQUEST-ID through its inbox splice and optionally preview TEXT.
Capture the busy state before the submit can light its own spinner."
  (let* ((buf (current-buffer))
         (suppress (unless dsh-emacs--queue-items
                     (if (dsh-emacs--busy-p) 'echo 'echo-and-row)))
         (preview (when (and text (not (string-empty-p text)))
                    (make-dsh-protocol-queue-item
                     :request-id request-id :placement 'queued
                     :text text :kind "user"))))
    (when (or suppress preview)
      (let ((timer (run-at-time
                    2 nil
                    (lambda ()
                      (when (buffer-live-p buf)
                        (with-current-buffer buf
                          (dsh-emacs-queue--retire-submit request-id)))))))
        (push (list :id request-id :item-id nil :preview preview :timer timer
                    :suppress suppress)
              dsh-emacs-queue--submits))
      (when preview (dsh-emacs-queue--refresh-ui)))))

(defvar-local dsh-emacs-queue--paint-timer nil
  "Pending zero-delay timer that repaints Composer.
Queue frames arrive in bursts — the host often splices an item in and
claims it again within milliseconds, and painting each frame would
flash the Next Message row.  One repaint per burst, from the settled
mirror, keeps such transient states invisible.")

(defun dsh-emacs-queue-items ()
  "Return this session's pending items (raw mirror, may be nil)."
  dsh-emacs--queue-items)

(defun dsh-emacs-queue-counts ()
  "Return (QUEUED . STEERING) counts for this buffer, ignoring context."
  (cl-loop for item in dsh-emacs--queue-items
           for placement = (dsh-protocol-queue-item-placement item)
           count (eq placement 'queued) into queued
           count (eq placement 'steering) into steering
           finally return (cons queued steering)))

(defun dsh-emacs-queue-preview (text)
  "Return TEXT as a one-line preview (first line, at most 40 chars)."
  (let ((line (car (split-string (or text "") "\n"))))
    (if (> (length line) 40)
        (concat (substring line 0 37) "...")
      line)))

;;; ---------------------------------------------------------------------------
;;; Frame application + feedback (echo area)
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-queue--find-id (items id)
  "Return the item of ITEMS whose id is ID, or nil."
  (cl-find id items :test #'string= :key #'dsh-protocol-queue-item-id))

(defun dsh-emacs-queue--diff-events (old new removals &optional quiet)
  "Return the feedback implied by mirror transition OLD → NEW.
REMOVALS records local delete and steer operations by item ID.
QUIET lists item IDs silent on both arrival and removal.  Each event is
(KIND . TEXT) with KIND one of `running', `steering' or `queued' and
TEXT a display preview."
  (cl-flet ((placements (items)
              (cl-loop with table = (make-hash-table :test #'equal
                                                     :size (length items))
                       for item in items
                       for id = (dsh-protocol-queue-item-id item)
                       unless (gethash id table)
                       do (puthash id (dsh-protocol-queue-item-placement item) table)
                       finally return table))
            (event (kind item)
              (cons kind (dsh-emacs-queue-preview
                          (dsh-protocol-queue-item-text item)))))
    ;; Look up peers by ID, but emit in snapshot order within each group.
    (let ((before (placements old))
          (after (placements new)))
      (nconc
       (cl-loop for item in old
                for id = (dsh-protocol-queue-item-id item)
                unless (or (null id) (gethash id after)
                           (eq (dsh-protocol-queue-item-placement item) 'context)
                           (assoc id removals) (member id quiet))
                collect (event 'running item))
       (cl-loop for item in new
                for id = (dsh-protocol-queue-item-id item)
                when (and (eq (dsh-protocol-queue-item-placement item) 'steering)
                          (not (eq (and id (gethash id before)) 'steering))
                          (not (member id quiet)))
                collect (event 'steering item))
       (cl-loop for item in new
                for id = (dsh-protocol-queue-item-id item)
                when (and id (not (gethash id before))
                          (eq (dsh-protocol-queue-item-placement item) 'queued)
                          (not (member id quiet)))
                collect (event 'queued item))))))

(defun dsh-emacs-queue--announce (events)
  "Flash EVENTS without clearing a later message or minibuffer prompt."
  (dolist (event events)
    (let ((text (format "%s: %s" (car event) (cdr event))))
      (message "%s" text)
      (run-with-timer 2 nil
                      (lambda ()
                        (when (and (not (active-minibuffer-window))
                                   (equal (current-message) text))
                          (message nil)))))))

(defun dsh-emacs-queue--reconcile-submits (items)
  "Match pending prompts to ITEMS and return IDs to silence for this diff.
Only an echoed request ID can confirm a preview.  Once confirmed, follow
the host item ID through edits and include its removal in the quiet diff."
  (let (quiet)
    ;; A preview may have expired before the host showed the prompt.
    (dolist (item items)
      (unless (eq (dsh-protocol-queue-item-placement item) 'context)
        (dsh-emacs--confirm-prompt (dsh-protocol-queue-item-request-id item))))
    (dolist (entry dsh-emacs-queue--submits)
      (let* ((id (plist-get entry :item-id))
             (match (unless id
                      (cl-find (plist-get entry :id) items :test #'equal
                               :key #'dsh-protocol-queue-item-request-id)))
             (host-id (and match
                           (not (eq (dsh-protocol-queue-item-placement match)
                                    'context))
                           (dsh-protocol-queue-item-id match))))
        (cond
         (id
          (push id quiet)
          (unless (dsh-emacs-queue--find-id items id)
            (dsh-emacs-queue--discard-submit entry)))
         ((and host-id (plist-get entry :suppress))
          (push host-id quiet)
          (setf (plist-get entry :item-id) host-id
                (plist-get entry :preview) nil))
         (host-id (dsh-emacs-queue--discard-submit entry)))))
    quiet))

(defun dsh-emacs-queue-apply (chat process items)
  "Replace CHAT's pending-input mirror with ITEMS arriving on PROCESS.
ITEMS is the `dsh-protocol-queue-item' list derived from the session's
`inbox' projection (`dsh-protocol-queue-items-from-inbox') — the events
dispatcher resolves CHAT by session id and retains the latest cell on the
core connection for closed chats.  The first frame of a connection is a snapshot
and seeds the mirror silently; later frames diff against the mirror to
emit the enqueue / steer / consumption feedback.

Silence only the splice and claim of each local empty-inbox submit.
Other clients' items in the same frame retain their normal feedback."
  (when (buffer-live-p chat)
    (with-current-buffer chat
      (let ((seed (not (eq process dsh-emacs--queue-process)))
            (quiet (dsh-emacs-queue--reconcile-submits items)))
        (setq dsh-emacs--queue-process process)
        (unless seed
          (when-let* ((events (dsh-emacs-queue--diff-events
                               dsh-emacs--queue-items items
                               dsh-emacs-queue--removals quiet)))
            (dsh-emacs-queue--announce events)))
        (setq dsh-emacs--queue-items items
              dsh-emacs-queue--removals
              (cl-loop for mark in dsh-emacs-queue--removals
                       for item = (dsh-emacs-queue--find-id items (car mark))
                       when (and item
                                 (or (eq (cdr mark) 'delete)
                                     (eq (dsh-protocol-queue-item-placement item)
                                         'queued)))
                       collect mark))
        (dsh-emacs--refresh-continuation)
        (dsh-emacs-queue--schedule-paint)))))

;;; ---------------------------------------------------------------------------
;;; Next-message selection / visibility and coalesced UI refresh
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-queue-next-item ()
  "Return the next pending message to display in this buffer, or nil.
Steering precedes queued input.  Hide only the transient host rows of
idle submits.  Fall back to the newest unconfirmed local preview."
  (let (hidden preview queued)
    (dolist (entry dsh-emacs-queue--submits)
      (unless preview (setq preview (plist-get entry :preview)))
      (when-let* ((id (plist-get entry :item-id))
                  ((eq (plist-get entry :suppress) 'echo-and-row)))
        (push id hidden)))
    (cl-loop for item in dsh-emacs--queue-items
             unless (member (dsh-protocol-queue-item-id item) hidden)
             do (pcase (dsh-protocol-queue-item-placement item)
                  ('steering (cl-return item))
                  ('queued (unless queued (setq queued item))))
             finally return (or queued preview))))

(defun dsh-emacs-queue--refresh-ui ()
  "Paint Composer now, replacing any pending repaint for this burst."
  (when (timerp dsh-emacs-queue--paint-timer)
    (cancel-timer dsh-emacs-queue--paint-timer))
  (setq dsh-emacs-queue--paint-timer nil)
  (dsh-emacs-composer-render))

(defun dsh-emacs-queue--schedule-paint ()
  "Schedule one Composer repaint for the current frame burst."
  (unless dsh-emacs-queue--paint-timer
    (let ((buf (current-buffer)))
      (setq dsh-emacs-queue--paint-timer
            (run-at-time
             0 nil
             (lambda ()
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (dsh-emacs-queue--refresh-ui)))))))))

;;; ---------------------------------------------------------------------------
;;; RPC: session/updateQueue (edit / remove / steer)
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-queue--session-id ()
  "Return the session id this queue manages, or error when none is open."
  (or (dsh-emacs--active-session-id)
      (user-error "No session is open")))

(defun dsh-emacs-queue--current-item (item)
  "Return the current copy of ITEM if it still matches the user's selection."
  (let ((current (dsh-emacs-queue--find-id
                  dsh-emacs--queue-items (dsh-protocol-queue-item-id item))))
    (unless (equal current item)
      (user-error "The selected queue item has changed or disappeared"))
    current))

(cl-defun dsh-emacs-queue--update (item operation &key text after-delete)
  "Apply OPERATION to ITEM in the originating chat.
Edit replaces the content with TEXT.  Delete runs AFTER-DELETE on success.
A projection can arrive before the RPC reply, so mark removals up front
and only patch the original row on edit or steer success."
  (dsh-emacs-subagent-require 'mutate)
  (let* ((current (dsh-emacs-queue--current-item item))
         (id (dsh-protocol-queue-item-id current))
         (session-id (dsh-emacs-queue--session-id))
         (action (pcase operation
                   ('delete (dsh-protocol-queue-remove-action))
                   ('steer (dsh-protocol-queue-steer-action))
                   ('edit (dsh-protocol-queue-edit-action text))
                   (_ (error "Unknown queue operation: %s" operation))))
         (mark (and (memq operation '(delete steer)) (cons id operation))))
    (when (and (eq operation 'steer) (member mark dsh-emacs-queue--removals))
      (user-error "Already steering this message"))
    (when mark (push mark dsh-emacs-queue--removals))
    (dsh-emacs--submit-track
     (lambda (complete)
       (dsh-emacs--rpc-async
        "session/updateQueue"
        (dsh-protocol-session-update-queue-request session-id id action)
        complete))
     (lambda (&optional ok value)
       (when (equal session-id dsh-emacs--buffer-session)
         (cond
          ((not ok)
           (when mark
             (setq dsh-emacs-queue--removals
                   (delq mark dsh-emacs-queue--removals)))
           (message "Queue update failed: %s" (dsh-emacs-rpc-error-text value)))
          ((eq operation 'delete)
           (setq dsh-emacs--queue-items
                 (cl-remove id dsh-emacs--queue-items
                            :key #'dsh-protocol-queue-item-id :test #'equal))
           (dsh-emacs-queue--refresh-ui)
           (when after-delete (funcall after-delete)))
          ((memq current dsh-emacs--queue-items)
           (let ((updated (copy-dsh-protocol-queue-item current)))
             (if (eq operation 'steer)
                 (setf (dsh-protocol-queue-item-placement updated) 'steering)
               (setf (dsh-protocol-queue-item-text updated) text))
             (setq dsh-emacs--queue-items
                   (cl-substitute updated current dsh-emacs--queue-items
                                  :test #'eq)))
           (dsh-emacs-queue--refresh-ui))))))))

;;; ---------------------------------------------------------------------------
;;; Management UI: C-c C-q (completing-read, Vertico/Ivy/Helm compatible)
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-queue--send-now (item)
  "Send ITEM right away.
While a turn is running this steers it into the running turn (jump the
queue).  While idle there is no wake-only RPC: the item is deleted and
submitted as a literal prompt, which wakes the driver — the parked queue
drains in order and the submitted copy re-joins at the tail with its text
preserved.  The text never re-enters the composer's input parsing, so a
queued \"!\" or \"/name\" line stays an ordinary message (no local shell,
no `commands.execute') and the unrelated draft in the input area is left
untouched.  Reject non-text items while idle, before removing anything: the
text-only submit cannot preserve their attachments.  Subagent queues are
read-only, so a child conversation rejects here before any removal too."
  (dsh-emacs-subagent-require 'mutate)
  (setq item (dsh-emacs-queue--current-item item))
  (cond
   ((eq (dsh-protocol-queue-item-placement item) 'steering)
    (message "Already steering"))
   ((dsh-emacs--busy-p)
    (dsh-emacs-queue--update item 'steer))
   ((not (dsh-protocol-queue-item-text-only item))
    (user-error "Cannot send queued attachments while idle"))
   (t
    (let ((text (dsh-protocol-queue-item-text item))
          (session (or dsh-emacs--buffer-session (user-error "No queue in this buffer"))))
      ;; The remove and prompt RPCs are not atomic.  Keep the literal text
      ;; recoverable even if the chat closes or a newer draft blocks rollback.
      (dsh-emacs--push-input-history text)
      (dsh-emacs-queue--update
       item 'delete :after-delete
       (lambda ()
         (when (equal session dsh-emacs--buffer-session)
           (dsh-emacs--submit-literal
            text :input-consumed t :history-recorded t))))))))

(defun dsh-emacs-queue--label (item)
  "Return the queue-menu label for ITEM, e.g. \"[Q] fix the bug\"."
  (format "[%c] %s"
          (if (eq (dsh-protocol-queue-item-placement item) 'steering)
              ?S ?Q)
          (dsh-emacs-queue-preview (dsh-protocol-queue-item-text item))))

(defun dsh-emacs-queue--delete-all (items)
  "Delete every queue ITEM after confirmation."
  (when (y-or-n-p (format "Delete all %d pending item%s? "
                          (length items)
                          (if (= (length items) 1) "" "s")))
    ;; Validate the whole selection before issuing the first removal.
    (mapc #'dsh-emacs-queue--current-item items)
    (dolist (item items)
      (dsh-emacs-queue--update item 'delete))))

(defun dsh-emacs-queue--edit-item (item)
  "Read new text for ITEM and apply it when it is not blank.
Refuse a non-text item: the edit RPC replaces its content with one text
block, which would drop its attachments."
  (unless (dsh-protocol-queue-item-text-only item)
    (user-error "Cannot edit queued attachments"))
  (let ((text (read-string "Edit queued message: "
                           (dsh-protocol-queue-item-text item))))
    (unless (string-empty-p (string-trim text))
      (dsh-emacs-queue--update item 'edit :text text))))

(cl-defun dsh-emacs-list-queue ()
  "Manage this session's pending queue in one completion list.
RET or C-c s sends the selected entry now, steering a running turn or
waking the idle queue drain.  C-c e edits it, C-c d deletes it, and
C-c x deletes the whole queue after confirmation.  Ordinary letters
filter the list; C-g cancels.  Host-injected `context' items are hidden."
  (interactive)
  (when (bound-and-true-p dsh-emacs--buffer-subagent)
    (with-help-window "*DSH Subagent Queue*"
      (princ "Subagent queue (read-only)\n\n")
      (dolist (item (dsh-emacs-queue-items))
        (princ (concat (dsh-protocol-queue-item-text item) "\n"))))
    (cl-return-from dsh-emacs-list-queue))
  (dsh-emacs-queue--session-id)
  (condition-case nil
      (let ((items (cl-remove-if
                    (lambda (item)
                      (eq (dsh-protocol-queue-item-placement item) 'context))
                    dsh-emacs--queue-items)))
        (when (null items)
          (user-error "Queue is empty"))
        (pcase-let* ((`(,queued . ,steering) (dsh-emacs-queue-counts))
                     (`(,action ,item)
                      (dsh-emacs-ui-menu-read
                       (format "Queue Q%d S%d (RET or C-c s send; C-c e/d/x): "
                               queued steering)
                       (dsh-emacs-ui-menu-entries items #'dsh-emacs-queue--label)
                       'send
                       '(("C-c s" send) ("C-c e" edit)
                         ("C-c d" delete) ("C-c x" delete-all t)))))
          (pcase action
            ('send (dsh-emacs-queue--send-now item))
            ('edit (dsh-emacs-queue--edit-item item))
            ('delete (dsh-emacs-queue--update item 'delete))
            ('delete-all (dsh-emacs-queue--delete-all items))
            (_ (user-error "Unknown queue menu action: %s" action)))))
    (quit (message "Queue manager cancelled"))))

(defun dsh-emacs-queue--disconnect ()
  "Cancel this buffer's pending queue presentation work."
  (dolist (entry dsh-emacs-queue--submits)
    (dsh-emacs-queue--discard-submit entry))
  (when (timerp dsh-emacs-queue--paint-timer)
    (cancel-timer dsh-emacs-queue--paint-timer))
  (setq dsh-emacs-queue--paint-timer nil dsh-emacs--queue-items nil
        dsh-emacs-queue--removals nil dsh-emacs--queue-process nil))

(provide 'dsh-emacs-queue)

;;; dsh-emacs-queue.el ends here
