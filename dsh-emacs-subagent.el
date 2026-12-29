;;; dsh-emacs-subagent.el --- Subagent discovery and navigation -*- lexical-binding: t; -*-

;; Copyright (C) 2026
;; Author: dsh-emacs contributors
;; Version: 0.9.1
;; Package-Requires: ((emacs "28.1"))
;; License: GPL-3.0-or-later

;;; Commentary:
;; Durable catalogs and sequenced projections share the host control stream.
;; Session summaries supply live activity and Agent availability independently.

;;; Code:
(require 'cl-lib)
(require 'color)
(require 'dsh-emacs-protocol)
(require 'dsh-emacs-directory)
(require 'dsh-emacs-server)
(require 'dsh-emacs-ui)
;; Icon playback uses the mode-line animation facade, which is optional:
;; without a backend the icon keeps its static tint.

(defvar dsh-emacs--host-refresh-depth)
(defvar dsh-emacs--chat-buffers)
(defvar dsh-emacs--buffer-subagent)
(defvar dsh-emacs--event-ready)
(defvar dsh-emacs--sessions-buffer)
(declare-function dsh-emacs-events--host-repaint "dsh-emacs-events"
                  (&optional coalesce ids))
(declare-function dsh-emacs-modeline-animation-available-p "dsh-emacs-modeline" ())
(declare-function dsh-emacs-modeline-animation-clip "dsh-emacs-modeline" (duration renderer))
(declare-function dsh-emacs-modeline-animation-playing-p "dsh-emacs-modeline" (slot))
(declare-function dsh-emacs-modeline-animation-play "dsh-emacs-modeline" (slot clip))
(declare-function dsh-emacs-modeline-animation-stop "dsh-emacs-modeline" (slot))
(declare-function dsh-emacs-modeline-animation-text "dsh-emacs-modeline" (slot))
(declare-function dsh-emacs-modeline-set-subagent-activity "dsh-emacs-modeline" (active))
(declare-function dsh-emacs-render--svg-color "dsh-emacs-render"
                  (foreground &optional fallback))
(declare-function dsh-emacs--subagent-input-update "dsh-emacs" ())
(declare-function dsh-emacs-open-subagent "dsh-emacs" (parent entry &optional other-window))
(declare-function dsh-emacs-open-session "dsh-emacs" (session-id &optional address other-window))
(declare-function nerd-icons-mdicon "nerd-icons" (icon-name &rest args))
(defvar nerd-icons-font-family)

(defvar dsh-emacs--subagent-catalogs (make-hash-table :test #'equal)
  "Session id to projection cells and cold read state.")
(defvar dsh-emacs--subagent-generation 0)
(defvar dsh-emacs--subagent-host-live nil)

(defconst dsh-emacs-subagent--icon-frame-count 12
  "Frames in one running-subagent icon pulse.")

(defconst dsh-emacs-subagent--pulse-duration 1.2
  "Seconds of one running-subagent icon pulse cycle.")

(defconst dsh-emacs-subagent--animation-slot 'dsh-subagents
  "Animation slot that drives the subagent icon pulse.
`dsh-emacs-subagent-animation-text' returns the playing frame and the plain
indicator is rendered otherwise, so playback state never leaks into the text.")

(defvar dsh-emacs-subagent--icon-frames nil
  "Last (BASE . ACCENT) color pair and the icon pulse frames built for it.
Rebuilt when a theme changes either face's foreground.")

(defconst dsh-emacs-subagent--icon-cache-limit 16
  "Maximum static subagent icons retained by `dsh-emacs-subagent--icon-cache'.")

(defvar dsh-emacs-subagent--icon-cache nil
  "Alist of static icon colors to cached display strings.
The pulse frames keep their own cache; this one holds the idle/static icon so
a redraw with no animation reuses its image instead of rebuilding the SVG.")

(defvar dsh-emacs-subagent--nerd-icon-cache nil
  "Alist of display capabilities to cached Nerd Font fallback glyphs.
Probing the font with `find-font' or `char-displayable-p' on every redraw is
avoidable: the availability result and glyph only depend on whether the frame
is graphical and which font family `nerd-icons' names.")

(defun dsh-emacs-subagent--cell (id key)
  "Return ID's decoded cell for KEY."
  (alist-get key (plist-get (gethash id dsh-emacs--subagent-catalogs) :cells)))

(defun dsh-emacs-subagent--value (id key)
  "Return ID's projection value for KEY."
  (let ((cell (dsh-emacs-subagent--cell id key)))
    (and cell (dsh-protocol-subagent-cell-value cell))))

(defun dsh-emacs-subagent-apply (id cells &optional notify)
  "Apply decoded CELLS for ID, rejecting older watermarks independently.
Return non-nil when stored cells or read state change.  Notify views
only when affected, or when NOTIFY marks a completed cold read."
  (let* ((state (gethash id dsh-emacs--subagent-catalogs))
         (stored (plist-get state :cells))
         changed identity-changed old-activity)
    (dolist (cell cells)
      (let* ((key (dsh-protocol-subagent-cell-key cell))
             (old (alist-get key stored)))
        (when (or (null old)
                  (> (dsh-protocol-subagent-cell-seq cell)
                     (dsh-protocol-subagent-cell-seq old)))
          ;; Usage and elapsed time are read on demand.  Timing can also
          ;; change the child row's activity unless running takes priority.
          ;; Capture it before updating the shared alist in place.
          (pcase key
            ('catalog (setq notify t))
            ('identity (setq identity-changed t))
            ('timing
             (unless (or notify identity-changed old-activity)
               (setq old-activity (dsh-emacs-subagent--activity id)))))
          (setf (alist-get key stored) cell)
          (setq changed t))))
    (setq state (plist-put state :cells stored))
    (when (and (null (plist-get state :request))
               (not (eq (plist-get state :state) 'ready))
               (let ((catalog (alist-get 'catalog stored)))
                 (and catalog (dsh-protocol-subagent-cell-present catalog))))
      (setq state (plist-put state :state 'ready)
            notify t))
    (puthash id state dsh-emacs--subagent-catalogs)
    (cond
     (notify (dsh-emacs-subagent--changed))
     (identity-changed (dsh-emacs-subagent--changed id))
     ((and old-activity
           (not (equal old-activity (dsh-emacs-subagent--activity id))))
      ;; The chat mode line only counts running children.
      (dsh-emacs-subagent--changed id 'row-only)))
    (or changed notify)))

(defun dsh-emacs-subagent-refresh (&optional id)
  "Refresh cold projections for ID, defaulting to the current conversation."
  (interactive)
  (unless id
    (setq id (dsh-emacs--active-session-id))
    (dsh-emacs-subagent--refresh-summaries))
  (unless id (user-error "No conversation is open"))
  (let ((state (gethash id dsh-emacs--subagent-catalogs)))
    (unless (plist-get state :request)
      (let ((token (cons dsh-emacs--subagent-generation nil)))
        (setq state (plist-put state :request token)
              state (plist-put state :state 'loading))
        (puthash id state dsh-emacs--subagent-catalogs)
        (dsh-emacs-subagent--changed)
        (with-current-buffer (get-buffer-create " *dsh-subagent-state*")
          (dsh-emacs--rpc-cache-read
           "session/projections"
           (dsh-protocol-subagent-projections-request id)
           (lambda (ok value _abandoned)
             (let ((current (gethash id dsh-emacs--subagent-catalogs)))
               (when (and (= (car token) dsh-emacs--subagent-generation)
                          (eq token (plist-get current :request)))
                 ;; Decode before marking ready: migration hints have no
                 ;; sequence cut and must never enter the projection store.
                 (when (and ok value)
                   (condition-case err
                       (setq value (dsh-protocol-subagent-baseline--from-alist value))
                     (error (setq ok nil value (error-message-string err)))))
                 (setq current (plist-put current :request nil)
                       current (plist-put current :state (if (and ok value) 'ready 'error))
                       current (plist-put current :error (unless (and ok value) value)))
                 (puthash id current dsh-emacs--subagent-catalogs)
                 ;; Clear the loading notice even if only metrics advanced
                 ;; or live updates already superseded the whole response.
                 (if (and ok value)
                     (dsh-emacs-subagent-apply id value t)
                   (dsh-emacs-subagent--changed)))))))))))

(defun dsh-emacs-subagent-summary-changed (id &optional status-only)
  "Record a fresh live summary or removal of ID.
STATUS-ONLY means only the running flag changed, not Agent availability."
  (when-let* ((changes dsh-emacs--subagent-summary-request))
    (unless (and status-only (gethash id changes))
      (puthash id (if status-only 'status 'replaced) changes)))
  ;; The session event already owns the list repaint.
  (dsh-emacs-subagent--sync-chats (and status-only id)))

(defun dsh-emacs-subagent--refresh-summaries ()
  "Refresh parent availability while the core stream is connected."
  (when (and dsh-emacs--subagent-host-live
             ;; An outstanding directory request already covers all parents.
             (zerop dsh-emacs--host-refresh-depth)
             (null dsh-emacs--subagent-summary-request))
    (let ((changes (make-hash-table :test #'equal)))
      (setq dsh-emacs--subagent-summary-request changes)
      (with-current-buffer (get-buffer-create " *dsh-subagent-state*")
        (dsh-emacs--rpc-cache-read
         "session/list" (dsh-protocol-session-list-request)
         (lambda (ok value _abandoned)
           (when (eq changes dsh-emacs--subagent-summary-request)
             (setq dsh-emacs--subagent-summary-request nil)
             (if (not ok)
                 (message "Subagent parent availability refresh failed: %s"
                          (dsh-emacs-rpc-error-text value))
               (dsh-emacs--apply-session-list value changes)
               (dsh-emacs-subagent--changed)))))))))

(defun dsh-emacs-subagent-host-reset (&optional connected)
  "Invalidate old generation requests and availability; CONNECTED starts anew."
  (cl-incf dsh-emacs--subagent-generation)
  (setq dsh-emacs--subagent-host-live connected
        dsh-emacs--subagent-summary-request nil)
  (dolist (session dsh-emacs--sessions)
    (setf (dsh-protocol-session-agent-available session) nil))
  (maphash
   (lambda (id state)
     (when (eq (plist-get state :state) 'loading)
       (puthash id (plist-put (plist-put state :state nil) :request nil)
                dsh-emacs--subagent-catalogs)))
   dsh-emacs--subagent-catalogs)
  (dsh-emacs-subagent--changed)
  ;; A reconnect fetches the stale directory once both baselines arrive.
  (when (and connected (not (eq dsh-emacs--connection-session-status 'stale)))
    (dsh-emacs-subagent--refresh-summaries)))

(defun dsh-emacs-subagent-label (address)
  "Resolve ADDRESS's durable label, with title and id fallbacks."
  (let* ((id (dsh-protocol-subagent-address-child address))
         (identity (dsh-emacs-subagent--value id 'identity))
         (entry (cl-find id (dsh-emacs-subagent--value
                             (dsh-protocol-subagent-address-parent address)
                             'catalog)
                         :test #'equal :key #'dsh-protocol-subagent-entry-id)))
    (or (and identity (dsh-protocol-subagent-identity-label identity))
        (and entry (dsh-protocol-subagent-entry-label entry))
        (dsh-emacs--chat-title id) id)))

(defun dsh-emacs-subagent-address (parent entry)
  "Build ENTRY's address using its direct PARENT, resolving unknown mode."
  (let* ((id (dsh-protocol-subagent-entry-id entry))
         (identity (dsh-emacs-subagent--value id 'identity)))
    (dsh-protocol-subagent-address-create
     parent id (or (and identity (dsh-protocol-subagent-identity-mode identity))
                   (dsh-protocol-subagent-entry-mode entry)))))

(defun dsh-emacs-subagent-input-reason (address)
  "Return why ADDRESS cannot accept input, or nil when it can."
  (cond
   ((not (equal (dsh-protocol-subagent-address-mode address) "continuable"))
    "Read-only subagent execution record")
   ((not dsh-emacs--subagent-host-live) "Root availability pending (disconnected)")
   (t
    ;; Inactive intermediates can be restored.  Only delegation links
    ;; lead to the live root, even if it has its own fork or side source.
    (let ((id (dsh-protocol-subagent-address-parent address))
          (seen (list (dsh-protocol-subagent-address-child address)))
          session available)
      (while (and id (not (member id seen))
                  (setq session (dsh-emacs--chat-session-item id)))
        (push id seen)
        (if (equal (dsh-protocol-session-origin session) "subagent")
            (setq id (dsh-protocol-session-parent-session-id session))
          (setq available (dsh-protocol-session-agent-available session)
                id nil)))
      (pcase available
        ('t nil)
        (:unavailable "Root Agent unavailable")
        (_ "Root availability pending. Run dsh-emacs-subagent-refresh"))))))

(defun dsh-emacs-subagent--child-p ()
  "Whether the current chat is a subagent conversation.
An addressed child chat counts even before its session row is cached; an
unaddressed chat counts when its cached row reports origin `subagent'."
  (or (bound-and-true-p dsh-emacs--buffer-subagent)
      (when-let* ((id (bound-and-true-p dsh-emacs--buffer-session))
                  (session (and id (dsh-emacs--chat-session-item id))))
        (equal (dsh-protocol-session-origin session) "subagent"))))

(defun dsh-emacs-subagent-require (action &optional session-id)
  "Check ACTION against the current child's capabilities or SESSION-ID."
  (let* ((address (bound-and-true-p dsh-emacs--buffer-subagent))
         (session (and session-id (dsh-emacs--chat-session-item session-id))))
    (when (or address (and session
                           (equal (dsh-protocol-session-origin session) "subagent")))
      (pcase action
        ((or 'send 'model)
         (when (and (eq action 'model)
                    (not (and address
                              (equal session-id
                                     (dsh-protocol-subagent-address-child address)))))
           (user-error "Open the subagent conversation to change its model"))
         (when-let* ((reason (and address (dsh-emacs-subagent-input-reason address))))
           (user-error "%s" reason)))
        ('stop
         (unless (and address (equal (dsh-protocol-subagent-address-mode address)
                                     "continuable"))
           (user-error "One-shot subagents cannot be interrupted")))
        (_ (user-error "This command is unavailable in a subagent conversation"))))))

(defun dsh-emacs-subagent--sync-chats (&optional status-id)
  "Update open child composers and chat mode lines after state changes.
When only STATUS-ID's running flag changed, just update the mode line
of a chat whose direct children include STATUS-ID.  Input availability
depends on the root Agent and the child mode, not the running flag."
  (when (boundp 'dsh-emacs--chat-buffers)
    (maphash
     (lambda (id buffer)
       (when (and (buffer-live-p buffer)
                  (or (not status-id)
                      (cl-find status-id (dsh-emacs-subagent--value id 'catalog)
                               :test #'equal :key #'dsh-protocol-subagent-entry-id)))
         (with-current-buffer buffer
           ;; Synchronizing activity already requests a buffer-local repaint.
           (dsh-emacs-subagent--sync-animation)
           (when (and (not status-id) (bound-and-true-p dsh-emacs--buffer-subagent))
             (let ((identity (dsh-emacs-subagent--value
                              dsh-emacs--buffer-session 'identity)))
               (when identity
                 (setf (dsh-protocol-subagent-address-mode dsh-emacs--buffer-subagent)
                       (dsh-protocol-subagent-identity-mode identity))))
             (dsh-emacs--subagent-input-update)))))
     dsh-emacs--chat-buffers)))

(defun dsh-emacs-subagent--changed (&optional id row-only)
  "Refresh chats and the session list, limiting list updates to ID if given.
Skip chat updates for a ROW-ONLY change from idle to completed or back."
  (unless row-only
    (dsh-emacs-subagent--sync-chats))
  (when-let* ((name (bound-and-true-p dsh-emacs--sessions-buffer))
              (buffer (get-buffer name)))
    (with-current-buffer buffer
      (when (derived-mode-p 'dsh-emacs-session-mode)
        (dsh-emacs-events--host-repaint nil (and id (list id)))))))

(defun dsh-emacs-subagent--label (entry)
  "Display label for ENTRY."
  (or (dsh-protocol-subagent-entry-label entry)
      (dsh-protocol-subagent-entry-id entry)))

(defun dsh-emacs-subagent--activity (id)
  "Describe ID without treating a missing summary as idle."
  (let ((session (dsh-emacs--chat-session-item id))
        (timing (dsh-emacs-subagent--value id 'timing)))
    (cond ((and session (dsh-protocol-session-running session)) "running")
          ((and timing (dsh-protocol-subagent-timing-completed timing)) "completed")
          (session "idle")
          (t "unknown"))))

(defun dsh-emacs-subagent--running-count (catalog)
  "Count running children in CATALOG from the live summary index.
Timing only distinguishes non-running states in the session list."
  (cl-loop with index = (dsh-emacs--sessions-index)
           for entry in catalog
           for session = (gethash (dsh-protocol-subagent-entry-id entry) index)
           count (and session (dsh-protocol-session-running session))))

;;; ---------------------------------------------------------------------------
;;; Running-icon pulse
;;; ---------------------------------------------------------------------------
;; The child-count icon is the animation surface: one SVG retinted per frame
;; between the muted mode-line color and the running orange, so nothing moves
;; and no separate spinner widens the segment.  Text and nerd-icons fallbacks
;; stay static; only a display with SVG support can repaint the icon.

(defun dsh-emacs-subagent--icon-svg (color)
  "Return the subagent icon SVG stroked with COLOR."
  (concat
   "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\" "
   "viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"" color "\" "
   "stroke-width=\"1\" stroke-linecap=\"round\" stroke-linejoin=\"round\">"
   "<g transform=\"rotate(90 8 8)\">"
   "<path d=\"M8 3C8 .8 4.7 .7 4.2 2.8C2 2.3 .9 4.4 2.1 6C.2 7 .2 9 2.1 10C.9 11.6 2 13.7 4.2 13.2C4.7 15.3 8 15.2 8 13Z\"/>"
   "<path d=\"M2.1 6C3.4 5.5 4.5 6.1 4.5 7.3M8 5.5h2l1.5-2h1.4M8 8h4.9M8 10.5h2l1.5 2h1.4\"/>"
   "<circle cx=\"14\" cy=\"3.5\" r=\"1.1\"/>"
   "<circle cx=\"14\" cy=\"8\" r=\"1.1\"/>"
   "<circle cx=\"14\" cy=\"12.5\" r=\"1.1\"/></g></svg>"))

(defun dsh-emacs-subagent--icon-image (color)
  "Return the subagent icon stroked with COLOR as a display string."
  (propertize " " 'display
              (create-image (dsh-emacs-subagent--icon-svg color) 'svg t
                            :ascent 'center :height 1.0)))

(defun dsh-emacs-subagent--face-color (face)
  "Return FACE's foreground as #rrggbb, or nil when it has none."
  (dsh-emacs-render--svg-color
   (or (face-foreground face nil t)
       (face-foreground 'default nil t))))

(defun dsh-emacs-subagent--cached-icon-image (color)
  "Return the static subagent icon stroked with COLOR, cached by tint.
The cache is bounded: when full it is cleared before storing a new tint, so
theme changes cannot grow it without bound."
  (or (cdr (assoc color dsh-emacs-subagent--icon-cache))
      (let ((image (dsh-emacs-subagent--icon-image color)))
        (when (>= (length dsh-emacs-subagent--icon-cache)
                  dsh-emacs-subagent--icon-cache-limit)
          (setq dsh-emacs-subagent--icon-cache nil))
        (push (cons color image) dsh-emacs-subagent--icon-cache)
        image)))

(defun dsh-emacs-subagent--nerd-icon-label ()
  "Return the Nerd Font branch glyph for the indicator, or nil.
The availability check (`find-font' on graphical frames, `char-displayable-p'
on terminals) and the glyph are cached per display capability and font family,
so a mode-line redraw does not probe the font system every frame.  Nil is
cached too: without `nerd-icons' or its font the caller keeps the text
fallback without re-running the probe on each redraw."
  (let* ((graphic (display-graphic-p))
         (family (and (boundp 'nerd-icons-font-family)
                      nerd-icons-font-family))
         (key (list graphic family))
         (cached (assoc key dsh-emacs-subagent--nerd-icon-cache)))
    (if cached
        (cdr cached)
      (let ((label
             (when (and (or (featurep 'nerd-icons) (require 'nerd-icons nil t))
                        (if graphic
                            (find-font (font-spec :family nerd-icons-font-family))
                          (char-displayable-p #xf062c)))
               (nerd-icons-mdicon "nf-md-source_branch" :height 1.0 :v-adjust 0
                                  :face 'dsh-emacs-modeline-face))))
        (push (cons (list graphic
                          (and (boundp 'nerd-icons-font-family)
                               nerd-icons-font-family))
                    label)
              dsh-emacs-subagent--nerd-icon-cache)
        label))))

(defun dsh-emacs-subagent--mix-color (from to strength)
  "Return FROM blended toward TO by STRENGTH (0..1); both are #rrggbb."
  (let ((low (color-name-to-rgb from))
        (high (color-name-to-rgb to)))
    (and low high
         (apply #'color-rgb-to-hex
                (append (cl-mapcar (lambda (a b) (+ a (* strength (- b a))))
                                   low high)
                        '(2))))))

(defun dsh-emacs-subagent--pulse-tint (base accent phase)
  "Return the color of BASE blended toward ACCENT at PHASE (0..1).
One cycle fades out to ACCENT and back, so phase 0 and 1 are BASE."
  (dsh-emacs-subagent--mix-color
   base accent
   (/ (- 1 (cos (* 2 float-pi phase))) 2.0)))

(defun dsh-emacs-subagent--icon-images (base accent)
  "Return the pulse frames between BASE and ACCENT, building them once.
One cycle fades out to ACCENT and back, so the first and last frames
match the icon's idle tint.  The child count reuses `--pulse-tint' at the
same phase, so icon and number always agree."
  (unless (equal (cons base accent)
                 (car-safe dsh-emacs-subagent--icon-frames))
    (setq dsh-emacs-subagent--icon-frames
          (cons (cons base accent)
                (vconcat
                 (cl-loop for index below dsh-emacs-subagent--icon-frame-count
                          collect
                          (dsh-emacs-subagent--icon-image
                           (dsh-emacs-subagent--pulse-tint
                            base accent
                            (/ (float index)
                               dsh-emacs-subagent--icon-frame-count))))))))
  (cdr dsh-emacs-subagent--icon-frames))

(defun dsh-emacs-subagent--icon-animation-p ()
  "Whether this display can animate the SVG subagent icon."
  (and (display-graphic-p) (image-type-available-p 'svg)))

(defun dsh-emacs-subagent--stop-animation ()
  "Stop this buffer's mode-line icon pulse."
  (when (dsh-emacs-modeline-animation-playing-p
         dsh-emacs-subagent--animation-slot)
    (dsh-emacs-modeline-animation-stop dsh-emacs-subagent--animation-slot)))

(defun dsh-emacs-subagent-animation-text ()
  "Return the animated subagent segment, or nil when the pulse is not playing.
The mode-line renderer falls back to the static, percent-escaped indicator."
  (dsh-emacs-modeline-animation-text dsh-emacs-subagent--animation-slot))

(defun dsh-emacs-subagent--sync-animation ()
  "Synchronize this buffer's child activity and animated icon pulse.
The whale also requires the chat's own connection, so host updates cannot
restart activity in a detached chat.  Snapshot application calls this even
when the child projection watermarks have not changed.
Playback runs only when the mode-line animation backend is installed, the
host is live, the display can repaint SVG and at least one direct child is
running, so a stale running flag on a disconnected connection stays still.
While it plays the clip re-renders the indicator, so count and title changes
need no restart."
  (let* ((id (and dsh-emacs--subagent-host-live dsh-emacs--buffer-session))
         (pulse (and id (dsh-emacs-modeline-animation-available-p)
                     (dsh-emacs-subagent--icon-animation-p)))
         (catalog (and id (or dsh-emacs--event-ready pulse)
                       (dsh-emacs-subagent--value id 'catalog)))
         (running (and catalog
                       (> (dsh-emacs-subagent--running-count catalog) 0))))
    (dsh-emacs-modeline-set-subagent-activity
     (and dsh-emacs--event-ready running))
    (if (not (and pulse running))
        (dsh-emacs-subagent--stop-animation)
      (unless (dsh-emacs-modeline-animation-playing-p
               dsh-emacs-subagent--animation-slot)
        (dsh-emacs-modeline-animation-play
         dsh-emacs-subagent--animation-slot
         (dsh-emacs-modeline-animation-clip
          dsh-emacs-subagent--pulse-duration
          (lambda (elapsed)
            (dsh-emacs-subagent-indicator
             (/ elapsed dsh-emacs-subagent--pulse-duration)))))))))

(defun dsh-emacs-subagent--status (activity)
  "Return (GLYPH . FACE) marking ACTIVITY in lists and completion rows."
  (pcase activity
    ("running" (cons "●" 'dsh-emacs-status-running-face))
    ("completed" (cons "✓" 'dsh-emacs-muted-face))
    ("idle" (cons "○" 'dsh-emacs-muted-face))
    (_ (cons "?" 'dsh-emacs-muted-face))))

(defun dsh-emacs-subagent--activity-face (activity)
  "Return the face for ACTIVITY in a session-list child row."
  (if (equal activity "running")
      'dsh-emacs-status-running-face
    'dsh-emacs-muted-face))

(defun dsh-emacs-subagent--display-mode (mode)
  "Return MODE when it changes what the child accepts; nil for continuable.
MODE is a protocol string such as `one-shot' or `external'."
  (and (stringp mode) (not (string-empty-p mode))
       (not (equal mode "continuable")) mode))

(defun dsh-emacs-subagent--candidate (entry entries)
  "Return ENTRY's completion candidate within ENTRIES.
Append the full id only when another entry shares the label."
  (let ((label (dsh-emacs-subagent--label entry)))
    (if (> (cl-count label (mapcar #'dsh-emacs-subagent--label entries)
                     :test #'equal)
           1)
        (format "%s [%s]" label
                (dsh-protocol-subagent-entry-id entry))
      label)))

(defun dsh-emacs-subagent--annotation-parts (parent entry activity)
  "Return ENTRY's optional mode and duration for completion.
The mode appears only when the child is not continuable; token totals live
in `dsh-emacs-subagent-describe'.  ACTIVITY selects the live end of the
duration."
  (let* ((mode (dsh-emacs-subagent--display-mode
                (dsh-protocol-subagent-address-mode
                 (dsh-emacs-subagent-address parent entry))))
         (timing (dsh-emacs-subagent--value
                  (dsh-protocol-subagent-entry-id entry) 'timing))
         (duration (when timing
                     (let* ((since (dsh-protocol-subagent-timing-active-since timing))
                            (end (if (and dsh-emacs--subagent-host-live
                                          (equal activity "running"))
                                     (* 1000 (float-time))
                                   (dsh-protocol-subagent-timing-active-through timing))))
                       (format "%.1fs"
                               (/ (+ (dsh-protocol-subagent-timing-settled-ms timing)
                                     (if (and since end)
                                         (max 0 (- end since)) 0))
                                  1000.0))))))
    (append (when mode (list mode))
            (when duration (list duration)))))

(defun dsh-emacs-subagent--annotation (parent entry)
  "Describe ENTRY under PARENT for minibuffer completion."
  (let* ((activity (dsh-emacs-subagent--activity
                    (dsh-protocol-subagent-entry-id entry)))
         (status (dsh-emacs-subagent--status activity))
         (parts (dsh-emacs-subagent--annotation-parts parent entry activity)))
    (concat
     "  " (propertize (car status) 'face (cdr status)) " "
     (propertize activity 'face (cdr status))
     (when parts
       (concat "  " (mapconcat #'identity parts "  "))))))

(defun dsh-emacs-subagent--affixate (parent table)
  "Return an affixation function for TABLE under PARENT.
The prefix marks RUNNING with an orange glyph, so a completion frontend
that shows affixes keeps the state visible before the candidate label."
  (lambda (candidates)
    (mapcar
     (lambda (candidate)
       (if-let* ((entry (cdr (assoc candidate table))))
           (let* ((activity (dsh-emacs-subagent--activity
                             (dsh-protocol-subagent-entry-id entry)))
                  (status (dsh-emacs-subagent--status activity))
                  (parts (dsh-emacs-subagent--annotation-parts
                          parent entry activity)))
             (list candidate
                   (concat (propertize (car status) 'face (cdr status)) " ")
                   (concat
                    "  " (propertize activity 'face (cdr status))
                    (when parts
                      (concat "  " (mapconcat #'identity parts "  "))))))
         (list candidate "" "")))
     candidates)))

(defun dsh-emacs-subagent--picker-prompt (entries)
  "Return the picker prompt for ENTRIES, counting running children."
  (let ((running (cl-count-if
                  (lambda (entry)
                    (equal (dsh-emacs-subagent--activity
                            (dsh-protocol-subagent-entry-id entry))
                           "running"))
                  entries)))
    (if (> running 0)
        (format "Subagent (%d running): " running)
      "Subagent: ")))

(defun dsh-emacs-subagent--read ()
  "Read a direct child of this conversation, returning (PARENT . ENTRY).
Use the current completion frontend with no additional minibuffer keys."
  (let ((parent (dsh-emacs--active-session-id)))
    (unless parent (user-error "No conversation is open"))
    (unless (dsh-emacs-subagent--cell parent 'catalog)
      (let* ((generation dsh-emacs--subagent-generation)
             (response (dsh-emacs--rpc-request
                        "session/projections"
                        (dsh-protocol-subagent-projections-request parent))))
        (unless (= generation dsh-emacs--subagent-generation)
          (user-error "Connection changed while reading subagents; try again"))
        (unless (and (car response) (cdr response))
          (user-error "Cannot read subagents: %s"
                      (dsh-emacs-rpc-error-text (cdr response))))
        (dsh-emacs-subagent-apply
         parent (dsh-protocol-subagent-baseline--from-alist (cdr response)))))
    (let* ((entries (dsh-emacs-subagent--value parent 'catalog))
           (table (mapcar (lambda (entry)
                            (cons (dsh-emacs-subagent--candidate entry entries)
                                  entry)) entries))
           (prompt (dsh-emacs-subagent--picker-prompt entries)))
      (unless table (user-error "No subagents for this conversation"))
      (dsh-emacs-subagent--refresh-summaries)
      (dolist (entry entries)
        (unless (or (equal (dsh-protocol-subagent-entry-mode entry) "external")
                    (plist-get (gethash (dsh-protocol-subagent-entry-id entry)
                                        dsh-emacs--subagent-catalogs) :state))
          (dsh-emacs-subagent-refresh (dsh-protocol-subagent-entry-id entry))))
      (let* ((completion-extra-properties
              (list :annotation-function
                    (lambda (candidate)
                      (when-let* ((entry (cdr (assoc candidate table))))
                        (dsh-emacs-subagent--annotation parent entry)))
                    :affixation-function
                    (dsh-emacs-subagent--affixate parent table)))
             (choice (dsh-emacs-ui--completing-read-ordered
                      prompt table nil t)))
        (unless (assoc choice table) (user-error "No subagent selected"))
        (cons parent (cdr (assoc choice table)))))))

(defun dsh-emacs-subagent--catalog-owner (id)
  "Return (PARENT . ENTRY) for ID in the cached catalogs, or nil."
  (cl-loop for parent being the hash-keys of dsh-emacs--subagent-catalogs
           for entry = (cl-find id (dsh-emacs-subagent--value parent 'catalog)
                                :test #'equal :key #'dsh-protocol-subagent-entry-id)
           when entry return (cons parent entry)))

(defun dsh-emacs-subagent-open-parent ()
  "Open the direct parent, recording the actual departure in xref."
  (interactive)
  (let ((id (and dsh-emacs--buffer-subagent
                 (dsh-protocol-subagent-address-parent dsh-emacs--buffer-subagent))))
    (unless id (user-error "No parent conversation"))
    (if-let* ((owner (dsh-emacs-subagent--catalog-owner id)))
        (dsh-emacs-open-subagent (car owner) (cdr owner))
      (dsh-emacs-open-session id))))

(defun dsh-emacs-subagent-stop ()
  "Choose and request interruption of a continuable child."
  (interactive)
  (pcase-let* ((`(,parent . ,entry) (dsh-emacs-subagent--read))
               (address (dsh-emacs-subagent-address parent entry)))
    (unless (equal (dsh-protocol-subagent-address-mode address) "continuable")
      (user-error "Only local continuable subagents can be interrupted"))
    (unless (equal (dsh-emacs-subagent--activity
                    (dsh-protocol-subagent-address-child address)) "running")
      (user-error "This subagent is not known to be running"))
    (when (y-or-n-p (format "Stop %s? " (dsh-emacs-subagent--label entry)))
      (dsh-emacs--rpc-async
       "subagents/interruptByUser" (dsh-protocol-subagent-stop-request address)
       (lambda (ok value)
         (if ok (message "Subagent stop requested")
           (message "Subagent stop failed: %s"
                    (dsh-emacs-rpc-error-text value))))))))

(defun dsh-emacs-subagent-describe ()
  "Choose a child and describe its cumulative token components."
  (interactive)
  (pcase-let* ((`(,parent . ,entry) (dsh-emacs-subagent--read))
               (id (dsh-protocol-subagent-entry-id entry)))
    (with-help-window "*DSH Subagent Details*"
      (princ (format "%s\nSession: %s\nDirect parent: %s\nMode: %s\nCreated: %s\nActivity: %s\n"
                     (dsh-emacs-subagent--label entry) id parent
                     (dsh-protocol-subagent-address-mode (dsh-emacs-subagent-address parent entry))
                     (dsh-protocol-subagent-entry-created-at entry)
                     (dsh-emacs-subagent--activity id)))
      (when-let* ((usage (dsh-emacs-subagent--value id 'token-usage)))
        (princ (format "Session cumulative tokens (not a billing estimate):\nUncached input: %d\nOutput: %d\nCache read: %d\nCache write: %d\n"
                       (dsh-protocol-token-usage-input usage)
                       (dsh-protocol-token-usage-output usage)
                       (dsh-protocol-token-usage-cache-read usage)
                       (dsh-protocol-token-usage-cache-write usage)))))))

;;;###autoload
(defun dsh-emacs-list-subagents (&optional other-window)
  "Choose a direct child and open its conversation.
With prefix OTHER-WINDOW, open in another window.  `M-,' returns via xref.
Run this command in a child conversation to choose from its own children."
  (interactive "P")
  (pcase-let ((`(,parent . ,entry) (dsh-emacs-subagent--read)))
    (dsh-emacs-open-subagent parent entry other-window)))

(defvar dsh-emacs-subagent-map
  (let ((map (make-sparse-keymap)))
    (define-key map [mode-line mouse-1] #'dsh-emacs-list-subagents)
    map))

(defun dsh-emacs-subagent-indicator (&optional phase)
  "Mode-line child count and lineage for the current chat.
PHASE (0..1) selects the running pulse frame when the host is live and at
least one direct child is running; nil renders the idle tint.  The mode-line
animation backend supplies PHASE from the elapsed clip time."
  (let* ((id dsh-emacs--buffer-session)
         (catalog (and id (dsh-emacs-subagent--value id 'catalog)))
         (address (bound-and-true-p dsh-emacs--buffer-subagent))
         (lineage
          (if (not address) ""
            (let ((parent (dsh-protocol-subagent-address-parent address)))
              (format " [%s › %s · %s]" (or (dsh-emacs--chat-title parent) parent)
                      (dsh-emacs-subagent-label address)
                      (dsh-protocol-subagent-address-mode address))))))
    (if (not catalog) lineage
      (let* ((total (length catalog))
             (running (dsh-emacs-subagent--running-count catalog))
             (base (and (dsh-emacs-subagent--icon-animation-p)
                        (dsh-emacs-subagent--face-color 'dsh-emacs-modeline-face)))
             (accent (and phase base dsh-emacs--subagent-host-live (> running 0)
                          (dsh-emacs-subagent--face-color
                           'dsh-emacs-status-running-face)))
             (frame (and accent
                         (% (floor (* phase dsh-emacs-subagent--icon-frame-count))
                            dsh-emacs-subagent--icon-frame-count)))
             (tint (and frame
                        (dsh-emacs-subagent--pulse-tint
                         base accent
                         (/ (float frame) dsh-emacs-subagent--icon-frame-count))))
             (label (cond
                     (frame (aref (dsh-emacs-subagent--icon-images base accent)
                                  frame))
                     (base (dsh-emacs-subagent--cached-icon-image base))
                     (t (or (dsh-emacs-subagent--nerd-icon-label) "Sub"))))
             ;; Build one string per redraw.  Keep the lineage outside the
             ;; clickable region and preserve the icon's display property.
             (text (concat lineage " " label " " (number-to-string total)))
             (start (length lineage))
             (gap (+ start 1 (length label))))
        (put-text-property start gap 'face 'dsh-emacs-modeline-face text)
        (put-text-property gap (1+ gap) 'display '(space :relative-width 0.5) text)
        (put-text-property
         (1+ gap) (length text) 'face
         (if tint
             (list :inherit 'dsh-emacs-modeline-face :foreground tint :weight 'bold)
           '(:inherit dsh-emacs-modeline-face :weight bold))
         text)
        (add-text-properties
         start (length text)
         (list 'local-map dsh-emacs-subagent-map 'mouse-face 'mode-line-highlight
               'help-echo (format "%d subagents, %d running; mouse-1 to choose"
                                  total running))
         text)
        text))))

(defun dsh-emacs-subagent--disconnect ()
  "Drop all projections, catalogs and pending summary identities."
  (cl-incf dsh-emacs--subagent-generation)
  (setq dsh-emacs--subagent-host-live nil dsh-emacs--subagent-summary-request nil)
  (clrhash dsh-emacs--subagent-catalogs))

(provide 'dsh-emacs-subagent)
;;; dsh-emacs-subagent.el ends here
