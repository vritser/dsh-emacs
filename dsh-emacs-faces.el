;;; dsh-emacs-faces.el --- Faces and color tokens for dsh-emacs -*- lexical-binding: t; -*-

;; Copyright (C) 2025 vritser

;; Author: vritser
;; Version: 0.8.0
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))
;; Keywords: convenience, ai, tools

;;; Commentary:

;; Shared face definitions for dsh-emacs, modeled after the
;; themes used by agent-shell (xenodium), pi (badlogic/pi-mono), and
;; opencode (anomalyco).
;;
;; Faces use light/dark color specs or inherit standard Emacs faces.
;; The `dsh-emacs-color-*' variables supply palette defaults when this
;; file is first loaded.  Set them before loading the package, or use
;; `custom-set-faces' to customize faces after loading:
;;
;;   (custom-set-variables
;;    '(dsh-emacs-color-accent "#0b7285")
;;    '(dsh-emacs-color-tool-pending-border "#b45f06")
;;    ...)
;;
;; Fragment faces live in dsh-emacs-ui.el; the active Markdown renderer
;; defines its faces in dsh-emacs-markdown.el.
;;
;; Faces are organized into:
;;   - Brand / accent (`dsh-emacs-accent-face')
;;   - Roles (`dsh-emacs-user-*', 'dsh-emacs-assistant-*')
;;   - Tool state palette (`dsh-emacs-tool-{pending,success,error,title,output}-face')
;;   - Thinking (`dsh-emacs-thinking-*')
;;   - Activity groups (`dsh-emacs-group-*')
;;   - UI borders (`dsh-emacs-border-*')
;;   - Dividers / meta (`dsh-emacs-divider-face', 'dsh-emacs-meta-face')
;;   - Input prompt / mode-line / tokens

;;; Code:

(defgroup dsh-emacs-faces nil
  "Faces used by `dsh-emacs'."
  :group 'dsh-emacs
  :prefix "dsh-emacs-")

;;; ---------------------------------------------------------------------------
;;; Color token variables (users may redefine them to retheme)
;;; ---------------------------------------------------------------------------

(defcustom dsh-emacs-color-accent "#0b7285"
  "Primary accent color (title, logo, active prompt)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-accent-dark "#22c3ee"
  "Primary accent color for dark themes."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-border "#b8c1cc"
  "Rounded border color (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-border-dark "#3b4252"
  "Rounded border color (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-border-muted "#e0e0e0"
  "Muted border color (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-border-muted-dark "#313244"
  "Muted border color (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-user "#0b7285"
  "User message label color (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-user-dark "#4dd0e1"
  "User message label color (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-assistant "#52606d"
  "Assistant message label color (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-assistant-dark "#a8b3c2"
  "Assistant message label color (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-tool-pending-border "#b45f06"
  "Tool pending border (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-tool-pending-border-dark "#f0a63c"
  "Tool pending border (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-tool-success-border "#1a7f37"
  "Tool success border (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-tool-success-border-dark "#5dd879"
  "Tool success border (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-tool-error-border "#c62828"
  "Tool error border (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-tool-error-border-dark "#ff6b6b"
  "Tool error border (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-thinking "#b45f06"
  "Thinking block color (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-thinking-dark "#f0a63c"
  "Thinking block color (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-divider "#d9dee5"
  "Divider color (light)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-divider-dark "#303746"
  "Divider color (dark)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-queue "#b45f06"
  "Pending-input queue color (light).
Used by the Composer Next Message glyph."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-queue-dark "#f0a63c"
  "Pending-input queue color for dark themes."
  :type 'string
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;; Brand / accent
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-accent-face
  `((((background light)) :foreground ,dsh-emacs-color-accent :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-accent-dark :weight bold)
    (t :inherit bold))
  "Accent color (dsh logo, active prompt, header title)."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;; Role labels
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-user-face
  `((((background light)) :foreground ,dsh-emacs-color-user :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-user-dark :weight bold)
    (t :inherit font-lock-keyword-face :weight bold))
  "User message label (You)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-user-block-face
  '((t))
  "User message body, without a background or typography overrides."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-user-border-face
  '((((class color) (background light)) :background "#348694")
    (((class color) (background dark)) :background "#4f9eaf")
    (t :inherit shadow))
  "Soft teal left border of user messages on graphical displays."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-reply-meta-face
  '((((class color) (background light)) :inherit shadow
     :foreground "#68727d" :weight normal :underline nil)
    (((class color) (background dark)) :inherit shadow
     :foreground "#8b949e" :weight normal :underline nil)
    (t :inherit shadow :weight normal :underline nil))
  "Readable completion summaries and reply footers using theme typography.
The explicit normal weight cancels the fragment title's bold face; callers
must place this face before the title face in the face list."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-assistant-face
  `((((background light)) :foreground ,dsh-emacs-color-assistant :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-assistant-dark :weight bold)
    (t :inherit font-lock-string-face :weight bold))
  "Assistant message label (Assistant)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-assistant-body-face
  '((t))
  "Assistant message body (no background, matches default)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-reference-face
  `((((background light)) :foreground ,dsh-emacs-color-accent :underline t)
    (((background dark))  :foreground ,dsh-emacs-color-accent-dark :underline t)
    (t :underline t))
  "Clickable @ reference (file / session mention): shows the mention text
underlined in the accent color.  RET or mouse-1 opens it (see
`dsh-emacs-reference-open-at-point')."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;; Slash gestures in user messages
;;; ---------------------------------------------------------------------------
;; A sent `/name' line is a host command, a skill gesture, or plain text.  The
;; two actionable kinds are accented in the transcript so it shows what the
;; host will act on: a command carries the box, a skill only the color (no
;; border — a skill is a prompt gesture, not something the host executes); the
;; tooltip carries the catalog description.  Classification is
;; catalog-confirmed (never shape-alone), so a path like `/usr/bin' or a
;; fraction like `5/8' is never accented — see
;; `dsh-emacs-command-fontify-gestures'.

(defcustom dsh-emacs-color-slash-command "#1d4ed8"
  "Accent of a slash-command gesture chip in a user message (blue).
Kept off the teal the ❯ prompt and the @ reference chips already use, so a
`/name' command reads as its own kind of token."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-slash-command-dark "#7aa2f7"
  "Slash-command gesture chip accent for dark themes."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-slash-skill "#7c3aed"
  "Accent of a skill gesture chip in a user message (violet).
Skills are instruction bundles the host expands, so they share the violet
family of the tool accents while staying distinguishable from them."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-slash-skill-dark "#c4b5fd"
  "Skill gesture chip accent for dark themes."
  :type 'string
  :group 'dsh-emacs-faces)

(defface dsh-emacs-slash-command-face
  `((((background light))
     :foreground ,dsh-emacs-color-slash-command
     :box (:line-width 1 :color ,dsh-emacs-color-slash-command))
    (((background dark))
     :foreground ,dsh-emacs-color-slash-command-dark
     :box (:line-width 1 :color ,dsh-emacs-color-slash-command-dark))
    (t :box (:line-width 1)))
  "A `/name' token in a user message that names a host slash command.
Boxed in the command accent; the `help-echo' tooltip carries the command's
description.  See `dsh-emacs-command-fontify-gestures'."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-slash-skill-face
  `((((background light)) :foreground ,dsh-emacs-color-slash-skill)
    (((background dark))  :foreground ,dsh-emacs-color-slash-skill-dark)
    (t :inherit shadow))
  "A `/name' token in a user message that names a skill.
Colored in the skill accent, with no border: the box is what marks a host
slash command, so the two kinds stay distinguishable.  The host expands the
gesture from the prompt text rather than running it (see dsh-emacs-skill.el),
and the `help-echo' tooltip carries the skill's description."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;; Tool cards (pending / success / error states)
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-tool-pending-face
  `((((background light))
     :foreground ,dsh-emacs-color-tool-pending-border :weight bold)
    (((background dark))
     :foreground ,dsh-emacs-color-tool-pending-border-dark :weight bold)
    (t :inherit warning))
  "Tool card pending state (running): orange border + orange text (no background)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-success-face
  `((((background light))
     :foreground ,dsh-emacs-color-tool-success-border :weight bold)
    (((background dark))
     :foreground ,dsh-emacs-color-tool-success-border-dark :weight bold)
    (t :inherit success))
  "Tool card success state (exit 0): green border + green text (no background)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-error-face
  `((((background light))
     :foreground ,dsh-emacs-color-tool-error-border :weight bold)
    (((background dark))
     :foreground ,dsh-emacs-color-tool-error-border-dark :weight bold)
    (t :inherit error))
  "Tool error (exit N≠0 / signal / isError): red border + red text (no background)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-stopped-face
  '((t :inherit font-lock-keyword-face :weight bold))
  "Tool stopped state (⏹ stopped)."
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-tool-icon "#a78bfa"
  "Purple accent for tool icons / titles (dsh web tool purple #a78bfa)."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-tool-icon-dark "#b794f6"
  "Tool purple accent for dark themes."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-deliverable "#bf3989"
  "Deliverables row title accent (magenta).
Kept distinct from every hue the row can meet: the row's own green dot, the
teal link face its clickable paths use, and the palette's other row colors —
green (todo/success), orange (thinking/pending), red (error), purple (tool
icons).  A blue accent was tried first and read as a second link color."
  :type 'string
  :group 'dsh-emacs-faces)

(defcustom dsh-emacs-color-deliverable-dark "#f778ba"
  "Deliverables row title accent for dark themes."
  :type 'string
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-icon-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-icon :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-tool-icon-dark :weight bold)
    (t :inherit bold))
  "Tool card header icon (dsh web purple accent)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-title-face
  '((t :inherit bold))
  "Tool card header title (tool variant name)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-event-row-face
  '((t :inherit dsh-emacs-reply-meta-face))
  "Muted text for the `simple' render style.
Readable grey, one tier below message bodies; event-row labels add bold.
The completed Think dot also uses it, while the live dot keeps the thinking
accent.  Other colored dots and expanded card bodies keep their own faces."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-io-face
  '((t :inherit font-lock-keyword-face :weight bold))
  "Tool card IN / OUT section labels."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-status-face
  '((t :inherit italic))
  "Tool status suffix (running / exit N / failed, etc.)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-output-face
  '((t :inherit (font-lock-string-face)))
  "Tool invocation arguments / output text."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-running-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-pending-border :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-tool-pending-border-dark :weight bold)
    (t :inherit font-lock-warning-face :weight bold))
  "Tool running state text (◌ pulse)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-bash-prompt-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-icon :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-tool-icon-dark :weight bold)
    (t :inherit bold))
  "Bash terminal card `$' prompt glyph — the same tool-purple accent as the
