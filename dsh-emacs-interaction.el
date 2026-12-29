;;; dsh-emacs-interaction.el --- Question and approval interactions -*- lexical-binding: t; -*-

;; Copyright (C) 2026 vritser
;; Author: vritser
;; Version: 0.9.1
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:
;; Owns the question reader and queue, pending approval cards,
;; cancellation, timed wait claims and late answers.  Events decode and route
;; frames here; Plan reviews keep their document workflow.  The entry point
;; assembles the package and initializes session context for public commands.
;; Loading events alone supports cancellation; requests and settled projections
;; require the entry point's session context and renderer.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'crm)
(require 'dsh-emacs-protocol)
(require 'dsh-emacs-server)
(require 'dsh-emacs-faces)
(require 'dsh-emacs-notify)
(require 'dsh-emacs-subagent)
(require 'dsh-emacs-plan)

;; Cyclic transport/render seams: events requires this interaction owner,
;; while transcript rendering reads its buffer-local question projection.
(declare-function dsh-emacs-events-open-stream "dsh-emacs-events"
                  (process endpoint args name handler))
(declare-function dsh-emacs-events-close-stream "dsh-emacs-events"
                  (process stream-id))
(declare-function dsh-emacs-render-question-settled "dsh-emacs-render"
                  (call-id answers-json))
(declare-function dsh-emacs-render-approval "dsh-emacs-render" (frame))
(declare-function dsh-emacs-render--forget-approval-audit "dsh-emacs-render" (frame))
(declare-function dsh-emacs-events--host-repaint "dsh-emacs-events"
                  (&optional coalesce ids))
(declare-function dsh-emacs-events--host-needed-p "dsh-emacs-events" (&optional except))
(declare-function dsh-emacs-events--host-retire-stale-peer
                  "dsh-emacs-events" ())
(declare-function dsh-emacs-events-host-disconnect "dsh-emacs-events" ())
(defvar dsh-emacs-events--host-process)
(defvar dsh-emacs--sessions-buffer)
(declare-function dsh-emacs--chat-buffer-name "dsh-emacs" (session-id))
(defvar dsh-emacs-events--client-id)
(defvar dsh-emacs-events--dispatching)
(defvar dsh-emacs--event-process)
(defvar dsh-emacs--event-ready)
(defvar dsh-emacs--chat-buffers)

(defcustom dsh-emacs-question-skip-key "C-c C-s"
  "Key that skips the current ask question (answers it with an empty
selection, dsh web's per-question Skip) and moves to the next one.
A `C-c' prefix by default: the reader's text is the answer, so a bare
letter would make that letter untypable (and the free-text sentinel
contains several).  Bound only inside the question reader's minibuffer, so
nothing leaks into unrelated `completing-read' prompts; every question also
skips on an EMPTY input, and the key is only bound where there is a
candidate list.  Set to nil to disable the shortcut."
  :type '(choice (key-sequence :tag "Key sequence")
                 (const :tag "No shortcut" nil))
  :group 'dsh-emacs)

(defcustom dsh-emacs-question-help-display 'echo-area
  "Whether to show the question detail while answering.
`echo-area' shows the detail in the echo area without logging it; nil
disables it.  Selection and answer input are unchanged, and a question
without a detail never shows help.  Option descriptions ride along with
the completion candidates themselves (their `:annotation-function'), so
the echo area carries only the question's own detail."
  :type '(choice (const :tag "Echo area" echo-area)
                 (const :tag "No help" nil))
  :group 'dsh-emacs)

(defcustom dsh-emacs-approval-language nil
  "Language used for host-localized approval reasons.
Use a language tag such as \"zh\", \"zh-CN\" or \"en\".  nil follows
`system-messages-locale', then LC_ALL, LC_MESSAGES and LANG, ignoring
empty values.  Region tags and POSIX locales such as zh_CN.UTF-8 work.
Fallback order is the full tag, its base language, English, then the
original reason.  Only translations supplied by the host are displayed."
  :type '(choice (const :tag "Follow Emacs message locale" nil)
                 (string :tag "Language tag"))
  :group 'dsh-emacs)

;; ---------------------------------------------------------------------------
;;  User question/approval waterfall ($events) responses
;; ---------------------------------------------------------------------------
;; dsh's `ask' tool and sandbox approvals push waterfall frames
;; over the core connection's `$events' stream:
;; `user-questions/request' (questions) and `approval/request'
;; (approvals).  Each waterfall carries a host-assigned `eventId';
;; after reading the user's choice/decision the client answers
;; with an outcome via the unary endpoint POST /api/$events/result
;; (args {clientId, eventId, outcome}, where clientId comes from
;; the `$events' ready frame).  outcome.kind ∈ result (with a
;; value) / next (handed to the next taker) / rejected (with an
;; error).
;;
;; Question answer value = {answers: [{id, selected: string[],
;; custom?}]} (selected is a vector; empty when custom-only).
;; Match the host's validation rules exactly: single-select takes
;; one label or a custom (either/or), multi-select takes a set of
;; labels + optional custom, an option-less question can only give
;; a custom, and answers must cover the whole frame.  Approval
;; answer value = an ApprovalOutcome string: `allowed-once' or
;; `rejected'.  Each approval card stays actionable until answered or
;; withdrawn, independently of the question reader.
;;
;; Interaction: read every question in the MINIBUFFER in one pass —
;; options are completion candidates (ordinals shown as affixes), multi-select is
;; comma-separated; text that matches no option is itself the
;; answer, and empty input skips the question.  Prompts carry the
;; Question N/M number; once all are answered, one outcome is
;; returned for the batch.
;; Skipping one question uses only the `dsh-emacs-question-skip-key'
;; shortcut = that question is overridden with an empty selected
;; (dsh web's per-question Skip); the rest are answered normally.
;; Empty input on an option-less question also skips it.
;; C-g abandons the whole batch: it returns outcome.kind `rejected'
;; with an error body (name/message, mirroring the cancelled intent
;; kept by the old protocol) — the host withdraws the ask and the
;; ask tool call aborts; the old behavior (no answer at all) left
;; the host pending forever and the turn stuck.
;;
;; Per waterfall generation (each $events reconnect mints a new
;; ready/clientId): when a new ready arrives this side retires all
;; pending frames of the previous generation (no answer — the old
;; clientId's result is a no-op); when the host cancels a waterfall
;; (cancel frame or session end) the pending frame is retired by
;; eventId.
;;
;; The minibuffer is a single global resource: with several
;; sessions live, other streams keep delivering waterfalls while
;; one frame is being answered.  Questions share a FIFO queue, and
;; only one question is read at a time (nested completing-read calls
;; would stack different sessions' prompts in the same minibuffer
;; and overwrite each other); prompts carry the owning session's
;; identifier (the chat buffer name, e.g. [dsh: <title>]) so the user
;; knows which session asked.

(defvar dsh-emacs--question-queue nil
  "Unanswered waterfalls, including the one currently being read.
Each entry is (CHAT EVENT-ID SESSION-ID QUESTIONS WAIT TIMEOUT-ID).
CHAT is nil until a closed session reopens on this connection.")

(defvar dsh-emacs--approval-queue nil
  "Live approval plists, newest first.  Each delivery has its own identity.
:event-id identifies the waterfall, :session-id its session and :chat
the owning buffer (nil while detached).  :request holds the decoded
request and :display-reason the translation selected on arrival.
Only live cards in state pending, sending or failed stay in the queue.")

(defun dsh-emacs--question-find (event-id)
  "Return the unanswered question delivery for EVENT-ID, even if detached."
  (cl-find event-id dsh-emacs--question-queue :key #'cadr :test #'equal))

(defun dsh-emacs--approval-find (event-id)
  "Return the live approval for waterfall EVENT-ID, if any."
  (cl-find-if (lambda (frame) (equal event-id (plist-get frame :event-id)))
              dsh-emacs--approval-queue))

(defun dsh-emacs--chat-has-approvals-p ()
  "Return non-nil if this chat owns any live approvals."
  (cl-some (lambda (frame) (eq (current-buffer) (plist-get frame :chat)))
           dsh-emacs--approval-queue))

(defun dsh-emacs--chat-has-actionable-approvals-p ()
  "Return non-nil when this chat owns an approval that accepts a decision."
  (cl-some (lambda (frame)
             (and (eq (current-buffer) (plist-get frame :chat))
                  (memq (plist-get frame :state) '(pending failed))))
           dsh-emacs--approval-queue))

(defvar dsh-emacs--interaction-active nil
  "Identity occupying the question prompt slot, or nil.
Dynamically bound to (question . EVENT-ID) for a question waterfall,
or (late-answer) while the late-answer picker and reader run.  It owns only
the synchronous interaction; a timed question's wait claim can outlive it.")

(defvar dsh-emacs--waterfall-cancelled-event-id nil
  "Event id whose reader was interrupted by withdrawal or chat closure.
Bound by the interaction drain for each frame, so no stale outcome is sent.")

(defvar-local dsh-emacs--session-questions nil
  "Latest `userQuestions' projection view of this chat's session, or nil.
A `dsh-protocol-user-questions' struct: the timed `ask_user_question' calls
still answerable and the ones already settled (dsh 0.2.0).  It is the only
source for a question whose foreground waterfall is gone, so
`dsh-emacs-answer-question' reads it and a settled transcript card can be
completed from it.")

(defun dsh-emacs--session-questions-apply (questions)
  "Merge decoded question projection QUESTIONS by sequence for this chat.
Nil resets the mirror on a new host generation.  Capability absence retains
its sequence, so an older update cannot restore stale questions.
A newly settled call also completes its transcript ask row, so a late answer
is recorded on the card that asked the question."
  (let ((seq (and questions (dsh-protocol-user-questions-seq questions)))
        (previous (and dsh-emacs--session-questions
                       (dsh-protocol-user-questions-seq
                        dsh-emacs--session-questions))))
    (when (or (not (integerp seq)) (not (integerp previous))
              (>= seq previous))
      (setq dsh-emacs--session-questions questions)
      (dolist (settled (and questions
                            (dsh-protocol-user-questions-settled questions)))
        (dsh-emacs-render-question-settled
         (dsh-protocol-settled-question-call-id settled)
         (dsh-protocol-question-answers-json
          (dsh-protocol-settled-question-answers settled)))))))

(defun dsh-emacs--waterfall-cancelled-p ()
  "Non-nil when the current question reader must discard its answers."
  (and (eq (car-safe dsh-emacs--interaction-active) 'question)
       (equal (cdr dsh-emacs--interaction-active)
              dsh-emacs--waterfall-cancelled-event-id)))

(defvar dsh-emacs--question-deadlines nil
  "Blocking question clocks, oldest first, keyed by waterfall event ID.
These run even in the queue.  A timeout ID can only watch or hold a
deadline, never answer a question or claim a timed tool wait.")

(defun dsh-emacs--question-clock-for-event (event-id)
  "Find the clock belonging to waterfall EVENT-ID."
  (cl-find event-id dsh-emacs--question-deadlines
           :key (lambda (c) (plist-get c :event)) :test #'equal))

(defun dsh-emacs--question-deadline-tick (clock)
  "Update CLOCK's display without settling the question locally."
  (when (memq clock dsh-emacs--question-deadlines)
    (let* ((expires (plist-get clock :expires))
           (seconds (and (numberp expires)
                         (ceiling (- expires (float-time)))))
           (done (or (eq expires 'held) (and seconds (<= seconds 0))))
           (label (cond ((eq expires 'held) "No deadline")
                        ((null seconds) "Timed question")
                        ((<= seconds 0) "Deadline reached")
                        (t (format "Question %ds" seconds)))))
      (when (and done (plist-get clock :timer))
        (cancel-timer (plist-get clock :timer))
        (setf (plist-get clock :timer) nil))
      (unless done
        (setq label (concat label (if (plist-get clock :holding)
                                      " · Holding…"
                                    " · C-c C-t to hold"))))
      (setf (plist-get clock :label) label)
      (when-let* ((overlay (plist-get clock :overlay)))
        (overlay-put overlay 'before-string
                     (propertize (concat "[" label "] ") 'face 'warning)))
      (force-mode-line-update t))))

(defun dsh-emacs--question-stop-watch (event-id)
  "Release the clock and observer for waterfall EVENT-ID, if present."
  (when-let* ((clock (dsh-emacs--question-clock-for-event event-id)))
    (setq dsh-emacs--question-deadlines (delq clock dsh-emacs--question-deadlines))
    (when-let* ((timer (plist-get clock :timer))) (cancel-timer timer))
    (when-let* ((overlay (plist-get clock :overlay))) (delete-overlay overlay))
    (force-mode-line-update t)
    (when-let* ((stream (plist-get clock :stream)))
      (dsh-emacs-events-close-stream (car stream) (cdr stream)))))

(defun dsh-emacs--question-timeout-frame (clock value)
  "Apply watchTimeout VALUE to CLOCK while its delivery still exists.
A stream end does not withdraw a question.  Keep the observed deadline
until the Host confirms a hold, cancels the request or gets an answer."
  (when (memq clock dsh-emacs--question-deadlines)
    (if (null value)
        (setf (plist-get clock :stream) nil)
      (pcase (dsh-protocol-question-timeout--from-alist value)
        ('held (setf (plist-get clock :expires) 'held))
        ((and (pred numberp) ms)
         (unless (plist-get clock :expires)
           (setf (plist-get clock :expires) (+ (float-time) (/ ms 1000.0))
                 (plist-get clock :timer)
                 (run-at-time 1 1 #'dsh-emacs--question-deadline-tick clock)))))
      (dsh-emacs--question-deadline-tick clock))))

(defun dsh-emacs--question-watch-open (clock process)
  "Open CLOCK's deadline observer on PROCESS once CHAT is socket-ready."
  (let ((chat (plist-get clock :chat)))
    (when (and (memq clock dsh-emacs--question-deadlines)
               process
               (not (plist-get clock :stream))
               (not (eq (plist-get clock :expires) 'held))
               (buffer-live-p chat)
               (buffer-local-value 'dsh-emacs--event-ready chat))
      ;; An unavailable observer must not prevent the question from opening.
      (condition-case err
          (when-let* ((stream
                       (dsh-emacs-events-open-stream
                        process "userQuestions/watchTimeout"
                        (plist-get clock :args)
                        "userQuestions/watchTimeout"
                        (apply-partially #'dsh-emacs--question-timeout-frame clock))))
            (setf (plist-get clock :stream) (cons process stream)))
        (error (message "Could not watch question deadline: %s"
                        (error-message-string err)))))))

(defun dsh-emacs--question-watch-timeout (chat event-id session-id timeout-id)
  "Observe TIMEOUT-ID from delivery EVENT-ID for CHAT and SESSION-ID."
  (let* ((args (dsh-protocol-question-timeout-request session-id timeout-id))
         (clock (list :event event-id :chat chat :args args :expires nil
                      :timer nil :label nil :stream nil :overlay nil :holding nil))
         (process (buffer-local-value 'dsh-emacs--event-process chat)))
    (setq dsh-emacs--question-deadlines
          (nconc dsh-emacs--question-deadlines (list clock)))
    (dsh-emacs--question-deadline-tick clock)
    (dsh-emacs--question-watch-open clock process)))

(defun dsh-emacs--question-watch-reopen (chat)
  "Resume unobserved deadline watches for CHAT after its socket handshake."
  (when (buffer-live-p chat)
    (let ((process (buffer-local-value 'dsh-emacs--event-process chat)))
      (dolist (clock dsh-emacs--question-deadlines)
        (when (eq (plist-get clock :chat) chat)
          (let ((stream (plist-get clock :stream)))
            (when (and (consp stream) (processp (car stream))
                       (not (process-live-p (car stream))))
              (setf (plist-get clock :stream) nil)))
          (unless (plist-get clock :stream)
            (dsh-emacs--question-watch-open clock process)))))))

(defun dsh-emacs--question-clock-expired-p (clock)
  "Return non-nil when CLOCK's numeric deadline has been reached."
  (let ((expires (plist-get clock :expires)))
    (and (numberp expires) (<= expires (float-time)))))

(defun dsh-emacs--question-clock ()
  "Return the clock shown in this question reader or chat.
A held or locally expired question must not hide the next live deadline in
the same chat.  When none is live, an expired deadline takes precedence over
a held one."
  (if (minibufferp)
      (when (eq (car-safe dsh-emacs--interaction-active) 'question)
        (dsh-emacs--question-clock-for-event (cdr dsh-emacs--interaction-active)))
    (let (expired held)
      (catch 'live
        (dolist (clock dsh-emacs--question-deadlines)
          (when (eq (plist-get clock :chat) (current-buffer))
            (cond
             ((eq (plist-get clock :expires) 'held)
              (unless held (setq held clock)))
             ((dsh-emacs--question-clock-expired-p clock)
              (unless expired (setq expired clock)))
             (t (throw 'live clock)))))
        (or expired held)))))

(defun dsh-emacs-hold-question ()
  "Remove the current blocking question's time limit without answering it.
In a chat, target the oldest timed question shown in its mode line."
  (interactive)
  (let ((clock (dsh-emacs--question-clock)))
    (unless clock (user-error "No blocking question deadline here"))
    (cond
     ((eq (plist-get clock :expires) 'held) (message "Question has no deadline"))
     ((plist-get clock :holding) (message "Waiting for deadline confirmation"))
     (t
      (setf (plist-get clock :holding) t)
      (dsh-emacs--question-deadline-tick clock)
      (condition-case err
          (dsh-emacs--rpc-async
           "userQuestions/holdTimeout" (plist-get clock :args)
           (lambda (ok value)
             (when (memq clock dsh-emacs--question-deadlines)
               (setf (plist-get clock :holding) nil)
               (cond ((and ok (eq value t)) (setf (plist-get clock :expires) 'held))
                     ((not (eq (plist-get clock :expires) 'held))
                      (if ok
                          (message "Question deadline no longer available")
                        (message "Could not hold question deadline: %s" value))))
               (dsh-emacs--question-deadline-tick clock))))
        ((error quit)
         (setf (plist-get clock :holding) nil)
         (dsh-emacs--question-deadline-tick clock)
         (signal (car err) (cdr err))))))))

(defun dsh-emacs--interaction-minibuffer-exit ()
  "Resume pending questions after the outermost minibuffer has unwound."
  ;; The hook runs for every nested minibuffer exit; only depth 1 means no
  ;; reader is still unwinding, so the next prompt can start safely.
  (when (= (minibuffer-depth) 1)
    (remove-hook 'minibuffer-exit-hook #'dsh-emacs--interaction-minibuffer-exit)
    (when dsh-emacs--question-queue
      (dsh-emacs--server-run-later 0 nil #'dsh-emacs--interaction-drain))))

(defun dsh-emacs--interaction-drain ()
  "Read attached questions in order while the minibuffer is available."
  (cond
   ((or dsh-emacs--interaction-active (null dsh-emacs--question-queue)))
   ;; Both a new delivery and a reopened chat can start a reader.  Leave
   ;; the dispatcher free to consume a remote cancel in either case.
   ((bound-and-true-p dsh-emacs-events--dispatching)
    (dsh-emacs--server-run-later 0 nil #'dsh-emacs--interaction-drain))
   ((> (minibuffer-depth) 0)
    (add-hook 'minibuffer-exit-hook #'dsh-emacs--interaction-minibuffer-exit))
   (t
    (cl-loop for frame = (cl-find-if #'car dsh-emacs--question-queue)
             while frame do
             (let ((dsh-emacs--interaction-active (cons 'question (cadr frame)))
                   (dsh-emacs--waterfall-cancelled-event-id nil))
               (dsh-emacs--question-answer frame))))))


(defun dsh-emacs--question-session-label (session-id)
  "Label identifying SESSION-ID in question prompts.
Prefers the live chat buffer's name (the title-based \"dsh: <title>\"
form); uses `dsh-emacs--chat-buffer-name' when loaded, then the raw id.
Long labels are truncated so the minibuffer prompt stays readable; a nil
SESSION-ID (direct test calls) yields an empty label."
  (let* ((buf (and session-id
                   (boundp 'dsh-emacs--chat-buffers)
                   (hash-table-p dsh-emacs--chat-buffers)
                   (gethash session-id dsh-emacs--chat-buffers)))
         (label (cond
                 ((and buf (buffer-live-p buf)) (buffer-name buf))
                 (session-id
                  (or (and (fboundp 'dsh-emacs--chat-buffer-name)
                           (dsh-emacs--chat-buffer-name session-id))
                      session-id))
                 (t ""))))
    (if (> (length label) 40)
        (concat (substring label 0 37) "…")
      label)))

(defun dsh-emacs--events-result-async (client-id event-id outcome callback)
  "Answer a `$events' waterfall: send OUTCOME for EVENT-ID on CLIENT-ID.
OUTCOME is the wire `outcome' object (an alist whose `kind' is
`result' with a `value', `next', or `rejected' with an `error' body).
The answer goes as a one-shot unary RPC to POST /api/$events/result with
args {clientId, eventId, outcome} (rpc.md §3.3).  CALLBACK receives
(ok-p . value-or-error) like `dsh-emacs--rpc-async'.  A
`gateway/interactions-forbidden' reply means the login Peer changed:
retire the stale core stream and let its reconnect bring pending
waterfalls back before calling CALLBACK."
  (dsh-emacs--rpc-async
   "$events/result"
   (dsh-protocol-events-result-request client-id event-id outcome)
   (lambda (ok value)
     (if (and (not ok)
              (equal "gateway/interactions-forbidden"
                     (dsh-protocol-rpc-error-code
                      (dsh-protocol-rpc-error--from-alist value))))
         (progn
           (dsh-emacs-events--host-retire-stale-peer)
           (funcall callback ok value)
           (message "dsh: event connection expired; reconnecting"))
       (funcall callback ok value)))))

(defun dsh-emacs--question-answer (frame)
  "Read and answer one question FRAME for its owning chat.
Called with the shared interaction slot held.  The answer goes to
`$events/result' carrying the current `$events' generation's client-id.
A timed frame claims its foreground wait before reading, so the host cannot
expire the question out from under the user.  A submitted answer keeps the
claim until its asynchronous response arrives; other exits release it."
  (pcase-let* ((`(,chat ,event-id ,session-id ,raw-questions ,wait . ,_) frame)
               (questions (dsh-protocol--list raw-questions))
               (claim nil) (answers nil)
               (submitted nil))
    (unwind-protect
        (condition-case err
            (progn
              (unwind-protect
                  (progn
                    (when (and wait (dsh-protocol-question-wait-timed wait))
                      (setq claim
                            (dsh-emacs--question-claim-wait
                             chat session-id
                             (dsh-protocol-question-wait-call-id wait))))
                    ;; Emacs restores the reader's original buffer on exit.
                    ;; The chat and its socket can both disappear mid-read.
                    (when (and (buffer-live-p chat)
                               (not (dsh-emacs--waterfall-cancelled-p)))
                      (setq answers
                            (with-temp-buffer
                              (dsh-emacs--collect-question-answers
                               questions session-id)))))
                ;; Retire before sending.  On interruption the chat detached
                ;; the frame for reopening or the host already removed it.
                (unless (dsh-emacs--waterfall-cancelled-p)
                  (setq dsh-emacs--question-queue
                        (delq frame dsh-emacs--question-queue))
                  (dsh-emacs--question-stop-watch event-id)))
              (cond
               ((dsh-emacs--waterfall-cancelled-p)
                (unless (memq frame dsh-emacs--question-queue)
                  (message "Question was answered elsewhere")))
               (answers
                (dsh-emacs--events-result-async
                 dsh-emacs-events--client-id event-id
                 (dsh-protocol-question-result-outcome answers)
                 (lambda (ok value)
                   (unwind-protect
                       (if ok
                           (message "Answered %d question(s)" (length answers))
                         (message "Question response not accepted (%s)" value))
                     (dsh-emacs--question-release-wait claim)
                     (setq claim nil))))
                (setq submitted t))
               (t (dsh-emacs--question-decline event-id))))
          (quit
           (unless (equal event-id dsh-emacs--waterfall-cancelled-event-id)
             (dsh-emacs--question-decline event-id)))
          (error
           (message "dsh question error: %S" err)
           ;; The host waits for an outcome even when reading failed (for
           ;; example, a nested minibuffer made the reader signal).  Decline
           ;; unless an answer already went out or the host cancelled it.
           (unless (or submitted
                       (equal event-id dsh-emacs--waterfall-cancelled-event-id))
             (condition-case fallback
                 (dsh-emacs--question-decline event-id)
               (error (message "dsh question decline error: %S" fallback))))))
      (unless submitted
        (dsh-emacs--question-release-wait claim)))))

(defun dsh-emacs--question-claim-wait (chat session-id call-id)
  "Claim the timed foreground wait of CALL-ID on CHAT while it is being read.
The host suspends the wait's deadline while a client holds the
`userQuestions/attachWait' stream (dsh 0.2.0), so an answer prompt cannot be
expired and closed out from under the user.  Returns a (PROCESS . STREAM-ID)
token for `dsh-emacs--question-release-wait', or nil when there is nothing to
claim — no live socket, or no named call."
  (when (and (buffer-live-p chat)
             (stringp call-id)
             (not (string-empty-p call-id)))
    (with-current-buffer chat
      (let ((process dsh-emacs--event-process))
        (when (process-live-p process)
          (let ((stream
                 (dsh-emacs-events-open-stream
                  process "userQuestions/attachWait"
                  (dsh-protocol-question-wait-request session-id call-id)
                  "userQuestions/attachWait"
                  (lambda (_value) nil))))
            (and stream (cons process stream))))))))

(defun dsh-emacs--question-release-wait (claim)
  "Release a CLAIM made by `dsh-emacs--question-claim-wait'.
Closing the stream reschedules the host's original deadline, which can
already have passed.  Submitted answers must hold it until acknowledgement.
Safe on nil."
  (when claim
    (dsh-emacs-events-close-stream (car claim) (cdr claim))))

(defconst dsh-emacs--question-skip-label "Skip this question"
  "Internal sentinel for skipping one question with an empty selection.
The skip command returns it directly; it is not a visible candidate.")

;; Bound by `dsh-emacs--question-choice' around its reader, so the helper
;; functions below stay parameterless and the reader sees one context.
(defvar dsh-emacs--question-where nil
  "Prompt prefix of the question being read (session and question number).")

(defvar dsh-emacs--question-text nil
  "Text of the question being read.")

(defvar dsh-emacs--question-hint nil
  "Input hint appended to the question prompt.")

(defvar dsh-emacs--question-roster nil
  "Plain option labels of the question being read.")

(defvar dsh-emacs--question-options nil
  "Option structs of the question being read.")

(defvar dsh-emacs--question-current nil
  "Protocol struct of the question being read.")

(defvar dsh-emacs--question-multi nil
  "Whether the question being read selects multiple options.")

(defun dsh-emacs--question-pick-labels (labels)
  "Return LABELS numbered from 1, the answer form for typed numbers.
The reader displays the ordinal as a completion affix, but a comma-separated
answer can still name options by number as well as by label."
  (cl-loop for label in labels for n from 1
           collect (format "%d. %s" n label)))

(defun dsh-emacs--question-prefix-label (prefix labels)
  "Return the single LABELS entry PREFIX unambiguously starts, or nil.
Matching ignores case, so a typed `alph' finds `Alpha'.  `require-match' is
nil in the reader, so completion may hand back an unexpanded prefix instead
of the candidate; an ambiguous prefix stays unresolved on purpose, so the
text is never mapped to the wrong option."
  (let ((hits (cl-remove-if-not
               (lambda (label)
                 (and (<= (length prefix) (length label))
                      (eq t (compare-strings prefix 0 nil label 0 (length prefix)
                                             t))))
               labels)))
    (and (= 1 (length hits)) (car hits))))

(defun dsh-emacs--question-numbered-label (number labels)
  "Return the LABELS entry NUMBER refers to, or nil.
NUMBER is a bare option number.  The numbered forms are matched in
order, so `2' finds `2. Version' even when the label itself is numeric, and
an out-of-range number matches nothing."
  (let (found)
    (dolist (candidate (dsh-emacs--question-pick-labels labels) found)
      (unless found
        (when (and (string-prefix-p (concat number ". ") candidate)
                   (string-match "\\`[0-9]+\\. \\(.+\\)\\'" candidate))
          ;; The numbered form was built from the label, so the tail is it.
          (setq found (match-string 1 candidate)))))))

(defun dsh-emacs--question-label-of (picked labels)
  "Return the plain LABELS entry PICKED names, or nil.
PICKED is a candidate string, a bare option number, a label, an
unambiguous prefix of a label, or a numbered prefix such as \"2. \".
An exact label wins over an unambiguous prefix, and both win over
stripping a numbered prefix, so a label that starts with \"<number>. \"
still round-trips; a bare number or a number with no label addresses the
option at that position, because `completing-read-multiple' can hand back
an element the completion engine left unexpanded."
  (or (cl-find picked labels :test #'equal)
      (dsh-emacs--question-prefix-label picked labels)
      (let ((plain
             (cond
              ((string-match "\\`[0-9]+\\. \\(.+\\)\\'" picked)
               (dsh-emacs--question-label-of (match-string 1 picked) labels))
              ((string-match "\\`\\([0-9]+\\)\\. ?\\'" picked)
               (dsh-emacs--question-numbered-label
                (match-string 1 picked) labels))
              ((string-match "\\`\\([0-9]+\\)\\'" picked)
               (dsh-emacs--question-numbered-label picked labels)))))
        (and plain (cl-find plain labels :test #'equal)))))

(defvar-local dsh-emacs--question-echo-message nil
  "Last echo-area detail this question reader showed.")

(defun dsh-emacs--question-echo (text)
  "Show TEXT as this reader's echo-area help, without logging it.
Re-showing the same text stays quiet so repeated commands do not spam the
echo area; an empty TEXT clears help this reader owns."
  (cond
   ((or (null dsh-emacs-question-help-display) (string-empty-p text))
    (when (and dsh-emacs--question-echo-message
               (equal (current-message) dsh-emacs--question-echo-message))
      (message nil))
    (setq dsh-emacs--question-echo-message nil))
   ((equal text dsh-emacs--question-echo-message))
   (t
    (setq dsh-emacs--question-echo-message text)
    (let ((inhibit-message t)
          (message-log-max nil))
      (message "%s" text)))))

(defun dsh-emacs--question-echo-cleanup ()
  "Clear echo-area help this reader owns, leaving other messages alone."
  (when (and dsh-emacs--question-echo-message
             (equal (current-message) dsh-emacs--question-echo-message))
    (message nil))
  (setq dsh-emacs--question-echo-message nil))

(defun dsh-emacs--question-affixation (candidates)
  "Number CANDIDATES and append their option descriptions.
CANDIDATES are the plain option labels; the ordinal is display-only, so a
frontend completes with the label and deleting it leaves an empty answer
instead of a stale \"N. \" prefix.  Each description carries
`dsh-emacs-meta-face', matching the ask card."
  (mapcar
   (lambda (candidate)
     (let* ((position (cl-position candidate dsh-emacs--question-roster
                                   :test #'equal))
            (option (cl-find candidate dsh-emacs--question-options
                             :key #'dsh-protocol-question-option-label
                             :test #'equal))
            (description (and option
                              (dsh-protocol-question-option-description option)))
            (suffix (if (or (null description)
                            (string-empty-p description))
                        ""
                      (propertize (format "  %s" description)
                                  'face 'dsh-emacs-meta-face))))
       (list candidate
             (if position (format "%d. " (1+ position)) "")
             suffix)))
   candidates))

(defun dsh-emacs--question-completion-table (labels)
  "Completion table over plain LABELS that also accepts option numbers.
A typed number or numbered prefix is resolved through
`dsh-emacs--question-label-of', so \"1\", \"1. \" and \"1. Alpha\" complete
to \"Alpha\"; the reader displays the ordinal separately through
`dsh-emacs--question-affixation'.  The table pins the incoming order."
  (lambda (string pred action)
    (if (eq action 'metadata)
        '(metadata (display-sort-function . identity)
                   (cycle-sort-function . identity))
      (let* ((trimmed (string-trim string))
             (target (or (dsh-emacs--question-label-of trimmed labels)
                         trimmed)))
        (complete-with-action action labels target pred)))))

(defun dsh-emacs--question-skip-command ()
  "Skip the current question with an empty selection.
Bound from `dsh-emacs-question-skip-key' in the reader's minibuffer."
  (interactive)
  (throw 'dsh-emacs--question-command dsh-emacs--question-skip-label))

(defun dsh-emacs--question-reader-keymap ()
  "Return the reader's minibuffer keymap: the current local map plus the
skip shortcut (`dsh-emacs-question-skip-key', default `C-c C-s'), so
nothing leaks into unrelated `completing-read' prompts.  The typed text is the
answer itself (comma-separated options, see `crm-separator'), so no key
is remapped and completion keep working."
  (let ((map (copy-keymap (current-local-map))))
    (when (dsh-emacs--question-clock)
      (define-key map (kbd "C-c C-t") #'dsh-emacs-hold-question))
    (when dsh-emacs-question-skip-key
      (define-key map (if (stringp dsh-emacs-question-skip-key)
                          (kbd dsh-emacs-question-skip-key)
                        dsh-emacs-question-skip-key)
                  #'dsh-emacs--question-skip-command))
    map))

(defun dsh-emacs--question-clear-clock ()
  "Remove the prompt decoration before the next question in this batch."
  (when-let* ((clock (dsh-emacs--question-clock))
              (overlay (plist-get clock :overlay)))
    (delete-overlay overlay)
    (setf (plist-get clock :overlay) nil)))

(defun dsh-emacs--question-reader-setup ()
  "Install the reader's keymap, candidate affixes and echo-area help.
Everything is minibuffer-local, so no other `completing-read' sees it.  The
prompt is preselected instead of the first candidate: an empty answer means
\"skip\", and a frontend that preselects the first row would otherwise turn
a bare RET into an answer.  The same setup also serves the nested free-text
read, where there is no question context to show."
  ;; Keep our own previous text out of the way, but never clear a message
  ;; this reader did not write.
  (when (and dsh-emacs--question-echo-message
             (equal (current-message) dsh-emacs--question-echo-message))
    (message nil))
  (setq-local dsh-emacs--question-echo-message nil)
  (when (boundp 'vertico-preselect)
    (setq-local vertico-preselect 'prompt))
  (setq-local completion-extra-properties
              (list :affixation-function #'dsh-emacs--question-affixation))
  (use-local-map (dsh-emacs--question-reader-keymap))
  (when-let* ((clock (dsh-emacs--question-clock)))
    ;; Leave the prompt text and the user's editable answer untouched.
    (setf (plist-get clock :overlay)
          (make-overlay (point-min) (minibuffer-prompt-end)))
    (dsh-emacs--question-deadline-tick clock)
    (add-hook 'minibuffer-exit-hook #'dsh-emacs--question-clear-clock nil t))
  (add-hook 'minibuffer-exit-hook #'dsh-emacs--question-echo-cleanup nil t)
  (dsh-emacs--question-echo
   (let ((question dsh-emacs--question-current)
         detail)
     (when (dsh-protocol-question-p question)
       (setq detail (dsh-protocol-question-detail question)))
     (if (or (null detail) (string-empty-p detail)) "" detail)))
  nil)

(defun dsh-emacs--question-answer-values (picked labels)
  "Return PICKED resolved to LABELS entries, in the question's option order.
Each element is a candidate, a bare number, a label, or a label prefix; an
element that names no option is left as the typed text, so the caller can
tell `every value is an option` from `the user is answering in text`, and
never silently drops part of the answer.  The answer follows the order the
question offered the options, not the order they were typed."
  (let ((values (mapcar (lambda (value)
                          (let ((value (if (stringp value)
                                           (string-trim value)
                                         value)))
                            (or (dsh-emacs--question-label-of value labels)
                                value)))
                        picked)))
    (cl-stable-sort values #'< :key (lambda (value)
                                      (or (cl-position value labels :test #'equal)
                                          most-positive-fixnum)))))

(defun dsh-emacs--question-read-multiple (labels)
  "Read one comma-separated answer over LABELS.
Returns the selected candidate strings, the free-text sentinel, or nil for
an empty answer.  Candidates are the plain labels; the reader shows their
ordinals through `dsh-emacs--question-affixation', so completing inserts the
label and deleting it leaves an empty answer.  `require-match' is nil on
purpose: the answer is typed text, so an empty minibuffer must stay empty (a
mandatory match lets a frontend turn a bare RET into its preselected
candidate) and an unknown value is better treated as a free-text answer than
rejected.  C-g propagates.
The completion table carries identity sort metadata: the ordinal is the
option's position in the question, so a frontend must not reorder the list
(the default ranking is by history, length and alphabet, which scrambles the
items and differs from question to question).  CRM hands the collection on to
the frontend through `crm--collection-fn', which passes this metadata
through."
  (catch 'dsh-emacs--question-command
    (minibuffer-with-setup-hook #'dsh-emacs--question-reader-setup
      (completing-read-multiple
       (concat dsh-emacs--question-where dsh-emacs--question-text
               (or dsh-emacs--question-hint "") ": ")
       (dsh-emacs--question-completion-table labels)
       nil nil nil nil nil))))

(defun dsh-emacs--question-choose (labels)
  "Read one answer over LABELS.
The prompt carries the question and the candidates carry their own
descriptions.  An empty input is a skip, and anything that names no option
is the user's own text."
  (catch 'answer
    (let ((picked (dsh-emacs--question-read-multiple labels)))
      (cond
       ((equal picked dsh-emacs--question-skip-label)
        (throw 'answer :skip))
       ((null picked) :skip)
       (t
        (let* ((values (dsh-emacs--question-answer-values picked labels))
               (options (cl-remove-if-not (lambda (value)
                                            (cl-member value labels :test #'equal))
                                          values)))
          (cond
           ((cl-every #'string-empty-p values)
            ;; Whitespace only: treat it as the empty answer, not as a
            ;; custom reply made of spaces.
            :skip)
           ((null options)
            ;; Names no option: the text is the answer, like an unmatched
            ;; input at any completion prompt.
            (throw 'answer (cons :custom (string-join picked ", "))))
           ((/= (length options) (length values))
            ;; Only part of it names options; treating it as a selection
            ;; would silently drop the rest, so the whole input is the text.
            (throw 'answer (cons :custom (string-join picked ", "))))
           (dsh-emacs--question-multi
            (cons :selected options))
           (t
            (cons :one (car options))))))))))

(defun dsh-emacs--question-choice (question &optional index total session-id)
  "Read one answer to QUESTION as ((id . ID) (selected . LABELS) ...).
QUESTION accepts a protocol struct or legacy wire alist.  INDEX/TOTAL
and SESSION-ID identify the question and its owning session in the prompt.
Multiple selection is one comma-separated answer (for example `2,3'):
the options are the candidates and their ordinals are display affixes, so
typing a number still answers but completing inserts the plain label.  An
empty input skips the question, and any text that names no option is itself the answer (like an
unmatched input at any completion prompt).  Single selection uses the first
value when several are given.  Every question is answered by one minibuffer read, so the reader is
never reopened per key.  The skip key
(`dsh-emacs-question-skip-key') answers with an empty selection and C-g
abandons the whole waterfall.  Questions without options read free text,
with empty input meaning skip.  The question detail shows in the echo
area; each option's description rides along with its candidate."
  (let* ((question (dsh-protocol--struct
                    #'dsh-protocol-question-p
                    #'dsh-protocol-question--from-alist question))
         (id (dsh-protocol-question-id question))
         (text (let ((text (dsh-protocol-question-text question)))
                 (if (and (stringp text) (not (string-empty-p text)))
                     text
                   "Question")))
         (options (dsh-protocol-question-options question))
         (labels (mapcar #'dsh-protocol-question-option-label options))
         (dsh-emacs--question-roster labels)
         (dsh-emacs--question-current question)
         (dsh-emacs--question-options options)
         (dsh-emacs--question-multi
          (dsh-protocol-question-multi-select question))
         ;; The session label is redundant in the asking buffer.
         (same-buffer (equal (buffer-local-value 'dsh-emacs--buffer-session
                                                 (window-buffer))
                             session-id))
         (dsh-emacs--question-where
          (concat
           (if (and session-id (not (string-empty-p session-id))
                    (not same-buffer))
               (format "[%s] " (dsh-emacs--question-session-label session-id))
             "")
           (if index (format "Question %d/%d — " index total) "")))
         (dsh-emacs--question-text text)
         (dsh-emacs--question-hint
          (if (null labels)
              " (empty input = skip)"
            (if dsh-emacs--question-multi
                " (2,3 or names, or your own text; empty = skip)"
              " (a name or your own text; empty = skip)"))))
    (if (null labels)
        (let ((custom
               (string-trim
                (minibuffer-with-setup-hook #'dsh-emacs--question-reader-setup
                  (read-string (format "%s%s%s: "
                                       dsh-emacs--question-where text
                                       dsh-emacs--question-hint))))))
          (dsh-protocol-question-answer-request
           id [] (unless (string-empty-p custom) custom)))
      (let ((answer (dsh-emacs--question-choose labels)))
        (pcase answer
          (:skip
           (when (and index total)
             (message "Question %d/%d skipped" index total))
           (dsh-protocol-question-answer-request id []))
          (`(:custom . ,custom)
           (dsh-protocol-question-answer-request id [] custom))
          (`(:selected . ,selected)
           (dsh-protocol-question-answer-request id selected))
          (`(:one . ,label)
           (dsh-protocol-question-answer-request id (list label)))
          (_ (error "Unhandled question answer: %S" answer)))))))

(defun dsh-emacs--question-preview-item (id text detail multi options)
  "Build one local preview question; no wire payload is involved.
ID/TEXT/DETAIL are strings, MULTI says whether several options may be
picked, and OPTIONS is a list of (LABEL . DESCRIPTION) pairs.  Values go
in through the protocol accessors, so this local sample never spells a
wire field name."
  (let ((question (dsh-protocol-question--from-alist nil)))
    (setf (dsh-protocol-question-id question) id
          (dsh-protocol-question-text question) text
          (dsh-protocol-question-detail question) detail
          (dsh-protocol-question-multi-select question) multi
          (dsh-protocol-question-options question)
          (mapcar (pcase-lambda (`(,label . ,description))
                    (let ((option (dsh-protocol-question-option--from-alist nil)))
                      (setf (dsh-protocol-question-option-label option) label
                            (dsh-protocol-question-option-description option)
                            description)
                      option))
                  options))
    question))

(defun dsh-emacs--collect-question-answers (questions &optional session-id)
  "Answer QUESTIONS one at a time from the minibuffer: each question's
options are the completion candidates (`dsh-emacs--question-choice',
with its INDEX/TOTAL in the prompt), in frame order.  SESSION-ID (when
given) labels every prompt with the owning session.  Returns the answer
alists in frame order.  Empty free text skips an option-less question;
C-g propagates to the caller, which declines the waterfall."
  (let ((total (length questions))
        (answers nil)
        (n 0))
    (catch 'abort
      (dolist (q questions)
        (setq n (1+ n))
        (when (dsh-emacs--waterfall-cancelled-p)
          (throw 'abort nil))
        (let ((answer (dsh-emacs--question-choice q n total session-id)))
          (if (null answer) (throw 'abort nil)
            (push answer answers))))
      (reverse answers))))

;;;###autoload (autoload 'dsh-emacs-question-preview "dsh-emacs" nil t)
(defun dsh-emacs-question-preview ()
  "Try the ask reader locally, without sending an RPC.
Presents a three-question batch — a multi-select with option
descriptions, a single-select, and an option-less free-text question — so
one run shows every prompt shape and the \"Question N/M\" framing.  The
answers of the whole batch are echoed the way the RPC outcome would carry
them."
  (interactive)
  (message "Preview answers: %S"
           (dsh-emacs--collect-question-answers
            (list (dsh-emacs--question-preview-item
                   "preview-1" "What should this update include?"
                   "Multi-select: pick several (2,3), or type your own answer."
                   t
                   '(("UI" . "Show the current option's description here.")
                     ("Regression tests" . "Cover multi-select and free text.")
                     ("Docs" . "Update usage notes and the decision record.")))
                  (dsh-emacs--question-preview-item
                   "preview-2" "How should the change be verified?"
                   "Single select: pick one option, or type your own answer."
                   nil
                   '(("Run scripts/verify.sh" . "Parens, tests, compile pass.")
                     ("Click through the GUI only" . "Walk the path by hand.")))
                  (dsh-emacs--question-preview-item
                   "preview-3" "Anything else to add?"
                   "No options: empty input skips, text is the answer."
                   nil nil)))))

(cl-defun dsh-emacs--question-requested (chat event-id session-id questions
                                          &optional wait timeout-id)
  "Queue a `user-questions/request' waterfall EVENT-ID of SESSION-ID and answer it.
TIMEOUT-ID identifies a blocking deadline observed from arrival, even
when the reader is busy.  It is mutually exclusive with WAIT.
WAIT, when non-nil, is the frame's `dsh-protocol-question-wait' struct: it
names the timed tool call whose foreground wait the reader claims while the
question is on screen (dsh 0.2.0; nil for the blocking legacy tool).
The minibuffer is one global resource: with several chat buffers open, a
$events frame can deliver the next question while the previous one is
still being answered interactively.  Nested `completing-read' calls
would stack different sessions' prompts inside the same minibuffer, so
frames are queued (FIFO) and drained one at a time by
`dsh-emacs--interaction-drain'; each prompt carries the owning session's
label (see `dsh-emacs--question-session-label').  All questions of the
waterfall are then read one after another (options as completion
candidates plus a \"Type answer…\" free-text choice) and answered with a
single `$events/result' outcome (value = {answers: …}).  C-g abandons
the whole waterfall with outcome kind
`rejected' and an error body (dsh web's \"abandon questions\") so the host
withdraws the ask and the run is never left blocked; the quit is caught
here, so it cannot leak out of the process filter as \"error in process
filter: Quit\".
A waterfall whose EVENT-ID is already pending (queued or active) is
dropped instead of asked twice, mirroring the approval flow.
Explicit plan-review intent opens a document without occupying the minibuffer."
  (when (dsh-emacs--question-find event-id)
    (cl-return-from dsh-emacs--question-requested))
  (when (and timeout-id (buffer-live-p chat)
             (not (dsh-emacs--question-clock-for-event event-id)))
    (dsh-emacs--question-watch-timeout chat event-id session-id timeout-id))
  (when (dsh-emacs-plan--request chat event-id session-id questions)
    (cl-return-from dsh-emacs--question-requested))
  (setq dsh-emacs--question-queue
        (nconc dsh-emacs--question-queue
               (list (list chat event-id session-id questions wait timeout-id))))
  ;; Notify once on delivery, even if another session owns the reader.
  (when (buffer-live-p chat)
    (let* ((qs (dsh-protocol--list questions))
           (first-text
            (dsh-protocol-question-text
             (dsh-protocol--struct #'dsh-protocol-question-p
                                   #'dsh-protocol-question--from-alist
                                   (car qs))))
           (count (length qs))
           (body (format "Question%s%s"
                         (if (stringp first-text)
                             (format ": %s" first-text)
                           "")
                         (if (> count 1)
                             (format " (+%d more)" (1- count))
                           ""))))
      (dsh-emacs-notify--post session-id body chat)))
  (dsh-emacs--interaction-drain))

(defun dsh-emacs--question-decline (event-id)
  "Abandon a whole `user-questions/request' waterfall EVENT-ID.
Answers with outcome kind `rejected' and an error body (name/message)
mirroring the old protocol's reserved `cancelled' intent — the same wire
signal dsh web's \"abandon questions\" produces: the host resolves the
pending ask as cancelled and the ask tool call aborts, so the agent's
turn is never left blocked on an unanswered question.  The quit is
contained here so it cannot leak out of the process filter as \"error in
process filter: Quit\"."
  (dsh-emacs--events-result-async
   dsh-emacs-events--client-id
   event-id
   (dsh-protocol-events-cancelled-outcome "User abandoned the questions")
   (lambda (ok value)
     (if ok
         (message "Question cancelled")
       (message "Question response not accepted (%s)" value)))))

(defun dsh-emacs--question-cancelled (event-id)
  "Retire the queued `user-questions/request' waterfall EVENT-ID.
A host `cancel' frame for EVENT-ID means the waterfall was withdrawn and
no longer needs answering; drop any still-queued copy so a replay never
re-asks a finished question.  When the matching waterfall owns the active
minibuffer, close it and let its drain retire without sending an outcome."
  (dsh-emacs--question-stop-watch event-id)
  (dsh-emacs-plan--cancel event-id)
  (when-let* ((frame (dsh-emacs--question-find event-id)))
    (setq dsh-emacs--question-queue (delq frame dsh-emacs--question-queue))
    (when (and (null (car frame)) dsh-emacs-events--host-process
               (not (dsh-emacs-events--host-needed-p)))
      (dsh-emacs-events-host-disconnect)))
  (when (equal dsh-emacs--interaction-active (cons 'question event-id))
    (setq dsh-emacs--waterfall-cancelled-event-id event-id)
    (when (active-minibuffer-window)
      (abort-recursive-edit))))

(defun dsh-emacs--question-continued ()
  "Return this chat's still-answerable `continued' timed questions.
Entries are `dsh-protocol-pending-question' structs in ask order."
  (let ((view dsh-emacs--session-questions))
    (when view
      (cl-remove-if-not
       (lambda (question)
         (eq 'continued (dsh-protocol-pending-question-state question)))
       (dsh-protocol-user-questions-active view)))))

(defun dsh-emacs--question-continued-label (question)
  "Short picker label for a `continued' QUESTION.
Its first question text names the call; a call the projection could not
describe falls back to the call id."
  (let ((first (car (dsh-protocol-pending-question-questions question))))
    (or (and first (dsh-protocol-question-text first))
        (dsh-protocol-pending-question-call-id question)
        "Question")))

(defun dsh-emacs--question-answer-late (session-id call-id answers)
  "Submit ANSWERS for the timed CALL-ID of SESSION-ID.
ANSWERS is the reader's wire-shaped answer list.  The host steers the batch
into the agent as a late reply; a later `userQuestions' projection frame
reports the call settled."
  (dsh-emacs--rpc-async
   "userQuestions/answer"
   (dsh-protocol-question-late-answer-request session-id call-id answers)
   (lambda (ok value)
     (cond
      ((not ok) (message "Question answer not accepted (%s)" value))
      ((eq value t) (message "Answered %d question(s)" (length answers)))
      (t (message "Question is no longer waiting for an answer"))))))

;;;###autoload (autoload 'dsh-emacs-answer-question "dsh-emacs" nil t)
(defun dsh-emacs-answer-question ()
  "Answer a timed `ask_user_question' whose foreground window has closed.
A timed question the user did not answer before its window expired stays
answerable (dsh 0.2.0).  This command reads the session's `userQuestions'
projection, asks the chosen call's questions in the minibuffer with the
ordinary reader, and submits the batch through `userQuestions/answer'; the
host steers it into the agent as a late reply.  With several calls waiting,
one is chosen by its first question, and the batch must cover every question
of that call.  Reports instead of prompting when nothing is waiting."
  (interactive)
  (dsh-emacs-subagent-require 'mutate)
  (let ((session-id (and (boundp 'dsh-emacs--buffer-session)
                         dsh-emacs--buffer-session))
        (pending (dsh-emacs--question-continued)))
    (unless session-id
      (user-error "Not in a dsh chat buffer"))
    (unless pending
      (user-error "No question is waiting for a later answer"))
    (when (or dsh-emacs--interaction-active
              (active-minibuffer-window))
      (user-error "Another prompt is active"))
    (unwind-protect
        (let* ((dsh-emacs--interaction-active '(late-answer))
               (entry (if (= 1 (length pending))
                          (car pending)
                        (let ((choices
                               (mapcar (lambda (question)
                                         (cons (dsh-emacs--question-continued-label
                                                question)
                                               question))
                                       pending)))
                          (cdr (assoc (completing-read "Answer which question: "
                                                       choices nil t)
                                      choices)))))
               (call-id (dsh-protocol-pending-question-call-id entry))
               (questions (dsh-protocol-pending-question-questions entry))
               (answers (dsh-emacs--collect-question-answers questions session-id)))
          (unless answers
            (user-error "Question left unanswered"))
          (dsh-emacs--question-answer-late session-id call-id answers))
      ;; The dynamic reservation has unwound even on C-g or a reader error.
      (dsh-emacs--interaction-drain))))

(defun dsh-emacs--waterfall-generation-retired ()
  "Retire all pending question/approval waterfalls of a dead generation.
Each `$events' reconnect hands out a NEW client-id; answering the old
generation's still-queued frames with it would be a no-op, so the pending
frames are dropped.  Mark an active reader cancelled without unwinding
socket cleanup through a recursive minibuffer exit.

Silent when nothing was pending: a reconnect mints a new generation as a
matter of course, and \"retiring 0 queued question(s) and 0 approval(s)\"
on every one of them is echo-area noise.  The message stays for a
generation that actually dropped queued work, which the user needs to
know about."
  (let ((questions (length dsh-emacs--question-queue))
        (approvals (length dsh-emacs--approval-queue)))
    (when (or (> questions 0) (> approvals 0))
      (message "dsh: new $events generation — retiring %d queued question(s) and %d approval(s)"
               questions approvals)))
  (when (eq (car-safe dsh-emacs--interaction-active) 'question)
    (setq dsh-emacs--waterfall-cancelled-event-id
          (cdr dsh-emacs--interaction-active)))
  (setq dsh-emacs--question-queue nil)
  (dolist (clock dsh-emacs--question-deadlines)
    (dsh-emacs--question-stop-watch (plist-get clock :event)))
  (remove-hook 'minibuffer-exit-hook #'dsh-emacs--interaction-minibuffer-exit)
  (dolist (frame dsh-emacs--approval-queue)
    (dsh-emacs--approval-update frame 'expired))
  (dsh-emacs-plan--cancel))

;; ---------------------------------------------------------------------------
;;  Tool approval cards
;; ---------------------------------------------------------------------------


(defun dsh-emacs--approval-display-reason (request)
  "Choose the localized reason of decoded approval REQUEST.
Resolve once before queueing, so the notification and card agree."
  (let* ((locale
          (cl-find-if
           (lambda (value)
             (and (stringp value) (not (string-empty-p value))))
           (list dsh-emacs-approval-language system-messages-locale
                 (getenv "LC_ALL") (getenv "LC_MESSAGES") (getenv "LANG")
                 "en")))
         (normalized (downcase (replace-regexp-in-string "_" "-" locale)))
         (tag (car (split-string normalized "[.@]")))
         (base (car (split-string tag "-")))
         (translations (dsh-protocol-approval-request-display-reasons request)))
    (or (cdr (assoc tag translations))
        (cdr (assoc base translations))
        (cdr (assoc "en" translations))
        (dsh-protocol-approval-request-reason request))))

(defun dsh-emacs--approval-update (frame state)
  "Update FRAME in place or retire it when STATE closes the card.
Return its displayed command, if known.  Ignore retired deliveries even
when a new request has the same event ID."
  (when (memq frame dsh-emacs--approval-queue)
    (let* ((chat (plist-get frame :chat))
           (resolved (memq state '(approved rejected cancelled)))
           (retired (or resolved (eq state 'expired)))
           command)
      (setf (plist-get frame :state) state)
      (when retired
        (setq dsh-emacs--approval-queue (delq frame dsh-emacs--approval-queue)))
      (when (buffer-live-p chat)
        (with-current-buffer chat
          (when resolved
            (dsh-emacs-render--forget-approval-audit frame))
          (setq command (dsh-emacs-render-approval frame))))
      ;; The session marker changes only when a delivery arrives or leaves.
      (when-let* (((bound-and-true-p dsh-emacs--sessions-buffer))
                  ((or (eq state 'pending) retired))
                  (id (plist-get frame :session-id)))
        (dsh-emacs-events--host-repaint nil (list id)))
      ;; The last detached delivery can release an implicit connection.
      ;; Explicit connections remain owners until disconnect.
      (when (and resolved (null chat) dsh-emacs-events--host-process
                 (not (dsh-emacs-events--host-needed-p)))
        (dsh-emacs-events-host-disconnect))
      command)))

(defun dsh-emacs--approval-target ()
  "Return the approval at point or the oldest actionable one in this chat.
An inactive card must never redirect a decision to another request."
  (let* ((fragment (get-text-property (point) 'dsh-emacs-ui-state))
         (namespace (alist-get :namespace-id fragment))
         (card (equal namespace "approval")))
    (when (equal namespace "approval-history")
      (user-error "Historical approvals are read-only"))
    ;; New deliveries are pushed at the front of the client-wide list.
    (or (cl-find-if
         (lambda (frame)
           (and (eq (plist-get frame :chat) (current-buffer))
                (memq (plist-get frame :state) '(pending failed))
                (or (not card)
                    (equal (plist-get frame :event-id)
                           (alist-get :block-id fragment)))))
         dsh-emacs--approval-queue :from-end t)
        (user-error (if card "This approval is no longer available"
                      "No pending approval in this chat")))))

(defun dsh-emacs-approve-tool ()
  "Allow the tool call at point once, or the oldest pending one in this chat."
  (interactive)
  (dsh-emacs--approval-answer (dsh-emacs--approval-target) t))

(defun dsh-emacs-reject-tool ()
  "Reject the tool call at point, or the oldest pending one in this chat."
  (interactive)
  (dsh-emacs--approval-answer (dsh-emacs--approval-target) nil))

(defun dsh-emacs--approval-signal-hook (recorded)
  "Return a `signal-hook-function' recording startup faults in RECORDED.
RECORDED is a cons cell updated to (DATA . SUFFIX) on the first
wrong-type error; SUFFIX names the functions between the error and
`dsh-emacs--approval-answer' without request arguments."
  (lambda (sym data)
    (when (and (eq sym 'wrong-type-argument)
               (not (eq data (car recorded))))
      (setcar recorded data)
      (let ((calls (cl-loop for (called fn) in (cdr (backtrace-frames))
                            until (eq fn 'dsh-emacs--approval-answer)
                            when (and called (symbolp fn))
                            collect fn)))
        (setcdr recorded (and calls (format " in %S" calls)))))))

(defun dsh-emacs--approval-acknowledged (frame allow ok value)
  "Apply the HTTP acknowledgement OK/VALUE for FRAME's ALLOW decision."
  (when (memq frame dsh-emacs--approval-queue)
    (dsh-emacs--approval-update
     frame (cond ((not ok) 'failed) (allow 'approved) (t 'rejected)))
    (unless ok
      (message "Approval response not accepted (%s)" value))))

(defun dsh-emacs--approval-answer (frame allow)
  "Send ALLOW once for FRAME, keeping the card until acknowledgement."
  (unless (and (eq (plist-get frame :chat) (current-buffer))
               (memq frame dsh-emacs--approval-queue)
               (memq (plist-get frame :state) '(pending failed)))
    (user-error "Approval is no longer available"))
  (let ((buffer (and (processp dsh-emacs-events--host-process)
                     (process-buffer dsh-emacs-events--host-process))))
    (unless (buffer-live-p buffer)
      (user-error "dsh core connection is not available"))
    (dsh-emacs--approval-update frame 'sending)
    ;; HTTP cleanup re-signals startup errors after unwinding the
    ;; original call.  Record function names without request arguments.
    (let* ((event-id (plist-get frame :event-id))
           (recorded-fault (cons nil nil))
           (signal-hook-function
            (or signal-hook-function
                (dsh-emacs--approval-signal-hook recorded-fault))))
      (condition-case err
          (with-current-buffer buffer
            (dsh-emacs--events-result-async
             dsh-emacs-events--client-id event-id
             (dsh-protocol-approval-outcome allow)
             (lambda (ok value)
               (dsh-emacs--approval-acknowledged frame allow ok value))))
        ((error quit)
         (dsh-emacs--approval-update frame 'failed)
         (message "dsh approval response error for %s: %S%s" event-id err
                  (or (and (eq (car recorded-fault) (cdr err))
                           (cdr recorded-fault))
                      "")))))))

(defun dsh-emacs--approval-requested (chat event-id session-id request)
  "Show REQUEST once in CHAT for SESSION-ID without taking input focus.
Keep its original reason for audit matching and its translation for display."
  (unless (dsh-emacs--approval-find event-id)
    (let* ((request (dsh-protocol--struct
                     #'dsh-protocol-approval-request-p
                     #'dsh-protocol-approval-request--from-alist request))
           (reason (dsh-emacs--approval-display-reason request))
           (frame (list :source 'live :event-id event-id :session-id session-id
                        :chat chat :request request :display-reason reason
                        :state 'pending)))
      (push frame dsh-emacs--approval-queue)
      (let* ((command (dsh-emacs--approval-update frame 'pending))
             (detail (cl-find-if
                      (lambda (s) (and (stringp s) (not (string-empty-p s))))
                      (list command reason
                            (dsh-protocol-approval-request-tool-name request)))))
        (when (buffer-live-p chat)
          (dsh-emacs-notify--post
           session-id (if detail (concat "Approval: " detail) "Approval") chat))))))

(defun dsh-emacs--approval-cancelled (event-id)
  "Withdraw EVENT-ID when cancelled or answered elsewhere."
  (when-let* ((frame (dsh-emacs--approval-find event-id)))
    (dsh-emacs--approval-update frame 'cancelled)))

(defun dsh-emacs--interaction-chat-closed ()
  "Detach this chat's unanswered deliveries and stop its deadline observers."
  (dolist (frame dsh-emacs--question-queue)
    (when (eq (car frame) (current-buffer))
      (setcar frame nil)
      (when (equal dsh-emacs--interaction-active (cons 'question (cadr frame)))
        (setq dsh-emacs--waterfall-cancelled-event-id (cadr frame))
        ;; Aborting inside a kill hook would interrupt the kill itself.
        ;; A replacement reader can have the same event ID but a new slot.
        (when (active-minibuffer-window)
          (let ((owner dsh-emacs--interaction-active))
            (run-at-time 0 nil
                         (lambda ()
                           (when (and (eq owner dsh-emacs--interaction-active)
                                      (= (minibuffer-depth) 1))
                             (abort-recursive-edit)))))))))
  (dolist (clock dsh-emacs--question-deadlines)
    (when (eq (plist-get clock :chat) (current-buffer))
      (dsh-emacs--question-stop-watch (plist-get clock :event))))
  (dolist (frame dsh-emacs--approval-queue)
    (when (eq (plist-get frame :chat) (current-buffer))
      (setf (plist-get frame :chat) nil))))

(defun dsh-emacs--question-restore (session-id)
  "Resume unanswered deliveries for SESSION-ID after its chat reopens."
  (let ((chat (current-buffer)) restored)
    (dolist (frame dsh-emacs--question-queue)
      (pcase-let ((`(,owner ,event-id ,session ,_ ,_ ,timeout-id) frame))
        (when (and (null owner) (equal session-id session))
          (setcar frame chat)
          (setq restored t)
          (when timeout-id
            (dsh-emacs--question-watch-timeout
             chat event-id session-id timeout-id)))))
    (when restored (dsh-emacs--interaction-drain))))

(defun dsh-emacs--approval-restore (session-id)
  "Reattach SESSION-ID's live deliveries after replaying its tool calls."
  (dolist (frame (reverse dsh-emacs--approval-queue))
    (when (and (null (plist-get frame :chat))
               (equal session-id (plist-get frame :session-id)))
      (setf (plist-get frame :chat) (current-buffer))
      (dsh-emacs-render-approval frame))))


(provide 'dsh-emacs-interaction)
;;; dsh-emacs-interaction.el ends here
