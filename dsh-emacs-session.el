;;; dsh-emacs-session.el --- Session list view -*- lexical-binding: t; -*-

;; Copyright (C) 2025 vritser

;; Author: vritser
;; Version: 0.9.1
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:

;; Session list view, modeled after the dsh web design:
;;   Sessions
;;   ──────────────────────────────────────────────────
;;   my-workspace  (3)
;;     ● session-title                              5m
;;     ● another-session                           2h
;;
;;   Ungrouped  (1)
;;     ● stray-session                             1d
;;
;; Each row shows a status dot, a title and a relative time; sessions are
;; grouped by workspace, with Pinned and Recents shortcuts above the groups.
;; The title is the session's auto summary
;; (`projections.values.title', same as dsh web: condensed from the first
;; user message); a blank session shows "New Session".  Details appear in
;; the minibuffer via the `i' key.
;;
;; Opening the list (`dsh-emacs-list-sessions-display') places point on the
;; current session's row, unfolding the group that holds it when needed (see
;; `dsh-emacs-session--auto-jump-session'); plain refreshes keep the row the
;; user is on.
;;
;; Keys:
;;   RET     open session
;;   TAB     collapse/expand group or subagents
;;   c       new session
;;   r       rename session
;;   D       delete session (if the API supports it)
;;   /       search session history (C-u / chooses archive scope)
;;   i       show session details
;;   m       toggle the session's unread reminder
;;   p       pin or unpin a session
;;   W       create workspace (from a directory)
;;   R       rename current workspace
;;   u       unregister current workspace
;;   g       refresh list
;;   q       quit

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'hl-line)
(require 'dsh-emacs-faces)
(require 'dsh-emacs-protocol)
(require 'dsh-emacs-directory)
(require 'dsh-emacs-server)
(require 'dsh-emacs-ui)

(defvar dsh-emacs-events--readings)
(defvar dsh-emacs-events--host-process)
(defvar dsh-emacs-events--host-ready)
(defvar dsh-emacs-events--host-repaint-pending-buffer)
(defvar dsh-emacs--approval-queue)

;; These commands are defined in dsh-emacs.el, which loads this module to
;; install the session-list keymap.  Declare the cross-file API so native
;; compilation does not mistake the intentional load order for missing
;; functions.
(declare-function dsh-emacs-list-sessions "dsh-emacs" (&optional retry-auth))
(declare-function dsh-emacs-new-session "dsh-emacs" (&optional cwd workspace-id preset))
(declare-function dsh-emacs-new-session-choose-preset "dsh-emacs" ())
(declare-function dsh-emacs-open-session "dsh-emacs"
                  (session-id &optional address other-window))
(declare-function dsh-emacs-open-subagent "dsh-emacs"
                  (parent entry &optional other-window))
(declare-function dsh-emacs-subagent--cell "dsh-emacs-subagent" (id key))
(declare-function dsh-emacs-subagent--catalog-owner "dsh-emacs-subagent" (id))
(declare-function dsh-emacs-subagent--value "dsh-emacs-subagent" (id key))
(declare-function dsh-emacs-subagent--label "dsh-emacs-subagent" (entry))
(declare-function dsh-emacs-subagent--activity "dsh-emacs-subagent" (id))
(declare-function dsh-emacs-subagent--running-count "dsh-emacs-subagent" (catalog))
(declare-function dsh-emacs-subagent--activity-face "dsh-emacs-subagent" (activity))
(declare-function dsh-emacs-subagent--display-mode "dsh-emacs-subagent" (mode))
(declare-function dsh-emacs-subagent--annotation "dsh-emacs-subagent" (parent entry))
(declare-function dsh-emacs-subagent-address "dsh-emacs-subagent" (parent entry))
(defvar dsh-emacs--subagent-catalogs)
(defvar dsh-emacs--subagent-host-live)
(declare-function dsh-emacs-subagent-require "dsh-emacs-subagent"
                  (action &optional session-id))
(declare-function dsh-emacs-events--core-workspace-rebaseline "dsh-emacs-events" ())
(declare-function dsh-emacs-events-host-connect "dsh-emacs-events" ())
(declare-function dsh-emacs-events-host-connected-p "dsh-emacs-events" ())
(declare-function dsh-emacs-events-open-stream "dsh-emacs-events"
                  (process endpoint args name handler))
(declare-function dsh-emacs-events-close-stream "dsh-emacs-events"
                  (process stream-id))
(declare-function dsh-emacs-events--host-baselines-ready-p "dsh-emacs-events" ())
(declare-function dsh-emacs-events--host-maybe-disconnect "dsh-emacs-events" ())
(declare-function dsh-emacs-events--host-repaint-cancel "dsh-emacs-events" ())
(declare-function dsh-emacs-events--host-repaint "dsh-emacs-events" (&optional coalesce ids))

;; Declare-only forward forms for buffer-local filter state defined further
;; down (the header/render uses near the top precede their `defvar-local').
(defvar dsh-emacs-session--filter-ws-id)
(defvar dsh-emacs-session--filter-ws-title)
;; Same reason: `dsh-emacs-session--render' unfolds a folded group by writing
;; this state, whose `defvar-local' sits with the other fold state below.
(defvar dsh-emacs-session--workspace-fold-overrides)

;;; ---------------------------------------------------------------------------
;;; Buffer and mode
;;; ---------------------------------------------------------------------------

(defvar dsh-emacs--sessions-buffer "*dsh-sessions*"
  "Buffer name for the session list.")

(defvar-local dsh-emacs-session--auto-jump-session nil
  "Session id the next session-list render should move point to.
Set when the list is *opened* for the last active session
(`dsh-emacs-list-sessions-display'), not on plain refreshes: a refresh
keeps the row the user is on (see the focus restore in
`dsh-emacs-session--render').  While set, every render tries to land on
that row — the session list is populated asynchronously, so the target
may only exist a few repaints later — and the render clears it once the
row is reached.  `dsh-emacs-session--render' expands the target's
collapsed group so the row exists at all.")

(defvar-local dsh-emacs-session--auto-jump-project nil
  "Project root to locate when its workspace arrives in the list cache.
Consumed after moving point to the expanded workspace header; an absent
workspace leaves normal session navigation available.  The next user
command in the list cancels pending project and session targets.")

(defvar-local dsh-emacs-session--expanded-subagents nil
  "Session ids whose direct children are expanded in this list buffer.")

(defvar-local dsh-emacs-session--row-cache nil
  "Visual rows emitted by the last successful render of this list buffer.
Each row id maps to (DISPLAY-INPUTS . ROW); shortcuts use scoped ids.
No session or command metadata is retained.  Full renders replace the
table, dropping rows no longer visible.")

(defvar-local dsh-emacs-session--row-positions nil
  "Row id to start marker, shared by window restoration and live updates.")

(defvar-local dsh-emacs-session--row-state nil
  "List-wide inputs and buffer tick at the last successful publication.")

(defvar dsh-emacs-session--previous-row-cache nil
  "Previous visual rows, dynamically bound while building a list source.")

(defun dsh-emacs-session--cancel-pending-repaint ()
  "Cancel a coalesced list repaint only when this dying buffer owns it."
  (when (eq (current-buffer) dsh-emacs-events--host-repaint-pending-buffer)
    (dsh-emacs-events--host-repaint-cancel)))

(defvar dsh-emacs-session-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'dsh-emacs-open-session-at-point)
    (define-key map (kbd "TAB") #'dsh-emacs-session-toggle)
    (define-key map [tab] #'dsh-emacs-session-toggle)
    (define-key map "c" #'dsh-emacs-new-session)
    (define-key map "C" #'dsh-emacs-new-session-choose-preset)
    (define-key map "r" #'dsh-emacs-rename-session-at-point)
    (define-key map "d" #'dsh-emacs-archive-session-at-point)
    (define-key map "u" #'dsh-emacs-unarchive-session)
    (define-key map "f" #'dsh-emacs-fork-session-at-point)
    (define-key map "w" #'dsh-emacs-session-filter-workspace)
    (define-key map "/" #'dsh-emacs-search-sessions)
    (define-key map "i" #'dsh-emacs-session-show-info)
    (define-key map "m" #'dsh-emacs-session-toggle-unread)
    (define-key map "W" #'dsh-emacs-create-workspace)
    (define-key map "R" #'dsh-emacs-rename-workspace-at-point)
    (define-key map "D" #'dsh-emacs-delete-workspace-at-point)
    (define-key map "M" #'dsh-emacs-move-workspace-at-point)
    (define-key map "I" #'dsh-emacs-describe-workspace)
    (define-key map "E" #'dsh-emacs-edit-workspace-folders)
    (define-key map "g" #'dsh-emacs-list-sessions)
    (define-key map "q" #'quit-window)
    (define-key map "j" #'next-line)
    (define-key map "k" #'previous-line)
    (define-key map "n" #'next-line)
    (define-key map "p" #'dsh-emacs-session-toggle-pin)
    map)
  "Keymap for session list mode.")

(defcustom dsh-emacs-session-auto-refresh-interval nil
  "Seconds between automatic session-list refreshes, or nil to disable.
When set, the `*dsh-sessions*' buffer re-fetches the list on this cadence
while it is alive (the fetch already re-renders in place, keeping any
active workspace filter)."
  :type '(choice (const :tag "Off" nil)
                 (number :tag "Seconds"))
  :group 'dsh-emacs)

(defcustom dsh-emacs-session-pin-display 'both
  "Where to show pinned sessions, most recently pinned first.
`group' adds a Pinned group before Recents and excludes pins from Recents.
`workspace' marks pins and sorts them first within their own groups.
`both' enables both views.  Nil hides pins without changing server state.
A workspace filter hides both shortcut groups."
  :type '(choice (const :tag "Pinned group and workspace" both)
                 (const :tag "Pinned group only" group)
                 (const :tag "Workspace only" workspace)
                 (const :tag "Hide pins" nil))
  :group 'dsh-emacs)

(defcustom dsh-emacs-session-recents-limit 15
  "Maximum sessions in Recents; zero hides the group.
Sessions are ordered by their latest update, newest first, and remain
listed in their workspace as well.  Recents is hidden while a workspace
filter is active and otherwise follows the list's usual visibility rules."
  :type 'natnum
  :group 'dsh-emacs)

(defcustom dsh-emacs-session-recents-show-workspace t
  "Whether Pinned and Recents rows prefix titles with the workspace name.
Untitled workspaces use their directory basename; unassigned sessions
show Ungrouped.  Takes effect on the next session-list redraw."
  :type 'boolean
  :group 'dsh-emacs)

(defcustom dsh-emacs-session-jump-target 'recents
  "Preferred occurrence of the active session when opening the list.
With `recents', prefer Pinned or Recents, then the workspace row.
With `workspace', always jump to its workspace (or Ungrouped) row.
Explicit project navigation and plain refreshes are unaffected."
  :type '(choice (const :tag "Pinned or Recents, then workspace" recents)
                 (const :tag "Workspace" workspace))
  :group 'dsh-emacs)

(defcustom dsh-emacs-workspaces-collapsed-by-default nil
  "Whether workspace groups start collapsed in the session list.
This applies to real workspaces and Ungrouped.  Pinned and Recents start
expanded.  `TAB' or `RET' on a group header overrides the default for the
current session-list buffer; `dsh-emacs-collapse-workspaces' and
`dsh-emacs-expand-workspaces' change all groups in that buffer."
  :type 'boolean
  :group 'dsh-emacs)

(defun dsh-emacs-session--cancel-auto-jump ()
  "Let an explicit list command supersede pending automatic navigation."
  (setq dsh-emacs-session--auto-jump-session nil
        dsh-emacs-session--auto-jump-project nil))

(define-derived-mode dsh-emacs-session-mode special-mode "DSH Sessions"
  "Major mode for browsing dsh sessions."
  (setq-local dsh-emacs--server-buffer-owner (dsh-emacs--server-capture-owner))
  (setq buffer-read-only t)
  (buffer-disable-undo)
  (setq truncate-lines t)
  (setq cursor-type nil)
  (setq-local line-spacing 0.2)
  ;; Use the user's theme highlight for the focused row (default `hl-line'
  ;; face); do not impose a custom background.
  (hl-line-mode 1)
  (add-hook 'pre-command-hook #'dsh-emacs-session--cancel-auto-jump nil t)
  (dolist (hook '(kill-buffer-hook change-major-mode-hook))
    (add-hook hook #'dsh-emacs-session--auto-refresh-stop nil t)
    (add-hook hook #'dsh-emacs-session--cancel-pending-repaint nil t)
    ;; Release the core stream only when the list was its last owner.
    (add-hook hook #'dsh-emacs-events--host-maybe-disconnect t t))
  (dsh-emacs-session--auto-refresh-start)
  (dsh-emacs-events-host-connect)
  (dsh-emacs-session--render))

;;; ---------------------------------------------------------------------------
;;; Session list rendering
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-session--row-pos (prop value)
  "Return the position of the list row whose PROP text property is VALUE.
Scans from `point-min'; nil when the buffer has no such row (a row inside a
collapsed group is not rendered, so it is not found)."
  (let ((pos (point-min))
        found)
    (while (and (not found) (< pos (point-max)))
      (let ((at (if (get-text-property pos prop)
                    pos
                  (next-single-property-change pos prop nil (point-max)))))
        (if (or (null at) (>= at (point-max)))
            (setq pos (point-max))
          (if (equal value (get-text-property at prop))
              (setq found at)
            (setq pos (next-single-property-change at prop nil (point-max)))))))
    found))

(defun dsh-emacs-session--first-row-pos (&optional sessions-only)
  "Return the position of the first focusable list row, or nil when none.
A group header is a row too; SESSIONS-ONLY skips headers so a fresh list
parks on the first session row rather than on the first header."
  (save-excursion
    (goto-char (point-min))
    (catch 'dsh-first-row
      (while (not (eobp))
        (when (if sessions-only
                  (get-text-property (point) 'dsh-emacs-session-id)
                (or (get-text-property (point) 'dsh-emacs-session-id)
                    (get-text-property (point)
                                       'dsh-emacs-workspace-group-id)))
          (throw 'dsh-first-row (point)))
        (forward-line 1)))))

(defun dsh-emacs-session--row-index ()
  "Return a hash table mapping rendered row ids to their first marker.
Scans `dsh-emacs-row-id' property runs once from `point-min'; the first
occurrence of an id wins, matching `dsh-emacs-session--row-pos'.  Focus
fallback then resolves each candidate in O(1) instead of rescanning the
whole buffer per candidate."
  (let ((index (make-hash-table :test 'equal))
        (pos (point-min)))
    (while (< pos (point-max))
      (let ((id (get-text-property pos 'dsh-emacs-row-id)))
        (when (and id (not (gethash id index)))
          ;; A title or child status may change length before the next
          ;; full render.  Markers let subsequent updates find later rows.
          (puthash id (copy-marker pos) index)))
      (setq pos (or (next-single-property-change
                     pos 'dsh-emacs-row-id nil (point-max))
                    (point-max))))
    index))

(defun dsh-emacs-session--focus-position (id row-order &optional row-index)
  "Restore ID, or a surviving neighbor from the previous ROW-ORDER.
Prefer following rows, then preceding rows from nearest to farthest.
Only use the first new row when none of the old candidates survive.
ROW-INDEX, when given, maps row ids to positions in the new buffer so each
candidate lookup is O(1); otherwise it is built once from the buffer."
  (let ((index (or row-index (dsh-emacs-session--row-index))))
    (or (gethash id index)
        ;; Pinning moves the shortcut while its workspace row stays put.
        (when (and (consp id) (memq (car id) '(:recents :pinned)))
          (gethash (cons (if (eq (car id) :pinned) :recents :pinned) (cdr id))
                   index))
        (let* ((tail (member id row-order))
               (before (cl-subseq row-order 0 (- (length row-order)
                                                (length tail)))))
          (cl-loop for candidate in (append (cdr tail) (reverse before))
                   thereis (gethash candidate index)))
        (dsh-emacs-session--first-row-pos))))

(defun dsh-emacs-session--window-points ()
  "Capture the view of every window displaying the current buffer.
Returns a list of (WINDOW ID START-ID . START-OFFSET), where ID is the id of
the row under that window's point (`dsh-emacs-row-id': a session id, a
shortcut-scoped id, or a group id for a header or empty New Session row).
START-ID is the id of the row at the top of the window and START-OFFSET
how far into that row the window starts.

A render can reorder or remove rows.  Remember each window by content rather
than absolute position, even though the text diff preserves markers in rows
that survive unchanged."
  (let (points)
    (dolist (win (get-buffer-window-list (current-buffer) nil t))
      (with-current-buffer (window-buffer win)
        (let* ((pos (if (eq win (selected-window))
                        ;; The buffer's point is the list's focus (the same
                        ;; value commands and `dsh-emacs-session-id-at-point'
                        ;; read); the selected window's own point can still
                        ;; trail it right after a `goto-char'.
                        (point)
                      (window-point win)))
               (id (get-text-property pos 'dsh-emacs-row-id)))
          ;; nil while the target is still pending: the jump decides that
          ;; window's row, so it must not be treated as "park on row one".
          (when id
            (let* ((start (window-start win))
                   (at (if (get-text-property start 'dsh-emacs-row-id)
                           start
                         (or (previous-single-property-change
                              start 'dsh-emacs-row-id nil (point-min))
                             (point-min))))
                   (start-id (get-text-property at 'dsh-emacs-row-id)))
              (push (list win id start-id
                          (if start-id (max 0 (- start at)) 0))
                    points))))))
    points))

(defun dsh-emacs-session--restore-window-points (points row-order &optional row-index)
  "Put each window in POINTS back on its captured row and scroll position.
POINTS comes from `dsh-emacs-session--window-points'; a row that is gone
(collapsed, archived, no longer listed) uses a surviving neighbor from
the previous ROW-ORDER.
The selected window's row is written with `goto-char', because the buffer's
point (what commands read, and what the list uses as its focus) does not
follow `set-window-point'.
ROW-INDEX, when given, maps row ids to positions in the new buffer.

Every window also gets its viewport back — the row that was at its top, at
the same offset — so a refresh leaves the scroll position exactly where it
was: the user picked that part of the list, and a background repaint must
not move it under them.  Set NOFORCE so redisplay can adjust the viewport
when its restored row no longer contains point; forcing that start would
instead move point to the middle of the window."
  (let ((index (or row-index (dsh-emacs-session--row-index))))
    (dolist (entry points)
      (let ((win (nth 0 entry))
            (id (nth 1 entry))
            (start-id (nth 2 entry))
            (offset (nth 3 entry)))
        (when (window-live-p win)
          (let ((pos (dsh-emacs-session--focus-position id row-order index))
                (start (and start-id (gethash start-id index))))
            (cond
             ((null pos))
             ((eq win (selected-window)) (goto-char pos))
             (t (set-window-point win pos)))
            (when start
              (set-window-start win (min (point-max) (+ start offset)) t))))))))

(defun dsh-emacs-session--ancestors (id)
  "Return ID's direct parent through root, using cached lineage only."
  (let ((seen (list id)) parents parent)
    (while
        (and (setq parent
                   (let ((session (dsh-emacs--chat-session-item id)))
                     (or (and session
                              (member (dsh-protocol-session-origin session)
                                      '("subagent" "side"))
                              (dsh-protocol-session-parent-session-id session))
                         (car (dsh-emacs-subagent--catalog-owner id)))))
             (not (member parent seen)))
      (push parent parents)
      (push parent seen)
      (setq id parent))
    (nreverse parents)))

(defun dsh-emacs-session--update-rows (source &optional partial)
  "Install SOURCE's rows in the current buffer, preserving surviving markers.
Move existing rows by identity before updating their text, then publish
SOURCE's row properties and visual cache.  Text diffs are limited to one line.
A whole-buffer diff is prohibitively slow when workspace baselines regroup
hundreds of multibyte rows.  For a PARTIAL update the caller narrows
to the affected row and publishes the cache after all rows succeed."
  (let ((target (current-buffer))
        (rows (make-hash-table :test #'equal))
        (case-fold-search nil)
        (dest (point-min)))
    (unwind-protect
        (progn
          ;; Identify survivors first.  Collapsing a group deletes its rows;
          ;; moving every later row across that discarded block is quadratic.
          (with-current-buffer source
            (save-excursion
              (goto-char (point-min))
              (while (not (eobp))
                (when-let* ((id (get-text-property (point) 'dsh-emacs-row-id)))
                  (puthash (cons id (get-text-property
                                     (point) 'dsh-emacs-workspace-group-id))
                           nil rows))
                (forward-line 1))))
          (save-excursion
            (goto-char (point-min))
            (while (not (eobp))
              (let* ((start (point))
                     (end (save-excursion (forward-line 1) (point)))
                     (id (get-text-property start 'dsh-emacs-row-id))
                     ;; Empty workspace headers and New Session rows share
                     ;; an id; distinguish the header in the row index.
                     (key (cons id (get-text-property
                                    start 'dsh-emacs-workspace-group-id))))
                (if (and id (eq (gethash key rows :removed) :removed))
                    (delete-region start end)
                  (when id (puthash key (copy-marker start t) rows))
                  (goto-char end)))))
          (with-current-buffer source
            (save-excursion
              (goto-char (point-min))
              (while (not (eobp))
                (let* ((start (point))
                       (end (progn (forward-line 1) (point)))
                       (id (get-text-property start 'dsh-emacs-row-id))
                       (marker (and id (gethash
                                        (cons id (get-text-property
                                                  start 'dsh-emacs-workspace-group-id))
                                        rows)))
                       (existing (and marker (>= marker dest))))
                  (with-current-buffer target
                    (goto-char dest)
                    (when (and existing (> marker dest))
                      ;; Transposing, rather than deleting/reinserting, moves
                      ;; xref markers with their rows even across workspaces.
                      ;; Swap adjacent blocks: a non-adjacent empty region
                      ;; corrupts multibyte text/properties on affected Emacs
                      ;; builds (bug#70122), including our 28.1 baseline.
                      (transpose-regions
                       dest marker marker
                       (save-excursion (goto-char marker) (forward-line 1) (point)))
                      ;; Emacs 31 builds can retain stale byte-position caches
                      ;; after transposition.  Republishing the first character's
                      ;; existing properties invalidates them without moving text
                      ;; or markers (postmortem/137).
                      (set-text-properties dest (1+ dest)
                                           (text-properties-at dest))
                      (goto-char dest))
                    (if (or existing
                            (and (null id) (not (eobp))
                                 (null (get-text-property dest 'dsh-emacs-row-id))))
                        (let ((old-end (save-excursion (forward-line 1) (point))))
                          (unless (= 0 (compare-buffer-substrings
                                        source start end target dest old-end))
                            (save-restriction
                              (narrow-to-region dest old-end)
                              (with-current-buffer source
                                (save-restriction
                                  (narrow-to-region start end)
                                  (with-current-buffer target
                                    (replace-buffer-contents source)))))))
                      (insert-before-markers
                       (with-current-buffer source (buffer-substring start end))))
                    (setq dest (+ dest (- end start))))))))
          (delete-region dest (point-max)))
      (maphash (lambda (_key marker)
                 (when marker (set-marker marker nil)))
               rows))
    (let ((end (with-current-buffer source (point-max))))
      ;; The text diff retains old properties on matching characters.
      ;; Reapply row metadata, especially in reused padding, so a
      ;; collapsed child's address cannot survive on its parent row.
      (let ((pos 1)
            (offset (1- (point-min))))
        (while (< pos end)
          (let ((next (next-property-change pos source end)))
            (set-text-properties (+ offset pos) (+ offset next)
                                 (text-properties-at pos source))
            (setq pos next))))
      (unless partial
        (setq dsh-emacs-session--row-cache
              (buffer-local-value 'dsh-emacs-session--row-cache source))))))

(defun dsh-emacs-session--build-rows (target groups empty)
  "Build list rows in the current temporary buffer using TARGET's UI state.
GROUPS already reflects jump preparation.  EMPTY requests the no-sessions
hint.  Reuse TARGET's visual rows while building a fresh local row cache."
  (let ((dsh-emacs-session--previous-row-cache
         (buffer-local-value 'dsh-emacs-session--row-cache target)))
    (setq dsh-emacs-session--row-cache (make-hash-table :test #'equal))
    (dolist (variable '(dsh-emacs-session--workspace-fold-default
                        dsh-emacs-session--workspace-fold-overrides
                        dsh-emacs-session--expanded-subagents
                        dsh-emacs-session--auto-jump-session
                        dsh-emacs-session--filter-ws-title))
      (set (make-local-variable variable)
           (buffer-local-value variable target)))
    (insert (propertize "Sessions" 'face 'dsh-emacs-header-face))
    (when dsh-emacs-session--filter-ws-title
      (insert (propertize
               (format " | Filter: %s" dsh-emacs-session--filter-ws-title)
               'face 'dsh-emacs-session-model-face)))
    (insert (propertize "   / Search history" 'face 'dsh-emacs-hint-face) "\n")
    (insert (propertize (make-string 50 ?─) 'face 'dsh-emacs-separator-face))
    (insert "\n\n")
    (if empty
        (progn
          (insert (propertize "No sessions. " 'face 'dsh-emacs-muted-face))
          (insert (propertize "Press 'c' to create one."
                              'face 'dsh-emacs-hint-face)))
      (dolist (group groups)
        (dsh-emacs-session--render-group group)))))

(defun dsh-emacs-session--render (&optional _window)
  "Render shortcuts followed by the session list's workspace groups.
Accept the window argument supplied by `pre-redisplay-functions'."
  ;; An explicit render also consumes any pending update from a hidden list.
  (remove-hook 'pre-redisplay-functions #'dsh-emacs-session--render t)
  (remove-hook 'pre-command-hook #'dsh-emacs-session--render t)
  (let* ((sessions dsh-emacs--sessions)
         (workspaces dsh-emacs--workspaces)
         (jump-workspace
          (when-let* ((root dsh-emacs-session--auto-jump-project)
                      (matches (dsh-emacs--workspaces-by-path root workspaces))
                      ((null (cdr matches))))
            (dsh-protocol-workspace-workspace-id (car matches))))
         (inhibit-read-only t)
         ;; Stay on the same session row after a redraw: while the list is
         ;; rebuilt by events/refreshes/auto-refresh the cursor does not jump
         ;; back to the top and hl-line keeps its highlight (otherwise the list
         ;; "jumps away" under navigation, which feels like a stall).  Every
         ;; window showing the list keeps its own row, not just this buffer's
         ;; point (see `dsh-emacs-session--window-points').
         (window-points (dsh-emacs-session--window-points))
         ;; The buffer's own point is the list focus; capture its row here,
         ;; before updating the text.  The per-window
         ;; capture above only sees displayed windows, so a list that is not on
         ;; screen (batch render, daemon, background repaint) would otherwise
         ;; lose the focus entirely.
         (buffer-id (get-text-property (point) 'dsh-emacs-row-id))
         ;; Preserve neighbors before deletion or regrouping changes their
         ;; order.  Buffer focus and every displayed window share this view.
         (row-order (save-excursion
                      (goto-char (point-min))
                      (cl-loop until (eobp)
                               for id = (get-text-property (point) 'dsh-emacs-row-id)
                               when id collect id
                               do (forward-line 1))))
         ;; An auto-jump target (opening the list) outranks that row restore;
         ;; the row restore is dropped while the jump is pending so the two
         ;; cannot fight over point (see below).
         (jump-id (unless jump-workspace
                    dsh-emacs-session--auto-jump-session))
         (jump-p (or jump-workspace jump-id))
         (jump-row-id nil)
         (ancestors (and jump-id
                         (dsh-emacs-session--ancestors jump-id))))
    (dolist (parent ancestors)
      (cl-pushnew parent dsh-emacs-session--expanded-subagents :test #'equal))
    (when (and jump-p dsh-emacs-session--filter-ws-id)
      ;; An active `w' filter hides the target's row when it lives in another
      ;; workspace; a pending jump wins over it.
      (setq dsh-emacs-session--filter-ws-id nil
            dsh-emacs-session--filter-ws-title nil))
    ;; Groups are decided up front: the jump needs to know which group owns
    ;; its target before rendering, so a folded one can be unfolded below.
    (let ((groups (dsh-emacs-session--group-sessions sessions workspaces)))
      (when jump-workspace
        (setf (alist-get jump-workspace
                         dsh-emacs-session--workspace-fold-overrides
                         nil nil #'equal)
              nil))
      (when jump-id
        ;; A folded group does not render its rows, so the target would not
        ;; exist for the jump: unfold just the group that owns it (an
        ;; override, so only this group is affected — the buffer-wide
        ;; default and every other group keep their fold).  A target that is
        ;; not listed at all (not fetched yet) resolves no group: the jump
        ;; stays pending for the repaint that brings the session in.
        (let ((owner (cl-find-if
                      (lambda (group)
                        (and (or (eq dsh-emacs-session-jump-target 'recents)
                                 (not (plist-get group :group-id)))
                             (cl-find-if
                              (lambda (session)
                                (equal (or (car (last ancestors)) jump-id)
                                       (dsh-protocol-session-session-id session)))
                              (plist-get group :sessions))))
                      groups)))
          (when owner
            (setq jump-row-id
                  (if-let* ((shortcut (plist-get owner :group-id)))
                      (list shortcut jump-id)
                    jump-id))
            (let ((group-id (or (plist-get owner :group-id)
                                (plist-get owner :workspace-id) :ungrouped)))
              (when (dsh-emacs-session--workspace-collapsed-p group-id)
                (setf (alist-get group-id
                                 dsh-emacs-session--workspace-fold-overrides
                                 nil nil #'equal)
                      nil))))))
      ;; Preserve xref departure markers in surviving child rows.  Erasing
      ;; the list would collapse them to point-min before a follow completes.
      (let ((target (current-buffer)))
        (with-temp-buffer
          (dsh-emacs-session--build-rows
           target groups (and (null sessions) (null workspaces)))
          (let ((source (current-buffer)))
            (with-current-buffer target
              (dsh-emacs-session--update-rows source))))))
    ;; Where point goes now that the list is rebuilt.  The buffer point is
    ;; the list's focus (commands read it); other windows each keep their own
    ;; captured row and are restored separately.  One linear row index serves
    ;; the jump, the focus fallback and every window restore: locating a
    ;; collapsed/removed row's surviving neighbor is O(1) per candidate
    ;; instead of rescanning the whole buffer per candidate.
    (let* ((row-index (dsh-emacs-session--row-index))
           (jumped (cond
                    (jump-workspace (gethash jump-workspace row-index))
                    (jump-row-id (gethash jump-row-id row-index))))
           ;; Without a pending jump the buffer's captured row decides point:
           ;; the row itself when it survived the redraw, a surviving neighbor
           ;; when it is gone (collapsed, archived), and the first session row
           ;; on a fresh buffer (the inserts above left point at the end).
           (focus (and (null jump-p)
                       (if buffer-id
                           (dsh-emacs-session--focus-position
                            buffer-id row-order row-index)
                         (dsh-emacs-session--first-row-pos t)))))
      (when-let* ((pos (or jumped focus)))
        (goto-char pos))
      (dsh-emacs-session--restore-window-points
       ;; While a jump is pending, the buffer point belongs to the jump (the
       ;; selected window follows it) — restoring it would undo the jump.
       ;; On a plain refresh the selected window restores with the others.
       (if jump-p
           (cl-remove-if (lambda (entry) (eq (car entry) (selected-window)))
                         window-points)
         window-points)
       row-order row-index)
      (when jumped
        ;; The target is consumed: later repaints keep point where the user
        ;; left it.  Only a project workspace jump explicitly centers its
        ;; header; session jumps retain ordinary Emacs scrolling.
        (setq dsh-emacs-session--auto-jump-session nil)
        (when jump-workspace
          (setq dsh-emacs-session--auto-jump-project nil)
          ;; A late result must not scroll another window or frame after
          ;; the user has switched away from the list.
          (when (eq (window-buffer (selected-window)) (current-buffer))
            (recenter))))
      (dsh-emacs-session--realign-highlight)
      (setq dsh-emacs-session--row-positions row-index
            dsh-emacs-session--row-state (dsh-emacs-session--render-state)))))

(defun dsh-emacs-session--render-state ()
  "Capture list-wide changes that can happen outside host events.
Only the current session can expose a blank row."
  (list (buffer-modified-tick)
        (when-let* ((id dsh-emacs--current-session)
                    (item (dsh-emacs--chat-session-item id))
                    ((dsh-protocol-session-blank item)))
          id)
        dsh-emacs--subagent-host-live
        dsh-emacs-session-pin-display dsh-emacs-session-recents-limit
        dsh-emacs-session-recents-show-workspace
        dsh-emacs-workspaces-collapsed-by-default))

(defun dsh-emacs-session--realign-highlight ()
  "Realign existing hl-line overlays after an asynchronous row edit.
There is no post-command hook to do this on an event repaint.  Preserve
each overlay's window and visibility policy."
  (when (and hl-line-mode (overlayp hl-line-overlay))
    (hl-line-move hl-line-overlay))
  (when (and global-hl-line-mode (overlayp global-hl-line-overlay))
    (hl-line-move global-hl-line-overlay)))

(defun dsh-emacs-session--refresh-rows (ids)
  "Refresh displayed occurrences of session IDS without regrouping.
Call only for changes that preserve membership and order.  A pending
reveal or an invalid index still requires a full render."
  (if (or (not dsh-emacs-session--row-positions)
          (not dsh-emacs-session--row-cache)
          (not (equal dsh-emacs-session--row-state
                      (dsh-emacs-session--render-state)))
          dsh-emacs-session--auto-jump-session
          dsh-emacs-session--auto-jump-project
          (memq #'dsh-emacs-session--render pre-redisplay-functions))
      (dsh-emacs-session--render)
    (let ((target (current-buffer))
          (expanded dsh-emacs-session--expanded-subagents)
          (dsh-emacs-session--previous-row-cache dsh-emacs-session--row-cache)
          (inhibit-read-only t)
          rows)
      ;; Folded and filtered rows have no marker.  Their next full render
      ;; will pick up the latest directory state.
      (dolist (id ids)
        (dolist (key (list id (list :recents id) (list :pinned id)))
          (when-let* ((pos (gethash key dsh-emacs-session--row-positions))
                      ((equal id (get-text-property pos 'dsh-emacs-session-id))))
            (push pos rows))))
      (when rows
        (let ((updates (make-hash-table :test #'equal)))
          (save-excursion
            (with-temp-buffer
              (setq dsh-emacs-session--expanded-subagents expanded
                    dsh-emacs-session--row-cache updates)
              (dolist (pos rows)
                (dsh-emacs-session--refresh-row target pos))))
          (maphash (lambda (key entry)
                     (puthash key entry dsh-emacs-session--row-cache))
                   updates)
          (dsh-emacs-session--realign-highlight)
          (setq dsh-emacs-session--row-state
                (dsh-emacs-session--render-state)))))))

(defun dsh-emacs-session--refresh-row (target pos)
  "Rebuild the row at POS in TARGET using the current scratch buffer."
  (let* ((id (get-text-property pos 'dsh-emacs-session-id target))
         (key (get-text-property pos 'dsh-emacs-row-id target))
         (child (get-text-property pos 'dsh-emacs-subagent target))
         ;; Child visuals are shared across shortcuts and workspaces.
         ;; Indentation is the first display input of the cached row.
         (cached (gethash (if child id key) dsh-emacs-session--previous-row-cache))
         (source (current-buffer)))
    (erase-buffer)
    (dsh-emacs-session--render-session
     (dsh-emacs--chat-session-item id) (caar cached)
     (get-text-property pos 'dsh-emacs-workspace-id target)
     (get-text-property pos 'dsh-emacs-workspace-title target)
     child (unless child (car-safe key)) t)
    (when (consp key)
      (put-text-property (point-min) (point-max) 'dsh-emacs-row-id key))
    (with-current-buffer target
      (save-restriction
        (goto-char pos)
        (narrow-to-region pos (line-beginning-position 2))
        (dsh-emacs-session--update-rows source t)))))

(defun dsh-emacs-session--visible-p (session &optional current-session-id)
  "Non-nil when SESSION passes dsh web's visible-session rule.
Hide archived sessions, subagents and side conversations.  Blank sessions
are hidden unless current (CURRENT-SESSION-ID, defaulting to
`dsh-emacs--current-session')."
  (let* ((archived dsh-emacs--archived-sessions)
         (session-id (or (dsh-protocol-session-session-id session) ""))
         (current (or current-session-id dsh-emacs--current-session))
         (blank (dsh-protocol-session-blank session)))
    (not (or (and archived (gethash session-id archived))
             (member (dsh-protocol-session-origin session) '("subagent" "side"))
             (and blank (not (equal session-id current)))))))

(defun dsh-emacs-session--group-sessions (sessions workspaces)
  "Group SESSIONS by WORKSPACES, with Pinned and Recents shortcuts.
Returns a list of plists: (:label LABEL :workspace-id WS-ID :sessions MEMBERS),
in workspace order (WS-ID is nil for synthetic groups).  Shortcuts also
carry :group-id and :workspaces, a session-id to workspace map.
When `dsh-emacs-session--filter-ws-id' is set, return only that workspace.
Archived sessions are always excluded."
  ;; Map session ids to their owning workspaces for grouping and row commands.
  (let ((ws-by-session (make-hash-table :test 'equal))
        (filter dsh-emacs-session--filter-ws-id)
        (group-pins (and (memq dsh-emacs-session-pin-display '(both group))
                         dsh-emacs--pinned-sessions))
        (workspace-pins (and (memq dsh-emacs-session-pin-display '(both workspace))
                             dsh-emacs--pinned-sessions))
        (current dsh-emacs--current-session)
        (groups nil)
        (ungrouped nil)
        (pinned nil)
        (recents nil))
    (dolist (ws workspaces)
      (dolist (sid (dsh-protocol-workspace-session-ids ws))
        (puthash sid ws ws-by-session)))
    ;; Assign each visible (non-archived) session to its workspace or the
    ;; ungrouped bucket.
    (dolist (session sessions)
      (let* ((session-id (or (dsh-protocol-session-session-id session) ""))
             (ws (gethash session-id ws-by-session))
             (ws-id (and ws (dsh-protocol-workspace-workspace-id ws))))
        (when (dsh-emacs-session--visible-p session current)
          (unless filter
            (if (and group-pins (gethash session-id group-pins))
                (push session pinned)
              (push session recents)))
          (if (and ws-id (or (null filter) (equal ws-id filter)))
              (let ((entry (assoc ws-id groups)))
                (if entry
                    (setcdr entry (cons session (cdr entry)))
                  (push (cons ws-id (list session)) groups)))
            ;; Only sessions outside any workspace land in the ungrouped
            ;; bucket, and only when the list is not filtered.
            (when (and (null ws-id) (null filter))
              (push session ungrouped))))))
    ;; Emit groups in workspace order, then ungrouped.  Empty workspaces
    ;; stay visible (their members may all be blank/archived/subagent):
    ;; without the header row there is no way to create a session in them.
    (let ((result nil))
      (dolist (ws workspaces)
        (let* ((ws-id (dsh-protocol-workspace-workspace-id ws))
               (title (or (dsh-protocol-workspace-title ws)
                          (dsh-emacs-session--workspace-basename
                           (dsh-protocol-workspace-path ws))))
               (members (dsh-emacs-session--sort-by-recency
                         (cdr (assoc ws-id groups)) workspace-pins)))
          (when (or members (null filter) (equal ws-id filter))
            (push (list :label title :workspace-id ws-id :sessions members)
                  result))))
      (when ungrouped
        (push (list :label "Ungrouped" :workspace-id nil
                    :sessions (dsh-emacs-session--sort-by-recency
                               ungrouped workspace-pins))
              result))
      (setq result (nreverse result))
      (when (and recents (> dsh-emacs-session-recents-limit 0))
        (push (list :label "Recents" :group-id :recents
                    :workspaces ws-by-session
                    :sessions (cl-subseq
                               (dsh-emacs-session--sort-by-recency recents)
                               0 (min dsh-emacs-session-recents-limit
                                      (length recents))))
              result))
      (when pinned
        (push (list :label "Pinned" :group-id :pinned :workspaces ws-by-session
                    :sessions (dsh-emacs-session--sort-by-recency pinned group-pins))
              result))
      result)))

(defun dsh-emacs-session--sort-by-recency (sessions &optional pins)
  "Sort SESSIONS newest first, optionally placing ranked PINS ahead."
  (sort (copy-sequence sessions)
        (lambda (a b)
          (let ((pa (and pins (gethash (dsh-protocol-session-session-id a) pins)))
                (pb (and pins (gethash (dsh-protocol-session-session-id b) pins))))
            (cond
             (pa (or (null pb) (< pa pb)))
             (pb nil)
             (t
              (let ((ta (or (dsh-protocol-session-updated-at a) 0))
                    (tb (or (dsh-protocol-session-updated-at b) 0)))
                (> (if (numberp ta) ta (string-to-number ta))
                   (if (numberp tb) tb (string-to-number tb))))))))))

(defun dsh-emacs-session--workspace-basename (path)
  "Return the basename of PATH, or PATH when empty."
  (if (and path (not (string-empty-p path)))
      (file-name-nondirectory (directory-file-name path))
    "Workspace"))

(defun dsh-emacs-session--workspace-resources (workspace)
  "Return decoded environment resources for WORKSPACE, or nil.
Legacy fixtures without environment metadata return nil."
  (when-let* ((environment (dsh-emacs--workspace-environment workspace)))
    (dsh-protocol-environment-resources environment)))

(defun dsh-emacs-session--workspace-directory-badge (resources)
  "Return a compact header badge for RESOURCES, or nil for one resource."
  (when (> (length resources) 1)
    (if (cl-every (lambda (resource)
                    (equal "dir" (dsh-protocol-environment-resource-kind resource)))
                  resources)
        (format " · %d dirs" (length resources))
      (format " · %d resources" (length resources)))))

(defun dsh-emacs-session--workspace-directory-help (resources)
  "Return help-echo text listing all directories in RESOURCES, or nil."
  (when resources
    (concat "Directories:\n"
            (mapconcat
             (lambda (resource)
               (let ((kind (dsh-protocol-environment-resource-kind resource))
                     (path (dsh-protocol-environment-resource-path resource)))
                 (if (equal kind "dir") path (format "%s (%s)" path kind))))
             resources "\n"))))

(defun dsh-emacs-session--render-group (group)
  "Render a GROUP plist header and its session rows."
  (let* ((label (plist-get group :label))
         (ws-id (plist-get group :workspace-id))
         (shortcut (plist-get group :group-id))
         (group-id (or shortcut ws-id :ungrouped))
         (members (plist-get group :sessions))
         (count (length members))
         (workspace (and ws-id (dsh-emacs--workspace-by-id ws-id)))
         (resources (dsh-emacs-session--workspace-resources workspace))
         (badge (dsh-emacs-session--workspace-directory-badge resources))
         (help (dsh-emacs-session--workspace-directory-help resources))
         (collapsed (dsh-emacs-session--workspace-collapsed-p group-id)))
    ;; Group header
    (let ((start (point)))
      (insert (propertize (format "%s%s%s  (%d)"
                                  (cond
                                   (collapsed "▸ ")
                                   (t "▾ "))
                                  label (or badge "") count)
                          'face 'dsh-emacs-group-face))
      (when ws-id
        (put-text-property start (point) 'dsh-emacs-workspace-id ws-id))
      (when help
        (put-text-property start (point) 'help-echo help))
      (put-text-property start (point)
                         'dsh-emacs-workspace-group-id group-id)
      (put-text-property start (point) 'dsh-emacs-workspace-title label)
      ;; One identity per row, whatever kind it is: the viewport restore keys
      ;; the top row to it, and a window can start on a header just as well
      ;; as on a session row.
      (put-text-property start (point) 'dsh-emacs-row-id group-id)
      (insert "\n"))
    ;; Session rows: every row carries the workspace context (id + title)
    ;; so `c' (new session) anywhere inside this group creates inside it.
    (unless collapsed
      (if members
          (dolist (session members)
            (let* ((start (point))
                   (workspace (and shortcut
                                   (gethash
                                    (dsh-protocol-session-session-id session)
                                    (plist-get group :workspaces)))))
              (dsh-emacs-session--render-session
               session 2
               (if shortcut
                   (and workspace (dsh-protocol-workspace-workspace-id workspace))
                 ws-id)
               (if shortcut
                   (and workspace
                        (or (dsh-protocol-workspace-title workspace)
                            (dsh-emacs-session--workspace-basename
                             (dsh-protocol-workspace-path workspace))))
                 (and ws-id label))
               nil shortcut)
              ;; A shortcut is a second occurrence of the same subtree.  Scope
              ;; row identities, including child notices, so reconciliation,
              ;; xref markers and window focus cannot switch occurrences.
              (when shortcut
                (let ((end (point)))
                  (save-excursion
                    (goto-char start)
                    (while (< (point) end)
                      (let ((row-start (point))
                            (id (get-text-property (point) 'dsh-emacs-row-id)))
                        (forward-line 1)
                        (put-text-property row-start (point) 'dsh-emacs-row-id
                                           (list shortcut id)))))))))
        ;; Empty workspace: show a New Session row (like dsh web's blank
        ;; row) so `c' can create a session inside this workspace.
        (let ((start (point)))
          (insert (propertize "  New Session" 'face 'dsh-emacs-status-idle-face))
          (when ws-id
            (put-text-property start (point) 'dsh-emacs-workspace-id ws-id)
            (put-text-property start (point) 'dsh-emacs-workspace-title label))
          (put-text-property start (point) 'dsh-emacs-row-id group-id)
          (insert "\n"))))
    (insert "\n")))

;;; ---------------------------------------------------------------------------
;;; Workspace filter / auto-refresh / branch
;;; ---------------------------------------------------------------------------

(defvar-local dsh-emacs-session--filter-ws-id nil
  "Workspace id the session list is filtered to, or nil for all.")
(defvar-local dsh-emacs-session--filter-ws-title nil
  "Human title of the active workspace filter (shown in the header).")

(defvar-local dsh-emacs-session--workspace-fold-default :inherit
  "Default fold state for this list buffer, or `:inherit' for the option.")

(defvar-local dsh-emacs-session--workspace-fold-overrides nil
  "Alist of group ids and their buffer-local collapsed states.
Real workspaces use their server ids; synthetic groups use `:ungrouped',
`:pinned' and `:recents'.")

(defun dsh-emacs-session--workspace-collapsed-p (group-id)
  "Return non-nil when GROUP-ID should render collapsed."
  (if-let* ((override (assoc group-id
                             dsh-emacs-session--workspace-fold-overrides)))
      (cdr override)
    (if (eq dsh-emacs-session--workspace-fold-default :inherit)
        (and (not (memq group-id '(:pinned :recents)))
             dsh-emacs-workspaces-collapsed-by-default)
      dsh-emacs-session--workspace-fold-default)))

(defun dsh-emacs-session-toggle ()
  "Toggle the group header or known direct children at point.
Sessions without a nonempty child catalog are left unchanged."
  (interactive)
  (if-let* ((id (dsh-emacs-session-id-at-point)))
      (when (dsh-emacs-subagent--value id 'catalog)
        ;; A user fold takes precedence over an unfinished open-time jump.
        (dsh-emacs-session--cancel-auto-jump)
        (if (member id dsh-emacs-session--expanded-subagents)
            (setq dsh-emacs-session--expanded-subagents
                  (delete id dsh-emacs-session--expanded-subagents))
          (push id dsh-emacs-session--expanded-subagents))
        (dsh-emacs-session--render))
    (dsh-emacs-session-toggle-workspace)))

(defun dsh-emacs-session-toggle-workspace ()
  "Fold or unfold the group header at point."
  (interactive)
  (let ((group-id (get-text-property
                   (point) 'dsh-emacs-workspace-group-id)))
    (unless (and group-id (null (dsh-emacs-session-id-at-point)))
      (user-error "Not on a workspace header"))
    (let ((override (assoc group-id
                           dsh-emacs-session--workspace-fold-overrides))
          (new-state
           (not (dsh-emacs-session--workspace-collapsed-p group-id))))
      (if override
          (setcdr override new-state)
        (push (cons group-id new-state)
              dsh-emacs-session--workspace-fold-overrides)))
    (dsh-emacs-session--render)))

(defun dsh-emacs-collapse-workspaces ()
  "Collapse every group in the current session list."
  (interactive)
  (setq dsh-emacs-session--workspace-fold-default t
        dsh-emacs-session--workspace-fold-overrides nil)
  (dsh-emacs-session--render))

(defun dsh-emacs-expand-workspaces ()
  "Expand every group in the current session list."
  (interactive)
  (setq dsh-emacs-session--workspace-fold-default nil
        dsh-emacs-session--workspace-fold-overrides nil)
  (dsh-emacs-session--render))

(defvar-local dsh-emacs-session--auto-refresh-timer nil
  "Timer driving `dsh-emacs-session-auto-refresh-interval'.")

(defun dsh-emacs-session--workspace-choices (workspaces)
  "Pair labels with workspace IDs, qualifying duplicate names in WORKSPACES."
  (let* ((names (make-hash-table :test #'equal))
         (entries
          (cl-loop for ws in workspaces
                   for title = (or (dsh-protocol-workspace-title ws)
                                   (dsh-emacs-session--workspace-basename
                                    (dsh-protocol-workspace-path ws)))
                   do (cl-incf (gethash title names 0))
                   collect (cons title (dsh-protocol-workspace-workspace-id ws)))))
    (dolist (entry entries)
      (when (> (gethash (car entry) names) 1)
        ;; A literal workspace title can itself look like a qualified name.
        (let ((label (format "%s (%s)" (car entry) (cdr entry))))
          (while (gethash label names)
            (setq label (concat label "*")))
          (puthash label 1 names)
          (setcar entry label))))
    entries))

(defun dsh-emacs-session--read-workspace-id (prompt)
  "Read a cached workspace ID for PROMPT, qualifying duplicate titles."
  (let ((entries (dsh-emacs-session--workspace-choices dsh-emacs--workspaces)))
    (unless entries
      (user-error "No workspaces loaded"))
    (cdr (assoc (completing-read prompt entries nil t) entries))))

(defun dsh-emacs-session--workspace-id-for-command (prompt)
  "Return the workspace at point or in the current chat, else read it for PROMPT."
  (or (and (derived-mode-p 'dsh-emacs-session-mode)
           (dsh-emacs-workspace-id-at-point))
      (and (derived-mode-p 'dsh-emacs-mode)
           (dsh-emacs--workspace-for-session
            (or (dsh-emacs--active-session-id) dsh-emacs--buffer-session)))
      (dsh-emacs-session--read-workspace-id prompt)))

(defun dsh-emacs-session-filter-workspace ()
  "Filter the session list to one workspace (or clear the filter).
Choices are the workspace titles from the loaded workspace list; an empty
answer clears the filter.  `g' refreshes while keeping the filter."
  (interactive)
  (let* ((entries (dsh-emacs-session--workspace-choices dsh-emacs--workspaces))
         ;; require-match is nil so an empty answer (which clears the filter)
         ;; is accepted — a literal `t' would force a valid candidate and make
         ;; it impossible to type empty to restore the full list.
         (picked (completing-read "Filter by workspace (empty to clear): "
                                  entries nil nil)))
    (if (or (string-empty-p picked)
            ;; A typed string that matches no known workspace also means
            ;; "show all" (leave the filter cleared), rather than silently
            ;; picking a nil workspace-id.
            (null (assoc picked entries)))
        (setq dsh-emacs-session--filter-ws-id nil
              dsh-emacs-session--filter-ws-title nil)
      (setq dsh-emacs-session--filter-ws-id (cdr (assoc picked entries))
            dsh-emacs-session--filter-ws-title picked))
    (dsh-emacs-session--render)))

(defun dsh-emacs-session--auto-refresh-start ()
  "Start the auto-refresh timer for this buffer, if configured."
  (when (and dsh-emacs-session-auto-refresh-interval
             (> dsh-emacs-session-auto-refresh-interval 0)
             (null dsh-emacs-session--auto-refresh-timer))
    (let ((buf (current-buffer)))
      (setq dsh-emacs-session--auto-refresh-timer
            (run-at-time dsh-emacs-session-auto-refresh-interval
                         dsh-emacs-session-auto-refresh-interval
                         (lambda ()
                           (when (buffer-live-p buf)
                             (with-current-buffer buf
                               (dsh-emacs-list-sessions)))))))))

(defun dsh-emacs-session--auto-refresh-stop ()
  "Cancel this buffer's auto-refresh timer."
  (when (timerp dsh-emacs-session--auto-refresh-timer)
    (cancel-timer dsh-emacs-session--auto-refresh-timer))
  (setq dsh-emacs-session--auto-refresh-timer nil))

;;; ---------------------------------------------------------------------------
;;; Cached session titles in consult-buffer
;;; ---------------------------------------------------------------------------

(defvar consult-buffer-sources)

(defun dsh-emacs-session--consult-buffer-enabled-p ()
  "Offer the dsh narrowing key only when a local directory is available."
  (and (consp dsh-emacs--sessions)
       (or (eq dsh-emacs--connection-status 'initial)
           (and (eq dsh-emacs--connection-status 'connected)
                (equal dsh-emacs--connection-base (dsh-emacs--server-base-url))))))

(defun dsh-emacs-session--consult-buffer-items ()
  "Return cached titles paired with (SESSION-ID . WORKSPACE-TAG)."
  (let ((sessions (dsh-emacs-session--sort-by-recency
                   (cl-remove-if-not #'dsh-emacs-session--visible-p
                                     dsh-emacs--sessions)))
        (workspaces (dsh-emacs--workspaces-by-session))
        (tags (make-hash-table :test #'equal)))
    (pcase-dolist (`(,name . ,id) (dsh-emacs-session--workspace-choices
                                  dsh-emacs--workspaces))
      (puthash id (format "[%s]" name) tags))
    (cl-loop for (label . session) in
             (dsh-emacs-ui-menu-entries
              sessions (lambda (row)
                         (replace-regexp-in-string
                          "[\r\n\t]" " " (dsh-emacs-session--display-title row))))
             for id = (dsh-protocol-session-session-id session)
             for tag = (gethash (gethash id workspaces) tags "[Ungrouped]")
             collect (cons label (cons id tag)))))

(defun dsh-emacs-session--consult-buffer-state ()
  "Open an accepted title on the server that supplied the directory."
  ;; Keep the private server address out of candidates and input history.
  (let ((generation dsh-emacs--server-generation)
        (base (dsh-emacs--server-base-url)))
    (lambda (action item)
      (when (and (eq action 'return) item)
        (unless (dsh-emacs--server-current-p generation base)
          (user-error "Session selection belongs to a retired connection"))
        (dsh-emacs-open-session (car item))))))

(defun dsh-emacs-session--consult-buffer-no-match (_input)
  "Prevent `consult-buffer' from creating a buffer for an unmatched title."
  (user-error "No matching dsh session"))

(defvar dsh-emacs-consult-source-session
  (list :name "dsh Session" :narrow ?d :hidden t :category 'dsh-emacs-session
        :enabled #'dsh-emacs-session--consult-buffer-enabled-p
        :items #'dsh-emacs-session--consult-buffer-items
        :annotate #'cdr
        :new #'dsh-emacs-session--consult-buffer-no-match
        :state #'dsh-emacs-session--consult-buffer-state)
  "Hidden `consult-buffer' source for cached dsh session titles.")

(with-eval-after-load 'consult
  (add-to-list 'consult-buffer-sources 'dsh-emacs-consult-source-session t))

;;; ---------------------------------------------------------------------------
;;; Streamed history search
;;; ---------------------------------------------------------------------------

(defcustom dsh-emacs-session-search-use-consult t
  "Use Consult for interactive history search when its async API is available.
With nil, read the query once and select a hit with `completing-read'."
  :type 'boolean
  :group 'dsh-emacs)

(declare-function consult--read "ext:consult" (table &rest options))
(declare-function consult--async-throttle "ext:consult" (&optional throttle debounce))
(defvar consult-async-input-debounce)
(defvar consult-async-refresh-delay)
(defvar icomplete-max-delay-chars)

(defvar dsh-emacs-session--search-history nil
  "History of plain session search queries.")

(defvar dsh-emacs-session--consult-history nil
  "Consult inputs, including split delimiters and local filters.")

(defun dsh-emacs-session--search-row (hit scope consult)
  "Format HIT in archive SCOPE, using Consult's grep layout when CONSULT."
  (pcase-let* (((cl-struct dsh-protocol-search-hit
                           (session-id id) title field snippet highlights) hit)
               (session (dsh-emacs--chat-session-item id))
               (label (or (and session (dsh-protocol-session-title-value session))
                          title (and session (dsh-emacs-session--display-title session))))
               (title-hit (and (equal field "title")
                               (or (null label) (equal label snippet))))
               (archived (or (equal scope "only")
                             (and dsh-emacs--archived-sessions
                                  (gethash id dsh-emacs--archived-sessions))))
               ;; Replace each line break with one character to keep offsets.
               (text (replace-regexp-in-string "[\r\n\t]" " " snippet))
               (name (cond (title-hit text)
                           ((and label (not (string-blank-p label)))
                            (replace-regexp-in-string "[\r\n\t]" " " label))
                           (t "Untitled")))
               (source (if archived (concat field " Archived") field))
               (sep (if consult ":" " ")))
    (pcase-dolist (`(,start . ,end) highlights)
      (put-text-property start end 'face
                         (if consult 'consult-highlight-match 'match) text))
    (let ((row (concat name sep
                       (if consult (propertize source 'face 'consult-line-number)
                         source)
                       (unless title-hit (concat sep text)))))
      (when consult
        ;; A title can itself contain the highlighted match.
        (add-face-text-property 0 (length name) 'consult-file 'append row)
        ;; Refine the original snippet, never the label or its unique suffix.
        (unless (equal field "title")
          (put-text-property 0 1 'dsh-emacs-search-hit hit row)))
      (put-text-property 0 1 'dsh-emacs-session-id id row)
      row)))

(defun dsh-emacs-session--search-local (query archived consult &optional previous)
  "Match QUERY in PREVIOUS excerpts and loaded titles in ARCHIVED scope.
Return up to five rows in CONSULT or native layout."
  ;; Until the workspace baseline arrives, only the host knows the archive set.
  (when (and (not (string-empty-p query))
             (or dsh-emacs--archived-sessions (equal archived "include")))
    (let ((case-fold-search t)
          (pattern (regexp-quote query))
          (archives dsh-emacs--archived-sessions)
          (remaining 5)
          ids rows)
      (cl-labels
          ((match (id text &optional hit)
             (when (and id text (string-match-p pattern text) (not (member id ids))
                        (pcase archived
                          ("include" t)
                          ("only" (gethash id archives))
                          (_ (not (gethash id archives)))))
               (let ((item (if hit (copy-dsh-protocol-search-hit hit)
                             (dsh-protocol--make-search-hit
                              :session-id id :field "title" :snippet text))))
                 (setf (dsh-protocol-search-hit-highlights item)
                       (cl-loop with pos = 0
                                while (string-match pattern text pos)
                                do (setq pos (match-end 0))
                                collect (cons (match-beginning 0) pos)))
                 (cl-decf remaining)
                 (push id ids)
                 (push (dsh-emacs-session--search-row item archived consult) rows)))))
        (save-match-data
          (cl-loop for row in previous
                   while (> remaining 0)
                   for hit = (get-text-property 0 'dsh-emacs-search-hit row)
                   when hit do (match (dsh-protocol-search-hit-session-id hit)
                                      (dsh-protocol-search-hit-snippet hit) hit))
          (cl-loop for session in dsh-emacs--sessions
                   while (> remaining 0)
                   when (and (dsh-protocol-session-cwd session)
                             (not (dsh-protocol-session-blank session))
                             (not (member (dsh-protocol-session-origin session)
                                          '("subagent" "side"))))
                   do (match (dsh-protocol-session-session-id session)
                             (dsh-protocol-session-title-value session)))))
      (nreverse rows))))

(defun dsh-emacs-session--search-stream
    (owner archived consult query emit finish &optional initial)
  "Stream QUERY in ARCHIVED scope for OWNER, returning a cancel function.
EMIT receives rows in arrival order for CONSULT or native completion,
skipping sessions already shown in INITIAL.
FINISH receives an optional status message and an error flag."
  (unless (dsh-emacs--server-current-p (car owner) (cdr owner))
    (user-error "Session search belongs to a retired connection"))
  (unless (and dsh-emacs-events--host-ready (dsh-emacs-events-host-connected-p))
    (user-error "Session search needs a ready dsh connection"))
  ;; Keep a query on its original socket.  A later query may reconnect.
  (let ((process dsh-emacs-events--host-process)
        (active t)
        (seen (cl-loop for row in initial
                       collect (get-text-property 0 'dsh-emacs-session-id row)))
        stream)
    (cl-labels
        ((complete (note failed)
           (setq active nil)
           (funcall finish note failed))
         (receive (value &optional failure)
           (when active
             (pcase (and value
                         (dsh-protocol--struct
                          #'dsh-protocol-search-frame-p
                          #'dsh-protocol-search-frame--from-alist value))
               ((cl-struct dsh-protocol-search-frame (type "matches") items)
                (let ((rows (cl-loop for hit in items
                                     for id = (dsh-protocol-search-hit-session-id hit)
                                     unless (member id seen)
                                     do (push id seen)
                                     and collect (dsh-emacs-session--search-row
                                                  hit archived consult))))
                  (when rows (funcall emit rows))))
               ((cl-struct dsh-protocol-search-frame (type "done") available)
                (complete (unless available "Search index unavailable") nil))
               (_
                (complete (cond (failure (dsh-emacs-rpc-error-text failure))
                                (value "Invalid search response")
                                (t "Search interrupted"))
                          t))))))
      (setq stream (dsh-emacs-events-open-stream
                    process "session/searchStream"
                    (dsh-protocol-session-search-request
                     query :archived archived :seen seen)
                    "session search" #'receive))
      (unless stream (receive nil "Could not open search stream")))
    (lambda ()
      (when active
        ;; Closing can synchronously invoke the handler again.
        (setq active nil)
        (dsh-emacs-events-close-stream process stream)))))

(defun dsh-emacs-session--search-text (query)
  "Validate QUERY for the host, returning nil for blank input."
  ;; Match the host's String.trim before checking the UTF-16 length.
  (let ((space (concat "[ \t-\r\u00a0\u1680\u2000-\u200a"
                       "\u2028\u2029\u202f\u205f\u3000\ufeff]+")))
    (setq query (string-trim (substring-no-properties query) space space)))
  (when (string-match-p "\0" query)
    (user-error "Search text contains NUL"))
  (when (> (+ (length query) (cl-count-if (lambda (c) (> c #xffff)) query)) 500)
    (user-error "Search text exceeds 500 UTF-16 code units"))
  (unless (string-empty-p query) query))

(defun dsh-emacs-session--read-search (owner archived query)
  "Pick a session while QUERY streams for OWNER in ARCHIVED scope."
  (let ((initial (dsh-emacs-session--search-local query archived nil))
        (state 'pending)
        labels note input-buffer refresh-timer cancel)
    (cl-labels
        ((refresh ()
           (setq refresh-timer nil)
           (when-let* ((window (active-minibuffer-window))
                       ((eq input-buffer (window-buffer window))))
             (with-selected-window window
               (dsh-emacs-ui--refresh-completions)
               (when note (minibuffer-message "%s" note)))))
         (schedule-refresh ()
           ;; Coalesce adjacent frames and redraw outside the process filter.
           (when (and input-buffer (not refresh-timer))
             (setq refresh-timer (run-at-time 0 nil #'refresh))))
         (emit (batch)
           (let ((entries (dsh-emacs-ui-menu-entries batch #'identity labels)))
             (setq labels (nconc labels (mapcar #'car entries))))
           (schedule-refresh))
         (finish (status errorp)
           (setq note status state (if errorp 'failed 'done))
           (when note (schedule-refresh)))
         (setup ()
           (setq input-buffer (current-buffer))
           (dsh-emacs-ui--menu-keep-order)))
      (when initial (emit initial))
      (setq cancel (dsh-emacs-session--search-stream
                    owner archived nil query #'emit #'finish initial))
      (unwind-protect
          (progn
            ;; Keep empty and failed searches out of the selection prompt.
            ;; A queued frame can arrive via a dispatch timer, which does
            ;; not wake `accept-process-output' like fresh socket data.
            (while (and (eq state 'pending) (not labels))
              (accept-process-output nil 0.02))
            (cond
             (labels
              (let* ((history-add-new-input nil)
                     ;; Fido can display this short list immediately, even
                     ;; with no text in the local filter.
                     (icomplete-max-delay-chars -1)
                     ;; Later batches extend this same list with nconc.
                     (table (dsh-emacs-ui--completion-table-with-metadata
                             labels '((display-sort-function . identity)
                                      (cycle-sort-function . identity))))
                     (prompt (concat (when note (concat note "  ")) "Open session: "))
                     (choice (minibuffer-with-setup-hook #'setup
                               (completing-read prompt table nil t nil nil
                                                (car labels)))))
                ;; A frontend can strip the session ID from the returned text.
                (or (car (member choice labels))
                    (user-error "Unknown session: %s" choice))))
             ((eq state 'failed) (user-error "%s" note))
             (t (message "%s" (or note "No matches")) nil)))
        (when refresh-timer (cancel-timer refresh-timer))
        (funcall cancel)))))

(defun dsh-emacs-session--consult-row (input candidates &rest _)
  "Find the longest row in CANDIDATES that ends INPUT.
Stock completion can keep the split query before a TAB-completed row.
A shorter title can itself be a suffix of the selected title."
  (cl-loop with best
           for row in candidates
           when (and (> (length row) (length best)) (string-suffix-p row input))
           do (setq best row)
           finally return best))

(defun dsh-emacs-session--consult (owner archived)
  "Read local and streamed hits for OWNER in ARCHIVED scope with Consult."
  (let ((history-add-new-input nil)
        ;; A positive delay keeps refresh outside Consult's change hook.
        (consult-async-refresh-delay 0.001)
        ;; Let Fido wait for input at the initial #, then show even a
        ;; single-character query without a second delay.
        (icomplete-max-delay-chars 1)
        (typed "") (previous "") sink input-buffer cancel)
    (cl-labels
        ((input-changed ()
           ;; A completed row can also be a saved query.  Only a history
           ;; command recalls it.  Keep edits to completions out of history.
           (let ((text (minibuffer-contents-no-properties))
                 (recall (memq this-command
                               '(previous-history-element next-history-element
                                 previous-matching-history-element
                                 next-matching-history-element consult-history)))
                 (edit (memq this-command
                             '(self-insert-command quoted-insert insert-char
                               yank yank-pop delete-char delete-forward-char
                               delete-backward-char backward-delete-char-untabify))))
             (when (or recall
                       (and (not (equal text previous))
                            (or (string-prefix-p text typed)
                                (and (equal previous typed)
                                     (or edit (null (funcall sink nil)))))))
               (setq typed text))
             (setq previous text)))
         (emit (rows)
           (let ((entries (dsh-emacs-ui-menu-entries
                           rows #'identity (funcall sink nil))))
             (funcall sink (mapcar #'car entries))))
         (finish (note _failed)
           (when (and note (buffer-live-p input-buffer))
             (with-current-buffer input-buffer
               (minibuffer-message "%s" note))))
         (completion-insertion-p ()
           ;; A frontend can replace the entire input with the selected row.
           (with-current-buffer input-buffer
             (let ((text (minibuffer-contents-no-properties)))
               (and (not (equal text typed)) (member text (funcall sink nil))))))
         (source (receiver)
           (setq sink receiver)
           ;; Only throttle remote requests.  A zero debounce lets the first
           ;; request start immediately, even during continuous typing.
           (let ((next (funcall (consult--async-throttle
                                 (min 0.1 consult-async-input-debounce) 0)
                                #'dispatch))
                 last-query)
             (lambda (action)
               (cond
                ((not (stringp action)) (funcall next action))
                ((and (buffer-live-p input-buffer) (not (completion-insertion-p)))
                 (let ((query (condition-case err
                                  (dsh-emacs-session--search-text action)
                                (user-error
                                 (finish (error-message-string err) t) nil))))
                   (unless (equal query last-query)
                     ;; Read the old rows before the throttle cancels and flushes.
                     (let ((previous (and query last-query
                                          (string-prefix-p last-query query t)
                                          (funcall sink nil))))
                       (funcall next (or query ""))
                       (setq last-query query)
                       (when-let* ((query)
                                   ((dsh-emacs--server-current-p (car owner) (cdr owner)))
                                   (rows (dsh-emacs-session--search-local
                                          query archived t previous)))
                         (emit rows))))
                   nil))))))
         (dispatch (action)
           (prog1 (funcall sink action)
             (pcase action
               ('setup
                (setq input-buffer (current-buffer))
                (add-hook 'post-command-hook #'input-changed nil t))
               ((or 'cancel 'destroy)
                (when cancel (funcall cancel))
                (setq cancel nil)
                (if (eq action 'cancel)
                    (when (funcall sink nil) (funcall sink 'flush))
                  ;; Ignore delayed edits after Emacs reuses the minibuffer.
                  (setq input-buffer nil)
                  (add-to-history 'dsh-emacs-session--consult-history typed)))
               ((pred stringp)
                (when (and (buffer-live-p input-buffer) (not (string-empty-p action)))
                  (condition-case err
                      (setq cancel
                            (dsh-emacs-session--search-stream
                             owner archived t action #'emit #'finish (funcall sink nil)))
                    (error (finish (error-message-string err) t)))))))))
      (consult--read
       #'source
       :command #'dsh-emacs-search-sessions
       :prompt (pcase archived
                 ("include" "History (including archived): ")
                 ("only" "Archived history: ")
                 (_ "Session history: "))
       :history 'dsh-emacs-session--consult-history
       :category 'dsh-emacs-session :sort nil
       :require-match t :inherit-input-method t
       :lookup #'dsh-emacs-session--consult-row))))

;;;###autoload (autoload 'dsh-emacs-search-sessions "dsh-emacs" nil t)
(defun dsh-emacs-search-sessions (&optional query archived)
  "Search indexed session history across workspaces and open a selected hit.
ARCHIVED is \"exclude\" (default), \"include\" or \"only\".  A prefix asks
for the scope.  Consult searches as you type when available.  Otherwise
enter QUERY first, then pick a hit as results arrive.  An explicit QUERY
goes straight to native selection."
  (interactive
   (list nil (when current-prefix-arg
               (completing-read "Archived sessions: " '("exclude" "include" "only")
                                nil t nil nil "exclude"))))
  (setq archived (or archived "exclude"))
  (unless (member archived '("exclude" "include" "only"))
    (user-error "Invalid archive scope"))
  (unless (and dsh-emacs-events--host-ready (dsh-emacs-events-host-connected-p))
    (user-error "Session search needs a ready dsh connection"))
  (let* ((owner (dsh-emacs--server-capture-owner))
         (consult (and (not query) dsh-emacs-session-search-use-consult
                       (require 'consult nil t)
                       (fboundp 'consult--read)
                       (fboundp 'consult--async-throttle)))
         (row
          (if consult
              (dsh-emacs-session--consult owner archived)
            (setq query (or query (read-string "Search session history: " nil
                                               'dsh-emacs-session--search-history)))
            (dsh-emacs-session--read-search
             owner archived
             (or (dsh-emacs-session--search-text query)
                 (user-error "Search text is empty"))))))
    (when row
      (unless (equal owner (dsh-emacs--server-capture-owner))
        (user-error "Session search belongs to a retired connection"))
      (dsh-emacs-open-session (get-text-property 0 'dsh-emacs-session-id row)))))

;; Public entry commands load the coordinator so navigation and the
;; workspace stream are available even when autoloaded in a fresh Emacs.
;;;###autoload (autoload 'dsh-emacs-fork-session "dsh-emacs" nil t)
;;;###autoload (autoload 'dsh-emacs-list-workspaces "dsh-emacs" nil t)
;;;###autoload (autoload 'dsh-emacs-create-workspace "dsh-emacs" nil t)
;;;###autoload (autoload 'dsh-emacs-rename-workspace "dsh-emacs" nil t)
;;;###autoload (autoload 'dsh-emacs-delete-workspace "dsh-emacs" nil t)
;;;###autoload (autoload 'dsh-emacs-move-workspace "dsh-emacs" nil t)
;;;###autoload (autoload 'dsh-emacs-describe-workspace "dsh-emacs" nil t)
;;;###autoload (autoload 'dsh-emacs-edit-workspace-folders "dsh-emacs" nil t)

(defun dsh-emacs--completing-session-id (prompt &optional filter empty-message)
  "Read a session id with completion against the cached session list.
Choices show the display title (like the list); the returned value is
always the session id.  FILTER, when given, restricts the candidates to
the sessions it accepts (unarchive offers only the archived rows); when
that leaves nothing to choose, signal EMPTY-MESSAGE instead of letting
`completing-read' fail on an empty collection."
  (let ((entries
         (cl-loop for session in dsh-emacs--sessions
                  for id = (dsh-protocol-session-session-id session)
                  when (or (null filter) (funcall filter session))
                  collect (cons (format "%-30s  %s"
                                        (dsh-emacs-session--display-title session)
                                        id)
                                id))))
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

(defun dsh-emacs-session--archive (session-id restore)
  "Archive SESSION-ID or RESTORE it, installing the returned set."
  (dsh-emacs-subagent-require 'mutate session-id)
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async
   (if restore "workspace/unarchiveSession" "workspace/archiveSession")
   (dsh-protocol-workspace-archive-session-request session-id)
   (lambda (ok value)
     (if (not ok)
         (message "Failed to %s: %s" (if restore "restore session" "archive")
                  (dsh-emacs-rpc-error-text value))
       (setq dsh-emacs--archived-sessions
             (dsh-emacs--normalize-archived
              (dsh-protocol-archived-set-archived-session-ids
               (dsh-protocol-archived-set--from-alist value))))
       (dsh-emacs-events--host-repaint)
       (dsh-emacs-list-sessions)
       (message "Session %s" (if restore "restored" "archived"))))))

(defun dsh-emacs-archive-session (session-id)
  "Archive SESSION-ID and refresh the workspace view."
  (interactive (list (dsh-emacs--completing-session-id "Archive session: ")))
  (dsh-emacs-session--archive session-id nil))

(defun dsh-emacs--archived-session-p (session)
  "Whether SESSION is in the cached archived set."
  (and dsh-emacs--archived-sessions
       (gethash (dsh-protocol-session-session-id session)
                dsh-emacs--archived-sessions)))

(defun dsh-emacs-unarchive-session (session-id)
  "Restore archived SESSION-ID to its workspace view."
  (interactive (list (dsh-emacs--completing-session-id
                      "Unarchive session: " #'dsh-emacs--archived-session-p
                      "No archived session can be restored")))
  (dsh-emacs-session--archive session-id t))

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
                        (or (and item (dsh-protocol-session-title-value item)) "")))))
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

(defun dsh-emacs-session--change-workspace (method params verb result)
  "Send METHOD with PARAMS and refresh workspace membership on success.
VERB and RESULT describe the change for the minibuffer."
  (dsh-emacs-server-ensure)
  (dsh-emacs--rpc-async
   method params
   (lambda (ok value)
     (if (not ok)
         (message "Failed to %s workspace: %s" verb (dsh-emacs-rpc-error-text value))
       (dsh-emacs-list-workspaces)
       (message "Workspace %s" result)))))

(defun dsh-emacs-create-workspace (path)
  "Create a workspace.  PATH is the path of an existing directory."
  (interactive "DWorkspace directory: ")
  (dsh-emacs-session--change-workspace
   "workspace/create" (dsh-protocol-workspace-create-request (expand-file-name path))
   "create" "created"))

(defun dsh-emacs-rename-workspace (workspace-id new-title)
  "Rename workspace."
  (interactive
   (list (read-string "Workspace id: ")
         (read-string "New workspace title: ")))
  (dsh-emacs-session--change-workspace
   "workspace/rename" (dsh-protocol-workspace-rename-request workspace-id new-title)
   "rename" "renamed"))

(defun dsh-emacs-delete-workspace (workspace-id)
  "Delete workspace.  The directory and session logs are not deleted."
  (interactive
   (let ((id (read-string "Delete workspace id: ")))
     (if (yes-or-no-p (format "Delete workspace %s? " id))
         (list id)
       (keyboard-quit))))
  (dsh-emacs-session--change-workspace
   "workspace/delete" (dsh-protocol-workspace-delete-request workspace-id)
   "delete" "deleted"))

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
  (dsh-emacs--rpc-async
   "workspace/insertBefore"
   (dsh-protocol-workspace-insert-before-request workspace-id before-workspace-id)
   (lambda (ok value)
     (if (not ok)
         (message "Failed to reorder: %s" (dsh-emacs-rpc-error-text value))
       (when-let* ((ids (dsh-protocol-workspace-order--from-alist value)))
         (dsh-emacs--reorder-workspaces ids)
         (dsh-emacs-events--host-repaint)
         (dsh-emacs-list-workspaces))
       (message "Workspace reordered")))))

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

(defun dsh-emacs-fork-session-at-point ()
  "Fork the session under point into a new child session."
  (interactive)
  (when (get-text-property (point) 'dsh-emacs-subagent)
    (user-error "Subagent sessions cannot be forked"))
  (dsh-emacs-server-ensure)
  (let ((session-id (dsh-emacs-session-id-at-point)))
    (unless session-id (user-error "No session at point"))
    (dsh-emacs-fork-session session-id)))

(defconst dsh-emacs-session--title-width 46
  "Display columns reserved for a session title in the session list.")

(defconst dsh-emacs-session--time-column 52
  "Display column where a root session row's relative time starts.
It follows the leading disclosure/status glyphs, the title field and the
two-column gap.  The switch picker aligns its times to the same column.")

(defconst dsh-emacs-session--pin-svg
  (concat "<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16' "
          "viewBox='0 0 16 16' fill='none' stroke='currentColor' "
          "stroke-width='1.4' stroke-linecap='round' stroke-linejoin='round'>"
          "<path transform='rotate(40 8 8)' "
          "d='M5 2h6M6 2v5l-2 2v1h8V9l-2-2V2M8 10v5'/></svg>")
  "Pushpin shown beside a pinned workspace title.")

(defvar dsh-emacs-session--pin-image-cache nil
  "Cache of pushpin SVG image objects keyed by foreground color.
Nil until the first graphic render of a pinned row; resetting it only
forces a fresh `create-image' on the next row-cache miss.")

(defun dsh-emacs-session--pin-image (foreground)
  "Return the cached pushpin image for FOREGROUND, creating it once.
Only successful images are cached, so a transient `create-image' failure is
retried on the next row rebuild."
  (unless (hash-table-p dsh-emacs-session--pin-image-cache)
    (setq dsh-emacs-session--pin-image-cache
          (make-hash-table :test 'equal)))
  (or (gethash foreground dsh-emacs-session--pin-image-cache)
      (let ((image (create-image
                    dsh-emacs-session--pin-svg 'svg t
                    :ascent 'center :height 1.0
                    :foreground foreground)))
        (when image
          (puthash foreground image dsh-emacs-session--pin-image-cache))
        image)))

(defun dsh-emacs-session--pin-prefix (pinned graphic foreground)
  "Return the pinned indicator prefix for a session row.
PINNED non-nil when the row shows the pin, GRAPHIC non-nil when the frame
can display SVG, and FOREGROUND is the muted face color.  The image object
is cached by `dsh-emacs-session--pin-image'."
  (if (not pinned)
      ""
    (let ((image (and graphic (dsh-emacs-session--pin-image foreground))))
      (concat (propertize (if image " " "PIN") 'display image
                          'face 'dsh-emacs-muted-face 'help-echo "Pinned")
              " "))))

(defun dsh-emacs-session--render-session (session &optional indent workspace-id
                                                  workspace-title child
                                                  shortcut row-only)
  "Render a single SESSION row, optionally indented by INDENT spaces.
When WORKSPACE-ID is given (rendering inside a workspace group), the row
carries `dsh-emacs-workspace-id' / `dsh-emacs-workspace-title' text
properties as well, so commands like `c' (new session) started on ANY row
of that workspace create the session inside it — matching dsh web, where
the workspace context applies to the whole group.
CHILD is (DIRECT-PARENT . CATALOG-ENTRY); SESSION may be nil for a cold child.
SHORTCUT is the Pinned or Recents group id for a shortcut row.
ROW-ONLY preserves the disclosure indicator but omits descendant rows."
  (let* ((session-id (if child (dsh-protocol-subagent-entry-id (cdr child))
                       (or (dsh-protocol-session-session-id session) "")))
         (cache-id (if shortcut (list shortcut session-id) session-id))
         ;; Look up the cached row first: a hit needs no image allocation or
         ;; layout work, only the display inputs compared below.
         (cached (or (and dsh-emacs-session--row-cache
                          (gethash cache-id dsh-emacs-session--row-cache))
                     (and dsh-emacs-session--previous-row-cache
                          (gethash cache-id
                                   dsh-emacs-session--previous-row-cache))))
         (activity (and child (dsh-emacs-subagent--activity session-id)))
         (running (if child (equal activity "running")
                    (dsh-protocol-session-running session)))
         (updated-at (and session (dsh-protocol-session-updated-at session)))
         (cell (dsh-emacs-subagent--cell session-id 'catalog))
         (catalog (and cell (dsh-protocol-subagent-cell-value cell)))
         (state (gethash session-id dsh-emacs--subagent-catalogs))
         (expanded (member session-id dsh-emacs-session--expanded-subagents))
         (status (dsh-emacs-session--compute-status
                  session-id running (unless child catalog)))
         (pin-p (and (not shortcut) (not child)
                     (memq dsh-emacs-session-pin-display '(both workspace))
                     dsh-emacs--pinned-sessions
                     (gethash session-id dsh-emacs--pinned-sessions)))
         ;; Graphic/theme state of the pin is part of the row's display
         ;; inputs; resolving it allocates no image.
         (pin-graphic (and pin-p (display-graphic-p)
                           (image-type-available-p 'svg)))
         (pin-foreground (and pin-graphic
                              (face-foreground 'dsh-emacs-muted-face nil t)))
         ;; Format fields: the display title is the auto-generated summary
         ;; (`values.title') like dsh web; blank sessions show "New Session".
         (approval-str
          (when (cl-some (lambda (frame)
                           (equal session-id (plist-get frame :session-id)))
                         (bound-and-true-p dsh-emacs--approval-queue))
            (propertize "[Approval] " 'face 'dsh-emacs-status-pending-face
                        'help-echo "Tool permission requested in chat")))
         (workspace-str
          (when (and shortcut dsh-emacs-session-recents-show-workspace)
            (propertize (format "[%s] " (or workspace-title "Ungrouped"))
                        'face 'dsh-emacs-muted-face)))
         (title-body
          (propertize (if child (dsh-emacs-subagent--label (cdr child))
                        (dsh-emacs-session--display-title session))
                      'face 'dsh-emacs-session-title-face))
         (detail (if child
                     (let ((mode (dsh-emacs-subagent--display-mode
                                  (dsh-protocol-subagent-address-mode
                                   (dsh-emacs-subagent-address
                                    (car child) (cdr child))))))
                       (concat
                        (propertize activity
                                    'face (dsh-emacs-subagent--activity-face
                                           activity))
                        (when mode
                          (concat
                           (propertize " · " 'face 'dsh-emacs-muted-face)
                           (propertize mode 'face 'dsh-emacs-muted-face)))))
                   (dsh-emacs-session--compact-time updated-at)))

         (disclosure (cond ((and catalog expanded) "▾ ")
                           (catalog "▸ ")
                           (t "  ")))
         ;; Copy strings: projection updates may mutate the same title object.
         ;; Recompute detail first so an unchanged timestamp can age into a
         ;; new relative-time bucket.  Metadata is attached afresh below.
         ;; The pushpin's image object is not an input: its graphic/theme key
         ;; is, and the image is built only when the row itself is rebuilt.
         (inputs (list (or indent 0) disclosure status
                       approval-str (copy-sequence workspace-str)
                       (copy-sequence title-body)
                       (and pin-p (cons pin-graphic pin-foreground))
                       (and detail (copy-sequence detail))))
         ;; indent + disclosure + dot/separator + title + gap.  :align-to
         ;; keeps the time column stable with proportional and CJK fonts.
         (row (if (and cached (equal-including-properties inputs (car cached)))
                  (cdr cached)
                (let ((title-str
                       (concat approval-str
                               (dsh-emacs-session--pin-prefix
                                pin-p pin-graphic pin-foreground)
                               workspace-str title-body)))
                  (concat
                   (make-string (or indent 0) ?\s) disclosure
                   (dsh-emacs-session--status-dot status) " "
                   ;; Reconciliation and live edits address one physical
                   ;; line per session.  Only normalize the display copy.
                   (dsh-emacs-session--pad-right
                    (subst-char-in-string ?\n ?\s title-str t)
                    dsh-emacs-session--title-width)
                   (propertize " " 'display
                               `(space :align-to
                                       ,(+ (or indent 0)
                                           dsh-emacs-session--time-column)))
                   (if child (or detail "")
                     (propertize (or detail "") 'face 'dsh-emacs-muted-face)))))))
    (when dsh-emacs-session--row-cache
      (puthash cache-id (cons inputs row) dsh-emacs-session--row-cache))

    ;; Insert row with text properties for selection and (optionally) the
    ;; containing workspace
    (let ((start (point)))
      (insert row)
      (put-text-property start (point) 'dsh-emacs-session session)
      (put-text-property start (point) 'dsh-emacs-session-id session-id)
      (put-text-property start (point) 'dsh-emacs-row-id session-id)
      (when child
        (put-text-property start (point) 'dsh-emacs-subagent child))
      (when workspace-id
        (put-text-property start (point) 'dsh-emacs-workspace-id workspace-id)
        (put-text-property start (point)
                           'dsh-emacs-workspace-title workspace-title))
      (insert "\n"))
    ;; Only the current child's automatic reveal may wait for an unknown
    ;; ancestor catalog.  An empty catalog never adds a placeholder row.
    (when (and (not row-only) expanded
               (or catalog (and dsh-emacs-session--auto-jump-session
                                (member session-id
                                        (dsh-emacs-session--ancestors
                                         dsh-emacs-session--auto-jump-session)))))
      (let ((notice
             (cond
              ((eq (plist-get state :state) 'loading) "Loading subagents…")
              ((eq (plist-get state :state) 'error)
               "Cannot load subagents")
              ((or (null cell) (not (dsh-protocol-subagent-cell-present cell)))
               "Subagent catalog unavailable"))))
        (when notice
          (insert (propertize
                   (concat (make-string (+ (or indent 0) 2) ?\s) notice)
                   'face 'dsh-emacs-muted-face
                   'help-echo (when (plist-get state :error)
                                (format "%S" (plist-get state :error)))
                   'dsh-emacs-row-id (list 'subagents session-id))
                  "\n")))
      (dolist (entry catalog)
        (dsh-emacs-session--render-session
         (dsh-emacs--chat-session-item (dsh-protocol-subagent-entry-id entry))
         (+ (or indent 0) 2) workspace-id workspace-title
         (cons session-id entry))))))

;;; ---------------------------------------------------------------------------
;;; Helpers
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-session--compact-time (timestamp)
  "Format TIMESTAMP as compact relative time (e.g., 'now', '5m', '3h', '2d').
Accept both numeric and string timestamps in seconds or milliseconds."
  (when timestamp
    (let* ((now (float-time))
           (raw (if (numberp timestamp)
                    timestamp
                  (string-to-number timestamp)))
           ;; The API uses Unix milliseconds; accept seconds as well for
           ;; compatibility with older session data.
           (last (if (> raw 10000000000)
                     (/ raw 1000.0)
                   raw))
           (diff (- now last)))
      (cond
       ((< diff 60) "now")
       ((< diff 3600) (format "%dm" (/ diff 60)))
       ((< diff 86400) (format "%dh" (/ diff 3600)))
       ((< diff (* 30 86400)) (format "%dd" (/ diff 86400)))
       ((< diff (* 365 86400)) (format "%dmo" (/ diff (* 30 86400))))
       (t (format "%dy" (/ diff (* 365 86400))))))))

(defun dsh-emacs-session--pad-right (str width)
  "Pad STR to WIDTH display columns with trailing spaces.
WIDTH is measured in display columns (`string-width'): wide characters
(CJK, emoji) count 2, so the session list's time column stays aligned
for both ASCII and Chinese titles.  Over-wide strings are truncated to
WIDTH display columns without splitting a wide character."
  (let ((w (string-width str)))
    (if (<= w width)
        (concat str (make-string (- width w) ?\s))
      (truncate-string-to-width str width))))

(defun dsh-emacs-session--compute-status (id running &optional catalog)
  "Return ID's display status, with activity taking priority over reminders.
Top-level rows include running direct children in CATALOG alongside
the session's own RUNNING flag."
  (let ((record (and dsh-emacs-events--readings
                     (gethash id dsh-emacs-events--readings))))
    (cond
     ((or running
          (and catalog dsh-emacs--subagent-host-live
               (> (dsh-emacs-subagent--running-count catalog) 0)))
      'running)
     ((and record
           (or (dsh-protocol-reading-manual record)
               (> (dsh-protocol-reading-completed record)
                  (dsh-protocol-reading-read record))))
      (if (dsh-protocol-reading-failed record) 'failed 'unread))
     (t 'idle))))

(defun dsh-emacs-session--mark (id action &optional turn)
  "Request ACTION on ID through TURN.  The reading stream owns the result."
  (dsh-emacs--rpc-async
   "sessionStatus/mark" (dsh-protocol-reading-request id action turn)
   (lambda (ok value)
     (unless ok
       (message "Could not update reading status: %s"
                (dsh-emacs-rpc-error-text value))))))

(defun dsh-emacs-session-toggle-pin ()
  "Pin or unpin the root session at point across clients."
  (interactive)
  (let ((id (dsh-emacs-session-id-at-point)))
    (when (or (null id) (get-text-property (point) 'dsh-emacs-subagent))
      (user-error "Select a top-level session to pin or unpin"))
    (unless (dsh-emacs-events--host-baselines-ready-p)
      (user-error "Workspace pin state is unavailable"))
    ;; Only workspace/follow writes the cache.  An HTTP reply may arrive
    ;; after a newer change from another client.
    (let ((pinned (gethash id dsh-emacs--pinned-sessions)))
      (dsh-emacs--rpc-async
       (if pinned "workspace/unpinSession" "workspace/pinSession")
       (dsh-protocol-workspace-pin-session-request id)
       (lambda (ok value)
         (if ok
             (message (if pinned "Session unpinned" "Session pinned"))
           (message "Could not update pin: %s" (dsh-emacs-rpc-error-text value))))))))

(defun dsh-emacs-session-toggle-unread ()
  "Toggle the reading reminder for the session at point."
  (interactive)
  (unless dsh-emacs-events--readings
    (user-error "Session reading status is unavailable"))
  (when-let* ((child (get-text-property (point) 'dsh-emacs-subagent))
              ((equal (dsh-protocol-subagent-entry-mode (cdr child)) "external")))
    (user-error "External subagents have no local reading status"))
  (let* ((id (or (dsh-emacs-session-id-at-point)
                 (user-error "No session at point")))
         (record (gethash id dsh-emacs-events--readings)))
    ;; Even a running session may have a reminder for its previous turn.
    (if (eq (dsh-emacs-session--compute-status id nil) 'idle)
        (dsh-emacs-session--mark id 'unread)
      (dsh-emacs-session--mark id 'read (dsh-protocol-reading-completed record)))))

(defun dsh-emacs-session--git-branch (cwd)
  "Get current git branch in CWD, or nil."
  (when (and cwd (file-directory-p cwd))
    (with-temp-buffer
      (let ((default-directory cwd))
        (when (= 0 (call-process "git" nil t nil "rev-parse" "--abbrev-ref" "HEAD"))
          (string-trim (buffer-string)))))))

(defun dsh-emacs-session--status-dot (status)
  "Return a colored dot for STATUS.
See `dsh-emacs-session--compute-status' for reminder precedence."
  (pcase status
    ('running (propertize "●" 'face 'dsh-emacs-status-running-face))
    ('unread (propertize "●" 'face 'dsh-emacs-status-unread-face
                         'help-echo "Unread"))
    ('failed (propertize "●" 'face 'dsh-emacs-error-face
                         'help-echo "Unread failure"))
    (_        (propertize "●" 'face 'dsh-emacs-status-idle-face))))

;;; ---------------------------------------------------------------------------
;;; Interactive commands
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-session-at-point ()
  "Get session at point, or nil."
  (get-text-property (point) 'dsh-emacs-session))

(defun dsh-emacs-session-id-at-point ()
  "Get session ID at point, or nil."
  (get-text-property (point) 'dsh-emacs-session-id))

(defun dsh-emacs-open-session-at-point ()
  "Open the session at point, or toggle a group header."
  (interactive)
  (let ((session-id (dsh-emacs-session-id-at-point))
        (child (get-text-property (point) 'dsh-emacs-subagent))
        (group-id (get-text-property
                   (point) 'dsh-emacs-workspace-group-id)))
    (cond
     (child
      (dsh-emacs-open-subagent (car child) (cdr child)))
     (session-id
      (dsh-emacs-open-session session-id)
      (message "Opened session %s" session-id))
     (group-id
      (dsh-emacs-session-toggle-workspace))
     (t
      (user-error "No session or workspace at point")))))

(defun dsh-emacs-rename-session-at-point ()
  "Rename session at point."
  (interactive)
  (when (get-text-property (point) 'dsh-emacs-subagent)
    (user-error "Subagent sessions cannot be renamed"))
  (dsh-emacs-server-ensure)
  (let* ((session-id (dsh-emacs-session-id-at-point))
         (session (dsh-emacs-session-at-point))
         (current-title (and session (dsh-protocol-session-title-value session)))
         (new-title (read-string "New title: " (or current-title ""))))
    (when session-id
      (dsh-emacs-rename-session session-id new-title))))

(defun dsh-emacs-archive-session-at-point ()
  "Archive session at point (remove it from its workspace view)."
  (interactive)
  (when (get-text-property (point) 'dsh-emacs-subagent)
    (user-error "Subagent sessions cannot be archived separately"))
  (dsh-emacs-server-ensure)
  (let ((session-id (dsh-emacs-session-id-at-point)))
    (if session-id
        (when (yes-or-no-p (format "Archive session %s? " session-id))
          (dsh-emacs-archive-session session-id))
      (user-error "No session at point"))))

(defun dsh-emacs-workspace-id-at-point ()
  "Get workspace ID at point, or nil."
  (get-text-property (point) 'dsh-emacs-workspace-id))

(defun dsh-emacs-workspace-title-at-point ()
  "Get workspace title at point, or nil."
  (get-text-property (point) 'dsh-emacs-workspace-title))

(defun dsh-emacs-session--workspace-info-text (workspace)
  "Return readable directory and identity details for WORKSPACE."
  (let* ((title (or (dsh-protocol-workspace-title workspace)
                    (dsh-emacs-session--workspace-basename
                     (dsh-protocol-workspace-path workspace))))
         (environment (dsh-emacs--workspace-environment workspace))
         (resources (and environment
                         (dsh-protocol-environment-resources environment))))
    (concat
     (format "%s\n\n" title)
     (format "Workspace ID: %s\n"
             (dsh-protocol-workspace-workspace-id workspace))
     (if environment
         (concat
          (format "Environment ID: %s\n"
                  (dsh-protocol-environment-environment-id environment))
          (format "Main directory: %s\n\n"
                  (dsh-protocol-workspace-path workspace))
          "Directories:\n"
          (mapconcat
           (lambda (resource)
             (let ((kind (dsh-protocol-environment-resource-kind resource))
                   (path (dsh-protocol-environment-resource-path resource)))
               (format "%s %-7s %s%s\n"
                       (if (eq resource (car resources)) "*" " ")
                       (or kind "unknown") path
                       (if (eq resource (car resources)) " (main)" ""))))
           resources ""))
       (format "Directory: %s\n\nNo environment metadata is loaded.\n"
               (dsh-protocol-workspace-path workspace))))))

(defun dsh-emacs-describe-workspace (&optional workspace-id)
  "Display WORKSPACE-ID's identity and all cached directories.
Interactively use the workspace at point or owning the current chat; otherwise
prompt among the loaded workspaces.  Uses cached follow data without an RPC."
  (interactive
   (list (dsh-emacs-session--workspace-id-for-command "Describe workspace: ")))
  (let ((workspace (and workspace-id (dsh-emacs--workspace-by-id workspace-id))))
    (unless workspace
      (user-error "Workspace is not loaded: %s" workspace-id))
    (with-help-window (help-buffer)
      (princ (dsh-emacs-session--workspace-info-text workspace)))
    workspace-id))

(defun dsh-emacs-session--read-workspace-folders (workspace resources)
  "Choose one folder edit for WORKSPACE without mutating RESOURCES.
Return (REPLACEMENT FOLDER-TO-CHECK), or nil for no change."
  (let* ((main (car resources))
         (others (cdr resources))
         (paths (mapcar #'dsh-protocol-environment-resource-path resources))
         (prompt (format "Edit %s folders (%d, main: %s): "
                         (or (dsh-protocol-workspace-title workspace)
                             (dsh-protocol-workspace-workspace-id workspace))
                         (length paths)
                         (dsh-emacs-session--workspace-basename (car paths)))))
    (cl-labels
        ((pick (label candidates)
           (let ((path (completing-read label candidates nil t)))
             (or (cl-find path resources :test #'equal
                          :key #'dsh-protocol-environment-resource-path)
                 (user-error "No folder selected")))))
      (pcase (completing-read prompt
                              '("Add folder" "Make main folder" "Remove folder")
                              nil t)
        ("Add folder"
         ;; Only the Host can resolve aliases on its filesystem.
         (let ((path (directory-file-name
                      (read-directory-name "Add workspace folder: " nil nil t))))
           (if (member path paths)
               (progn (message "Folder is already listed") nil)
             (let ((added (dsh-protocol-environment-resource "dir" path)))
               (list (append resources (list added)) added)))))
        ("Make main folder"
         (if (null others)
             (progn (message "Already the only folder") nil)
           (let ((picked (pick "Make main folder: " (cdr paths))))
             (list (cons picked (remq picked resources)) picked))))
        ("Remove folder"
         (if (null others)
             (progn (message "A workspace needs at least one folder") nil)
           (let ((removed (pick "Remove folder: " paths)))
             (if (not (eq removed main))
                 (list (remq removed resources) nil)
               (let ((next (if (cdr others)
                               (pick "New main folder: " (cdr paths))
                             (car others))))
                 (list (cons next (remq next others)) next))))))))))

(defun dsh-emacs-session--environment-current-p (workspace-id environment-id
                                                              updated-at)
  "Whether WORKSPACE-ID still has ENVIRONMENT-ID at UPDATED-AT in cache."
  (let* ((workspace (dsh-emacs--workspace-by-id workspace-id))
         (environment (dsh-emacs--environment-by-id environment-id)))
    (and workspace environment
         (equal (dsh-protocol-workspace-default-environment-id workspace)
                environment-id)
         (equal (dsh-protocol-environment-updated-at environment) updated-at))))

(defun dsh-emacs-edit-workspace-folders (&optional workspace-id)
  "Add, promote or remove a folder in WORKSPACE-ID's default environment.
Use the workspace at point or in the current chat, or prompt for one.
Check a new folder or new main folder with the Host before submitting
the full replacement.  Existing chats keep their working directories."
  (interactive
   (list (dsh-emacs-session--workspace-id-for-command "Edit workspace folders: ")))
  (dsh-emacs-server-ensure)
  (let* ((workspace (and workspace-id (dsh-emacs--workspace-by-id workspace-id)))
         (environment (dsh-emacs--workspace-environment workspace))
         (original (and environment (dsh-protocol-environment-resources environment))))
    (unless workspace
      (user-error "Workspace is not loaded: %s" workspace-id))
    (unless environment
      (user-error "Workspace environment metadata is not loaded"))
    (unless (and original
                 (cl-loop for resource in original
                          for path = (dsh-protocol-environment-resource-path resource)
                          always (and (equal (dsh-protocol-environment-resource-kind
                                              resource) "dir")
                                      (stringp path) (not (string-empty-p path)))))
      (user-error "Only directory environments can be edited"))
    (pcase-let* ((id (dsh-protocol-environment-environment-id environment))
                 (version (dsh-protocol-environment-updated-at environment))
                 (`(,revised ,check)
                  (dsh-emacs-session--read-workspace-folders workspace original)))
      (cl-labels
          ((submit ()
             (dsh-emacs--rpc-async
              "workspace/updateEnvironment"
              (dsh-protocol-workspace-update-environment-request id revised)
              (lambda (ok value)
                ;; Only workspace/follow owns the cache.  This reply can
                ;; arrive after a newer edit or removal on another client.
                (cond
                 ((not ok)
                  (message "Failed to update workspace folders: %s"
                           (dsh-emacs-rpc-error-text value)))
                 ((dsh-protocol-environment-result-environment
                   (dsh-protocol-environment-result--from-alist value))
                  (message "Workspace folders updated"))
                 (t (message "workspace/updateEnvironment returned no environment")))))))
        (when revised
          (unless (dsh-emacs-session--environment-current-p workspace-id id version)
            (user-error "Workspace folders changed while editing; try again"))
          (if (not check)
              (submit)
            (dsh-emacs--rpc-async
             "workspace/checkResources"
             (dsh-protocol-workspace-check-resources-request (list check))
             (lambda (ok value)
               (cond
                ((not ok)
                 (message "Failed to check workspace folders: %s"
                          (dsh-emacs-rpc-error-text value)))
                ((dsh-protocol-environment-check-unavailable
                  (dsh-protocol-environment-check--from-alist value))
                 (message "Workspace folders not updated; unavailable: %s"
                          (dsh-protocol-environment-resource-path check)))
                ((not (dsh-emacs-session--environment-current-p workspace-id id version))
                 (message "Workspace folders changed while editing; not updated"))
                (t (submit)))))))))))

(defun dsh-emacs-delete-workspace-at-point ()
  "Remove workspace registration at point (directory and logs are kept)."
  (interactive)
  (dsh-emacs-server-ensure)
  (let ((workspace-id (dsh-emacs-workspace-id-at-point)))
    (if workspace-id
        (when (yes-or-no-p "Remove this workspace? (Sessions become ungrouped) ")
          (dsh-emacs-delete-workspace workspace-id))
      (user-error "Not on a workspace header"))))

(defun dsh-emacs-rename-workspace-at-point ()
  "Rename workspace at point."
  (interactive)
  (dsh-emacs-server-ensure)
  (let* ((workspace-id (dsh-emacs-workspace-id-at-point))
         (current-title (dsh-emacs-workspace-title-at-point))
         (new-title (read-string "New workspace title: " (or current-title ""))))
    (when workspace-id
      (dsh-emacs-rename-workspace workspace-id new-title))))

(defun dsh-emacs-move-workspace-at-point ()
  "Move the workspace under point to another position in the list.
Prompts for the workspace to insert BEFORE (or append to the end), then
calls `workspace/insertBefore' — dsh web's drag-to-reorder persisted via
RPC rather than by mouse."
  (interactive)
  (dsh-emacs-server-ensure)
  (let ((workspace-id (dsh-emacs-workspace-id-at-point))
        (workspace-title (dsh-emacs-workspace-title-at-point)))
    (if (null workspace-id)
        (user-error "Not on a workspace header")
      (let* ((current (format "%s (%s)" workspace-title workspace-id))
             (candidates
              (append
               (cl-loop for ws in dsh-emacs--workspaces
                        for id = (dsh-protocol-workspace-workspace-id ws)
                        unless (equal id workspace-id)
                        collect (cons (format "%s (%s)"
                                              (or (dsh-protocol-workspace-title ws)
                                                  (dsh-emacs-session--workspace-basename
                                                   (dsh-protocol-workspace-path ws)))
                                              id)
                                      id))
               (list (cons ".. (move to end)" :end))))
             (choice (completing-read
                      (format "Move %s before: " (or workspace-title current))
                      candidates nil t))
             (before (cdr (assoc choice candidates))))
        (dsh-emacs-move-workspace
         workspace-id
         (and (not (eq before :end)) before))))))

(defun dsh-emacs-session-show-info ()
  "Show detailed info for session at point in minibuffer.
The base line (status, title, cwd, time, preset, kind) shows immediately;
when the session row carries a `modelSelection' projection the last-used
model is appended to the message (no extra RPC — the projection rides the
session list and the follow/control projection frames)."
  (interactive)
  (dsh-emacs-server-ensure)
  (let* ((session (dsh-emacs-session-at-point))
         (session-id (dsh-emacs-session-id-at-point))
         (child (get-text-property (point) 'dsh-emacs-subagent)))
    (cond
     (child
      (message "%s [%s]%s"
               (dsh-emacs-subagent--label (cdr child)) session-id
               (dsh-emacs-subagent--annotation (car child) (cdr child))))
     ((not session) (user-error "No session at point"))
     (t
      (let* ((cwd (or (dsh-protocol-session-cwd session) ""))
             (running (dsh-protocol-session-running session))
             (updated-at (dsh-protocol-session-updated-at session))
             (title (dsh-protocol-session-title-value session))
             (preset (or (dsh-protocol-session-agent-preset session) ""))
             (status (dsh-emacs-session--compute-status
                      session-id running
                      (dsh-emacs-subagent--value session-id 'catalog)))
             (time-str (dsh-emacs-session--compact-time updated-at))
             (cwd-short (dsh-emacs-session--shorten-cwd cwd))
             (branch (dsh-emacs-session--git-branch cwd))
             (kind (cond ((dsh-protocol-session-origin session))
                         ((dsh-protocol-session-parent-session-id session)
                          "child(fork)")
                         (t "root")))
             (info (format "%s %s | %s | %s%s | %s | [%s]"
                           (pcase status
                             ('running "⟳")
                             ('unread "Unread")
                             ('failed "Unread failure")
                             (_ "·"))
                           (or title "Untitled")
                           cwd-short
                           (or time-str "")
                           (if branch (format " (%s)" branch) "")
                           (if preset preset session-id)
                           kind)))
        (message "%s" info)
        (when-let* ((selection (dsh-protocol-session-model-selection session))
                    (sel (dsh-protocol--struct
                          #'dsh-protocol-model-selection-p
                          #'dsh-protocol-model-selection--from-alist selection))
                    (model (dsh-protocol-model-selection-model sel)))
          (message "%s | Model: %s (%s)" info model
                   (or (dsh-protocol-model-selection-provider sel) ""))))))))
(defun dsh-emacs-session--shorten-cwd (cwd)
  "Shorten CWD path for display."
  (let ((home (expand-file-name "~")))
    (if (string-prefix-p home cwd)
        (concat "~" (substring cwd (length home)))
      ;; Otherwise show last 2 components
      (let ((parts (split-string cwd "/")))
        (if (> (length parts) 2)
            (concat "../" (car (last parts 2)) "/" (car (last parts)))
          cwd)))))

(defun dsh-emacs-session-debug-ungrouped ()
  "Show every ungrouped session's id / kind / parent for dsh-web comparison.
Ungrouped sessions have no workspace and are not archived.  Show the
origin when present, otherwise `child' for older forks with a parent
and `root' for other sessions.  Blank rows are marked B.  Web hides blank
rows except the currently-open session."
  (interactive)
  (let ((ws-sessions (make-hash-table :test 'equal))
        (shown 0))
    (dolist (ws dsh-emacs--workspaces)
      (dolist (sid (dsh-protocol-workspace-session-ids ws))
        (puthash sid t ws-sessions)))
    (dolist (session dsh-emacs--sessions)
      (let* ((sid (or (dsh-protocol-session-session-id session) ""))
             (claimed (gethash sid ws-sessions))
             (archived (and dsh-emacs--archived-sessions
                            (gethash sid dsh-emacs--archived-sessions)))
             (blank (dsh-protocol-session-blank session))
             (kind (cond ((dsh-protocol-session-origin session))
                         ((dsh-protocol-session-parent-session-id session) "child")
                         (t "root"))))
        (unless (or claimed archived)
          (setq shown (1+ shown))
          (message "  %-40s %-8s %s parent=%s title=%s"
                   sid kind
                   (if blank "B" " ")
                   (or (dsh-protocol-session-parent-session-id session) "-")
                   (or (dsh-protocol-session-title-value session) "Untitled")))))
    (message "Ungrouped: %d session(s), dsh web keeps the non-blank ones" shown)))

(provide 'dsh-emacs-session)

;;; dsh-emacs-session.el ends here