leading variant icon, so an expanded bash row reads as one tool surface."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-meta-face
  '((t :inherit shadow))
  "Muted tool-card body text — read line numbers, the read window footer,
and the diff card's gap and totals lines."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-diff-path-face
  '((t :inherit bold))
  "Diff card hunk path (one bold row per file)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-diff-add-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-success-border)
    (((background dark))  :foreground ,dsh-emacs-color-tool-success-border-dark)
    (t :inherit success))
  "Diff card added line (the `+ ' prefix and its text)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-tool-diff-del-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-error-border)
    (((background dark))  :foreground ,dsh-emacs-color-tool-error-border-dark)
    (t :inherit error))
  "Diff card removed line (the `- ' prefix and its text)."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;; todo plan rows
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-todo-text-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-success-border)
    (((background dark))  :foreground ,dsh-emacs-color-tool-success-border-dark)
    (t :inherit default))
  "Todo row title / summary text (green, non-italic)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-todo-check-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-success-border)
    (((background dark))  :foreground ,dsh-emacs-color-tool-success-border-dark)
    (t :inherit success))
  "Todo item checkbox glyph (☑/☐, green)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-deliverable-dot-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-success-border)
    (((background dark))  :foreground ,dsh-emacs-color-tool-success-border-dark)
    (t :inherit success))
  "Deliverables row leading dot (●, green)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-deliverable-text-face
  `((((background light)) :foreground ,dsh-emacs-color-deliverable)
    (((background dark))  :foreground ,dsh-emacs-color-deliverable-dark)
    (t :inherit bold))
  "Deliverables row title / count text (magenta, distinct from the green dot
and the teal link face its paths use)."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;; Thinking block
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-thinking-face
  `((((background light))
     :foreground ,dsh-emacs-color-thinking :weight bold)
    (((background dark))
     :foreground ,dsh-emacs-color-thinking-dark :weight bold)
    (t :inherit font-lock-builtin-face :weight bold))
  "Thinking row label only (dsh web IconThink icon + \"Think\").
