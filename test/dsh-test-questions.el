;;; dsh-test-questions.el --- Questions tests -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "28.1"))

(require 'dsh-test-support)

(defvar vertico-preselect)

(ert-deftest dsh-emacs-test-questions-owner-loads-without-consumers ()
  :tags '(dsh-unit)
  (pcase-let ((`(,status . ,output)
               (dsh-test--fresh-process
                '(progn
                   (require 'ert)
                   (require 'dsh-emacs-interaction)
                   (should (equal (dsh-emacs--question-session-label "raw-id")
                                  "raw-id"))
                   (should-not (featurep 'dsh-emacs))
                   (should-not (featurep 'dsh-emacs-events))
                   (should-not (featurep 'dsh-emacs-render))))))
    (ert-info (output)
      (should (equal status 0))
      (should (equal output "")))))

(ert-deftest dsh-emacs-test-questions-autoload-initializes-coordinator ()
  :tags '(dsh-unit)
  (let* ((directory (make-temp-file "dsh-interaction-autoload-" t))
         (source (expand-file-name "dsh-emacs-interaction.el" directory))
         (loaddefs (expand-file-name "dsh-interaction-autoloads.el" directory)))
    (unwind-protect
        (progn
          (copy-file (expand-file-name "dsh-emacs-interaction.el"
                                       dsh-emacs-test-root)
                     source)
          (dsh-test--generate-autoloads source loaddefs)
          (dolist (command '(dsh-emacs-question-preview dsh-emacs-answer-question))
            (pcase-let ((`(,status . ,output)
                         (dsh-test--fresh-process
                          `(progn
                             (require 'ert)
                             (require 'cl-lib)
                             (require 'crm)
                             (load ,loaddefs nil t)
                             (should (autoloadp (symbol-function ',command)))
                             (should-not (featurep 'dsh-emacs))
                             (if (eq ',command 'dsh-emacs-answer-question)
                                 (should
                                  (equal
                                   (should-error (call-interactively ',command)
                                                 :type 'user-error)
                                   '(user-error "Not in a dsh chat buffer")))
                               (let ((choices 0) (texts 0))
                                 (cl-letf (((symbol-function 'completing-read-multiple)
                                            (lambda (&rest _)
                                              (cl-incf choices) nil))
                                           ((symbol-function 'read-string)
                                            (lambda (&rest _)
                                              (cl-incf texts) "")))
                                   (call-interactively ',command))
                                 (should (= choices 2))
                                 (should (= texts 1))))
                             (should (featurep 'dsh-emacs))))))
              (ert-info ((format "%s: %s" command output))
                (should (equal status 0))))))
      (delete-directory directory t))))

(ert-deftest dsh-emacs-test-questions-events-cancel-without-entry-point ()
  :tags '(dsh-unit)
  (pcase-let ((`(,status . ,output)
               (dsh-test--fresh-process
                '(progn
                   (require 'ert)
                   (require 'dsh-emacs-events)
                   (setq dsh-emacs--question-queue
                         '((nil "discard" "s") (nil "keep" "s"))
                         dsh-emacs--approval-queue
                         (list (list :event-id "discard" :chat nil :state 'pending)))
                   (dsh-emacs-events--host-item
                    nil '((type . "cancel") (eventId . "discard")))
                   (should (equal (mapcar #'cadr dsh-emacs--question-queue)
                                  '("keep")))
                   (should-not dsh-emacs--approval-queue)
                   (should-not (featurep 'dsh-emacs))))))
    (ert-info (output)
      (should (equal status 0))
      (should (equal output "")))))

;; --- Test 31f: an ask row renders dsh web's question card — the questions
;; and their numbered options with descriptions replace the argument JSON, and
;; the settled answers check the chosen options and carry free-text answers ---
(defconst dsh-emacs-test--ask-args
  (json-encode
   '((questions . [((id . "q1") (header . "Layout")
                    (question . "Which layout?")
                    (options . [((label . "Stacked")
                                 (description . "Classic rhythm."))
                                ((label . "Compact"))])
                    (multi_select . :json-false))
                   ((id . "q2") (question . "Which details?")
                    (options . [((label . "Chip"))])
                    (multi_select . t))])))
  "Wire arguments of a two-question `ask_user_question' call.")

(ert-deftest dsh-emacs-test-questions-ask-tool-uses-question-variant ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "ask-tool-uses-question-variant"))
    (should (equal "question" (car (dsh-emacs-render--tool-variant "ask_user_question"))))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
              ((symbol-function 'image-type-available-p) (lambda (&rest _) t))
              ((symbol-function 'create-image) (lambda (svg &rest _) svg)))
      (should (string-match-p
               "M12.5757 7.00012"
               (get-text-property
                0 'display
                (cdr (dsh-emacs-render--tool-variant "ask_user_question"))))))
    (let ((dsh-emacs-render-style 'simple))
      (should (equal "●" (substring-no-properties
                          (cdr (dsh-emacs-render--tool-variant
                                "ask_user_question"))))))
    (should (stringp (cdr (assoc "question" dsh-emacs--tool-icon-svgs))))))

(ert-deftest dsh-emacs-test-questions-ask-pending-card-shows-questionnaire ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "k1" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k1")))
      (ert-info ((format "%s" "ask-pending-card-shows-questionnaire"))
        (should (string-match-p "Ask question · waiting" block))
        (should (string-match-p "^  Q1 · Layout — Which layout\\?$" block))
        (should (string-match-p "^  Q2 · Which details\\?$" block))
        (should (string-match-p "^   1\\.   Stacked$" block))
        (should (string-match-p "^        Classic rhythm\\.$" block))
        (should (string-match-p "^   1\\.   Chip$" block))
        (should (not (string-match-p "^  IN" block)))
        (should (not (string-match-p "^  OUT" block)))))))

;; An empty question text must keep the questionnaire instead of falling back
;; to the raw argument JSON, which would hide every option.
(ert-deftest dsh-emacs-test-questions-ask-empty-text-keeps-options ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event
      1 "k-empty" "ask_user_question"
      (json-encode
       '((questions . [((id . "q1") (question . "")
                        (options . [((label . "A")) ((label . "B"))]))])))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k-empty")))
      (ert-info ((format "%s" "ask-empty-text-keeps-options"))
        (should (string-match-p "Ask question · waiting" block))
        (should (string-match-p "^  Question$" block))
        (should (string-match-p "^   1\\.   A$" block))
        (should (string-match-p "^   2\\.   B$" block))
        (should-not (string-match-p "\"options\"" block))))))

(ert-deftest dsh-emacs-test-questions-ask-answered-card-marks-choices-and-free-text ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "k2" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "k2" nil 0
      (json-encode '((answers . [((id . "q1") (selected . ["Stacked"]))
                                 ((id . "q2") (selected . [])
                                  (custom . "and a summary"))])))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k2")))
      (ert-info ((format "%s" "ask-answered-card-marks-choices-and-free-text"))
        (should (string-match-p "Ask question · 2/2 answered" block))
        (should (string-match-p "^   1\\. ✓ Stacked$" block))
        (should (string-match-p "^   2\\.   Compact$" block))
        (should (string-match-p "^  → and a summary$" block))))))

(ert-deftest dsh-emacs-test-questions-ask-settled-empty-question-reads-skipped ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "k3" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "k3" nil 0
      (json-encode '((answers . [((id . "q1") (selected . []))])))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k3")))
      (ert-info ((format "%s" "ask-settled-empty-question-reads-skipped"))
        (should (string-match-p "Ask question · 0/1 answered" block))
        (should (string-match-p "^  Skipped$" block))))))

;; An abandoned ask is the user's own decision: the row interrupts instead of
;; failing red, like dsh web's ASK_ABORTED state.
(ert-deftest dsh-emacs-test-questions-ask-aborted-row-interrupts-instead-of-failing ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "k4" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "k4" t nil "Error: ask_user_question was aborted before the user answered"
      '((name . "UserQuestionError") (code . "ASK_ABORTED")
        (reason . "User abandoned the questions"))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k4")))
      (ert-info ((format "%s" "ask-aborted-row-interrupts-instead-of-failing"))
        (should (string-match-p "◐ Ask question · interrupted" block))
        (should (string-match-p
                 (regexp-quote
                  "This question set was interrupted before answers were submitted.")
                 block))
        (should (not (string-match-p (regexp-quote "✗ failed") block)))))))

;; A dismissed ask (ASK_CANCELLED) is the user's own decision too: the row
;; settles green with the outcome, and the questionnaire stays as the record.
(ert-deftest dsh-emacs-test-questions-ask-cancelled-row-settles-instead-of-failing ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "k8" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "k8" t nil "the user cancelled ask_user_question"
      '((name . "UserQuestionError") (code . "ASK_CANCELLED")
        (reason . "the user cancelled ask_user_question"))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k8")))
      (ert-info ((format "%s" "ask-cancelled-row-settles-instead-of-failing"))
        (should (string-match-p "Ask question · cancelled" block))
        (should (string-match-p "^  Q1 · Layout — Which layout\\?$" block))
        (should (string-match-p
                 (regexp-quote
                  "This question set was cancelled before answers were submitted.")
                 block))
        (should (not (string-match-p (regexp-quote "✗ failed") block)))))))

;; A malformed option element (a string or a number where the wire promised
;; an object) is dropped at the protocol boundary: the question still renders
;; and nothing signals out of the event stream.
(ert-deftest dsh-emacs-test-questions-ask-malformed-option-elements-are-dropped ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event
      1 "k7" "ask_user_question"
      "{\"questions\":[{\"id\":\"q1\",\"header\":\"Layout\",\"question\":\"Which?\",\"options\":[\"Yes\",42,{\"label\":\"Stacked\"}]}]}"))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k7")))
      (ert-info ((format "%s" "ask-malformed-option-elements-are-dropped"))
        (should (string-match-p "Ask question · waiting" block))
        (should (string-match-p "^  Layout — Which\\?$" block))
        (should (string-match-p "^   1\\.   Stacked$" block))
        (should (not (string-match-p "Yes" block)))))))

;; A call the ask card cannot describe (no usable questions) keeps the ioCard.
(ert-deftest dsh-emacs-test-questions-ask-unusable-arguments-keep-the-iocard ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "k5" "ask_user_question" "{}"))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event 2 "k5" nil 0 "no questions given"))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k5")))
      (ert-info ((format "%s" "ask-unusable-arguments-keep-the-iocard"))
        (should (string-match-p "^  OUT no questions given$" block))))))

;; A malformed question element (a string or a number where the wire promised
;; an object) must decline instead of signalling out of the event stream.
(ert-deftest dsh-emacs-test-questions-ask-malformed-question-elements-keep-the-iocard ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "k6" "ask_user_question"
                                      "{\"questions\":[\"oops\",42,null]}"))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-k6")))
      (ert-info ((format "%s" "ask-malformed-question-elements-keep-the-iocard"))
        (should (string-match-p "Ask question" block))
        (should (string-match-p "oops" block))
        (should (not (string-match-p "Q1" block)))))))

