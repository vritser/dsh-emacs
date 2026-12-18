;;; dsh-emacs-markdown.el --- Full Markdown rendering for dsh-emacs -*- lexical-binding: t -*-

;; Copyright (C) 2026 Alvaro Ramirez
;; Version: 0.8.0
;; Package-Requires: ((emacs "28.1"))

;; Author: Alvaro Ramirez https://xenodium.com
;; URL: https://github.com/vritser/dsh-emacs

;; This package is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation; either version 3, or (at your option)
;; any later version.

;; This package is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:
;;
;; Convert a Markdown string into propertized text:
;;
;;   (dsh-emacs-markdown-convert "hello **world**")
;;
;; Or rewrite the current buffer in place:
;;
;;   (dsh-emacs-markdown-replace-markup)
;;
;; Both remove the markup characters and leave behind face text
;; properties.  Supported markup:
;;
;;   bold        `**X**' / `__X__'        face `dsh-emacs-markdown-bold'
;;   italic      `*X*'   / `_X_'          face `dsh-emacs-markdown-italic'
;;   strike      `~~X~~'                  face `dsh-emacs-markdown-strikethrough'
;;   header      `# X' .. `###### X'      face `dsh-emacs-markdown-header-1' .. `-6'
;;   inline code `` `X` ``                face `dsh-emacs-markdown-inline-code'
;;   link        `[title](url)'           face `dsh-emacs-markdown-link', keymap opens URL
;;   image       `![alt](url)'            `display' property carries image
;;   image path  bare image path on a line  same as `![alt](url)' (no markup)
;;   divider     `---' / `***' / `___'    rendered as an underlined rule line
;;   fenced code ```LANG\nX\n```          body syntax-highlighted via LANG mode
;;   tables      `| A | B |' grid rows    rendered with aligned columns,
;;                                         unicode borders, header/zebra rows
;;                                         and wrap-to-window-width support
;;   math        `$X$' / `\(X\)'          rendered as an image via
;;               `$$X$$' / `\[X\]' /      `latex' + `dvipng'; toggle with
;;               `\begin{equation}...'    `dsh-emacs-markdown-latex'
;;
;; All dsh-emacs-markdown-* faces inherit from the conventional faces
;; (`bold', `italic', `org-level-N', etc.) so default rendering is
;; unchanged, while still letting users customize markdown output
;; without disturbing the source faces elsewhere.
;;
;; Open / streaming fenced blocks (no closing fence yet) are
;; left alone so their contents stay protected as the buffer
;; grows.

;;; Code:

