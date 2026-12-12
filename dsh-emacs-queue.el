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
;; frame on each inbox splice), so this module only mirrors frames — there
;; is no fetch RPC and no local bookkeeping that could drift.  dsh 0.1.7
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
(declare-function dsh-emacs--submit-plain "dsh-emacs" (message &rest args))
(declare-function dsh-emacs--submit-track "dsh-emacs" (start callback))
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

(defvar-local dsh-emacs--queue-deleted nil
  "Item IDs awaiting removal by a local delete.
Suppress `running' for their disappearance and prune the IDs on removal.")

(defvar-local dsh-emacs-queue--steering nil
  "IDs awaiting the queued-to-steering transition on the control stream.")

(defvar-local dsh-emacs-queue--submits nil
  "Newest-first pending prompts, each with its own preview and timeout.
An empty-inbox submit stays quiet through its claim.  An earlier queue
makes the new arrival worth announcing, so only its preview is tracked.")

(defun dsh-emacs-queue--retire-submit (&optional request-id)
  "Retire REQUEST-ID, or all pending prompts on teardown."
  (dolist (entry dsh-emacs-queue--submits)
    (when (or (null request-id) (equal request-id (plist-get entry :id)))
      (let ((timer (plist-get entry :timer)))
        (when (timerp timer) (cancel-timer timer)))
      (setq dsh-emacs-queue--submits (delq entry dsh-emacs-queue--submits))
      (dsh-emacs-queue--schedule-paint))))

(defun dsh-emacs-queue--track-submit (request-id &optional text)
  "Track REQUEST-ID through its inbox splice and optionally preview TEXT.
Capture the busy state before the submit can light its own spinner."
  (let* ((buf (current-buffer))
         (quiet (null dsh-emacs--queue-items))
         (preview (when (and text (not (string-empty-p text)))
                    (make-dsh-protocol-queue-item
                     :request-id request-id :placement 'queued
                     :text text :kind "user"))))
    (when (or quiet preview)
      (let ((timer (run-at-time
                    2 nil
                    (lambda ()
                      (when (buffer-live-p buf)
                        (with-current-buffer buf
                          (dsh-emacs-queue--retire-submit request-id)))))))
        (push (list :id request-id :item-id nil :preview preview :timer timer
                    :quiet quiet :parked (dsh-emacs--busy-p))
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

(defun dsh-emacs-queue--counts-of (items)
  "Return (QUEUED . STEERING) counts of ITEMS, ignoring `context' entries."
  (let ((q 0) (s 0))
    (dolist (item items)
      (pcase (dsh-protocol-queue-item-placement item)
        ('queued (setq q (1+ q)))
        ('steering (setq s (1+ s)))))
    (cons q s)))

(defun dsh-emacs-queue-counts ()
  "Return (QUEUED . STEERING) pending counts for the current buffer."
  (dsh-emacs-queue--counts-of dsh-emacs--queue-items))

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

(defun dsh-emacs-queue--diff-events (old new deleted &optional quiet)
  "Return the feedback implied by mirror transition OLD → NEW.
DELETED lists IDs leaving the queue for a local deletion or promotion.
QUIET lists item IDs silent on both arrival and removal.  Each event is
(KIND . TEXT) with KIND one of `running', `steering' or `queued' and
TEXT a display preview."
  (let ((events '()))
    ;; Consumption: the id vanished from the mirror and is not a local
    ;; delete (claimed by the next turn/step).
    (dolist (item old)
      (let ((id (dsh-protocol-queue-item-id item)))
        (when (and id
                   (not (eq (dsh-protocol-queue-item-placement item) 'context))
                   (not (member id deleted))
                   (not (member id quiet))
                   (null (dsh-emacs-queue--find-id new id)))
          (push (cons 'running
                      (dsh-emacs-queue-preview
                       (dsh-protocol-queue-item-text item)))
                events))))
    ;; Steering: a newly appearing next-step item, or one promoted from
    ;; queued (a queue-jump started here or by the other dsh web client is
    ;; announced this way).
    (dolist (item new)
      (let* ((id (dsh-protocol-queue-item-id item))
             (prev (and id (dsh-emacs-queue--find-id old id))))
        (when (and (eq (dsh-protocol-queue-item-placement item) 'steering)
                   (not (member id quiet))
                   (or (null prev)
                       (not (eq (dsh-protocol-queue-item-placement prev)
                                'steering))))
          (push (cons 'steering
                      (dsh-emacs-queue-preview
                       (dsh-protocol-queue-item-text item)))
                events))))
    ;; Queued: a newly appearing next-turn item (parked here or by
    ;; another client).
    (dolist (item new)
      (let ((id (dsh-protocol-queue-item-id item)))
        (when (and (eq (dsh-protocol-queue-item-placement item) 'queued)
                   id
                   (not (member id quiet))
                   (null (dsh-emacs-queue--find-id old id)))
          (push (cons 'queued
                      (dsh-emacs-queue-preview
                       (dsh-protocol-queue-item-text item)))
                events))))
    (nreverse events)))

(defun dsh-emacs-queue--flash (format &rest args)
  "Show FORMAT/ARGS in the echo area and auto-dismiss it after ~2s.
The clear is guarded: a message is only withdrawn while it is still the
current one and no minibuffer session is active."
  (let ((text (apply #'format format args)))
    (message "%s" text)
    (run-with-timer 2 nil
                    (lambda ()
                      (unless (active-minibuffer-window)
                        (when (equal (current-message) text)
                          (message nil)))))))

(defun dsh-emacs-queue--announce (events)
  "Flash the echo-area feedback for EVENTS."
  (dolist (event events)
    (pcase (car event)
      ('running (dsh-emacs-queue--flash "running: %s" (cdr event)))
      ('steering (dsh-emacs-queue--flash "steering: %s" (cdr event)))
      ('queued (dsh-emacs-queue--flash "queued: %s" (cdr event))))))

(defun dsh-emacs-queue--reconcile-submits (items)
  "Match pending prompts to ITEMS and return IDs to silence for this diff.
Only an echoed request ID can confirm a preview.  Once confirmed, follow
the host item ID through edits and include its removal in the quiet diff."
  (let (quiet)
    (dolist (entry dsh-emacs-queue--submits)
      (let* ((request (plist-get entry :id))
             (id (plist-get entry :item-id))
             (match (unless id
                      (cl-find request items :test #'equal
                               :key #'dsh-protocol-queue-item-request-id)))
             (host-id (and match
                           (not (eq (dsh-protocol-queue-item-placement match)
                                    'context))
                           (dsh-protocol-queue-item-id match))))
        (cond
         (id
          (push id quiet)
          (unless (dsh-emacs-queue--find-id items id)
            (dsh-emacs-queue--retire-submit request)))
         ((and host-id (plist-get entry :quiet))
          (push host-id quiet)
          (setf (plist-get entry :item-id) host-id
                (plist-get entry :preview) nil))
         (host-id (dsh-emacs-queue--retire-submit request)))))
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
                               (append dsh-emacs-queue--steering
                                       dsh-emacs--queue-deleted)
                               quiet)))
            (dsh-emacs-queue--announce events)))
        (setq dsh-emacs--queue-items items)
        ;; The host may publish the move in one frame or remove first.
        (setq dsh-emacs-queue--steering
              (cl-remove-if-not
               (lambda (id)
                 (when-let* ((item (dsh-emacs-queue--find-id items id)))
                   (eq (dsh-protocol-queue-item-placement item) 'queued)))
               dsh-emacs-queue--steering))
        ;; The delete is confirmed by the server (the item is gone): clear the
        ;; suppression mark so it does not swallow the feedback of a later
        ;; real consumption.
        (setq dsh-emacs--queue-deleted
              (cl-remove-if-not
               (lambda (id)
                 (dsh-emacs-queue--find-id items id))
               dsh-emacs--queue-deleted))
        (dsh-emacs-queue--schedule-paint)))))

;;; ---------------------------------------------------------------------------
;;; Next-message selection / visibility and coalesced UI refresh
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-queue-next-item ()
  "Return the next pending message to display in this buffer, or nil.
Steering precedes queued input.  Hide only the transient host rows of
idle submits.  Fall back to the newest unconfirmed local preview."
  (let* ((hidden (cl-loop for entry in dsh-emacs-queue--submits
                          for id = (plist-get entry :item-id)
                          when (and id (not (plist-get entry :parked)))
                          collect id))
         (items (if hidden
                    (cl-remove-if
                     (lambda (item)
                       (member (dsh-protocol-queue-item-id item) hidden))
                     dsh-emacs--queue-items)
                  dsh-emacs--queue-items)))
    (or (cl-find 'steering items :key #'dsh-protocol-queue-item-placement)
        (cl-find 'queued items :key #'dsh-protocol-queue-item-placement)
        (cl-loop for entry in dsh-emacs-queue--submits
                 thereis (plist-get entry :preview)))))

(defun dsh-emacs-queue--paint-after-burst ()
  "Repaint Composer from the settled queue mirror."
  (setq dsh-emacs-queue--paint-timer nil)
  (dsh-emacs-composer-render))

(defun dsh-emacs-queue--schedule-paint ()
  "Schedule one Composer repaint for the current frame burst.
Further frames arriving before the timer fires (same burst) are folded
into the same repaint — see `dsh-emacs-queue--paint-timer'."
  (unless dsh-emacs-queue--paint-timer
    (let ((buf (current-buffer)))
      (setq dsh-emacs-queue--paint-timer
            (run-at-time
             0 nil
             (lambda ()
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (dsh-emacs-queue--paint-after-burst)))))))))

(defun dsh-emacs-queue--refresh-ui ()
  "Recompute Composer rows from the queue mirror.
Optimistic path (steer/delete/edit RPC success): paint right away and
drop any pending burst repaint, so our own actions stay instantaneous."
  (when (timerp dsh-emacs-queue--paint-timer)
    (cancel-timer dsh-emacs-queue--paint-timer))
  (setq dsh-emacs-queue--paint-timer nil)
  (dsh-emacs-queue--paint-after-burst))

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

(defun dsh-emacs-queue--update (item-id action &optional on-error on-success)
  "Send one `session/updateQueue' call for ITEM-ID with ACTION.
ACTION is the wire action alist (e.g. ((kind . \"remove\"))).  ON-ERROR
runs in the chat buffer when the call fails; ON-SUCCESS when it
succeeds — both with the chat buffer current.  The mirror is normally
confirmed by the following `session/control' `inbox' projection frame;
ON-SUCCESS is where this client applies our own actions OPTIMISTICALLY,
so steer / delete / edit update the next-preview hint
the instant the RPC succeeds, without waiting for the frame round-trip."

  (dsh-emacs-subagent-require 'mutate)
  (let ((session-id (dsh-emacs-queue--session-id)))
    (dsh-emacs--submit-track
     (lambda (complete)
       (dsh-emacs--rpc-async
        "session/updateQueue"
        (dsh-protocol-session-update-queue-request session-id item-id action)
        complete))
     (lambda (&optional ok value)
       ;; A live buffer may have been reassigned.  Never resolve a follow-up
       ;; prompt through the global last-selected session.
       (when (equal session-id dsh-emacs--buffer-session)
         (if ok
             (when on-success (funcall on-success value))
           (when on-error (funcall on-error value))
           (message "Queue update failed: %s"
                    (dsh-emacs-rpc-error-text value))))))))

(defun dsh-emacs-queue--delete (item &optional after-delete)
  "Remove ITEM and run AFTER-DELETE on success in the originating chat."
  (let ((id (dsh-protocol-queue-item-id (dsh-emacs-queue--current-item item))))
    (push id dsh-emacs--queue-deleted)
    (dsh-emacs-queue--update
     id (dsh-protocol-queue-remove-action)
     (lambda (_value)
       ;; Delete failed: the item is still queued, so restore the
       ;; consumption-feedback semantics.
       (setq dsh-emacs--queue-deleted
             (delete id dsh-emacs--queue-deleted)))
     (lambda (_value)
       ;; Delete succeeded: remove optimistically (the confirming frame
       ;; repaints the whole mirror) + input-line flash.
       (setq dsh-emacs--queue-items
             (cl-remove-if (lambda (it)
                             (equal id (dsh-protocol-queue-item-id it)))
                           dsh-emacs--queue-items))
       (dsh-emacs-queue--refresh-ui)
       (when after-delete (funcall after-delete))))))

(defun dsh-emacs-queue--steer (item)
  "Promote queued ITEM into the running turn (kind steer).
The removal can arrive before the RPC reply.  Silence it from dispatch
until the item leaves the queued list, or the request fails."
  (let* ((current (dsh-emacs-queue--current-item item))
         (id (dsh-protocol-queue-item-id current)))
    (dsh-emacs-subagent-require 'mutate)
    (when (member id dsh-emacs-queue--steering)
      (user-error "Already steering this message"))
    (push id dsh-emacs-queue--steering)
    (dsh-emacs-queue--update
     id (dsh-protocol-queue-steer-action)
     (lambda (_value)
       (setq dsh-emacs-queue--steering (delete id dsh-emacs-queue--steering)))
     (lambda (_value)
       ;; A newer projection owns the row even when it kept the same ID.
       (when (memq current dsh-emacs--queue-items)
         (let ((updated (copy-dsh-protocol-queue-item current)))
           (setf (dsh-protocol-queue-item-placement updated) 'steering)
           (setq dsh-emacs--queue-items
                 (cl-substitute updated current dsh-emacs--queue-items :test #'eq)))
         (dsh-emacs-queue--refresh-ui))))))

(defun dsh-emacs-queue--edit (item new-text)
  "Replace ITEM's text with NEW-TEXT (kind edit, text blocks only).
On success the mirror is updated optimistically so the hint shows the
edited preview at once; the confirming frame overwrites the mirror."
  (let ((current (dsh-emacs-queue--current-item item)))
    (dsh-emacs-queue--update
     (dsh-protocol-queue-item-id current)
     (dsh-protocol-queue-edit-action new-text)
     nil
     (lambda (_value)
       ;; A projection or another successful action replaces the struct.
       ;; Never overwrite that replacement with this older callback.
       (when (memq current dsh-emacs--queue-items)
         (let ((updated (copy-dsh-protocol-queue-item current)))
           (setf (dsh-protocol-queue-item-text updated) new-text)
           (setq dsh-emacs--queue-items
                 (cl-substitute updated current dsh-emacs--queue-items :test #'eq)))
         (dsh-emacs-queue--refresh-ui))))))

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
    (dsh-emacs-queue--steer item))
   ((not (dsh-protocol-queue-item-text-only item))
    (user-error "Cannot send queued attachments while idle"))
   (t
    (let ((text (dsh-protocol-queue-item-text item))
          (session (or dsh-emacs--buffer-session (user-error "No queue in this buffer"))))
      ;; The remove and prompt RPCs are not atomic.  Keep the literal text
      ;; recoverable even if the chat closes or a newer draft blocks rollback.
      (dsh-emacs--push-input-history text)
      (dsh-emacs-queue--delete
       item
       (lambda ()
         (when (equal session dsh-emacs--buffer-session)
           (dsh-emacs--submit-plain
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
      (dsh-emacs-queue--delete item))))

(defun dsh-emacs-queue--edit-item (item)
  "Read new text for ITEM and apply it when it is not blank.
Refuse a non-text item: the edit RPC replaces its content with one text
block, which would drop its attachments."
  (unless (dsh-protocol-queue-item-text-only item)
    (user-error "Cannot edit queued attachments"))
  (let ((text (read-string "Edit queued message: "
                           (dsh-protocol-queue-item-text item))))
    (unless (string-empty-p (string-trim text))
      (dsh-emacs-queue--edit item text))))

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
        (pcase-let ((`(,action ,item)
                     (dsh-emacs-ui-menu-read
                      (format "Queue Q%d S%d (RET or C-c s send; C-c e/d/x): "
                              (car (dsh-emacs-queue-counts))
                              (cdr (dsh-emacs-queue-counts)))
                      (dsh-emacs-ui-menu-entries items
                                                 #'dsh-emacs-queue--label)
                      'send
                      '(("C-c s" send) ("C-c e" edit)
                        ("C-c d" delete) ("C-c x" delete-all t)))))
          (pcase action
            ('send (dsh-emacs-queue--send-now item))
            ('edit (dsh-emacs-queue--edit-item item))
            ('delete (dsh-emacs-queue--delete item))
            ('delete-all (dsh-emacs-queue--delete-all items))
            (_ (user-error "Unknown queue menu action: %s" action)))))
    (quit (message "Queue manager cancelled"))))

(defun dsh-emacs-queue--disconnect ()
  "Cancel this buffer's pending queue presentation work."
  (dsh-emacs-queue--retire-submit)
  (when (timerp dsh-emacs-queue--paint-timer)
    (cancel-timer dsh-emacs-queue--paint-timer))
  (setq dsh-emacs-queue--paint-timer nil dsh-emacs--queue-items nil
        dsh-emacs-queue--steering nil
        dsh-emacs--queue-process nil dsh-emacs--queue-deleted nil))

(provide 'dsh-emacs-queue)

;;; dsh-emacs-queue.el ends here