Bold, no italic — matching dsh web's thinkingToggle title.  The preview and
the body use `dsh-emacs-thinking-body-face' instead."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-thinking-body-face
  '((t :inherit shadow))
  "Thinking block preview and expanded reasoning body.
Muted like dsh web's `label-tertiary'."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;;  Activity group
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-group-face
  `((((background light)) :foreground "#555555" :weight bold)
    (((background dark))  :foreground "#aaaaaa" :weight bold)
    (t :inherit bold))
  "Activity group header (e.g., “2 of 3 completed”)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-group-count-face
  `((((background light)) :foreground "#888888")
    (((background dark))  :foreground "#666666")
    (t :inherit shadow))
  "Activity group count (completed / total)."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;;  UI border
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-border-face
  `((((background light)) :foreground ,dsh-emacs-color-border)
    (((background dark))  :foreground ,dsh-emacs-color-border-dark)
    (t :inherit shadow))
  "Rounded border (┌─┐│└─┘)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-border-muted-face
  `((((background light)) :foreground ,dsh-emacs-color-border-muted)
    (((background dark))  :foreground ,dsh-emacs-color-border-muted-dark)
    (t :inherit shadow))
  "Muted border (collapsed / hidden indicator)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-border-tool-face
  '((t :inherit dsh-emacs-border-face))
  "Tool card border (inherits from border-face, overridden by tool state faces)."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;;  Meta / divider / input
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-divider-face
  `((((background light)) :foreground ,dsh-emacs-color-divider)
    (((background dark))  :foreground ,dsh-emacs-color-divider-dark)
    (t :inherit shadow))
  "Divider (────)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-meta-face
  '((t :inherit font-lock-comment-face))
  "Meta info (inline notes next to labels, idle state, ask option descriptions)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-timestamp-face
  '((t :inherit shadow))
  "Timestamp face (muted)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-error-face
  '((t :inherit error))
  "Error message."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-running-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-pending-border :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-tool-pending-border-dark :weight bold)
    (t :inherit font-lock-warning-face))
  "Generating state."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-input-prompt-face
  `((((background light)) :foreground ,dsh-emacs-color-accent :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-accent-dark :weight bold)
    (t :inherit bold))
  "Input area prompt symbol (❯)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-goal-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-icon)
    (((background dark))  :foreground ,dsh-emacs-color-tool-icon-dark)
    (t :inherit shadow))
  "Goal dartboard icon tint (SVG `currentColor'; text fallback).