(eval-when-compile
  (require 'cl-lib))
(require 'map)
(require 'seq)
(require 'org-faces)
(require 'url-parse)
(require 'url-util)
(require 'dsh-emacs-ui)

(defgroup dsh-emacs-markdown nil
  "Render Markdown text into propertized form."
  :group 'text)

(defface dsh-emacs-markdown-bold
  '((t :inherit bold))
  "Face for bold text rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-italic
  '((t :inherit italic))
  "Face for italic text rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-strikethrough
  '((t :strike-through t))
  "Face for strikethrough text rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-inline-code
  '((t :inherit font-lock-doc-markup-face))
  "Face for inline code rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-link
  '((t :inherit link))
  "Face for link titles rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-blockquote
  '((t :inherit font-lock-comment-face))
  "Face for blockquoted text rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-header-1
  '((t :inherit org-level-1))
  "Face for level-1 headers rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-header-2
  '((t :inherit org-level-2))
  "Face for level-2 headers rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-header-3
  '((t :inherit org-level-3))
  "Face for level-3 headers rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-header-4
  '((t :inherit org-level-4))
  "Face for level-4 headers rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-header-5
  '((t :inherit org-level-5))
  "Face for level-5 headers rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-header-6
  '((t :inherit org-level-6))
  "Face for level-6 headers rendered by `dsh-emacs-markdown-convert'."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-table-header
  '((t :inherit bold))
  "Face for table header row content."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-table-border
  '((t :inherit font-lock-comment-face))
  "Face for table borders (pipes and dashes)."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-table-zebra
  '((t :inherit default))
  "Face for alternating (zebra) data rows in tables (no background)."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-source-block
  '((t :inherit org-block :foreground unspecified :extend t))
  "Background face applied to rendered fenced source-block bodies.
Inherits background from `org-block'.  `:foreground unspecified'
preserves font-lock colors.  `:extend t' fills the line to the
window edge."
  :group 'dsh-emacs-markdown)

(defface dsh-emacs-markdown-source-block-language
  '((t :inherit (italic font-lock-type-face dsh-emacs-markdown-source-block)))
  "Face for the language label shown above a fenced source block."
  :group 'dsh-emacs-markdown)

(defvar dsh-emacs-markdown-image-max-width 0.4
  "Maximum width for inline images rendered from `![alt](url)'.
An integer is taken as pixels.  A float between 0 and 1 is a
ratio of the window body width.")

(defvar dsh-emacs-markdown-prettify-tables t
  "When non-nil, render markdown tables with aligned columns.")

(defvar dsh-emacs-markdown-table-use-unicode-borders t
  "When non-nil, use Unicode box-drawing chars (│ ─ ┼ ├ ┤) for borders.
When nil, fall back to ASCII pipes and dashes.")

(defvar dsh-emacs-markdown-table-wrap-columns t
  "When non-nil, wrap table columns to fit within window width.")

(defvar dsh-emacs-markdown-table-max-width-fraction 0.9
  "Fraction of window width to use as max table width when wrapping.")

(defvar dsh-emacs-markdown-table-zebra-stripe t
  "When non-nil, alternate row backgrounds in tables for readability.")

(defvar dsh-emacs-markdown-language-mapping
  '(("elisp" . "emacs-lisp")
    ("objective-c" . "objc")
    ("objectivec" . "objc")
    ("cpp" . "c++"))
  "Map of fenced-block language aliases to Emacs major mode prefixes.
Keys are lower-case language names as written after the opening
backticks; values are the corresponding Emacs mode prefix (the
`-mode' suffix is appended internally).  Example:

  (\"elisp\" . \"emacs-lisp\")  ; ```elisp -> emacs-lisp-mode")

(defcustom dsh-emacs-markdown-latex nil
  "When non-nil, render LaTeX math fragments as images.
Fragments are recognized as `$...$', `\\(...\\)', `$$...$$',
`\\[...\\]' and a small set of math environments.  Rendering needs
the `latex' and `dvipng' executables and a graphical display; when
either is missing, fragments stay as raw text.

Rendering shells out to `latex' and `dvipng' on assistant-generated
content, so it is off by default.  The subprocess runs with shell
escape disabled (`-no-shell-escape'), is capped by
`dsh-emacs-markdown-latex-timeout', and its working files are kept in a
private temporary directory."
  :type 'boolean
  :group 'dsh-emacs-markdown)

(defcustom dsh-emacs-markdown-latex-scale 1.0
  "Scale factor applied to rendered LaTeX preview images."
  :type 'number
  :group 'dsh-emacs-markdown)

(defcustom dsh-emacs-markdown-latex-timeout 10
  "Seconds to allow a single `latex' + `dvipng' render before aborting.
Nil disables the timeout.  A render that exceeds it is dropped and the
fragment stays as raw text."
  :type '(choice (const :tag "No timeout" nil) integer)
  :group 'dsh-emacs-markdown)

(defvar dsh-emacs-markdown-latex-cache-dir
  (expand-file-name "dsh-emacs/latex-cache" user-emacs-directory)
  "Directory holding cached LaTeX preview images.")

(defvar dsh-emacs-markdown--latex-failed (make-hash-table :test #'equal)
  "LaTeX sources that failed to render and are not retried.")

(cl-defun dsh-emacs-markdown-convert (markdown)
  "Convert MARKDOWN string into propertized text.

Bold, italic, strikethrough, headers, and inline code are
rendered as text properties on the inner text; the markup
characters are removed.  See `dsh-emacs-markdown-replace-markup' for
the in-buffer equivalent.

For example:

  (dsh-emacs-markdown-convert \"_my_ **text**\")
  => #(\"my text\" 0 2 (face italic) 3 7 (face bold))"
  (with-temp-buffer
    (insert markdown)
    (dsh-emacs-markdown-replace-markup)
    (buffer-string)))

(defun dsh-emacs-markdown--stream-end (state)
  "Return the renderable frontier, advancing STATE over new complete lines.
STATE is a stream-owned plist with :scan, :pending and :kind slots.
Markers follow earlier markup replacements.  An unfinished table stays raw;
:kind is `table' or the opening fence's backtick count.

A fence that has just opened is renderable up to the end of its opening line:
its card chrome is written eagerly, before any body line is displayed (see
`--open-source-block').  While that block is open (:open-block) its body owns
the whole ready range, so the frontier is `point-max' and the markup passes
never see it; the scan only looks for the closing fence and stops right after
that line, leaving anything that follows for the next call and flagging
:closed so the renderer finalizes the block even when it scans the ready range
a second time."
  (save-excursion
    (save-match-data
      (let* ((scan (or (plist-get state :scan)
                       (copy-marker (point-min))))
             (pending (plist-get state :pending))
             (kind (plist-get state :kind))
             (open (plist-get state :open-block))
             (pos (marker-position scan))
             (stop nil))
        (goto-char pos)
        (while (and (not stop) (search-forward "\n" nil t))
          (let ((next (point)))
            (goto-char pos)
            (cond
             ((integerp kind)
              (when (and (looking-at "[ \t]*\\(`\\{3,\\}\\)")
                         (>= (- (match-end 1) (match-beginning 1)) kind))
                ;; A block handed over from a deferred render carries :kind
                ;; without the opening-line marker.
                (when (markerp pending) (set-marker pending nil))
                (setq pending nil kind nil)
                ;; The open block's closer ends its ready range: a fence line
                ;; right after it opens a new card, it does not mean this
                ;; block is still running.  Sticky, since the caller may scan
                ;; the ready range again before rendering it.
                (when open
                  (setq stop t)
                  (plist-put state :closed t))))
             (t
              (when (and (eq kind 'table)
                         (or (not dsh-emacs-markdown-prettify-tables)
                             (not (looking-at-p "[ \t]*|"))))
                (set-marker pending nil)
                (setq pending nil kind nil))
              (unless (or pending
                          (get-text-property pos 'dsh-emacs-markdown-frozen))
                (cond
                 ((looking-at "[ \t]*\\(`\\{3,\\}\\)")
                  (setq kind (- (match-end 1) (match-beginning 1))))
                 ((and dsh-emacs-markdown-prettify-tables
                       (looking-at-p "[ \t]*|"))
                  (setq kind 'table)))
                (when kind (setq pending (copy-marker pos t))))))
            (setq pos next)
            (goto-char pos)))
        (set-marker scan pos)
        (setf (plist-get state :scan) scan
              (plist-get state :pending) pending
              (plist-get state :kind) kind)
        (goto-char pos)
        (cond
         ;; An open block's body is raw by design and owns the ready range;
         ;; `replace-markup' styles it without running the markup passes.
         (open (point-max))
         (pending (if (integerp kind)
                      ;; The opening fence line is complete: let the card
                      ;; chrome be written now, above the body.
                      (save-excursion (goto-char (marker-position pending))
                                      (line-beginning-position 2))
                    (marker-position pending)))
         ;; A partial opening line must not be styled as inline markup.
         ((and (not (get-text-property pos 'dsh-emacs-markdown-frozen))
               (or (looking-at-p "[ \t]*`\\{3,\\}")
                   (and dsh-emacs-markdown-prettify-tables
                        (looking-at-p "[ \t]*|"))))
          pos)
         (t (point-max)))))))

(defun dsh-emacs-markdown--yank-plain (text)
  "Insert TEXT without the rendered transcript's properties when yanking."
  (insert (substring-no-properties text)))

(cl-defun dsh-emacs-markdown-replace-markup (&key force
                                                  (render-images t)
                                                  (highlight-blocks t)
                                                  base-face
                                                  stream-state final)
  "Replace Markdown markup in current buffer with propertized text.

Rewrites the buffer in place: markup characters are removed and
the remaining text carries face properties.  Faces compose, so a
span nested inside another type ends up with all applicable
faces.

Markup inside fenced code blocks and inline code spans is left
alone.  Streaming-friendly: an unclosed fence protects the rest
of the buffer, an unclosed inline backtick protects the rest of
its line, and incomplete bold/italic/strike spans are skipped
until their closing delimiter arrives.

Italic, bold, and strike passes loop until a full round makes no
changes, so adjacent delimiters peel one layer per round
(e.g. `**_X_**' resolves in two rounds).  Headers, inline code,
links, images, bare image-path lines, dividers, source-block
styling, and table styling run once after the loop.

The buffer is narrowed to the streaming watermark for the
duration of the passes — content before the watermark is already
rendered and stable, so every regex / property scan starts there
instead of `point-min'.  Live streams keep the watermark in their
state; other callers use the `dsh-emacs-markdown-watermark' text
property on the first character.  An empty ready range skips the passes.
Pass FORCE
non-nil to drop the watermark and re-render the whole buffer
(useful after mid-buffer edits, or for tests).

RENDER-IMAGES, when non-nil (the default), replaces `![alt](url)'
markup with displayed images where the URL resolves to an image
file; nil leaves the markup as-is.  HIGHLIGHT-BLOCKS, when non-nil
(the default), runs the fenced-block body through the language's
major-mode font-lock to colour keywords / strings / etc.; nil
strips the fences and inserts the action label but leaves the
body un-fontified.
BASE-FACE, when non-nil, is a face symbol appended once to each final run before
mirroring it to `font-lock-face'.  Embedded Markdown faces keep priority.
STREAM-STATE, when non-nil, is a stream-owned plist initialized with :scan,
:pending, :kind and :watermark slots.  Pending fences and trailing tables
remain raw until complete; FINAL renders the remaining tail and releases
all stream markers.  Return the (START . END) formatted range."
  (when (and stream-state (or force final))
    (dolist (key '(:scan :pending))
      (when-let* ((marker (plist-get stream-state key)))
        (set-marker marker nil)
        (setf (plist-get stream-state key) nil)))
    (setf (plist-get stream-state :kind) nil))
  (when (and stream-state force)
    (when-let* ((watermark (plist-get stream-state :watermark)))
      (set-marker watermark nil)
      (setf (plist-get stream-state :watermark) nil)))
  (let* ((end (if (and stream-state (not final))
                  (dsh-emacs-markdown--stream-end stream-state)
                (point-max)))
         (scan (plist-get stream-state :scan))
         (start (if force (point-min)
                  (dsh-emacs-markdown--watermark-start stream-state))))
    (unwind-protect
        (if (or (= start end)
                (and stream-state (plist-get stream-state :open-block)))
            (if (= start end)
                (cons start end)
              ;; An open source block owns the buffer: its card chrome was
              ;; written when the fence opened, its body streams raw, and the
              ;; markup passes must not see any of it (code would be rewritten
              ;; as prose).  Style the body lines that arrived since the last
              ;; call — properties only, never text — and finalize once the
              ;; closing fence is in, or when the message ends.
              (let* ((open (plist-get stream-state :open-block))
                     (prefix (plist-get open :prefix))
                     (body-marker (plist-get open :body-start))
                     (body-start (and (markerp body-marker)
                                      (marker-position body-marker)))
                     ;; The stream scanner clears :kind once it has consumed
                     ;; the closing fence and flags :closed; a force/final
                     ;; pass never consults either.
                     (closed (or final (plist-get stream-state :closed)))
                     ;; The block's own closing fence bounds its body.  Looked
                     ;; up only once the block is done — while it is open, the
                     ;; body runs to the end of the ready range.
                     (closer (and closed body-start
                                  (dsh-emacs-markdown--find-block-closer
                                   body-start (plist-get open :fence))))
                     (tail (and closer (copy-marker (cdr closer) t)))
                     (body-end (and body-start
                                    (if closer
                                        (max body-start (1- (car closer)))
                                      (point-max)))))
                (when (and body-start body-end (< body-start body-end))
                  (let* ((styled (plist-get open :styled-end))
                         (from (if (and (markerp styled)
                                        (marker-position styled)
                                        (>= (marker-position styled) body-start))
                                   (marker-position styled)
                                 body-start))
                         ;; Include the body's trailing newline so the panel
                         ;; background reaches the right edge of that line.
                         (to (min (1+ body-end) (point-max))))
                    (when (< from to)
                      (dsh-emacs-markdown--apply-source-block-body from to prefix)
                      (plist-put open :styled-end (copy-marker to nil)))))
                (when closed
                  (dsh-emacs-markdown--close-source-block
                   stream-state open highlight-blocks closer)
                  (dsh-emacs-markdown--mirror-face-to-font-lock-face
                   (point-min) (point-max) base-face))
                (if tail
                    (progn
                      ;; The closer can share a chunk with more Markdown.
                      ;; Resume at its tail, after the new bottom padding;
                      ;; none of that text has passed through the formatter.
                      (dolist (key '(:scan :pending :watermark))
                        (when-let* ((marker (plist-get stream-state key)))
                          (set-marker marker nil))
                        (plist-put stream-state key nil))
                      (plist-put stream-state :kind nil)
                      (set-marker-insertion-type tail nil)
                      (plist-put stream-state :watermark tail)
                      (save-restriction
                        (narrow-to-region tail (point-max))
                        (dsh-emacs-markdown-replace-markup
                         :render-images render-images
                         :highlight-blocks highlight-blocks
                         :base-face base-face :stream-state stream-state
                         :final final)))
                  (dsh-emacs-markdown--set-watermark stream-state))
                (cons start (point-max))))
          (save-restriction
            (narrow-to-region (point-min) end)
            (when scan (set-marker-insertion-type scan t))
            (save-excursion
              (when force
                (with-silent-modifications
                  (remove-text-properties (point-min) (point-max)
                                          '(dsh-emacs-markdown-watermark nil))))
              (let ((watermark (dsh-emacs-markdown--watermark-start stream-state)))
                (save-restriction
                  (narrow-to-region watermark (point-max))
                  (let* ((source-ranges (dsh-emacs-markdown--sort-ranges
                                         (dsh-emacs-markdown--make-markers
                                          (dsh-emacs-markdown--source-block-ranges))))
                         (rendered-ranges
                          (let ((frozen (dsh-emacs-markdown--make-markers
                                         (dsh-emacs-markdown--frozen-ranges))))
                            (when render-images
                              (dsh-emacs-markdown--replace-image-file-paths
                               :avoid-ranges (dsh-emacs-markdown--sort-ranges
                                              source-ranges frozen)
                               :final (or final (not stream-state))))
                            (dsh-emacs-markdown--make-markers
                              (dsh-emacs-markdown--frozen-ranges))))
                         ;; Link/image parsing must not eat `[x](y)' that
                         ;; belongs to a math fragment (e.g. `$f[a](x)$').
                         ;; Detect math up front, using early inline-code
                         ;; ranges, so `--inline-resources' can skip it.
                         (early-math-ranges
                          (let* ((inline (dsh-emacs-markdown--make-markers
                                          (dsh-emacs-markdown--inline-code-ranges
                                           :avoid-ranges
                                           (dsh-emacs-markdown--sort-ranges
                                            source-ranges rendered-ranges))))
                                 (fragments
                                  (car (dsh-emacs-markdown--math-fragments
                                        :avoid-ranges
                                        (dsh-emacs-markdown--sort-ranges
                                         source-ranges rendered-ranges inline)))))
                            (dsh-emacs-markdown--make-markers
                             (mapcar (lambda (fragment)
                                       (cons (nth 0 fragment) (nth 1 fragment)))
                                     fragments))))
                         ;; Headers reinsert whole lines; collect resource
                         ;; markers only after that structural pass.
                         (resources
                          (progn
                            (dsh-emacs-markdown--replace-headers
                             :avoid-ranges (dsh-emacs-markdown--sort-ranges
                                            source-ranges rendered-ranges))
                            (dsh-emacs-markdown--inline-resources
                              :avoid-ranges (dsh-emacs-markdown--sort-ranges
                                             source-ranges rendered-ranges
                                             early-math-ranges))))
                         ;; Strip resolved resources before emphasis edits,
                         ;; then release the markers they no longer need.
                         (raw-resources
                          (let ((rendered
                                 (nconc
                                  (when render-images
                                    (dsh-emacs-markdown--replace-images
                                     :resources resources :defer-freeze t))
                                  (dsh-emacs-markdown--replace-links
                                   :resources resources :defer-freeze t))))
                            (prog1 (cl-set-difference resources rendered
                                                      :test #'eq)
                              ;; Label properties now own resource identity.
                              ;; Stop maintaining parse markers during edits.
                              (dolist (resource rendered)
                                (dolist (marker (seq-take resource 4))
                                  (set-marker marker nil))))))
                         (destination-ranges
                          (mapcar (lambda (resource)
                                    (cons (if (nth 4 resource)
                                              (nth 2 resource)
                                            (car resource))
                                          (nth 3 resource)))
                                  raw-resources))
                         (code-avoid-ranges
                          (dsh-emacs-markdown--sort-ranges
                           source-ranges rendered-ranges destination-ranges))
                         (inline-ranges (dsh-emacs-markdown--make-markers
                                         (dsh-emacs-markdown--inline-code-ranges
                                          :avoid-ranges code-avoid-ranges)))
                         (math-info
                          (dsh-emacs-markdown--math-fragments
                           :avoid-ranges (dsh-emacs-markdown--sort-ranges
                                          code-avoid-ranges inline-ranges)))
                         (math-ranges
                          (append
                           (dsh-emacs-markdown--make-markers
                            (mapcar (lambda (fragment)
                                      (cons (nth 0 fragment) (nth 1 fragment)))
                                    (car math-info)))
                           (when (cdr math-info)
                             (list (cons (copy-marker (cdr math-info))
                                         (copy-marker (point-max)))))))
                         (avoid-ranges (dsh-emacs-markdown--sort-ranges
                                        code-avoid-ranges inline-ranges
                                        math-ranges)))
                    (dsh-emacs-markdown--render-latex
                     :fragments (car math-info))
                    ;; Containment-only avoid checks cannot stop a delimiter
                    ;; pair crossing a URL boundary.  Style each prose gap.
                    (let ((cursor (copy-marker (point-min))))
                      (seq-doseq
                          (range (vconcat
                                  (dsh-emacs-markdown--sort-ranges destination-ranges)
                                  (vector (cons (point-max-marker)
                                                (point-max-marker)))))
                        (when (< cursor (car range))
                          (save-restriction
                            (narrow-to-region cursor (car range))
                            (when (save-excursion
                                    (goto-char (point-min))
                                    (re-search-forward "[*_~]" nil t))
                              (save-restriction
                                ;; Retain left context and the complete escape
                                ;; run before the first delimiter.
                                (goto-char (match-beginning 0))
                                (skip-chars-backward "\\\\")
                                (narrow-to-region (max (point-min) (1- (point)))
                                                  (point-max))
                                (while (let ((italic-changed (dsh-emacs-markdown--replace-italics
                                                              :avoid-ranges avoid-ranges))
                                             (bold-changed (dsh-emacs-markdown--replace-bolds
                                                            :avoid-ranges avoid-ranges))
                                             (strike-changed (dsh-emacs-markdown--replace-strikethroughs
                                                              :avoid-ranges avoid-ranges)))
                                         (or italic-changed bold-changed strike-changed)))))
                            (dsh-emacs-markdown--style-inline-code
                             :avoid-ranges code-avoid-ranges)))
                        (set-marker cursor (max cursor (cdr range)))))
                    ;; Text properties survive emphasis's delete/reinsert;
                    ;; resource markers do not.  Freeze only the styled labels.
                    ;; Inline code and emphasis style a label after the link
                    ;; face was applied, prepending their face; put the link
                    ;; face back in front so the link colour stays visible
                    ;; over the label's code/emphasis styling.
                    (let ((pos (point-min)))
                      (while (< pos (point-max))
                        (let ((end (next-single-property-change
                                    pos 'dsh-emacs-markdown-resource nil
                                    (point-max))))
                          (when (get-text-property pos 'dsh-emacs-markdown-resource)
                            (when (get-text-property
                                   pos 'dsh-emacs-markdown-link-label)
                              ;; Make the link face lead each label's face
                              ;; list.  `add-face-text-property' would keep a
                              ;; duplicate at the tail when the face is
                              ;; already there, and the label may contain
                              ;; several styled runs.
                              (let ((at pos))
                                (while (< at end)
                                  (let* ((next (next-single-property-change
                                                at 'face nil end))
                                         (value (get-text-property at 'face))
                                         (faces (cond ((listp value) value)
                                                      (value (list value)))))
                                    (put-text-property
                                     at next 'face
                                     (cons 'dsh-emacs-markdown-link
                                           (delq 'dsh-emacs-markdown-link faces)))
                                    (setq at next)))))
                            (put-text-property pos end 'dsh-emacs-markdown-frozen t)
                            (remove-text-properties
                             pos end '(dsh-emacs-markdown-resource nil
                                       dsh-emacs-markdown-link-label nil)))
                          (setq pos end))))
                    (when render-images
                      (dsh-emacs-markdown--replace-image-file-paths
                       :avoid-ranges avoid-ranges
                       :final (or final (not stream-state))))
                    (dsh-emacs-markdown--style-dividers :avoid-ranges avoid-ranges)
                    (dsh-emacs-markdown--style-blockquotes :avoid-ranges avoid-ranges)
                    (dsh-emacs-markdown--style-source-blocks
                     :highlight-blocks highlight-blocks
                     :stream-state stream-state)
                    ;; Tables run last so cell content has already been processed by
                    ;; every other pass (bold, italic, links, inline code, etc.).
                    ;; The cell parser respects face and `dsh-emacs-markdown-frozen'
                    ;; so it doesn't mis-split on pipes that got swallowed by other
                    ;; markup.  AVOID-RANGES protects content inside still-open
                    ;; fenced blocks (where the closing fence hasn't streamed in
                    ;; yet) — without it a table inside a code block would render
                    ;; eagerly and the fences would then strip out, leaving a
                    ;; rendered table.  Watermark backs off past any rendered
                    ;; table whose extension is still possible (see
                    ;; `--set-watermark'), so `--find-tables' under the narrow
                    ;; always sees the existing `dsh-emacs-markdown-table-source'
                    ;; needed to fold new rows in.
                    (dsh-emacs-markdown--style-tables
                     :avoid-ranges (dsh-emacs-markdown--sort-ranges
                                    source-ranges math-ranges))
                    ;; Mirror every `face' we composed onto `font-lock-face' so our
                    ;; styling survives `font-lock-mode' re-fontification — comint
                    ;; / shell-maker / agent-shell buffers fontify on every output
                    ;; chunk and would otherwise clear our `face' properties.
                    (dsh-emacs-markdown--mirror-face-to-font-lock-face
                     (point-min) (point-max) base-face)
                    ;; Tag rendered chars so a yank into another buffer drops the
                    ;; styling, display overrides, internal markers, and keymaps
                    ;; we layered on — paste should give plain chars, not our
                    ;; implementation cruft.
                    (put-text-property (point-min) (point-max)
                                       'yank-handler
                                       '(dsh-emacs-markdown--yank-plain)))))
              (dsh-emacs-markdown--set-watermark stream-state)
              (cons start (point-max)))))
      (when scan (set-marker-insertion-type scan nil))
      (when (and stream-state final)
        (when-let* ((watermark (plist-get stream-state :watermark)))
          (set-marker watermark nil)
          (setf (plist-get stream-state :watermark) nil))))))

(defun dsh-emacs-markdown--strong-delimiter-p (pos opening)
  "Return whether the strong delimiter at POS may open or close.
OPENING selects an opener; nil selects a closer.  Unicode whitespace and
punctuation decide the boundary.  Underscores need an outer boundary;
stars only need one when their inner character is punctuation.  An escaped
delimiter is never eligible."
  (let* ((inner (if opening (char-after (+ pos 2)) (char-before pos)))
         (outer (if opening (char-before pos) (char-after (+ pos 2))))
         (category (and inner
                        (get-char-code-property inner 'general-category))))
    (and inner
         (not (or (memq inner '(?\t ?\n ?\r ?\f)) (eq category 'Zs)))
         (or (and (eq (char-after pos) ?*)
                  (not (memq category '(Pc Pd Pe Pf Pi Po Ps Sc Sk Sm So))))
             (null outer)
             (memq outer '(?\t ?\n ?\r ?\f))
             (memq (get-char-code-property outer 'general-category)
                   '(Zs Pc Pd Pe Pf Pi Po Ps Sc Sk Sm So)))
         (or (not (eq (char-before pos) ?\\))
             (save-excursion
               (goto-char pos)
               (skip-chars-backward "\\\\")
               (zerop (% (- pos (point)) 2)))))))

(cl-defun dsh-emacs-markdown--replace-bolds (&key avoid-ranges)
  "Replace `**X**' / `__X__' spans in current buffer with bold X.

Markup characters are deleted; remaining inner text carries face
`dsh-emacs-markdown-bold' layered on top of any existing face
properties.  A delimiter must be unescaped and must open or close under
CommonMark's flanking rules (see
`dsh-emacs-markdown--strong-delimiter-p'); otherwise the span stays
literal.  Spans that fall inside any of AVOID-RANGES are left untouched.
Returns non-nil if at least one replacement was made.

The pass pairs exactly two delimiters at a time rather than resolving
CommonMark delimiter runs, so a run of three or more stars is matched
pairwise.

For example, the buffer \"hello **world**.\" becomes \"hello
world.\" with face `dsh-emacs-markdown-bold' on \"world\"."
  (let ((case-fold-search nil)
        (changed nil))
    (goto-char (point-min))
    (while (re-search-forward
            (rx (group
                 (or (seq "**" (group (one-or-more (not (any "\n*")))) "**")
                     (seq "__" (group (one-or-more (not (any "\n_")))) "__"))))
            nil t)
      (let* ((markup-start (match-beginning 1))
             (markup-end (match-end 1))
             (open-avoid (dsh-emacs-markdown--delimiter-in-avoid-p
                          markup-start avoid-ranges))
             (close-avoid (and (not open-avoid)
                               (dsh-emacs-markdown--delimiter-in-avoid-p
                                (- markup-end 2) avoid-ranges))))
        (cond
         (open-avoid (goto-char (cdr open-avoid)))
         (close-avoid (goto-char markup-end))
         ((and (dsh-emacs-markdown--strong-delimiter-p markup-start t)
               (dsh-emacs-markdown--strong-delimiter-p (- markup-end 2) nil))
          (let ((text (buffer-substring
                       (or (match-beginning 2) (match-beginning 3))
                       (or (match-end 2) (match-end 3)))))
            (delete-region markup-start markup-end)
            (goto-char markup-start)
            (insert text)
            (add-face-text-property markup-start
                                    (+ markup-start (length text))
                                    'dsh-emacs-markdown-bold)
            (setq changed t)))
         (t (goto-char (+ markup-start 2))))))
    changed))

(cl-defun dsh-emacs-markdown--replace-italics (&key avoid-ranges)
  "Replace `*X*' / `_X_' spans in current buffer with italic X.

Markup characters are deleted; remaining inner text carries face
`dsh-emacs-markdown-italic' layered on top of any existing face
properties.  Spans that fall inside any of AVOID-RANGES are left
untouched.  Returns non-nil if at least one replacement was made.

For example, the buffer \"hello *world*.\" becomes \"hello
world.\" with face `dsh-emacs-markdown-italic' on \"world\"."
  (let ((case-fold-search nil)
        (changed nil))
    (goto-char (point-min))
    (while (re-search-forward
            (rx (or (group (or bol (one-or-more (any "\n \t")))
                           (group "*")
                           (group (one-or-more (not (any "\n*")))) "*")
                    (group (or bol (one-or-more (any "\n \t")))
                           (group "_")
                           (group (one-or-more (not (any "\n_")))) "_")))
            nil t)
      (let* ((markup-start (or (match-beginning 2) (match-beginning 5)))
             (markup-end (match-end 0))
             (open-avoid (dsh-emacs-markdown--delimiter-in-avoid-p
                          markup-start avoid-ranges))
             (close-avoid (and (not open-avoid)
                               (dsh-emacs-markdown--delimiter-in-avoid-p
                                (1- markup-end) avoid-ranges))))
        (cond
         (open-avoid (goto-char (cdr open-avoid)))
         (close-avoid (goto-char markup-end))
         (t
          (let ((text (buffer-substring
                       (or (match-beginning 3) (match-beginning 6))
                       (or (match-end 3) (match-end 6)))))
            (delete-region markup-start markup-end)
            (goto-char markup-start)
            (insert text)
            (add-face-text-property markup-start
                                    (+ markup-start (length text))
                                    'dsh-emacs-markdown-italic)
            (setq changed t))))))
    changed))

(cl-defun dsh-emacs-markdown--replace-strikethroughs (&key avoid-ranges)
  "Replace `~~X~~' spans in current buffer with strike-through-faced X.

Markup characters are deleted; remaining inner text carries face
`dsh-emacs-markdown-strikethrough' layered on top of any existing face
properties.  Spans inside any of AVOID-RANGES are left untouched.
Returns non-nil if at least one replacement was made.

For example, the buffer \"a ~~b~~ c\" becomes \"a b c\" with face
`dsh-emacs-markdown-strikethrough' on \"b\"."
  (let ((case-fold-search nil)
        (changed nil))
    (goto-char (point-min))
    (while (re-search-forward
            (rx "~~" (group (one-or-more (not (any "\n~")))) "~~")
            nil t)
      (let* ((markup-start (match-beginning 0))
             (markup-end (match-end 0))
             (open-avoid (dsh-emacs-markdown--delimiter-in-avoid-p
                          markup-start avoid-ranges))
             (close-avoid (and (not open-avoid)
                               (dsh-emacs-markdown--delimiter-in-avoid-p
                                (- markup-end 2) avoid-ranges))))
        (cond
         (open-avoid (goto-char (cdr open-avoid)))
         (close-avoid (goto-char markup-end))
         (t
          (let ((text (buffer-substring (match-beginning 1) (match-end 1))))
            (delete-region markup-start markup-end)
            (goto-char markup-start)
            (insert text)
            (add-face-text-property markup-start
                                    (+ markup-start (length text))
                                    'dsh-emacs-markdown-strikethrough)
            (setq changed t))))))
    changed))

(cl-defun dsh-emacs-markdown--replace-headers (&key avoid-ranges)
  "Replace `# X' / `## X' / ... headers with X faced as `org-level-N'.

The `#' prefix and one or more separator spaces are stripped; the
title text is left with face `dsh-emacs-markdown-header-N' where N is
the number of `#' characters clamped to 1..6.  Headers inside any
of AVOID-RANGES are left untouched.

Requires an explicit trailing newline — a header at end-of-buffer
without `\\n' is treated as still streaming and left raw, so a
chunk that lands `# He' followed later by `llo World\\n' renders
the full `Hello World' on the second call rather than eagerly
facing `He' and leaving `llo World' plain.

For example, the buffer \"## My title\\n\" becomes \"My title\\n\"
with face `dsh-emacs-markdown-header-2' on \"My title\"."
  (let ((case-fold-search nil))
    (goto-char (point-min))
    (while (re-search-forward
            (rx bol (zero-or-more blank) (group (one-or-more "#"))
                (one-or-more blank)
                (group (one-or-more (not (any "\n")))) "\n")
            nil t)
      (let* ((markup-start (match-beginning 0))
             (markup-end (match-end 0))
             (avoid (dsh-emacs-markdown--in-avoid-range-p
                     markup-start markup-end avoid-ranges)))
        (if avoid
            (goto-char (cdr avoid))
          (let* ((level (- (match-end 1) (match-beginning 1)))
                 (text (buffer-substring (match-beginning 2) (match-end 2)))
                 ;; The trailing `\\n' we re-insert below would otherwise
                 ;; punch a hole in the caller's contiguous block range
                 ;; (eg. `invisible'/`agent-shell-ui-section') and break
                 ;; toggle/replace operations — same hazard called out in
                 ;; `--style-source-blocks'.  Carry over the original
                 ;; newline's caller props.
                 (carried (dsh-emacs-markdown--carry-properties
                           (1- markup-end))))
            (delete-region markup-start markup-end)
            (goto-char markup-start)
            (insert text "\n")
            (when carried
              (add-text-properties markup-start (point) carried))
            (add-face-text-property markup-start
                                    (+ markup-start (length text))
                                    (intern (format "dsh-emacs-markdown-header-%d"
                                                    (min (max level 1) 6))))))))))

(cl-defun dsh-emacs-markdown--style-inline-code (&key avoid-ranges)
  "Strip matching backtick runs from complete single-line code spans.

The body is left in place with face `dsh-emacs-markdown-inline-code'
and tagged `dsh-emacs-markdown-frozen' so literal backticks and other
Markdown characters are never re-processed on subsequent calls.
Spans inside AVOID-RANGES (typically fenced blocks) are left untouched.

For example, the buffer \"a `code` b\" becomes \"a code b\" with
face `dsh-emacs-markdown-inline-code' on \"code\"."
  (let ((ranges (dsh-emacs-markdown--inline-code-ranges
                 :complete-only t
                 :avoid-ranges (dsh-emacs-markdown--sort-ranges
                                avoid-ranges
                                (dsh-emacs-markdown--frozen-ranges)))))
    ;; Edit right-to-left so earlier integer ranges keep their positions.
    (dolist (range (nreverse ranges))
      (let* ((body-start (car range))
             (body-end (cdr range))
             (width (progn
                      (goto-char body-start)
                      (- (skip-chars-backward "`"))))
             (start (- body-start width))
             (end (- body-end width)))
        ;; Delete only delimiters: downstream passes retain body markers.
        (delete-region body-end (+ body-end width))
        (delete-region start body-start)
        (add-face-text-property start end 'dsh-emacs-markdown-inline-code)
        (add-text-properties start end
                             '(dsh-emacs-markdown-frozen t
                                                         rear-nonsticky (dsh-emacs-markdown-frozen)))))))

(defun dsh-emacs-markdown--resource-at-point (limit)
  "Parse one single-line resource at point, bounded by LIMIT.
Return (START LABEL-START LABEL-END END URL IMAGE), or nil.  Positions
are integers.  URL is nil for incomplete/invalid destinations or entity references,
so callers preserve the raw text, including a still-streaming URL."
  (save-excursion
    (let (incomplete)
      (or (catch 'invalid
            (let* ((start (point))
                   (image (eq (char-after) ?!))
                   (depth 1) label-start label-end url-start url-end)
              (when image (forward-char))
              (unless (eq (char-after) ?\[) (throw 'invalid nil))
              (forward-char)
              (setq label-start (point))
              (while (> depth 0)
                (when (>= (point) limit) (throw 'invalid nil))
                (pcase (char-after)
                  (?\\ (forward-char) (when (< (point) limit) (forward-char)))
                  (?\[ (setq depth (1+ depth))
                       (when (> depth 32) (throw 'invalid nil)) (forward-char))
                  (?\] (setq depth (1- depth)) (forward-char))
                  (_ (forward-char))))
              (setq label-end (1- (point)))
              (unless (eq (char-after) ?\() (throw 'invalid nil))
              (forward-char)
              (setq incomplete (list start label-start label-end limit nil image))
              (skip-chars-forward " \t" limit)
              (if (eq (char-after) ?<)
                  (progn
                    (forward-char)
                    (setq url-start (point))
                    (while (not (eq (char-after) ?>))
                      (when (or (>= (point) limit) (eq (char-after) ?<))
                        (throw 'invalid nil))
                      (if (and (eq (char-after) ?\\)
                               (< (1+ (point)) limit)
                               (string-match-p "[!-/:-@[-`{-~]"
                                               (char-to-string (char-after (1+ (point))))))
                          (forward-char 2)
                        (forward-char)))
                    (setq url-end (point))
                    (forward-char))
                (setq url-start (point) depth 0)
                (while (and (< (point) limit)
                            (not (memq (char-after) '(?\s ?\t)))
                            (not (and (= depth 0) (eq (char-after) ?\)))))
                  (let ((char (char-after)))
                    (cond
                     ((and (eq char ?\\) (< (1+ (point)) limit)
                           (string-match-p "[!-/:-@[-`{-~]"
                                           (char-to-string (char-after (1+ (point))))))
                      (forward-char 2))
                     ((eq char ?\() (setq depth (1+ depth))
                      (when (> depth 32) (throw 'invalid nil)) (forward-char))
                     ((eq char ?\)) (setq depth (1- depth)) (forward-char))
                     ((or (< char 32) (eq char 127) (eq char ?<))
                      (throw 'invalid nil))
                     (t (forward-char)))))
                (unless (= depth 0) (throw 'invalid nil))
                (setq url-end (point)))
              (let ((separator (point)))
                (skip-chars-forward " \t" limit)
                (when (and (> (point) separator)
                           (memq (char-after) '(?\" ?' ?\()))
                  (let* ((opener (char-after))
                         (closer (if (eq opener ?\() ?\) opener)))
                    (forward-char)
                    (while (not (eq (char-after) closer))
                      (when (or (>= (point) limit)
                                (and (eq opener 40) (eq (char-after) 40)))
                        (throw 'invalid nil))
                      (if (and (eq (char-after) ?\\) (< (1+ (point)) limit)
                               (string-match-p "[!-/:-@[-`{-~]"
                                               (char-to-string (char-after (1+ (point))))))
                          (forward-char 2)
                        (forward-char)))
                    (forward-char)
                    (skip-chars-forward " \t" limit))))
              (unless (and (< (point) limit) (eq (char-after) ?\)))
                (throw 'invalid nil))
              (forward-char)
              (let* ((raw (buffer-substring-no-properties url-start url-end))
                     ;; Decode only CommonMark's ASCII punctuation escapes.
                     ;; Entity references require an HTML table we do not own.
                     (url (unless (string-match-p "&\\(?:#[xX]?[[:xdigit:]]+\\|[[:alpha:]][[:alnum:]]*\\);" raw)
                            (replace-regexp-in-string
                             "\\\\\\([!-/:-@[-`{-~]\\)" (lambda (s) (substring s 1)) raw t t))))
                (list start label-start label-end (point) url image))))
          (progn
            ;; Legacy/Web compatibility is deliberately image-only: one
            ;; standalone local path, with spaces but no nested syntax.
            (when (and incomplete (nth 5 incomplete)
                       (= (car incomplete) (line-beginning-position))
                       (= limit (line-end-position))
                       (eq (char-before limit) ?\)))
              (let ((raw (buffer-substring-no-properties
                          (+ 2 (nth 2 incomplete)) (1- limit)))
                    (case-fold-search t))
                (when (and (string-match-p "\\`\\(?:\\.\\.?/\\|/\\)" raw)
                           (string-match-p "[ \t]" raw)
                           (not (string-match-p "[][()<>\"'&\\\\]" raw))
                           (string-match-p
                            (concat "\\." (regexp-opt image-file-name-extensions)
                                    "\\'") raw))
                  (setf (nth 4 incomplete) raw))))
            incomplete)))))

(cl-defun dsh-emacs-markdown--inline-resources (&key avoid-ranges)
  "Scan single-line links and images outside AVOID-RANGES.
Return resource records with marker positions.  Scan left to right so
backticks in destinations cannot open code spans in following prose.
Only images are recognized inside link labels; labels are never reparsed
as links after their outer resource has been rendered."
  ;; Field boundaries are display metadata, not Markdown line boundaries.
  ;; Otherwise line-end-position can stop a plain run without advancing it.
  (let ((inhibit-field-text-motion t)
        resources)
    (save-excursion
      (cl-labels
          ((scan (limit images-only)
             (while (< (point) limit)
               (if (and (not (bolp))
                        (not (memq (char-after) '(?\\ ?` ?! ?\[))))
                   ;; Only line starts and these characters can begin a
                   ;; resource; skip every other position in one call.
                   (progn
                     (skip-chars-forward "^[!`\\\\"
                                         (min limit (line-end-position)))
                     (when (and (eolp) (< (point) limit))
                       (forward-char 1)))
                 (let ((avoid (dsh-emacs-markdown--in-avoid-range-p
                               (point) (1+ (point)) avoid-ranges)))
                   (cond
                    (avoid (goto-char (min limit (cdr avoid))))
                    ((get-text-property (point) 'dsh-emacs-markdown-frozen)
                     (goto-char (next-single-property-change
                                 (point) 'dsh-emacs-markdown-frozen nil limit)))
                    ((and (bolp)
                          (looking-at
                           "[ \t]*\\(?:file://\\|/\\|~[^/ \t\n]*/\\|\\.\\.?/\\)[^ \t\n]*[ \t]*$"))
                     (let ((start (point)) (finish (match-end 0)))
                       (push (list (copy-marker start) (copy-marker start)
                                   (copy-marker finish t) (copy-marker finish t)
                                   nil nil)
                             resources)
                       (goto-char finish)))
                    ((eq (char-after) ?\\)
                     (forward-char (min 2 (- limit (point)))))
                    ((eq (char-after) ?`)
                     (let ((ranges (save-restriction
                                     (narrow-to-region (point) (min limit (line-end-position)))
                                     (dsh-emacs-markdown--inline-code-ranges))))
                       (if ranges
                           (progn (goto-char (cdar ranges))
                                  (skip-chars-forward "`" limit))
                         (skip-chars-forward "`" limit))))
                    ((or (and (eq (char-after) ?!) (eq (char-after (1+ (point))) ?\[))
                         (and (not images-only) (eq (char-after) ?\[)))
                     (let ((resource (dsh-emacs-markdown--resource-at-point
                                      (min limit (line-end-position)))))
                       (if (not resource)
                           (forward-char)
                         (pcase-let ((`(,start ,beg ,end ,finish ,url ,image) resource))
                           (push (list (copy-marker start) (copy-marker beg)
                                       (copy-marker end t) (copy-marker finish t)
                                       url image)
                                 resources)
                           (when (and url (not image))
                             (goto-char beg)
                             (scan end t))
                           (goto-char finish)))))
                    (t (forward-char))))))))
        (goto-char (point-min))
        (scan (point-max) nil)))
    (nreverse resources)))

(cl-defun dsh-emacs-markdown--replace-links
    (&key avoid-ranges (resources nil resources-supplied-p) defer-freeze)
  "Render links in RESOURCES, or scan outside AVOID-RANGES.
Return the rendered records.  With DEFER-FREEZE, mark labels for freezing
only after prose styling, and tag them so the link face keeps priority over
that styling (see `dsh-emacs-markdown-render').  Capture the rendering
buffer's directory for clicks made after switching buffers."
  (let (rendered)
    (dolist (resource (if resources-supplied-p resources
                        (dsh-emacs-markdown--inline-resources
                         :avoid-ranges avoid-ranges)))
      (pcase-let ((`(,start ,beg ,end ,finish ,url ,image) resource))
        (when (and url (not image))
          (let ((directory default-directory))
            (delete-region end finish)
            (delete-region start beg)
            (add-face-text-property start end 'dsh-emacs-markdown-link)
            (add-text-properties
             start end
             (list 'keymap (dsh-emacs-markdown--make-ret-binding-map
                            (lambda () (interactive)
                              (let ((default-directory directory))
                                (dsh-emacs-markdown--open-link url))))
                   'mouse-face 'highlight
                   (if defer-freeze 'dsh-emacs-markdown-resource
                     'dsh-emacs-markdown-frozen) t
                   'rear-nonsticky '(dsh-emacs-markdown-frozen
                                     dsh-emacs-markdown-resource
                                     dsh-emacs-markdown-link-label))
             (when defer-freeze
               (put-text-property start end 'dsh-emacs-markdown-link-label t)))
            (push resource rendered)))))
    (nreverse rendered)))

(cl-defun dsh-emacs-markdown--replace-images
    (&key avoid-ranges (resources nil resources-supplied-p) defer-freeze)
  "Render local images in RESOURCES, or scan outside AVOID-RANGES.
Return rendered records, leaving unresolvable images raw.  DEFER-FREEZE
keeps labels styleable until the caller freezes their resource properties.
Preserve positions so an enclosing link can supply its own click target."
  (let (rendered)
    (dolist (resource (reverse
                       (if resources-supplied-p resources
                         (dsh-emacs-markdown--inline-resources
                          :avoid-ranges avoid-ranges))))
      (pcase-let ((`(,start ,beg ,end ,finish ,url ,imagep) resource))
        (when (and url imagep)
          (when-let* ((path (dsh-emacs-markdown--resolve-image-url url)))
            (when (and (image-supported-file-p path) (display-graphic-p))
              (let ((image (create-image
                            path nil nil
                            :max-width (dsh-emacs-markdown--image-max-width))))
                (image-flush image)
                (delete-region end finish)
                (delete-region start beg)
                (when (= start end)
                  (goto-char start)
                  (insert " "))
                (add-text-properties
                 start end
                 (list 'display image
                       'keymap (dsh-emacs-markdown--make-ret-binding-map
                                (lambda ()
                                  (interactive)
                                  (dsh-emacs-ui-navigate
                                   (point-marker) #'find-file path)))
                       'mouse-face 'highlight
                       (if defer-freeze 'dsh-emacs-markdown-resource
                         'dsh-emacs-markdown-frozen) t
                       'rear-nonsticky '(dsh-emacs-markdown-frozen
                                         dsh-emacs-markdown-resource)))
                (push resource rendered)))))))
    (nreverse rendered)))

(defun dsh-emacs-markdown--latex-available-p ()
  "Return non-nil when `latex' and `dvipng' are executable."
  (and (executable-find "latex")
       (executable-find "dvipng")))

(defun dsh-emacs-markdown--latex-foreground ()
  "Return the default face foreground as a dvipng color string."
  (let ((fg (face-foreground 'default nil t)))
    (cond
     ((not (stringp fg)) "black")
     ((string-prefix-p "unspecified" fg) "black")
     (t fg))))

(defun dsh-emacs-markdown--latex-file (source)
  "Return a cached PNG rendering SOURCE, or nil on failure.
SOURCE is the full LaTeX fragment including its delimiters."
  (let* ((dpi (max 72 (round (* 150 dsh-emacs-markdown-latex-scale))))
         (fg (dsh-emacs-markdown--latex-foreground))
         (cache-dir dsh-emacs-markdown-latex-cache-dir)
         (png (expand-file-name
               (concat (md5 (format "%s\0%s\0%d" source fg dpi)) ".png")
               cache-dir))
         (attrs (and (file-exists-p png) (file-attributes png))))
    (if (and attrs (> (file-attribute-size attrs) 0))
        png
      (let ((work (make-temp-file "dsh-emacs-latex-" t)))
        (unwind-protect
            (progn
              (with-temp-file (expand-file-name "formula.tex" work)
                (insert "\\documentclass{article}\n"
                        "\\usepackage[T1]{fontenc}\n"
                        "\\usepackage[utf8]{inputenc}\n"
                        "\\usepackage{amsmath}\n"
                        "\\usepackage{amssymb}\n"
                        "\\pagestyle{empty}\n"
                        "\\begin{document}\n"
                        "\\noindent " source "\n"
                        "\\end{document}\n"))
              (make-directory cache-dir t)
              (let ((default-directory work))
                (and (eq 0 (dsh-emacs-markdown--latex-run
                            "latex" "-interaction=nonstopmode"
                            "-halt-on-error" "-no-shell-escape" "formula.tex"))
                     (eq 0 (dsh-emacs-markdown--latex-run
                            "dvipng" "-D" (number-to-string dpi)
                            "-T" "tight" "-bg" "Transparent"
                            "-fg" fg "-o" png "formula.dvi"))
                     (file-exists-p png)
                     png)))
          (delete-directory work t))))))

(defun dsh-emacs-markdown--latex-run (program &rest args)
  "Run PROGRAM with ARGS in `default-directory'; return its exit status.
Output is discarded.  The run is bounded by
`dsh-emacs-markdown-latex-timeout'; on expiry the process is killed and
the symbol `timeout' is returned."
  (let* ((deadline (and dsh-emacs-markdown-latex-timeout
                        (+ (float-time) dsh-emacs-markdown-latex-timeout)))
         (status nil)
         (proc (make-process
                :name "dsh-latex"
                :buffer nil
                :stderr nil
                :command (cons program args)
                :sentinel (lambda (process _event)
                            (unless (eq (process-status process) 'run)
                              (setq status (process-exit-status process)))))))
    (while (and (process-live-p proc)
                (or (not deadline) (< (float-time) deadline)))
      (accept-process-output proc 0.1))
    (if (process-live-p proc)
        (progn (kill-process proc) 'timeout)
      (or status -1))))

(cl-defun dsh-emacs-markdown--render-latex (&key fragments)
  "Render complete LaTeX FRAGMENTS in the current buffer as images.
Each fragment is (START END SOURCE DISPLAY-P).  A fragment whose
image cannot be produced is left as raw text and not retried."
  (when (and dsh-emacs-markdown-latex
             (display-graphic-p)
             (dsh-emacs-markdown--latex-available-p))
    (dolist (fragment fragments)
      (pcase-let ((`(,start ,end ,source ,_display) fragment))
        (unless (gethash source dsh-emacs-markdown--latex-failed)
          (let* ((png (dsh-emacs-markdown--latex-file source))
                 (image (and png
                             (condition-case nil
                                 (create-image png nil nil :ascent 'center)
                               (error nil)))))
            (if image
                (progn
                   (image-flush image)
                   (put-text-property start end 'display image)
                   (put-text-property start end 'dsh-emacs-markdown-frozen t)
                   (put-text-property start end 'dsh-emacs-markdown-latex t)
                   (put-text-property start end 'dsh-emacs-markdown-latex-source
                                      source))
              (puthash source t dsh-emacs-markdown--latex-failed))))))))

(defun dsh-emacs-markdown-latex-clear-cache ()
  "Delete cached LaTeX preview images and forget render failures."
  (interactive)
  (when (file-directory-p dsh-emacs-markdown-latex-cache-dir)
    (dolist (file (directory-files dsh-emacs-markdown-latex-cache-dir
                                   t "\\.png\\'"))
      (delete-file file)))
  (clrhash dsh-emacs-markdown--latex-failed)
  (message "dsh-emacs: LaTeX preview cache cleared"))

(defun dsh-emacs-markdown-latex-toggle ()
  "Toggle `dsh-emacs-markdown-latex' for future rendering.
Turning it off hides previews already shown in the current buffer;
the raw LaTeX text stays.  Turning it on does not retroactively
render fragments already visible."
  (interactive)
  (setq dsh-emacs-markdown-latex (not dsh-emacs-markdown-latex))
  (unless dsh-emacs-markdown-latex
    (let ((inhibit-read-only t))
      (with-silent-modifications
        (let ((pos (point-min)))
          (while (< pos (point-max))
            (let ((next (or (next-single-property-change
                             pos 'dsh-emacs-markdown-latex nil (point-max))
                            (point-max))))
              (when (get-text-property pos 'dsh-emacs-markdown-latex)
                (remove-text-properties
                 pos next
                 '(display nil dsh-emacs-markdown-latex nil)))
              (setq pos next)))))))
  (message "dsh-emacs: LaTeX rendering %s"
           (if dsh-emacs-markdown-latex "enabled" "disabled")))

(defun dsh-emacs-markdown-latex-set-scale (scale)
  "Set `dsh-emacs-markdown-latex-scale' to SCALE.
Interactively, read a number.  Follow with
`dsh-emacs-markdown-latex-refresh' to re-render current previews."
  (interactive "nLaTeX preview scale: ")
  (setq dsh-emacs-markdown-latex-scale scale))

(defun dsh-emacs-markdown--table-source-regions ()
  "Return maximal (START . END) ranges carrying `dsh-emacs-markdown-table-source'."
  (let ((ranges '())
        (pos (point-min))
        (limit (point-max)))
    (while (< pos limit)
      (if (get-text-property pos 'dsh-emacs-markdown-table-source)
          (let ((end (or (next-single-property-change
                          pos 'dsh-emacs-markdown-table-source nil limit)
                         limit)))
            (push (cons pos end) ranges)
            (setq pos end))
        (setq pos (or (next-single-property-change
                       pos 'dsh-emacs-markdown-table-source nil limit)
                      limit))))
    (nreverse ranges)))

(defun dsh-emacs-markdown-latex-refresh ()
  "Re-render LaTeX previews in the current buffer at the current scale.
Previews inside already-rendered tables are left alone; their column
widths follow the scale that was active when the table rendered."
  (interactive)
  (unless (and dsh-emacs-markdown-latex
               (display-graphic-p)
               (dsh-emacs-markdown--latex-available-p))
    (user-error "LaTeX preview rendering is not available here"))
  (let ((table-avoid (dsh-emacs-markdown--sort-ranges
                      (dsh-emacs-markdown--table-source-regions)))
        (fragments '())
        (count 0))
    (let ((inhibit-read-only t))
      (with-silent-modifications
        (let ((pos (point-min))
              (limit (point-max)))
          (while (< pos limit)
            (if (get-text-property pos 'dsh-emacs-markdown-latex)
                (let ((end (or (next-single-property-change
                                pos 'dsh-emacs-markdown-latex nil limit)
                               limit)))
                   (unless (dsh-emacs-markdown--in-avoid-range-p
                            pos (1- end) table-avoid)
                     (push (list pos end
                                 (or (get-text-property
                                      pos 'dsh-emacs-markdown-latex-source)
                                     (buffer-substring-no-properties pos end))
                                 nil)
                           fragments)
                    (setq count (1+ count)))
                  (setq pos end))
              (setq pos (or (next-single-property-change
                             pos 'dsh-emacs-markdown-latex nil limit)
                            limit))))
          (dolist (fragment fragments)
            (remove-text-properties (nth 0 fragment) (nth 1 fragment)
                                    '(display nil dsh-emacs-markdown-latex nil)))
          (dsh-emacs-markdown--render-latex :fragments (nreverse fragments)))))
    (message "dsh-emacs: refreshed %d LaTeX preview%s"
             count (if (= count 1) "" "s"))))

(defvar dsh-emacs-markdown--image-path-regexp nil
  "Cons of a copy of `image-file-name-extensions' and its line regexp.

The copy is what makes the cache notice ordinary configuration:
comparing against the variable itself would compare the very list
object the caller may have mutated in place, so an edited list would
look unchanged and keep serving a regexp built from the old
extensions.")

(cl-defun dsh-emacs-markdown--replace-image-file-paths (&key avoid-ranges final)
  "Render complete bare image-path lines as displayed images.

A line that is solely a local path or `file://' URI ending in a
supported image extension is treated like an `![alt](url)' image:
when the path resolves to an existing image-supported file and a
graphical display is available, the line text is left in place
carrying a `display' property with the image and a keymap that
opens the file.  Lines inside any of AVOID-RANGES are left
untouched, as are unresolvable paths.  FINAL also accepts a last line
without a newline; a streaming partial line must not freeze early.

For example, a buffer line containing just `/abs/path/img.png'
renders the image in place of that text."
  (let ((case-fold-search t)
        (regex (cdr dsh-emacs-markdown--image-path-regexp)))
    ;; `regexp-opt' would otherwise run on every streamed flush.
    (unless (and regex
                 (equal (car dsh-emacs-markdown--image-path-regexp)
                        image-file-name-extensions))
      (setq regex (concat "^[ \t]*\\(\\(?:file://\\|[/~.]\\)[^ \t\n]*\\."
                          (regexp-opt image-file-name-extensions)
                          "\\)[ \t]*$")
            dsh-emacs-markdown--image-path-regexp
            (cons (copy-sequence image-file-name-extensions) regex)))
    (goto-char (point-min))
    (while (re-search-forward regex nil t)
      (let* ((line-start (match-beginning 0))
             (line-end (match-end 0))
             (avoid (dsh-emacs-markdown--in-avoid-range-p
                     line-start line-end avoid-ranges)))
        (cond
         (avoid (goto-char (cdr avoid)))
         ((or final (< line-end (point-max)))
          (let* ((path-start (match-beginning 1))
                 (path-end (match-end 1))
                 (raw (buffer-substring-no-properties path-start path-end))
                 (resolved (dsh-emacs-markdown--resolve-image-url
                            ;; Bare paths are literal; file: entries are URIs.
                            (if (string-prefix-p "file:" (downcase raw))
                                raw
                              (url-hexify-string raw)))))
            (when (and resolved
                       (image-supported-file-p resolved)
                       (display-graphic-p))
              (let ((image (create-image
                            resolved nil nil
                            :max-width (dsh-emacs-markdown--image-max-width))))
                (image-flush image)
                (put-text-property path-start path-end 'display image)
                (put-text-property path-start path-end 'keymap
                                   (dsh-emacs-markdown--make-ret-binding-map
                                    (lambda () (interactive)
                                      (dsh-emacs-ui-navigate
                                       (point-marker) #'find-file resolved))))
                (put-text-property path-start path-end 'mouse-face 'highlight)
                (add-text-properties path-start path-end
                                     '(dsh-emacs-markdown-frozen t
                                                                 rear-nonsticky (dsh-emacs-markdown-frozen))))))))))))

(cl-defun dsh-emacs-markdown--style-dividers (&key avoid-ranges)
  "Render `---' / `***' / `___' horizontal-rule lines as styled rules.

Each line consisting of 3+ matching dash/star/underscore chars
(optionally surrounded by spaces or tabs) gets a `display' text
property that draws an underlined rule across the window, plus a
`dsh-emacs-markdown-frozen' tag so subsequent calls don't re-process
it.  Dividers inside any of AVOID-RANGES are left untouched.

The chars themselves remain in the buffer beneath the display
property, so the source markdown round-trips through copy/save."
  (let ((case-fold-search nil))
    (goto-char (point-min))
    (while (re-search-forward
            (rx bol (zero-or-more blank)
                (or (seq "***" (zero-or-more "*"))
                    (seq "---" (zero-or-more "-"))
                    (seq "___" (zero-or-more "_")))
                (zero-or-more blank) eol)
            nil t)
      (let* ((rule-start (match-beginning 0))
             (rule-end (match-end 0))
             (avoid (dsh-emacs-markdown--in-avoid-range-p
                     rule-start rule-end avoid-ranges)))
        (if avoid
            (goto-char (cdr avoid))
          (add-text-properties
           rule-start rule-end
           (list 'display
                 (concat (propertize (make-string 12 ?\s)
                                     'face '(:underline t))
                         "\n")
                 'dsh-emacs-markdown-frozen t
                 'rear-nonsticky '(display dsh-emacs-markdown-frozen))))))))

(cl-defun dsh-emacs-markdown--style-blockquotes (&key avoid-ranges)
  "Render `>'-prefixed lines as blockquotes with vertical bars.

Each leading `>' character on the line is shown as `▌' via a
`display' text property; the underlying `>' chars stay in the
buffer so the source markdown round-trips through copy/save and
re-rendering remains idempotent.  Remaining content on the line
gets face `dsh-emacs-markdown-blockquote' (composes with any
face already applied by an earlier pass — bold/italic/inline-code
inside a blockquote still render).

Multiple nesting levels are supported: each leading `>' renders
as its own bar, so `>> text' shows two bars and `>>> text' three.
Whitespace between `>'s is preserved literally.

Requires an explicit trailing newline — a blockquote line at
end-of-buffer without `\\n' is treated as still streaming and
left raw, matching the header behaviour.

Lines inside any of AVOID-RANGES (e.g. fenced code blocks) are
left untouched."
  (let ((case-fold-search nil)
        (bar (propertize "▌" 'face 'dsh-emacs-markdown-blockquote)))
    (goto-char (point-min))
    (while (re-search-forward
            (rx bol (zero-or-more blank)
                ">" (zero-or-more (any " \t>"))
                (zero-or-more (not (any "\n"))) "\n")
            nil t)
      (let* ((line-start (match-beginning 0))
             (line-end (match-end 0))
             (avoid (dsh-emacs-markdown--in-avoid-range-p
                     line-start line-end avoid-ranges)))
        (if avoid
            (goto-char (cdr avoid))
          (save-excursion
            (goto-char line-start)
            (skip-chars-forward " \t" line-end)
            (while (eq (char-after) ?>)
              ;; A fresh copy per `>': adjacent `eq' display strings are
              ;; drawn once, which would merge `>>' into a single bar.
              (put-text-property (point) (1+ (point)) 'display
                                 (copy-sequence bar))
              (forward-char 1)
              (skip-chars-forward " \t" line-end)))
          (add-face-text-property line-start (1- line-end)
                                  'dsh-emacs-markdown-blockquote)
          (add-text-properties line-start line-end
                               '(dsh-emacs-markdown-frozen t
                                 rear-nonsticky (dsh-emacs-markdown-frozen))))))))

(defvar dsh-emacs-markdown--render-window nil
  "Destination window when preparing Markdown outside the chat buffer.")

(defun dsh-emacs-markdown--display-width ()
  "Return a usable display width for divider rendering.
Uses the destination (or selected) window's body width and falls back to 80
characters when no usable window is available (e.g. batch)."
  (or (ignore-errors (window-body-width dsh-emacs-markdown--render-window))
      80))

(defun dsh-emacs-markdown--source-block-prefix ()
  "Return the `line-prefix' that insets a source block's body lines.
Two plain columns then two panel-tinted ones (see `--style-source-blocks')."
  (concat "  "
          (propertize "  " 'face 'dsh-emacs-markdown-source-block)))

(defun dsh-emacs-markdown--source-block-vpad-line (prefix)
  "Return the tinted blank line that pads a source block's panel.
PREFIX is the body `line-prefix'."
  (propertize "\n"
              'face 'dsh-emacs-markdown-source-block
              'line-prefix prefix
              'wrap-prefix prefix
              'dsh-emacs-non-trimmable t
              'rear-nonsticky '(dsh-emacs-non-trimmable)))

(defun dsh-emacs-markdown--source-block-header (lang prefix)
  "Return the propertized card header for a source block.
LANG is the fence's language tag (may be empty), PREFIX the body
`line-prefix'.  The string is `<vpad>\\n<label>\\n<vpad><vpad>': the trailing
newlines become the first column of the line carrying the first body row.
The label kills the body to the kill ring on RET or mouse-1."
  (let* ((label-text (concat (if (string-empty-p lang) "snippet" lang)
                             " ⧉"))
         (kill-action (lambda ()
                        (interactive)
                        ;; Locate the body by text property in the current
                        ;; buffer so copy works in any buffer that received a
                        ;; propertized copy of the rendered block (e.g. the
                        ;; viewport).
                        (when-let* ((start (next-single-property-change
                                            (point)
                                            'dsh-emacs-markdown-source-block-body))
                                    ((get-text-property
                                      start
                                      'dsh-emacs-markdown-source-block-body))
                                    (end (next-single-property-change
                                          start
                                          'dsh-emacs-markdown-source-block-body)))
                          (kill-new (buffer-substring-no-properties start end))
                          (message "Copied"))))
         (vpad-line (dsh-emacs-markdown--source-block-vpad-line prefix))
         (label (propertize
                 label-text
                 'face 'dsh-emacs-markdown-source-block-language
                 'mouse-face 'highlight
                 'pointer 'hand
                 'keymap (dsh-emacs-markdown--make-ret-binding-map
                          kill-action)
                 'cursor-sensor-functions
                 (list (lambda (_window _old-pos sensor-action)
                         (when (eq sensor-action 'entered)
                           (message "Press RET to copy"))))
                 'dsh-emacs-markdown-frozen t
                 'rear-nonsticky '(dsh-emacs-markdown-frozen)
                 'line-prefix prefix
                 'wrap-prefix prefix)))
    ;; Top vpad `\\n' + label + middle vpad `\\n' + a second `\\n' that
    ;; becomes the first column of the line carrying body content.
    (concat vpad-line label vpad-line vpad-line)))

(defun dsh-emacs-markdown--apply-source-block-body (start end prefix)
  "Give START..END the source-block body look without touching its text.
Sets the panel face, the panel `line-prefix' / `wrap-prefix', the
`yank-handler' that drops all of it on paste, and the
`dsh-emacs-markdown-frozen' tag the rest of the formatter keys on."
  (when (< start end)
    (put-text-property start end 'face 'dsh-emacs-markdown-source-block)
    (add-text-properties start end
                         `(dsh-emacs-markdown-frozen t
                           dsh-emacs-non-trimmable t
                           rear-nonsticky (dsh-emacs-markdown-frozen
                                           dsh-emacs-non-trimmable)
                           yank-handler (dsh-emacs-markdown--yank-plain)
                           line-prefix ,prefix
                           wrap-prefix ,prefix))))

(defun dsh-emacs-markdown--find-block-closer (start fence)
  "Return (START . END) of the fence line at or after START closing FENCE.
FENCE is the backtick count of the opening fence; a shorter run inside the
body is body text, so only a line with at least that many backticks closes.
The returned END includes the line's trailing newline.  Nil when the block is
still open."
  (save-excursion
    (goto-char start)
    (let (found)
      (while (and (not found)
                  (re-search-forward
                   (rx bol (zero-or-more blank) (group (>= 3 "`"))
                       (zero-or-more blank) (or "\n" eol))
                   nil t))
        (when (>= (- (match-end 1) (match-beginning 1)) fence)
          (setq found (cons (match-beginning 0) (match-end 0)))))
      found)))

(defun dsh-emacs-markdown--open-source-block (open-start lang fence stream-state)
  "Open the still-streaming fenced block at OPEN-START as a card.
LANG is the fence's language tag, FENCE its backtick count.  The card chrome
is written NOW — before any body line is displayed — so the body streams into
a settled layout: no line break is ever inserted into text the user has
already seen.  The body stays raw, styled by properties only (new body lines
are styled by `dsh-emacs-render--flush-stream'), and the closing fence
finalizes the block through `--close-source-block'."
  (let* ((line-end (save-excursion (goto-char open-start)
                                   (line-beginning-position 2)))
         (prefix (dsh-emacs-markdown--source-block-prefix))
         (heading (dsh-emacs-markdown--source-block-header lang prefix))
         (carried (dsh-emacs-markdown--carry-properties open-start)))
    (delete-region open-start line-end)
    (goto-char open-start)
    (insert heading)
    (let ((body-start (point)))
      (when carried
        (add-text-properties open-start body-start carried))
      (dsh-emacs-markdown--apply-source-block-body body-start (point-max) prefix)
      ;; `plist-put', not `setf (plist-get ...)': the latter rebuilds a plist
      ;; with an absent key instead of extending the caller's state.
      (plist-put stream-state :open-block
                 (list :lang lang :fence fence :prefix prefix
                       ;; Insertion type nil: the body is appended at the
                       ;; stream's end, which is this marker's position while
                       ;; the body is empty — it must stay at the body's start.
                       :body-start (copy-marker body-start nil)))
      (plist-put stream-state :closed nil))))

(defun dsh-emacs-markdown--release-open-block (stream-state)
  "Drop STREAM-STATE's open source block and release its markers.
Used when the block is finalized and whenever a stream state is reset: the
block's identity is only valid for the generation of scan markers it was
opened with."
  (let ((open (plist-get stream-state :open-block)))
    (when open
      (dolist (key '(:body-start :styled-end))
        (let ((marker (plist-get open key)))
          (when (markerp marker) (set-marker marker nil))))))
  (plist-put stream-state :open-block nil)
  (plist-put stream-state :closed nil))

(defun dsh-emacs-markdown--close-source-block
    (stream-state open highlight-blocks closer)
  "Finalize OPEN, the source block STREAM-STATE holds open.
The body above the closing fence already streamed raw inside the card, so
this only consumes the closing fence line, appends the bottom panel line and
layers the language's face properties — all at the buffer's tail.  CLOSER is
the (START . END) of that fence line, or nil when the block has none (the
message ended inside it); the body then runs to the end of the ready range."
  (let* ((lang (plist-get open :lang))
         (prefix (plist-get open :prefix))
         (body-marker (plist-get open :body-start))
         (body-start (and (markerp body-marker)
                          (eq (marker-buffer body-marker) (current-buffer))
                          (marker-position body-marker)))
         (body-end (and body-start
                        (if closer
                            ;; Content ends at the newline before the closer.
                            (max body-start (1- (car closer)))
                          ;; Unfinished block: drop a trailing newline only.
                          (let ((end (point-max)))
                            (if (and (> end body-start)
                                     (eq (char-before end) ?\n))
                                (1- end)
                              end))))))
    (when (and body-start body-end (>= body-end body-start))
      (when highlight-blocks
        (dsh-emacs-markdown--apply-faces-from
         (dsh-emacs-markdown--highlight-code
          (buffer-substring-no-properties body-start body-end) lang)
         body-start))
      (put-text-property body-start body-end
                         'dsh-emacs-markdown-source-block-body t)
      ;; Consume the closing fence line before appending the bottom panel
      ;; line, so both land at the tail and nothing above them moves.
      (when closer
        (delete-region (car closer) (cdr closer)))
      (save-excursion
        (when (and (< body-end (point-max))
                   (eq (char-after body-end) ?\n))
          (goto-char (1+ body-end))
          (insert (dsh-emacs-markdown--source-block-vpad-line prefix)))))
    (dsh-emacs-markdown--release-open-block stream-state)))

(cl-defun dsh-emacs-markdown--style-source-blocks (&key (highlight-blocks t) stream-state)
  "Strip fenced code block markup and syntax-highlight the body.

For each complete `\\`\\`\\`LANG' / `\\`\\`\\`' fenced block,
the opening and closing fence lines are deleted from the buffer.
The body text stays in place with face properties from LANG's
major mode (when loadable) and a `dsh-emacs-markdown-frozen t' text
property tagging it as rendered output.  That tag is read back
as an avoid-range on subsequent calls, so the body is never
re-processed as inline markup even though its surrounding
fences are gone.

Open / streaming fences (no closing line yet) are left alone.

When HIGHLIGHT-BLOCKS is nil, fences are still stripped and the
action label inserted, but the body is left un-fontified (no
language-mode keyword colours).  Useful when the caller wants the
panel layout without paying the syntax-highlighting cost.

For example, the buffer:

  ```elisp
  (message \"hi\")
  ```

becomes:

  (message \"hi\")

with `emacs-lisp-mode' face properties on the body and a
`dsh-emacs-markdown-frozen' tag covering those same chars.

With STREAM-STATE, a fence that is still open when the ready range ends is
rendered eagerly: its card chrome is written before any body line has been
displayed, and the body streams raw inside it (see `--open-source-block').
The open block then belongs to the stream state — `replace-markup' styles its
body and finalizes it — so this pass only ever sees the opening fence."
  (let ((case-fold-search nil))
    (goto-char (point-min))
    ;; Group 2 captures the opening backtick run; `backref' on the
    ;; closer matches the same literal run, so a 4-backtick outer
    ;; fence requires a 4-backtick close — a 3-backtick line inside
    ;; is just body.  Note this is slightly tighter than CommonMark
    ;; (which permits close > open), but every-LLM-I've-seen emits
    ;; matched counts, so the simplification is worth it.
    (while (re-search-forward
            (rx (group bol (zero-or-more blank)
                       (group (>= 3 "`"))
                       (zero-or-more blank)
                       (group (zero-or-more (or alphanumeric "-" "+" "#")))
                       (zero-or-more blank) "\n")
                (group (*? anychar))
                "\n"
                (group bol (zero-or-more blank)
                       (backref 2)
                       (zero-or-more blank) (or "\n" eol)))
                nil t)
      (let* ((open-start (match-beginning 1))
             (open-end (match-end 1))
             (lang (buffer-substring-no-properties (match-beginning 3)
                                                   (match-end 3)))
             (body-start (copy-marker (match-beginning 4)))
             (body-end (copy-marker (match-end 4)))
             (close-start (match-beginning 5))
             (close-end (match-end 5))
             (highlighted (when highlight-blocks
                            (dsh-emacs-markdown--highlight-code
                             (buffer-substring-no-properties body-start body-end)
                             lang))))
        ;; Delete in reverse position order so earlier offsets stay
        ;; valid; body markers adjust automatically.
        (delete-region close-start close-end)
        (delete-region open-start open-end)
        ;; Seed the bg panel on body chars first, then layer language
        ;; font-lock faces on top — the foreground colors take priority
        ;; per glyph while the `:extend t' background fills the gaps
        ;; and reaches the right edge of the window.  Include the
        ;; trailing `\\n' (the one that sat between body and close
        ;; fence, preserved by the deletes above): `:extend t' only
        ;; extends the background when the face is in effect at
        ;; end-of-line, so without the `\\n' carrying the face the
        ;; last body line's bg would stop at the last content char.
        (let ((body-bg-end (min (1+ (marker-position body-end))
                                (point-max)))
              ;; `line-prefix' / `wrap-prefix' visually inset each
              ;; rendered line: 2 plain cols then 2 bg-tinted cols.
              ;; Copying chars out of the block yanks raw source with
              ;; no leading indentation.  `wrap-prefix' handles long
              ;; lines that wrap.  Splitting the prefix this way keeps
              ;; the panel from running hard to the window's left edge
              ;; while still drawing a clear tinted gutter.
              (prefix (concat "  "
                              (propertize
                               "  " 'face
                               'dsh-emacs-markdown-source-block))))
          (put-text-property (marker-position body-start) body-bg-end
                             'face 'dsh-emacs-markdown-source-block)
          (dsh-emacs-markdown--apply-faces-from highlighted
                                                  (marker-position body-start))
          (add-text-properties (marker-position body-start) body-bg-end
                               `(dsh-emacs-markdown-frozen t
                                                             dsh-emacs-non-trimmable t
                                                             rear-nonsticky (dsh-emacs-markdown-frozen
                                                                             dsh-emacs-non-trimmable)
                                                             line-prefix ,prefix
                                                             wrap-prefix ,prefix))
          ;; Insert an actionable "LANG ⧉" / "snippet ⧉" label and the
          ;; surrounding panel padding as REAL BUFFER TEXT — no
          ;; `display' properties (which previously caused the body's
          ;; first char to be hidden / clipped, see #597 "Make code
          ;; block label actual buffer text"), no overlays.  Layout
          ;; relative to the original body: `<vpad>\\n<label>\\n\\n
          ;; <body>\\n<vpad>\\n', where each padding `\\n' carries the
          ;; panel bg face so its line renders as a tinted blank line.
          ;; RET or mouse-1 on the label kills the body to the kill
          ;; ring.  `content-start' uses insertion-type t so it stays
          ;; AFTER the inserted prefix, giving the kill-action a
          ;; stable pointer to body content even though `body-start'
          ;; itself collapses to the leading vpad's first char.
          ;; After insertion we carry the body's caller-set properties
          ;; (`invisible', agent-shell-ui block/section markers,
          ;; `read-only', etc.) onto the inserted chars — propertize'd
          ;; inserts ignore stickiness, and without this the inserted
          ;; prefix punches a hole in the caller's contiguous block
          ;; range and breaks toggle/replace operations.
          (let* ((content-start (copy-marker (marker-position body-start) t))
                 (header (dsh-emacs-markdown--source-block-header lang prefix))
                 (carried (dsh-emacs-markdown--carry-properties body-start)))
            (goto-char body-start)
            (insert header)
            (when carried
              (add-text-properties (marker-position body-start)
                                   (marker-position content-start)
                                   carried))
            ;; Tag body content so the label's copy action can locate
            ;; it by text property, survives a propertized copy into
            ;; another buffer (e.g. viewport).
            (put-text-property (marker-position content-start)
                               (marker-position body-end)
                               'dsh-emacs-markdown-source-block-body t)
            ;; Bottom vpad: insert a single tinted `\\n' AFTER the
            ;; body's trailing newline so the panel ends on a blank
            ;; tinted line below the last body line.  body-end
            ;; (insertion-type nil) stays put across this insert; the
            ;; vpad lives at [body-end, body-end+1) within the buffer.
            (save-excursion
              (when (and (< (marker-position body-end) (point-max))
                         (eq (char-after (marker-position body-end)) ?\n))
                (goto-char (1+ (marker-position body-end)))
                (let ((vpad-start (point)))
                  (insert (dsh-emacs-markdown--source-block-vpad-line prefix))
                  (when carried
                    (add-text-properties vpad-start (point) carried)))))
            ;; Move point past the body so the outer `re-search-forward'
            ;; loop doesn't backtrack into body content (e.g. shorter
            ;; inner fences inside a wider outer fence).
            (goto-char (marker-position body-end))))))
      ;; Everything complete has been rendered.  A fence that is still open at
      ;; the end of the ready range is rendered eagerly when a live stream is
      ;; attached, so its chrome lands before its body is displayed.  The
      ;; stream scanner holds its opening line in :pending / :kind.
      (when (and stream-state
                 (integerp (plist-get stream-state :kind)))
        (let ((pos (plist-get stream-state :pending)))
          (when (markerp pos)
            (save-excursion
              (goto-char (marker-position pos))
              (when (looking-at
                     (rx (zero-or-more blank)
                         (group (>= 3 "`"))
                         (zero-or-more blank)
                         (group (zero-or-more (or alphanumeric "-" "+" "#")))))
                (dsh-emacs-markdown--open-source-block
                 (point)
                 (match-string-no-properties 2)
                 (- (match-end 1) (match-beginning 1))
                 stream-state))))))))

(defconst dsh-emacs-markdown--table-line-regexp
  (rx line-start
      (zero-or-more (any " \t"))
      "|"
      (one-or-more (not (any "\n")))
      "|"
      (zero-or-more (any " \t"))
      line-end)
  "Regexp matching a single line of a markdown table.")

(defconst dsh-emacs-markdown--table-pending-line-regexp
  (rx line-start (zero-or-more (any " \t")) "|")
  "Lenient regexp matching a line that might still be streaming into
a table row — anything starting with `|' (after optional leading
whitespace).  Used by `--extending-table-start' so the watermark
can back off past a partial separator like `|---|---|----' that
hasn't grown its closing `|' yet.")

(defconst dsh-emacs-markdown--table-separator-regexp
  (rx line-start
      (zero-or-more (any " \t"))
      "|"
      (one-or-more (or "-" ":" "|" " " "\t"))
      "|"
      (zero-or-more (any " \t"))
      line-end)
  "Regexp matching a table separator row (e.g. `|---|---|').")

(cl-defun dsh-emacs-markdown--find-tables (&key avoid-ranges)
  "Return tables to (re-)render in current buffer.

Each element is an alist with keys :start, :end (the region to
replace), and :source (the markdown table source — a propertized
string — that should be rendered into that region).

Two flavours of region are collected:

  - Pure ASCII tables: 2 or more consecutive `|...|' lines, not
    in a frozen region.  A `|---|...' separator row is optional
    — when present it splits header from data; when absent all
    rows are rendered as data.

  - Rendered table + extension: a previously-rendered table
    carries its original source on each char via the
    `dsh-emacs-markdown-table-source' property.  Chars immediately
    after the rendered region are folded back in: characters up
    to the next `\\n' are continuation of the rendered table's
    last source row (i.e. a chunk boundary that split a row mid-
    cell), and any complete `|...|' lines that follow extend the
    table with new rows.  The combined source is stashed and the
    region is re-rendered.

A rendered table with no extension is skipped — re-rendering
unchanged source is a no-op."
  ;; agent-shell tags its body chars with `field output' while the
  ;; `\\n's between rows may not carry the same field value; without
  ;; this binding, `forward-line' / `line-end-position' would stop at
  ;; those field boundaries and silently truncate table rows.
  (let ((inhibit-field-text-motion t)
        (tables '())
        (pos (point-min)))
    (save-excursion
      (while (< pos (point-max))
        (goto-char pos)
        (cond
         ;; Skip past any avoid-range containing POS in one hop —
         ;; otherwise multi-line ranges (open fences, big rendered
         ;; spans) make us walk every line just to fall through.
         ;; Query with `[pos, pos+1)' so a range whose half-open
         ;; exclusive END equals POS doesn't match (would otherwise
         ;; setq POS back to itself → infinite loop).
         ((let ((avoid (dsh-emacs-markdown--in-avoid-range-p
                        pos (1+ pos) avoid-ranges)))
            (when avoid (setq pos (cdr avoid)) t)))
         ((get-text-property pos 'dsh-emacs-markdown-table-source)
          (let* ((stashed (get-text-property pos 'dsh-emacs-markdown-table-source))
                 (rendered-end (or (next-single-property-change
                                    pos 'dsh-emacs-markdown-table-source
                                    nil (point-max))
                                   (point-max)))
                 (trailing-end rendered-end))
            ;; Scan forward from rendered-end accumulating chars that
            ;; extend the rendered table: first any continuation chars
            ;; on the same physical line (a chunk boundary that split
            ;; a row mid-cell), then complete table rows after the
            ;; next `\n'.  Both kinds end up in one substring that
            ;; `concat'-ing onto STASHED yields valid markdown,
            ;; because the trailing substring's own `\n's handle the
            ;; row boundaries.
            (save-excursion
              (goto-char rendered-end)
              (when (and (< (point) (point-max))
                         (not (eq (char-after) ?\n)))
                (end-of-line)
                (setq trailing-end (point)))
              (when (and (< (point) (point-max))
                         (eq (char-after) ?\n))
                (forward-char 1)
                (while (and (not (eobp))
                            (looking-at dsh-emacs-markdown--table-line-regexp)
                            (not (get-text-property (point)
                                                    'dsh-emacs-markdown-frozen))
                            (not (dsh-emacs-markdown--in-avoid-range-p
                                  (point) (line-end-position) avoid-ranges)))
                  (setq trailing-end (line-end-position))
                  (forward-line 1))))
            (if (> trailing-end rendered-end)
                (let ((combined (concat stashed
                                        (buffer-substring rendered-end
                                                          trailing-end))))
                  (push `((:start . ,pos)
                          (:end . ,trailing-end)
                          (:source . ,combined))
                        tables)
                  (setq pos trailing-end))
              ;; Nothing to fold — re-rendering unchanged source would
              ;; be a no-op, so skip past the rendered region.
              (setq pos rendered-end))))
         ((and (looking-at dsh-emacs-markdown--table-line-regexp)
               (not (get-text-property pos 'dsh-emacs-markdown-frozen)))
          (let ((table-start pos)
                (table-end nil)
                (row-count 0))
            ;; Greedily consume rows that match the table regex.  Mid-
            ;; stream chunk boundaries that split a row are handled by
            ;; the streaming-extension branch above, which folds
            ;; continuation chars back into the rendered table's last
            ;; row on the next render.  AVOID-RANGES (e.g. an open
            ;; fenced block whose closing fence hasn't streamed in
            ;; yet) keeps the contained rows raw.
            (while (and (not (eobp))
                        (looking-at dsh-emacs-markdown--table-line-regexp)
                        (not (get-text-property (point)
                                                'dsh-emacs-markdown-frozen))
                        (not (dsh-emacs-markdown--in-avoid-range-p
                              (point) (line-end-position) avoid-ranges)))
              (setq table-end (line-end-position))
              (setq row-count (1+ row-count))
              (forward-line 1))
            ;; >=2 pipe rows is enough to render; a separator
            ;; (`|---|...') is not required.  When present it splits
            ;; header from data (and styles the header).  When absent
            ;; all rows are data.
            (when (>= row-count 2)
              (push `((:start . ,table-start)
                      (:end . ,table-end)
                      (:source . ,(buffer-substring table-start table-end)))
                    tables))
            ;; If we matched table rows, `table-end' is past them.
            ;; Otherwise advance to the next line — the table regex
            ;; needs `bol' to match, so scanning the rest of this line
            ;; char-by-char can never produce a hit.
            (setq pos (or table-end
                          (progn (forward-line 1) (point))))))
         (t
          ;; No table-source here and no table starts at this position.
          ;; The table regex requires `bol', so jump straight to the
          ;; next line start rather than crawling each char.
          (forward-line 1)
          (setq pos (point))))))
    (nreverse tables)))

(defun dsh-emacs-markdown--parse-table-row (start end)
  "Parse table row from START to END into cells.

Returns a list of alists with :start, :end, :content for each
cell, where :content carries any text properties applied by the
earlier passes (bold, italic, inline-code, link, etc.).

A `|' is treated as a cell separator unless it (a) is preceded by
a `\\' escape, or (b) carries `dsh-emacs-markdown-frozen' — in which
case it lives inside a region one of our passes has already
rendered (e.g. inline-code body containing a literal `|') and
isn't a real delimiter.  We deliberately don't check `face' so
that pipes faced by external font-lock (markdown-mode, etc.)
are still parsed as cell separators."
  (let ((cells '()))
    (save-excursion
      (goto-char start)
      (when (looking-at (rx (zero-or-more (any " \t")) "|"))
        (goto-char (match-end 0)))
      (let ((cell-start (point)))
        (while (< (point) end)
          (if (re-search-forward (rx (any "|\\")) end t)
              (let ((ch (char-before))
                    (pipe-pos (1- (point))))
                (cond
                 ((and (eq ch ?|)
                       (not (get-text-property pipe-pos
                                               'dsh-emacs-markdown-frozen)))
                  (let ((cell-end pipe-pos))
                    (push `((:start . ,cell-start)
                            (:end . ,cell-end)
                            (:content . ,(string-trim
                                          (buffer-substring
                                           cell-start cell-end))))
                          cells)
                    (setq cell-start (point))))
                 ((eq ch ?\\)
                  (when (< (point) end) (forward-char 1)))))
            (goto-char end)))))
    (nreverse cells)))

(defvar dsh-emacs-markdown--table-metrics nil
  "Measurements shared only during one table render.
A plist with :space, :heights and :faces slots; nil outside a render.
Render-scoped ownership avoids stale values after font or window changes.")

(declare-function string-pixel-width "subr-x" (string &optional buffer))

(defun dsh-emacs-markdown--table-measure-string (str window)
  "Return the full pixel width of STR using WINDOW's font context.
Measure outside the destination buffer so its change ticks stay intact.
Before Emacs 29, temporarily display the probe in WINDOW, restoring the
window configuration even on error."
  ;; The BUFFER argument preserving face remapping was added in Emacs 31.
  (if (and (>= emacs-major-version 31) (fboundp 'string-pixel-width))
      (with-selected-window window
        (string-pixel-width str (window-buffer window)))
    (with-selected-window window
      (let ((source (current-buffer)))
        (with-temp-buffer
          (dolist (variable '(face-remapping-alist char-property-alias-alist
                              default-text-properties))
            (set (make-local-variable variable)
                 (buffer-local-value variable source)))
          (insert str)
          (if (and (>= emacs-major-version 29) (fboundp 'buffer-text-pixel-size))
              (car (buffer-text-pixel-size (current-buffer) window t))
            ;; This saves the selected frame, which must be WINDOW's frame.
            (save-window-excursion
              (set-window-buffer window (current-buffer))
              (car (window-text-pixel-size window (point-min) (point-max) t)))))))))

(defun dsh-emacs-markdown--text-has-image-p (text)
  "Return non-nil if TEXT carries a `display' image property."
  (let ((pos 0)
        (len (length text))
        (found nil))
    (while (and (not found) (< pos len))
      (let ((display (get-text-property pos 'display text)))
        (when (and (consp display) (eq (car display) 'image))
          (setq found t)))
      (setq pos (or (next-single-property-change pos 'display text len) len)))
    found))

(defun dsh-emacs-markdown--image-pixel-width (image frame)
  "Return the pixel width of IMAGE on FRAME, or nil."
  (condition-case nil
      (car (image-size image t frame))
    (error nil)))

(defun dsh-emacs-markdown--table-measure-pixels (str window)
  "Return the pixel width of STR in WINDOW, accounting for image display.
Non-image runs use `dsh-emacs-markdown--table-measure-string'; image
runs use `image-size', so a formula rendered as an image is measured
by its real pixel width rather than the raw LaTeX source length."
  (if (not (dsh-emacs-markdown--text-has-image-p str))
      (dsh-emacs-markdown--table-measure-string str window)
    (let ((total 0)
          (pos 0)
          (len (length str))
          (frame (and window (window-live-p window) (window-frame window))))
      (while (< pos len)
        (let* ((display (get-text-property pos 'display str))
               (next (or (next-single-property-change pos 'display str len) len)))
          (setq total
                (+ total
                   (if (and (consp display) (eq (car display) 'image))
                       (or (dsh-emacs-markdown--image-pixel-width display frame) 0)
                     (dsh-emacs-markdown--table-measure-string
                      (substring str pos next) window))))
          (setq pos next)))
      total)))

(defun dsh-emacs-markdown--table-char-pixel-width (window)
  "Return the pixel width of a space in WINDOW, shared within this render."
  (or (plist-get dsh-emacs-markdown--table-metrics :space)
      (let ((width (dsh-emacs-markdown--table-measure-string " " window)))
        (when dsh-emacs-markdown--table-metrics
          (setf (plist-get dsh-emacs-markdown--table-metrics :space) width))
        width)))

(defconst dsh-emacs-markdown--table-min-height-scale 0.75
  "Minimum height scale factor.
Characters needing more aggressive scaling than this are left
unscaled — shrinking text below 75% makes it unreadable.  This
allows emoji (~0.77) and CJK (~0.90) through while skipping
scripts with tall ascenders/descenders like Arabic (~0.63).")

(declare-function buffer-text-pixel-size "xdisp.c"
                  (&optional buffer window x-limit y-limit))

(defun dsh-emacs-markdown--table-measure-line-height (window str)
  "Return the rendered pixel height of STR in WINDOW's font context.
Emacs 29 can measure an undisplayed buffer; older versions preserve the
window configuration around a temporary buffer display."
  (let ((source (window-buffer window)))
    (with-temp-buffer
      (dolist (variable '(face-remapping-alist char-property-alias-alist
                          default-text-properties))
        (set (make-local-variable variable) (buffer-local-value variable source)))
      (insert str)
      (if (fboundp 'buffer-text-pixel-size)
          (cdr (buffer-text-pixel-size (current-buffer) window t))
        (save-window-excursion
          (set-window-buffer window (current-buffer))
          (cdr (window-text-pixel-size window (point-min) (point-max) t)))))))

(defun dsh-emacs-markdown--table-char-height-scale (char window)
  "Return the display height scale needed for CHAR, or nil if none.

Color emoji and CJK glyphs typically render taller than the default
line height, which makes cells containing them taller than ASCII-only
cells in the same row.  When a table has rows of mixed glyph types,
the vertical borders end up at different y-positions and the
column lines look broken.  Scaling tall glyphs down via the
`display' `height' property forces a uniform line height across
all rows so borders connect cleanly.

The needed scale is just `default-h / char-h' — the factor that
brings the glyph back to the default height in WINDOW.
Results are shared within the current table render."
  (let* ((cache (plist-get dsh-emacs-markdown--table-metrics :heights))
         (cached (if cache (gethash char cache 'miss) 'miss)))
    (if (eq cached 'miss)
        (let* ((default-h
                (or (and cache (gethash 'default cache))
                    (let ((height (dsh-emacs-markdown--table-measure-line-height
                                   window "A")))
                      (when cache (puthash 'default height cache))
                      height)))
               (char-h (dsh-emacs-markdown--table-measure-line-height
                        window (string char)))
               (scale (when (> char-h default-h)
                        (let ((ratio (/ (float default-h) char-h)))
                          (and (>= ratio dsh-emacs-markdown--table-min-height-scale)
                               ratio)))))
          (when cache (puthash char scale cache))
          scale)
      cached)))

(defun dsh-emacs-markdown--table-apply-height-scaling (str window)
  "Add display height scaling to tall characters in STR.
Returns a new string with `display' `(height N)' on glyphs that
would otherwise cause uneven row heights — emoji, CJK, etc.
ASCII-only strings short-circuit and are returned unchanged.
WINDOW supplies the font context."
  (if (or (not (window-live-p window))
          (not (display-graphic-p (window-frame window)))
          (string-match-p (rx bos (* ascii) eos) str)
          (dsh-emacs-markdown--text-has-image-p str))
      str
    (let ((result (copy-sequence str))
          (len (length str)))
      (dotimes (i len)
        (let* ((ch (seq-elt result i))
               (scale (unless (< ch 128)
                        (dsh-emacs-markdown--table-char-height-scale ch window))))
          ;; Also scale a base char that's about to be widened by VS-16
          ;; (forces emoji presentation, which is what makes ⚠ become ⚠️).
          (unless scale
            (when (and (< (1+ i) len)
                       (= (seq-elt result (1+ i)) #xFE0F))
              (setq scale (dsh-emacs-markdown--table-char-height-scale
                           #xFE0F window))))
          (when scale
            (put-text-property i (1+ i) 'display
                               `(height ,scale)
                               result))))
      result)))

(cl-defun dsh-emacs-markdown--table-display-width (&key str window)
  "Return display width of STR in character units.

ASCII content with no face properties uses the cheap
`string-width'.  Non-ASCII content, or ASCII content carrying a
`face' property (whose font may render at a different pixel
width — e.g. a theme styling inline-code with a wider family),
uses full pixel measurement so column widths reflect
the actual rendered pixel width rather than a `string-width'
approximation.  Mixing the two paths within a column (some rows
ASCII-padded, some pixel-padded) accumulates fractional drift on
the right edge of the column and visibly misaligns the vertical
pipes between rows."
  (if (and window
           (window-live-p window)
           (fboundp 'window-text-pixel-size)
           (display-graphic-p (window-frame window))
           (or (not (string-match-p (rx bos (* ascii) eos) str))
               (dsh-emacs-markdown--text-has-face-p str)
               (dsh-emacs-markdown--text-has-image-p str)))
      (condition-case nil
          (let ((char-px (dsh-emacs-markdown--table-char-pixel-width window))
                (real-px (dsh-emacs-markdown--table-measure-pixels str window)))
            (ceiling (/ (float real-px) char-px)))
        (error (string-width str)))
    (string-width str)))

(cl-defun dsh-emacs-markdown--table-longest-word (&key str window)
  "Return display width of longest word in STR.
Uses `dsh-emacs-markdown--table-display-width' so non-ASCII words
get accurate measurement when WINDOW is given."
  (if (or (null str) (string-empty-p str))
      0
    (let ((words (split-string str "[ \t\n]+" t)))
      (if words
          (apply #'max
                 (mapcar (lambda (w)
                           (dsh-emacs-markdown--table-display-width
                            :str w :window window))
                         words))
        0))))

(defun dsh-emacs-markdown--table-total-width (widths)
  "Return total rendered width for a table with column WIDTHS.
Accounts for borders and padding (`| X | Y |' = 2 padding +
1 pipe per column, plus one leading pipe)."
  (+ 1 (seq-reduce (lambda (acc w) (+ acc w 3)) widths 0)))

(defun dsh-emacs-markdown--table-allocate-widths (natural-widths min-widths target)
  "Shrink NATURAL-WIDTHS proportionally to fit TARGET, respecting MIN-WIDTHS."
  (let* ((total (dsh-emacs-markdown--table-total-width natural-widths))
         (excess (- total target)))
    (if (<= excess 0)
        natural-widths
      (let* ((shrinkable (seq-mapn (lambda (w m) (max 0 (- w m)))
                                   natural-widths min-widths))
             (total-shrinkable (seq-reduce #'+ shrinkable 0)))
        (if (<= total-shrinkable 0)
            min-widths
          (let ((ratio (min 1.0 (/ (float excess) total-shrinkable))))
            (seq-mapn (lambda (w m s)
                        (max m (floor (- w (* s ratio)))))
                      natural-widths min-widths shrinkable)))))))

(defun dsh-emacs-markdown--text-has-face-p (text)
  "Return non-nil if TEXT carries any `face' text property.
Used to decide whether table cell measurement / wrap must take the
pixel-accurate path: a face like `dsh-emacs-markdown-inline-code'
that pulls in a different font family or weight can render at a
different pixel width than `string-width' reports."
  (or (get-text-property 0 'face text)
      (next-single-property-change 0 'face text)))

(defun dsh-emacs-markdown--table-face-width-ratio (face window)
  "Return pixel-width ratio of FACE-styled text vs unfaced text in WINDOW.
A ratio of 1.0 means FACE doesn't affect rendered char width.
Shared per face within the current table render.

Ratios are always positive floats, so `nil' from `gethash' reliably
means \"not cached yet\" — no sentinel needed."
  (let ((cache (plist-get dsh-emacs-markdown--table-metrics :faces)))
    (or (and cache (gethash face cache))
        (let* ((sample "MMMMMMMMMM")
               (plain-px (dsh-emacs-markdown--table-measure-string
                          sample window))
               (ratio (if (zerop plain-px) 1.0
                        (/ (float (dsh-emacs-markdown--table-measure-string
                                   (propertize sample 'face face) window))
                           plain-px))))
          (when cache (puthash face ratio cache))
          ratio))))

(cl-defun dsh-emacs-markdown--table-wrap-char-width (text pos &optional window)
  "Return the display width contribution of the char at POS in TEXT.

Mostly `char-width', but with one correction: U+FE0F VARIATION
SELECTOR-16 forces emoji presentation on the preceding char,
widening that glyph to 2 cells (e.g. `⚠' alone renders 1 col,
`⚠\\uFE0F' / `⚠️' renders 2).  `char-width' reports 1 for `⚠' and
0 for VS-16 — summing to 1 — even though the combined grapheme
takes 2 cells.  We compensate by attributing width 1 to VS-16
itself so the running total over the grapheme equals 2.

When WINDOW is a live graphic window and the char carries a `face'
property, the result is scaled by the face's measured pixel-width
ratio (see `dsh-emacs-markdown--table-face-width-ratio') so wrap
decisions match the rendered width.  This catches themes where
inline-code or bold faces pull in a wider/narrower font and the
unscaled `char-width' undercounts — letting an N-char wrap line
overflow an N-cell column and push the right pipe out of line."
  (let* ((ch (seq-elt text pos))
         (base (if (= ch #xFE0F) 1 (char-width ch))))
    (if-let* ((face (and window
                         (window-live-p window)
                         (display-graphic-p (window-frame window))
                         (fboundp 'window-text-pixel-size)
                         (get-text-property pos 'face text))))
        (condition-case nil
            (* base (dsh-emacs-markdown--table-face-width-ratio
                     face window))
          (error base))
      base)))

(cl-defun dsh-emacs-markdown--table-wrap-text (text width &optional window)
  "Wrap TEXT to fit within WIDTH, returning a list of lines.
Preserves text properties across wrapped lines.

Uses the VS-16-aware width helper so that emoji presentation
sequences (`⚠️') count as their actual rendered width (2 cells)
rather than the `string-width' approximation (1 cell), which
would otherwise let a 9-rendered-col cell fit inside a 8-col
column and overflow the table border on render.

When WINDOW is a live graphic window, char widths also factor in
any `face' property's pixel-width ratio so wrap lines fit the
column in pixel terms — themes that style inline-code with a
different font would otherwise produce wrap lines whose pixel
width exceeds the column budget, drifting the right pipe."
  (if (or (dsh-emacs-markdown--text-has-image-p text)
          (null text)
          (string-empty-p text))
      (list (or text ""))
    (let* ((len (length text))
           (widths (make-vector len 0))
           (total 0)
           (selectors 0))
      ;; Reuse each face-aware measurement for the fit check and wrapping,
      ;; including characters revisited after backing up to a word boundary.
      (dotimes (i len)
        (let ((char-width (dsh-emacs-markdown--table-wrap-char-width text i window)))
          (aset widths i char-width)
          (setq total (+ total char-width)))
        (when (= (aref text i) #xFE0F)
          (setq selectors (1+ selectors))))
      (if (<= total (- width selectors))
          (list text)
        (let ((lines nil)
              (pos 0))
          (while (< pos len)
            ;; Greedily consume chars using the measured widths.
            (let ((end-pos pos)
                  (line-width 0))
              (while (and (< end-pos len)
                          (<= (+ line-width (aref widths end-pos)) width))
                (setq line-width (+ line-width (aref widths end-pos))
                      end-pos (1+ end-pos)))
              ;; A glyph wider than the column must still make progress.
              (when (= end-pos pos)
                (setq end-pos (1+ pos)))
              ;; Prefer the last whitespace within [pos, end-pos).
              (let ((break-pos end-pos))
                (when (< end-pos len)
                  (let ((scan (1- end-pos)))
                    (while (and (> scan pos)
                                (not (memq (aref text scan) '(?\s ?\t))))
                      (setq scan (1- scan)))
                    (when (> scan pos)
                      (setq break-pos (1+ scan)))))
                (push (string-trim-right (substring text pos break-pos)) lines)
                (setq pos break-pos)
                (while (and (< pos len)
                            (memq (aref text pos) '(?\s ?\t)))
                  (setq pos (1+ pos))))))
          (nreverse lines))))))

(cl-defun dsh-emacs-markdown--pad-table-string (&key str width window force-pixel)
  "Pad STR with spaces to reach WIDTH columns.

ASCII-only strings take the cheap `string-width' + spaces path.
Any non-ASCII content (single-codepoint emoji, CJK, ZWJ
sequences, regional-indicator flags, VS-16 emoji) routes through
pixel-accurate measurement.  Mixing the two paths within a
column accumulates fractional drift between rows and visibly
misaligns the right-edge pipes.

When FORCE-PIXEL is non-nil, the pixel path is taken regardless of
STR's content.  Callers use this to keep all wrapped lines of one
multi-line cell on the same path — otherwise a wrapped cell that
splits non-ASCII content (e.g. an em dash) onto one line and pure
ASCII content onto another would render those continuation lines
via different paths and drift sub-pixel on their right edge."
  (if (and window
           (window-live-p window)
           (fboundp 'window-text-pixel-size)
           (display-graphic-p (window-frame window))
           (or force-pixel
               (not (string-match-p (rx bos (* ascii) eos) str))
               (dsh-emacs-markdown--text-has-face-p str)
               (dsh-emacs-markdown--text-has-image-p str)))
      (condition-case nil
          (let* ((char-px (dsh-emacs-markdown--table-char-pixel-width window))
                 (target-px (* width char-px))
                 (content-px (dsh-emacs-markdown--table-measure-pixels str window))
                 (pad-px (- target-px content-px)))
            (if (<= pad-px 0)
                str
              (let* ((full-spaces (floor (/ (float pad-px) char-px)))
                     (remaining-px (- pad-px (* full-spaces char-px))))
                (concat str
                        (make-string full-spaces ?\s)
                        (if (> remaining-px 0)
                            (propertize " " 'display
                                        `(space :width (,remaining-px)))
                          "")))))
        (error (dsh-emacs-markdown--pad-table-string-ascii :str str :width width)))
    (dsh-emacs-markdown--pad-table-string-ascii :str str :width width)))

(cl-defun dsh-emacs-markdown--pad-table-string-ascii (&key str width)
  "ASCII / fallback padding: append plain spaces to reach WIDTH columns."
  (let ((current (string-width str)))
    (if (>= current width)
        str
      (concat str (make-string (- width current) ?\s)))))

(defun dsh-emacs-markdown--make-table-separator-cell (width)
  "Return a separator-cell string of WIDTH dashes."
  (make-string width
               (if dsh-emacs-markdown-table-use-unicode-borders ?─ ?-)))

(defun dsh-emacs-markdown--insert-table-separator-row (col-widths)
  "Insert the rendered separator line for COL-WIDTHS at point."
  (let ((start (point))
        (unicode dsh-emacs-markdown-table-use-unicode-borders))
    (insert (if unicode "├" "|"))
    (let ((first t))
      (dolist (w col-widths)
        (unless first (insert (if unicode "┼" "|")))
        (setq first nil)
        (insert (dsh-emacs-markdown--make-table-separator-cell (+ w 2)))))
    (insert (if unicode "┤" "|"))
    (put-text-property start (point) 'face 'dsh-emacs-markdown-table-border)))

(cl-defun dsh-emacs-markdown--insert-table-data-row (&key processed-cells col-widths row-face window)
  "Insert the rendered data row at point, possibly multi-line.

PROCESSED-CELLS is the list of propertized cell strings.
COL-WIDTHS is the list of column widths.  ROW-FACE, when non-nil,
is layered on top of the row content (preserving inline faces).
WINDOW, when given, is forwarded to `dsh-emacs-markdown--pad-table-string'
for pixel-accurate padding of non-ASCII content.

Each cell on the first physical line of a wrapped row carries
`dsh-emacs-markdown-table-cell-start' on its leading padding char so
`dsh-emacs-markdown-table-next-cell' / `-previous-cell' can navigate
logical rows (skipping the visual continuation lines)."
  (let* ((pipe (propertize (if dsh-emacs-markdown-table-use-unicode-borders
                               "│" "|")
                           'face 'dsh-emacs-markdown-table-border))
         (wrapped (cl-mapcar
                   (lambda (cell width)
                     (dsh-emacs-markdown--table-wrap-text
                      cell width window))
                   processed-cells col-widths))
         ;; Per-cell "force pixel padding" flag, decided once from the
         ;; un-wrapped cell content and applied to every wrapped line
         ;; of that cell.  Without this, a cell whose wrap splits
         ;; non-ASCII content (e.g. an em dash) onto one line and pure
         ;; ASCII onto another would render those lines via different
         ;; padding paths and drift sub-pixel apart on their right edge.
         ;; Face-styled cells (e.g. inline-code) also need the pixel
         ;; path so padding pins the right edge to the column's pixel
         ;; budget — when a theme styles inline-code with a wider font
         ;; the ASCII path's `string-width' undercounts and the right
         ;; pipe drifts past the column boundary.
         (force-pixel-flags
          (mapcar (lambda (cell)
                    (or (not (string-match-p (rx bos (* ascii) eos) cell))
                        (dsh-emacs-markdown--text-has-face-p cell)
                        (dsh-emacs-markdown--text-has-image-p cell)))
                  processed-cells))
         (max-lines (apply #'max 1 (mapcar #'length wrapped))))
    ;; Insert each piece once instead of concatenating per cell, line and
    ;; row: every copy of a propertized string conses its interval list.
    (dotimes (line-idx max-lines)
      (unless (zerop line-idx) (insert "\n"))
      (insert pipe)
      (let ((first t))
        (cl-mapc
         (lambda (cell-lines width force-pixel)
           (unless first (insert pipe))
           (setq first nil)
           (let ((line (or (nth line-idx cell-lines) ""))
                 (start (point)))
             (insert " "
                     (dsh-emacs-markdown--pad-table-string
                      :str line :width width :window window
                      ;; Empty continuation lines have no content to
                      ;; measure — leaving them on the ASCII path avoids a
                      ;; wasted pixel measurement that some Emacs builds
                      ;; appear to mishandle for an empty range.
                      :force-pixel (and force-pixel
                                        (not (string-empty-p line))))
                     " ")
             (when row-face
               (add-face-text-property start (point) row-face t))
             ;; Mark first physical line of each cell as navigable —
             ;; continuation lines of a wrapped row aren't standalone
             ;; cells.  Tag the first content char (past the leading
             ;; padding space) so navigation lands cursor on the content
             ;; rather than the border-adjacent space.
             (when (and (zerop line-idx) (> (- (point) start) 1))
               (put-text-property (1+ start) (+ start 2)
                                  'dsh-emacs-markdown-table-cell-start t))))
         wrapped col-widths force-pixel-flags))
      (insert pipe))))

(cl-defun dsh-emacs-markdown--preprocess-table (&key rows window)
  "Parse cells in ROWS and compute natural column widths.
Returns an alist with `:natural-widths' and `:processed-rows'.

`:min-widths' (wrap-allocation widths from longest words) is no
longer computed here — it's only needed when the table has to be
allocated narrower than its natural total, and computing it for
every cell on every render is a substantial cost.  Callers that
need it should use `dsh-emacs-markdown--table-min-widths'.

When WINDOW is given, cell widths are measured with
pixel-accurate `dsh-emacs-markdown--table-display-width' so columns
containing emoji/CJK line up with the column's right border."
  (let ((widths nil)
        (processed-rows nil))
    (dolist (row rows)
      (if (map-elt row :separator)
          (push (cons row nil) processed-rows)
        (let ((cells (dsh-emacs-markdown--parse-table-row
                      (map-elt row :start) (map-elt row :end)))
              (col 0)
              (processed-cells nil))
          (dolist (cell cells)
            (let* ((processed (dsh-emacs-markdown--table-apply-height-scaling
                               (map-elt cell :content) window))
                   (dw (dsh-emacs-markdown--table-display-width
                        :str processed :window window)))
              (push processed processed-cells)
              (if (nth col widths)
                  (setf (nth col widths) (max (nth col widths) dw))
                (setq widths (append widths (list dw))))
              (setq col (1+ col))))
          (push (cons row (nreverse processed-cells)) processed-rows))))
    (list (cons :natural-widths widths)
          (cons :processed-rows (nreverse processed-rows)))))

(cl-defun dsh-emacs-markdown--table-min-widths (&key processed-rows window)
  "Return the minimum (longest-word) widths per column.
Called only when a table needs to be allocated narrower than its
natural total — see `dsh-emacs-markdown--render-table-source'."
  (let ((min-widths nil))
    (dolist (entry processed-rows)
      (let ((cells (cdr entry))
            (col 0))
        (dolist (processed cells)
          (let ((mw (dsh-emacs-markdown--table-longest-word
                     :str processed :window window)))
            (if (nth col min-widths)
                (setf (nth col min-widths) (max (nth col min-widths) mw))
              (setq min-widths (append min-widths (list mw))))
            (setq col (1+ col))))))
    min-widths))

(defun dsh-emacs-markdown--render-table (table)
  "Render TABLE by replacing [:start, :end] with the rendered :source.

The rendered chars carry:
  - `dsh-emacs-markdown-frozen t' — so subsequent passes skip them.
  - `dsh-emacs-markdown-table-source SOURCE' — the original markdown
    source, stashed so a future `dsh-emacs-markdown-replace-markup'
    call can combine it with freshly-streamed rows that arrive
    right after, then re-render the whole table with updated
    column widths.

Caller-set text properties at the table's start position (e.g.,
`read-only', application-specific tags like an agent-shell block
id) are also carried onto the rendered region — otherwise the
delete+insert would drop them and break callers that look up
regions by text property.

`rear-nonsticky' prevents new chars inserted just after the
rendered region from inheriting either of our two properties."
  (let* ((source (map-elt table :source))
         (table-start (map-elt table :start))
         (table-end (map-elt table :end))
         ;; Capture the destination window for pixel-accurate
         ;; measurement of non-ASCII cells.  This is the window into
         ;; which we're rendering; the render-table-source helper
         ;; forwards it through to width / padding measurement.
         (window (or dsh-emacs-markdown--render-window
                     (get-buffer-window (current-buffer))
                     (selected-window)))
         (rendered (dsh-emacs-markdown--render-table-source
                    :source source :window window))
         (carried (dsh-emacs-markdown--carry-properties table-start)))
    (delete-region table-start table-end)
    (goto-char table-start)
    (insert rendered)
    (let ((end (+ table-start (length rendered))))
      (when carried
        (add-text-properties table-start end carried))
      (add-text-properties
       table-start end
       `(dsh-emacs-markdown-frozen t
         dsh-emacs-markdown-table-source ,source
         rear-nonsticky (dsh-emacs-markdown-frozen
                         dsh-emacs-markdown-table-source))))))

(defun dsh-emacs-markdown--carry-properties (pos)
  "Return a plist of properties at POS to carry across our delete+insert.

Filters out properties our rendering itself sets (`face',
`dsh-emacs-markdown-frozen', `dsh-emacs-markdown-table-source',
`rear-nonsticky') so callers' application-level properties
(read-only, agent-shell block ids, etc.) survive on the rendered
output."
  (let ((props (text-properties-at pos))
        (carried nil))
    (while props
      (let ((key (car props))
            (val (cadr props)))
        (unless (memq key '(face
                            dsh-emacs-markdown-frozen
                            dsh-emacs-markdown-table-source
                            rear-nonsticky))
          (setq carried (cons val (cons key carried))))
        (setq props (cddr props))))
    (nreverse carried)))

(cl-defun dsh-emacs-markdown--render-table-source (&key source window)
  "Render SOURCE (markdown table text) to a propertized string.

SOURCE may carry text properties from earlier passes (bold faces
on cell content, `dsh-emacs-markdown-frozen' on inline-code bodies,
etc.); these are preserved through to the rendered output via
the cell parser.

WINDOW, when given, is the destination window used for pixel-
accurate width measurement of non-ASCII cell content (emoji,
CJK) so right borders align across rows.  Without it,
measurement falls back to `string-width' — fine for ASCII but
prone to a few-pixel drift on emoji-heavy tables."
  (with-temp-buffer
    (insert source)
    ;; SOURCE inherits `field' text properties from the calling buffer
    ;; (e.g. agent-shell tags chars with `field output'); inter-row
    ;; `\\n's may carry different field values, which would otherwise
    ;; cause `forward-line' / `line-end-position' in the parsers below
    ;; to stop at field boundaries and silently drop rows.
    (setq-local inhibit-field-text-motion t)
    (let* ((dsh-emacs-markdown--render-window
            (or window dsh-emacs-markdown--render-window))
           (dsh-emacs-markdown--table-metrics
            (list :space nil :heights (make-hash-table :test 'eq)
                  :faces (make-hash-table :test 'equal)))
           (rows (dsh-emacs-markdown--collect-table-rows))
           (separator-row-num (dsh-emacs-markdown--find-separator-row-num rows))
           (preprocessed (dsh-emacs-markdown--preprocess-table
                          :rows rows :window window))
           (natural-widths (map-elt preprocessed :natural-widths))
           (processed-rows (map-elt preprocessed :processed-rows))
           (target-width (when dsh-emacs-markdown-table-wrap-columns
                           (floor (* (dsh-emacs-markdown--display-width)
                                     dsh-emacs-markdown-table-max-width-fraction))))
           (needs-allocation (and target-width
                                  (> (dsh-emacs-markdown--table-total-width
                                      natural-widths)
                                     target-width)))
           ;; `:min-widths' is expensive (longest-word per cell) and only
           ;; consumed by allocation, which kicks in only when the
           ;; natural total exceeds the target.  Compute lazily.
           (col-widths (if needs-allocation
                           (dsh-emacs-markdown--table-allocate-widths
                            natural-widths
                            (dsh-emacs-markdown--table-min-widths
                             :processed-rows processed-rows
                             :window window)
                            target-width)
                         natural-widths))
           (data-row-num 0)
           (first t))
      ;; Cells are strings now; reuse this buffer for the output.
      (erase-buffer)
      (dolist (entry processed-rows)
        (let* ((row (car entry))
               (processed-cells (cdr entry))
               (row-num (map-elt row :num))
               (is-separator (map-elt row :separator))
               (is-header (and separator-row-num
                               (< row-num separator-row-num)))
               (is-zebra (and dsh-emacs-markdown-table-zebra-stripe
                              (not is-header)
                              (not is-separator)
                              (= (mod data-row-num 2) 1)))
               (row-face (cond
                          (is-header 'dsh-emacs-markdown-table-header)
                          (is-zebra 'dsh-emacs-markdown-table-zebra))))
          (unless (or is-header is-separator)
            (setq data-row-num (1+ data-row-num)))
          (unless first (insert "\n"))
          (setq first nil)
          (if is-separator
              (dsh-emacs-markdown--insert-table-separator-row col-widths)
            (dsh-emacs-markdown--insert-table-data-row
             :processed-cells processed-cells
             :col-widths col-widths
             :row-face row-face
             :window window))))
      (buffer-string))))

(defun dsh-emacs-markdown--collect-table-rows ()
  "Collect table rows in current buffer (typically a temp buffer).
Each row is an alist with :start, :end, :num, :separator."
  (save-excursion
    (goto-char (point-min))
    (let ((rows '())
          (row-num 0))
      (while (and (not (eobp))
                  (looking-at dsh-emacs-markdown--table-line-regexp))
        (push `((:start . ,(point))
                (:end . ,(line-end-position))
                (:num . ,row-num)
                (:separator . ,(looking-at
                                dsh-emacs-markdown--table-separator-regexp)))
              rows)
        (setq row-num (1+ row-num))
        (forward-line 1))
      (nreverse rows))))

(defun dsh-emacs-markdown--find-separator-row-num (rows)
  "Return the index of the first separator row in ROWS, or nil."
  (let ((idx 0) (result nil))
    (dolist (row rows)
      (when (and (not result) (map-elt row :separator))
        (setq result idx))
      (setq idx (1+ idx)))
    result))

(cl-defun dsh-emacs-markdown--style-tables (&key avoid-ranges)
  "Render markdown tables found in current buffer.

Each detected table has its source rows deleted from the buffer
and the prettified rendering inserted in their place; the
inserted text carries `dsh-emacs-markdown-frozen' so subsequent calls
skip it.  Tables whose first row is already frozen — meaning
they live inside a fenced block, an inline-code body, or a
previously-rendered table — are left alone.

AVOID-RANGES is a list of (START . END) cons cells covering
regions the renderer must not touch (e.g. still-open fenced code
blocks whose closing fence hasn't streamed in yet).

Honours `dsh-emacs-markdown-prettify-tables'.  Cell content is taken
directly from the buffer (with text properties preserved from
the earlier inline passes), so bold/italic/inline-code/link
rendering inside cells is provided for free."
  (when dsh-emacs-markdown-prettify-tables
    ;; Process tables in reverse so earlier positions stay valid as
    ;; each replacement shifts everything after it.
    (dolist (table (nreverse (dsh-emacs-markdown--find-tables
                              :avoid-ranges avoid-ranges)))
      (dsh-emacs-markdown--render-table table))))

(defun dsh-emacs-markdown-table-next-cell ()
  "Move point to the start of the next table cell.
Wraps from the end of a row to the first cell of the next row.
Skips the separator row.  Signals `No more cells left' when
point is at or past the last cell of the table at point.

For example, with point inside cell `A' of:

  │ A │ B │
  ├───┼───┤
  │ 1 │ 2 │

a single call lands point on `B', another lands on `1', another
on `2', and a fourth signals `No more cells left'."
  (interactive)
  (dsh-emacs-markdown-table--move-cell :forward))

(defun dsh-emacs-markdown-table-previous-cell ()
  "Move point to the start of the previous table cell.
Wraps from the start of a row to the last cell of the previous
row.  Skips the separator row.  Signals `No more cells left'
when point is at or before the first cell of the table at point.

Inverse of `dsh-emacs-markdown-table-next-cell'."
  (interactive)
  (dsh-emacs-markdown-table--move-cell :backward))

(defun dsh-emacs-markdown-table--move-cell (direction)
  "Move point to the next or previous cell in the table at point.
DIRECTION is `:forward' or `:backward'.  Signals `user-error' when
there's no cell in that direction."
  (let* ((cells (dsh-emacs-markdown-table--cell-starts))
         ;; Largest cell-start index whose position is <= point — the
         ;; cell currently containing point.  -1 means point is before
         ;; the first cell.  CELLS is sorted ascending so we just walk
         ;; it tracking the last index that still satisfies the bound.
         (point-pos (point))
         (current -1)
         (i 0))
    (dolist (c cells)
      (when (<= c point-pos)
        (setq current i))
      (setq i (1+ i)))
    (let ((target (if (eq direction :forward) (1+ current) (1- current))))
      (if (and cells (<= 0 target) (< target (length cells)))
          (goto-char (nth target cells))
        (user-error "No more cells left")))))

(defun dsh-emacs-markdown-table--cell-starts ()
  "Return a sorted list of cell-start positions in the table at point.
Returns nil when point isn't inside a rendered dsh-emacs-markdown
table.  Navigable cells are tagged by the renderer with the
`dsh-emacs-markdown-table-cell-start' text property, so separator rows
and continuation lines of wrapped rows are skipped automatically."
  (when-let* ((region (dsh-emacs-markdown-table--region-at-point)))
    (let ((positions nil))
      (save-excursion
        (save-restriction
          (narrow-to-region (car region) (cdr region))
          (goto-char (point-min))
          (while (let ((m (text-property-search-forward
                           'dsh-emacs-markdown-table-cell-start t t)))
                   (when m
                     (push (prop-match-beginning m) positions)
                     t)))))
      (nreverse positions))))

(defun dsh-emacs-markdown-table--region-at-point ()
  "Return (START . END) of the rendered table at point, or nil."
  (when (get-text-property (point) 'dsh-emacs-markdown-table-source)
    (cons (or (previous-single-property-change
               (1+ (point)) 'dsh-emacs-markdown-table-source nil (point-min))
              (point-min))
          (or (next-single-property-change
               (point) 'dsh-emacs-markdown-table-source nil (point-max))
              (point-max)))))

(defun dsh-emacs-markdown--apply-faces-from (propertized buffer-start)
  "Layer `face' properties from PROPERTIZED on chars at BUFFER-START..

Uses `add-face-text-property' with PREPEND so the language's
font-lock faces take priority in the cascade over whatever face
the caller seeded the region with (e.g. a background panel face).
Chars in PROPERTIZED without a `face' are left untouched, so the
caller's seeded face shows through."
  (let ((pos 0)
        (len (length propertized)))
    (while (< pos len)
      (let ((face (get-text-property pos 'face propertized))
            (next (or (next-single-property-change pos 'face propertized) len)))
        (when face
          (add-face-text-property (+ buffer-start pos) (+ buffer-start next)
                                  face))
        (setq pos next)))))

(defun dsh-emacs-markdown--mirror-face-to-font-lock-face (start end &optional base-face)
  "Copy each `face' run across [START, END) to `font-lock-face'.

`font-lock-mode' takes ownership of the `face' property and
clears it on re-fontification, which would wipe out our markup
styling in buffers that fontify continuously (comint, shell-maker,
agent-shell, etc.).  `font-lock-face' is the property reserved
for callers who want their face to coexist — when font-lock is
on, the display engine renders `font-lock-face' as if it were
`face' and font-lock leaves it alone; when font-lock is off,
`font-lock-face' is ignored and our plain `face' renders.
Setting both means we look right in both contexts.

Only positions with a non-nil `face' are mirrored; positions
already carrying a `font-lock-face' from elsewhere are
overwritten — dsh-emacs-markdown owns the styling for the chars it
produced.  When BASE-FACE is non-nil, keep one copy at lowest priority,
so both properties receive the complete face in one traversal."
  (let ((pos start))
    (while (< pos end)
      (let ((face (get-text-property pos 'face))
            (next (or (next-single-property-change pos 'face nil end) end)))
        (when base-face
          (let ((tail (and (listp face) (memq base-face face))))
            (unless (or (eq face base-face) (and tail (null (cdr tail))))
              (if tail
                  ;; A row face can have been appended after the inherited
                  ;; base face.  Keep the base last, below every Markdown face.
                  (put-text-property pos next 'face
                                     (append (remq base-face face) (list base-face)))
                (add-face-text-property pos next base-face t))
              (setq face (get-text-property pos 'face)))))
        (when face
          (put-text-property pos next 'font-lock-face face))
        (setq pos next)))))

(defvar-local dsh-emacs-markdown--fontify-mode nil
  "Major mode already set up in this hidden fontification buffer.")

(defun dsh-emacs-markdown--highlight-code (code lang)
  "Return CODE syntax-highlighted using LANG's major mode.

LANG is a language identifier as written after the opening
fence (e.g. \"python\", \"elisp\").  When the resolved mode is
loadable, CODE is fontified in a temporary buffer and returned
with face properties applied.  Otherwise CODE is returned
unchanged.

Each mode keeps one hidden fontification buffer, as Org and
`markdown-mode' do: setting up a major mode costs more than
fontifying a typical block, so it runs once per mode, not per block."
  (if-let* ((mode (dsh-emacs-markdown--resolve-lang-mode lang))
           ((fboundp mode)))
      (with-current-buffer
          (get-buffer-create (format " *dsh-emacs-markdown-fontify:%s*" mode))
        (let ((inhibit-message t)
              (inhibit-read-only t)
              (delay-mode-hooks t))
          ;; Set after the mode runs: its `kill-all-local-variables' clears
          ;; it, and a mode that signals is retried on the next block.
          (unless (eq dsh-emacs-markdown--fontify-mode mode)
            (funcall mode)
            (setq dsh-emacs-markdown--fontify-mode mode))
          (erase-buffer)
          (insert code)
          (font-lock-ensure)
          (buffer-string)))
    code))

(defun dsh-emacs-markdown--resolve-lang-mode (lang)
  "Resolve LANG string to a major mode symbol, or nil.
LANG is case-folded and trimmed; `dsh-emacs-markdown-language-mapping'
is consulted for aliases before the `-mode' suffix is appended."
  (when (and lang (not (string-empty-p (string-trim lang))))
    (let* ((normalized (downcase (string-trim lang)))
           (resolved (or (map-elt dsh-emacs-markdown-language-mapping
                                  normalized)
                         normalized))
           (mode (intern (concat resolved "-mode"))))
      (when (fboundp mode)
        mode))))

(defun dsh-emacs-markdown--make-ret-binding-map (fun)
  "Return a sparse keymap binding RET and mouse-1 to FUN."
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") fun)
    (define-key map [mouse-1] fun)
    (define-key map [remap self-insert-command] 'ignore)
    map))

(defun dsh-emacs-markdown--open-link (url)
  "Open a local file or an HTTP, HTTPS or mailto URL.
A missing local target or unsupported scheme is an error, not a browser URL."
  (let ((case-fold-search t))
    (cond
     ((and (stringp url) (not (string-match-p "[\0-\x1f\x7f]" url))
           (string-match-p "\\`\\(?:https?://[^/[:space:]]+\\|mailto:[^[:space:]]+\\)" url))
      (browse-url url))
     ((dsh-emacs-markdown--open-local-link url))
     (t (user-error "File not found locally or unsupported link: %s" url)))))

(defun dsh-emacs-markdown--open-local-link (url)
  "Open URL as a local file link if possible.
Return non-nil if handled, nil otherwise."
  (when-let* ((parsed (dsh-emacs-markdown--parse-local-link url)))
    (pcase-let ((`(,file ,line ,column) parsed))
      (dsh-emacs-ui-navigate
       (point-marker)
       (lambda ()
         (find-file file)
         (when line
           (widen)
           (goto-char (point-min))
           (forward-line (1- line))
           (when column
             (forward-char (min (1- column)
                                (- (line-end-position) (point)))))))))
    t))

(defun dsh-emacs-markdown--local-path (url)
  "Decode URL once and resolve a local path, without accessing it.
URL has no fragment.  File URIs accept only an empty host or localhost;
other schemes, remote paths, queries and malformed escapes are rejected."
  (let ((case-fold-search t))
    (when (and (stringp url) (not (string-empty-p url))
               (not (string-match-p "[?#\0-\x1f\x7f]" url)))
      (let* ((file-uri (string-prefix-p "file:" (downcase url)))
             (parsed (and file-uri (url-generic-parse-url url)))
             (raw (if file-uri (url-filename parsed) url)))
        (when (and (or (not file-uri)
                       (and (member (downcase (or (url-host parsed) ""))
                                    '("" "localhost"))
                            (null (url-user parsed)) (null (url-portspec parsed))))
                   (not (string-empty-p raw))
                   (not (string-match-p
                         "%" (replace-regexp-in-string "%[[:xdigit:]][[:xdigit:]]" "" raw))))
          (let ((path (if (string-match-p "%" raw)
                          (decode-coding-string (url-unhex-string raw) 'utf-8)
                        raw)))
            (when (and (seq-every-p (lambda (char) (<= char #x10ffff)) path)
                       (not (string-match-p "[\0-\x1f\x7f]" path))
                       (not (string-match-p "\\`[/\\\\][/\\\\]" path))
                       (not (file-remote-p path))
                       (not (and (string-match-p "\\`[a-z][a-z0-9+.-]*:" path)
                                 (not (and (eq system-type 'windows-nt)
                                           (file-name-absolute-p path))))))
              (let ((expanded (expand-file-name path)))
                (unless (file-remote-p expanded) expanded)))))))))

(defun dsh-emacs-markdown--parse-local-link (url)
  "Return (FILE LINE COLUMN) for an existing local URL, or nil.
Positions are one-based.  Accept #L2, #L2-L4, #L2C3, :2 and :2:3;
ranges navigate to their start.  Decode the path after separating positions,
so an encoded # or colon remains part of the file name."
  (when (stringp url)
    (let ((path url) line column last-line last-column (valid t))
      (if-let* ((hash (string-match "#" url)))
          (let ((position (substring url (1+ hash))))
            (setq path (substring url 0 hash))
            (if (string-match
                 (rx bos "L" (group (+ digit))
                     (optional "C" (group (+ digit)))
                     (optional "-" (optional "L") (group (+ digit))
                               (optional "C" (group (+ digit)))) eos)
                 position)
                (setq line (match-string 1 position)
                      column (match-string 2 position)
                      last-line (match-string 3 position)
                      last-column (match-string 4 position))
              (setq valid nil)))
        (when (string-match
               (rx bos (group (minimal-match (one-or-more anything))) ":"
                   (group (+ digit)) (optional ":" (group (+ digit)))
                   (optional "-" (group (+ digit))) eos)
               url)
          (setq path (match-string 1 url)
                line (match-string 2 url)
                column (match-string 3 url)
                last-line (match-string 4 url))))
      (when (and valid
                 (cl-every (lambda (value)
                             (or (null value)
                                 (and (string-match-p "\\`[1-9][0-9]*\\'" value)
                                      (<= (string-to-number value) most-positive-fixnum))))
                           (list line column last-line last-column))
                 (or (null last-line)
                     (> (string-to-number last-line) (string-to-number line))
                     (and (= (string-to-number last-line) (string-to-number line))
                          (or (null last-column)
                              (>= (string-to-number last-column)
                                  (if column (string-to-number column) 1))))))
        (when-let* ((file (dsh-emacs-markdown--local-path path))
                    ((file-exists-p file))
                    ((or (null line) (file-regular-p file))))
          (list file (and line (string-to-number line))
                (and column (string-to-number column))))))))

(defun dsh-emacs-markdown--resolve-image-url (url)
  "Resolve a local image URL to a readable regular file, or nil.
Relative destinations use `default-directory'.  URI escapes are decoded
once; a URL fragment is not part of the file name."
  (when-let* (((stringp url))
              (path (dsh-emacs-markdown--local-path (car (split-string url "#"))))
              ((file-regular-p path))
              ((file-readable-p path)))
    path))

(defun dsh-emacs-markdown--image-max-width ()
  "Return the maximum image width in pixels.
Resolves `dsh-emacs-markdown-image-max-width' which may be an integer
(pixels) or a float between 0 and 1 (ratio of window body width)."
  (if (floatp dsh-emacs-markdown-image-max-width)
      (let ((window (or (get-buffer-window (current-buffer))
                        (frame-first-window))))
        (round (* dsh-emacs-markdown-image-max-width
                  (window-body-width window t))))
    dsh-emacs-markdown-image-max-width))

(defun dsh-emacs-markdown--watermark-start (&optional stream-state)
  "Return the position the next scan should start from.

Reads the `dsh-emacs-markdown-watermark' text property off the
first character.  When absent or out of range, returns
`point-min' (whole-buffer scan — the conservative default for the
first call or after the watermark anchor has been rewritten away).

The property is stored on the rendered text itself so it travels
with the string when callers shuttle the buffer contents around
via `dsh-emacs-markdown-convert', avoiding a buffer-local
variable that wouldn't survive serialization.
Live STREAM-STATE instead owns a marker, avoiding writes to stable text."
  (let* ((marker (plist-get stream-state :watermark))
         (stored (if stream-state
                     (and (markerp marker)
                          (eq (marker-buffer marker) (current-buffer))
                          (marker-position marker))
                   (and (> (point-max) (point-min))
                        (get-text-property (point-min)
                                           'dsh-emacs-markdown-watermark)))))
    (if (and (integerp stored)
             (>= stored (point-min))
             (<= stored (point-max)))
        stored
      (point-min))))

(defun dsh-emacs-markdown--extending-table-start ()
  "Start of a table region whose rendering is still pending, or nil.

Walks lines backward from `point-max' through pipe-row
candidates.  Two cases warrant a backoff:

- A line already carries `dsh-emacs-markdown-table-source' —
  i.e. a previously-rendered table whose new rows we want
  `--find-tables' to fold in on the next call.

- An unbroken streak of raw pipe-rows leads back from
  `point-max' — i.e. a table whose rows have streamed in but
  whose row count has never been high enough at one call for
  `--find-tables' to render.  Without this backoff, the
  watermark advances past each row one chunk at a time and the
  table is silently never rendered.

Stops on the first non-pipe-row non-table line — past that
point, a table from there can no longer accumulate."
  (when (> (point-max) (point-min))
    (save-excursion
      ;; Walk from the last content line.  `forward-line 0' moves to
      ;; the start of the line containing point; if that landed us on
      ;; an empty trailing line (buffer ends with `\\n'), step one
      ;; line further back so the loop's first iteration examines
      ;; actual content rather than the empty tail.
      (goto-char (point-max))
      (forward-line 0)
      (when (and (eobp) (not (bobp)))
        (forward-line -1))
      (let (rendered-table-start
            pending-table-start
            (continue t))
        (while continue
          (cond
           ;; Hit a char already inside a rendered table — find its start.
           ((get-text-property (point) 'dsh-emacs-markdown-table-source)
            (setq rendered-table-start
                  (or (previous-single-property-change
                       (1+ (point))
                       'dsh-emacs-markdown-table-source)
                      (point-min)))
            (setq continue nil))
           ;; Pipe-row (or still-streaming partial of one) — remember
           ;; the earliest streak entry and step back another line.
           ;; The lenient regex also matches partial separators that
           ;; haven't grown their closing `|' yet, so the watermark
           ;; doesn't slip past the header while the separator is
           ;; mid-stream.
           ((looking-at dsh-emacs-markdown--table-pending-line-regexp)
            (setq pending-table-start (point))
            (if (bobp)
                (setq continue nil)
              (forward-line -1)))
           ;; Anything else — extension impossible from here.
           (t (setq continue nil))))
        (or rendered-table-start pending-table-start)))))

(defun dsh-emacs-markdown--set-watermark (&optional stream-state)
  "Save the safe frontier in STREAM-STATE or on the first character.
The live stream's marker has insertion type nil so appended text stays
unrendered.  Non-stream callers retain the serializable text property.

Safe-frontier = start of the last line in the buffer, clamped
back to the start of:
- the oldest open fenced block (if any), so the closing fence on
  a future chunk gets matched;
- a rendered table that might still extend (see
  `--extending-table-start'), so `--find-tables' under the narrow
  on the next call still sees its stashed
  `dsh-emacs-markdown-table-source' and folds streamed rows in.

Any position before the frontier is fully rendered and stable;
any position from the frontier onward may still resolve into new
markup as more chunks stream in.  Single-line patterns (bold,
italic, strike, header, link, image, inline code, divider) cannot
span a newline, so backing off to start-of-last-line covers their
split-across-chunks case.  Open inline backticks already extend
only to end-of-line, so they're naturally within that zone."
  (when (> (point-max) (point-min))
    (let ((open-start (let ((marker (and stream-state
                                         (plist-get (plist-get stream-state :open-block)
                                                    :body-start))))
                        (and (markerp marker)
                             (eq (marker-buffer marker) (current-buffer))
                             (marker-position marker)))))
      (if open-start
          ;; An open source block's body is raw by design: the frontier stays
          ;; at its start, and no scan is needed to know that — which is what
          ;; keeps a flush inside a streamed code block free of markdown work.
          (if stream-state
              (if-let* ((marker (plist-get stream-state :watermark)))
                  (set-marker marker open-start)
                (plist-put stream-state :watermark (copy-marker open-start)))
            (with-silent-modifications
              (put-text-property (point-min) (1+ (point-min))
                                 'dsh-emacs-markdown-watermark open-start)))
        (let* ((source-ranges
                (save-restriction
                  ;; Stable text cannot acquire a new open fence.  Keep this
                  ;; final scan incremental too, like the rendering passes.
                  (narrow-to-region (dsh-emacs-markdown--watermark-start stream-state)
                                    (point-max))
                  (dsh-emacs-markdown--source-block-ranges)))
               (open-fence-start
                (let ((last (car (last source-ranges))))
                  (when (and last (= (cdr last) (point-max)))
                    (car last))))
               (extending-table-start
                (dsh-emacs-markdown--extending-table-start))
               (math-open-start
                (let ((from (dsh-emacs-markdown--watermark-start stream-state)))
                  (save-restriction
                    (narrow-to-region from (point-max))
                    (cdr (dsh-emacs-markdown--math-fragments
                          :avoid-ranges (dsh-emacs-markdown--sort-ranges
                                         source-ranges
                                         (dsh-emacs-markdown--frozen-ranges)))))))
               (last-line-start
                (save-excursion (goto-char (point-max))
                                (line-beginning-position)))
               (frontier (apply #'min
                                (delq nil (list last-line-start
                                                open-fence-start
                                                extending-table-start
                                                math-open-start)))))
          (if stream-state
              (if-let* ((marker (plist-get stream-state :watermark)))
                  (set-marker marker frontier)
                (plist-put stream-state :watermark (copy-marker frontier)))
            (with-silent-modifications
              (put-text-property (point-min) (1+ (point-min))
                                 'dsh-emacs-markdown-watermark frontier))))))))

(defun dsh-emacs-markdown--make-markers (ranges)
  "Convert each (start . end) in RANGES to (start-marker . end-marker)."
  (mapcar (lambda (range)
            (cons (copy-marker (car range))
                  (copy-marker (cdr range))))
          ranges))

(defun dsh-emacs-markdown--sort-ranges (&rest range-collections)
  "Merge RANGE-COLLECTIONS into a vector sorted by start position.
Each collection is a sequence of (BEG . END) cons cells — list or
vector — so already-sorted vectors can be re-merged without first
being flattened.  Endpoints may be integers or markers.  The
returned vector enables O(log n) lookup via
`dsh-emacs-markdown--in-avoid-range-p'."
  (sort (apply #'vconcat range-collections)
        (lambda (a b) (< (car a) (car b)))))

(defun dsh-emacs-markdown--in-avoid-range-p (start end avoid-ranges)
  "Return the avoid-range fully containing START..END, or nil.

AVOID-RANGES is a vector of (BEG . END) cons cells sorted by BEG
— produce one with `dsh-emacs-markdown--sort-ranges'.
Endpoints may be integers or markers.  Ranges are assumed
non-overlapping (callers compose disjoint sources), so the first
candidate found suffices to decide containment.  The returned
range lets callers advance point past it instead of re-checking
the same range on every match inside it."
  (when avoid-ranges
    (let ((lo 0)
          (hi (length avoid-ranges))
          (candidate nil))
      (while (< lo hi)
        (let* ((mid (/ (+ lo hi) 2))
               (range (seq-elt avoid-ranges mid)))
          (if (<= (car range) start)
              (setq candidate range
                    lo (1+ mid))
            (setq hi mid))))
      (when (and candidate (<= end (cdr candidate)))
        candidate))))

(defun dsh-emacs-markdown--delimiter-in-avoid-p (pos avoid-ranges)
  "Return the avoid range containing delimiter position POS, or nil.
Used by the emphasis passes to keep a delimiter pair from crossing a
math, inline-code or fenced range: an opening or closing delimiter that
itself sits inside one of AVOID-RANGES must not pair with a delimiter
outside it."
  (dsh-emacs-markdown--in-avoid-range-p pos (1+ pos) avoid-ranges))

(defun dsh-emacs-markdown--source-block-ranges ()
  "Return list of (start . end) ranges covering fenced code blocks.

Each range spans from the opening fence line to the start of the
line after the closing fence line.  A fence that is open but not
yet closed (mid-stream) extends to `point-max', so its contents
are protected as the buffer grows.

Fence widths pair like CommonMark: an opening fence of N
backticks (N>=3) is closed only by a fence line with M>=N
backticks, so a 4-backtick outer fence wraps any 3-backtick inner
fence as body rather than terminating on it.

For example, given the buffer:

  ```python
  print(\"hi\")
  ```

returns a list with one range covering the whole block."
  (let ((ranges '())
        (open-start nil)
        (open-count nil)
        (case-fold-search nil))
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward
              (rx bol (zero-or-more whitespace)
                  (group (>= 3 "`"))
                  (zero-or-more not-newline))
              nil t)
        (let ((count (- (match-end 1) (match-beginning 1))))
          (cond
           ((and open-count (>= count open-count))
            (push (cons open-start (line-beginning-position 2)) ranges)
            (setq open-start nil open-count nil))
           ((not open-count)
            (setq open-start (match-beginning 0)
                  open-count count)))))
      (when open-count
        (push (cons open-start (point-max)) ranges)))
    (nreverse ranges)))

(defun dsh-emacs-markdown--frozen-ranges ()
  "Return ranges of buffer chars tagged `dsh-emacs-markdown-frozen'.

The tag is written on rendered content whose body text could
otherwise look like markdown (e.g. inline code body or source
block body).  Treating tagged ranges as avoid-ranges keeps
subsequent calls from re-processing them — important for
streaming, where the convert/replace-markup function may be
invoked many times as content grows."
  (let ((ranges '())
        (pos (point-min))
        (limit (point-max)))
    (while (< pos limit)
      (if (get-text-property pos 'dsh-emacs-markdown-frozen)
          (let ((end (or (next-single-property-change
                          pos 'dsh-emacs-markdown-frozen nil limit)
                         limit)))
            (push (cons pos end) ranges)
            (setq pos end))
        (setq pos (or (next-single-property-change
                       pos 'dsh-emacs-markdown-frozen nil limit)
                      limit))))
    (nreverse ranges)))

(cl-defun dsh-emacs-markdown--inline-code-ranges (&key avoid-ranges complete-only)
  "Return list of (start . end) ranges covering inline code bodies.

Delimiters are maximal backtick runs of equal length; different-length
runs inside a body are literal text.  The delimiters are not included
in the returned ranges.  Backticks inside AVOID-RANGES are ignored.
An unmatched opener protects its body to end-of-line while streaming,
unless COMPLETE-ONLY is non-nil.  Multiline code spans are not supported.

For example, given the buffer \"a `code` b\" returns a list with
one range covering the body \"code\"."
  (let ((ranges '())
        (case-fold-search nil))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (let ((line-end (line-end-position))
              open-end open-width)
          (while (re-search-forward "`+" line-end t)
            (let* ((start (match-beginning 0))
                   (end (match-end 0))
                   (width (- end start)))
              (unless (dsh-emacs-markdown--in-avoid-range-p
                       start end avoid-ranges)
                (cond
                 ((not open-end)
                  (setq open-end end open-width width))
                 ((= width open-width)
                  (push (cons open-end start) ranges)
                  (setq open-end nil open-width nil))))))
          (when (and open-end (not complete-only))
            (push (cons open-end line-end) ranges)))
        (forward-line 1)))
    (nreverse ranges)))

(defconst dsh-emacs-markdown--math-environments
  '("equation" "equation*" "align" "align*" "gather" "gather*"
    "multline" "multline*" "eqnarray" "eqnarray*" "displaymath")
  "LaTeX environments that are display math on their own.")

(defconst dsh-emacs-markdown--math-inner-environments
  '("cases" "aligned" "gathered" "split" "matrix" "pmatrix"
    "bmatrix" "vmatrix" "Vmatrix")
  "LaTeX environments that must be wrapped in math delimiters.")

(defun dsh-emacs-markdown--escaped-p (pos)
  "Return non-nil when the character at POS is backslash-escaped."
  (save-excursion
    (goto-char pos)
    (let ((n 0))
      (while (and (> (point) (point-min)) (eq (char-before) ?\\))
        (setq n (1+ n))
        (backward-char))
      (= 1 (logand n 1)))))

(defun dsh-emacs-markdown--search-unescaped (string limit)
  "Search forward for literal STRING up to LIMIT, skipping escapes.
Move point past the match and return non-nil when found."
  (let (found)
    (while (and (not found) (search-forward string limit t))
      (unless (dsh-emacs-markdown--escaped-p (match-beginning 0))
        (setq found t)))
    found))

(defun dsh-emacs-markdown--math-dollar-close (limit)
  "From just after an opening `$', move past a valid closing `$'.
Return non-nil when found.  The search stays within the current
line (a newline ends it); a closer may not be escaped, may not
follow whitespace and may not precede a digit."
  (let (found done)
    (while (and (not found) (not done) (< (point) limit))
      (cond
       ((eq (char-after) ?\n)
        (setq done t))
       ((eq (char-after) ?$)
        (if (and (not (dsh-emacs-markdown--escaped-p (point)))
                 (not (memq (char-before) '(?\s ?\t ?\n)))
                 (let ((next (and (< (1+ (point)) limit)
                                   (char-after (1+ (point))))))
                   (not (and next (>= next ?0) (<= next ?9)))))
            (progn (forward-char 1) (setq found t))
          (forward-char 1)))
       (t (forward-char 1))))
    found))

(cl-defun dsh-emacs-markdown--math-fragments (&key avoid-ranges)
  "Scan current buffer for LaTeX math fragments outside AVOID-RANGES.
Return (FRAGMENTS . OPEN-START).  FRAGMENTS is a list of
\(START END SOURCE DISPLAY-P); OPEN-START is the start of an
unclosed display-math opener, or nil.  Frozen chars are skipped
too."
  (let ((fragments '())
        (open-start nil)
        (limit (point-max))
        (case-fold-search nil))
    (save-excursion
      (goto-char (point-min))
      (while (and (< (point) limit) (not open-start))
        (let ((avoid (dsh-emacs-markdown--in-avoid-range-p
                      (point) (1+ (point)) avoid-ranges)))
          (cond
           (avoid (goto-char (min limit (cdr avoid))))
           ((get-text-property (point) 'dsh-emacs-markdown-frozen)
            (goto-char (or (next-single-property-change
                            (point) 'dsh-emacs-markdown-frozen nil limit)
                           limit)))
           ((eq (char-after) ?$)
            (let ((start (point))
                  (next (and (< (1+ (point)) limit)
                             (char-after (1+ (point))))))
              (cond
               ((eq next ?$)
                (forward-char 2)
                (if (dsh-emacs-markdown--search-unescaped "$$" limit)
                    (push (list start (point)
                                (buffer-substring-no-properties start (point)) t)
                          fragments)
                  (setq open-start start)))
               ((and next (not (memq next '(?\s ?\t ?\n))))
                (forward-char 1)
                (when (dsh-emacs-markdown--math-dollar-close limit)
                  (push (list start (point)
                              (buffer-substring-no-properties start (point)) nil)
                        fragments)))
               (t (forward-char 1)))))
           ((eq (char-after) ?\\)
            (let ((next (and (< (1+ (point)) limit)
                             (char-after (1+ (point))))))
              (cond
               ((eq next ?\[)
                (let ((start (point)))
                  (forward-char 2)
                  (if (dsh-emacs-markdown--search-unescaped "\\]" limit)
                      (push (list start (point)
                                  (buffer-substring-no-properties start (point)) t)
                            fragments)
                    (setq open-start start))))
               ((eq next ?\()
                (let ((start (point)))
                  (forward-char 2)
                  (if (dsh-emacs-markdown--search-unescaped "\\)" limit)
                      (push (list start (point)
                                  (buffer-substring-no-properties start (point)) nil)
                            fragments)
                    (setq open-start start))))
               ((and (eq next ?b) (looking-at "\\\\begin{\\([^}]+\\)}"))
                (let ((start (match-beginning 0))
                      (env (match-string 1))
                      (after (match-end 0)))
                  (cond
                   ((member env dsh-emacs-markdown--math-environments)
                    (goto-char after)
                    (if (re-search-forward
                         (concat "\\\\end{" (regexp-quote env) "}") limit t)
                        (push (list start (point)
                                    (buffer-substring-no-properties start (point)) t)
                              fragments)
                      (setq open-start start)))
                   ((member env dsh-emacs-markdown--math-inner-environments)
                    (goto-char after)
                    (if (re-search-forward
                         (concat "\\\\end{" (regexp-quote env) "}") limit t)
                        (push (list start (point)
                                    (concat "\\["
                                            (buffer-substring-no-properties
                                             start (point))
                                            "\\]")
                                    t)
                              fragments)
                      (setq open-start start)))
                   (t (goto-char after)))))
               (t (forward-char (min 2 (- limit (point))))))))
           (t (forward-char 1)))))
      (cons (nreverse fragments) open-start))))

(defun dsh-emacs-markdown--deconstruct (text)
  "Return TEXT broken into (SUBSTRING FACES) runs.

Each element is a contiguous run of characters with the same
`face' property: SUBSTRING is the run text, FACES is a list of
face symbols (a single symbol is wrapped, an unfaced run gets an
empty list).  Runs are returned in left-to-right order and cover
TEXT in full.

For example:

  (dsh-emacs-markdown--deconstruct
   (dsh-emacs-markdown-convert \"_my_ **text**\"))
  => ((\"my\" (italic)) (\" \" nil) (\"text\" (bold)))"
  (let ((runs '())
        (pos 0)
        (len (length text)))
    (while (< pos len)
      (let ((face (get-text-property pos 'face text))
            (next (or (next-single-property-change pos 'face text) len)))
        (push (list (substring-no-properties text pos next)
                    (cond ((null face) nil)
                          ((listp face) face)
                          (t (list face))))
              runs)
        (setq pos next)))
    (nreverse runs)))

;;; dsh-emacs compatibility API

(defun dsh-emacs-markdown-render (text)
  "Convert assistant TEXT to rendered, propertized Markdown.
This is the dsh-emacs adapter around the in-place renderer ported from
`agent-shell-markdown'.  A final newline is supplied while converting so
streaming-safe constructs such as a final heading are complete; the caller
will add the display separator itself."
  (let ((source (or text "")))
    (dsh-emacs-markdown-convert
     (if (string-suffix-p "\n" source)
         source
       (concat source "\n")))))

(provide 'dsh-emacs-markdown)

;;; dsh-emacs-markdown.el ends here
