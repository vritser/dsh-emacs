;;; dsh-emacs.el --- Main entry point for dsh-emacs -*- lexical-binding: t; -*-

;; Copyright (C) 2025 vritser

;; Author: vritser
;; Version: 0.8.0
;; Package-Requires: ((emacs "28.1"))
;; URL: https://github.com/vritser/dsh-emacs
;; License: GPL-3.0-or-later
;; Keywords: ai, tools, convenience

;;; Commentary:

;; dsh-emacs is a UI for using DeepSeek Harness inside Emacs.
;; It talks to a running dsh web service over HTTP in an Emacs-native way.
;;
;; Main features:
;; - Session list (card view)
;; - Chat buffer (with tool-call and thinking folding)
;; - Mode-line stats (cwd, git branch, model, tokens, ctx%, cost)
;; - Markdown rendering
;;
;; Quick start:
;;   (require 'dsh-emacs)
;;   M-x dsh-emacs                    ; Open the session list
;;   M-x dsh-emacs-new-session        ; Create a new session
;;
;; Chat buffer keybindings:
;;   C-c C-c   Send (while running, queues/steers per
;;             `dsh-emacs-busy-enter-behavior'; empty input or a reversed
;;             `C-u' interrupts/steers)
;;   C-c C-b   Interrupt the current turn
;;   C-c C-q   Manage the pending queue (edit/steer/delete/send now)
;;   C-c C-r   Refresh
;;   C-c C-o   Load earlier history messages
;;   C-c C-l   Open the session list
;;   C-c C-w   Copy the transcript
;;
;; Session list keybindings:
;;   RET       Open a session
;;   c         Create a new session
;;   r         Rename
;;   D         Delete
;;   g         Refresh
;;   q         Quit

;;; Code:

(require 'json)
(require 'url)
(require 'cl-lib)

;; Protocol and HTTP/RPC transport precede their feature consumers.
(require 'dsh-emacs-protocol)
(require 'dsh-emacs-server)

;; Fragment UI precedes its presentation consumers.
(require 'dsh-emacs-ui)

;; Assemble presentation and feature modules.
(require 'dsh-emacs-faces)
(require 'dsh-emacs-tokens)
(require 'dsh-emacs-markdown)
(require 'dsh-emacs-plan)
(require 'dsh-emacs-render)
(require 'dsh-emacs-history)
(declare-function dsh-emacs-render--cancel-markdown "dsh-emacs-render" ())
(require 'dsh-emacs-input)
(require 'dsh-emacs-attachments)
(require 'dsh-emacs-composer)
(require 'dsh-emacs-interaction)
(require 'dsh-emacs-events)
(require 'dsh-emacs-modeline)
(require 'dsh-emacs-team)
(require 'dsh-emacs-queue)
(require 'dsh-emacs-jobs)
(require 'dsh-emacs-provider)
(require 'dsh-emacs-model)
(require 'dsh-emacs-command)
(require 'dsh-emacs-skill)
(require 'dsh-emacs-reference)
(require 'dsh-emacs-shell)
(require 'dsh-emacs-session)
(require 'dsh-emacs-reload)
(declare-function dsh-emacs-session--ancestors "dsh-emacs-session" (id))
(declare-function dsh-emacs-subagent--cell "dsh-emacs-subagent" (id key))
(declare-function dsh-emacs-subagent--value "dsh-emacs-subagent" (id key))
(defvar dsh-emacs--subagent-catalogs)

;;; ---------------------------------------------------------------------------
;;;  Customization options
;;; ---------------------------------------------------------------------------

(defgroup dsh-emacs nil
  "Emacs UI for DeepSeek Harness (dsh)."
  :group 'applications
  :prefix "dsh-emacs-")

(defcustom dsh-emacs-switch-max-candidates 200
  "Max candidates offered to the completion UI per keystroke by switch-session.
The completion framework (vertico/ivy/corfu) rebuilds its candidate list
on every keystroke, so an unbounded list of sessions would allocate a
fresh N-entry structure per keypress — the same pain counsel-rg avoids by
consuming its rg output in bounded increments.  This caps the offered set
to the most-recently-active entries; older sessions remain reachable as
soon as a filter is typed (and the workspace-scoped list is naturally
below this cap).  Raise it for very large session counts, lower it for
snappier keys."
  :type 'integer
  :group 'dsh-emacs)

(defcustom dsh-emacs-base-url "http://127.0.0.1:3080"
  "Address of the running dsh web service."
  :type 'string
  :group 'dsh-emacs)

(defcustom dsh-emacs-line-move-to-line-start t
  "Whether up/down movement in a chat buffer lands at the start of a line.
Non-nil (the default) makes `dsh-emacs-next-line' and
`dsh-emacs-previous-line' -- what Up/Down and `C-p' / `C-n' run -- move
point to the beginning of the target visual line in the read-only
transcript, so wrapped replies are read row by row from the line start.
Inside the editable input, Up/Down keep normal column-preserving editing
motion; only a move that leaves the input for the transcript lands at the
transcript line's start.  Set this to nil for stock Emacs vertical motion
throughout the chat buffer.  A non-nil `goal-column' also keeps stock
motion."
  :type 'boolean
  :group 'dsh-emacs)

(defcustom dsh-emacs-default-cwd default-directory
  "Fallback working directory for new sessions.
Interactive new sessions take the current buffer's `default-directory'
first (a dired buffer's browsed dir, magit's repo root, a file's
directory); this option applies only when the command is called without
a CWD and the current buffer has no directory context."
  :type 'directory
  :group 'dsh-emacs)

(defcustom dsh-emacs-new-session-auto-project t
  "Auto-detect the Emacs project for a new session and place it there.
When `dsh-emacs-new-session' starts a session outside any workspace
context, it detects the project root of the working directory and
creates the session in the workspace registered for that root instead of
the Ungrouped CWD bucket.  The workspace is created server-side on first
use (`workspace/create' is idempotent by canonical path, so re-runs
resolve the existing registration).

Detection prefers project.el (`project-current' / `project-root',
built-in from Emacs 28, also reaching a user's `project-find-functions'
finders), then the VC root, then a `.git' directory walk.  It only runs
against the local loopback server — a remote dsh server's workspace
paths live on another host and cannot match the local project directory.
Set to nil to keep the old behavior (sessions always start in CWD)."
  :type 'boolean
  :group 'dsh-emacs)

(defcustom dsh-emacs-default-preset nil
  "Default agent preset (agentPreset id) for new sessions.

nil lets the host pick its own default preset (no `agentPreset' field is
sent to `session/create').  Known values are the built-in preset ids
\"standard\", \"minimal\", \"ptc\" and \"cordis\", or the id of a user
preset listed by `agentPresets/list'.  Interactively,
`dsh-emacs-new-session' with a prefix argument asks for the preset
instead of using this value."
  :type '(choice (const :tag "Host default" nil) string)
  :group 'dsh-emacs)

(defcustom dsh-emacs-busy-enter-behavior 'queue
  "What `\\[dsh-emacs-send-or-stop]' does with input while a turn is running.
Mirrors dsh web's `busyEnter' setting: `queue' lines the input up as the
next turn (delivered automatically when the current one finishes),
`steer' wakes the running agent and redirects its current work, and
`stop' keeps the old behavior of interrupting the turn.  With `queue' or
`steer', an empty input still interrupts.  `\\[universal-argument]
\\[dsh-emacs-send-or-stop]' explicitly steers one nonempty message regardless
of the local busy indicator."
  :type '(choice (const :tag "Queue as the next turn" queue)
                 (const :tag "Steer the running turn" steer)
                 (const :tag "Interrupt the turn" stop))
  :group 'dsh-emacs)

;;; ---------------------------------------------------------------------------
;;;  Internal variables
;;; ---------------------------------------------------------------------------

(defvar dsh-emacs--sessions nil
  "Cache of the session list.
Nil until the first `session/list' read; the list stays the only
non-nil value, so readers may iterate it directly.  Update the list through
`dsh-emacs--sessions-install'/`-add'/`-remove'/`-promote'; callers may bind
or replace it wholesale, and in-place mutation is unsupported.  Read rows
through `dsh-emacs--sessions-index' or `dsh-emacs--chat-session-item'.")

(defvar dsh-emacs--sessions-by-id (make-hash-table :test 'equal)
  "Derived index of `dsh-emacs--sessions' by session id.
Do not read it directly; `dsh-emacs--sessions-index' returns this table
and rebuilds it lazily when `dsh-emacs--sessions' was rebound.")

(defvar dsh-emacs--sessions-by-id-state nil
  "Validation stamp of `dsh-emacs--sessions-by-id'.
A list (SESSIONS HEAD TABLE) recording the list object, its first row,
and the index table that cache state describes.")

(defvar dsh-emacs--chat-buffers (make-hash-table :test 'equal)
  "Registry of session id -> live chat buffer.

Chat buffers are named `dsh: <list title>' (matching the session list, with
dsh prepended), and sessions with the same title need unique names, so a
buffer cannot be looked up by title; this table provides stable reuse and
renaming by session ID.")

(defvar dsh-emacs--workspaces nil
  "Cache of the workspace list.")

(defvar dsh-emacs--agent-presets nil
  "Cached `agentPresets/list' response (a `dsh-protocol-agent-preset-list'
struct), used by the new-session preset picker.  Refreshed lazily by
`dsh-emacs--agent-presets-refresh'; `dsh-emacs--read-preset' fetches it
synchronously when nil, so the picker has no choices until such a fetch
succeeds.")

(defvar dsh-emacs--archived-sessions nil
  "Set of archived session IDs (hash table).")

(defvar dsh-emacs--pinned-sessions nil
  "Session ID to pin rank, starting at zero for the most recent pin.")

(defvar dsh-emacs--current-session nil
  "Globally active session (the last opened one).

`dsh-emacs-open-session' sets it; it is the fallback owner for contexts
with no chat buffer (the session list, list-buffer commands, naming
yourself before a session opens).  With several session buffers open it
still points at the LAST-opened session, so interactive commands must
NOT resolve their target from this variable alone — they read
`dsh-emacs--buffer-session' (the owning chat buffer) first, via
`dsh-emacs--active-session-id'.")

(defvar dsh-emacs--current-buffer nil
  "Current chat buffer.")

(defvar-local dsh-emacs--turn-awaiting nil
  "Plain prompt request IDs awaiting `turn/end' in this buffer.")

(defvar-local dsh-emacs--pending-submissions nil
  "Unsettled steps as (REQUEST-ID . CONFIRMED) pairs in this buffer.
Only prompts have IDs.  Stream confirmation prevents rollback without
releasing the step before HTTP completes.  Steps remain registered
through their callbacks, including upload and command handoffs.")

(defvar-local dsh-emacs--buffer-subagent nil
  "Durable direct-parent address, or nil for an ordinary conversation.")
(put 'dsh-emacs--buffer-subagent 'permanent-local t)
(defvar-local dsh-emacs--subagent-input-read-only nil
  "Non-nil when the addressed child cannot accept input.")
(defvar-local dsh-emacs--subagent-departure nil
  "Source marker awaiting successful child follow before entering xref history.")

(defvar-local dsh-emacs--buffer-session nil
  "Session ID owned by this chat buffer (buffer-local).

Set by `dsh-emacs-open-session' on every chat buffer; this is the
AUTHORITATIVE owner for event routing and interactive commands while
inside that buffer: mux transcript events are attributed to a chat
buffer via `buffer-local-value of this variable, and
`dsh-emacs--active-session-id' resolves the command target from it
before falling back to the global `dsh-emacs--current-session'.
Several session buffers can be open at once; each keeps its own
binding, so switching buffers never confuses which session a
transcript or a `C-c C-c' belongs to.")
;; `dsh-emacs-mode' is a derived mode, whose generated initializer runs
;; `kill-all-local-variables' (Clearing buffer-local variables on mode
;; switch).  Mark this binding permanent so it survives the mode call and
;; `dsh-emacs--chat-buffer-sync' (invoked from live `session/title' events)
;; can still match the current buffer against its session id.
(put 'dsh-emacs--buffer-session 'permanent-local t)

;;; ---------------------------------------------------------------------------
;;;  Session management
;;; ---------------------------------------------------------------------------

(defun dsh-emacs--absolute-cwd (cwd)
  "Return CWD as an absolute path.
Without CWD, the current buffer's `default-directory' is the working
directory — a dired buffer's browsed dir, magit's repo root, a file's
directory — which is the directory the project auto-detection
(`dsh-emacs-new-session-auto-project') must see.  Only when even that
is unavailable does `dsh-emacs-default-cwd' apply."
  (expand-file-name (or cwd default-directory dsh-emacs-default-cwd)))

;; ---------------------------------------------------------------------------
;;  Chat buffer sync: name matches list + workspace path (default-directory)
;; ---------------------------------------------------------------------------

(defun dsh-emacs--chat-session-item (session-id)
  "Return the cached session item for SESSION-ID, or nil."
  (gethash session-id (dsh-emacs--sessions-index)))

(defun dsh-emacs--chat-title (session-id)
  "Display title for SESSION-ID, identical to the session list row, or nil."
  (let ((item (dsh-emacs--chat-session-item session-id)))
    (and item (dsh-emacs-session--display-title item))))

(defun dsh-emacs--workspace-by-id (workspace-id)
  "Return the cached workspace struct with WORKSPACE-ID, or nil."
  (cl-find workspace-id dsh-emacs--workspaces
           :test #'equal :key #'dsh-protocol-workspace-workspace-id))

(defun dsh-emacs--workspace-containing (session-id)
  "Return the cached workspace struct listing SESSION-ID, or nil."
  (cl-find-if (lambda (ws)
                (member session-id
                        (dsh-protocol-workspace-session-ids ws)))
              dsh-emacs--workspaces))

(defun dsh-emacs--chat-cwd (session-id)
  "Directory of SESSION-ID: the session's `cwd' from session/list.
Falls back to the path of the workspace that accounts for the session
(a freshly created workspace session may not be in the session cache yet
but is already in `dsh-emacs--workspaces').  Returns nil when the session
is not known at all."
  (or (when-let* ((item (dsh-emacs--chat-session-item session-id)))
        (dsh-protocol-session-cwd item))
      (when-let* ((ws (dsh-emacs--workspace-containing session-id)))
        (dsh-protocol-workspace-path ws))))

(defun dsh-emacs--sanitize-buffer-name (title)
  "Sanitize TITLE for use as a buffer name.

Mode-line string elements are `%'-expanded by the modeline renderer, so a
literal `%' inside a buffer name would be mis-rendered (e.g. swallow the
following character); it is replaced with the visually close full-width
`％'.  Line breaks are flattened to spaces."
  (string-trim
   (replace-regexp-in-string "%" "％"
     (replace-regexp-in-string "[\n\r]" " " title))))

(defun dsh-emacs--chat-buffer-name (session-id)
  "Base buffer name for SESSION-ID.

`dsh: <list title>' when the session list has a display title for the session
(so the modeline matches the list), otherwise `dsh: <session-id>'."
  (let ((title (dsh-emacs--chat-title session-id)))
    (if (and title (not (string-empty-p title)))
        (concat "dsh: " (dsh-emacs--sanitize-buffer-name title))
      (format "dsh: %s" session-id))))

(defun dsh-emacs--chat-buffer-untrack ()
  "Release this chat's identity on buffer death or major mode change.
Leaves the entry alone when it already points at another buffer, so a stale
kill or mode change cannot deregister a replacement chat for the session."
  (dsh-emacs--approval-chat-closed)
  (when (and dsh-emacs--buffer-session
             (eq (gethash dsh-emacs--buffer-session dsh-emacs--chat-buffers)
                 (current-buffer)))
    (remhash dsh-emacs--buffer-session dsh-emacs--chat-buffers))
  ;; Both survive entry into chat mode, but must not outlive that mode.
  (setq dsh-emacs--buffer-session nil
        dsh-emacs--buffer-subagent nil))

(defun dsh-emacs--chat-buffer-sync (session-id)
  "Bring the live chat buffer of SESSION-ID in line with the session cache:
rename it to the current list title and set its buffer-local
`default-directory' to the session workspace, so commands like
`magit-status' start in the right project directory.
A numeric suffix is appended when another buffer already holds the name."
  (let ((buf (gethash session-id dsh-emacs--chat-buffers)))
    (when (and (buffer-live-p buf)
               (equal session-id
                      (buffer-local-value 'dsh-emacs--buffer-session buf)))
      (with-current-buffer buf
        (let ((name (if dsh-emacs--buffer-subagent
                        (format "dsh: %s/%s"
                                (dsh-emacs--sanitize-buffer-name
                                 (or (dsh-emacs--chat-title
                                      (dsh-protocol-subagent-address-parent dsh-emacs--buffer-subagent))
                                     (dsh-protocol-subagent-address-parent dsh-emacs--buffer-subagent)))
                                (dsh-emacs--sanitize-buffer-name
                                 (dsh-emacs-subagent-label dsh-emacs--buffer-subagent)))
                      (dsh-emacs--chat-buffer-name session-id))))
          (unless (equal (buffer-name) name)
            (rename-buffer name t)))
        (let ((cwd (dsh-emacs--chat-cwd session-id)))
          (when (and cwd (not (string-empty-p cwd)))
            (setq-local default-directory
                        (file-name-as-directory (expand-file-name cwd)))))))))

(defun dsh-emacs--chat-buffers-sync-all ()
  "Re-sync every live chat buffer after the session cache changed.
Updates the mode-line name (list title), the workspace directory, and
feeds each buffer's mode-line stats the server `contextPressure' snapshot
(ctx% segment), the `modelSelection' projection (model/effort/provider) and
the `agentPreset' projection (preset segment) so the mode line matches the
freshly fetched list."
  (maphash (lambda (session-id buf)
             (dsh-emacs--chat-buffer-sync session-id)
             (dsh-emacs--chat-buffer-context-sync session-id buf)
             (dsh-emacs--chat-buffer-model-sync session-id buf)
             (dsh-emacs--chat-buffer-preset-sync session-id buf)
             (when (buffer-live-p buf)
               (with-current-buffer buf
                 (dsh-emacs--refresh-continuation))))
           dsh-emacs--chat-buffers))

(defun dsh-emacs--chat-buffer-context-sync (session-id buf)
  "Push SESSION-ID's server contextPressure snapshot into BUF's mode line.
Pulled from the cached session struct (protocol accessors), so the same
projection pair (pressure, window) always lands together — the ctx% stays
consistent across model switches.
The row is only trusted when it carries a COMPLETE pair: `session/list`'s
projection column is explicitly partial (missing cells and
not-yet-materialized rows are served without `contextPressure'), and a
failed model run can leave the cell without `contextWindow'.  Wiping the
mode-line from such a row would blink out a previously correct ctx% until
the live `session/projection' frame lands the real pair; an incomplete row
therefore leaves the buffer's snapshot untouched, exactly like a session
missing from the cache (first open of a brand-new session, list not
fetched — `dsh-emacs--link-session-preset' brings the list back and the
fetch there re-runs this sync and fills the snapshot in)."
  (when (buffer-live-p buf)
    (let ((item (dsh-emacs--chat-session-item session-id)))
      (when item
        (let ((pressure (dsh-protocol-session-context-pressure item))
              (window (dsh-protocol-session-context-window item)))
          (when (and (integerp pressure) (integerp window) (> window 0))
            (with-current-buffer buf
              (dsh-emacs-modeline-set-context-snapshot pressure window))))))))

(defun dsh-emacs--session-model-selection (session-id)
  "The cached `modelSelection' struct for SESSION-ID, or nil.
Reads the session row's decoded `modelSelection' projection (`lastUsed')
as a `dsh-protocol-model-selection' so business code reads
`provider'/'model'/'reasoning-effort' through accessors (the wire
`lastUsed' alist keys stay inside the protocol layer).  Nil when the row
is unknown or has no projection yet (fresh session before its first run)."
  (let ((item (dsh-emacs--chat-session-item session-id)))
    (when item
      (let ((selection (dsh-protocol-session-model-selection item)))
        (and selection
             (dsh-protocol--struct
              #'dsh-protocol-model-selection-p
              #'dsh-protocol-model-selection--from-alist selection))))))

(defun dsh-emacs--chat-buffer-model-sync (session-id buf &optional selection)
  "Feed BUF's mode-line model/effort/provider for SESSION-ID.
The authoritative (provider, model, reasoningEffort) triple comes from
the cached session row's `modelSelection' projection (`lastUsed'); the
row may not carry one yet (fresh session before its first run), in which
case nothing is touched and `dsh-emacs-default-model' remains the
segment-level fallback — genuinely right for a session just created
with it.  The projection rides `session/list' rows and the follow/control
projection frames, so the feed is re-run by
`dsh-emacs--chat-buffers-sync-all' whenever the cache refreshes.
An explicit decoded SELECTION also works before the session row is cached."
  (when (and (buffer-live-p buf)
             (equal session-id
                    (buffer-local-value 'dsh-emacs--buffer-session buf)))
    (when-let* ((sel (or selection
                        (dsh-emacs--session-model-selection session-id))))
      (let ((model (dsh-protocol-model-selection-model sel))
            (provider (dsh-protocol-model-selection-provider sel))
            (effort (dsh-protocol-model-selection-reasoning-effort sel)))
        (with-current-buffer buf
          (when model (dsh-emacs-modeline-set-model model))
          (when provider (dsh-emacs-modeline-set-provider provider))
          (dsh-emacs-modeline-set-effort effort))))))

(defun dsh-emacs--chat-buffer-preset-sync (session-id buf)
  "Feed BUF's mode-line agent preset for SESSION-ID from the cached row.
The authoritative agent preset is the session's `agentPreset' projection
(the same live source `dsh-emacs--chat-buffer-model-sync' reads for
model/effort/provider).  No-op unless BUF is SESSION-ID's live chat buffer
or the cached row carries no preset yet — mirroring the model sync, a row
without the projection leaves the mode-line untouched rather than wiping a
known value."
  (when (and (buffer-live-p buf)
             (equal session-id
                    (buffer-local-value 'dsh-emacs--buffer-session buf)))
    (let ((preset (dsh-emacs--session-preset session-id)))
      (when (and preset (not (string-empty-p preset)))
        (with-current-buffer buf
          (dsh-emacs-modeline-set-preset preset))))))

(defvar dsh-emacs--session-list-fetch-generation 0
  "Generation of the latest `session/list' fetch.
Every fetch increments it and keeps the value it started with; only the
response whose token still matches this variable may install its snapshot.
Concurrent refreshes can complete out of order, so an older response must
not roll the cache back below a newer one.")

(defun dsh-emacs--apply-session-list (value &optional changes)
  "Install a full directory from VALUE or merge a parent availability read.
CHANGES records live updates since the parent read started.  Preserve
projection fields, newer status and removals.  A full directory supersedes
any older parent read, including rows absent from the new directory."
  (let ((rows (dsh-protocol-session-list--from-alist value)))
    (if (not changes)
        (progn
          (dsh-emacs--sessions-install rows)
          (setq dsh-emacs--subagent-summary-request nil))
      (let ((index (dsh-emacs--sessions-index)))
        (dolist (row rows)
          (let* ((id (dsh-protocol-session-session-id row))
                 (change (gethash id changes))
                 (item (gethash id index)))
            (cond
             ((or (null id) (eq change 'replaced)))
             (item
              (unless (eq change 'status)
                (setf (dsh-protocol-session-running item)
                      (dsh-protocol-session-running row)))
              (setf (dsh-protocol-session-agent-available item)
                    (dsh-protocol-session-agent-available row)))
             ((null change)
              (dsh-emacs--sessions-add row)))))))))

;;;###autoload
(defun dsh-emacs-list-sessions--fetch ()
  "Refresh the global session cache independently of the invoking chat."
  (dsh-emacs--server-capture-owner)
  (with-current-buffer (get-buffer-create " *dsh-session-cache*")
    (setq-local dsh-emacs--server-buffer-owner (dsh-emacs--server-capture-owner))
    (setq dsh-emacs--connection-session-status 'loading)
    (dsh-emacs-events--host-refresh-begin)
    (let ((generation (cl-incf dsh-emacs--session-list-fetch-generation)))
      (dsh-emacs--rpc-cache-read
       "session/list" (dsh-protocol-session-list-request)
       (lambda (ok value abandoned)
         ;; Disconnect clears the refresh state with the rest of the core.
         (unless (eq dsh-emacs--connection-status 'disconnecting)
           (unwind-protect
               (when (= generation dsh-emacs--session-list-fetch-generation)
                 (if (not ok)
                     (progn
                       (setq dsh-emacs--connection-session-status 'failed)
                       (unless abandoned
                         (message "Failed to fetch session list: %s"
                                  (dsh-emacs-rpc-error-text value))))
                   (dsh-emacs--apply-session-list value)
                   (setq dsh-emacs--connection-session-status
                         (if (dsh-emacs-events--host-baselines-ready-p)
                             'ready 'stale))
                   (dsh-emacs--chat-buffers-sync-all)
                   ;; A lazy preset fetch may outlive its last owner.
                   (when (dsh-emacs-events--host-needed-p)
                     (dsh-emacs-list-workspaces))))
             (dsh-emacs-events--host-refresh-drain))))))))

(defun dsh-emacs-list-sessions--fetch-when-ready (deadline generation base)
  "Poll until the server is alive, then fetch the session list.
DEADLINE is a `float-time' value: retry every 0.5 s until it passes,
then report why the list stayed empty.  The chain is non-blocking (a
`run-at-time' timer per retry), so a cold server boot never freezes the
UI, and the grace period is the same `dsh-emacs-server-wait-seconds' a
blocking start uses — a first `dsh web' boot composes the profile and
loads the plugin tree, which does not fit in a fixed few seconds.
GENERATION and BASE capture the startup that this poll belongs to."
  (when (dsh-emacs--server-current-p generation base)
    (if (dsh-emacs--server-alive-p)
        (dsh-emacs-list-sessions--fetch)
      (if (< (float-time) deadline)
          (dsh-emacs--server-run-later 0.5 nil #'dsh-emacs-list-sessions--fetch-when-ready
                                       deadline generation base)
        (message "dsh: server did not become ready within %ds%s — retry with M-x dsh-emacs"
                 dsh-emacs-server-wait-seconds
                 (if (and dsh-emacs--server-process
                          (not (process-live-p dsh-emacs--server-process)))
                     " (the server process this package started has exited; see `*dsh-server*')"
                   " (see `*dsh-server*')"))))))

(defun dsh-emacs-list-sessions ()
  "Fetch the session list and refresh workspaces.
With `dsh-emacs-server-auto-start' nil this never starts or installs a
server: an unreachable server signals a `user-error' with startup
instructions instead.  A managed process already being started by the
user is still awaited; an explicit `dsh-emacs-server-start' is
unaffected."
  (interactive)
  (dsh-emacs--server-capture-owner)
  ;; Non-blocking: launch the server in the background if auto-start is
  ;; allowed.  When the server is starting, poll until it is ready before
  ;; firing the RPC to avoid a 404 race.
  (when (and (not dsh-emacs-server-auto-start)
             (not (dsh-emacs--server-alive-p))
             (not (dsh-emacs--server-managed-p)))
    (dsh-emacs--server-unreachable-error))
  (let* ((generation dsh-emacs--server-generation)
         (base (dsh-emacs--server-base-url))
         (alive (dsh-emacs-server-start)))
    (if alive
        (dsh-emacs-list-sessions--fetch)
      ;; Server just launched — wait for it within the same grace period a
      ;; blocking start would use (see `dsh-emacs-server-wait-seconds'); a
      ;; cold boot regularly outlives a fixed few seconds.
      (dsh-emacs-list-sessions--fetch-when-ready
       (+ (float-time) dsh-emacs-server-wait-seconds) generation base))))

;;;###autoload
(defun dsh-emacs--new-session-workspace ()
  "Resolve the workspace to create the next session in, or nil.
Precedence: the workspace under point (session list header / New Session
row), then — inside a chat buffer — the current session's workspace.
Nil leaves the creation context to CWD; the session still lands in a
workspace (rather than the Ungrouped bucket) when project auto-detection
resolves one for the CWD, see `dsh-emacs-new-session'."
  (or (dsh-emacs-workspace-id-at-point)
      (and (derived-mode-p 'dsh-emacs-mode)
           (dsh-emacs--workspace-for-session
            (dsh-emacs--active-session-id)))))

(defun dsh-emacs--project-root (&optional dir)
  "Project root directory of DIR (default `default-directory'), or nil.
Prefers project.el (`project-current' / `project-root', built-in from
Emacs 28 — this also reaches a user's `project-find-functions' finders
such as projectile), then the VC root, then a `.git' directory walk
(for directories project.el does not recognize).  Any failure in the
chain yields nil (no detection)."
  (condition-case nil
      (let* ((dir (expand-file-name (or dir default-directory)))
             (root (or
                    (when (and (require 'project nil t)
                               (fboundp 'project-current)
                               (fboundp 'project-root))
                      (let ((pr (project-current nil dir)))
                        (and pr (project-root pr))))
                    (when (and (require 'vc nil t)
                               (fboundp 'vc-root-dir))
                      (vc-root-dir dir))
                    (locate-dominating-file dir ".git"))))
        ;; project.el may hand back an unexpanded `~' form; the canonical
        ;; spellings downstream (workspace matching, `workspace/create')
        ;; expect an absolute path without a trailing slash.
        (and root (directory-file-name (expand-file-name root))))
    (error nil)))

(defun dsh-emacs--workspace-canonical-path (path)
  "Canonical directory form of PATH for workspace-path matching, or nil.
Mirrors the server's workspace uniqueness canon (`fs.realpath'): trailing
slashes, `..' segments and symlinks are resolved, so a project root
matches the workspace registered for it under any spelling."
  (when (and path (not (string-empty-p path)))
    (condition-case nil
        (directory-file-name (file-truename (expand-file-name path)))
      (error nil))))

(defun dsh-emacs--workspace-id-by-path (dir workspaces)
  "Id from WORKSPACES whose canonical path equals DIR, or nil."
  (when-let* ((want (dsh-emacs--workspace-canonical-path dir))
              (ws (cl-find want workspaces
                           :test #'equal
                           :key (lambda (workspace)
                                  (dsh-emacs--workspace-canonical-path
                                   (dsh-protocol-workspace-path workspace))))))
    (dsh-protocol-workspace-workspace-id ws)))

(declare-function dsh-emacs-events--host-upsert-workspace
                  "dsh-emacs-events" (workspace))
(declare-function dsh-emacs-events-open-stream
                  "dsh-emacs-events" (process endpoint args name handler))
(declare-function dsh-emacs-events-close-stream
                  "dsh-emacs-events" (process stream-id))

(defvar-local dsh-emacs--creation-context nil
  "Creation arguments (DIRECTORY WORKSPACE PRESET SERVER ID) for a draft.")

(defvar-local dsh-emacs--creation-presets nil
  "Preset ids offered by a host with no default for this draft.")

(defvar-local dsh-emacs--creation-pending nil
  "Identity of the pending creation attempt, or nil after failure.")

(defvar dsh-emacs-draft-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'dsh-emacs-retry-session-creation)
    map)
  "Keymap for a draft awaiting session creation.")

(define-derived-mode dsh-emacs-draft-mode text-mode "DSH Draft"
  "Edit a draft while its session is being created.
Sending and session commands are unavailable until creation succeeds.
After failure, `\\[dsh-emacs-retry-session-creation]' retries without
clearing the draft, using the last session identity confirmed by the server."
  (setq-local dsh-emacs--server-buffer-owner (dsh-emacs--server-capture-owner))
  (setq-local header-line-format nil))

(defun dsh-emacs-retry-session-creation ()
  "Create the draft's session or retry, choosing a preset if required."
  (interactive)
  (unless (and (derived-mode-p 'dsh-emacs-draft-mode)
               dsh-emacs--creation-context)
    (user-error "Not in a pending session draft"))
  (when dsh-emacs--creation-pending
    (user-error "Session is still being created; draft preserved"))
  (pcase-let* ((`(,dir ,workspace ,preset ,server ,id)
                dsh-emacs--creation-context)
               (context dsh-emacs--creation-context)
               (buf (current-buffer))
               (attempt (list id)))
    (when dsh-emacs--creation-presets
      (unless (equal server (dsh-emacs--server-base-url))
        (user-error "Restore the original server before choosing a preset"))
      (setq preset (completing-read "Agent preset: " dsh-emacs--creation-presets nil t))
      (unless (member preset dsh-emacs--creation-presets)
        (user-error "A preset is required"))
      (setq context (list dir workspace preset server id)
            dsh-emacs--creation-context context
            dsh-emacs--creation-presets nil))
    (setq dsh-emacs--creation-pending attempt
          header-line-format nil)
    (cl-labels
        ((fail (reason)
           (setq dsh-emacs--creation-pending nil
                 header-line-format
                 (concat (if dsh-emacs--creation-presets
                             "C-c C-c to choose a preset — "
                           "Creation failed — C-c C-c retries: ")
                         (replace-regexp-in-string "%" "%%" reason t t)))
           (message "Failed to create session: %s" reason))
         (step (fn &rest args)
           ;; Every continuation belongs to this draft and this attempt.
           (when (buffer-live-p buf)
             (with-current-buffer buf
               (when (and (derived-mode-p 'dsh-emacs-draft-mode)
                          (eq attempt dsh-emacs--creation-pending))
                 (condition-case err
                     (if (equal server (dsh-emacs--server-base-url))
                         (apply fn args)
                       (fail "Server changed; restore the original server to retry"))
                   ((error quit) (fail (error-message-string err))))))))
         (created (ok value)
           (if (not ok)
               (pcase (dsh-protocol-rpc-error-code
                       (dsh-protocol-rpc-error--from-alist value))
                 ((and (or "agent-preset/not-found" "agent-preset/invalid")
                       (guard preset))
                  ;; Retry a stale choice once without a preset.
                  (message "Preset %s unavailable; using the host default" preset)
                  (setq preset nil
                        context (list dir workspace nil server id)
                        dsh-emacs--creation-context context)
                  (create))
                 ("agent-preset/no-default"
                  ;; Only a manual retry may enter the minibuffer.
                  (setq dsh-emacs--creation-presets
                        (cdr (dsh-protocol-agent-preset-error--from-alist value))
                        dsh-emacs--creation-context (list dir workspace nil server id))
                  (fail (dsh-emacs-rpc-error-text value)))
                 (_ (fail (dsh-emacs-rpc-error-text value))))
             (widen)
             (let* ((session (dsh-protocol-session--from-alist value))
                    (sid (dsh-protocol-session-session-id session))
                    (text (buffer-substring-no-properties (point-min) (point-max)))
                    (offset (- (point) (point-min)))
                    (windows (mapcar
                              (lambda (win)
                                (cons win (- (window-point win) (point-min))))
                              (get-buffer-window-list buf nil t))))
               (unless (and (stringp sid) (not (string-empty-p sid)))
                 (error "Server returned no session identity"))
               ;; A used candidate may be replaced by the server.  Preserve
               ;; its authoritative ID if activation fails and we retry.
               (setq context (list dir workspace preset server sid)
                     dsh-emacs--creation-context context)
               (when-let* ((other (gethash sid dsh-emacs--chat-buffers))
                           ((buffer-live-p other))
                           ((not (eq other buf))))
                 (user-error "Session already opened elsewhere; draft preserved"))
               (dsh-emacs--cache-new-session
                sid workspace (dsh-protocol-session-agent-preset session))
               ;; Activation replaces the draft layout.  Recover its text even
               ;; if a user mode hook or connection setup signals an error.
               (condition-case err
                   (progn
                     (dsh-emacs--activate-chat-buffer sid buf)
                     (dsh-emacs--replace-input text)
                     (goto-char (+ dsh-emacs--input-marker offset))
                     (dolist (entry windows)
                       (when (and (window-live-p (car entry))
                                  (eq (window-buffer (car entry)) buf))
                         (set-window-point
                          (car entry) (+ dsh-emacs--input-marker (cdr entry)))))
                     (when (eq (window-buffer (selected-window)) buf)
                       (setq dsh-emacs--current-session sid
                             dsh-emacs--current-buffer buf)))
                 ((error quit)
                  (remhash sid dsh-emacs--chat-buffers)
                  (let ((inhibit-read-only t))
                    (dsh-emacs-draft-mode)
                    (setq-local dsh-emacs--buffer-session nil
                                dsh-emacs--creation-context context
                                dsh-emacs--creation-pending attempt)
                    (erase-buffer)
                    (insert text)
                    (goto-char (1+ offset)))
                  (signal (car err) (cdr err)))))))
         (create ()
           (dsh-emacs--rpc-async
            "session/create"
            (dsh-protocol-session-create-request id dir workspace preset)
            (lambda (ok value) (step #'created ok value))))
         (workspace-created (ok value)
           (if (not ok)
               (fail (format "Workspace creation: %s"
                             (dsh-emacs-rpc-error-text value)))
             (let ((ws (dsh-protocol-workspace-result-workspace
                        (dsh-protocol-workspace-result--from-alist value))))
               (unless ws (error "Workspace creation returned no workspace"))
               (setq workspace (dsh-protocol-workspace-workspace-id ws))
               (dsh-emacs-events--host-upsert-workspace ws)
               (create))))
         (ready (reason)
           (if reason
               (fail reason)
             (let ((root (and (not workspace)
                              dsh-emacs-new-session-auto-project
                              (dsh-emacs--server-local-host-p)
                              (dsh-emacs--project-root dir))))
               (when root
                 (setq workspace
                       (dsh-emacs--workspace-id-by-path
                        root dsh-emacs--workspaces)))
               (if (and root (not workspace))
                   (dsh-emacs--rpc-async
                    "workspace/create" (dsh-protocol-workspace-create-request root)
                    (lambda (ok value) (step #'workspace-created ok value)))
                 (create))))))
      (step (lambda ()
              (dsh-emacs-server-ensure-async
               (lambda (reason) (step #'ready reason))))))))

(defun dsh-emacs--require-chat-connection ()
  "Reject new chat buffers while an explicit connection can still fail."
  (when (eq dsh-emacs--connection-status 'connecting)
    (user-error "The dsh connection is still initializing"))
  (dsh-emacs--server-capture-owner))

;;;###autoload
(defun dsh-emacs-new-session (&optional cwd workspace-id preset)
  "Open an editable draft and create its session asynchronously.
CWD defaults to the current buffer's directory.  WORKSPACE-ID takes
precedence; otherwise a local project's workspace is resolved when
`dsh-emacs-new-session-auto-project' is non-nil.  PRESET is the agent
preset, or nil for the host default.

Interactively use the workspace under point or of the current chat.
A prefix argument selects a preset; otherwise use
`dsh-emacs-default-preset'.  Sending is unavailable until creation
succeeds.  Failures preserve the draft; C-c C-c retries.  Closing the
draft never reopens it, but a creation already accepted by the server
may still appear in the session list.  Return the draft buffer."
  (interactive
   (list nil (dsh-emacs--new-session-workspace)
         (if current-prefix-arg
             (dsh-emacs--read-preset dsh-emacs-default-preset)
           dsh-emacs-default-preset)))
  (dsh-emacs--require-chat-connection)
  (let ((dir (dsh-emacs--absolute-cwd cwd))
        (buf (generate-new-buffer "dsh-new-session"))
        (server (dsh-emacs--server-base-url))
        (id (concat "session-emacs-"
                    (secure-hash 'sha256
                                 (format "%s:%s:%s" (float-time)
                                         (emacs-pid) (random))))))
    (with-current-buffer buf
      (dsh-emacs-draft-mode)
      (setq-local default-directory (file-name-as-directory dir)
                  dsh-emacs--creation-context
                  (list dir workspace-id preset server id)))
    (dsh-emacs-ui-navigate (point-marker) #'pop-to-buffer buf)
    (with-current-buffer buf (dsh-emacs-retry-session-creation))
    buf))

;;;###autoload
(defun dsh-emacs-new-session-choose-preset ()
  "Create a new session after choosing its agent preset.
Like `dsh-emacs-new-session' (the workspace under point, the current
chat session's workspace, or the CWD's project workspace decides the
creation context), but always reads the preset first — bound to `C' in
the session list, next to `c' which creates immediately with
`dsh-emacs-default-preset'.  C-g during the preset prompt cancels the
creation."
  (interactive)
  (dsh-emacs-new-session nil (dsh-emacs--new-session-workspace)
                         (dsh-emacs--read-preset dsh-emacs-default-preset)))

(defun dsh-emacs--cache-new-session (session-id &optional workspace-id preset)
  "Cache the freshly created SESSION-ID so grouping and title updates work
before the next `session/list' refresh: insert a placeholder row (blank,
\"New Session\", PRESET when given) into `dsh-emacs--sessions' and, with
WORKSPACE-ID, append SESSION-ID to that workspace's `session-ids' (the
group renderer assigns sessions to workspaces from those ids).  Repaints
the session list.

The workspace attachment is deliberately INDEPENDENT of the session-row
insert: the core `$events' stream (`api-session/added') may deliver the new
session before the `session/create' RPC callback runs, so guarding both
actions behind the same not-yet-cached check would skip the attach and leave
the session in the Ungrouped bucket until a later `workspace/follow' frame
arrives."
  (let ((ws (and workspace-id
                 (cl-find-if (lambda (w)
                               (equal workspace-id
                                      (dsh-protocol-workspace-workspace-id w)))
                             dsh-emacs--workspaces))))
    (unless (dsh-emacs--chat-session-item session-id)
      (let ((cwd (if ws (dsh-protocol-workspace-path ws)
                   (dsh-emacs--absolute-cwd nil))))
        (dsh-emacs--sessions-add
         (dsh-protocol-session--from-alist
          (append (list (cons 'sessionId session-id)
                        (cons 'blank t)
                        (cons 'cwd cwd))
                  (and preset (list (cons 'agentPreset preset))))))))
    ;; Attach even when the session row already arrived via the core
    ;; `$events' stream (an `api-session/added' emit): membership comes solely
    ;; from the workspace `session-ids', so the row must be accounted there or
    ;; it renders in Ungrouped.  Idempotent by membership.
    (when (and ws
               (not (member session-id
                            (dsh-protocol-workspace-session-ids ws))))
      (setf (dsh-protocol-workspace-session-ids ws)
            (cons session-id
                  (dsh-protocol-workspace-session-ids ws))))
    (when (and (listp dsh-emacs--sessions)
               dsh-emacs--sessions-buffer
               (get-buffer dsh-emacs--sessions-buffer))
      (with-current-buffer (get-buffer dsh-emacs--sessions-buffer)
        (dsh-emacs-session--render))))
  session-id)

;; ---------------------------------------------------------------------------
;;  Agent preset (agentPreset) selection for new sessions
;; ---------------------------------------------------------------------------

(defun dsh-emacs--agent-presets-refresh ()
  "Refresh `dsh-emacs--agent-presets' from `agentPresets/list'.
Async: the response lands in the cache when it arrives; a failed RPC
leaves the previous cache (when any) untouched.  Returns nothing."
  (dsh-emacs--rpc-async "agentPresets/list" nil
                        (lambda (ok value)
                          (when ok
                            (setq dsh-emacs--agent-presets
                                  (dsh-protocol-agent-preset-list--from-alist
                                   value))))))

(defun dsh-emacs--preset-choices ()
  "((DISPLAY . ID) ...) preset choices for the new-session picker.
From the cached `agentPresets/list' roster (broken entries excluded).
DISPLAY is the preset's published `name', or its id when the declaration
carries none — shipped presets publish no name.  When two preset rows
render identically, each adds its id in parentheses so that picking one
still selects a single preset.  Nil before the first roster arrives."
  (let* ((presets (and dsh-emacs--agent-presets
                       (dsh-protocol-agent-preset-list-presets
                        dsh-emacs--agent-presets)))
         (rows (delq nil
                     (mapcar
                      (lambda (p)
                        (unless (dsh-protocol-agent-preset-broken p)
                          (cons (or (dsh-protocol-agent-preset-name p)
                                    (dsh-protocol-agent-preset-id p))
                                (dsh-protocol-agent-preset-id p))))
                      presets)))
         (seen (make-hash-table :test #'equal)))
    (dolist (row rows)
      (puthash (car row) (1+ (gethash (car row) seen 0)) seen))
    (mapcar (lambda (row)
              (if (> (gethash (car row) seen) 1)
                  (cons (format "%s (%s)" (car row) (cdr row)) (cdr row))
                row))
            rows)))

(defun dsh-emacs--preset-default-id (&optional default)
  "Preset id the new-session picker pre-selects, or nil.
DEFAULT (the configured `dsh-emacs-default-preset') wins when it is a
valid choice; otherwise the roster's `isDefault' preset; otherwise nil
(no pre-selection)."
  (let ((choices (dsh-emacs--preset-choices)))
    (or (and default (rassoc default choices) default)
        (let ((presets (and dsh-emacs--agent-presets
                            (dsh-protocol-agent-preset-list-presets
                             dsh-emacs--agent-presets))))
          (cl-some (lambda (p)
                     (and (dsh-protocol-agent-preset-is-default p)
                          (dsh-protocol-agent-preset-id p)))
                   presets)))))

(defun dsh-emacs--read-preset (&optional default)
  "Read an agent preset id for a new session; nil keeps the host default.
Choices come from the cached `agentPresets/list' roster; a cached roster is
refreshed in the background, while a missing one is fetched synchronously
after ensuring the server is ready, so the picker never opens without
choices.  A failed fetch signals `user-error' instead of creating with an
unchosen preset.  Pre-selects DEFAULT (the configured
`dsh-emacs-default-preset') when it is a valid choice, else the host's
`isDefault' preset — an empty RET accepts the pre-selection; without any
pre-selection picking is required (unknown input is rejected).  C-g
cancels the whole session creation."
  (if dsh-emacs--agent-presets
      (dsh-emacs--agent-presets-refresh)
    (dsh-emacs-server-ensure)
    (let ((res (dsh-emacs--rpc-request "agentPresets/list" nil)))
      (unless (car res)
        (user-error "Could not load the agent preset list: %s"
                    (dsh-emacs-rpc-error-text (cdr res))))
      (setq dsh-emacs--agent-presets
            (dsh-protocol-agent-preset-list--from-alist (cdr res)))))
  (let ((choices (dsh-emacs--preset-choices)))
    (unless choices
      (user-error "No agent presets are available"))
    (let* ((default-id (dsh-emacs--preset-default-id default))
           (default-name (and default-id
                              (car (rassoc default-id choices))))
           (picked (completing-read
                    (format "Agent preset for the new session%s: "
                            (if default-name
                                (format " (default %s)" default-name)
                              ""))
                    choices nil t nil nil default-name)))
      (cond ((and picked (not (string-empty-p picked)))
             (or (cdr (assoc picked choices)) default-id))
            (default-name default-id)
            (t nil)))))

;;;###autoload
(defun dsh-emacs-open-session (session-id &optional address other-window)
  "Open SESSION-ID, optionally with subagent ADDRESS in OTHER-WINDOW.
If its chat buffer is live, just select it: transcript, draft, point and
realtime stream are preserved, and no other chat is touched.  Otherwise
initialize a new buffer and connect its per-session mux stream.  ADDRESS
applies only to that initialization; a live buffer was addressed when it
was created.  Reopening never reconnects a live buffer; use
\\[dsh-emacs-refresh] to force a resync."
  (interactive (list (or (dsh-emacs--completing-session-id "Open session: ")
                         (user-error "No session selected"))))
  (dsh-emacs--require-chat-connection)
  (when (and address
             (equal (dsh-protocol-subagent-address-mode address) "external"))
    (user-error "External subagents have no local conversation"))
  (let* ((departure (point-marker))
         (existing (gethash session-id dsh-emacs--chat-buffers))
         (live (buffer-live-p existing))
         (buf (if live
                  existing
                (dsh-emacs-server-ensure)
                ;; First open, or the buffer was killed: use the list title,
                ;; with an <N> suffix so same-titled sessions can coexist.
                (get-buffer-create
                 (generate-new-buffer-name
                  (dsh-emacs--chat-buffer-name session-id))))))
    (setq dsh-emacs--current-session session-id
          dsh-emacs--current-buffer buf)
    (unless live
      (dsh-emacs--activate-chat-buffer session-id buf address))
    (if (and address (not live))
        (prog1
            (pop-to-buffer buf
                           (when other-window '(display-buffer-pop-up-window)))
          (setq dsh-emacs--subagent-departure departure))
      (dsh-emacs-ui-navigate
       departure #'pop-to-buffer buf
       (when other-window '(display-buffer-pop-up-window))))))

(defun dsh-emacs--activate-chat-buffer (session-id buf &optional address)
  "Initialize BUF and connect it to SESSION-ID, optionally at ADDRESS.
The caller owns server readiness and window selection."
  (puthash session-id buf dsh-emacs--chat-buffers)
  (with-current-buffer buf
    (setq-local dsh-emacs--buffer-session session-id
                dsh-emacs--buffer-subagent (or address dsh-emacs--buffer-subagent))
    ;; The cache may have drifted (auto summary/rename/workspace
    ;; move): align the list title and point the buffer's
    ;; default-directory at the session workspace (magit etc.
    ;; locate the project from it).  Must run after setq-local:
    ;; sync's guard requires buffer-session to match, and a
    ;; first-open buffer has no such local variable yet (it would
    ;; be silently skipped).
    (dsh-emacs--chat-buffer-sync session-id)
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    ;; Show the default model immediately as a segment-level
    ;; fallback only; the authoritative (provider, model, effort)
    ;; comes from the session row's modelSelection projection
    ;; (`dsh-emacs--chat-buffer-model-sync', arriving with list/
    ;; projection frames) — trusting the default was the root
    ;; cause of the mode-line showing the wrong model.
    (dsh-emacs-modeline-set-model dsh-emacs-default-model)
    (dsh-emacs--chat-buffer-model-sync session-id buf)
    ;; Feed the server contextPressure snapshot to the mode-line
    ;; segment on open.  Must come after `dsh-emacs-mode' (whose
    ;; define-derived-mode runs kill-all-local-variables) and
    ;; `dsh-emacs-modeline-setup': a snapshot fed in earlier is
    ;; wiped by the mode switch, so ctx% never appears (the
    ;; classic first-open symptom).
    (dsh-emacs--chat-buffer-context-sync session-id buf)
    ;; The agent preset (agentPreset) comes from the session
    ;; list cache; fetch session/list once when it is missing.
    (unless dsh-emacs--buffer-subagent
      (dsh-emacs--link-session-preset session-id))
    ;; Fresh buffers start at anchor 0; the follow snapshot seeds the
    ;; transcript, so no separate history fetch precedes the connect.
    (unless dsh-emacs--buffer-subagent
      (dsh-emacs-command-catalog-prefetch session-id))
    ;; Pre-warm the skill catalog (`skills/list') too: the same "/" popup
    ;; lists commands and skills, so its first trigger should not block on
    ;; two synchronous round trips (see dsh-emacs-skill.el).
    (unless dsh-emacs--buffer-subagent
      (dsh-emacs-skill-prefetch session-id))
    ;; Pre-warm the @ reference candidate cache (files + session roster) so
    ;; the first "@" popup reads warm cache.  Buffer-local cache, so it must
    ;; run in the chat buffer (see dsh-emacs-reference.el).
    (unless dsh-emacs--buffer-subagent
      (dsh-emacs-reference-prefetch session-id))
    ;; Mode-line setup appends its anchor newline at point-max.  Return point
    ;; to the editable prompt so the cursor stays on the `❯' line.
    (goto-char dsh-emacs--input-marker)
    ;; Connect: the first `session/follow' item is the snapshot that seeds
    ;; the transcript (see `dsh-emacs-events--follow-snapshot'), followed by
    ;; gapless live event frames — no history/stream hand-off gap exists.
    (dsh-emacs--subagent-input-update)
    ;; The core connection is client-wide, not list-owned: a chat opened
    ;; directly (M-x dsh-emacs-open-session, or a new session after
    ;; `session/create') must start it too, or its queue projections,
    ;; questions and approvals never arrive.  A live connection is a no-op.
    (dsh-emacs-events-host-connect)
    (dsh-emacs-events-connect buf))
  buf)

(defun dsh-emacs-open-subagent (parent entry &optional other-window)
  "Open catalog ENTRY through its direct PARENT, optionally in OTHER-WINDOW."
  (let ((address (dsh-emacs-subagent-address parent entry)))
    (dsh-emacs-open-session (dsh-protocol-subagent-entry-id entry) address other-window)
    (dsh-emacs-subagent--refresh-summaries)))

(defun dsh-emacs-notify--open (session-id instance generation &optional endpoint-key)
  "Open SESSION-ID's chat after its desktop notification was clicked.
Reuse a live chat or resolve a closed child's direct parent from the catalog.
Raise and focus the selected frame when Emacs is graphical.
ENDPOINT-KEY is the endpoint fingerprint captured with the action; a nil
fingerprint (an action created before fingerprints existed) has expired."
  (condition-case err
      (progn
        (unless (and (equal instance dsh-emacs--connection-instance)
                     (equal endpoint-key
                            (secure-hash 'sha256 (dsh-emacs--server-base-url)))
                     (dsh-emacs--server-current-p generation (dsh-emacs--server-base-url)))
          (user-error "This dsh notification has expired"))
        (let* ((live (buffer-live-p (gethash session-id dsh-emacs--chat-buffers)))
               (owner
                (unless live
                  (catch 'found
                    (maphash
                     (lambda (parent _state)
                       (when-let* ((entry
                                    (cl-find session-id
                                             (dsh-emacs-subagent--value
                                              parent 'subagentCatalog)
                                             :test #'equal
                                             :key #'dsh-protocol-subagent-entry-id)))
                         (throw 'found (cons parent entry))))
                     dsh-emacs--subagent-catalogs)
                    nil)))
               (session (unless (or live owner)
                          (dsh-emacs--chat-session-item session-id))))
          (if (or live owner
                  (and session
                       (not (equal (dsh-protocol-session-origin session)
                                   "subagent"))))
              (progn
                (if owner
                    (dsh-emacs-open-subagent (car owner) (cdr owner))
                  (dsh-emacs-open-session session-id))
                (when (display-graphic-p)
                  (select-frame-set-input-focus (selected-frame))))
            (message "dsh: the notified session is no longer available"))))
    (error (message "dsh: cannot open the notified session (%s)"
                    (error-message-string err)))))

(defun dsh-emacs--subagent-input-update ()
  "Apply child input presentation; command guards independently enforce policy."
  (when dsh-emacs--buffer-subagent
    (setq dsh-emacs--subagent-input-read-only
          (and (dsh-emacs-subagent-input-reason dsh-emacs--buffer-subagent) t)
          buffer-read-only dsh-emacs--subagent-input-read-only)
    (dsh-emacs-composer-render)))

;; ---------------------------------------------------------------------------
;;  Switch session within the same workspace (directly from a chat buffer)
;; ---------------------------------------------------------------------------

(defun dsh-emacs--workspace-sessions (workspace-id)
  "Return visible sessions in WORKSPACE-ID in recency order.
Use the same visibility rules as the session list."
  (when-let* ((ws (dsh-emacs--workspace-by-id workspace-id)))
    (let ((session-ids (dsh-protocol-workspace-session-ids ws)))
      (dsh-emacs-session--sort-by-recency
       (cl-remove-if
        (lambda (s)
          (or (not (dsh-emacs-session--visible-p s))
              (not (member (dsh-protocol-session-session-id s)
                           session-ids))))
        dsh-emacs--sessions)))))

(defun dsh-emacs--workspace-label (workspace-id)
  "Human label of WORKSPACE-ID: title, else path basename, else the id."
  (or (dsh-emacs--workspace-title workspace-id)
      (dsh-emacs-session--workspace-basename
       (dsh-emacs--workspace-path workspace-id))
      workspace-id))

(defun dsh-emacs--switch-prompt (workspace-id &optional all)
  "Return the completing-read prompt for switching sessions.
WORKSPACE-ID scopes the prompt to one workspace; non-nil ALL asks
across all workspaces."
  (cond
   (all "Switch session (all workspaces): ")
   (workspace-id (format "Switch session in %s: "
                         (dsh-emacs--workspace-label workspace-id)))
   (t "Switch session: ")))

(defun dsh-emacs--workspace-title (workspace-id)
  "Return the title of the workspace with WORKSPACE-ID, or nil."
  (when-let* ((ws (dsh-emacs--workspace-by-id workspace-id)))
    (dsh-protocol-workspace-title ws)))

(defun dsh-emacs--workspace-path (workspace-id)
  "Return the path of the workspace with WORKSPACE-ID, or nil."
  (when-let* ((ws (dsh-emacs--workspace-by-id workspace-id)))
    (dsh-protocol-workspace-path ws)))

(defun dsh-emacs--workspace-for-session (session-id)
  "Return the workspace id SESSION-ID belongs to, or nil when ungrouped."
  (when-let* ((ws (dsh-emacs--workspace-containing session-id)))
    (dsh-protocol-workspace-workspace-id ws)))


(defun dsh-emacs--sessions-reindex ()
  "Rebuild `dsh-emacs--sessions-by-id' from `dsh-emacs--sessions'."
  (unless (hash-table-p dsh-emacs--sessions-by-id)
    (setq dsh-emacs--sessions-by-id (make-hash-table :test 'equal)))
  (let ((table dsh-emacs--sessions-by-id))
    (clrhash table)
    (dolist (session dsh-emacs--sessions)
      (puthash (dsh-protocol-session-session-id session) session table))
    (setq dsh-emacs--sessions-by-id-state
          (list dsh-emacs--sessions (car-safe dsh-emacs--sessions) table))))

(defun dsh-emacs--sessions-index ()
  "Return the persistent session-id → session struct hash table.
It indexes `dsh-emacs--sessions' and rebuilds lazily when the list was
replaced or its head swapped directly.  Production mutations go through
`dsh-emacs--sessions-install', `dsh-emacs--sessions-add',
`dsh-emacs--sessions-remove' and `dsh-emacs--sessions-promote', so the
index stays current without rescanning.  Rebindings through `let' or
`setq' are noticed by the list identity check on the next lookup."
  (let ((state dsh-emacs--sessions-by-id-state))
    (unless (and (consp state)
                 (eq dsh-emacs--sessions (nth 0 state))
                 (eq (car-safe dsh-emacs--sessions) (nth 1 state))
                 (eq dsh-emacs--sessions-by-id (nth 2 state)))
      (dsh-emacs--sessions-reindex)))
  dsh-emacs--sessions-by-id)

(defun dsh-emacs--sessions-install (sessions)
  "Replace `dsh-emacs--sessions' with SESSIONS and rebuild its index."
  (setq dsh-emacs--sessions sessions)
  (dsh-emacs--sessions-reindex))

(defun dsh-emacs--sessions-add (session)
  "Insert SESSION at the front of `dsh-emacs--sessions' and its index."
  (let* ((index (dsh-emacs--sessions-index))
         (id (dsh-protocol-session-session-id session)))
    (puthash id session index)
    (setq dsh-emacs--sessions (cons session dsh-emacs--sessions))
    (setq dsh-emacs--sessions-by-id-state
          (list dsh-emacs--sessions session index))))

(defun dsh-emacs--sessions-remove (session-id)
  "Remove SESSION-ID from `dsh-emacs--sessions' and its index."
  (let ((index (dsh-emacs--sessions-index)))
    (setq dsh-emacs--sessions
          (cl-remove-if-not
           (lambda (session)
             (not (equal session-id
                         (dsh-protocol-session-session-id session))))
           dsh-emacs--sessions))
    (remhash session-id index)
    (setq dsh-emacs--sessions-by-id-state
          (list dsh-emacs--sessions (car-safe dsh-emacs--sessions) index))))

(defun dsh-emacs--sessions-promote (session)
  "Move SESSION to the front of `dsh-emacs--sessions' and its index."
  (let* ((index (dsh-emacs--sessions-index))
         (id (dsh-protocol-session-session-id session)))
    (puthash id session index)
    (setq dsh-emacs--sessions
          (cons session (delq session dsh-emacs--sessions)))
    (setq dsh-emacs--sessions-by-id-state
          (list dsh-emacs--sessions session index))))

(defun dsh-emacs--workspaces-by-session ()
  "Hash table session-id → owning workspace-id for `dsh-emacs--workspaces'."
  (let ((index (make-hash-table :test 'equal
                                :size (length dsh-emacs--sessions))))
    (dolist (ws dsh-emacs--workspaces)
      (let ((ws-id (dsh-protocol-workspace-workspace-id ws)))
        (dolist (sid (dsh-protocol-workspace-session-ids ws))
          (puthash sid ws-id index))))
    index))

(defun dsh-emacs--switch-entry-label (session &optional session-index ws-index ws-label-fn)
  "Completion label for SESSION when switching across workspaces:
display title followed by the owning workspace title, so same-titled
sessions from different workspaces stay tellable apart.  SESSION-INDEX
(session-id → struct) and WS-INDEX (session-id → workspace-id) make the
lookups O(1) over many sessions; WS-LABEL-FN maps a workspace-id to its
display label (default `dsh-emacs--workspace-label', which re-scans
`dsh-emacs--workspaces' per call — pass a memoized resolver when the
candidate list is large)."
  (let* ((id (dsh-protocol-session-session-id session))
         (item (if session-index
                   (gethash id session-index)
                 (dsh-emacs--chat-session-item id)))
         (title (or (and item (dsh-emacs-session--display-title item)) id))
         (ws-id (if ws-index
                    (gethash id ws-index)
                  (dsh-emacs--workspace-for-session id))))
    (if ws-id
        (format "%s (%s)" title
                (if ws-label-fn
                    (funcall ws-label-fn ws-id)
                  (dsh-emacs--workspace-label ws-id)))
      title)))

(defun dsh-emacs--switch-candidates (vec string limit)
  "Bound the candidate universe VEC delivers to the completion UI.
VEC holds (LABEL . ID) pairs in recency order; STRING is the current
minibuffer input; LIMIT caps the empty-input offer.  On empty input only
the first LIMIT (most recently active) labels are handed over, so
sustained navigation rebuilds a small list per keystroke instead of a
multi-hundred one — the in-memory equivalent of counsel-rg consuming its
subprocess output in bounded increments.  Once the user types a filter
the full universe is returned and the user's `completion-styles' narrow
it as usual, so older sessions stay reachable."
  (let ((out nil)
        (n 0))
    (if (not (string-empty-p string))
        (cl-loop for rec across vec collect (car rec))
      (catch 'limit
        (cl-loop for rec across vec
                 do (push (car rec) out)
                 (setq n (1+ n))
                 when (>= n limit)
                 do (throw 'limit (nreverse out)))
        (nreverse out)))))

(defun dsh-emacs--switch-table (vec limit)
  "Function completion table over VEC of (LABEL . ID) pairs.
Hands the completion framework a bounded candidate universe (see
`dsh-emacs--switch-candidates') with standard programmed-completion
semantics: trivial boundaries/metadata, and the entries the framework
filters with the user's `completion-styles'.  Both candidate universes are
fixed for this VEC and LIMIT, so they are computed once when the picker
starts rather than rebuilt on every keystroke; the returned label lists
are shared read-only inputs to `complete-with-action'."
  (let ((bounded (dsh-emacs--switch-candidates vec "" limit))
        (all (dsh-emacs--switch-candidates vec "x" limit)))
    (lambda (string pred action)
      (if (or (eq (car-safe action) 'boundaries) (eq action 'metadata))
          nil
        (complete-with-action action
                              (if (string-empty-p string) bounded all)
                              string pred)))))

(defun dsh-emacs--switch-id-table (vec)
  "Hash display label → session id for VEC; the most recent one wins.
Labels are not guaranteed unique across sessions (same title in one
workspace), so first-write wins to keep the recency-first pick."
  (let ((table (make-hash-table :test 'equal :size (length vec))))
    (cl-loop for rec across vec
             unless (gethash (car rec) table)
             do (puthash (car rec) (cdr rec) table))
    table))

(defun dsh-emacs--switch-title (session &optional session-index)
  "Display title for SESSION: the list-row title, else the session id.
SESSION-INDEX (session-id → struct) makes the lookup O(1) over many
sessions; it defaults to building one from `dsh-emacs--sessions'."
  (let* ((id (dsh-protocol-session-session-id session))
         (index (or session-index (dsh-emacs--sessions-index)))
         (item (gethash id index)))
    (or (and item (dsh-emacs-session--display-title item)) id)))

(defun dsh-emacs--switch-entry-labels (candidates session-index ws-index ws-label
                                                  &optional show-workspace)
  "Return the (LABEL . ID) completion entries for CANDIDATES.
Labels are the bare display titles: workspace names never take part in
filtering, so typing a workspace name does not narrow the list.  Without
SHOW-WORKSPACE, a workspace title is appended (via
`dsh-emacs--switch-entry-label') only when several candidates share one
display title, so same-titled sessions from different workspaces stay
tellable apart.  With SHOW-WORKSPACE every label stays a bare title because
the picker shows each row's workspace tag after the title.  Session ids are
never shown.  When even that label collides, the row keeps the same visible text
and gets a unique numeric suffix marked with an empty `display' property,
keeping the completion strings distinct so each row still maps to its own
session.  Preserves CANDIDATES' (recency) order."
  (let ((counts (make-hash-table :test 'equal))
        (occurrences (make-hash-table :test 'equal))
        (used (make-hash-table :test 'equal))
        (entries nil))
    ;; First pass: count display-title occurrences (duplicate
    ;; titles need workspace disambiguation)
    (dolist (s candidates)
      (let ((title (dsh-emacs--switch-title s session-index)))
        (puthash title (1+ (gethash title counts 0)) counts)))
    ;; Second pass: build (label . id); unique titles show bare.  A
    ;; repeated visible label gets an invisible ` [N]' suffix; `used' holds
    ;; raw strings so the suffix cannot collide with another visible title.
    (dolist (s candidates)
      (let* ((id (dsh-protocol-session-session-id s))
             (title (dsh-emacs--switch-title s session-index))
             (base (if (and (not show-workspace)
                            (> (gethash title counts 0) 1))
                       (dsh-emacs--switch-entry-label
                        s session-index ws-index ws-label)
                     title))
             (n (1+ (gethash base occurrences 0)))
             (raw (if (= n 1) base (format "%s [%d]" base n))))
        (puthash base n occurrences)
        (while (gethash raw used)
          (setq n (1+ n)
                raw (format "%s [%d]" base n)))
        (puthash raw t used)
        (let ((label
               (if (equal raw base)
                   base
                 ;; Keep the unique raw text for completion and lookup;
                 ;; hide only the generated suffix from the displayed row.
                 (let ((label (concat base
                                      (propertize (substring raw (length base))
                                                  'display ""))))
                   (put-text-property 0 1 'dsh-emacs-switch-label-width
                                      (string-width base) label)
                   label))))
          (push (cons label id) entries))))
    (nreverse entries)))

(defun dsh-emacs--switch-label-width (label)
  "Return the display width of switch completion LABEL.
Collision suffixes appended by `dsh-emacs--switch-entry-labels' are
hidden, so their label carries the visible width explicitly."
  (or (get-text-property 0 'dsh-emacs-switch-label-width label)
      (string-width label)))

(defun dsh-emacs--switch-activity-suffix (time column)
  "Return the activity-time suffix for a switch candidate.
TIME is the session's formatted compact activity time and COLUMN is the
display column where activity times start.  A single space carries the
same `:align-to' display property as the session list, so Emacs places
the time at that column regardless of the title's rendered glyph widths
(wide CJK characters are not as wide as two ASCII columns in every
font).  The display-only time never becomes part of the candidate label.
Return nil when TIME is nil."
  (when time
    (concat (propertize " " 'display `(space :align-to ,column))
            (propertize time 'face 'dsh-emacs-muted-face))))

;;;###autoload
(defun dsh-emacs-switch-workspace-session (&optional all)
  "Switch to another session in the same workspace as the current one.
Prompts for a session from the current workspace's session list; opens or
focuses its chat buffer on selection.  The current session itself is
never offered.  When all sessions are in the Ungrouped bucket (no known
workspaces), falls back to switching any cached session.

With prefix argument ALL, or via `dsh-emacs-switch-session', offer
every visible session across all workspaces (the Ungrouped bucket
included) instead.  That picker appends a muted tag naming the row's
workspace after the session title, before the relative time; the tag is
display-only and workspace names never take part in filtering.

The completion list is capped at `dsh-emacs-switch-max-candidates'
entries while the input is empty (recency-first; type to narrow the full
set), so navigating a large session list never churns a multi-hundred
candidate rebuild per keystroke — mirroring how counsel-rg consumes its
results in bounded increments."
  (interactive "P")
  (dsh-emacs-server-ensure)
  (let* ((session-id (dsh-emacs--active-session-id))
         (workspace-id (unless all (dsh-emacs--workspace-for-session session-id)))
         ;; Build the index once per call: per-candidate
         ;; title/workspace lookups drop from a linear scan
         ;; (O(n)/O(n·m)) to a hash O(1), so many sessions no longer
         ;; stall.
         (session-index (dsh-emacs--sessions-index))
         (ws-index (dsh-emacs--workspaces-by-session))
         ;; Memoize workspace display names: each workspace is
         ;; resolved once (`dsh-emacs--workspace-label' scans the
         ;; workspace list per call).
         (ws-label-cache (make-hash-table :test 'equal))
         (ws-label (lambda (ws-id)
                     (or (gethash ws-id ws-label-cache)
                         (puthash ws-id
                                  (dsh-emacs--workspace-label ws-id)
                                  ws-label-cache))))
         (candidates
          (cl-remove-if
           (lambda (s)
             (equal (dsh-protocol-session-session-id s) session-id))
           (if workspace-id
               ;; Members of the same workspace are already filtered by
               ;; the visibility rules (non-archived/subagent/blank) and
               ;; sorted by activity time.
               (dsh-emacs--workspace-sessions workspace-id)
             (dsh-emacs-session--sort-by-recency
              (cl-remove-if-not #'dsh-emacs-session--visible-p
                                dsh-emacs--sessions))))))
    (if (null candidates)
        (message (if all
                     "No other sessions"
                   "No other sessions in this workspace"))
      (let* ((entries (dsh-emacs--switch-entry-labels
                         candidates session-index ws-index ws-label all))
             (vec (vconcat entries))
             (id-table (dsh-emacs--switch-id-table vec))
             (table (dsh-emacs--switch-table
                     vec dsh-emacs-switch-max-candidates))
             ;; The all-workspaces picker names every row's workspace in a
             ;; column after the title.  It is display-only so workspace
             ;; names still never narrow filtering.
             (workspace-tag
              (lambda (label)
                (when all
                  (let* ((id (gethash label id-table))
                         (ws-id (and id (gethash id ws-index)))
                         (name (if ws-id
                                   (funcall ws-label ws-id)
                                 "Ungrouped")))
                    (propertize (format "[%s]" name)
                                'face 'dsh-emacs-muted-face)))))
             ;; Freeze each row's relative time for this picker so the
             ;; width measured below and the drawn suffix cannot disagree.
             (activity-times
              (let ((times (make-hash-table :test 'equal)))
                (pcase-dolist (`(,label . ,id) entries)
                  (when-let* ((session (gethash id session-index))
                              (time (dsh-emacs-session--compact-time
                                     (dsh-protocol-session-updated-at
                                      session))))
                    (puthash label time times)))
                times))
             ;; Titles fill a fixed field like the session list: at least
             ;; its column width, widened by any title past it.  The extra
             ;; six columns leave room for a completion frontend's leading
             ;; icon (Nerd Icons adds an arrow) and the list's two-column
             ;; gap.  `:align-to' then places the next column at that display
             ;; column, not at a count of padding spaces.
             (title-column
              (max dsh-emacs-session--time-column
                   (+ 6 (cl-loop for (label . _id) in entries
                                 maximize (dsh-emacs--switch-label-width label)
                                 into width
                                 finally return (or width 0)))))
             ;; In the all-workspaces picker the muted workspace tags form
             ;; their own left-aligned column after the title field, and
             ;; the activity times get a second fixed column after the widest
             ;; tag plus a two-column gap.  The scoped picker has no tag
             ;; column, so its time stays at `title-column'.
             (workspace-width
              (if all
                  (cl-loop for (label . _id) in entries
                           for tag = (funcall workspace-tag label)
                           maximize (string-width tag) into width
                           finally return (or width 0))
                0))
             (time-column
              (if all (+ title-column workspace-width 2) title-column))
             ;; Workspace tag and activity time are display-only
             ;; affixation/annotation, so filtering still matches titles and
             ;; scoped disambiguators only.  Both ride the same suffix: an
             ;; align-to space puts the muted tag at `title-column', then
             ;; the time's own align-to space puts it at `time-column'.
             (row-suffix
              (lambda (label)
                (let ((tag (funcall workspace-tag label))
                      (time (dsh-emacs--switch-activity-suffix
                             (gethash label activity-times) time-column)))
                  (if tag
                      (concat (propertize " " 'display
                                          `(space :align-to ,title-column))
                              tag (or time ""))
                    time))))
             (completion-extra-properties
              (list :annotation-function row-suffix
                    :affixation-function
                    (lambda (labels)
                      (mapcar (lambda (label)
                                (list label ""
                                      (or (funcall row-suffix label) "")))
                              labels))))
             (picked (dsh-emacs-ui--completing-read-ordered
                      (dsh-emacs--switch-prompt workspace-id all)
                      table nil t)))
        (when picked
          (let ((target-id (gethash picked id-table)))
            (when target-id
              (dsh-emacs-open-session target-id))))))))

;;;###autoload
(defun dsh-emacs-switch-session ()
  "Switch to another session across ALL workspaces (Ungrouped included).
The all-workspaces counterpart of `dsh-emacs-switch-workspace-session':
every visible session is offered, the current session itself is never
offered, and each row shows a muted `[workspace]' tag after its title
(`[Ungrouped]' outside a workspace).  Also bound to `C-c M-l'."
  (interactive)
  (dsh-emacs-switch-workspace-session 'all))

(defun dsh-emacs--completing-session-id (prompt &optional filter empty-message)
  "Read a session id with completion against the cached session list.
Choices show the display title (like the list); the returned value is
always the session id.  FILTER, when given, restricts the candidates to
the sessions it accepts (unarchive offers only the archived rows); when
that leaves nothing to choose, signal EMPTY-MESSAGE instead of letting
`completing-read' fail on an empty collection."
  (let* ((index (dsh-emacs--sessions-index))
         (sessions (if filter
                       (cl-remove-if-not filter dsh-emacs--sessions)
                     dsh-emacs--sessions))
         (entries (mapcar (lambda (s)
                            (let* ((id (dsh-protocol-session-session-id s))
                                   (item (gethash id index)))
                              (cons (format "%-30s  %s"
                                            (or (and item
                                                     (dsh-emacs-session--display-title item))
                                                id)
                                            id)
                                    id)))
                          sessions)))
    (unless entries
      (user-error "%s" (or empty-message "No session to choose from")))
    (cdr (assoc (completing-read prompt entries nil t) entries))))

(defun dsh-emacs--fork-failure-text (value)
  "Explain a failed `session/fork' with error VALUE.
An unavailable-preset error also lists the preset ids the server does
provide; every other failure uses the generic RPC error text."
  (let ((preset-error
         (dsh-protocol-agent-preset-error--from-alist value)))
    (if (and preset-error (cdr preset-error))
        (format "%s; available presets: %s"
                (dsh-emacs-rpc-error-text value)
                (string-join (cdr preset-error) ", "))
      (dsh-emacs-rpc-error-text value))))

;;;###autoload
(defun dsh-emacs-fork-session (session-id &optional at-seq)
  "Fork SESSION-ID into a new child session that inherits its history.
AT-SEQ selects an exact inclusive event boundary.  When omitted, the child
inherits through the latest completed turn.  After the RPC confirms, the
list refreshes and the child buffer opens with the same workspace path."
  (interactive (list (dsh-emacs--completing-session-id "Fork session: ")))
  (unless (or (null at-seq) (and (integerp at-seq) (>= at-seq 0)))
    (user-error "Invalid fork event sequence: %S" at-seq))
  (dsh-emacs-subagent-require 'mutate session-id)
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async "session/fork"
                        (dsh-protocol-session-fork-request session-id at-seq)
                        (lambda (ok value)
                          (if (not ok)
                              (message "Failed to fork session: %s"
                                       (dsh-emacs--fork-failure-text value))
                            (let ((child-id
                                   (dsh-protocol-session-session-id
                                    (dsh-protocol-session--from-alist value))))
                              (unless child-id
                                (user-error "session/fork returned no sessionId"))
                              (dsh-emacs-list-sessions)
                              (message "Forked %s -> %s" session-id child-id)
                              (dsh-emacs-open-session child-id))))))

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

(defun dsh-emacs--session-preset (session-id)
  "Return the agentPreset cached for SESSION-ID, or nil when unknown."
  (when-let* ((item (dsh-emacs--chat-session-item session-id)))
    (dsh-protocol-session-agent-preset item)))

(defun dsh-emacs--link-session-preset (session-id)
  "Fill the mode-line agent preset for SESSION-ID.
Uses the cached session list when possible; otherwise refreshes
`session/list' once through `dsh-emacs-list-sessions--fetch' and lets the sync
feed the preset from the response.  SAFE outside a chat buffer: that fetch
runs from the hidden session-cache buffer, so a killed caller cannot drop the
callback, and it brackets the round trip with the refresh replay so a live
status/title frame that lands mid-flight survives the stale snapshot.
The lazy fetch also covers the ctx% snapshot on first open: a session
missing from `dsh-emacs--sessions' has no `contextPressure' to feed the
mode-line either (see `dsh-emacs--chat-buffer-context-sync'), so the same
fetch — whose callback calls `dsh-emacs--chat-buffers-sync-all' — brings
preset, context snapshot, title and workspace in one round trip."
  (if (and (dsh-emacs--chat-session-item session-id)
           (dsh-emacs--session-preset session-id))
      ;; Cached row already carries the `agentPreset' projection: feed the
      ;; mode line through the shared sync (same source the cache refresh
      ;; uses for model/ctx), so the preset and its siblings stay consistent.
      (dsh-emacs--chat-buffer-preset-sync session-id (current-buffer))
    ;; No cached row/preset yet: use the shared, replay-protected refresh
    ;; rather than installing a raw `session/list' response.  A brand-new
    ;; session on first open is missing from the cache, and a stale response
    ;; must not roll back state the core stream already delivered.
    (dsh-emacs-list-sessions--fetch)))

(defun dsh-emacs-archive-session (session-id)
  "Archive SESSION-ID: remove it from its workspace view.
`workspace/archiveSession' (still the only session-removal RPC; there is
no `session.delete'); `dsh-emacs-unarchive-session' is its dsh 0.1.6
inverse.  Refreshes the archived set and the session list on success."
  (interactive (list (dsh-emacs--completing-session-id "Archive session: ")))
  (dsh-emacs-subagent-require 'mutate session-id)
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async "workspace/archiveSession"
                        (dsh-protocol-workspace-archive-session-request session-id)
                        (lambda (ok value)
                          (if ok
                              (progn
                                (setq dsh-emacs--archived-sessions
                                      (dsh-emacs--normalize-archived
                                       (dsh-protocol-archived-set-archived-session-ids
                                        (dsh-protocol-archived-set--from-alist value))))
                                (dsh-emacs-list-sessions)
                                (message "Session archived"))
                            (message "Failed to archive: %s"
                                     (dsh-emacs-rpc-error-text value))))))

(defun dsh-emacs--archived-session-p (session)
  "Whether SESSION is in the cached archived set."
  (and dsh-emacs--archived-sessions
       (gethash (dsh-protocol-session-session-id session)
                dsh-emacs--archived-sessions)))

(defun dsh-emacs-unarchive-session (session-id)
  "Restore archived SESSION-ID to its workspace view.
`workspace/unarchiveSession' (dsh 0.1.6), the inverse of archiving: the
host drops the id from its registry-global archive set and treats an id
it no longer holds archived as a no-op, so a lost race with another
surface reports success.  The returned set refreshes the archived cache
and the session list."
  (interactive (list (dsh-emacs--completing-session-id
                      "Unarchive session: " #'dsh-emacs--archived-session-p
                      "No archived session can be restored")))
  (dsh-emacs-subagent-require 'mutate session-id)
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async "workspace/unarchiveSession"
                        (dsh-protocol-workspace-archive-session-request session-id)
                        (lambda (ok value)
                          (if ok
                              (progn
                                (setq dsh-emacs--archived-sessions
                                      (dsh-emacs--normalize-archived
                                       (dsh-protocol-archived-set-archived-session-ids
                                        (dsh-protocol-archived-set--from-alist value))))
                                (dsh-emacs-list-sessions)
                                (message "Session restored"))
                            (message "Failed to restore session: %s"
                                     (dsh-emacs-rpc-error-text value))))))

(defun dsh-emacs-rename-session (session-id new-title)
  "Rename session SESSION-ID to NEW-TITLE.
Interactively the target is read with completion, except inside a chat
buffer, where that buffer's own session is renamed without a picker; the
title prompt is prefilled with the session's current title."
  (interactive
   (let* ((sid (or (and (derived-mode-p 'dsh-emacs-mode)
                        (dsh-emacs--active-session-id))
                   (dsh-emacs--completing-session-id "Rename session: ")))
          (item (dsh-emacs--chat-session-item sid)))
     (list sid
           (read-string "New title: "
                        (or (and item (dsh-emacs-session--title item)) "")))))
  (dsh-emacs-subagent-require 'mutate session-id)
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async "session/rename"
                        (dsh-protocol-session-rename-request session-id new-title)
                        (lambda (ok value)
                          (if ok
                              (progn
                                (dsh-emacs-list-sessions)
                                (message "Session renamed"))
                            (message "Failed to rename: %s"
                                     (dsh-emacs-rpc-error-text value))))))

;;; ---------------------------------------------------------------------------
;;;  Workspace management
;;; ---------------------------------------------------------------------------

(defun dsh-emacs--normalize-archived (archived)
  "Normalize ARCHIVED (JSON array) into a hash table of session ids."
  (let ((table (make-hash-table :test 'equal)))
    (dolist (id (dsh-protocol--list archived))
      (puthash id t table))
    table))

;;;###autoload
(defun dsh-emacs-list-workspaces ()
  "Re-baseline the workspace cache from the core `workspace/follow' stream.
The 0.1.2 protocol has no `workspace/list' RPC: the list state comes from
the `workspace/follow' logical stream (a baseline frame on open).  A
refresh re-opens that stream on the live core connection (retiring the
previous one first).  The fresh baseline replaces workspaces, archives
and pin ranks and repaints the list.
When no core connection is open it is started, and the connect's own
`workspace/follow' baseline (opened by `dsh-emacs-events--host-open' once
the handshake completes) repaints — no immediate re-baseline is attempted
on a not-yet-handshaken socket."
  (interactive)
  (dsh-emacs-server-ensure)
  (unless (dsh-emacs-events--core-workspace-rebaseline)
    (dsh-emacs-events-host-connect)))

;;;###autoload
(defun dsh-emacs-create-workspace (path)
  "Create a workspace.  PATH is the path of an existing directory."
  (interactive "DWorkspace directory: ")
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async "workspace/create"
                        (dsh-protocol-workspace-create-request (expand-file-name path))
                        (lambda (ok value)
                          (if ok
                              (progn
                                (dsh-emacs-list-workspaces)
                                (message "Workspace created"))
                            (message "Failed to create workspace: %s"
                                     (dsh-emacs-rpc-error-text value))))))

;;;###autoload
(defun dsh-emacs-rename-workspace (workspace-id new-title)
  "Rename workspace."
  (interactive
   (list (read-string "Workspace id: ")
         (read-string "New workspace title: ")))
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async "workspace/rename"
                        (dsh-protocol-workspace-rename-request workspace-id new-title)
                        (lambda (ok value)
                          (if ok
                              (progn
                                (dsh-emacs-list-workspaces)
                                (message "Workspace renamed"))
                            (message "Failed to rename: %s"
                                     (dsh-emacs-rpc-error-text value))))))

;;;###autoload
(defun dsh-emacs-delete-workspace (workspace-id)
  "Delete workspace.  The directory and session logs are not deleted."
  (interactive
   (let ((id (read-string "Delete workspace id: ")))
     (if (yes-or-no-p (format "Delete workspace %s? " id))
         (list id)
       (keyboard-quit))))
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async "workspace/delete"
                        (dsh-protocol-workspace-delete-request workspace-id)
                        (lambda (ok value)
                          (if ok
                              (progn
                                (dsh-emacs-list-workspaces)
                                (message "Workspace deleted"))
                            (message "Failed to delete: %s"
                                     (dsh-emacs-rpc-error-text value))))))

;;;###autoload
(defun dsh-emacs-move-workspace (workspace-id before-workspace-id)
  "Move WORKSPACE-ID before BEFORE-WORKSPACE-ID in the workspace order.
With nil BEFORE-WORKSPACE-ID the workspace moves to the end.
Mirrors dsh web's drag ordering (`workspace/insertBefore'): the response
carries the authoritative workspaceIds, which reorder the local cache so
the session list regroups immediately (the `workspace/follow' stream also
repaints)."
  (interactive
   (list (read-string "Move workspace id: ")
         (let ((s (read-string "Insert before workspace id (blank for end): " nil nil t)))
           (and (not (string-empty-p s)) s))))
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async "workspace/insertBefore"
                        (dsh-protocol-workspace-insert-before-request
                         workspace-id before-workspace-id)
                        (lambda (ok value)
                          (if ok
                              (progn
                                (let* ((ids (dsh-protocol-workspace-order--from-alist value))
                                       (ids-by-local
                                        (delq nil
                                              (mapcar
                                               (lambda (ws)
                                                 (let ((id (dsh-protocol-workspace-workspace-id ws)))
                                                   (and id (cons id ws))))
                                               dsh-emacs--workspaces))))
                                  (when ids
                                    (setq dsh-emacs--workspaces
                                          (append
                                           (delq nil (mapcar (lambda (id)
                                                               (cdr (assoc id ids-by-local)))
                                                             ids))
                                           (delq nil (mapcar
                                                      (lambda (pair)
                                                        (unless (member (car pair) ids)
                                                          (cdr pair)))
                                                      ids-by-local))))
                                    ;; Refresh workspaces in parallel so
                                    ;; membership/order stays authoritative.
                                    (dsh-emacs-list-workspaces)))
                                (message "Workspace reordered"))
                            (message "Failed to reorder: %s"
                                     (dsh-emacs-rpc-error-text value))))))

;;; ---------------------------------------------------------------------------
;;;  Chat mode
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-chat-tab ()
  "Visit the next approval action or complete the current draft.
From an empty composer start at the first action.  From the last
action return to the draft.  Text in the composer keeps its completion."
  (interactive)
  (let* ((end (dsh-emacs--composer-boundary))
         (in-input (and end (>= (point) dsh-emacs--input-marker)))
         (start (cond (in-input (point-min))
                      ((get-text-property (point) 'dsh-emacs-approval-frame)
                       (button-end (button-at (point))))
                      (t (point)))))
    (if (and end (or (not in-input) (= end dsh-emacs--input-marker))
             (dsh-emacs--chat-has-actionable-approvals-p))
        (goto-char (or (text-property-not-all start end 'dsh-emacs-approval-frame nil)
                       end))
      (call-interactively #'completion-at-point))))

(defun dsh-emacs--approval-key (command)
  "Expose COMMAND only while this chat has an actionable approval card."
  (when (dsh-emacs--chat-has-actionable-approvals-p) command))

(defun dsh-emacs--in-editable-input-p ()
  "Return non-nil when point is in the editable input area."
  (and (markerp dsh-emacs--input-marker)
       (eq (marker-buffer dsh-emacs--input-marker) (current-buffer))
       (<= (marker-position dsh-emacs--input-marker)
           (point)
           (dsh-emacs--input-end))))

(defvar-local dsh-emacs--line-move-stock-p nil
  "Non-nil when this buffer's previous line move used stock editing motion.
Line-start transcript moves clear it, so stock goal-column memory starts a
fresh chain when a later move enters the editable input.")

(defun dsh-emacs--call-stock-line-move (stock arg try-vscroll)
  "Call stock STOCK line command with ARG and TRY-VSCROLL in a chat buffer.
When the previous command was a stock-compatible editing move in this
buffer, map the previous wrapper symbol to its stock counterpart in
`last-command', so stock goal-column memory sees a normal
`next-line'/`previous-line' chain across directions, option values and
`line-move-visual' settings.  Record that the stock chain is active."
  (let ((last-command
         (if (and dsh-emacs--line-move-stock-p
                  (memq last-command '(dsh-emacs-next-line
                                       dsh-emacs-previous-line)))
             (if (eq last-command 'dsh-emacs-next-line)
                 'next-line
               'previous-line)
           last-command)))
    (setq dsh-emacs--line-move-stock-p t)
    (funcall stock arg try-vscroll)))

(defun dsh-emacs--normalize-line-move-point ()
  "Keep point on a valid line after line-start motion succeeds or fails.
Pull a position below the editable input back to its end and a position
left of the prompt on the input line to the edit start.  A failed move can
stop on the structural phantom line or mid-row; post-command hooks do not
run after the error, so the motion commands normalize before signaling."
  (let ((end (dsh-emacs--input-end))
        (marker (and (markerp dsh-emacs--input-marker)
                     (eq (marker-buffer dsh-emacs--input-marker)
                         (current-buffer))
                     (marker-position dsh-emacs--input-marker))))
    (cond
     ((> (point) end) (goto-char end))
     ;; On the prompt line, left of the prompt icon: the marker is on the
     ;; same line, so this row's end reaches at least the marker.  Transcript
     ;; rows above end before the prompt line and are left untouched.
     ((and marker (< (point) marker) (>= (line-end-position) marker))
      (goto-char marker)))))

(defun dsh-emacs--line-start-move (arg)
  "Move ARG visual lines, landing at the start of the target line.
ARG must be nonzero.  Return non-nil when all ARG lines were crossed;
otherwise leave point at the farthest reachable line start and return nil."
  (let ((moved (vertical-motion (cons 0 arg))))
    (if (> arg 0)
        (>= moved arg)
      (<= moved arg))))

(defun dsh-emacs--vertical-move (arg stock try-vscroll)
  "Move ARG visual lines in a chat buffer, using STOCK for editing motion.
STOCK is `next-line' or `previous-line' and TRY-VSCROLL is passed through
to it for the composer's stock movement.  Outside the editable input,
when `dsh-emacs-line-move-to-line-start' is non-nil and no explicit
`goal-column' is set, move by visual lines and land at each target line's
start.  Inside the composer, keep stock column-preserving motion when the
probed target row is editable or below the input; a move targeting a
transcript row above the prompt lands at that row's start without invoking
the column-preserving motion."
  (let ((stock-arg (if (eq stock #'previous-line) (- arg) arg)))
    (cond
     ((or (not dsh-emacs-line-move-to-line-start) goal-column (zerop arg))
      (dsh-emacs--call-stock-line-move stock stock-arg try-vscroll))
     ((dsh-emacs--in-editable-input-p)
      (let* ((start (point))
             (marker (marker-position dsh-emacs--input-marker))
             (input-line-start (save-excursion
                                 (goto-char marker)
                                 (line-beginning-position)))
             (moved (vertical-motion (cons 0 arg)))
             (target (point))
             (complete (if (> arg 0) (>= moved arg) (<= moved arg))))
        (if (< target input-line-start)
            ;; The target row is in the transcript above: go straight to its
            ;; start; the column-preserving motion never runs for this move.
            (progn
              (setq temporary-goal-column nil
                    dsh-emacs--line-move-stock-p nil)
              (dsh-emacs--normalize-line-move-point)
              (unless complete
                (signal (if (< arg 0) 'beginning-of-buffer 'end-of-buffer)
                        nil)))
          ;; The target row is inside the composer or below it: keep stock
          ;; column-preserving editing motion, including its goal-column
          ;; memory around short rows and bottom clamping.
          (goto-char start)
          (condition-case err
              (progn
                (dsh-emacs--call-stock-line-move stock stock-arg try-vscroll)
                (dsh-emacs--normalize-line-move-point))
            ((beginning-of-buffer end-of-buffer)
             (dsh-emacs--normalize-line-move-point)
             (signal (car err) (cdr err)))))))
     (t
      (setq temporary-goal-column nil
            dsh-emacs--line-move-stock-p nil)
      (let ((complete (dsh-emacs--line-start-move arg)))
        (dsh-emacs--normalize-line-move-point)
        (unless complete
          (signal (if (< arg 0) 'beginning-of-buffer 'end-of-buffer)
                  nil)))))))

(defun dsh-emacs-next-line (&optional arg try-vscroll)
  "Move point down ARG visual lines, landing at each line's start by default.
In the read-only transcript this replaces stock column-preserving
`next-line' (Up/Down and `C-p' / `C-n' in a chat buffer).  Editing inside
the composer keeps stock motion except when the move leaves the input
for the transcript.  See `dsh-emacs-line-move-to-line-start'."
  (interactive "^p\np")
  (dsh-emacs--vertical-move (or arg 1) #'next-line try-vscroll))

(defun dsh-emacs-previous-line (&optional arg try-vscroll)
  "Move point up ARG visual lines, landing at each line's start by default.
The upward counterpart of `dsh-emacs-next-line'; see
`dsh-emacs-line-move-to-line-start'."
  (interactive "^p\np")
  (dsh-emacs--vertical-move (- (or arg 1)) #'previous-line try-vscroll))

(defvar dsh-emacs-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'dsh-emacs-send-or-stop)
    (define-key map (kbd "C-c C-b") #'dsh-emacs-interrupt-turn)
    (define-key map (kbd "C-c C-q") #'dsh-emacs-list-queue)
    (define-key map (kbd "C-c C-j") #'dsh-emacs-list-jobs)
    (define-key map (kbd "C-c C-p") #'dsh-emacs-answer-question)
    (define-key map (kbd "C-c C-t") #'dsh-emacs-hold-question)
    (define-key map (kbd "C-c y")
                '(menu-item "" dsh-emacs-approve-tool :filter dsh-emacs--approval-key))
    (define-key map (kbd "C-c n")
                '(menu-item "" dsh-emacs-reject-tool :filter dsh-emacs--approval-key))
    (define-key map (kbd "C-c C-r") #'dsh-emacs-refresh)
    (define-key map (kbd "C-c C-o") #'dsh-emacs-load-older-history)
    (define-key map (kbd "C-c >") #'dsh-emacs-goto-latest)
    (define-key map (kbd "C-c C-l") #'dsh-emacs-list-sessions-display)
    (define-key map (kbd "C-c C-s") #'dsh-emacs-switch-workspace-session)
    (define-key map (kbd "C-c M-s") #'dsh-emacs-switch-session)
    (define-key map (kbd "C-c M-l") #'dsh-emacs-switch-session)
    (define-key map (kbd "C-c C-w") #'dsh-emacs-copy-dwim)
    (define-key map (kbd "C-c C-y") #'dsh-emacs-fork-message-at-point)
    (define-key map (kbd "C-c C-f") #'dsh-emacs-modeline-toggle)
    (define-key map (kbd "C-c C-a") #'dsh-emacs-attach-file)
    (define-key map (kbd "C-c C-v") #'dsh-emacs-attach-clipboard-image)
    (define-key map (kbd "C-c C-d") #'dsh-emacs-clear-attachments)
    ;; `s-v' pastes the clipboard image when there is one, else text;
    ;; stock Emacs maps the key to `yank' globally.
    (define-key map (kbd "s-v") #'dsh-emacs-paste)
    (define-key map (kbd "C-c C-m") #'dsh-emacs-select-model)
    (define-key map (kbd "C-c C-e") #'dsh-emacs-select-effort)
    (define-key map (kbd "C-c C-g") dsh-emacs-goal-map)
    (define-key map (kbd "C-c C-!") #'dsh-emacs-shell-process-kill)
    (define-key map (kbd "M-p") #'dsh-emacs-input-history-back)
    (define-key map (kbd "M-n") #'dsh-emacs-input-history-forward)
    (define-key map (kbd "TAB") #'dsh-emacs-chat-tab)
    ;; Up/Down, C-p and C-n land at the start of the target line in the
    ;; transcript; the commands keep stock editing motion in the composer.
    (define-key map [remap next-line] #'dsh-emacs-next-line)
    (define-key map [remap previous-line] #'dsh-emacs-previous-line)
    ;; Delete keys treat a reference chip as an atomic, directional unit
    ;; only in chat buffers; stock commands stay untouched everywhere else.
    (define-key map [remap delete-char] #'dsh-emacs-reference-delete-forward)
    (define-key map [remap delete-backward-char]
                #'dsh-emacs-reference-delete-backward)
    (define-key map [drag-n-drop] #'dsh-emacs--dnd-attach)
    map)
  "Keymap for chat mode.")

(defun dsh-emacs--chat-buffer-clear-modified ()
  "`kill-buffer-query-functions' hook: drop the modified flag so killing a
dsh chat buffer never prompts to save a session transcript (which is never
persisted to disk).  Returns t to allow the kill: a query function that
returns nil silently blocks `kill-buffer' (the docstring says \"if any of
them returns nil, the buffer is not killed\")."
  (set-buffer-modified-p nil)
  t)

(defun dsh-emacs--chat-buffer-keep-clean (&rest _)
  "`after-change-functions' hook: keep the transcript buffer unmodified.
The buffer is a live session view that is never saved, so every programmatic
insert (history render, streaming, input sync) must leave it unmodified:
some tab/window managers query `buffer-modified-p' before closing a buffer
and prompt \"save?\".  Restore the flag without invalidating the mode line
after every text or property edit; session statistics refresh separately."
  (restore-buffer-modified-p nil))

(defvar-local dsh-emacs--completed-turn nil
  "Latest turn that reached the end of this transcript, excluding older pages.")

(defvar-local dsh-emacs--acknowledged-record nil
  "Reading record for which this chat already attempted an acknowledgement.")

(defvar dsh-emacs--reading-timer nil
  "One deferred visibility check for the selected chat.")

(defun dsh-emacs--pending-reading ()
  "Return the unseen completion matching this chat's rendered turn."
  (when-let* ((id dsh-emacs--buffer-session)
              (records dsh-emacs-events--readings)
              (record (gethash id records))
              (turn dsh-emacs--completed-turn)
              ((and (not (eq record dsh-emacs--acknowledged-record))
                    (equal turn (dsh-protocol-reading-completed record))
                    (> turn (dsh-protocol-reading-read record)))))
    record))

(defun dsh-emacs--acknowledge-visible ()
  "Acknowledge a completed turn only after its transcript tail is visible."
  (setq dsh-emacs--reading-timer nil)
  (let ((window (selected-window)))
    (with-current-buffer (window-buffer window)
      (when-let* ((record (dsh-emacs--pending-reading))
                  ((and (frame-focus-state) (not (buffer-narrowed-p))))
                  (tail (dsh-emacs-render--input-insert-point))
                  ((and (> tail (point-min))
                        (pos-visible-in-window-p (1- tail) window))))
        (setq dsh-emacs--acknowledged-record record)
        ;; Unlike an explicit read, this preserves a manual reminder.
        (dsh-emacs-session--mark dsh-emacs--buffer-session 'acknowledge
                                 dsh-emacs--completed-turn)))))

(defun dsh-emacs--schedule-reading (&rest _)
  "Coalesce stream and window changes until redisplay can show the reply."
  (when (and (not dsh-emacs--reading-timer)
             (with-current-buffer (window-buffer (selected-window))
               (dsh-emacs--pending-reading)))
    (setq dsh-emacs--reading-timer
          (run-with-idle-timer 0 nil #'dsh-emacs--acknowledge-visible))))

(define-derived-mode dsh-emacs-mode fundamental-mode "DSH"
  "DeepSeek Harness chat mode.
\\{dsh-emacs-mode-map}"
  (setq-local dsh-emacs--server-buffer-owner (dsh-emacs--server-capture-owner))
  (dolist (hook '(window-selection-change-functions window-buffer-change-functions
                  window-scroll-functions post-command-hook))
    (add-hook hook #'dsh-emacs--schedule-reading nil t))
  (setq-local mode-name '(:eval (dsh-emacs-modeline--mode-name)))
  (setq buffer-read-only nil)
  (setq truncate-lines nil)
  (setq word-wrap t)
  ;; telega-style scroll discipline: with point in the input area, vertical
  ;; scrolling keeps the `❯' line visible (recenters rather than jumping far
  ;; away), page commands land on line boundaries, and scrolling past the
  ;; top/bottom wraps to the other end instead of erroring.
  (setq-local scroll-conservatively 101)
  (setq-local next-screen-context-lines 0)
  (setq-local scroll-error-top-bottom t)
  (setq-local buffer-invisibility-spec '(t))
  (setq-local line-spacing 0.15)
  (buffer-enable-undo)
  (setq-local comment-start "// ")
  (setq-local comment-end "")
  (dsh-emacs-input-setup-completion)
  ;; imenu: index by user message, so M-x imenu jumps to any past input.
  ;; Auto-rescan rebuilds that directory once a history page has landed.  No
  ;; `require' of imenu is needed: the command is autoloaded and both variables
  ;; it owns take buffer-local values set here.
  (setq-local imenu-create-index-function #'dsh-emacs-imenu-create-user-index)
  (setq-local imenu-auto-rescan t)
  ;; Cards and fragments answer "is this window following new output?" through
  ;; the renderer's input-anchor policy, not the UI's generic bottom check.
  (setq-local dsh-emacs-ui--following-windows-function
              #'dsh-emacs-render--following-windows)

  ;; Mode-line assembly is done by `dsh-emacs-modeline-setup'
  ;; (called on session creation); do not override
  ;; mode-line-format here, keeping the user's default mode line.

  ;; Reset rendering state
  ;; add-hook prepends: disconnect and refresh the text first,
  ;; then release the Markdown body markers.
  (add-hook 'kill-buffer-hook #'dsh-emacs-render--cancel-markdown nil t)
  (add-hook 'change-major-mode-hook #'dsh-emacs-render--cancel-markdown nil t)
  (add-hook 'kill-buffer-hook #'dsh-emacs-events-disconnect nil t)
  (add-hook 'change-major-mode-hook #'dsh-emacs-events-disconnect nil t)
  (add-hook 'kill-buffer-hook #'dsh-emacs-queue--disconnect nil t)
  (add-hook 'change-major-mode-hook #'dsh-emacs-queue--disconnect nil t)
  ;; Job views follow the chat socket and share its lifetime.
  (add-hook 'kill-buffer-hook #'dsh-emacs-jobs--chat-closed nil t)
  (add-hook 'change-major-mode-hook #'dsh-emacs-jobs--chat-closed nil t)
  (add-hook 'kill-buffer-hook #'dsh-emacs--chat-buffer-untrack nil t)
  ;; The core connection outlives one chat; close it only when the last
  ;; owner (list or chat) is gone.  Append so the untrack hook above has
  ;; already removed this buffer from the registry.
  (add-hook 'kill-buffer-hook #'dsh-emacs-events--host-maybe-disconnect t t)
  ;; Leaving the chat mode releases ownership.  The hook runs before the
  ;; local session variable is killed, so untrack first; the owner check
  ;; then closes the core stream when this was the last owner (a failed
  ;; activation leaves the buffer in draft mode the same way).
  (add-hook 'change-major-mode-hook #'dsh-emacs-events--host-maybe-disconnect
            nil t)
  (add-hook 'change-major-mode-hook #'dsh-emacs--chat-buffer-untrack nil t)
  ;; Chat buffers are never "modified": the session transcript
  ;; is not written to disk, so closing must not prompt to save
  (add-hook 'kill-buffer-query-functions #'dsh-emacs--chat-buffer-clear-modified nil t)
  (add-hook 'after-change-functions #'dsh-emacs--chat-buffer-keep-clean nil t)
  (dsh-emacs-input-setup-editing)
  (setq dsh-emacs--event-ready nil)
  (dsh-emacs-events--watchdog-stop)
  (dsh-emacs-events--health-stop)
  (setq dsh-emacs--ws-last-event-time nil
        dsh-emacs--ws-last-probe-time nil
        dsh-emacs--ws-probe-inflight nil)
  (dsh-emacs-render--reset-tool-tracking)
  ;; `!' local shell commands: kill a running process too when
  ;; the buffer is killed
  (dsh-emacs-shell-mode-setup)

  ;; Initialize the input area
  (dsh-emacs--setup-input-area)
  (dsh-emacs--subagent-input-update)
  ;; Reset Composer chrome with the buffer; the next projection or snapshot
  ;; rebuilds the chrome rows and their top marker.
  (dsh-emacs-composer-reset)
  (dsh-emacs--setup-attachments))

(defun dsh-emacs--active-session-id ()
  "Return the session id the current command context belongs to.
Resolves in this order:
1. the buffer-local `dsh-emacs--buffer-session' of the current chat buffer;
2. the global `dsh-emacs--current-session' as a fallback for list-buffer \ncommands and other contexts with no session ownership.
Interactive commands (send, interrupt, refresh, model picker) must resolve
here rather than reading the global directly: with several session buffers
open, the global points at the last-opened session while the user may be
editing inside an earlier one.  Pending drafts never use that fallback."
  (unless (derived-mode-p 'dsh-emacs-draft-mode)
    (dsh-emacs--server-capture-owner)
    (or dsh-emacs--buffer-session dsh-emacs--current-session)))

(defun dsh-emacs-current-session ()
  "Return this buffer's active session id, or the last selected id.
Return nil for an unconnected client or a pending draft.  Retired buffer
contexts signal `user-error'; this accessor never starts network work."
  (unless (memq dsh-emacs--connection-status '(disconnected disconnecting failed))
    (dsh-emacs--active-session-id)))

(defun dsh-emacs--busy-p ()
  "Return non-nil when this chat buffer is generating.
The chat stream's buffer-local flag drives the mode-line spinner.  The core
session-status projection can arrive before that stream's `turn/start', so
also consult the authoritative cached session row; otherwise `C-c C-c' can
misclassify a running host turn as idle and take the optimistic plain-submit
path."
  (or (and (boundp 'dsh-emacs--ml-busy) dsh-emacs--ml-busy)
      (when-let* ((session-id (dsh-emacs--active-session-id))
                  (session (dsh-emacs--chat-session-item session-id)))
        (dsh-protocol-session-running session))))

(defvar-local dsh-emacs--continuation nil
  "Latest (WATERMARK . FAILED-SEQ) for manual continuation in this chat.")

(defun dsh-emacs--continuable-failure ()
  "Return the failure sequence that this chat can currently continue."
  (and (cdr dsh-emacs--continuation)
       dsh-emacs--buffer-session
       (not dsh-emacs--buffer-subagent)
       dsh-emacs--event-ready dsh-emacs-events--host-ready
       (not dsh-emacs--pending-submissions)
       (not dsh-emacs--turn-awaiting)
       (not (dsh-emacs--busy-p))
       (not (cl-some (lambda (item)
                       (memq (dsh-protocol-queue-item-placement item)
                             '(queued steering)))
                     (dsh-emacs-queue-items)))
       (cdr dsh-emacs--continuation)))

(defun dsh-emacs--refresh-continuation (&optional update)
  "Recheck the action after a state change or a sequenced UPDATE.
Use `:reset' when retiring a host generation.  A late snapshot cannot
restore a failure already retired by a newer turn or an accepted retry."
  (cond ((eq update :reset) (setq dsh-emacs--continuation nil))
        ((and update (or (null dsh-emacs--continuation)
                         (> (car update) (car dsh-emacs--continuation))))
         (setq dsh-emacs--continuation update)))
  (dsh-emacs-render-continuation (dsh-emacs--continuable-failure)))

(defun dsh-emacs-continue-generation (&optional failure-seq)
  "Continue the latest eligible failed generation in this chat.
When called from a button, require its FAILURE-SEQ to still be current.
Keep the draft and staged attachments for a future ordinary prompt."
  (interactive)
  (let ((current (dsh-emacs--continuable-failure)))
    (unless (and current (or (null failure-seq) (equal failure-seq current)))
      (user-error "No matching failed generation is available to continue"))
    (dsh-emacs--submit-literal "" :continuation current)))

(defun dsh-emacs--start-turn ()
  "Start live progress and return the sole candidate for an early failure.
Any input recorded by the host supersedes this tentative attribution."
  (prog1 (and (length= dsh-emacs--turn-awaiting 1)
              (car dsh-emacs--turn-awaiting))
    (dsh-emacs--ml-busy-set t)))

(defun dsh-emacs--finish-turn (execution requests)
  "Settle local REQUESTS admitted by the live turn ending in EXECUTION.
An interrupted turn still retires its prompts without a completion notice."
  (let ((finished (cl-intersection requests dsh-emacs--turn-awaiting
                                   :test #'equal))
        (reason (dsh-protocol-execution-event-reason execution)))
    (setq dsh-emacs--completed-turn (dsh-protocol-execution-event-turn execution))
    (dsh-emacs--schedule-reading)
    (dolist (id finished)
      (setq dsh-emacs--turn-awaiting (delete id dsh-emacs--turn-awaiting))
      ;; A turn may fail before recording a message.  If HTTP is still
      ;; pending, its callback owns the last chance to roll the row back.
      (unless (assoc id dsh-emacs--pending-submissions)
        (dsh-emacs-render-retire-echo id)))
    (dsh-emacs--ml-busy-set nil)
    (when (and finished
               (not (member reason '("aborted" "interrupted" "cancelled"))))
      (dsh-emacs-notify--post
       dsh-emacs--buffer-session
       (if (equal reason "error")
           (format "✗ Run failed — %s"
                   (dsh-protocol-execution-event-message execution))
         "✓ Run finished")))))

(defun dsh-emacs-interrupt-turn ()
  "Interrupt the running session or its addressed subagent.

The server stops the agent mid-flight; the partial reply stays in the
transcript and `turn/end' arrives normally, which clears the spinner.
The pending-input queue is kept host-side: parked items stay parked
until the next wake (see `dsh-emacs-list-queue')."
  (interactive)
  (dsh-emacs-subagent-require 'stop)
  (let ((session-id (dsh-emacs--active-session-id)))
    (when (null session-id)
      (user-error "No session is open"))
    ;; The reply only acknowledges the request.  The ordered turn/end
    ;; event owns completion, even if the next turn has already started.
    (message "⏸ Stop requested")
    (dsh-emacs--rpc-async
     (if dsh-emacs--buffer-subagent "subagents/interruptByUser" "session/cancel")
     (if dsh-emacs--buffer-subagent
         (dsh-protocol-subagent-stop-request dsh-emacs--buffer-subagent)
       (dsh-protocol-session-cancel-request session-id))
     (lambda (ok value)
       (unless ok
         (message "Failed to interrupt: %s" (dsh-emacs-rpc-error-text value)))))))

(defun dsh-emacs-send-or-stop ()
  "Send the input as a message, or act on the running turn.

`!command' input runs locally before any server or busy-state checks.
When idle, the text after the `❯ ' prompt is submitted.  `C-u' explicitly
steers one nonempty message even if the local busy indicator has not caught up
with the host.  Otherwise, while a turn is executing (the mode-line spinner is
lit), the input is delivered per
`dsh-emacs-busy-enter-behavior': `queue' lines it up as the next turn,
`steer' wakes the running agent, `stop' issues `session/cancel' (the old
interrupt behavior).  With `queue'/`steer' and an EMPTY input the turn is
interrupted, so stopping stays one key away.  Success feedback arrives via the
`inbox' projection frame; `\\[dsh-emacs-interrupt-turn]'
(`C-c C-b') interrupts regardless of the behavior.

Staged attachments (`C-c C-v' clipboard image, `C-c C-a' file, drop) ride
this send: they are consumed at submit time, an empty caption falls back
to the staged file names (or a count when none are named), and a `!'
line carrying attachments is ordinary caption text (the attachments reach
the model, as `dsh-emacs--submit-prompt' documents).  A staged file is
uploaded when the send starts, so the send completes after that round
trip.  A prompt carrying attachments is never recorded for `M-p' recall —
replaying it as text would drop them."
  (interactive)
  (when (derived-mode-p 'dsh-emacs-draft-mode)
    (user-error "Session is not ready; draft preserved"))
  (when dsh-emacs--buffer-subagent
    (when (or (dsh-emacs-shell-parse (dsh-emacs--get-input))
              (dsh-emacs-command-parse (dsh-emacs--get-input)))
      (user-error "Commands are unavailable in subagent conversations"))
    (unless (and (dsh-emacs--busy-p)
                 (or (string-empty-p (string-trim (dsh-emacs--get-input)))
                     (and (null current-prefix-arg)
                          (eq dsh-emacs-busy-enter-behavior 'stop))))
      (dsh-emacs-subagent-require 'send)))

  (let* ((input (dsh-emacs--get-input))
         (attachments (dsh-emacs-pending-attachments)))
    (if-let* ((command (and (null attachments)
                            (dsh-emacs-shell-parse input))))
        (dsh-emacs-shell-submit input command)
      (dsh-emacs-server-ensure)
      (let* ((busy (dsh-emacs--busy-p))
             (steer-p (consp current-prefix-arg))
             (blank-p (string-empty-p (string-trim input)))
             (empty-p (and blank-p (null attachments))))
        ;; Consume staging before submitting so even a synchronous failure
        ;; can restore this draft.  The submit path owns clearing the input:
        ;; after the echo for ordinary messages, before uploading for files.
        ;; A synchronous exception restores the exact original caption.
        (cl-labels ((submit (mode)
                      (dsh-emacs--submit-track
                       (lambda (complete)
                         (condition-case err
                             (progn
                               (when (dsh-emacs-pending-attachments)
                                 (dsh-emacs--set-pending-attachments nil))
                               (dsh-emacs--submit-prompt input attachments mode))
                           ((error quit)
                            ;; A failure before input consumption may have
                            ;; removed staging alone.  Respect later edits.
                            (if (and attachments
                                     (equal input (dsh-emacs--get-input))
                                     (null (dsh-emacs-pending-attachments)))
                                (dsh-emacs--set-pending-attachments attachments)
                              (dsh-emacs--restore-draft input attachments))
                            (signal (car err) (cdr err))))
                         (funcall complete))
                       #'ignore)))
          (cond
           ((and steer-p (not empty-p)) (submit 'steer))
           (busy
            (if (or empty-p (eq dsh-emacs-busy-enter-behavior 'stop))
                (dsh-emacs-interrupt-turn)
              (submit dsh-emacs-busy-enter-behavior)))
           (empty-p (message "Please enter a message"))
           (t (submit nil))))))))

(defun dsh-emacs--valid-iana-time-zone-p (zone)
  "Return non-nil when ZONE names an installed IANA timezone."
  (and (stringp zone)
       (not (string-empty-p zone))
       (or (string= zone "UTC")
           (and (not (string-prefix-p "/" zone))
                (not (string-match-p "\\.\\." zone))
                (or (file-exists-p (expand-file-name zone "/usr/share/zoneinfo"))
                    (file-exists-p (expand-file-name zone
                                                      "/var/db/timezone/zoneinfo")))))))

(defun dsh-emacs--local-iana-time-zone ()
  "Return the IANA name linked by /etc/localtime, or nil."
  (condition-case nil
      (let ((localtime (file-truename "/etc/localtime")))
        (when (string-match "/zoneinfo/\\(.+\\)$" localtime)
          (match-string 1 localtime)))
    (error nil)))

(defun dsh-emacs--client-time-zone ()
  "Return a valid IANA timezone string for the prompt payload.
Abbreviations such as `CST' are deliberately rejected because they are
ambiguous and are not accepted by the dsh API."
  (let ((env-zone (getenv "TZ")))
    (cond
     ((dsh-emacs--valid-iana-time-zone-p env-zone) env-zone)
     ((let ((local-zone (dsh-emacs--local-iana-time-zone)))
        (when (dsh-emacs--valid-iana-time-zone-p local-zone)
          local-zone)))
     (t "UTC"))))

(defun dsh-emacs--confirm-prompt (request-id)
  "Prevent rollback once the host has shown prompt REQUEST-ID."
  (when-let* ((request-id)
              (step (assoc request-id dsh-emacs--pending-submissions)))
    (setcdr step t)))

(defun dsh-emacs--submit-track (start callback &optional step)
  "Give START a single-use completion owned by the originating buffer.
STEP lets a prompt share its confirmation state with the stream.
Call CALLBACK with the completion arguments, or no arguments to roll back
a synchronous startup failure before propagating it.  Keep the step live
through rollback and continuation, even on nonlocal exit."
  (let ((origin (current-buffer))
        (step (or step (list nil)))
        finished)
    (push step dsh-emacs--pending-submissions)
    (cl-labels
        ((complete (&rest args)
           (unless finished
             (setq finished t)
             (unwind-protect
                 (when (buffer-live-p origin)
                   (with-current-buffer origin
                     (when (memq step dsh-emacs--pending-submissions)
                       (apply callback args))))
               (when (buffer-live-p origin)
                 (with-current-buffer origin
                   (setq dsh-emacs--pending-submissions
                         (delq step dsh-emacs--pending-submissions))
                   (when (cdr dsh-emacs--continuation)
                     (dsh-emacs--refresh-continuation))))))))
      (condition-case err
          (progn
            (when (cdr dsh-emacs--continuation)
              (dsh-emacs--refresh-continuation))
            (funcall start #'complete))
        ((error quit)
         (complete)
         (signal (car err) (cdr err)))))))

(defun dsh-emacs--restore-draft (text attachments)
  "Restore TEXT and the STAGED attachments of a failed submit.
Leave a newer draft alone if either its text or staged attachments is
nonempty.  A restored file entry still carries its path, so the next
submit uploads it again and never reuses a spent receipt."
  (when (and (string-empty-p (or (dsh-emacs--get-input) ""))
             (null (dsh-emacs-pending-attachments)))
    (dsh-emacs--replace-input text)
    (when attachments
      (dsh-emacs--set-pending-attachments attachments))))

(defun dsh-emacs--submit-prompt (message &optional attachments mode)
  "Submit MESSAGE to the current session.

MODE requests deferred delivery (`queue' or `steer').  Otherwise resolve
busy behavior after any upload.  Deferred slash commands are literal input.
A leading ! without ATTACHMENTS runs locally even during a turn.

Image bytes travel inline.  Upload staged files before dispatch so the
prompt can include their receipts.  Keep the original draft for rollback
and exclude attachment-bearing messages from text-only recall."
  (dsh-emacs-subagent-require 'send)
  (when (and dsh-emacs--buffer-subagent attachments)
    (user-error "Attachments are unavailable in subagent conversations"))
  (if (cl-some #'dsh-emacs--attachment-file-p attachments)
      ;; Own a copy for this upload's display metadata.  Clear the draft
      ;; before the first round trip, then leave later edits alone.
      (let ((staged (copy-tree attachments)))
        (dsh-emacs--submit-track
         (lambda (complete)
           (dsh-emacs--clear-input)
           (dsh-emacs--upload-attachments
            (dsh-emacs--active-session-id) staged complete))
         (lambda (&optional ok parts err)
           (if ok
               (dsh-emacs--submit-dispatch
                message :parts parts :staged staged :mode mode
                :input-consumed t)
             ;; Nothing reached the model: restore the original staging,
             ;; unless a newer draft has taken its place.
             (dsh-emacs--restore-draft message attachments)
             (message "File upload failed: %s"
                      (if err (dsh-emacs-rpc-error-text err)
                        "transport error"))))))
    (dsh-emacs--submit-dispatch
     message :parts (delq nil (mapcar #'dsh-protocol-image-content-part
                                      attachments))
     :staged attachments :mode mode)))

(cl-defun dsh-emacs--submit-dispatch
    (message &key parts staged mode input-consumed)
  "Dispatch MESSAGE with resolved wire PARTS as MODE.
PARTS are tagged `session/prompt' content parts (image bytes inline, file
receipts) and STAGED the staged attachment entries they were resolved
from — the rollback record of this submit.  INPUT-CONSUMED means the
upload already cleared the original draft; subsequent edits belong to
another message.  This is the routing body of `dsh-emacs--submit-prompt'
once every staged file has become a receipt."
  (let* ((shell (and (null parts) (dsh-emacs-shell-parse message)))
         (delivery (or mode
                       (and dsh-emacs--buffer-subagent 'queue)
                       (and (not shell)
                            (not (eq dsh-emacs-busy-enter-behavior 'stop))
                            (dsh-emacs--busy-p)
                            dsh-emacs-busy-enter-behavior))))
    (cond
     ((and dsh-emacs--buffer-subagent
           (or shell (dsh-emacs-command-parse message)))
      (user-error "Commands are unavailable in subagent conversations"))
     (shell (dsh-emacs-shell-submit message shell))
     ((and (not delivery) (dsh-emacs-command-parse message))
      (let ((session-id (dsh-emacs--active-session-id)) temp-id)
        (dsh-emacs--submit-track
         (lambda (complete)
           (unless parts
             (dsh-emacs--push-input-history (string-trim message)))
           (unless input-consumed (dsh-emacs--clear-input))
           (setq temp-id (dsh-emacs-render-command-optimistic message))
           (dsh-emacs-command-execute
            session-id (string-trim message) parts complete))
         (lambda (&optional ok execution err)
           (dsh-emacs-render-command-settle temp-id)
           (cond
            ((not ok)
             (dsh-emacs--restore-draft message staged)
             (message "Command failed to run: %s"
                      (if err (dsh-emacs-rpc-error-text err)
                        "transport error")))
            ;; An admission miss falls back to literal text.  The original
            ;; draft is consumed and the input history already recorded.
            ((not execution)
             (dsh-emacs--submit-literal
              message :parts parts :staged staged
              :history-recorded t :input-consumed t)))))))
     (t (dsh-emacs--submit-literal
         message :parts parts :staged staged :mode delivery
         :input-consumed input-consumed)))))

(cl-defun dsh-emacs--submit-literal
    (message &key mode parts staged history-recorded input-consumed continuation)
  "Send MESSAGE and resolved PARTS without interpreting commands.
A non-nil MODE (`queue' or `steer') previews the message in the inbox.
With nil MODE, echo it in the transcript and await the turn in this chat.
Both immediate and queued input use queue delivery on the wire.

STAGED supplies display metadata and the original attachments for rollback.
HISTORY-RECORDED and INPUT-CONSUMED preserve work already done by a slash
command, upload or queue action, including a newer draft.
CONTINUATION is a failed turn's sequence.  It owns no draft or history entry."
  (dsh-emacs-subagent-require (if mode 'send 'mutate))
  (when (and dsh-emacs--buffer-subagent parts)
    (user-error "Attachments are unavailable in subagent conversations"))
  (let* ((session-id (dsh-emacs--active-session-id))
         (child dsh-emacs--buffer-subagent)
         (immediate (and (not mode) dsh-emacs--buffer-session))
         (caption (string-trim message))
         (text (if (and staged (string-empty-p caption))
                   (dsh-emacs--attachments-summary staged)
                 caption))
         (request-id (dsh-emacs--rpc-id))
         (step (list request-id))
         (delivery (if (member mode '(steer "steer")) "steer" "queue"))
         (zone (dsh-emacs--client-time-zone))
         (payload (if child
                      (dsh-protocol-subagent-prompt-request
                       child request-id delivery text zone)
                    (dsh-protocol-session-prompt-request
                     session-id request-id delivery
                     (if continuation 'continue (dsh-protocol-prompt-content text parts))
                     zone))))
    (dsh-emacs--submit-track
     (lambda (complete)
       (unless (or history-recorded parts continuation)
         (dsh-emacs--push-input-history text))
       ;; The stream may confirm the echo or end the turn before HTTP returns.
       (when immediate
         (push request-id dsh-emacs--turn-awaiting)
         (unless (string-empty-p text)
           (dsh-emacs-render-prompt-echo request-id text staged))
         (dsh-emacs-queue--track-submit request-id))
       (unless (or input-consumed continuation) (dsh-emacs--clear-input))
       (when mode (dsh-emacs-queue--track-submit request-id text))
       (dsh-emacs--rpc-async
        (if child "subagents/prompt" "session/prompt") payload complete))
     (lambda (&optional ok value)
       (cond
        ((not (or ok (cdr step)))
         (when immediate
           (setq dsh-emacs--turn-awaiting
                 (delete request-id dsh-emacs--turn-awaiting))
           (dsh-emacs-render-retire-echo request-id t))
         (dsh-emacs-queue--retire-submit request-id)
         (unless continuation (dsh-emacs--restore-draft message staged))
         (message (if mode "Failed to submit: %s" "Failed to send: %s")
                  (dsh-emacs-rpc-error-text value)))
        (immediate
         (when (and continuation (equal continuation (cdr dsh-emacs--continuation)))
           (setq dsh-emacs--continuation (list (car dsh-emacs--continuation))))
         (if (member request-id dsh-emacs--turn-awaiting)
             (dsh-emacs--ml-busy-set t)
           (dsh-emacs-render-retire-echo request-id))
         (dsh-emacs-render--follow-stream)
         (dsh-emacs-events-ensure-follow))))
     step)))

;;; ---------------------------------------------------------------------------
;;;  Permission, input history and chat commands
;;; ---------------------------------------------------------------------------

;;;###autoload
(defun dsh-emacs-set-permission ()
  "Choose a permission preset for the current session.
Reads the process-level `permissionPresets/catalog' (dsh 0.1.6; the
`permissions' session projection carries only the current value) and
switches through the `/permission' slash command — the namespace's only
write path — so the recorded `permission/preset' event drives the
mode-line `permission' segment exactly as it does for any other client.
The derived `custom' state is never offered: it is what the projection
reports when the effective knobs match no preset, not a switch target."
  (interactive)
  (dsh-emacs-subagent-require 'mutate)
  (dsh-emacs-server-ensure)
  (let ((session-id (dsh-emacs--active-session-id)))
    (unless session-id (user-error "Open or select a session first"))
    (dsh-emacs--rpc-async
     "permissionPresets/catalog" nil
     (lambda (ok value)
       (if (not ok)
           (message "Failed to list permission presets: %s"
                    (dsh-emacs-rpc-error-text value))
         (dsh-emacs--set-permission-prompt session-id value))))))

(defun dsh-emacs--set-permission-prompt (session-id value)
  "Read and apply a permission preset for SESSION-ID from catalog VALUE.
VALUE is the `permissionPresets/catalog' wire value; each option's label
and description come from the host so the picker matches dsh web.  Runs
inside the async RPC callback (a process filter), so a C-g during
`completing-read' is caught here instead of leaking out of the filter."
  (condition-case nil
      (let* ((catalog (dsh-protocol-permission-catalog--from-alist value))
             (entries
              (mapcar
               (lambda (option)
                 (let ((name (or (dsh-protocol-permission-option-name option)
                                 (dsh-protocol-permission-option-value option)))
                       (description (dsh-protocol-permission-option-description option)))
                   (cons (if (and (stringp description)
                                  (not (string-empty-p description)))
                             (format "%-20s  %s" name description)
                           name)
                         (dsh-protocol-permission-option-value option))))
               (dsh-protocol-permission-catalog-options catalog))))
        (if (not entries)
            (message "No permission preset available")
          (let ((picked (cdr (assoc (completing-read "Permission preset: "
                                                     entries nil t)
                                    entries))))
            (when picked
              (dsh-emacs-command-execute
               session-id (concat "/permission " picked) nil
               (lambda (ok execution err)
                 (cond
                  ((null ok)
                   (message "Permission switch failed: %s"
                            (if err (dsh-emacs-rpc-error-text err)
                              "transport error")))
                  ((null execution)
                   (message "The host did not admit /permission"))
                  (t
                   (message "%s"
                            (or (dsh-protocol-command-execution-text execution)
                                (if (equal "success"
                                           (dsh-protocol-command-execution-kind
                                            execution))
                                    "Permission updated"
                                  "Permission not changed")))))))))))
    (quit (message "Permission selection cancelled"))))

(defun dsh-emacs-refresh ()
  "Refresh the current chat buffer's event stream.
Only meaningful inside a chat buffer: the stream must belong to the
buffer-local session's own buffer.  Refreshing tears the `session/follow'
connection down and reconnects, so the fresh snapshot reseeds whatever
the previous stream missed (records carry original seqs; the
`dsh-emacs--anchor-seq' gate renders only what is new).  Outside a chat
buffer this refuses with a message instead of touching an unrelated
buffer (the old global `dsh-emacs--current-buffer' target hid that bug by
always pointing at the last-opened chat buffer, which mixed sessions)."
  (interactive)
  (dsh-emacs-server-ensure)
  (cond
   ((and (boundp 'dsh-emacs--buffer-session) dsh-emacs--buffer-session)
    ;; Connect owns teardown and saves busy before disconnect clears it.
    (dsh-emacs-events-connect (current-buffer)))
   ((dsh-emacs--active-session-id)
    (message "Refresh works inside a chat buffer (last session: %s)"
             (dsh-emacs--active-session-id)))
   (t
    (message "No session to refresh"))))

(defun dsh-emacs-list-sessions-display (&optional project-root)
  "Display the session list buffer.
With PROJECT-ROOT, expand its workspace and center its header when space
permits, only while the list's window is selected.
Matching waits for the workspace cache when necessary; no workspace is
created.  Without a match, retain the active-session navigation below.

The cursor lands on the invoking chat's session row (the last opened
session outside a chat), not on whatever row the buffer was showing.
`dsh-emacs-session-jump-target' chooses its shortcut or workspace row.
Opening the list is an explicit
\"where am I\" request, whereas a plain refresh (`g', events,
auto-refresh) keeps the row you are on.  The list is populated
asynchronously, so when that session is not in the cache yet the jump
stays pending until it is; if it sits in a folded group, that group is
expanded to show the row.  An active `w' workspace filter is cleared when
it would hide the row.

Opening reuses the cache: the session list is kept live by the core
`$events' stream (added/removed/title/archive frames) and by the local
cache update session creation already does, so a warm list is already
current and re-opening it needs no session-list round trip or
`workspace/follow' re-baseline.  Opening from a child expands its ancestors
and fetches any missing catalogs.  A cold session cache is fetched as before;
`g' and `dsh-emacs-list-sessions' remain the explicit refresh."
  (interactive)
  (let ((session-id (dsh-emacs--active-session-id))
        (buf (get-buffer-create dsh-emacs--sessions-buffer)))
    ;; Re-opening a live list must not re-run the major mode: that runs
    ;; `kill-all-local-variables', which wipes the buffer's fold overrides
    ;; (so groups the user folded with TAB come back expanded), its workspace
    ;; filter and its host-stream binding — the last one orphaned the live
    ;; stream and forced a reconnect on every open.  Keep the state and just
    ;; make sure the stream is up (an already-live stream is a no-op).
    (with-current-buffer buf
      (if (derived-mode-p 'dsh-emacs-session-mode)
          (dsh-emacs-events-host-connect)
        (dsh-emacs-session-mode)))
    ;; A warm cache is the whole state the list needs; only a cold one
    ;; (nothing fetched yet) has to be fetched.
    (unless (consp dsh-emacs--sessions)
      (dsh-emacs-list-sessions))
    ;; Select before arming/rendering: the jump excludes this window from
    ;; row restoration, and centering must operate on the window just opened.
    ;; Without a jump, the render restores this window's existing row.
    (dsh-emacs-ui-navigate (point-marker) #'pop-to-buffer buf)
    (with-current-buffer buf
      ;; Arm the target after the mode/connect step: entering a major mode
      ;; would erase a buffer-local target armed earlier.
      (setq dsh-emacs-session--auto-jump-session session-id
            dsh-emacs-session--auto-jump-project project-root)
      ;; Repaint now: a warm cache already holds the target row and the list
      ;; may be on screen, so the jump must not wait for the snapshot's own
      ;; repaint (which is a round-trip away).  A cold cache finds no row and
      ;; keeps the target armed for that repaint.
      (dsh-emacs-session--render)
      ;; A child opened elsewhere may have only summary lineage cached.
      ;; Fetch its ancestors' catalogs here; rendering itself stays read-only.
      (dolist (parent (dsh-emacs-session--ancestors session-id))
        (let ((cell (dsh-emacs-subagent--cell parent 'subagentCatalog)))
          (unless (and cell (dsh-protocol-subagent-cell-present cell))
            (dsh-emacs-subagent-refresh parent)))))
    buf))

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

(defun dsh-emacs--assistant-message-bodies ()
  "Return the chat transcript's assistant message bodies, in order.
Bodies are located by the `dsh-emacs-assistant-message' text property, so
user prompts, tool cards, thinking blocks and the rest of the transcript
chrome stay out.  Each body is trimmed; empty ones are dropped."
  (let ((prop 'dsh-emacs-assistant-message)
        (pos (point-min))
        bodies)
    (while (< pos (point-max))
      (let ((start (if (get-text-property pos prop)
                       pos
                     (next-single-property-change pos prop nil (point-max)))))
        (if (or (null start) (>= start (point-max)))
            (setq pos (point-max))
          (let* ((end (or (next-single-property-change start prop nil (point-max))
                          (point-max)))
                 (body (string-trim (buffer-substring-no-properties start end))))
            (unless (string-empty-p body)
              (push body bodies))
            (setq pos end)))))
    (nreverse bodies)))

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
  (let ((bodies (dsh-emacs--assistant-message-bodies)))
    (if bodies
        (progn (kill-new (car (last bodies)))
               (message "Copied last assistant message"))
      (user-error "No assistant messages in this transcript"))))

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
  (let ((chat (current-buffer)))
    (when (buffer-live-p chat)
      (with-current-buffer chat
        (let ((transcript (buffer-substring-no-properties
                           (point-min) (point-max))))
          (kill-new transcript)
          (message "Transcript copied to clipboard"))))))

(defun dsh-emacs-copy-session-id ()
  "Copy the current session id to the kill ring.
In a chat buffer this is the chat's session id.  In the session list it is
the session on the current row; a subagent row copies the child's own id."
  (interactive)
  (let ((session-id
         (cond
          ((derived-mode-p 'dsh-emacs-session-mode)
           (or (dsh-emacs-session-id-at-point)
               (user-error "No session at point")))
          ((derived-mode-p 'dsh-emacs-mode)
           (or dsh-emacs--buffer-session
               (user-error "No session is open")))
          (t (user-error "Not in a dsh chat or session list")))))
    (kill-new session-id)
    (message "Copied session id: %s" session-id)))

(defun dsh-emacs-modeline-toggle ()
  "Toggle the mode-line stats display."
  (interactive)
  (let ((chat (current-buffer)))
    (when (buffer-live-p chat)
      (with-current-buffer chat
        (setq dsh-emacs-modeline-enabled (not dsh-emacs-modeline-enabled))
        (dsh-emacs-modeline-update)))))

;;; ---------------------------------------------------------------------------
;;;  Main entry point
;;; ---------------------------------------------------------------------------

;;;###autoload
(defun dsh-emacs (&optional reconnect)
  "Open the dsh session list.
From a local project buffer, locate and expand its existing workspace.
Chat and session-list buffers retain active-session navigation.  Project
matching runs only for a local server and a non-remote directory.
With RECONNECT non-nil, reconnect to the configured service after disconnect
or a failed connection, then display the list once initialization succeeds.
Interactive calls set RECONNECT.  The service must already be running."
  (interactive (list t))
  (let ((project-root
         (and (not (derived-mode-p 'dsh-emacs-mode 'dsh-emacs-session-mode))
              (not (file-remote-p default-directory))
              (dsh-emacs--server-local-host-p)
              (dsh-emacs--project-root default-directory))))
    (cond
     ((and reconnect (eq dsh-emacs--connection-status 'connecting))
      (user-error "A dsh connection is already in progress"))
     ((and reconnect
           (memq dsh-emacs--connection-status '(disconnected failed)))
      ;; Interactive dispatch must not revive an expired callback or buffer.
      (when (or dsh-emacs--server-work-owner dsh-emacs--server-buffer-owner)
        (dsh-emacs--server-capture-owner))
      (dsh-emacs-connect
       dsh-emacs-base-url
       :callback (lambda (ok result)
                   (if ok
                       (dsh-emacs-list-sessions-display project-root)
                     (message "dsh connection failed: %s"
                              (plist-get result :message))))))
     (t (dsh-emacs-list-sessions-display project-root)))))

;;;###autoload
(defun dsh-emacs-health ()
  "Check the dsh web service status."
  (interactive)
  (dsh-emacs--rpc-async "session/list" (dsh-protocol-session-list-request)
                        (lambda (ok value)
                          (if ok
                              (message "dsh service is running")
                            (message "dsh service unreachable: %s"
                                     (dsh-emacs-rpc-error-text value))))))

(defun dsh-emacs--connection-buffers ()
  "Return the service buffers that disconnect must retire."
  (cl-remove-if-not
   (lambda (buffer)
     (with-current-buffer buffer
       (or dsh-emacs--server-buffer-owner
           (derived-mode-p 'dsh-emacs-mode 'dsh-emacs-draft-mode
                           'dsh-emacs-session-mode 'dsh-emacs-plan-mode
                           'dsh-emacs-jobs-output-mode)
           (member (buffer-name) '(" *dsh-session-cache*" " *dsh-subagent-state*"
                                   " *dsh-host*" " *dsh-connection*")))))
   (buffer-list)))

(defun dsh-emacs--connection-preflight (buffers)
  "Reject disconnect without changes when BUFFERS or active work need input."
  (let (problems)
    (when (or (active-minibuffer-window) dsh-emacs--interaction-active)
      (push "active minibuffer or question" problems))
    (when (or dsh-emacs--server-callback-active dsh-emacs--server-sync-active
              dsh-emacs-events--dispatching)
      (push "a response is currently being processed" problems))
    (dolist (request dsh-emacs--server-requests)
      (when (plist-get request :write)
        (push (format "pending server write in %s"
                      (or (buffer-name (plist-get request :origin)) "closed buffer"))
              problems)))
    (dolist (buffer buffers)
      (with-current-buffer buffer
        (let (reasons)
          (when (if (derived-mode-p 'dsh-emacs-draft-mode)
                    (> (buffer-size) 0)
                  (not (string-empty-p (or (dsh-emacs--get-input) ""))))
            (push "unsent input" reasons))
          (when (and dsh-emacs--input-history-pending
                     (not (string-empty-p dsh-emacs--input-history-pending)))
            (push "recalled draft" reasons))
          (when dsh-emacs--pending-attachments (push "staged attachments" reasons))
          (when dsh-emacs--creation-pending (push "session creation" reasons))
          (when dsh-emacs--pending-submissions (push "submission or upload" reasons))
          (when (cl-some (lambda (entry) (process-live-p (cdr entry)))
                         dsh-emacs--shell-procs)
            (push "running local shell command" reasons))
          (when reasons
            (push (format "%s: %s" (buffer-name) (string-join (nreverse reasons) ", "))
                  problems)))))
    (when problems
      (user-error "Cannot disconnect: %s" (string-join (nreverse problems) "; ")))))

(defun dsh-emacs--connection-cleanup ()
  "Retire recorded buffers and clear state owned by each service module."
  ;; Stop transport before feature hooks can deliver more events or hand off work.
  (dsh-emacs-events--disconnect-state)
  (while dsh-emacs--connection-retiring
    (let ((buffer (car dsh-emacs--connection-retiring)))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (dsh-emacs-session--auto-refresh-stop)
          (dsh-emacs-reference--reset-fetch)
          (dsh-emacs-queue--disconnect)
          (dsh-emacs-events-disconnect)
          (dsh-emacs-subagent--stop-animation)
          (dsh-emacs-render--cancel-markdown)
          (unless (kill-buffer buffer)
            (error "Buffer refused connection cleanup: %s" (buffer-name buffer)))))
      ;; Remove only completed work, so errors and quits can retry the rest.
      (pop dsh-emacs--connection-retiring)))
  (dsh-emacs-events--disconnect-state)
  (dsh-emacs-command--disconnect)
  (dsh-emacs-skill--disconnect)
  (dsh-emacs-subagent--disconnect)
  (dsh-emacs-input--disconnect)
  (when dsh-emacs--reading-timer
    (cancel-timer dsh-emacs--reading-timer)
    (setq dsh-emacs--reading-timer nil))
  (cl-incf dsh-emacs--session-list-fetch-generation)
  (dsh-emacs--sessions-install nil)
  (setq dsh-emacs--workspaces nil
        dsh-emacs--agent-presets nil dsh-emacs--archived-sessions nil
        dsh-emacs--pinned-sessions nil
        dsh-emacs--current-session nil dsh-emacs--current-buffer nil)
  (clrhash dsh-emacs--chat-buffers))

(defun dsh-emacs--connection-initialize (callback)
  "Install a cold session snapshot and core baselines, then call CALLBACK."
  (let ((owner (dsh-emacs--server-capture-owner)))
    (with-current-buffer (get-buffer-create " *dsh-connection*")
      (setq-local dsh-emacs--server-buffer-owner owner)
      (dsh-emacs-events--host-refresh-begin)
      (dsh-emacs-events-host-connect)
      (dsh-emacs--rpc-async
       "session/list" (dsh-protocol-session-list-request)
       (lambda (ok value)
         (if (not ok)
             (progn (dsh-emacs-events--host-refresh-drain) (funcall callback nil))
           (dsh-emacs--apply-session-list value)
           (dsh-emacs-events--host-refresh-drain)
           (let ((record (list :origin (current-buffer) :write nil)) timer)
             (cl-labels
                 ((cancel ()
                    (when timer (cancel-timer timer))
                    (setq dsh-emacs--server-requests
                          (delq record dsh-emacs--server-requests)))
                  (ready ()
                    (if (not (dsh-emacs--server-current-p (car owner) (cdr owner)))
                        (cancel)
                      (when (dsh-emacs-events--host-baselines-ready-p)
                        (cancel)
                        (funcall callback t)))))
               (setf (plist-get record :cancel) #'cancel)
               (push record dsh-emacs--server-requests)
               (setq timer (run-at-time 0 0.05 #'ready))))))))))

(provide 'dsh-emacs)

;;; dsh-emacs.el ends here
