;;; dsh-test-team.el --- Agent teamwork tests -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "28.1"))

(require 'dsh-test-support)

(defun dsh-emacs-test--team-projection-wire (&optional enabled)
  "Return a wire `agentTeam' projection with three tasks.
ENABLED is passed to JSON encoding; nil means the JSON false value."
  `((enabled . ,(if enabled t :json-false))
    (tasks . [((id . "task-1") (revision . 2)
               (subject . "Review diff")
               (description . "Check the change\nagainst tests")
               (status . "in_progress")
               (ownerId . "sess-reviewer") (ownerName . "reviewer")
               (blockedBy . ["task-0"])
               (writeScopes . ["src/a.el" "test/a.el"])
               (ready . t)
               (writeScopeWarnings . ["overlaps lead"]))
              ((id . "task-2") (revision . 1)
               (subject . "Wait for review")
               (description . "")
               (status . "pending")
               (blockedBy . ["task-1"])
               (writeScopes . [])
               (ready . :json-false)
               (writeScopeWarnings . []))
              ((id . "task-3") (revision . 1)
               (subject . "Prepare notes")
               (description . "Summarize the result")
               (status . "completed")
               (blockedBy . [])
               (writeScopes . [])
               (ready . t)
               (writeScopeWarnings . []))])))

(defun dsh-emacs-test--team-task-wire (id status &optional ready)
  "Return one wire task with ID and STATUS for the Agent Team projection.
READY non-nil encodes a claimable pending task."
  `((id . ,id) (revision . 1)
    (subject . ,(format "Task %s" id))
    (description . "")
    (status . ,status)
    (blockedBy . [])
    (writeScopes . [])
    (ready . ,(if ready t :json-false))
    (writeScopeWarnings . [])))

(ert-deftest dsh-emacs-test-team-set-enabled-request-encodes-json-boolean ()
  :tags '(dsh-unit)
  (ert-info ((format "%s" "team-set-enabled-request-encodes-json-boolean"))
    (should (equal '((agentId . "sess-team") (enabled . t))
                   (dsh-protocol-agent-team-set-enabled-request
                    "sess-team" t)))
    (should (equal '((agentId . "sess-team") (enabled . :json-false))
                   (dsh-protocol-agent-team-set-enabled-request
                    "sess-team" nil)))
    (should (equal "{\"agentId\":\"sess-team\",\"enabled\":true}"
                   (dsh-protocol-write-json
                    (dsh-protocol-agent-team-set-enabled-request
                     "sess-team" t))))
    (should (equal "{\"agentId\":\"sess-team\",\"enabled\":false}"
                   (dsh-protocol-write-json
                    (dsh-protocol-agent-team-set-enabled-request
                     "sess-team" nil))))))

(ert-deftest dsh-emacs-test-team-projection-decoder-fields ()
  :tags '(dsh-unit)
  (let* ((wire (append (dsh-emacs-test--team-projection-wire t)
                       '((failure . "one record was rejected"))))
         (projection (dsh-protocol-team-projection--from-alist wire))
         (tasks (and projection
                     (dsh-protocol-team-projection-tasks projection)))
         (first (car tasks))
         (second (nth 1 tasks)))
    (ert-info ((format "%s" "team-projection-decoder-fields"))
      (should projection)
      (should (dsh-protocol-team-projection-enabled projection))
      (should (equal "one record was rejected"
                     (dsh-protocol-team-projection-failure projection)))
      (should (= 3 (length tasks)))
      (should (equal "task-1" (dsh-protocol-team-task-id first)))
      (should (= 2 (dsh-protocol-team-task-revision first)))
      (should (equal "Review diff" (dsh-protocol-team-task-subject first)))
      (should (equal "Check the change\nagainst tests"
                     (dsh-protocol-team-task-description first)))
      (should (equal "in_progress" (dsh-protocol-team-task-status first)))
      (should (equal "sess-reviewer"
                     (dsh-protocol-team-task-owner-id first)))
      (should (equal "reviewer" (dsh-protocol-team-task-owner-name first)))
      (should (equal '("task-0")
                     (dsh-protocol-team-task-blocked-by first)))
      (should (equal '("src/a.el" "test/a.el")
                     (dsh-protocol-team-task-write-scopes first)))
      (should (dsh-protocol-team-task-ready first))
      (should (equal '("overlaps lead")
                     (dsh-protocol-team-task-scope-warnings first)))
      (should-not (dsh-protocol-team-task-ready second))
      (should-not (dsh-protocol-team-task-owner-id second))
      (should-not (dsh-protocol-team-task-owner-name second)))
    (let ((disabled (dsh-protocol-team-projection--from-alist
                     '((enabled . :json-false) (tasks . [])))))
      (should disabled)
      (should-not (dsh-protocol-team-projection-enabled disabled))
      (should-not (dsh-protocol-team-projection-tasks disabled))
      (should-not (dsh-protocol-team-projection-failure disabled)))
    (let ((clear (dsh-protocol-projection--from-alist
                  '((sessionId . "team-session") (key . "agentTeam")
                    (value))))
          (malformed (dsh-protocol-projection--from-alist
                      '((sessionId . "team-session") (key . "agentTeam")
                        (value . ((enabled . "bad"))))))
          (title (dsh-protocol-projection--from-alist
                  '((sessionId . "team-session") (key . "title")
                    (value . "Hello")))))
      (should (dsh-protocol-projection-update-p clear))
      (should-not (dsh-protocol-projection-value clear))
      (should-not (dsh-protocol-projection-update-p malformed))
      (should (dsh-protocol-projection-update-p title)))))

(ert-deftest dsh-emacs-test-team-projection-decoder-rejects-malformed ()
  :tags '(dsh-unit)
  (dolist (wire '(nil "not-an-object" ((tasks . []))
                  ((enabled . "true") (tasks . []))
                  ((enabled . t) (tasks . "not-an-array"))
                  ((enabled . t) (tasks . [((id . "task-1"))]))
                  ((enabled . t) (tasks . [((id . "task-1") (revision . 0)
                                            (subject . "s")
                                            (description . "")
                                            (status . "pending")
                                            (blockedBy . []) (writeScopes . [])
                                            (ready . t)
                                            (writeScopeWarnings . []))]))
                  ((enabled . t) (tasks . [((id . "task-1") (revision . 1)
                                            (subject . "s")
                                            (description . "")
                                            (status . "pending")
                                            (ownerName . "orphan")
                                            (blockedBy . []) (writeScopes . [])
                                            (ready . t)
                                            (writeScopeWarnings . []))]))
                  ((enabled . t) (tasks . [((id . "task-1") (revision . 1)
                                            (subject . "s")
                                            (description . "")
                                            (status . "pending")
                                            (blockedBy . "task-0")
                                            (writeScopes . []) (ready . t)
                                            (writeScopeWarnings . []))]))
                  ((enabled . t)
                   (tasks . [((id . "task-1") (revision . 1)
                              (subject . "s") (description . "")
                              (status . "pending")
                              (blockedBy . []) (writeScopes . [])
                              (writeScopeWarnings . []))]))
                  ((enabled . t)
                   (tasks . [((id . "task-1") (revision . 1)
                              (subject . "s") (description . "")
                              (status . "pending")
                              (blockedBy . []) (writeScopes . [])
                              (ready . "yes")
                              (writeScopeWarnings . []))]))
                  ((enabled . t)
                   (tasks . [((id . "task-1") (revision . 1)
                              (subject . "s") (description . "")
                              (status . "pending")
                              (blockedBy . []) (writeScopes . [])
                              (ready . t)
                              (writeScopeWarnings . [7]))]))
                  ((enabled . t)
                   (tasks . [((id . "task-1") (revision . 1)
                              (subject . "s") (description . "")
                              (status . "pending")
                              (blockedBy . [7]) (writeScopes . [])
                              (ready . t)
                              (writeScopeWarnings . []))]))
                  ((enabled . t)
                   (tasks . [((id . "task-1") (revision . 1)
                              (subject . "s") (description . "")
                              (status . "pending")
                              (blockedBy . []) (writeScopes . [7])
                              (ready . t)
                              (writeScopeWarnings . []))]))
                  ((enabled . t)
                   (tasks . ((id . "task-1") . malformed-tail)))
                  ((enabled . t) (failure . 42) (tasks . []))))
    (should-not (dsh-protocol-team-projection--from-alist wire)))
  ;; The follow projection view carries the decoded Agent Team cell.
  (let ((view (dsh-protocol-follow-projections--from-alist
               `((asOfSeq . 3)
                 (values . ((agentTeam . ,(dsh-emacs-test--team-projection-wire t))))))))
    (should (dsh-protocol-team-projection-p
             (dsh-protocol-follow-projections-agent-team view)))
    (should (dsh-protocol-follow-projections-agent-team-update-p view))
    (should (dsh-protocol-team-projection-enabled
             (dsh-protocol-follow-projections-agent-team view)))
    (let ((absent (dsh-protocol-follow-projections--from-alist
                   '((asOfSeq . 3) (values . ()))))
          (malformed (dsh-protocol-follow-projections--from-alist
                      '((asOfSeq . 3)
                        (values . ((agentTeam . ((enabled . "bad")))))))))
      (should-not (dsh-protocol-follow-projections-agent-team absent))
      (should (dsh-protocol-follow-projections-agent-team-update-p absent))
      (should-not (dsh-protocol-follow-projections-agent-team malformed))
      (should-not
       (dsh-protocol-follow-projections-agent-team-update-p malformed)))
    (let ((projection (dsh-protocol-projection--from-alist
                       `((sessionId . "team-session") (key . "agentTeam")
                         (value . ,(dsh-emacs-test--team-projection-wire nil))))))
      (should (dsh-protocol-team-projection-p
               (dsh-protocol-projection-value projection)))
      (should-not (dsh-protocol-team-projection-enabled
                   (dsh-protocol-projection-value projection))))))

(ert-deftest dsh-emacs-test-team-projection-applies-from-all-routes ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-session")
    (let* ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (dsh-emacs--sessions-buffer
            (generate-new-buffer-name " *absent-team-list*"))
           (wire (dsh-emacs-test--team-projection-wire t)))
      (puthash "team-session" (current-buffer) dsh-emacs--chat-buffers)
      (dolist (route '(increment control follow))
        (dsh-emacs-team-apply nil)
        (pcase route
          ('increment
           (dsh-emacs-events--host-apply-projection
            nil `((sessionId . "team-session") (key . "agentTeam")
                  (value . ,wire))))
          ('control
           (dsh-emacs-events--host-control-baseline
            nil `((projections . (("team-session" .
                                   ((asOfSeq . 4)
                                    (values . ((agentTeam . ,wire))))))))))
          ('follow
           (dsh-emacs-events--apply-snapshot-projections
            "team-session"
            `((asOfSeq . 4) (values . ((agentTeam . ,wire)))))))
        (ert-info ((format "route=%s" route))
          (should dsh-emacs-team--projection)
          (should (dsh-protocol-team-projection-enabled
                   dsh-emacs-team--projection))
          (should (= 3 (length (dsh-protocol-team-projection-tasks
                                dsh-emacs-team--projection))))
          (should (string-match-p
                   "Team" (substring-no-properties
                           (dsh-emacs-modeline--team-indicator))))))
      ;; Disabling hides the badge but keeps the host's retained tasks.
      (dsh-emacs-events--host-apply-projection
       nil `((sessionId . "team-session") (key . "agentTeam")
             (value . ,(dsh-emacs-test--team-projection-wire nil))))
      (should-not (dsh-protocol-team-projection-enabled
                   dsh-emacs-team--projection))
      (should-not (dsh-emacs-modeline--team-indicator))
      (should (= 3 (length (dsh-protocol-team-projection-tasks
                            dsh-emacs-team--projection))))
      ;; A snapshot without the cell clears the live mirror.
      (dsh-emacs-team-apply
       (dsh-protocol-team-projection--from-alist
        (dsh-emacs-test--team-projection-wire t)))
      (dsh-emacs-events--apply-snapshot-projections
       "team-session" '((asOfSeq . 5) (values)))
      (should-not dsh-emacs-team--projection)
      ;; A malformed non-null cell keeps the last valid mirror.
      (dsh-emacs-team-apply
       (dsh-protocol-team-projection--from-alist
        (dsh-emacs-test--team-projection-wire t)))
      (dsh-emacs-events--apply-snapshot-projections
       "team-session"
       '((asOfSeq . 6) (values . ((agentTeam . ((enabled . "bad")))))))
      (should dsh-emacs-team--projection)
      (should (dsh-protocol-team-projection-enabled
               dsh-emacs-team--projection))
      ;; A null control value clears, while a malformed object is ignored.
      (dsh-emacs-events--host-apply-projection
       nil '((sessionId . "team-session") (key . "agentTeam") (value)))
      (should-not dsh-emacs-team--projection)
      (dsh-emacs-events--host-apply-projection
       nil `((sessionId . "team-session") (key . "agentTeam")
             (value . ,wire)))
      (should dsh-emacs-team--projection)
      (dsh-emacs-events--host-apply-projection
       nil '((sessionId . "team-session") (key . "agentTeam")
             (value . ((enabled . "bad")))))
      (should (dsh-protocol-team-projection-enabled
               dsh-emacs-team--projection)))))

(ert-deftest dsh-emacs-test-team-decoded-control-clears ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-clear")
    (let* ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (dsh-emacs--sessions-buffer
            (generate-new-buffer-name " *absent-team-list*"))
           (wire (dsh-emacs-test--team-projection-wire t))
           (baseline-null
            (list (cons 'projections
                        (list (cons "team-clear"
                                    (list (cons 'asOfSeq 10)
                                          (cons 'values
                                                (list (cons 'agentTeam nil)))))))))
           (baseline-absent
            (list (cons 'projections
                        (list (cons "team-clear"
                                    (list (cons 'asOfSeq 11)
                                          (cons 'values nil)))))))
           (baseline-malformed
            (list (cons 'projections
                        (list (cons "team-clear"
                                    (list (cons 'asOfSeq 12)
                                          (cons 'values
                                                (list (cons 'agentTeam
                                                            '((enabled . "bad"))))))))))))
      (puthash "team-clear" (current-buffer) dsh-emacs--chat-buffers)
      (cl-flet ((seed ()
                  (dsh-emacs-team-apply
                   (dsh-protocol-team-projection--from-alist wire)))
                (cleared-p ()
                  (and (null dsh-emacs-team--projection)
                       (null (dsh-emacs-modeline--team-indicator)))))
        ;; A decoded live control null clears the mirror and badge.
        (seed)
        (dsh-emacs-events--host-item
         nil '((type . "projection") (sessionId . "team-clear")
               (seq . 9) (changes . [((key . "agentTeam") (val . nil))])))
        (should (cleared-p))
        ;; An explicit null in a replacement baseline clears.
        (seed)
        (dsh-emacs-events--host-control-baseline nil baseline-null)
        (should (cleared-p))
        ;; A replacement baseline omitting agentTeam clears.
        (seed)
        (dsh-emacs-events--host-control-baseline nil baseline-absent)
        (should (cleared-p))
        ;; Malformed non-null messages are ignored on live and baseline paths.
        (seed)
        (dsh-emacs-events--host-item
         nil '((type . "projection") (sessionId . "team-clear")
               (seq . 12) (changes . [((key . "agentTeam")
                                       (val . ((enabled . "bad"))))])))
        (should (eq t (dsh-protocol-team-projection-enabled
                       dsh-emacs-team--projection)))
        (should (dsh-emacs-modeline--team-indicator))
        ;; The mirror still holds the last valid projection; the baseline
        ;; malformed value must not clear it either.
        (dsh-emacs-events--host-control-baseline nil baseline-malformed)
        (should (eq t (dsh-protocol-team-projection-enabled
                       dsh-emacs-team--projection)))
        (should (dsh-emacs-modeline--team-indicator))))))

(ert-deftest dsh-emacs-test-team-snapshot-keeps-newer-live-update ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-snapshot")
    (let* ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (dsh-emacs--sessions-buffer
            (generate-new-buffer-name " *absent-team-list*"))
           (wire (dsh-emacs-test--team-projection-wire t)))
      (puthash "team-snapshot" (current-buffer) dsh-emacs--chat-buffers)
      ;; A live enable arrives while the older disabled snapshot renders.
      (let ((snapshot '((cursor . 20)
                        (records . [((type . "event")
                                     (event . ((type . "request/header")
                                               (seq . 10))))])
                        (projections . ((asOfSeq . 20)
                                        (values . ((agentTeam .
                                                    ((enabled . :json-false)
                                                     (tasks . []))))))))))
        (cl-letf (((symbol-function 'dsh-emacs-render-history-events)
                   (lambda (&rest _)
                     (dsh-emacs-events--host-item
                      nil `((type . "projection")
                            (sessionId . "team-snapshot") (seq . 21)
                            (changes . [((key . "agentTeam")
                                         (val . ,wire))]))))))
          (dsh-emacs-events--follow-snapshot (current-buffer) snapshot)))
      (should (dsh-protocol-team-projection-enabled dsh-emacs-team--projection))
      (should (= 3 (length (dsh-protocol-team-projection-tasks
                            dsh-emacs-team--projection))))
      (should (dsh-emacs-modeline--team-indicator))
      ;; A live explicit clear likewise survives an older enabled snapshot.
      (let ((snapshot `((cursor . 20)
                        (records . [((type . "event")
                                     (event . ((type . "request/header")
                                               (seq . 10))))])
                        (projections . ((asOfSeq . 20)
                                        (values . ((agentTeam . ,wire))))))))
        (cl-letf (((symbol-function 'dsh-emacs-render-history-events)
                   (lambda (&rest _)
                     (dsh-emacs-events--host-item
                      nil '((type . "projection")
                            (sessionId . "team-snapshot") (seq . 22)
                            (changes . [((key . "agentTeam")
                                         (val . nil))]))))))
          (dsh-emacs-events--follow-snapshot (current-buffer) snapshot)))
      (should-not dsh-emacs-team--projection)
      (should-not (dsh-emacs-modeline--team-indicator)))))

(ert-deftest dsh-emacs-test-team-snapshot-applies-without-live-update ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-snapshot")
    (let* ((dsh-emacs--chat-buffers (make-hash-table :test 'equal))
           (dsh-emacs--subagent-catalogs (make-hash-table :test 'equal))
           (dsh-emacs--sessions-buffer
            (generate-new-buffer-name " *absent-team-list*"))
           (wire (dsh-emacs-test--team-projection-wire t))
           (snapshot `((cursor . 20)
                       (records . [((type . "event")
                                    (event . ((type . "request/header")
                                              (seq . 10))))])
                       (projections . ((asOfSeq . 20)
                                       (values . ((agentTeam . ,wire))))))))
      (puthash "team-snapshot" (current-buffer) dsh-emacs--chat-buffers)
      ;; The snapshot itself supplies the first projection: an untouched slot
      ;; must not be mistaken for an explicit nil clear.
      (cl-letf (((symbol-function 'dsh-emacs-render-history-events)
                 (lambda (&rest _) nil)))
        (dsh-emacs-events--follow-snapshot (current-buffer) snapshot))
      (should (dsh-protocol-team-projection-enabled dsh-emacs-team--projection))
      (should (= 3 (length (dsh-protocol-team-projection-tasks
                            dsh-emacs-team--projection))))
      (should (dsh-emacs-modeline--team-indicator))
      ;; A live update for another session must not shadow this snapshot's
      ;; Agent Team value either.
      (dsh-emacs-team-apply nil)
      (cl-letf (((symbol-function 'dsh-emacs-render-history-events)
                 (lambda (&rest _)
                   (dsh-emacs-events--host-item
                    nil '((type . "projection")
                          (sessionId . "other-session") (seq . 21)
                          (changes . [((key . "agentTeam")
                                       (val . nil))]))))))
        (dsh-emacs-events--follow-snapshot (current-buffer) snapshot))
      (should (dsh-protocol-team-projection-enabled dsh-emacs-team--projection))
      (should (= 3 (length (dsh-protocol-team-projection-tasks
                            dsh-emacs-team--projection)))))))

(ert-deftest dsh-emacs-test-team-toggle-rpc-awaits-projection ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-session")
    (dsh-emacs-team-apply
     (dsh-protocol-team-projection--from-alist
      (dsh-emacs-test--team-projection-wire nil)))
    (let (calls first-callback messages)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method params callback)
                   (push (list method params callback) calls)
                   (unless first-callback (setq first-callback callback))))
                ((symbol-function 'message)
                 (lambda (fmt &rest args)
                   (push (apply #'format fmt args) messages))))
        (dsh-emacs-toggle-agent-team)
        (should (equal "agentTeams/setEnabled" (car (car calls))))
        (should (equal '((agentId . "team-session") (enabled . t))
                       (nth 1 (car calls))))
        (should dsh-emacs-team--saving)
        (should-error (dsh-emacs-toggle-agent-team) :type 'user-error)
        ;; The projection can arrive before the HTTP acknowledgement.
        (dsh-emacs-team-apply
         (dsh-protocol-team-projection--from-alist
          (dsh-emacs-test--team-projection-wire t)))
        (should dsh-emacs-team--saving)
        (should (string-match-p
                 "Team" (substring-no-properties
                         (dsh-emacs-modeline--team-indicator))))
        (funcall first-callback t nil)
        (should-not dsh-emacs-team--saving)
        (should-not dsh-emacs-team--saving-acknowledged)
        (should-not dsh-emacs-team--saving-target)
        (should-not dsh-emacs-team--saving-diverged)
        (should (equal "Agent teamwork enabled" (car messages)))
        ;; A second toggle sends false; a failed save is reported as
        ;; unconfirmed and the projection/badge still show the live state.
        (dsh-emacs-toggle-agent-team)
        (should (equal '((agentId . "team-session") (enabled . :json-false))
                       (nth 1 (car calls))))
        (funcall (nth 2 (car calls)) nil
                 '((code . "agentTeams/save-failed") (message . "disk full")))
        (should-not dsh-emacs-team--saving)
        (should-not dsh-emacs-team--saving-target)
        (should-not dsh-emacs-team--saving-acknowledged)
        (should-not dsh-emacs-team--saving-diverged)
        (should (dsh-protocol-team-projection-enabled
                 dsh-emacs-team--projection))
        (should (string-match-p
                 "Team" (substring-no-properties
                         (dsh-emacs-modeline--team-indicator))))
        (should (equal "Could not confirm Agent teamwork was saved: disk full (agentTeams/save-failed)"
                       (car messages)))))))

(ert-deftest dsh-emacs-test-team-toggle-keeps-guard-until-projection ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-race")
    (dsh-emacs-team-apply
     (dsh-protocol-team-projection--from-alist
      '((enabled . :json-false) (tasks . []))))
    (let (calls callback messages)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method params cb)
                   (push (list method params cb) calls)
                   (setq callback cb)))
                ((symbol-function 'message)
                 (lambda (fmt &rest args)
                   (push (apply #'format fmt args) messages))))
        (dsh-emacs-toggle-agent-team)
        (funcall callback t nil)
        (should dsh-emacs-team--saving)
        (should dsh-emacs-team--saving-acknowledged)
        (should-not dsh-emacs-team--saving-diverged)
        (should-error (dsh-emacs-toggle-agent-team) :type 'user-error)
        (dsh-emacs-team-apply
         (dsh-protocol-team-projection--from-alist
          '((enabled . t) (tasks . []))))
        (should-not dsh-emacs-team--saving)
        (should-not dsh-emacs-team--saving-acknowledged)
        (should-not dsh-emacs-team--saving-target)
        (should-not dsh-emacs-team--saving-diverged)
        (should (equal "Agent teamwork enabled" (car messages)))
        (dsh-emacs-toggle-agent-team)
        (should (equal '((agentId . "team-race") (enabled . :json-false))
                       (nth 1 (car calls))))))))

(ert-deftest dsh-emacs-test-team-toggle-releases-guard-on-conflict ()
  :tags '(dsh-unit)
  ;; Acknowledged save, then a host projection that reports the other state.
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-conflict")
    (let ((off (dsh-protocol-team-projection--from-alist
                '((enabled . :json-false) (tasks . [])))))
      (dsh-emacs-team-apply off)
      (let (calls callback messages)
        (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (method params cb)
                     (push (list method params cb) calls)
                     (setq callback cb)))
                  ((symbol-function 'message)
                   (lambda (fmt &rest args)
                     (push (apply #'format fmt args) messages))))
          (dsh-emacs-toggle-agent-team)
          (funcall callback t nil)
          (should dsh-emacs-team--saving)
          (should dsh-emacs-team--saving-acknowledged)
          (dsh-emacs-team-apply off)
          (should-not dsh-emacs-team--saving)
          (should-not dsh-emacs-team--saving-target)
          (should-not dsh-emacs-team--saving-acknowledged)
          (should-not dsh-emacs-team--saving-diverged)
          (should-not (dsh-protocol-team-projection-enabled
                       dsh-emacs-team--projection))
          (should (equal '("Agent teamwork disabled") messages))
          ;; The guard is gone: the next toggle sends the opposite of what
          ;; the projection now shows.
          (dsh-emacs-toggle-agent-team)
          (should (equal '((agentId . "team-conflict") (enabled . t))
                         (nth 1 (car calls))))))))
  ;; A live projection contradicts the target while the RPC is in flight.
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-diverge")
    (let ((off (dsh-protocol-team-projection--from-alist
                '((enabled . :json-false) (tasks . [])))))
      (dsh-emacs-team-apply off)
      (let (calls callback messages)
        (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                   (lambda (method params cb)
                     (push (list method params cb) calls)
                     (setq callback cb)))
                  ((symbol-function 'message)
                   (lambda (fmt &rest args)
                     (push (apply #'format fmt args) messages))))
          (dsh-emacs-toggle-agent-team)
          (dsh-emacs-team-apply off)
          (should dsh-emacs-team--saving)
          (should dsh-emacs-team--saving-diverged)
          (funcall callback t nil)
          (should-not dsh-emacs-team--saving)
          (should-not dsh-emacs-team--saving-target)
          (should-not dsh-emacs-team--saving-acknowledged)
          (should-not dsh-emacs-team--saving-diverged)
          (should-not (dsh-protocol-team-projection-enabled
                       dsh-emacs-team--projection))
          (should (equal '("Agent teamwork disabled") messages))
          (dsh-emacs-toggle-agent-team)
          (should (equal '((agentId . "team-diverge") (enabled . t))
                         (nth 1 (car calls)))))))))

(ert-deftest dsh-emacs-test-team-failed-save-keeps-projected-state ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-fail")
    (dsh-emacs-team-apply
     (dsh-protocol-team-projection--from-alist
      '((enabled . :json-false) (tasks . []))))
    (let (calls callback messages)
      (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
                 (lambda (method params cb)
                   (push (list method params cb) calls)
                   (setq callback cb)))
                ((symbol-function 'message)
                 (lambda (fmt &rest args)
                   (push (apply #'format fmt args) messages))))
        (dsh-emacs-toggle-agent-team)
        ;; The host appends the selection and broadcasts it before the
        ;; persistence flush rejects the RPC.
        (dsh-emacs-team-apply
         (dsh-protocol-team-projection--from-alist
          (dsh-emacs-test--team-projection-wire t)))
        (should dsh-emacs-team--saving)
        (funcall callback nil
                 '((code . "gateway/internal") (message . "disk full")))
        (should-not dsh-emacs-team--saving)
        (should-not dsh-emacs-team--saving-target)
        (should-not dsh-emacs-team--saving-acknowledged)
        (should-not dsh-emacs-team--saving-diverged)
        (should (dsh-protocol-team-projection-enabled
                 dsh-emacs-team--projection))
        (should (dsh-emacs-modeline--team-indicator))
        (should (equal "Could not confirm Agent teamwork was saved: disk full (gateway/internal)"
                       (car messages)))
        (should-not (string-match-p "Could not update" (car messages)))
        ;; A later projection updates the badge silently after the failure.
        (let ((messages-before messages))
          (dsh-emacs-team-apply
           (dsh-protocol-team-projection--from-alist
            '((enabled . :json-false) (tasks . []))))
          (should (equal messages-before messages))
          (should-not (dsh-emacs-modeline--team-indicator)))
        ;; The projection stays authoritative: the next toggle inverts the
        ;; state it now shows.
        (dsh-emacs-toggle-agent-team)
        (should (equal '((agentId . "team-fail") (enabled . t))
                       (nth 1 (car calls))))))))

(ert-deftest dsh-emacs-test-team-toggle-refuses-unknown-nonroot-and-outside ()
  :tags '(dsh-unit)
  (let ((called nil))
    (cl-letf (((symbol-function 'dsh-emacs--rpc-async)
               (lambda (&rest _) (setq called t))))
      (with-temp-buffer
        (should-error (dsh-emacs-toggle-agent-team) :type 'user-error))
      (with-temp-buffer
        (dsh-emacs-mode)
        (setq-local dsh-emacs--buffer-session "team-unknown")
        (should-error (dsh-emacs-toggle-agent-team) :type 'user-error))
      (with-temp-buffer
        (dsh-emacs-mode)
        (setq-local dsh-emacs--buffer-session "team-child"
                    dsh-emacs--buffer-subagent t)
        (dsh-emacs-team-apply
         (dsh-protocol-team-projection--from-alist
          '((enabled . t) (tasks . []))))
        (should-not (dsh-emacs-modeline--team-indicator))
        (should-error (dsh-emacs-toggle-agent-team) :type 'user-error))
      ;; A child opened without an address is recognised from its session row.
      (let ((dsh-emacs--sessions
             (list (dsh-protocol-session--from-alist
                    '((sessionId . "team-child-unaddressed")
                      (origin . "subagent"))))))
        (with-temp-buffer
          (dsh-emacs-mode)
          (setq-local dsh-emacs--buffer-session "team-child-unaddressed")
          (dsh-emacs-team-apply
           (dsh-protocol-team-projection--from-alist
            '((enabled . t) (tasks . []))))
          (should-not (dsh-emacs-modeline--team-indicator))
          (should-error (dsh-emacs-toggle-agent-team) :type 'user-error)))
      (should-not called))))

(ert-deftest dsh-emacs-test-team-badge-shows-live-task-counts ()
  :tags '(dsh-unit)
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "team-badge")
    (dsh-emacs-team-apply
     (dsh-protocol-team-projection--from-alist
      `((enabled . t)
        (tasks . ,(vconcat
                   (list (dsh-emacs-test--team-task-wire
                          "task-1" "in_progress" t)
                         (dsh-emacs-test--team-task-wire
                          "task-2" "in_progress" t)
                         (dsh-emacs-test--team-task-wire
                          "task-3" "pending")
                         (dsh-emacs-test--team-task-wire
                          "task-4" "completed" t)
                         (dsh-emacs-test--team-task-wire
                          "task-5" "completed" t)
                         (dsh-emacs-test--team-task-wire
                          "task-6" "deleted" t)))))))
    (let ((indicator (dsh-emacs-modeline--team-indicator)))
      (ert-info ((format "%s" "team-badge-counts-and-chrome"))
        (should indicator)
        (should (equal " Team " (substring-no-properties indicator)))
        (should (string-match-p
                 "2 running, 1 pending, 2 completed"
                 (get-text-property 0 'help-echo indicator)))
        (should-not (get-text-property 0 'local-map indicator))
        (should-not (get-text-property 0 'mouse-face indicator))
        (should (string-match-p
                 "Team"
                 (substring-no-properties
                  (dsh-emacs-modeline--ml-indicator))))))
    ;; Disabling hides the badge while the chat keeps the decoded tasks.
    (dsh-emacs-team-apply
     (dsh-protocol-team-projection--from-alist
      '((enabled . :json-false)
        (tasks . [((id . "task-1") (revision . 1) (subject . "Ship it")
                   (description . "") (status . "completed")
                   (blockedBy . []) (writeScopes . []) (ready . t)
                   (writeScopeWarnings . []))]))))
    (should-not (dsh-emacs-modeline--team-indicator))
    (should (= 1 (length (dsh-protocol-team-projection-tasks
                          dsh-emacs-team--projection))))))

(provide 'dsh-test-team)

;;; dsh-test-team.el ends here