Shared by the Composer Goal Row, the transcript goal round notice and the
goal tool cards, so a goal icon matches the tool purple
\(`dsh-emacs-tool-icon-face') wherever it appears."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-goal-label-face
  '((t :weight semi-bold :slant normal))
  "Goal Row status label, before the objective (dsh web GoalBar)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-goal-body-face
  '((t :inherit shadow :slant normal))
  "Goal Row objective text on the buffer background."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-goal-action-face
  '((t :inherit shadow))
  "Goal Row muted action glyphs (pause/resume/edit/clear buttons)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-next-face
  `((((background light)) :foreground ,dsh-emacs-color-queue)
    (((background dark))  :foreground ,dsh-emacs-color-queue-dark)
    (t :inherit warning))
  "Next Message row leading queue glyph tint.
The row owns its icon slot exactly as the Goal Row owns its dartboard;
`dsh-emacs-color-queue' and `dsh-emacs-color-queue-dark' set its hue."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-next-body-face
  '((t :inherit shadow :slant normal))
  "Next Message row preview on the buffer background.
The muted upright tier the Goal Row gives its objective; the row no longer
borrows the input prompt's accent."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-next-action-face
  '((t :inherit shadow))
  "Next Message row up-arrow cell that sends the previewed item now.
Muted like the Goal Row's action glyphs (dsh web tints its queue actions
`label-tertiary'); the hover highlight and tooltip carry the affordance."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-attachment-face
  `((((background light)) :foreground ,dsh-emacs-color-accent)
    (((background dark))  :foreground ,dsh-emacs-color-accent-dark)
    (t :inherit shadow))
  "Composer attachment row leading glyph and its remove action."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-composer-attachment-body-face
  '((t :inherit shadow))
  "Composer attachment row file-name text."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;;  mode-line / token / cost
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-modeline-face
  `((((background light)) :foreground "#555555")
    (((background dark))  :foreground "#999999")
    (t :inherit shadow))
  "Mode-line stats text."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-separator-face
  '((t :inherit dsh-emacs-modeline-face))
  "Face for the separator between mode-line segments (default: one space)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-running-face
  '((t :inherit dsh-emacs-modeline-face))
  "Running caption and elapsed time beside the mode-line whale."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-running-highlight-face
  '((((background light)) :foreground "#202638")
    (((background dark)) :foreground "#e0e4ef")
    (t :inherit mode-line))
  "Peak foreground of the gentle sweep across Deep diving."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-compacting-face
  '((((background light)) :foreground "#187b74")
    (((background dark)) :foreground "#69b9af")
    (t :inherit dsh-emacs-modeline-running-face))
  "Compacting caption and elapsed time beside the mode-line whale."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-compacting-highlight-face
  '((((background light)) :foreground "#0b4945")
    (((background dark)) :foreground "#c5f2e8")
    (t :inherit dsh-emacs-modeline-running-highlight-face))
  "Peak foreground of the gentle sweep across Compacting."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-token-face
  `((((background light)) :foreground "#888888")
    (((background dark))  :foreground "#777777")
    (t :inherit shadow))
  "Token count in the mode line."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-cost-face
  `((((background light)) :foreground "#1a7f37")
    (((background dark))  :foreground "#5dd879")
    (t :inherit success))
  "Cost shown in the mode line."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-ctx-ok-face
  `((((background light)) :foreground "#1a7f37")
    (((background dark))  :foreground "#5dd879")
    (t :inherit success))
  "Context usage < 50%."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-ctx-warn-face
  `((((background light)) :foreground "#b45f06")
    (((background dark))  :foreground "#f0a63c")
    (t :inherit warning))
  "Context usage at least 50% and below 80%."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-ctx-crit-face
  `((((background light)) :foreground "#c62828")
    (((background dark))  :foreground "#ff6b6b")
    (t :inherit error))
  "Context usage at least 80%."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-permission-face
  '((t :inherit dsh-emacs-modeline-face))
  "Permission preset in the mode line while the session stays confined
\(`read-only' / `workspace-write', or the live `auto' review mode)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-modeline-permission-warn-face
  `((((background light)) :foreground "#c62828")
    (((background dark))  :foreground "#ff6b6b")
    (t :inherit error))
  "Permission preset in the mode line when the session is unrestricted
\(`danger-full-access') or matches no preset (`custom')."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;;  Session list faces
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-session-title-face
  '((t :weight bold))
  "Session title in session list."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-session-cwd-face
  '((t :inherit font-lock-string-face))
  "Session CWD in session list (info view)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-session-branch-face
  '((t :inherit font-lock-comment-face))
  "Session git branch in session list (info view)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-session-model-face
  '((t :inherit font-lock-keyword-face))
  "Session model name in session list (info view)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-session-id-face
  '((t :inherit font-lock-comment-face :slant italic))
  "Session ID in session list (info view)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-session-status-face
  '((t :weight bold))
  "Session status indicator."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-muted-face
  '((t :inherit shadow))
  "Muted text (e.g., 'No sessions', time)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-status-running-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-pending-border :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-tool-pending-border-dark :weight bold)
    (t :inherit warning))
  "Running status indicator (orange)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-status-pending-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-pending-border :weight bold)
    (((background dark))  :foreground ,dsh-emacs-color-tool-pending-border-dark :weight bold)
    (t :inherit warning))
  "Reserved face for a pending/approval status indicator (currently unused).
