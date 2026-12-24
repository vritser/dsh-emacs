;;; dsh-emacs-tokens.el --- Token usage tracking and formatting -*- lexical-binding: t; -*-

;; Copyright (C) 2025 vritser

;; Author: vritser
;; Version: 0.8.0
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:

;; Token usage tracking and formatting (after pi-mono's formatTokens /
;; pi-tui).
;;
;; Public API:
;;
;;   (dsh-emacs-format-tokens 12345)
;;     => "12k"
;;
;;   (dsh-emacs-format-tokens 1234567)
;;     => "1.2M"
;;
;;   (dsh-emacs-usage-from-event assistant/message-event-alist)
;;     => (:input 626 :output 155 :cache-read 7168 :cache-write 0 :cost 0.0)
;;
;; Usage: the render layer calls `dsh-emacs-modeline-note-event' on every
;; assistant/message event to accumulate; the mode-line shows the result with
;; `dsh-emacs-format-tokens' / `dsh-emacs-format-cost'.

;;; Code:

(require 'cl-lib)
(require 'dsh-emacs-protocol)

;;; ---------------------------------------------------------------------------
;;; Number formatting
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-format-tokens (count)
  "Format COUNT (an integer) as a compact token count.
  1234 -> \"1.2k\", 12345 -> \"12k\", 1234567 -> \"1.2M\"."
  (cond
   ((null count) "0")
   ((not (numberp count)) "0")
   ((< count 1000) (number-to-string count))
   ((< count 10000) (format "%.1fk" (/ count 1000.0)))
   ((< count 1000000) (format "%dk" (/ (float count) 1000)))
   ((< count 10000000) (format "%.1fM" (/ count 1000000.0)))
   (t (format "%dM" (/ count 1000000)))))

(defun dsh-emacs-format-cost (cost)
  "Format COST (a USD number) as a dollar amount ($X.YYY)."
  (cond
   ((null cost) "$0.000")
   ((not (numberp cost)) "$0.000")
   ((< cost 0.001) "<$0.001")
   (t (format "$%.3f" cost))))

(defun dsh-emacs-format-percent (pct)
  "Format PCT (0..100) as a percentage string (with 1 decimal place)."
  (cond
   ((null pct) "?%")
   ((not (numberp pct)) "?%")
   ((< 0 pct 0.05) "0.0%")
   (t (format "%.1f%%" pct))))

(defun dsh-emacs-format-bytes (bytes)
  "Format BYTES (a byte count) as a compact size string.
  512 -> \"512 B\", 2048 -> \"2.0 KB\", 5242880 -> \"5.0 MB\"."
  (cond
   ((null bytes) "?")
   ((not (numberp bytes)) "?")
   ((< bytes 1024) (format "%d B" bytes))
   ((< bytes (* 1024 1024)) (format "%.1f KB" (/ bytes 1024.0)))
   ((< bytes (* 1024 1024 1024)) (format "%.1f MB" (/ bytes (* 1024.0 1024))))
   (t (format "%.1f GB" (/ bytes (* 1024.0 1024 1024))))))

;;; ---------------------------------------------------------------------------
;;; usage plist
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-make-usage (&optional input output cache-read cache-write cost)
  "Create a new usage plist with the given keys."
  (list :input (or input 0)
        :output (or output 0)
        :cache-read (or cache-read 0)
        :cache-write (or cache-write 0)
        :cost (or cost 0.0)))

(defun dsh-emacs-usage-zero ()
  "Return a zero usage plist."
  (dsh-emacs-make-usage))

(defun dsh-emacs-usage-input (usage)
  "Get input tokens from USAGE plist."
  (plist-get usage :input))

(defun dsh-emacs-usage-output (usage)
  "Get output tokens from USAGE plist."
  (plist-get usage :output))

(defun dsh-emacs-usage-cache-read (usage)
  "Get cache-read tokens from USAGE plist."
  (plist-get usage :cache-read))

(defun dsh-emacs-usage-cache-write (usage)
  "Get cache-write tokens from USAGE plist."
  (plist-get usage :cache-write))

(defun dsh-emacs-usage-cost (usage)
  "Get cost from USAGE plist."
  (plist-get usage :cost))

(defun dsh-emacs-usage-add (existing usage-or-raw)
  "Add USAGE-OR-RAW into EXISTING (a usage plist) and return it.
USAGE-OR-RAW may be either a usage plist (see `dsh-emacs-make-usage') or a
raw dsh `usage' alist parseable by `dsh-emacs-usage-from-message'."
  (let ((parsed (if (keywordp (car-safe usage-or-raw))
                    usage-or-raw
                  (dsh-emacs-usage-from-message usage-or-raw))))
    (dolist (key '(:input :output :cache-read :cache-write :cost) existing)
      (cl-incf (plist-get existing key) (plist-get parsed key)))))

(defun dsh-emacs-usage-from-message (usage-alist)
  "Return the usage plist for USAGE-ALIST, defaulting missing fields to zero.
See `dsh-protocol-message-usage--from-alist' for accepted input formats."
  (apply #'dsh-emacs-make-usage
         (dsh-protocol-message-usage--from-alist usage-alist)))

(defun dsh-emacs-usage-from-event (event-alist)
  "Return the usage plist for an `assistant/message' EVENT-ALIST.
An event without usage yields a zero usage plist."
  (apply #'dsh-emacs-make-usage
         (dsh-protocol-message-usage--from-alist event-alist :event-p t)))

(defun dsh-emacs-ctx-face (pct)
  "Return the appropriate mode-line context face for PCT."
  (cond
   ((or (null pct) (not (numberp pct))) 'dsh-emacs-modeline-face)
   ((< pct 50.0) 'dsh-emacs-modeline-ctx-ok-face)
   ((< pct 80.0) 'dsh-emacs-modeline-ctx-warn-face)
   (t 'dsh-emacs-modeline-ctx-crit-face)))

(provide 'dsh-emacs-tokens)

;;; dsh-emacs-tokens.el ends here