;; the question protocol preserves the description text
;; and the raw option labels,
;; and treats only JSON true as multiple select.
(ert-deftest dsh-emacs-test-questions-question-protocol-keeps-details-and-option-order ()
  :tags '(dsh-unit)
  (let* ((wire '((id . "q-details") (question . "Which routes?")
                 (header . "Routes") (detail . "Choose every required route.")
                 (options . [((label . "A,B") (description . "Comma label."))
                             ((label . "C"))])
                 (multiSelect . t)))
         (question (dsh-protocol-question--from-alist wire)))
    (ert-info ((format "%s" "question-protocol-keeps-details-and-option-order"))
      (should (equal "q-details" (dsh-protocol-question-id question)))
      (should (equal "Which routes?" (dsh-protocol-question-text question)))
      (should (equal "Routes" (dsh-protocol-question-header question)))
      (should (equal "Choose every required route."
                     (dsh-protocol-question-detail question)))
      (should (listp (dsh-protocol-question-options question)))
      (should (equal '("A,B" "C")
                     (mapcar #'dsh-protocol-question-option-label
                             (dsh-protocol-question-options question))))
      (should (equal "Comma label."
                     (dsh-protocol-question-option-description
                      (car (dsh-protocol-question-options question)))))
      (should (null (dsh-protocol-question-option-description
                     (cadr (dsh-protocol-question-options question)))))
      (should (dsh-protocol-question-multi-select question))
      (should (eq question (dsh-protocol--struct #'dsh-protocol-question-p
                                                 #'dsh-protocol-question--from-alist
                                                 question))))
    (dolist (false-value '(nil :json-false))
      (ert-info ((format "%s" (format "question-protocol-single-for-%s" false-value)))
        (should (not (dsh-protocol-question-multi-select
                      (dsh-protocol-question--from-alist
                       `((multiSelect . ,false-value))))))))))

;; The ask tool's own arguments spell the flag `multi_select' where the ask
;; request spells it `multiSelect'; both decode to the same struct.
(ert-deftest dsh-emacs-test-questions-question-protocol-decodes-tool-argument-spelling ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "question-protocol-decodes-tool-argument-spelling"))
    (should (dsh-protocol-question-multi-select
             (dsh-protocol-question--from-alist '((id . "q") (multi_select . t)))))
    (should (not (dsh-protocol-question-multi-select
                  (dsh-protocol-question--from-alist
                   '((id . "q") (multi_select . :json-false))))))))

;; A malformed option element declines at the wire boundary instead of
;; signalling out of the constructor's `assq'.
(ert-deftest dsh-emacs-test-questions-question-protocol-drops-malformed-option-elements ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "question-protocol-drops-malformed-option-elements"))
    (should (equal '("Stacked")
                   (mapcar #'dsh-protocol-question-option-label
                           (dsh-protocol-question-options
                            (dsh-protocol-question--from-alist
                             '((id . "q") (question . "Which?")
                               (options . ["oops" ((label . "Stacked")) 42])))))))))

;; session identifier: prefer the active chat buffer's name; with no buffer
;; fall back to dsh: <id>, truncated; empty when there is no session-id (a
;; direct call in a test adds no prefix)
(ert-deftest dsh-emacs-test-questions-question-session-label-uses-chat-buffer-name ()
  :tags '(dsh-unit)
  (let ((buf (get-buffer-create " *dsh-test-label-buf*")))
    (unwind-protect
        (progn
          (ert-info ((format "%s" "question-session-label-uses-chat-buffer-name"))
            (should (equal " *dsh-test-label-buf*"
                           (let ((dsh-emacs--chat-buffers
                                  (make-hash-table :test 'equal)))
                             (puthash "sess-l" buf dsh-emacs--chat-buffers)
                             (dsh-emacs--question-session-label "sess-l")))))
          (ert-info ((format "%s" "question-session-label-truncates-long"))
            (should (equal (concat "dsh: " (make-string 32 ?x) "…")
                           (let ((dsh-emacs--chat-buffers
                                  (make-hash-table :test 'equal))
                                 (dsh-emacs--sessions nil))
                             (dsh-emacs--question-session-label
                              (make-string 50 ?x))))))
          (ert-info ((format "%s" "question-session-label-nil-id-empty"))
            (should (equal ""
                           (let ((dsh-emacs--chat-buffers
                                  (make-hash-table :test 'equal)))
                             (dsh-emacs--question-session-label nil))))))
      (when (buffer-live-p buf) (kill-buffer buf)))))

;; candidates: numbered from 1, all of them the options themselves (no extra
;; "type an answer" sentinel -- typing text directly is the answer). The
;; number belongs to the option, so a comma-separated answer may use either
;; numbers or labels.
(ert-deftest dsh-emacs-test-questions-question-candidates-are-numbered-options ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "question-candidates-are-numbered-options"))
    (should (equal '("1. Yes" "2. No")
                   (dsh-emacs--question-pick-labels '("Yes" "No"))))))

;; answer values may be numeric candidates, bare labels,
;; or labels that already carry a numeric prefix;
;; all must be restored to the original label.
(ert-deftest dsh-emacs-test-questions-question-label-of-accepts-number-or-label ()
  :tags '(dsh-unit)
  (let ((labels '("Yes" "2. Version" "[x] Literal" "A,B")))
    (ert-info ((format "%s" "question-label-of-accepts-number-or-label"))
      (should (equal "Yes" (dsh-emacs--question-label-of "1. Yes" labels)))
      (should (equal "Yes" (dsh-emacs--question-label-of "Yes" labels)))
      (should (equal "2. Version" (dsh-emacs--question-label-of "2. 2. Version" labels)))
      (should (equal "2. Version" (dsh-emacs--question-label-of "2. Version" labels)))
      (should (equal "[x] Literal" (dsh-emacs--question-label-of "3. [x] Literal" labels)))
      (should (equal "A,B" (dsh-emacs--question-label-of "4. A,B" labels)))
      (should (equal "Yes" (dsh-emacs--question-label-of "1" labels)))
      (should (equal "2. Version" (dsh-emacs--question-label-of "2" labels)))
      (should (equal "[x] Literal" (dsh-emacs--question-label-of "3" labels)))
      (should (null (dsh-emacs--question-label-of "0" labels)))
      (should (null (dsh-emacs--question-label-of "9" labels)))
      (should (null (dsh-emacs--question-label-of "9. Nope" labels)))
      (should (null (dsh-emacs--question-label-of "Nope" labels))))))

;; unexpanded prefix: parse only when it is uniquely decidable
;; (case-insensitive); an ambiguous prefix stays literal.
(ert-deftest dsh-emacs-test-questions-question-label-of-resolves-unambiguous-prefix ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "question-label-of-resolves-unambiguous-prefix"))
    (should (equal "Alpha" (dsh-emacs--question-label-of "alph" '("Alpha" "Beta" "Gamma"))))
    (should (equal "Alpha" (dsh-emacs--question-label-of "ALPH" '("Alpha" "Beta" "Gamma"))))
    (should (equal "Beta" (dsh-emacs--question-label-of "be" '("Alpha" "Beta" "Gamma"))))
    (should (null (dsh-emacs--question-label-of "A" '("Alpha" "Alphabet"))))
    (should (null (dsh-emacs--question-label-of "Al" '("Alpha" "Alphabet"))))
    (should (equal "Alpha" (dsh-emacs--question-label-of "Alpha" '("Alpha" "Alphabet"))))
    (should (equal "2" (dsh-emacs--question-label-of "1" '("2" "Version"))))
    (should (equal "2" (dsh-emacs--question-label-of "2" '("2" "Version"))))
    (should (equal "Version" (dsh-emacs--question-label-of "2" '("Alpha" "Version"))))
    (should (equal "x" (dsh-emacs--question-label-of "10" (make-list 10 "x"))))
    (should (null (dsh-emacs--question-label-of "0" '("Alpha" "Beta"))))))

;; The ordinal is display-only: candidates stay plain labels so deleting a
;; completed option leaves an empty answer instead of a stale "1. " prefix.
(ert-deftest dsh-emacs-test-questions-question-affixation-numbers-labels ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--question-current
          (dsh-protocol-question--from-alist
           '((id . "ann") (question . "Choose?")
             (options . [((label . "Alpha") (description . "Safe route."))
                         ((label . "Beta"))]))))
         (dsh-emacs--question-options
          (dsh-protocol-question-options dsh-emacs--question-current))
         (dsh-emacs--question-roster '("Alpha" "Beta"))
         (rows (dsh-emacs--question-affixation
                '("Alpha" "Beta" "something else"))))
    (ert-info ((format "%s" "question-affixation-numbers-labels"))
      (should (equal '("Alpha" "1. " "  Safe route.")
                     (list (nth 0 (nth 0 rows))
                           (nth 1 (nth 0 rows))
                           (substring-no-properties (nth 2 (nth 0 rows))))))
      (should (equal '("Beta" "2. " "")
                     (list (nth 0 (nth 1 rows))
                           (nth 1 (nth 1 rows))
                           (substring-no-properties (nth 2 (nth 1 rows))))))
      (should (equal '("something else" "" "")
                     (list (nth 0 (nth 2 rows))
                           (nth 1 (nth 2 rows))
                           (substring-no-properties (nth 2 (nth 2 rows))))))
      (should (eq 'dsh-emacs-meta-face
                  (get-text-property 0 'face (nth 2 (nth 0 rows))))))))

;; Typing a number still completes to the plain label, so the inserted text
;; carries no ordinal.
(ert-deftest dsh-emacs-test-questions-question-completion-table-accepts-numbers ()
  :tags '(dsh-unit)
  (let ((table (dsh-emacs--question-completion-table
                '("Alpha" "Beta" "Gamma"))))
    (ert-info ((format "%s" "question-completion-table-accepts-numbers"))
      (should (equal '("Alpha") (all-completions "1" table)))
      (should (equal '("Alpha") (all-completions "1. " table)))
      (should (equal '("Alpha") (all-completions "1. Al" table)))
      (should (equal '("Beta") (all-completions "2" table)))
      (should (equal '("Alpha" "Beta" "Gamma")
                     (all-completions "" table)))
      (should (equal '("Beta") (all-completions "Beta" table))))))

;; single select: likewise one read (CRM takes only one value),
;; numeric candidate -> original label.
(ert-deftest dsh-emacs-test-questions-question-choice-single-label ()
  :tags '(dsh-unit)
  (let ((reads '(("1. Yes"))))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (&rest _) (or (pop reads) (error "Unexpected read")))))
      (ert-info ((format "%s" "question-choice-single-label"))
        (should (equal '((id . "q1") (selected . ["Yes"]))
                       (dsh-emacs--question-choice
                        '((id . "q1") (question . "Proceed?")
                          (options . (((label . "Yes")) ((label . "No"))))))))))))

;; Typing a number and pressing RET without completing also selects that option.
(ert-deftest dsh-emacs-test-questions-question-choice-bare-number ()
  :tags '(dsh-unit)
  (let ((reads '(("1") ("2. "))))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (&rest _) (or (pop reads) (error "Unexpected read")))))
      (ert-info ((format "%s" "question-choice-bare-number"))
        (should (equal '((id . "q-number") (selected . ["Yes"]))
                       (dsh-emacs--question-choice
                        '((id . "q-number") (question . "Proceed?")
                          (options . (((label . "Yes")) ((label . "No"))))))))
        (should (equal '((id . "q-number") (selected . ["No"]))
                       (dsh-emacs--question-choice
                        '((id . "q-number") (question . "Proceed?")
                          (options . (((label . "Yes")) ((label . "No"))))))))))))

;; multiple select: the whole answer is read in one go; answers come back in
;; **the question's option order**, not input order (type 2 then 1 and A is
;; still first). Elements may be either a completed candidate or a bare
;; number CRM left unexpanded.
(ert-deftest dsh-emacs-test-questions-question-choice-multi-follows-option-order ()
  :tags '(dsh-unit)
  (let ((reads '(("3. Gamma" "1"))))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (&rest _) (or (pop reads) (error "Unexpected read")))))
      (ert-info ((format "%s" "question-choice-multi-follows-option-order"))
        (should (equal '((id . "q2") (selected . ["Alpha" "Gamma"]))
                       (dsh-emacs--question-choice
                        '((id . "q2") (question . "Pick?") (multiSelect . t)
                          (options . (((label . "Alpha")) ((label . "Beta"))
                                      ((label . "Gamma"))))))))))))

;; empty input = skip that question; skipping does not depend on any candidate.
(ert-deftest dsh-emacs-test-questions-question-choice-multi-empty-input-skips ()
  :tags '(dsh-unit)
  (let ((reads '(nil)))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (&rest _) (pop reads))))
      (ert-info ((format "%s" "question-choice-multi-empty-input-skips"))
        (should (equal '((id . "q3") (selected . []))
                       (dsh-emacs--question-choice
                        '((id . "q3") (question . "Pick?") (multiSelect . t)
                          (options . (((label . "A")) ((label . "B"))))))))))

;; Empty text still reads the options; the prompt substitutes a placeholder
;; instead of starting with a bare hint.
(ert-deftest dsh-emacs-test-questions-question-choice-empty-text-uses-placeholder ()
  :tags '(dsh-unit)
  (let (prompt)
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (value &rest _) (setq prompt value) nil)))
      (dsh-emacs--question-choice
       '((id . "q-empty") (question . "")
         (options . (((label . "A")) ((label . "B")))))))
    (ert-info ((format "%s" "question-choice-empty-text-uses-placeholder"))
      (should (string-match-p "\\`Question " prompt)))))))

;; Whitespace is not a custom answer: deleting an option can leave spaces.
(ert-deftest dsh-emacs-test-questions-question-choice-whitespace-is-skip ()
  :tags '(dsh-unit)
  (cl-letf (((symbol-function 'completing-read-multiple)
             (lambda (&rest _) '(" "))))
    (ert-info ((format "%s" "question-choice-whitespace-is-skip"))
      (should (equal '((id . "q-space") (selected . []))
                     (dsh-emacs--question-choice
                      '((id . "q-space") (question . "Pick?")
                        (options . (((label . "A")) ((label . "B")))))))))))

;; no "type an answer" candidate: typing text directly is the answer, same
;; for multiple and single select, and there is only one read (no more
;; "choose Type answer... then read again" -- reads are taken only once).
(ert-deftest dsh-emacs-test-questions-question-choice-typed-text-is-the-answer ()
  :tags '(dsh-unit)
  (let ((served 0))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (&rest _) (cl-incf served) '("my own note"))))
      (ert-info ((format "%s" "question-choice-typed-text-is-the-answer"))
        (should (equal '((id . "q4") (selected . []) (custom . "my own note"))
                       (dsh-emacs--question-choice
                        '((id . "q4") (question . "Pick?") (multiSelect . t)
                          (options . (((label . "A")) ((label . "B"))))))))
        (should (equal '((id . "q5") (selected . []) (custom . "my own note"))
                       (dsh-emacs--question-choice
                        '((id . "q5") (question . "Proceed?")
                          (options . (((label . "Yes")) ((label . "No"))))))))
        (should (= 2 served))))))

;; partly parseable, partly not -> treat the whole input as text: never keep
;; only the parseable part and silently drop the rest (e.g. typing 2,3 when
;; only two options remain).
(ert-deftest dsh-emacs-test-questions-question-choice-partially-matched-input-stays-text ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "question-choice-partially-matched-input-stays-text"))
    (should (equal '((id . "q6a") (selected . []) (custom . "2, 3"))
                   (cl-letf (((symbol-function 'completing-read-multiple)
                              (lambda (&rest _) '("2" "3"))))
                     (dsh-emacs--question-choice
                      '((id . "q6a") (question . "Pick?") (multiSelect . t)
                        (options . (((label . "Alpha")) ((label . "Beta")))))))))
    (should (equal '((id . "q6b") (selected . []) (custom . "1, nonsense"))
                   (cl-letf (((symbol-function 'completing-read-multiple)
                              (lambda (&rest _) '("1" "nonsense"))))
                     (dsh-emacs--question-choice
                      '((id . "q6b") (question . "Pick?") (multiSelect . t)
                        (options . (((label . "Alpha")) ((label . "Beta")))))))))))

;; cannot recall the options, just type text -> that text is the answer (the
;; Emacs completion convention), rather than an error or a silent drop.
(ert-deftest dsh-emacs-test-questions-question-choice-unmatched-input-is-free-text ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "question-choice-unmatched-input-is-free-text"))
    (should (equal '((id . "q6") (selected . []) (custom . "just do it"))
                   (cl-letf (((symbol-function 'completing-read-multiple)
                              (lambda (&rest _) (list "just do it"))))
                     (dsh-emacs--question-choice
                      '((id . "q6") (question . "Pick?") (multiSelect . t)
                        (options . (((label . "A")) ((label . "B")))))))))
    (should (equal '((id . "q6b") (selected . []) (custom . "one, two"))
                   (cl-letf (((symbol-function 'completing-read-multiple)
                              (lambda (&rest _) (list "one" "two"))))
                     (dsh-emacs--question-choice
                      '((id . "q6b") (question . "Pick?") (multiSelect . t)
                        (options . (((label . "A")) ((label . "B")))))))))))

;; No-option questions are still free text: empty input = skip, non-empty = custom.
(ert-deftest dsh-emacs-test-questions-question-choice-no-options-custom ()
  :tags '(dsh-unit)
  (let ((customs '("  free text  " "" " ")))
    (cl-letf (((symbol-function 'read-string)
               (lambda (&rest _) (pop customs))))
      (ert-info ((format "%s" "question-choice-no-options-custom"))
        (should (equal '((id . "q7") (selected . []) (custom . "free text"))
                       (dsh-emacs--question-choice
                        '((id . "q7") (question . "Say?"))))))
      (ert-info ((format "%s" "question-choice-no-options-empty-skips"))
        (should (equal '((id . "q7") (selected . []))
                       (dsh-emacs--question-choice
                        '((id . "q7") (question . "Say?"))))))
      (ert-info ((format "%s" "question-choice-no-options-whitespace-skips"))
        (should (equal '((id . "q7") (selected . []))
                       (dsh-emacs--question-choice
                        '((id . "q7") (question . "Say?")))))))))

;; The Skip command hands the action straight back to the reader (triggered by
;; dsh-emacs-question-skip-key).
(ert-deftest dsh-emacs-test-questions-question-skip-command-returns-skip-action ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "question-skip-command-returns-skip-action"))
    (should (equal "Skip this question"
                   (catch 'dsh-emacs--question-command
                     (dsh-emacs--question-skip-command))))))

;; reader-local keymap: default C-c C-s -> skip (a bare letter cannot be used, or
;; that letter could not be typed in the answer); rebinding takes effect; bare
;; letters stay typeable.
(ert-deftest dsh-emacs-test-questions-question-reader-binds-default-skip-key ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (use-local-map (make-sparse-keymap))
    (use-local-map (dsh-emacs--question-reader-keymap))
    (ert-info ((format "%s" "question-reader-binds-default-skip-key"))
      (should (eq (lookup-key (current-local-map) (kbd "C-c C-s"))
                  'dsh-emacs--question-skip-command))
      (should (null (lookup-key (current-local-map) (kbd "s"))))
      (should (null (lookup-key (current-local-map) (kbd "t")))))))

(ert-deftest dsh-emacs-test-questions-question-reader-honors-rebound-skip-key ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-question-skip-key "C-c s"))
    (with-temp-buffer
      (use-local-map (make-sparse-keymap))
      (use-local-map (dsh-emacs--question-reader-keymap))
      (ert-info ((format "%s" "question-reader-honors-rebound-skip-key"))
        (should (eq (lookup-key (current-local-map) (kbd "C-c s"))
                    'dsh-emacs--question-skip-command))
        (should (null (lookup-key (current-local-map) (kbd "C-c C-s"))))))))

(ert-deftest dsh-emacs-test-questions-question-reader-skip-key-can-be-disabled ()
  :tags '(dsh-unit)
  (let ((dsh-emacs-question-skip-key nil))
    (with-temp-buffer
      (use-local-map (make-sparse-keymap))
      (ert-info ((format "%s" "question-reader-skip-key-can-be-disabled"))
        (should (not (eq (lookup-key (dsh-emacs--question-reader-keymap)
                                     (kbd "C-c C-s"))
                         'dsh-emacs--question-skip-command)))))))

;; reader setup: candidate affixes + question detail into the echo area (both
;; scoped to this minibuffer).
(ert-deftest dsh-emacs-test-questions-question-reader-setup-affixes-and-echo ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--question-current
          (dsh-protocol-question--from-alist
           '((id . "q8") (question . "Proceed?") (detail . "Context here")
             (options . [((label . "Yes") (description . "Go ahead"))
                         ((label . "No"))]))))
         (dsh-emacs--question-options
          (dsh-protocol-question-options dsh-emacs--question-current))
         (dsh-emacs--question-roster '("Yes" "No"))
         (echoed nil))
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (setq echoed (apply #'format fmt args)))))
      (with-temp-buffer
        (use-local-map (make-sparse-keymap))
        (dsh-emacs--question-reader-setup)
        (let* ((affixation (plist-get completion-extra-properties
                                      :affixation-function))
               (rows (funcall affixation '("Yes" "No"))))
          (ert-info ((format "%s" "question-reader-setup-affixes-and-echo"))
            (should (equal '("Yes" "1. " "  Go ahead")
                           (list (nth 0 (nth 0 rows))
                                 (nth 1 (nth 0 rows))
                                 (substring-no-properties (nth 2 (nth 0 rows))))))
            (should (equal '("No" "2. " "")
                           (list (nth 0 (nth 1 rows))
                                 (nth 1 (nth 1 rows))
                                 (substring-no-properties (nth 2 (nth 1 rows))))))
            (should (equal "Context here" echoed))))))))

;; the reader must preselect prompt, not the first item: a frontend preselecting the
;; first item inserts it into the input box, turning "empty input = skip" into
;; "accept the first item" (vertico-measured).
(ert-deftest dsh-emacs-test-questions-question-reader-preselects-the-prompt ()
  :tags '(dsh-unit)
  (let ((vertico-preselect 'first))
    (with-temp-buffer
      (use-local-map (make-sparse-keymap))
      (cl-letf (((symbol-function 'dsh-emacs--question-echo) #'ignore))
        (dsh-emacs--question-reader-setup))
      (ert-info ((format "%s" "question-reader-preselects-the-prompt"))
        (should (eq 'prompt vertico-preselect))))))

;; The multi-select prompt carries a separator hint.
(ert-deftest dsh-emacs-test-questions-question-reader-multi-prompt-hint ()
  :tags '(dsh-unit)
  (let ((prompt nil))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (p &rest _) (setq prompt p) '("1. Yes"))))
      (dsh-emacs--question-choice
       '((id . "q8b") (question . "Proceed?") (multiSelect . t)
         (options . (((label . "Yes") (description . "Go ahead"))
                     ((label . "No"))))))
      (ert-info ((format "%s" "question-reader-multi-prompt-hint"))
        (should (equal "Proceed? (2,3 or names, or your own text; empty = skip): "
                       prompt))))))

;; Single select also explains the meaning of empty input in the prompt.
(ert-deftest dsh-emacs-test-questions-question-reader-single-prompt-hint ()
  :tags '(dsh-unit)
  (let ((prompt nil))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (p &rest _) (setq prompt p) '("1. Yes"))))
      (dsh-emacs--question-choice
       '((id . "q9") (question . "Proceed?")
         (options . (((label . "Yes")) ((label . "No"))))))
      (ert-info ((format "%s" "question-reader-single-prompt-hint"))
        (should (equal "Proceed? (a name or your own text; empty = skip): "
                       prompt))))))

;; candidate order = the question's original option order; the reader shows
;; ordinals as affixes, and the completion frontend must not reorder the plain
;; labels.  Only an identity `display-sort-function'/`cycle-sort-function' on
;; the collection makes that possible -- otherwise vertico reorders by
;; history/length/alphabet by default (and across several questions the list
;; order of the same question batch even differs). CRM passes this metadata
;; through `crm-completion-table' to the frontend's collection
;; (`crm--collection-fn'), so assertions must go through it to cover the table
;; the frontend actually sees.
(ert-deftest dsh-emacs-test-questions-question-reader-pins-option-order ()
  :tags '(dsh-unit)
  (let ((seen 'unset))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (_prompt collection &rest _)
                 (setq seen collection)
                 '("Alpha"))))
      (dsh-emacs--question-choice
       '((id . "q-order") (question . "Pick?") (multiSelect . t)
         (options . (((label . "Zulu")) ((label . "Alpha"))
                     ((label . "Mike"))))))
      (let* ((crm-completion-table seen)
             (metadata (completion-metadata "" #'crm--collection-fn nil)))
        (ert-info ((format "%s" "question-reader-pins-option-order"))
          (should (eq #'identity
                      (completion-metadata-get metadata 'display-sort-function)))
          (should (eq #'identity
                      (completion-metadata-get metadata 'cycle-sort-function)))
          (should (equal '("Zulu" "Alpha" "Mike")
                         (all-completions "" #'crm--collection-fn nil))))))))

;; The preview command demos a whole batch of questions (multi-select + single
;; select + no-option): each question goes through the same reader, answers are
;; collected in frame order, then echoed as a whole (local demo, no RPC).
(ert-deftest dsh-emacs-test-questions-question-preview-batch-covers-every-shape ()
  :tags '(dsh-unit)
  (let ((option-reads 0)
        (echoed 'unset))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (_prompt collection &rest _)
                 (setq option-reads (1+ option-reads))
                 (list (car (all-completions "" collection)))))
              ((symbol-function 'read-string)
               (lambda (&rest _) "my own addition"))
              ;; Capture only the preview's summary line: reader echo/cleanup also use
              ;; `message'.
              ((symbol-function 'message)
               (lambda (fmt &rest args)
                 (when (equal fmt "Preview answers: %S")
                   (setq echoed (car args))))))
      (dsh-emacs-question-preview)
      (ert-info ((format "%s" "question-preview-batch-covers-every-shape"))
        (should (= 2 option-reads))
        (should (equal '("preview-1" "preview-2" "preview-3")
                       (mapcar (lambda (answer) (cdr (assq 'id answer))) echoed)))
        (should (equal ["UI"]
                       (cdr (assq 'selected (nth 0 echoed)))))
        (should (equal ["Run scripts/verify.sh"]
                       (cdr (assq 'selected (nth 1 echoed)))))
        (should (equal "my own addition" (cdr (assq 'custom (nth 2 echoed)))))))))

;; Frame level: one question answered + one skipped -> answers cover the frame
;; (the skipped question has an empty selected).
(ert-deftest dsh-emacs-test-questions-question-skip-covers-frame-with-empty-selected ()
  :tags '(dsh-unit)
  (let ((picks '(("1. Yes") nil)))
    (cl-letf (((symbol-function 'completing-read-multiple)
               (lambda (&rest _) (pop picks))))
      (ert-info ((format "%s" "question-skip-covers-frame-with-empty-selected"))
        (should (equal '(((id . "qa") (selected . ["Yes"]))
                         ((id . "qb") (selected . [])))
                       (dsh-emacs--collect-question-answers
                        '(((id . "qa") (question . "A?") (multiSelect . t)
                           (options . (((label . "Yes")))))
                          ((id . "qb") (question . "B?") (multiSelect . t)
                           (options . (((label . "Only")))))))))))))

;; 3b) frame dispatch: waterfall frame (user-questions/request) -> minibuffer answer
;; (no card rendered). Via `dsh-emacs-events--host-item' it goes through the full
;; `$events' dispatch surface: the host hands the waterfall with agentId to this
;; client, the events layer resolves the active chat buffer by agentId in
;; `dsh-emacs--chat-buffers' and then calls `dsh-emacs--question-requested'; the
;; answer goes back as a unary $events/result outcome (value = {answers: ...}, echoing
;; the eventId).
(ert-deftest dsh-emacs-test-questions-question-frame-answers-with-result-outcome ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-question*"))
         (responds nil))
    (unwind-protect
        (let ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs-events--client-id "c1")
              (dsh-emacs-enable-notifications nil))
          (puthash "sess-q" chat dsh-emacs--chat-buffers)
          (with-current-buffer chat
            (setq-local dsh-emacs--buffer-session "sess-q"))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (client-id event-id outcome cb)
                       (push (list client-id event-id outcome) responds)
                       (funcall cb t nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (&rest _) '("Yes"))))
            (dsh-emacs-events--host-item
             'process
             '((type . "waterfall")
               (event . "user-questions/request")
               (eventId . "rpc-q")
               (agentId . "sess-q")
               (request . ((questions .
                                      (((id . "q1") (question . "Proceed?")
                                        (options . (((label . "Yes"))
                                                    ((label . "No")))))))))))
            (let ((r (car responds)))
              (ert-info ((format "%s" "question-frame-answers-with-result-outcome"))
                (should (and (equal "c1" (nth 0 r))
                             (equal "rpc-q" (nth 1 r))
                             (equal '((kind . "result")
                                      (value . ((answers .
                                                         [((id . "q1")
                                                           (selected . ["Yes"]))]))))
                                    (nth 2 r))))))
            ;; No tab is inserted any more: after the answer the buffer has no question card
            (let ((text (with-current-buffer chat (buffer-string))))
              (ert-info ((format "%s" "question-frame-inserts-no-card"))
                (should (not (string-match-p "Question" text)))))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

;; 4) multi-question frame: sequential per-question minibuffer selection, only one
;; $events/result outcome sent after all answers
(ert-deftest dsh-emacs-test-questions-question-multi-answers-in-one-result ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-question-multi*"))
         (responds nil)
         (queue '("1. Yes" "1. X")))
    (unwind-protect
        (let ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs-events--client-id "c1")
              (dsh-emacs-enable-notifications nil))
          (puthash "sess-m" chat dsh-emacs--chat-buffers)
          (with-current-buffer chat
            (setq-local dsh-emacs--buffer-session "sess-m"))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (client-id event-id outcome cb)
                       (push (list client-id event-id outcome) responds)
                       (funcall cb t nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (&rest _)
                       (let ((row (pop queue)))
                         (and row (list row))))))
            (dsh-emacs-events--host-item
             'process
             '((type . "waterfall")
               (event . "user-questions/request")
               (eventId . "rpc-m")
               (agentId . "sess-m")
               (request . ((questions .
                                      (((id . "q1") (question . "One?")
                                        (options . (((label . "Yes")) ((label . "No")))))
                                       ((id . "q2") (question . "Two?")
                                        (multiSelect . t)
                                        (options . (((label . "X")) ((label . "Y")))))))))))
            (let ((r (car responds)))
              (ert-info ((format "%s" "question-multi-answers-in-one-result"))
                (should (= 1 (length responds)))
                (should (equal "c1" (nth 0 r)))
                (should (equal "rpc-m" (nth 1 r)))
                (should (equal '((kind . "result")
                                 (value . ((answers .
                                                    [((id . "q1") (selected . ["Yes"]))
                                                     ((id . "q2") (selected . ["X"]))]))))
                               (nth 2 r)))))
            ;; Still no card is inserted (pure minibuffer answering)
            (let ((text (with-current-buffer chat (buffer-string))))
              (ert-info ((format "%s" "question-multi-inserts-no-card"))
                (should (not (string-match-p "Question" text)))))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

;; 5) frame dispatch: C-g/ESC -> abandon the whole question group: answered with
;; outcome kind `rejected' + error body (name/message = the kept cancelled intent,
;; the same signal as dsh web's abandon); the host withdraws that ask as cancelled.
;; Regression: the old code never answered, the host stayed pending,
;; and the agent turn hung forever.
(ert-deftest dsh-emacs-test-questions-question-frame-c-g-declines-waterfall ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-question-cg*"))
         (responds nil))
    (unwind-protect
        (let ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs-events--client-id "c1")
              (dsh-emacs-enable-notifications nil))
          (puthash "sess-qc" chat dsh-emacs--chat-buffers)
          (with-current-buffer chat
            (setq-local dsh-emacs--buffer-session "sess-qc"))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (client-id event-id outcome cb)
                       (push (list client-id event-id outcome) responds)
                       (funcall cb t nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (&rest _) (signal 'quit nil))))
            (dsh-emacs-events--host-item
             'process
             '((type . "waterfall")
               (event . "user-questions/request")
               (eventId . "rpc-qc")
               (agentId . "sess-qc")
               (request . ((questions .
                                      (((id . "q1") (question . "Proceed?")
                                        (options . (((label . "Yes")))))))))))
            (ert-info ((format "%s" "question-frame-c-g-declines-waterfall"))
              (should (equal (list (list "c1" "rpc-qc"
                                         '((kind . "rejected")
                                           (error . ((name . "cancelled")
                                                     (message . "User abandoned the questions"))))))
                             responds)))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

;; 6) frame dispatch: must answer while history is loading too (pending questions
;; replayed by the mux arrive when opened)
(ert-deftest dsh-emacs-test-questions-question-frame-during-history-load-answered ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-question-load*"))
         (responds nil))
    (unwind-protect
        (let ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs-events--client-id "c1")
              (dsh-emacs-enable-notifications nil))
          (puthash "sess-ql" chat dsh-emacs--chat-buffers)
          (with-current-buffer chat
            (setq-local dsh-emacs--buffer-session "sess-ql")
            (setq-local dsh-emacs--event-history-loading t))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (_client-id event-id _outcome cb)
                       (push event-id responds)
                       (funcall cb t nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (&rest _) '("Yes"))))
            (dsh-emacs-events--host-item
             'process
             '((type . "waterfall")
               (event . "user-questions/request")
               (eventId . "rpc-ql")
               (agentId . "sess-ql")
               (request . ((questions .
                                      (((id . "q1") (question . "Proceed?")
                                        (options . (((label . "Yes")))))))))))
            (ert-info ((format "%s" "question-frame-during-history-load-answered"))
              (should (equal '("rpc-ql") responds)))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

;; 7) waterfall for a session with no open chat buffer (foreign / other client) ->
;; this client does not answer and does not prompt; the events layer just hands it to
;; the next taker (outcome kind `next'). Retirement semantics now live in the
;; `$events' cancel frame (see tests 10 and 78e).
(ert-deftest dsh-emacs-test-questions-foreign-no-chat-waterfalls-handed-on ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-question-other*"))
         (responds nil)
         (prompted nil))
    (unwind-protect
        (let ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs-events--client-id "c1")
              (dsh-emacs-enable-notifications nil))
          ;; Register only this client's session "mine"; the foreign session is absent (no
          ;; active chat buffer)
          (puthash "mine" chat dsh-emacs--chat-buffers)
          (with-current-buffer chat
            (setq-local dsh-emacs--buffer-session "mine"))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (client-id event-id outcome cb)
                       (push (list client-id event-id outcome) responds)
                       (funcall cb t nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (&rest _) (setq prompted t) '("Yes")))
                    ((symbol-function 'dsh-emacs-render-approval)
                     (lambda (_) (setq prompted t))))
            ;; Question waterfall for an unopened session -> handed to next taker, no prompt
            (dsh-emacs-events--host-item
             'process
             '((type . "waterfall")
               (event . "user-questions/request")
               (eventId . "rpc-o")
               (agentId . "other-session")
               (request . ((questions .
                                      (((id . "q1") (question . "Proceed?")
                                        (options . (((label . "Yes")))))))))))
            ;; Approval waterfall for an unopened session -> likewise next, no prompt
            (dsh-emacs-events--host-item
             'process
             '((type . "waterfall")
               (event . "approval/request")
               (eventId . "rpc-ao")
               (agentId . "other-session")
               (request . ((toolName . "fs") (reason . "outside")))))
            (ert-info ((format "%s" "foreign-no-chat-waterfalls-handed-on"))
              (should (null prompted))
              (should (= 2 (length responds)))
              (should (cl-every (lambda (r)
                                  (and (equal "c1" (nth 0 r))
                                       (equal '((kind . "next")) (nth 2 r))))
                                responds))
              (should (equal '("rpc-ao" "rpc-o")
                             (mapcar (lambda (r) (nth 1 r)) responds))))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

;; 8) concurrent questions from several sessions: the minibuffer is one global resource,
;; so frames from other sessions arriving mid-answer must queue
;; (FIFO) and be answered serially, and the prompt must carry the owning session
;; identifier
(ert-deftest dsh-emacs-test-questions-question-queue-serial-first ()
  :tags '(dsh-unit)
  (let* ((chat-a (get-buffer-create " *dsh-test-question-a*"))
         (chat-b (get-buffer-create " *dsh-test-question-b*"))
         (responds nil)
         (prompts nil)
         (b-pushed nil))
    (unwind-protect
        (let ((dsh-emacs--sessions nil)
              (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs-enable-notifications nil))
          (setq dsh-emacs--question-queue nil
                dsh-emacs--interaction-active nil)
          (with-current-buffer chat-a
            (setq-local dsh-emacs--buffer-session "sess-a"))
          (with-current-buffer chat-b
            (setq-local dsh-emacs--buffer-session "sess-b"))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (_client-id event-id outcome cb)
                       (push (list event-id outcome) responds)
                       (funcall cb t nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (prompt candidates &rest _)
                       (push prompt prompts)
                       ;; While A's minibuffer waits, session B's question frame arrives: it
                       ;; must queue,
                       ;; not nest a prompt in the same minibuffer
                       (unless b-pushed
                         (setq b-pushed t)
                         (dsh-emacs--question-requested
                          chat-b "rpc-b" "sess-b"
                          (list (list (cons 'id "qb")
                                      (cons 'question "B asks?")
                                      (cons 'options
                                            (list (list (cons 'label "Only"))))))))
                       ;; COLLECTION is the completion table (read-order metadata); take the
                       ;; first item
                       ;; way the UI does, do not destructure directly.
                       (list (car (all-completions "" candidates))))))
            ;; A's frame arrives first (idle -> into the answer slot); while A is answering,
            ;; B's frame queues. questions shape matches the event dispatch: a list of
            ;; question
            ;; alists (an array on the wire, given directly as a list here).
            (dsh-emacs--question-requested
             chat-a "rpc-a" "sess-a"
             (list (list (cons 'id "qa")
                         (cons 'question "A asks?")
                         (cons 'options
                               (list (list (cons 'label "Yes")))))))
            ;; After A is answered B moves into the answer slot and continues;
            ;; $events/result
            ;; matches arrival order
            (let ((r2 (pop responds))
                  (r1 (pop responds)))
              (ert-info ((format "%s" "question-queue-serial-first"))
                (should (equal (list "rpc-a"
                                     '((kind . "result")
                                       (value . ((answers .
                                                          [((id . "qa")
                                                            (selected . ["Yes"]))])))))
                               r1)))
              (ert-info ((format "%s" "question-queue-serial-second"))
                (should (equal (list "rpc-b"
                                     '((kind . "result")
                                       (value . ((answers .
                                                          [((id . "qb")
                                                            (selected . ["Only"]))])))))
                               r2))))
            ;; Every prompt in the serial queue carries the Question N/M frame and its
            ;; question text
            (ert-info ((format "%s" "question-serial-prompts-framed"))
              (should (cl-some (lambda (p)
                                 (string-match-p "Question 1/1 — A asks?" p))
                               prompts))
              (should (cl-some (lambda (p)
                                 (string-match-p "Question 1/1 — B asks?" p))
                               prompts)))
            ;; After answering ends both the answer slot and the queue are empty (no leak
            ;; into
            ;; later tests)
            (ert-info ((format "%s" "question-queue-drained-clean"))
              (should (and (null dsh-emacs--interaction-active)
                           (null dsh-emacs--question-queue))))))
      (when (buffer-live-p chat-a) (kill-buffer chat-a))
      (when (buffer-live-p chat-b) (kill-buffer chat-b)))))

;; 9) duplicate frames for the same event-id (mux replay) must not ask again: while the
;; first frame is being answered, an arriving duplicate must be dropped, not
;; queued and not re-asked.
;; Regression: the same question used to be asked twice (after the first frame was
;; answered the copy entered the queue and popped up again).
(ert-deftest dsh-emacs-test-questions-question-replay-duplicate-asked-once ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-question-dup*"))
         (responds nil)
         (prompts 0)
         (dup-sent nil))
    (unwind-protect
        (let ((dsh-emacs--sessions nil)
              (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs-enable-notifications nil))
          (setq dsh-emacs--question-queue nil
                dsh-emacs--interaction-active nil)
          (with-current-buffer chat
            (setq-local dsh-emacs--buffer-session "sess-dup"))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (_client-id event-id outcome cb)
                       (push (list event-id outcome) responds)
                       (funcall cb t nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (_prompt &rest _)
                       (setq prompts (1+ prompts))
                       ;; While the first frame is answered, a replay copy with the same
                       ;; event-id arrives
                       ;; -> must be dropped. The copy is injected once (pre-fix code
                       ;; answered it
                       ;; again and triggered this stub once more, a re-ask loop -- the very
                       ;; symptom
                       ;; this regression kills).
                       (unless dup-sent
                         (setq dup-sent t)
                         (dsh-emacs--question-requested
                          chat "rpc-dup" "sess-dup"
                          (list (list (cons 'id "qd")
                                      (cons 'question "Dup?")
                                      (cons 'options
                                            (list (list (cons 'label "Yes"))))))))
                       '("Yes"))))
            (dsh-emacs--question-requested
             chat "rpc-dup" "sess-dup"
             (list (list (cons 'id "qd")
                         (cons 'question "Dup?")
                         (cons 'options
                               (list (list (cons 'label "Yes")))))))
            (ert-info ((format "%s" "question-replay-duplicate-asked-once"))
              (should (= 1 prompts))
              (should (= 1 (length responds)))
              (should (equal '("rpc-dup") (mapcar #'car responds))))
            (ert-info ((format "%s" "question-replay-duplicate-drained-clean"))
              (should (and (null dsh-emacs--interaction-active)
                           (null dsh-emacs--question-queue))))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

;; 10) cancel frame (host withdraws a waterfall) -> the queued frame with the same
;; eventId retires, and a replayed requested->cancel pair no longer re-asks a settled
;; question. Retirement semantics live in the `$events' cancel frame (eventId);
;; the wire has no question/resolved push-only envelope.
;; Regression: cancel was ignored and the queued copy kept popping up to the user.
(ert-deftest dsh-emacs-test-questions-question-cancel-retires-queued-frame ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-question-cancel*"))
         (responds nil)
         (prompted nil))
    (unwind-protect
        (let ((dsh-emacs--sessions nil)
              (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs-events--client-id "c1")
              (dsh-emacs-enable-notifications nil))
          (puthash "sess-res" chat dsh-emacs--chat-buffers)
          (setq dsh-emacs--question-queue nil
                dsh-emacs--interaction-active '(question . "occupied"))
          (with-current-buffer chat
            (setq-local dsh-emacs--buffer-session "sess-res"))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (_client-id _event-id _outcome cb)
                       (push t responds)
                       (funcall cb t nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (&rest _) (setq prompted t) '("Yes"))))
            ;; The copy arrives first (queued), then the host withdraws that eventId with a
            ;; cancel
            ;; frame (same replay order)
            (dsh-emacs-events--host-item
             'process
             '((type . "waterfall")
               (event . "user-questions/request")
               (eventId . "rpc-rs")
               (agentId . "sess-res")
               (request . ((questions .
                                      (((id . "q1") (question . "Proceed?")
                                        (options . (((label . "Yes")))))))))))
            (dsh-emacs-events--host-item
             'process
             '((type . "cancel") (eventId . "rpc-rs")))
            (ert-info ((format "%s" "question-cancel-retires-queued-frame"))
              (should (null dsh-emacs--question-queue)))
            ;; After the answer slot is cleared the queue is empty too -> no more popping
            ;; up, no more answering
            (setq dsh-emacs--interaction-active nil)
            (dsh-emacs--interaction-drain)
            (ert-info ((format "%s" "question-cancel-never-prompts"))
              (should (null prompted))
              (should (null responds))
              (should (null dsh-emacs--question-queue)))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

(ert-deftest dsh-emacs-test-questions-approval-cards-independent ()
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (dolist (dsh-emacs-render-style '(full simple))
      (with-temp-buffer
        (dsh-emacs-mode)
        (let ((dsh-emacs--chat-buffers (make-hash-table :test #'equal))
              (dsh-emacs--approval-queue nil)
              (dsh-emacs--interaction-active '(question . "busy"))
              (dsh-emacs-events--client-id "client")
              (dsh-emacs-enable-notifications nil)
              requests reply)
          (puthash "s" (current-buffer) dsh-emacs--chat-buffers)
          (setq-local dsh-emacs--buffer-session "s"
                      dsh-emacs--tool-states (make-hash-table :test #'equal))
          (puthash "call" '(:title "Bash" :args "$ cat /tmp/data")
                   dsh-emacs--tool-states)
          (goto-char dsh-emacs--input-marker)
          (insert "my draft")
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (client event outcome cb)
                       (push (list client event outcome) requests)
                       (setq reply cb))))
            (dolist (id '("first" "first" "second"))
              (dsh-emacs-events--host-item
               nil `((type . "waterfall") (event . "approval/request")
                     (eventId . ,id) (agentId . "s")
                     (request (toolName . "bash") (callId . "call")
                              (reason . ,(concat "Read " id))))))
            (should-not requests)
            (should (equal (dsh-emacs--get-input) "my draft"))
            (should (= (point) (+ dsh-emacs--input-marker 8)))
            (should (= 2 (how-many "Permission required" (point-min) (point-max))))
            (goto-char (point-min))
            (search-forward "Read first")
            (search-forward "$ cat /tmp/data")
            (call-interactively (key-binding (kbd "TAB")))
            (should (equal (button-label (button-at (point))) "[Allow once]"))
            (call-interactively (key-binding (kbd "TAB")))
            (should (equal (button-label (button-at (point))) "[Reject]"))
            (call-interactively (key-binding (kbd "RET")))
            (should (= (point) (dsh-emacs--input-end)))
            (should (equal requests
                           '(("client" "first" ((kind . "result") (value . "rejected"))))))
            (should (string-match-p "Sending" (buffer-string)))
            (should (= 1 (how-many "Allow once" (point-min) (point-max))))
            (funcall reply t nil)
            (should (string-match-p "Rejected" (buffer-string)))
            (should-not (string-match-p "Read first" (buffer-string)))
            (goto-char (point-min))
            (search-forward "Read second")
            (button-activate (next-button (point)))
            (should (equal (car requests)
                           '("client" "second" ((kind . "result") (value . "allowed-once")))))
            (funcall reply t nil)
            (should (string-match-p "Approved" (buffer-string)))
            (should-not (next-button (point-min)))
            (should-not dsh-emacs--approval-queue)
            (should (equal (dsh-emacs--get-input) "my draft"))))))))


(ert-deftest dsh-emacs-test-questions-approval-header-rejects-unknown-state ()
  :tags '(dsh-unit)
  (dolist (state '(unknown nil))
    (let ((err (should-error (dsh-emacs-render--approval-header "bash" state))))
      (should (equal (error-message-string err)
                     (format "Unknown approval state: %S" state))))))

(ert-deftest dsh-emacs-test-questions-approval-card-uses-tool-row-chrome ()
  :tags '(dsh-unit)
  (dolist (style '(full simple))
    (dolist (case '((pending "Permission required" dsh-emacs-tool-pending-face)
                    (approved "Approved" dsh-emacs-tool-success-face)
                    (rejected "Rejected" dsh-emacs-tool-error-face)
                    (cancelled "Approval withdrawn"
                     dsh-emacs-tool-stopped-face)))
      (pcase-let ((`(,state ,title ,face) case))
        (with-temp-buffer
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "s")
          (let ((dsh-emacs-render-style style)
                (dsh-emacs--approval-queue nil)
                (dsh-emacs-enable-notifications nil)
                (id (format "approval-%s-%s" style state)))
            (dsh-emacs--approval-requested
             (current-buffer) id "s" '((toolName . "bash") (reason . "Why")))
            (unless (eq state 'pending)
              (dsh-emacs--approval-update (dsh-emacs--approval-find id) state))
            (let* ((block (dsh-emacs-ui-find-block "approval" id))
                   (model (and block
                               (get-text-property
                                (car block) 'dsh-emacs-ui-state)))
                   (label (alist-get :label-left model))
                   (title-pos (and label (string-match
                                          (regexp-quote title) label))))
              (should block)
              (should (equal (alist-get :label-right model) "Bash"))
              (should (eq (alist-get :header-face model)
                          (if (eq style 'simple)
                              'dsh-emacs-event-row-face
                            face)))
              (should (string-prefix-p "  Why" (alist-get :body model)))
              (should (eq (and (string-suffix-p
                                "\n" (alist-get :body model)) t)
                          (not (eq state 'pending))))
              (should (if (eq state 'pending)
                          (string-prefix-p "  " (alist-get :footer model))
                        (null (alist-get :footer model))))
              (should (equal (get-text-property title-pos 'face label)
                             (if (eq style 'simple)
                                 '(bold dsh-emacs-event-row-face)
                               'dsh-emacs-tool-title-face)))
              ;; A leading glyph and separator precede the title.
              (should (let ((pos (string-match
                                  (concat " " (regexp-quote title))
                                  label)))
                        (and pos (> pos 0)))))))))))

(ert-deftest dsh-emacs-test-questions-approval-indents-multiline-body ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "s")
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs--tool-states (make-hash-table :test #'equal)))
      (puthash "c1" '(:title "Bash" :args "$ echo one\necho two")
               dsh-emacs--tool-states)
      (let ((dsh-emacs-enable-notifications nil))
        (dsh-emacs--approval-requested
         (current-buffer) "id" "s"
         '((toolName . "bash") (reason . "First line\nSecond line")
           (callId . "c1"))))
      (let* ((block (dsh-emacs-ui-find-block "approval" "id"))
             (model (get-text-property (car block) 'dsh-emacs-ui-state))
             (body (substring-no-properties (alist-get :body model))))
        (should (string-match-p
                 (regexp-quote "  First line\n  Second line") body))
        (should (string-match-p
                 (regexp-quote "  $ echo one\n  echo two") body))))))

(ert-deftest dsh-emacs-test-questions-approval-answer-dead-process-buffer-refuses ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let* ((dead (generate-new-buffer " *dsh-dead-process*"))
           (proc (make-pipe-process :name "dsh-dead-buffer"
                                    :buffer dead :noquery t))
           (dsh-emacs-events--host-process proc)
           (dsh-emacs-events--client-id "client")
           (dsh-emacs--approval-queue nil)
           (dsh-emacs-enable-notifications nil)
           sent)
      (unwind-protect
          (progn
            (kill-buffer dead)
            (dsh-emacs--approval-requested
             (current-buffer) "wf" "s"
             '((toolName . "bash") (reason . "why")))
            (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                       (lambda (&rest _) (setq sent t))))
              (let ((err (should-error
                          (dsh-emacs--approval-answer
                           (car dsh-emacs--approval-queue) t)
                          :type 'user-error)))
                (should (equal (error-message-string err)
                               "dsh core connection is not available"))))
            (should-not sent)
            (should (eq (plist-get (car dsh-emacs--approval-queue) :state)
                        'pending))
            (should (next-button (point-min))))
        (when (process-live-p proc) (delete-process proc))
        (when (buffer-live-p dead) (kill-buffer dead))))))

(ert-deftest dsh-emacs-test-questions-approval-stale-button-keeps-point ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (stale (list :source 'live :chat (current-buffer)
                       :event-id "stale" :state 'pending)))
      (let ((inhibit-read-only t))
        (goto-char (point-min))
        (insert-text-button "[Allow once]"
                            'dsh-emacs-approval-frame stale
                            'dsh-emacs-allow t
                            'action #'ignore))
      (goto-char (point-min))
      (let ((button (button-at (point)))
            (before (point)))
        (should button)
        (should-error
         (dsh-emacs-render--approval-action button)
         :type 'user-error)
        (should (= (point) before))))))

(ert-deftest dsh-emacs-test-questions-approval-localization-preserves-audit-and-call-identity ()
  :tags '(dsh-unit)
  (let* ((wire '(("toolName" . "bash") ("callId" . "call-localized")
                 ("reason" . "Audit reason")
                 ("displayReason" . (("en" . "Display reason")
                                     ("zh" . "显示理由")))))
         (original (copy-tree wire))
         (request (dsh-protocol-approval-request--from-alist wire))
         (dsh-emacs-approval-language "zh"))
    (ert-info ((format "%s" "approval-localization-preserves-audit-and-call-identity"))
      (should (equal (dsh-protocol-approval-request-tool-name request) "bash"))
      (should (equal (dsh-protocol-approval-request-call-id request) "call-localized"))
      (should (equal (dsh-protocol-approval-request-reason request) "Audit reason"))
      (should (equal (dsh-emacs--approval-display-reason request) "显示理由"))
      (should (equal wire original)))))

(ert-deftest dsh-emacs-test-questions-approval-localized-card ()
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (dolist (case
             '(("explicit-region" "ZH_cn.UTF-8" "en_US.UTF-8" nil
                ((en . "English") (zh . "中文") (zh-CN . "简体")) "简体")
               ("base-language" "zh-TW" nil nil
                ((en . "English") (zh . "中文")) "中文")
               ("message-locale" nil "zh_CN.UTF-8" "en_US.UTF-8"
                ((en . "English") (zh . "中文")) "中文")
               ("environment-locale" nil nil "zh_CN.UTF-8"
                ((en . "English") (zh . "中文")) "中文")
               ("lc-all-precedence" nil nil
                (("LC_ALL" . "zh_CN.UTF-8") ("LC_MESSAGES" . "en_US.UTF-8")
                 ("LANG" . "en_US.UTF-8"))
                ((en . "English") (zh . "中文")) "中文")
               ("lc-messages-precedence" nil nil
                (("LC_ALL" . "") ("LC_MESSAGES" . "zh_CN.UTF-8")
                 ("LANG" . "en_US.UTF-8"))
                ((en . "English") (zh . "中文")) "中文")
               ("english-fallback" "fr-FR" nil nil
                ((en . "English") (zh . "中文")) "English")
               ("blank-translation" "zh" nil nil
                ((en . "English") (zh . "  \n")) "English")
               ("malformed-translation" "zh" nil nil
                ((en . "English") (zh . 7)) "English")
               ("raw-fallback" "fr" nil nil ((zh . "中文")) "Raw reason")
               ("legacy" "zh" nil nil nil "Raw reason")
               ("malformed-map" "zh" nil nil :json-false "Raw reason")
               ("string-keys" "zh-CN" nil nil
                (("en" . "English") ("ZH_cn" . "简体")) "简体")))
      (pcase-let ((`(,name ,language ,messages ,environment ,translations ,expected)
                   case))
        (let ((chat (generate-new-buffer " *dsh-test-localized-approval*"))
              (dsh-emacs-approval-language language)
              (system-messages-locale messages)
              (process-environment (copy-sequence process-environment))
              (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs--interaction-active '(question . "occupied"))
              (dsh-emacs--question-queue nil)
              (dsh-emacs--approval-queue nil)
              (dsh-emacs-events--client-id "localized-client")
              notified response)
          (unwind-protect
              (progn
                (dolist (variable '("LC_ALL" "LC_MESSAGES" "LANG"))
                  (setenv variable nil))
                (if (listp environment)
                    (dolist (entry environment) (setenv (car entry) (cdr entry)))
                  (setenv "LANG" environment))
                (puthash "localized-session" chat dsh-emacs--chat-buffers)
                (cl-letf (((symbol-function 'dsh-emacs-notify--post)
                           (lambda (_session body _chat) (setq notified body)))
                          ((symbol-function 'dsh-emacs--events-result-async)
                           (lambda (client event outcome callback)
                             (setq response (list client event outcome))
                             (funcall callback t nil))))
                  (dsh-emacs-events--host-item
                   'process
                   `((type . "waterfall") (event . "approval/request")
                     (eventId . "localized-event") (agentId . "localized-session")
                     (request . ((toolName . "bash") (callId . "localized-call")
                                 (reason . "Raw reason")
                                 (displayReason . ,translations)))))
                  (ert-info ((format "%s" (concat "approval-localized-queued-" name)))
                    (should-not response)
                    (let ((frame (dsh-emacs--approval-find "localized-event")))
                      (should (eq (plist-get frame :state) 'pending))
                      (should (equal (plist-get frame :display-reason) expected))
                      (should (equal (dsh-protocol-approval-request-reason
                                      (plist-get frame :request))
                                     "Raw reason")))
                    (should (equal notified (concat "Approval: " expected))))
                  (setq dsh-emacs-approval-language "de")
                  (ert-info ((format "%s" (concat "approval-localized-card-" name)))
                    (with-current-buffer chat
                      (goto-char (point-min))
                      (search-forward expected)
                      (should (eq (get-text-property (1- (point)) 'face)
                                  'dsh-emacs-approval-justification-face))
                      (button-activate (previous-button (point-max))))
                    (should (equal response '("localized-client" "localized-event"
                                              ((kind . "result") (value . "rejected")))))
                    (should (null dsh-emacs--approval-queue))
                    (should (equal dsh-emacs--interaction-active
                                   '(question . "occupied"))))))
            (kill-buffer chat)))))))

;; --- Test 78a1: cancel closes a displayed question, no stale outcome sent back ---
(ert-deftest dsh-emacs-test-questions-question-active-cancel-closes-without-response ()
  :tags '(dsh-unit)
  (let ((chat (get-buffer-create " *dsh-test-question-active-cancel*"))
        (responds nil)
        (aborted nil))
    (unwind-protect
        (let ((dsh-emacs--question-queue nil)
              (dsh-emacs--interaction-active nil)
              (dsh-emacs--approval-queue nil)
              (dsh-emacs--waterfall-cancelled-event-id nil)
              (dsh-emacs-enable-notifications nil))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (&rest args) (push args responds)))
                    ((symbol-function 'active-minibuffer-window)
                     (lambda () t))
                    ((symbol-function 'abort-recursive-edit)
                     (lambda () (setq aborted t) (signal 'quit nil)))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (&rest _)
                       (dsh-emacs--question-cancelled "wf-active-q")
                       '("Yes"))))
            (dsh-emacs--question-requested
             chat "wf-active-q" "sess-q"
             '(((id . "q1") (question . "Proceed?")
                (options . (((label . "Yes")))))))
            (ert-info ((format "%s" "question-active-cancel-closes-without-response"))
              (should aborted)
              (should (null responds))
              (should (null dsh-emacs--interaction-active))
              (should (null dsh-emacs--waterfall-cancelled-event-id)))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

(ert-deftest dsh-emacs-test-questions-approval-shortcuts ()
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-events--client-id "client")
          requests reply)
      (with-temp-buffer
        (dsh-emacs--approval-requested
         (current-buffer) "foreign" "s2"
         '((toolName . "tool")))
        (with-temp-buffer
          (dsh-emacs-mode)
          (should-not (eq (key-binding (kbd "C-c n")) 'dsh-emacs-reject-tool))
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (_client event outcome callback)
                       (push (cons event (alist-get 'value outcome)) requests)
                       (setq reply callback))))
            (dolist (id '("first" "second" "third"))
              (dsh-emacs--approval-requested
               (current-buffer) id "s"
               `((toolName . "bash") (reason . ,id))))
            ;; A card's body selects that request, even away from the buttons.
            (goto-char (point-min))
            (search-forward "second")
            (should (eq (key-binding (kbd "C-c n")) 'dsh-emacs-reject-tool))
            (call-interactively (key-binding (kbd "C-c n")))
            (should (equal requests '(("second" . "rejected"))))
            ;; Never let an inactive card redirect a decision to another one.
            (goto-char (point-min))
            (search-forward "Sending")
            (should-error (call-interactively (key-binding (kbd "C-c y")))
                          :type 'user-error)
            (funcall reply t nil)
            (goto-char (point-min))
            (search-forward "Rejected")
            (should-error (call-interactively (key-binding (kbd "C-c y")))
                          :type 'user-error)
            (goto-char dsh-emacs--input-marker)
            (insert "draft")
            (backward-char 2)
            (call-interactively (key-binding (kbd "C-c y")))
            (should (equal (car requests) '("first" . "allowed-once")))
            (let ((first-reply reply))
              (call-interactively (key-binding (kbd "C-c n")))
              (should (equal (car requests) '("third" . "rejected")))
              (funcall reply t nil)
              (funcall first-reply t nil))
            (should (= (point) (+ dsh-emacs--input-marker 3)))
            (should (equal (dsh-emacs--get-input) "draft"))
            (should (= (length requests) 3))
            (should (= 1 (length dsh-emacs--approval-queue)))
            (should (dsh-emacs--approval-find "foreign"))
            (should-not (eq (key-binding (kbd "C-c y")) 'dsh-emacs-approve-tool))
            (should-error (dsh-emacs-approve-tool) :type 'user-error)))))))

(ert-deftest dsh-emacs-test-questions-approval-sending-not-actionable ()
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (with-temp-buffer
      (dsh-emacs-mode)
      (let ((dsh-emacs--approval-queue nil)
            (dsh-emacs-events--client-id "client")
            (dsh-emacs-enable-notifications nil)
            (completed 0)
            reply)
        (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                   (lambda (_client _event _outcome callback)
                     (setq reply callback)))
                  ((symbol-function 'completion-at-point)
                   (lambda () (interactive) (cl-incf completed))))
          (dsh-emacs--approval-requested
           (current-buffer) "id" "s" '((toolName . "tool")))
          (button-activate (next-button (point-min)))
          (should (eq (plist-get (car dsh-emacs--approval-queue) :state)
                      'sending))
          (should-not (eq (key-binding (kbd "C-c y"))
                          'dsh-emacs-approve-tool))
          (should-not (eq (key-binding (kbd "C-c n"))
                          'dsh-emacs-reject-tool))
          (goto-char dsh-emacs--input-marker)
          (call-interactively (key-binding (kbd "TAB")))
          (should (= completed 1))
          ;; A failed send makes the card actionable again.
          (funcall reply nil "offline")
          (should (eq (plist-get (car dsh-emacs--approval-queue) :state)
                      'failed))
          (should (eq (key-binding (kbd "C-c y"))
                      'dsh-emacs-approve-tool))
          (should (eq (key-binding (kbd "C-c n"))
                      'dsh-emacs-reject-tool)))))))

(ert-deftest dsh-emacs-test-questions-approval-review ()
  :tags '(dsh-unit)
  (dolist (dsh-emacs-render-style '(full simple))
    (dolist (state '(approved rejected cancelled expired))
      (with-temp-buffer
        (dsh-emacs-mode)
        (let ((dsh-emacs--approval-queue nil)
              (dsh-emacs-enable-notifications nil)
              (dsh-emacs--tool-states (make-hash-table :test #'equal)))
          (dsh-emacs-render--set-tool-state "call" :args "$ pwd")
          (dsh-emacs--approval-requested
           (current-buffer) "id" "s"
           '((toolName . "bash")
             (reason . "Check directory")
             (callId . "call")))
          (should (string-match-p "Check directory" (buffer-string)))
          ;; The tool cache may change before the host closes the request.
          (dsh-emacs-render--set-tool-state "call" :args "$ whoami")
          (dsh-emacs--approval-update (car dsh-emacs--approval-queue) state)
          (goto-char (car (dsh-emacs-ui-find-block "approval" "id")))
          (should-not (string-match-p "Check directory" (buffer-string)))
          (should-not (search-forward "$ pwd" nil t))
          (should (eq (key-binding (kbd "RET")) 'dsh-emacs-ui-toggle-fragment))
          (call-interactively (key-binding (kbd "RET")))
          (should (string-match-p "Check directory" (buffer-string)))
          (should (string-match-p (regexp-quote "$ pwd") (buffer-string)))
          (should-not (string-match-p "whoami" (buffer-string)))
          (should-not (next-button (point-min)))
          (should-error (dsh-emacs-approve-tool) :type 'user-error)
          (call-interactively (key-binding (kbd "RET")))
          (should-not (string-match-p "Check directory" (buffer-string))))))))

(ert-deftest dsh-emacs-test-questions-approval-before-tool-call ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-max-buffer-size 20)
          (dsh-emacs-show-tool-calls t))
      (dsh-emacs--approval-requested
       (current-buffer) "id" "s"
       '((toolName . "bash") (reason . "why") (callId . "call")))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event 1 "call" "bash" "{\"command\":\"pwd\"}"))
      (dsh-emacs-render--trim-buffer)
      (pcase-let
          ((`(,start . ,end) (dsh-emacs-ui-find-block "approval" "id"))
           (`(,tool-start . ,_)
            (dsh-emacs-ui-find-block
             (plist-get (dsh-emacs-render--tool-state "call") :ns)
             (dsh-emacs-render--tool-call-block-id "call"))))
        (should (< tool-start start))
        (should (string-match-p (regexp-quote "$ pwd")
                                (buffer-substring-no-properties start end)))
        (should (eq (get-text-property
                     (text-property-any start end 'face 'dsh-emacs-tool-bash-prompt-face)
                     'face)
                    'dsh-emacs-tool-bash-prompt-face))
        (should (equal (button-label (next-button start)) "[Allow once]"))))))

(ert-deftest dsh-emacs-test-questions-approval-waits-below-earlier-rows ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-show-tool-calls t))
      (dsh-emacs--approval-requested
       (current-buffer) "id" "s"
       '((toolName . "bash") (reason . "why") (callId . "call-a")))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        1 "call-b" "bash" "{\"command\":\"pwd\"}"))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        2 "call-a" "bash" "{\"command\":\"ls\"}"))
      (let ((row-start
             (lambda (call-id)
               (car (dsh-emacs-ui-find-block
                     (plist-get (dsh-emacs-render--tool-state call-id) :ns)
                     (dsh-emacs-render--tool-call-block-id call-id))))))
        (should (< (funcall row-start "call-b")
                   (funcall row-start "call-a")
                   (car (dsh-emacs-ui-find-block "approval" "id"))))))))

(ert-deftest dsh-emacs-test-questions-approval-same-call-keeps-all-anchors ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil))
      (dsh-emacs--approval-requested
       (current-buffer) "approval-a" "s"
       '((toolName . "bash") (reason . "first") (callId . "same-call")))
      (dsh-emacs--approval-requested
       (current-buffer) "approval-b" "s"
       '((toolName . "bash") (reason . "second") (callId . "same-call")))
      (dsh-emacs-render-info "Notice" "detail" "notice")
      (let ((notice (save-excursion
                      (goto-char (point-min))
                      (search-forward "Notice")
                      (match-beginning 0)))
            (card-a (dsh-emacs-ui-find-block "approval" "approval-a"))
            (card-b (dsh-emacs-ui-find-block "approval" "approval-b")))
        (should notice)
        (should card-a)
        (should card-b)
        (should (< notice (car card-a)))
        (should (< notice (car card-b)))))))

(ert-deftest dsh-emacs-test-questions-approval-row-above-settled-card ()
  :tags '(dsh-unit)
  (dolist (state '(approved rejected cancelled expired sending failed))
    (with-temp-buffer
      (dsh-emacs-mode)
      (let ((dsh-emacs--approval-queue nil)
            (dsh-emacs-enable-notifications nil)
            (dsh-emacs-show-tool-calls t))
        (dsh-emacs--approval-requested
         (current-buffer) "id" "s"
         '((toolName . "bash") (reason . "why") (callId . "call-a")))
        (dsh-emacs--approval-update (dsh-emacs--approval-find "id") state)
        (dsh-emacs-render-tool-call
         (dsh-emacs-test--tool-call-event
          1 "call-a" "bash" "{\"command\":\"ls\"}"))
        (let ((row (dsh-emacs-ui-find-block
                    (plist-get (dsh-emacs-render--tool-state "call-a") :ns)
                    (dsh-emacs-render--tool-call-block-id "call-a")))
              (card (dsh-emacs-ui-find-block "approval" "id")))
          (ert-info ((format "state=%s" state))
            (should row)
            (should card)
            (should (< (car row) (car card)))))))))

(ert-deftest dsh-emacs-test-questions-approval-orders-todo-and-plan-rows ()
  :tags '(dsh-unit)
  ;; An earlier todo row in the follow backlog lands above the waiting card.
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-show-tool-calls t)
          (dsh-emacs-show-todos t))
      (dsh-emacs--approval-requested
       (current-buffer) "id" "s"
       '((toolName . "bash") (reason . "why") (callId . "call-a")))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        1 "call-todo" "todo_write"
        "{\"todos\":[{\"content\":\"step\",\"status\":\"pending\"}]}"))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        2 "call-a" "bash" "{\"command\":\"ls\"}"))
      (let ((todo (dsh-emacs-ui-find-block dsh-emacs--todo-namespace "call-todo"))
            (row (dsh-emacs-ui-find-block
                  (plist-get (dsh-emacs-render--tool-state "call-a") :ns)
                  (dsh-emacs-render--tool-call-block-id "call-a")))
            (card (dsh-emacs-ui-find-block "approval" "id")))
        (should todo)
        (should row)
        (should card)
        (should (< (car todo) (car row) (car card))))))
  ;; An approval requested for todo_write itself gets its todo row first;
  ;; once that row exists, later rows append below the card.
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-show-tool-calls t)
          (dsh-emacs-show-todos t))
      (dsh-emacs--approval-requested
       (current-buffer) "todo-id" "s"
       '((toolName . "todo_write") (reason . "why") (callId . "call-todo")))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        1 "call-todo" "todo_write"
        "{\"todos\":[{\"content\":\"step\",\"status\":\"pending\"}]}"))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        2 "call-b" "bash" "{\"command\":\"pwd\"}"))
      (let ((todo (dsh-emacs-ui-find-block dsh-emacs--todo-namespace "call-todo"))
            (card (dsh-emacs-ui-find-block "approval" "todo-id"))
            (row-b (dsh-emacs-ui-find-block
                    (plist-get (dsh-emacs-render--tool-state "call-b") :ns)
                    (dsh-emacs-render--tool-call-block-id "call-b"))))
        (should todo)
        (should card)
        (should row-b)
        (should (< (car todo) (car card) (car row-b))))))
  ;; exit_plan_mode renders a plan card through its own row path.
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-show-tool-calls t))
      (dsh-emacs--approval-requested
       (current-buffer) "plan-id" "s"
       '((toolName . "exit_plan_mode") (reason . "why") (callId . "call-plan")))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        1 "call-plan" "exit_plan_mode" "{\"plan\":\"# Plan\\n\\nDo things\"}"))
      (let ((row (dsh-emacs-ui-find-block
                  (plist-get (dsh-emacs-render--tool-state "call-plan") :ns)
                  (dsh-emacs-render--tool-call-block-id "call-plan")))
            (card (dsh-emacs-ui-find-block "approval" "plan-id")))
        (should row)
        (should card)
        (should (< (car row) (car card)))))))

(ert-deftest dsh-emacs-test-questions-approval-stays-below-earlier-info ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-show-tool-calls t))
      (dsh-emacs--approval-requested
       (current-buffer) "id" "s"
       '((toolName . "bash") (reason . "why") (callId . "call-a")))
      (let ((info (dsh-emacs-render-info "Notice" "detail" "info-1")))
        (dsh-emacs-render-tool-call
         (dsh-emacs-test--tool-call-event
          1 "call-a" "bash" "{\"command\":\"ls\"}"))
        (let ((row (dsh-emacs-ui-find-block
                    (plist-get (dsh-emacs-render--tool-state "call-a") :ns)
                    (dsh-emacs-render--tool-call-block-id "call-a")))
              (card (dsh-emacs-ui-find-block "approval" "id")))
          (should info)
          (should row)
          (should card)
          (should (< (car info) (car row) (car card))))))))

(ert-deftest dsh-emacs-test-questions-approval-hidden-and-ptc-release-anchor ()
  :tags '(dsh-unit)
  ;; A hidden call never renders a row; re-enabling rows must not jump above
  ;; the still-pending approval card.
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-show-tool-calls t))
      (dsh-emacs--approval-requested
       (current-buffer) "hidden-id" "s"
       '((toolName . "bash") (reason . "why") (callId . "call-hidden")))
      (let ((dsh-emacs-show-tool-calls nil))
        (dsh-emacs-render-tool-call
         (dsh-emacs-test--tool-call-event
          1 "call-hidden" "bash" "{\"command\":\"ls\"}")))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        2 "call-b" "bash" "{\"command\":\"pwd\"}"))
      (let ((card (dsh-emacs-ui-find-block "approval" "hidden-id"))
            (row-b (dsh-emacs-ui-find-block
                    (plist-get (dsh-emacs-render--tool-state "call-b") :ns)
                    (dsh-emacs-render--tool-call-block-id "call-b"))))
        (should card)
        (should row-b)
        (should (< (car card) (car row-b))))))
  ;; A nested PTC sub-call approval has no top-level row: it anchors an
  ;; earlier outer row while pending, then stops anchoring once settled.
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-show-tool-calls t))
      (dsh-emacs--approval-requested
       (current-buffer) "ptc-id" "s"
       '((toolName . "bash") (reason . "why") (callId . "call-root:ptc:1")))
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        1 "call-root" "bash" "{\"command\":\"echo root\"}"))
      (dsh-emacs--approval-update (dsh-emacs--approval-find "ptc-id") 'approved)
      (dsh-emacs-render-tool-call
       (dsh-emacs-test--tool-call-event
        2 "call-b" "bash" "{\"command\":\"pwd\"}"))
      (let ((outer (dsh-emacs-ui-find-block
                    (plist-get (dsh-emacs-render--tool-state "call-root") :ns)
                    (dsh-emacs-render--tool-call-block-id "call-root")))
            (card (dsh-emacs-ui-find-block "approval" "ptc-id"))
            (row-b (dsh-emacs-ui-find-block
                    (plist-get (dsh-emacs-render--tool-state "call-b") :ns)
                    (dsh-emacs-render--tool-call-block-id "call-b"))))
        (should outer)
        (should card)
        (should row-b)
        (should (< (car outer) (car card) (car row-b)))))))


(ert-deftest dsh-emacs-test-questions-approval-without-call-id-anchors-live-output ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs-show-tool-calls t))
      (dsh-emacs--approval-requested
       (current-buffer) "id" "s"
       '((toolName . "bash") (reason . "why")))
      (dsh-emacs-render-info "Notice" "detail" "info-1")
      (let ((card (dsh-emacs-ui-find-block "approval" "id")))
        (should card)
        (should (save-excursion
                  (goto-char (point-min))
                  (search-forward "Notice" (car card) t))))
      (dsh-emacs--approval-update (dsh-emacs--approval-find "id") 'approved)
      (dsh-emacs-render-info "Later" "detail" "info-2")
      (let ((card (dsh-emacs-ui-find-block "approval" "id"))
            (later (save-excursion
                     (goto-char (point-min))
                     (search-forward "Later")
                     (match-beginning 0))))
        (should card)
        (should later)
        (should (< (cdr card) later))))))

(ert-deftest dsh-emacs-test-questions-approval-retry-withdraw-and-reconnect ()
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (with-temp-buffer
      (let ((dsh-emacs--approval-queue nil)
            (dsh-emacs-enable-notifications nil)
            (dsh-emacs-events--client-id "one")
            (dsh-emacs--interaction-active '(question . "other"))
            attempts reply)
        (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                   (lambda (client _id decision callback)
                     (push (cons client decision) attempts)
                     (setq reply callback))))
          (dsh-emacs--approval-requested
           (current-buffer) "id" "s"
           '((toolName . "bash") (reason . "Why?")))
          (let ((old (car dsh-emacs--approval-queue)))
            (button-activate (next-button (point-min)))
            (should-not (next-button (point-min)))
            (should-error (dsh-emacs--approval-answer old nil) :type 'user-error)
            (should (= 1 (length attempts)))
            (funcall reply nil "denied")
            (should (string-match-p "Send failed" (buffer-string)))
            (button-activate (next-button (point-min)))
            (should (= 2 (length attempts)))
            (dsh-emacs--approval-cancelled "id")
            (should-not (next-button (point-min)))
            (should-not dsh-emacs--approval-queue)
            (should (string-match-p "Approval withdrawn" (buffer-string)))
            (should (equal dsh-emacs--interaction-active '(question . "other")))
            (setq dsh-emacs-events--client-id "two")
            (dsh-emacs--approval-requested
             (current-buffer) "id" "s"
             '((toolName . "bash") (reason . "New")))
            (funcall reply t nil)
            (should (string-match-p "New" (buffer-string)))
            (should (next-button (point-min)))
            (should-error (dsh-emacs--approval-answer old t) :type 'user-error)
            (dsh-emacs--waterfall-generation-retired)
            (should-not (next-button (point-min)))
            (should (string-match-p "Approval expired" (buffer-string)))
            (should-not dsh-emacs--approval-queue)
            (should (= 2 (length attempts)))))))))

(ert-deftest dsh-emacs-test-questions-reopen-interrupted-batch ()
  "Closing the chat during the second choice must leave the batch answerable."
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (let* ((dsh-emacs--chat-buffers (make-hash-table :test #'equal))
           (dsh-emacs--connection-status 'initial)
           (dsh-emacs--sessions-buffer nil)
           (dsh-emacs-events--client-id "client")
           (dsh-emacs--question-queue nil)
           (dsh-emacs--question-deadlines nil)
           (dsh-emacs--approval-queue nil)
           (dsh-emacs-enable-notifications nil)
           (chat (generate-new-buffer " *closing question*"))
           (request '((type . "waterfall") (event . "user-questions/request")
                      (eventId . "ask") (agentId . "s")
                      (request (timeout (id . "deadline"))
                       (questions . [((id . "layout") (question . "Layout?")
                                      (options . [((label . "Wide"))
                                                  ((label . "Tall"))]))
                                     ((id . "tone") (question . "Tone?")
                                      (options . [((label . "Dark"))
                                                  ((label . "Light"))]))]))))
           choices clocks replies still-queued)
      (unwind-protect
          (cl-letf (((symbol-function 'completing-read-multiple)
                     (lambda (_prompt table &rest _)
                       (push (all-completions "" table) choices)
                       (push (plist-get (dsh-emacs--question-clock-for-event "ask")
                                        :chat)
                             clocks)
                       (pcase (length choices)
                         (2 (kill-buffer chat) (signal 'quit nil))
                         (3 '("2"))
                         (_ '("1")))))
                    ((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (client id outcome callback)
                       ;; Closing the chat during HTTP startup must not
                       ;; reattach a batch that is already being submitted.
                       (setq still-queued (dsh-emacs--question-find id))
                       (push (list client id outcome) replies)
                       (funcall callback t nil))))
            (with-current-buffer chat
              (dsh-emacs-mode)
              (setq-local dsh-emacs--buffer-session "s")
              (puthash "s" chat dsh-emacs--chat-buffers))
            (dsh-emacs-events--host-item nil request)
            (should-not (buffer-live-p chat))
            (should-not replies)
            (should-not dsh-emacs--question-deadlines)
            (should (dsh-emacs-events--host-needed-p))
            ;; A duplicate while detached must not hand the delivery back.
            (dsh-emacs-events--host-item nil request)
            (with-temp-buffer
              (dsh-emacs-mode)
              (setq-local dsh-emacs--buffer-session "other")
              (dsh-emacs-events--follow-snapshot (current-buffer) '((cursor . 0))))
            (should (equal choices '(("Dark" "Light") ("Wide" "Tall"))))
            (should-not replies)
            (with-temp-buffer
              (dsh-emacs-mode)
              (setq-local dsh-emacs--buffer-session "s")
              (puthash "s" (current-buffer) dsh-emacs--chat-buffers)
              (dotimes (_ 2)
                (dsh-emacs-events--follow-snapshot (current-buffer) '((cursor . 0))))
              (should (equal choices '(("Dark" "Light") ("Wide" "Tall")
                                       ("Dark" "Light") ("Wide" "Tall"))))
              (should (equal clocks (list (current-buffer) (current-buffer)
                                          chat chat)))
              (should-not dsh-emacs--question-deadlines)
              (should (equal replies
                             '(("client" "ask"
                                ((kind . "result")
                                 (value (answers . [((id . "layout")
                                                     (selected . ["Tall"]))
                                                    ((id . "tone")
                                                     (selected . ["Dark"]))])))))))
              (should-not still-queued)
              (should-not dsh-emacs--question-queue)))
        (when (buffer-live-p chat) (kill-buffer chat))))))

(ert-deftest dsh-emacs-test-questions-reopen-withdrawn-while-closed ()
  "A detached batch must allow other prompts and release the last core owner."
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (let ((dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs--connection-status 'initial)
          (dsh-emacs--sessions-buffer nil)
          (dsh-emacs-events--client-id "client")
          (dsh-emacs--question-queue nil)
          (dsh-emacs--approval-queue nil)
          (dsh-emacs-enable-notifications nil)
          (chat (generate-new-buffer " *queued question*"))
          replies)
      (unwind-protect
          (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "B"))
                    ((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (_client id _outcome callback)
                       (push id replies)
                       (funcall callback t nil))))
            (with-current-buffer chat
              (dsh-emacs-mode)
              (setq-local dsh-emacs--buffer-session "s")
              (puthash "s" chat dsh-emacs--chat-buffers)
              (let ((dsh-emacs--interaction-active '(late-answer)))
                (dsh-emacs--question-requested
                 chat "withdrawn" "s" '(((id . "a") (question . "A?")))))
              (fundamental-mode))
            (with-temp-buffer
              (dsh-emacs--question-requested
               (current-buffer) "live" "other" '(((id . "b") (question . "B?")))))
            (should (equal replies '("live")))
            (should (process-live-p dsh-emacs-events--host-process))
            (dsh-emacs-events--host-item
             nil '((type . "cancel") (eventId . "withdrawn")))
            (should-not dsh-emacs--question-queue)
            (should-not dsh-emacs-events--host-process)
            (with-current-buffer chat
              (dsh-emacs-mode)
              (setq-local dsh-emacs--buffer-session "s")
              (dsh-emacs-events--follow-snapshot chat '((cursor . 0))))
            (should (equal replies '("live"))))
        (kill-buffer chat)))))

(ert-deftest dsh-emacs-test-questions-approval-detached-delivery ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (let* ((core (current-buffer))
           (dsh-emacs-events--host-process
            (make-pipe-process :name "dsh-test-core" :buffer core :noquery t))
           (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
           (dsh-emacs--approval-queue nil)
           (dsh-emacs-events--client-id "client")
           (dsh-emacs-enable-notifications nil)
           (chat (generate-new-buffer " *approval-send*"))
           origin reply sent)
      (unwind-protect
          (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (_client id _outcome callback)
                       (push id sent)
                       (setq origin (current-buffer) reply callback))))
            (with-current-buffer chat
              (dsh-emacs-mode)
              (dsh-emacs--approval-requested
               chat "id" "s"
               '((toolName . "read") (reason . "Why")))
              (dsh-emacs-approve-tool))
            (kill-buffer chat)
            (should (eq origin core))
            (dsh-emacs-events--host-item
             nil '((type . "waterfall") (event . "approval/request")
                   (eventId . "id") (agentId . "s")))
            (should (equal sent '("id")))
            (funcall reply nil "offline")
            (should (eq (plist-get (dsh-emacs--approval-find "id") :state)
                        'failed))
            (dsh-emacs--waterfall-generation-retired)
            (should-not dsh-emacs--approval-queue)
            (with-temp-buffer
              (dsh-emacs-mode)
              (setq-local dsh-emacs--buffer-session "s")
              (dsh-emacs-events--follow-snapshot (current-buffer) '((cursor . 0)))
              (should-not (next-button (point-min)))))
        (when (buffer-live-p chat) (kill-buffer chat))
        (delete-process dsh-emacs-events--host-process)))))

(ert-deftest dsh-emacs-test-questions-approval-chat-reopen ()
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
          (dsh-emacs--sessions-buffer " *no approval list*")
          (dsh-emacs--connection-status 'initial)
          (dsh-emacs-events--client-id "client")
          (dsh-emacs-enable-notifications nil)
          replies reply)
      (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                 (lambda (client event outcome callback)
                   (setq reply callback)
                   (push (list client event (alist-get 'value outcome)) replies))))
        ;; `with-temp-buffer' suppresses the kill hooks under test.
        (let ((chat (generate-new-buffer " *approval-close*")))
          (unwind-protect
              (with-current-buffer chat
                (dsh-emacs-mode)
                (setq-local dsh-emacs--buffer-session "s")
                (puthash "s" chat dsh-emacs--chat-buffers)
                (dsh-emacs--approval-requested
                 chat "sent" "s"
                 '((toolName . "tool")))
                (button-activate (next-button (point-min)))
                (dsh-emacs--approval-requested
                 chat "open" "s"
                 '((toolName . "bash") (reason . "Inspect") (callId . "call")))
                (dsh-emacs--approval-requested
                 chat "gone" "s"
                 '((toolName . "tool") (reason . "Withdrawn"))))
            (kill-buffer chat)))
        (should (equal replies '(("client" "sent" "allowed-once"))))
        (should (dsh-emacs-events--host-needed-p))
        (funcall reply t nil)
        (dsh-emacs-events--host-item nil '((type . "cancel") (eventId . "gone")))
        (should (= 1 (length dsh-emacs--approval-queue)))
        (should (dsh-emacs--approval-find "open"))
        (with-temp-buffer
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "other")
          (dsh-emacs-events--follow-snapshot (current-buffer) '((cursor . 0)))
          (should-not (next-button (point-min))))
        (with-temp-buffer
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "s")
          (let ((snapshot
                 `((cursor . 1)
                   (records . [((type . "event")
                                (event . ,(dsh-emacs-test--tool-call-event
                                           1 "call" "bash" "{\"command\":\"pwd\"}")))]))))
            (dotimes (_ 2)
              (dsh-emacs-events--follow-snapshot (current-buffer) snapshot)))
          (should (= 1 (how-many "Permission required" (point-min) (point-max))))
          (goto-char (point-min))
          (search-forward "Inspect")
          (search-forward "$ pwd")
          (should (equal (button-label (next-button (point))) "[Allow once]"))
          (dsh-emacs-reject-tool)
          (funcall reply t nil)
          (should (equal replies '(("client" "open" "rejected")
                                   ("client" "sent" "allowed-once"))))
          (should-not dsh-emacs--approval-queue))))))


;; --- Test 78i: desktop notification for questions/approvals (turn-finish style) ---
;; Notify once, when the frame enters the queue; replay copies (dropped as
;; duplicates) do not notify again. The notification body carries the question text /
;; the command line that triggered the call, to help decide while away from the
;; minibuffer.
(ert-deftest dsh-emacs-test-questions-question-notify-on-accept ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-interaction-notify*"))
         (posted nil))
    (unwind-protect
        (let ((dsh-emacs--sessions nil)
              (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
              (dsh-emacs--question-queue nil)
              (dsh-emacs--interaction-active nil)
              (dsh-emacs--approval-queue nil))
          (with-current-buffer chat
            (setq-local dsh-emacs--buffer-session "sess-nt"))
          (cl-letf (((symbol-function 'dsh-emacs-notify--post)
                     (lambda (_session body _buffer) (push body posted)))
                    ((symbol-function 'dsh-emacs--events-result-async)
                     (lambda (&rest _) nil))
                    ((symbol-function 'completing-read-multiple)
                     (lambda (_prompt candidates &rest _)
                       (list (car (all-completions "" candidates)))))
                    ((symbol-function 'read-string)
                     (lambda (&rest _) "free answer")))
            ;; Question frame accepted into the queue -> one notification, body carries its
            ;; text
            (dsh-emacs--question-requested
             chat "rpc-n1" "sess-nt"
             (list (list (cons 'id "q1")
                         (cons 'question "Which dir?")
                         (cons 'options (list (list (cons 'label "a")))))))
            (ert-info ((format "%s" "question-notify-on-accept"))
              (should (equal '("Question: Which dir?") posted)))
            ;; A copy with the same event-id is still queued (mux replay) -> dropped, no
            ;; notify
            (setq posted nil)
            (setq dsh-emacs--question-queue
                  (list (list chat "rpc-n1" "sess-nt"
                              (list (list (cons 'id "q1")
                                          (cons 'question "Which dir?"))))))
            (dsh-emacs--question-requested
             chat "rpc-n1" "sess-nt"
             (list (list (cons 'id "q1") (cons 'question "Which dir?"))))
            (ert-info ((format "%s" "question-notify-replay-dropped"))
              (should (null posted)))
            ;; Approval frame -> notification body carries the triggering command line
            ;; (the chat buffer's transcript)
            (setq posted nil)
            (with-current-buffer chat
              (setq dsh-emacs--tool-states (make-hash-table :test 'equal))
              (puthash "call-n"
                       (list :state 'pending :variant "bash" :icon ">_"
                             :title "Bash" :summary "cat x"
                             :args "$ cat /etc/hostname" :call-time nil :ns nil)
                       dsh-emacs--tool-states))
            (dsh-emacs--approval-requested
             chat "rpc-n2" "sess-nt"
             '((toolName . "bash")
               (reason . "needs outside")
               (callId . "call-n")))
            (ert-info ((format "%s" "approval-notify-body-carries-command"))
              (should (equal '("Approval: $ cat /etc/hostname") posted)))
            ;; A copy with the same event-id is still queued -> dropped, no notify
            (setq posted nil)
            (dsh-emacs--approval-requested
             chat "rpc-n2" "sess-nt"
             '((toolName . "bash")
               (reason . "needs outside")
               (callId . "call-n")))
            (ert-info ((format "%s" "approval-notify-replay-dropped"))
              (should (null posted)))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

;; --- Test 31g: timed `ask_user_question' support (dsh 0.2.0) ---
;;
;; A timed question the user does not answer inside the foreground window
;; stays answerable: the host publishes it as the `userQuestions' projection
;; and the answer goes through `userQuestions/answer'.  These pin the protocol
;; decoding, the projection dispatch into chat-local state, the foreground-wait
;; claim held around the reader, the late-answer RPC, and the pending row.
(ert-deftest dsh-emacs-test-questions-protocol-user-questions-decodes ()
  :tags '(dsh-unit)
  (let* ((view (dsh-protocol-user-questions--from-alist
                '((active . [((callId . "c1")
                              (state . "continued")
                              (questions . [((id . "q1")
                                             (question . "Which?"))
                                            "oops"
                                            ((id . "q2")
                                             (question . "And?")
                                             (options . [((label . "A"))]))]))])
                  (settled . [((callId . "c0")
                               (answers . [((id . "q1")
                                            (selected . ["A"])
                                            (custom . "note"))
                                           ((id . "q2")
                                            (selected . []))]))]))))
         (active (dsh-protocol-user-questions-active view))
         (settled (dsh-protocol-user-questions-settled view)))
    (ert-info ((format "%s" "protocol-user-questions-decodes"))
      (should (= 1 (length active)))
      (should (eq 'continued (dsh-protocol-pending-question-state (car active))))
      (should (equal "c1" (dsh-protocol-pending-question-call-id (car active))))
      (should (= 2 (length (dsh-protocol-pending-question-questions (car active)))))
      (should (= 1 (length settled)))
      (should (equal '("A")
                     (dsh-protocol-question-answer-selected
                      (car (dsh-protocol-settled-question-answers (car settled))))))
      (should (equal "note"
                     (dsh-protocol-question-answer-custom
                      (car (dsh-protocol-settled-question-answers (car settled)))))))
    (let ((open (dsh-protocol-pending-question--from-alist
                 '((callId . "c2") (state . "open") (questions . [])))))
      (ert-info ((format "%s" "protocol-pending-question-open-state"))
        (should (eq 'open (dsh-protocol-pending-question-state open)))))))

(ert-deftest dsh-emacs-test-questions-protocol-user-questions-empty-decodes ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "protocol-user-questions-empty-decodes"))
    (should (let ((empty (dsh-protocol-user-questions--from-alist nil)))
              (null (dsh-protocol-user-questions-active empty))
              (null (dsh-protocol-user-questions-settled empty))))))

(ert-deftest dsh-emacs-test-questions-blocking-timeout-observes-before-drain ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--event-ready t)
    (let* ((chat (current-buffer))
           (dsh-emacs--event-process 'socket)
           (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (dsh-emacs--question-queue nil)
           (dsh-emacs--question-deadlines nil)
           (dsh-emacs--interaction-active '(question . "busy"))
           (dsh-emacs-enable-notifications nil)
           (request '((type . "waterfall") (event . "user-questions/request")
                      (eventId . "event") (agentId . "s")
                      (request . ((timeout . ((id . "deadline")))
                                  (questions . [((id . "q") (question . "Allow?"))])))))
           streams receive calls reply closed)
      (puthash "s" chat dsh-emacs--chat-buffers)
      (cl-letf (((symbol-function 'dsh-emacs-events-open-stream)
                 (lambda (proc method args _name handler)
                   (push (list proc method args) streams)
                   (setq receive handler)
                   "watch"))
                ((symbol-function 'dsh-emacs-events-close-stream)
                 (lambda (proc id) (push (list proc id) closed)))
                ((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method args handler)
                   (push (list method args) calls)
                   (setq reply handler))))
        (unwind-protect
            (progn
              (dotimes (_ 2) (dsh-emacs-events--host-item nil request))
              (should (equal streams
                             '((socket "userQuestions/watchTimeout"
                                       ((agentId . "s") (id . "deadline"))))))
              (funcall receive '((remainingMs . 29500)))
              (should (string-match-p "30s" (dsh-emacs-modeline--doom-segment)))
              (should-not calls)
              (dsh-emacs-hold-question)
              (dsh-emacs-hold-question)
              (should (equal calls
                             '(("userQuestions/holdTimeout"
                                ((agentId . "s") (id . "deadline"))))))
              (funcall reply t :json-false)
              (should (string-match-p "30s" (dsh-emacs-modeline--doom-segment)))
              (dsh-emacs-hold-question)
              (funcall reply t t)
              (should (string-match-p "No deadline" (dsh-emacs-modeline--doom-segment)))
              (should (= 1 (length dsh-emacs--question-queue)))
              (dsh-emacs-events--host-item nil '((type . "cancel") (eventId . "event")))
              (should-not dsh-emacs--question-queue)
              (should-not dsh-emacs--question-deadlines)
              (should (equal closed '((socket "watch"))))
              (funcall receive '((remainingMs . 5000)))
              (should-not (string-match-p "deadline" (dsh-emacs-modeline--doom-segment))))
          (dsh-emacs--question-cancelled "event"))))))

(ert-deftest dsh-emacs-test-questions-blocking-timeout-host-owns-expiry ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--event-ready t)
    (let ((dsh-emacs--question-deadlines nil)
          (dsh-emacs--question-queue nil)
          (dsh-emacs--approval-queue nil)
          (dsh-emacs--interaction-active '(question . "other"))
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs--event-process 'socket)
          (questions '(((id . "q") (question . "Confirm?"))))
          handlers closed)
      (cl-letf (((symbol-function 'dsh-emacs-events-open-stream)
                 (lambda (_proc _method args _name handler)
                   (push handler handlers)
                   (alist-get 'id args)))
                ((symbol-function 'dsh-emacs-events-close-stream)
                 (lambda (_proc id) (push id closed)))
                ((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (&rest _) (ert-fail "Must not send a local decision"))))
        (unwind-protect
            (progn
              (dsh-emacs--question-requested
               (current-buffer) "one" "s" questions nil "d1")
              (funcall (car handlers) '((remainingMs . 0)))
              (should (equal (plist-get (dsh-emacs--question-clock) :label)
                             "Deadline reached"))
              (should (= 1 (length dsh-emacs--question-queue)))
              (funcall (car handlers) '((held . t)))
              (should (eq (plist-get (dsh-emacs--question-clock) :expires) 'held))
              (dsh-emacs--question-requested
               (current-buffer) "two" "s" questions nil "d2")
              (funcall (car handlers) '((remainingMs . 9000)))
              (funcall (car handlers) nil)
              (let ((clock (dsh-emacs--question-clock)))
                (should (equal (plist-get clock :event) "two"))
                (should (numberp (plist-get clock :expires)))
                (should (timerp (plist-get clock :timer)))
                (dsh-emacs--waterfall-generation-retired)
                (should-not (memq (plist-get clock :timer) timer-list)))
              (should (equal closed '("d1")))
              (should-not dsh-emacs--question-deadlines)
              (should-not dsh-emacs--question-queue))
          (dsh-emacs--question-cancelled "one")
          (dsh-emacs--question-cancelled "two"))))))

(ert-deftest dsh-emacs-test-questions-chat-exit-stops-own-deadlines ()
  :tags '(dsh-unit)
  (dolist (leave '(kill-buffer fundamental-mode))
    (with-temp-buffer
      (let ((dsh-emacs--question-deadlines nil)
            (dsh-emacs--chat-buffers (make-hash-table :test 'equal))
            ;; `with-temp-buffer' suppresses kill hooks on recent Emacs.
            (chat (generate-new-buffer " *dsh-deadlines*"))
            closed timers)
        (puthash "s2" (current-buffer) dsh-emacs--chat-buffers)
        (cl-letf (((symbol-function 'dsh-emacs-events-open-stream)
                   (lambda (_proc _method args _name handler)
                     (funcall handler '((remainingMs . 60000)))
                     (alist-get 'id args)))
                  ((symbol-function 'dsh-emacs-events-close-stream)
                   (lambda (_proc id) (push id closed))))
          (unwind-protect
              (progn
                (dsh-emacs--question-watch-timeout
                 (current-buffer) "other" "s2" "unrelated")
                (with-current-buffer chat
                  (dsh-emacs-mode)
                  (let ((dsh-emacs--event-process 'socket)
                        (dsh-emacs--event-ready t))
                    (dolist (id '("one" "two"))
                      (dsh-emacs--question-watch-timeout
                       (current-buffer) id "s1" id)
                      (let ((clock (dsh-emacs--question-clock-for-event id)))
                        (push (plist-get clock :timer) timers)
                        (should (memq (car timers) timer-list)))))
                  (funcall leave))
                (dolist (timer timers) (should-not (memq timer timer-list)))
                (should (equal (sort closed #'string<) '("one" "two")))
                (should (= 1 (length dsh-emacs--question-deadlines)))
                (should (dsh-emacs--question-clock-for-event "other")))
            (when (buffer-live-p chat) (kill-buffer chat))
            (dolist (id '("one" "two" "other"))
              (dsh-emacs--question-stop-watch id))))))))

(ert-deftest dsh-emacs-test-questions-blocking-timeout-waits-for-socket-ready ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let ((chat (current-buffer))
          (dsh-emacs--question-deadlines nil)
          (dsh-emacs--question-queue nil)
          (dsh-emacs--interaction-active '(question . "busy"))
          (dsh-emacs-enable-notifications nil)
          (dsh-emacs--event-process 'socket)
          streams)
      (cl-letf (((symbol-function 'dsh-emacs-events-open-stream)
                 (lambda (&rest args) (push args streams) "watch"))
                ((symbol-function 'dsh-emacs-events-close-stream) #'ignore))
        (setq-local dsh-emacs--event-ready nil)
        (dsh-emacs--question-watch-timeout chat "event" "s" "deadline")
        (should-not streams)
        (should (dsh-emacs--question-clock-for-event "event"))
        (setq-local dsh-emacs--event-ready t)
        (dsh-emacs--question-watch-reopen chat)
        (should (= 1 (length streams)))
        (should (equal (plist-get (dsh-emacs--question-clock-for-event "event")
                                  :stream)
                       '(socket . "watch")))
        (dsh-emacs--question-cancelled "event")
        (should-not dsh-emacs--question-deadlines)))))

(ert-deftest dsh-emacs-test-questions-expired-clock-does-not-hide-live-deadline ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (let* ((now (float-time))
           (expired (list :event "expired" :chat (current-buffer)
                          :expires (- now 1)))
           (live (list :event "live" :chat (current-buffer)
                       :expires (+ now 30)))
           (dsh-emacs--question-deadlines (list expired live)))
      (should (equal (plist-get (dsh-emacs--question-clock) :event) "live"))
      (setf (plist-get live :expires) 'held)
      (should (equal (plist-get (dsh-emacs--question-clock) :event)
                     "expired")))))

(ert-deftest dsh-emacs-test-questions-blocking-timeout-protocol ()
  :tags '(dsh-unit)
  (let ((request (dsh-protocol-question-request--from-alist
                  '((questions . []) (timeout . ((id . "deadline")))))))
    (should-not (dsh-protocol-question-request-wait request))
    (should (equal (dsh-protocol-question-request-timeout-id request) "deadline")))
  (should (equal (dsh-protocol-question-timeout-request "s" "d")
                 '((agentId . "s") (id . "d"))))
  (should (equal (dsh-protocol-question-timeout--from-alist '((remainingMs . 0)))
                 0))
  (should (eq (dsh-protocol-question-timeout--from-alist '((held . t))) 'held))
  (should-not (dsh-protocol-question-timeout--from-alist '((held . :json-false)))))

(ert-deftest dsh-emacs-test-questions-protocol-question-wait-flags-timed ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "protocol-question-wait-flags-timed"))
    (should (let ((timed (dsh-protocol-question-wait--from-alist
                          '((callId . "c9") (timed . t))))
                  (untimed (dsh-protocol-question-wait--from-alist '((callId . "c9")))))
              (equal "c9" (dsh-protocol-question-wait-call-id timed))
              (dsh-protocol-question-wait-timed timed)
              (not (dsh-protocol-question-wait-timed untimed))))))

(ert-deftest dsh-emacs-test-questions-userquestions-projection-stores-chat-state ()
  :tags '(dsh-unit)
  (let* ((old-chats dsh-emacs--chat-buffers)
         (chat (get-buffer-create " *t-uq-dispatch*"))
         (neutral (get-buffer-create " *t-uq-neutral*"))
         (proc (dsh-test--event-process :name "t-uq-proc" :buffer nil)))
    (unwind-protect
        (progn
          (setq dsh-emacs--chat-buffers
                (let ((h (make-hash-table :test 'equal)))
                  (puthash "sess-uq" chat h)
                  h))
          (with-current-buffer chat
            (dsh-emacs-mode)
            (setq-local dsh-emacs--buffer-session "sess-uq"))
          (dsh-emacs-events--host-apply-projection
           proc '((sessionId . "sess-uq") (key . "userQuestions")
                  (value . ((active . [((callId . "c1") (state . "continued")
                                        (questions . [((id . "q1")
                                                       (question . "Which?"))]))])
                            (settled . [])))))
          (with-current-buffer chat
            (ert-info ((format "%s" "userQuestions-projection-stores-chat-state"))
              (should (equal '("c1")
                             (mapcar #'dsh-protocol-pending-question-call-id
                                     (dsh-protocol-user-questions-active
                                      dsh-emacs--session-questions))))))
          (with-current-buffer neutral
            (dsh-emacs-events--host-apply-projection
             proc '((sessionId . "sess-other") (key . "userQuestions")
                    (value . ((active . [((callId . "x") (state . "continued")
                                          (questions . []))])
                              (settled . [])))))
            (ert-info ((format "%s" "userQuestions-foreign-session-cell-dropped"))
              (should (null dsh-emacs--session-questions)))))
      (setq dsh-emacs--chat-buffers old-chats)
      (when (buffer-live-p chat) (kill-buffer chat))
      (when (buffer-live-p neutral) (kill-buffer neutral))
      (delete-process proc))))

(ert-deftest dsh-emacs-test-questions-question-claim-held-until-answer-acknowledged ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *t-uq-claim*"))
         (proc (dsh-test--event-process :name "t-uq-claim-proc" :buffer nil))
         (opened nil) (closed nil) (reply nil) (readers nil))
    (unwind-protect
        (progn
          (with-current-buffer chat
            (dsh-emacs-mode)
            (setq-local dsh-emacs--buffer-session "sess-uq")
            (setq-local dsh-emacs--event-process proc))
          (let ((dsh-emacs-events--client-id "gen-uq")
                (dsh-emacs--question-queue nil)
                (dsh-emacs--approval-queue nil)
                (dsh-emacs--interaction-active nil)
                (dsh-emacs-enable-notifications nil))
            (cl-letf (((symbol-function 'dsh-emacs-events-open-stream)
                       (lambda (_p endpoint args _name _handler)
                         (setq opened (cons endpoint args)) "stream-uq"))
                      ((symbol-function 'dsh-emacs-events-close-stream)
                       (lambda (_p id) (push id closed)))
                      ((symbol-function 'dsh-emacs--collect-question-answers)
                       (lambda (_questions _session)
                         (push 'question readers)
                         '(((id . "q1") (selected . [])))))
                      ((symbol-function 'dsh-emacs--events-result-async)
                       (lambda (_client event _outcome callback)
                         (if (equal event "ev-uq")
                             (setq reply callback)
                           (funcall callback t nil)))))
              (dsh-emacs--question-requested
               chat "ev-uq" "sess-uq"
               (list (dsh-protocol-question--from-alist
                      '((id . "q1") (question . "Which?"))))
               (dsh-protocol-question-wait--from-alist
                '((callId . "c1") (timed . t))))
              (ert-info ((format "%s" "question-claim-held-until-answer-acknowledged"))
                (should reply)
                (should (null closed)))
              ;; Approval cards are independent of the timed wait claim.
              (dsh-emacs--approval-requested
               chat "ev-next" "sess-next"
               '((toolName . "bash") (reason . "Check next")))
              (should (equal readers '(question)))
              (should (with-current-buffer chat (next-button (point-min))))
              (should-not closed)
              (should-not dsh-emacs--interaction-active)
              (funcall reply t nil)))
          (ert-info ((format "%s" "question-drain-claims-timed-wait"))
            (should (equal "userQuestions/attachWait" (car opened)))
            (should (equal '((agentId . "sess-uq") (callId . "c1")) (cdr opened)))
            (should (equal '("stream-uq") closed))))
      (when (buffer-live-p chat) (kill-buffer chat))
      (delete-process proc))))

(ert-deftest dsh-emacs-test-questions-question-drain-does-not-claim-untimed-wait ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *t-uq-untimed*"))
         (proc (dsh-test--event-process :name "t-uq-untimed-proc" :buffer nil))
         (opened nil))
    (unwind-protect
        (progn
          (with-current-buffer chat
            (dsh-emacs-mode)
            (setq-local dsh-emacs--buffer-session "sess-uq")
            (setq-local dsh-emacs--event-process proc))
          (let ((dsh-emacs-events--client-id "gen-uq"))
            (cl-letf (((symbol-function 'dsh-emacs-events-open-stream)
                       (lambda (&rest _) (setq opened t) "s"))
                      ((symbol-function 'dsh-emacs--collect-question-answers)
                       (lambda (_questions _session)
                         '(((id . "q1") (selected . [])))))
                      ((symbol-function 'dsh-emacs--events-result-async)
                       (lambda (&rest _) nil)))
              (dsh-emacs--question-requested
               chat "ev-uq2" "sess-uq"
               (list (dsh-protocol-question--from-alist
                      '((id . "q1") (question . "Which?"))))
               (dsh-protocol-question-wait--from-alist '((callId . "c2"))))))
          (ert-info ((format "%s" "question-drain-does-not-claim-untimed-wait"))
            (should (null opened))))
      (when (buffer-live-p chat) (kill-buffer chat))
      (delete-process proc))))

(ert-deftest dsh-emacs-test-questions-answer-question-submits-late-batch ()
  :tags '(dsh-unit)
  (let ((sent nil))
    (with-temp-buffer
      (dsh-emacs-mode)
      (setq-local dsh-emacs--buffer-session "sess-uq")
      (setq-local dsh-emacs--session-questions
                  (dsh-protocol-user-questions--from-alist
                   '((active . [((callId . "c1") (state . "continued")
                                 (questions . [((id . "q1")
                                                (question . "Which?"))
                                               ((id . "q2")
                                                (question . "Anything else?"))
                                               ((id . "q3")
                                                (question . "Skip?"))]))])
                     (settled . []))))
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method params _callback)
                   (push (cons method params) sent)))
                ((symbol-function 'dsh-emacs--collect-question-answers)
                 (lambda (_questions _session)
                   '(((id . "q1") (selected . ("A" "B")))
                     ((id . "q2") (selected . []) (custom . "my note"))
                     ((id . "q3") (selected . []))))))
        (dsh-emacs-answer-question))
      (ert-info ((format "%s" "answer-question-submits-late-batch"))
        (should
         (equal sent
                '(("userQuestions/answer"
                   (agentId . "sess-uq")
                   (callId . "c1")
                   (answer . ((answers . [((id . "q1") (selected . ["A" "B"]))
                                          ((id . "q2") (selected . [])
                                           (custom . "my note"))
                                          ((id . "q3") (selected . []))])))))))))))

(ert-deftest dsh-emacs-test-questions-answer-question-reports-without-continued-call ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "answer-question-reports-without-continued-call"))
    (should (with-temp-buffer
              (dsh-emacs-mode)
              (setq-local dsh-emacs--buffer-session "sess-uq")
              (setq-local dsh-emacs--session-questions
                          (dsh-protocol-user-questions--from-alist
                           '((active . [((callId . "c1") (state . "open")
                                         (questions . []))])
                             (settled . []))))
              (condition-case nil
                  (progn (dsh-emacs-answer-question) nil)
                (user-error t))))))

(ert-deftest dsh-emacs-test-questions-ask-live-wire-result-case ()
  :tags '(dsh-unit)
  (dolist (case '(("{\"answers\":[{\"id\":\"q1\",\"selected\":[\"Stacked\"]}]}"
                   nil tool-success "1/1 answered" nil)
                  ("{\"pending\":true,\"callId\":\"wire-call\"}"
                   nil tool-success "pending" continued)
                  ("The question failed" t tool-error "The question failed" nil)))
    ;; Captured dsh 0.2.0 shape: text and isError belong to the tool message,
    ;; not to a nested content block with type=tool-result.
    (pcase-let ((`(,text ,is-error ,status ,summary ,tracked) case))
      (with-temp-buffer
        (dsh-emacs-mode)
        (dsh-emacs-modeline-setup)
        (dsh-emacs-render-tool-call
         (dsh-emacs-test--tool-call-event
          1 "wire-call" "ask_user_question" dsh-emacs-test--ask-args))
        (dsh-emacs-render-tool-result
         `((type . "tool/result") (seq . 2)
           (data . ((message . ((role . "tool")
                                (source . ((kind . "tool") (callId . "wire-call")))
                                (toolCallId . "wire-call")
                                (content . [((type . "text") (text . ,text))])
                                (isError . ,(if is-error t :json-false))))))))
        (let* ((result (dsh-emacs-render--tool-state "wire-call"))
               (block (dsh-emacs-ui-find-block
                       (dsh-emacs-render--make-namespace) "tool-wire-call"))
               (card (get-text-property (car block) 'dsh-emacs-ui-state)))
          (ert-info ((format "%s" (format "ask-live-wire-result-%s" summary)))
            (should (eq (plist-get result :state) tracked))
            (should (eq (map-elt card :status) status))
            (should (equal (map-elt card :label-right) summary))))))))

(ert-deftest dsh-emacs-test-questions-ask-pending-result-is-summarized-and-explained ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "kp" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "kp" nil 0
      (json-encode '((pending . t) (callId . "kp")
                     (message . "No answer batch arrived before the timeout.")))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-kp")))
      (ert-info ((format "%s" "ask-pending-result-is-summarized-and-explained"))
        (should (string-match-p "Ask question · pending" block))
        (should (string-match-p "dsh-emacs-answer-question" block))))))

(ert-deftest dsh-emacs-test-questions-ask-settled-late-answer-completes-the-pending-card ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "ks" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "ks" nil 0 (json-encode '((pending . t) (callId . "ks")))))
    ;; The settled cell of the projection is what completes the pending row.
    (dsh-emacs--session-questions-apply
     (dsh-protocol-user-questions--from-alist
      '((active . [])
        (settled . [((callId . "ks")
                     (answers . [((id . "q1") (selected . ["Stacked"]))
                                 ((id . "q2") (selected . [])
                                  (custom . "late"))]))]))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-ks")))
      (ert-info ((format "%s" "ask-settled-late-answer-completes-the-pending-card"))
        (should (string-match-p "Ask question · 2/2 answered" block))
        (should (string-match-p "^   1\\. ✓ Stacked$" block))
        (should (string-match-p "^  → late$" block))
        (should (not (string-match-p "pending" block)))))))

(ert-deftest dsh-emacs-test-questions-ask-late-answer-respects-display-gate ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs-show-tool-calls t)
    (setq-local dsh-emacs-tool-expand-by-default nil)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event
      1 "hidden-ask" "ask_user_question" dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "hidden-ask" nil 0
      (json-encode '((pending . t) (callId . "hidden-ask")))))
    (let* ((ns (dsh-emacs-render--make-namespace))
           (before (buffer-string))
           (state (copy-tree (dsh-emacs-render--tool-state "hidden-ask")))
           (answers (json-encode
                     '((answers . [((id . "q1") (selected . ["Stacked"]))])))))
      (should (string-match-p "Ask question · pending" before))
      (setq-local dsh-emacs-show-tool-calls nil)
      (should-not (dsh-emacs-render-question-settled "hidden-ask" answers))
      (should (equal before (buffer-string)))
      (should (equal state (dsh-emacs-render--tool-state "hidden-ask")))
      (setq-local dsh-emacs-show-tool-calls t)
      (dsh-emacs-render-question-settled "hidden-ask" answers)
      (should-not (dsh-emacs-render--tool-state "hidden-ask"))
      (let ((block (dsh-emacs-test--tool-block-text ns "tool-hidden-ask")))
        (should (string-match-p "Ask question · 1/1 answered" block))
        ;; Completing the row preserves the user's collapsed presentation.
        (should-not (string-match-p "Which layout" block)))
      (goto-char (car (dsh-emacs-ui-find-block ns "tool-hidden-ask")))
      (dsh-emacs-ui-toggle-fragment)
      (should (string-match-p
               "^   1\\. ✓ Stacked$"
               (dsh-emacs-test--tool-block-text ns "tool-hidden-ask")))
      (let ((completed (buffer-string)))
        (should-not
         (dsh-emacs-render-question-settled
          "hidden-ask"
          (json-encode
           '((answers . [((id . "q1") (selected . ["Compact"]))])))))
        (should (equal completed (buffer-string)))
        (should-not (dsh-emacs-render--tool-state "hidden-ask"))))))

(ert-deftest dsh-emacs-test-questions-ask-in-time-answer-is-not-overwritten-by-projection ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "ki" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "ki" nil 0
      (json-encode '((answers . [((id . "q1") (selected . ["Stacked"]))
                                 ((id . "q2") (selected . []))])))))
    (dsh-emacs-render-question-settled
     "ki"
     (dsh-protocol-question-answers-json
      (list (dsh-protocol-question-answer--from-alist
             '((id . "q1") (selected . ["Compact"]))))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-ki")))
      (ert-info ((format "%s" "ask-in-time-answer-is-not-overwritten-by-projection"))
        (should (string-match-p "Ask question · 1/2 answered" block))
        (should (string-match-p "^   1\\. ✓ Stacked$" block))
        (should (not (string-match-p "✓ Compact" block)))))))

(ert-deftest dsh-emacs-test-questions-ask-snapshot-settles-a-resumed-pending-card ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (dsh-emacs-modeline-setup)
    (setq-local dsh-emacs-tool-expand-by-default t)
    (setq-local dsh-emacs--buffer-session "sess-uq")
    (dsh-emacs-render-tool-call
     (dsh-emacs-test--tool-call-event 1 "kr" "ask_user_question"
                                      dsh-emacs-test--ask-args))
    (dsh-emacs-render-tool-result
     (dsh-emacs-test--tool-result-event
      2 "kr" nil 0 (json-encode '((pending . t) (callId . "kr")))))
    ;; A resumed transcript's snapshot carries the settled cell, applied after
    ;; the records have rendered.
    (dsh-emacs-events--apply-snapshot-projections
     "sess-uq"
     '((values . ((userQuestions
                   . ((active . [])
                      (settled . [((callId . "kr")
                                   (answers . [((id . "q1")
                                                (selected . ["Stacked"]))]))])))))))
    (let ((block (dsh-emacs-test--tool-block-text
                  (dsh-emacs-render--make-namespace) "tool-kr")))
      (ert-info ((format "%s" "ask-snapshot-settles-a-resumed-pending-card"))
        (should (string-match-p "Ask question · 1/1 answered" block))
        (should (string-match-p "^   1\\. ✓ Stacked$" block))
        (should (not (string-match-p "pending" block)))))))

;; Both asynchronous failure and synchronous exits release the wait claim.
(ert-deftest dsh-emacs-test-questions-question-claim-held-before-http-failure ()
  :tags '(dsh-unit)
  (dolist (outcome '(http-failure rpc-error reader-error quit))
    (with-temp-buffer
      (dsh-emacs-mode)
      (let ((chat (current-buffer))
            (dsh-emacs--interaction-active nil)
            (dsh-emacs--question-queue nil)
            (dsh-emacs--approval-queue nil)
            reply released)
        (cl-letf (((symbol-function 'dsh-emacs--question-claim-wait)
                   (lambda (&rest _) 'claim))
                  ((symbol-function 'dsh-emacs--question-release-wait)
                   (lambda (claim) (when claim (push claim released))))
                  ((symbol-function 'dsh-emacs--collect-question-answers)
                   (lambda (&rest _)
                     (pcase outcome
                       ('reader-error (error "Reader failed"))
                       ('quit (signal 'quit nil))
                       (_ '(((id . "q") (selected . ["A"])))))))
                  ((symbol-function 'dsh-emacs--events-result-async)
                   (lambda (_client _event _answer callback)
                     (if (eq outcome 'rpc-error)
                         (error "Send failed")
                       (setq reply callback))))
                  ((symbol-function 'dsh-emacs-notify--post) #'ignore))
          (dsh-emacs--question-requested
           chat "failure-event" "failure-session"
           '(((id . "q") (question . "Which?")))
           (dsh-protocol-question-wait--from-alist
            '((callId . "call") (timed . t))))
          (when (eq outcome 'http-failure)
            (ert-info ((format "%s" "question-claim-held-before-http-failure"))
              (should reply)
              (should (null released)))
            (funcall reply nil "offline")))
        (ert-info ((format "%s" (format "question-claim-released-on-%s" outcome)))
          (should (equal released '(claim)))
          (should (null dsh-emacs--interaction-active)))))))

;; Envelope success does not imply that the host accepted a late answer.
(ert-deftest dsh-emacs-test-questions-late-answer-reports-response-case-case ()
  :tags '(dsh-unit)
  (dolist (response '((t t "Answered 1 question(s)")
                      (t :json-false "Question is no longer waiting for an answer")
                      (t nil "Question is no longer waiting for an answer")
                      (nil "offline" "Question answer not accepted (offline)")))
    (pcase-let ((`(,ok ,value ,expected) response))
      (let (reported)
        (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method _params callback) (funcall callback ok value)))
                  ((symbol-function 'message)
                   (lambda (format-string &rest args)
                     (setq reported (apply #'format format-string args)))))
          (dsh-emacs--question-answer-late
           "late" "call" '(((id . "q") (selected . ["A"])))))
        (ert-info ((format "%s" (format "late-answer-reports-response-%S-%S" ok value)))
          (should (equal expected reported)))))))

;; Settled state may arrive before the pending result or its history page.
(ert-deftest dsh-emacs-test-questions-question-settled-before-case-is-shown ()
  :tags '(dsh-unit)
  (dolist (source '(history live))
    (with-temp-buffer
      (dsh-emacs-mode)
      (setq-local dsh-emacs--buffer-session "questions-history")
      (setq-local dsh-emacs--history-earliest-seq 10)
      (setq-local dsh-emacs-tool-expand-by-default t)
      (let* ((call (dsh-emacs-test--tool-call-event
                    1 "older" "ask_user_question" dsh-emacs-test--ask-args))
             (result (dsh-emacs-test--tool-result-event
                      2 "older" nil 0
                      (json-encode '((pending . t) (callId . "older"))))))
        (when (eq source 'live)
          (dsh-emacs-render-tool-call call))
        (dsh-emacs--session-questions-apply
         (dsh-protocol-user-questions--from-alist
          '((active . [])
            (settled . [((callId . "older")
                         (answers . [((id . "q1") (selected . ["Stacked"]))
                                     ((id . "q2") (selected . [])
                                      (custom . "saved reply"))]))]))))
        (if (eq source 'live)
            (dsh-emacs-render-tool-result result)
          (dsh-emacs--load-older-history-page
           (current-buffer)
           `((records . [((type . "event") (event . ,call))
                         ((type . "event") (event . ,result))])
             (hasMore . :json-false))))
        (let ((block (dsh-emacs-test--tool-block-text
                      (dsh-emacs-render--make-namespace) "tool-older")))
          (ert-info ((format "%s" (format "question-settled-before-%s-is-shown" source)))
            (should (string-match-p "Ask question · 2/2 answered" block))
            (should (string-match-p "✓ Stacked" block))
            (should (string-match-p "→ saved reply" block))
            (should (not (string-match-p "pending" block)))))))))

;; Follow and control streams can deliver their cuts out of order.
(ert-deftest dsh-emacs-test-questions-question-live-update-during-history-wins ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "questions-seq")
    (let* ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (continued '((active . [((callId . "new") (state . "continued")
                                    (questions . [((id . "q")
                                                   (question . "New?"))]))])
                        (settled . [])))
           (update `((type . "projection") (sessionId . "questions-seq")
                     (seq . 11)
                     (changes . [((key . "userQuestions") (val . ,continued))])))
           (old-snapshot '((cursor . 10)
                           (records . [((type . "event")
                                        (event . ((type . "step/end")
                                                  (seq . 10))))])
                           (projections . ((asOfSeq . 10)
                                           (values . ((userQuestions
                                                       . ((active . [])
                                                          (settled . [])))))))))
           (process (dsh-test--event-process :name "t-questions-seq" :buffer nil)))
      (unwind-protect
          (progn
            (puthash "questions-seq" (current-buffer) dsh-emacs--chat-buffers)
            (cl-letf (((symbol-function 'dsh-emacs-render-history-events)
                       (lambda (&rest _)
                         (dsh-emacs-events--host-item nil update))))
              (dsh-emacs-events--follow-snapshot (current-buffer) old-snapshot))
            (ert-info ((format "%s" "question-live-update-during-history-wins"))
              (should (equal '("new")
                             (mapcar #'dsh-protocol-pending-question-call-id
                                     (dsh-emacs--question-continued)))))
            (dsh-emacs-events--host-item nil update)
            (dsh-emacs-events--host-control-baseline
             nil '((projections . ((questions-seq . ((asOfSeq . 10)
                                                     (values)))))))
            (dsh-emacs-events--follow-snapshot (current-buffer) old-snapshot)
            (ert-info ((format "%s" "question-old-baselines-cannot-erase-newer-update"))
              (should (= 1 (length (dsh-emacs--question-continued)))))
            (dsh-emacs-events--host-control-baseline
             nil '((projections . ((questions-seq . ((asOfSeq . 12)
                                                     (values)))))))
            (dsh-emacs-events--host-item nil update)
            (ert-info ((format "%s" "question-absent-capability-retains-newer-cut"))
              (should (null (dsh-emacs--question-continued))))
            (cl-letf (((symbol-function 'process-send-string) #'ignore))
              (dsh-emacs-events--host-open process))
            (dsh-emacs-events--host-control-baseline
             nil `((projections . ((questions-seq
                                    . ((asOfSeq . 1)
                                       (values . ((userQuestions . ,continued)))))))))
            (ert-info ((format "%s" "question-new-generation-resets-sequence"))
              (should (= 1 (length (dsh-emacs--question-continued))))))
        (delete-process process)))))

;; Late answers share the prompt slot from picker entry through every exit.
(ert-deftest dsh-emacs-test-questions-late-answer-serializes-prompts-on-case ()
  :tags '(dsh-unit)
  (dolist (outcome '(answer quit error))
    (with-temp-buffer
      (dsh-emacs-mode)
      (setq-local dsh-emacs--buffer-session "late")
      (setq-local dsh-emacs--session-questions
                  (dsh-protocol-user-questions--from-alist
                   '((active . [((callId . "first") (state . "continued")
                                 (questions . [((id . "q1")
                                                (question . "First"))]))
                                ((callId . "second") (state . "continued")
                                 (questions . [((id . "q2")
                                                (question . "Second"))]))]))))
      (let ((chat (current-buffer))
            (dsh-emacs--interaction-active nil)
            (dsh-emacs--question-queue nil)
            (dsh-emacs--approval-queue nil)
            order)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (&rest _)
                     (dsh-emacs--question-requested
                      chat "queued-question" "live"
                      '(((id . "new") (question . "New?"))))
                     (dsh-emacs--approval-requested
                      chat "queued-approval" "live"
                      '((toolName . "bash") (reason . "Check")))
                     (push 'picker order)
                     "First"))
                  ((symbol-function 'dsh-emacs--collect-question-answers)
                   (lambda (_questions session)
                     (if (equal session "late")
                         (progn
                           (push 'late order)
                           (pcase outcome
                             ('quit (signal 'quit nil))
                             ('error (error "Reader failed"))))
                       (push 'question order))
                     '(((id . "q1") (selected . ["A"])))))
                  ((symbol-function 'dsh-emacs-notify--post) #'ignore)
                  ((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (_method _params callback) (funcall callback t t))))
          (condition-case nil
              (dsh-emacs-answer-question)
            (quit nil)
            (error nil)))
        (ert-info ((format "%s" (format "late-answer-serializes-prompts-on-%s" outcome)))
          (should (equal (nreverse order) '(picker late question)))
          (should (null dsh-emacs--interaction-active))
          (should (null dsh-emacs--question-queue))
          (should (dsh-emacs--approval-find "queued-approval"))
          (should (next-button (point-min))))))))

(ert-deftest dsh-emacs-test-questions-question-read-error-declines-waterfall ()
  :tags '(dsh-unit)
  (let* ((chat (get-buffer-create " *dsh-test-question-error*"))
         (dsh-emacs-events--client-id "c-error")
         (responds nil))
    (unwind-protect
        (cl-letf (((symbol-function 'dsh-emacs--events-result-async)
                   (lambda (client-id event-id outcome _cb)
                     (push (list client-id event-id outcome) responds)))
                  ((symbol-function 'dsh-emacs--collect-question-answers)
                   (lambda (&rest _) (error "reader blew up")))
                  ((symbol-function 'dsh-emacs--question-release-wait)
                   #'ignore))
          ;; A reader error must still answer the host: the waterfall is
          ;; declined instead of being dropped when the minibuffer is busy.
          (dsh-emacs--question-answer (list chat "rpc-q-error" "sess-q" nil nil))
          (ert-info ((format "%s" "question-read-error-declines-waterfall"))
            (should
             (equal responds
                    '(("c-error" "rpc-q-error"
                       ((kind . "rejected")
                        (error . ((name . "cancelled")
                                  (message . "User abandoned the questions"))))))))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

(ert-deftest dsh-emacs-test-questions-approval-submit-error-keeps-actions ()
  :tags '(dsh-unit)
  (dsh-test--with-host-connection
    (with-temp-buffer
      (let ((dsh-emacs-events--client-id "client")
            (dsh-emacs--approval-queue nil)
            (dsh-emacs-enable-notifications nil)
            (dsh-emacs--server-auth-cookie "dsh-auth-test=fixture")
            (dsh-emacs--server-requests nil)
            requests messages)
        (dsh-emacs--approval-requested
         (current-buffer) "wf-send" "s"
         '((toolName . "bash") (reason . "why")))
        (cl-letf (((symbol-function 'url-retrieve)
                   (lambda (&rest _)
                     (push url-request-data requests)
                     (string-match "private-pattern" nil)))
                  ((symbol-function 'message)
                   (lambda (fmt &rest args)
                     (push (apply #'format fmt args) messages))))
          (button-activate (next-button (point-min))))
        (should (= 1 (length requests)))
        (should (string-match-p "allowed-once" (car requests)))
        (should-not dsh-emacs--server-requests)
        (should (string-match-p "approval response.*wf-send.*wrong-type-argument"
                                (car messages)))
        (should (string-match-p "string-match.*url-retrieve" (car messages)))
        (should-not (string-match-p "private-pattern" (car messages)))
        (should (string-match-p "Send failed" (buffer-string)))
        (should (equal "[Allow once]" (button-label (next-button (point-min)))))
        (should (equal "[Reject]" (button-label (previous-button (point-max)))))))))


;; A waterfall delivered by the WebSocket dispatcher must not open its prompt
;; inside that dispatcher: the host's `cancel' frame (another client answered)
;; could not be dispatched until the prompt returned.  The drain is scheduled
;; instead; a cancel that arrives before it runs leaves nothing to ask.
(ert-deftest dsh-emacs-test-questions-waterfall-prompt-defers-out-of-dispatcher ()
  :tags '(dsh-unit)
  (let ((chat (get-buffer-create " *dsh-test-question-defer*"))
        (scheduled nil)
        (prompted nil)
        (dsh-emacs--question-queue nil)
        (dsh-emacs--approval-queue nil)
        (dsh-emacs--interaction-active nil)
        (dsh-emacs--waterfall-cancelled-event-id nil)
        (dsh-emacs-events--dispatching t)
        (dsh-emacs-enable-notifications nil))
    (unwind-protect
        (cl-letf (((symbol-function 'cancel-timer) #'ignore)
                  ((symbol-function 'run-at-time)
                   (lambda (_time _repeat function &rest args)
                     (setq scheduled (lambda () (apply function args)))
                     'scheduled-timer))
                  ((symbol-function 'dsh-emacs--collect-question-answers)
                   (lambda (&rest _)
                     (setq prompted t)
                     nil)))
          (dsh-emacs--question-requested
           chat "wf-defer" "sess-defer"
           '(((id . "q1") (question . "Proceed?")
              (options . (((label . "Yes")))))))
          (ert-info ((format "%s" "waterfall-prompt-defers-out-of-dispatcher"))
            (should scheduled)
            (should-not prompted)
            (should (= 1 (length dsh-emacs--question-queue))))
          ;; The host cancels while the prompt is still only scheduled.
          (dsh-emacs--question-cancelled "wf-defer")
          (funcall scheduled)
          (ert-info ((format "%s" "scheduled-prompt-skips-cancelled-waterfall"))
            (should-not prompted)
            (should (null dsh-emacs--question-queue))
            (should (null dsh-emacs--interaction-active))))
      (when (buffer-live-p chat) (kill-buffer chat)))))

(ert-deftest dsh-emacs-test-questions-cancelled-before-read-skips-prompt ()
  :tags '(dsh-unit)
  (let ((chat (get-buffer-create " *dsh-test-question-precancel*"))
        (prompted nil)
        (responded nil)
        (dsh-emacs--interaction-active '(question . "wf-pre"))
        (dsh-emacs--waterfall-cancelled-event-id "wf-pre")
        (dsh-emacs-enable-notifications nil))
    (unwind-protect
        (cl-letf (((symbol-function 'dsh-emacs--collect-question-answers)
                   (lambda (&rest _) (setq prompted t) nil))
                  ((symbol-function 'dsh-emacs--events-result-async)
                   (lambda (&rest _) (setq responded t))))
          (dsh-emacs--question-answer
           (list chat "wf-pre" "sess-pre"
                 '(((id . "q1") (question . "Proceed?"))) nil))
          (ert-info ((format "%s" "cancelled-before-read-skips-prompt"))
            (should-not prompted)
            (should-not responded)))
      (when (buffer-live-p chat) (kill-buffer chat)))))

(ert-deftest dsh-emacs-test-questions-wait-for-unrelated-minibuffer ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (let ((dsh-emacs--approval-queue nil)
          (dsh-emacs--question-queue nil)
          (dsh-emacs--interaction-active nil)
          (dsh-emacs-enable-notifications nil)
          (minibuffer-exit-hook nil)
          (depth 2)
          scheduled prompted responses)
      (cl-letf (((symbol-function 'minibuffer-depth) (lambda () depth))
                ((symbol-function 'dsh-emacs--server-run-later)
                 (lambda (_delay _repeat fn &rest args)
                   (push (apply-partially #'apply fn args) scheduled)))
                ((symbol-function 'dsh-emacs--collect-question-answers)
                 (lambda (_questions session)
                   (push session prompted)
                   '(((id . "q") (selected . ["Yes"])))))
                ((symbol-function 'dsh-emacs--events-result-async)
                 (lambda (_client id _outcome _callback) (push id responses))))
        (dolist (id '("first" "gone" "second"))
          (dsh-emacs--question-requested
           (current-buffer) id id '(((id . "q") (question . "Proceed?")))))
        (dsh-emacs--approval-requested
         (current-buffer) "a" "s"
         '((toolName . "tool")))
        (should (next-button (point-min)))
        (should-not prompted)
        (should-not responses)
        (dsh-emacs--question-cancelled "gone")
        (run-hooks 'minibuffer-exit-hook)
        (should-not scheduled)
        (setq depth 1)
        (run-hooks 'minibuffer-exit-hook)
        (should-not prompted)
        (should (= 1 (length scheduled)))
        ;; Another command started a read before the timer ran.
        (funcall (pop scheduled))
        (should-not prompted)
        (run-hooks 'minibuffer-exit-hook)
        (should (= 1 (length scheduled)))
        (setq depth 0)
        (funcall (pop scheduled))
        (should (equal (reverse prompted) '("first" "second")))
        (should (equal (reverse responses) '("first" "second")))
        (should-not minibuffer-exit-hook)
        (should (next-button (point-min)))
        (should-not dsh-emacs--question-queue)))))


(ert-deftest dsh-emacs-test-questions-late-answer-slot-is-not-cancelled ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--interaction-active '(late-answer))
        (dsh-emacs--waterfall-cancelled-event-id nil)
        (choices 0))
    (cl-letf (((symbol-function 'dsh-emacs--question-choice)
               (lambda (&rest _)
                 (setq choices (1+ choices))
                 '((id . "q1") (selected . ("A"))))))
      (ert-info ((format "%s" "late-answer-slot-is-not-cancelled"))
        (should-not (dsh-emacs--waterfall-cancelled-p))
        (should (equal
                 (dsh-emacs--collect-question-answers
                  '(((id . "q1") (question . "Proceed?"))) "sess-late")
                 '(((id . "q1") (selected . ("A"))))))
        (should (= 1 choices))))))

(provide 'dsh-test-questions)
;;; dsh-test-questions.el ends here