The session list has no wire state for \"this session waits on the user\":
dsh web derives it client-side from live approval/question waterfalls.  Kept
so a user customization is not lost if that derivation is added later."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-status-unread-face
  '((((background light)) :foreground "#2563eb" :weight bold)
    (((background dark)) :foreground "#60a5fa" :weight bold)
    (t :inherit link))
  "Unread session indicator."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-status-idle-face
  '((t :inherit shadow))
  "Idle status indicator (muted)."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;;  Approval prompt faces
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-approval-justification-face
  `((((background light)) :foreground ,dsh-emacs-color-tool-pending-border)
    (((background dark))  :foreground ,dsh-emacs-color-tool-pending-border-dark)
    (t :inherit warning))
  "Approval prompt justification (light orange)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-approval-command-face
  '((t :inherit shadow))
  "Approval prompt tool command (gray)."
  :group 'dsh-emacs-faces)

;;; ---------------------------------------------------------------------------
;;;  Misc UI faces
;;; ---------------------------------------------------------------------------

(defface dsh-emacs-header-face
  '((t :inherit font-lock-function-name-face :weight bold :height 1.2))
  "Header text."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-separator-face
  '((t :inherit font-lock-comment-face))
  "Separator lines."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-hint-face
  '((t :inherit font-lock-comment-face :slant italic))
  "Hint text."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-mode-line-buffer-face
  '((t :weight bold))
  "Mode line buffer name."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-mode-line-badge-face
  `((((class color) (background light))
     :foreground "#ffffff" :background ,dsh-emacs-color-accent :weight bold)
    (((class color) (background dark))
     :foreground "#04121a" :background ,dsh-emacs-color-accent-dark :weight bold)
    (t :inherit dsh-emacs-accent-face))
  "Mode line dsh brand badge (inverted: white on light bg / dark text on dark bg)."
  :group 'dsh-emacs-faces)

(defface dsh-emacs-mode-line-busy-face
  `((((class color) (background light))
     :foreground ,dsh-emacs-color-tool-pending-border :weight bold)
    (((class color) (background dark))
     :foreground ,dsh-emacs-color-tool-pending-border-dark :weight bold)
    (t :inherit font-lock-warning-face :weight bold))
  "Mode line running-state spinner (dsh scrolling animation while running)."
  :group 'dsh-emacs-faces)

(provide 'dsh-emacs-faces)

;;; dsh-emacs-faces.el ends here
