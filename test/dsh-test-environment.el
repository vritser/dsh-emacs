;;; dsh-test-environment.el --- Workspace environment tests -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "28.1"))

(require 'dsh-test-support)

(defun dsh-emacs-test-environment--environment (id paths &optional updated-at)
  "Return a decoded environment ID with directory PATHS and UPDATED-AT."
  (dsh-protocol-environment--from-alist
   `((environmentId . ,id)
     (resources . ,(vconcat (mapcar (lambda (path)
                                     `((kind . "dir") (path . ,path)))
                                   paths)))
     (createdAt . "t0")
     (updatedAt . ,(or updated-at "t1")))))

(defun dsh-emacs-test-environment--workspace (id title path &optional env-id)
  "Return a decoded workspace ID, TITLE and PATH with optional ENV-ID."
  (dsh-protocol-workspace--from-alist
   `((workspaceId . ,id) (title . ,title) (path . ,path)
     (sessionIds . [])
     ,@(when env-id `((defaultEnvironmentId . ,env-id))))))

(ert-deftest dsh-emacs-test-environment-protocol-decode-and-encode ()
  :tags '(dsh-unit)
  (let* ((raw-resources '(((kind . "dir") (path . "/main"))
                          ((kind . "dir") (path . "/extra"))
                          ((kind . "mount") (path . "future"))))
         (resources (mapcar #'dsh-protocol-environment-resource--from-alist
                            raw-resources))
         (environment (dsh-protocol-environment--from-alist
                       `((environmentId . "env-1")
                         (resources . ,(vconcat raw-resources))
                         (createdAt . "t0") (updatedAt . "t1"))))
         (workspace (dsh-emacs-test-environment--workspace
                     "w1" "Work" "/main" "env-1"))
         (baseline (dsh-protocol-workspace-list--from-alist
                    `((items . [((workspaceId . "w1") (title . "Work")
                                 (path . "/main") (sessionIds . [])
                                 (defaultEnvironmentId . "env-1"))])
                      (environments . [((environmentId . "env-1")
                                        (resources . ,(vconcat raw-resources))
                                        (createdAt . "t0")
                                        (updatedAt . "t1"))])
                      (archivedSessionIds . []) (pinnedSessionIds . [])))))
    (should (equal (dsh-protocol-environment-environment-id environment) "env-1"))
    (should (equal (mapcar #'dsh-protocol-environment-resource-kind
                           (dsh-protocol-environment-resources environment))
                   '("dir" "dir" "mount")))
    (should (equal (dsh-protocol-environment-resource-path
                    (car (dsh-protocol-environment-resources environment)))
                   "/main"))
    (should (equal (dsh-protocol-workspace-default-environment-id workspace)
                   "env-1"))
    (should (equal (dsh-protocol-workspace-list-environments baseline)
                   (list environment)))
    (let* ((decoded (dsh-protocol-core-item--from-alist
                     `((type . "environment")
                       (environment . ((environmentId . "env-1")
                                       (resources . ,(vconcat raw-resources)))))))
           (removed (dsh-protocol-core-item--from-alist
                     '((type . "environmentRemoved")
                       (environmentId . "env-1")))))
      (should (dsh-protocol-environment-p
               (dsh-protocol-core-item-payload decoded)))
      (should (equal (dsh-protocol-core-item-payload removed) "env-1")))
    (let* ((args (dsh-protocol-workspace-update-environment-request
                  "env-1" (list (nth 0 resources) (nth 1 resources))))
           (request (cdr (assq 'request args)))
           (encoded (cdr (assq 'resources request))))
      (should (equal (cdr (assq 'environmentId request)) "env-1"))
      (should (vectorp encoded))
      (should (equal (append encoded nil)
                     '(((kind . "dir") (path . "/main"))
                       ((kind . "dir") (path . "/extra"))))))
    (let* ((args (dsh-protocol-workspace-check-resources-request
                  (list (nth 0 resources))))
           (request (cdr (assq 'request args))))
      (should (equal (append (cdr (assq 'resources request)) nil)
                     '(((kind . "dir") (path . "/main"))))))
    (should-error (dsh-protocol-workspace-update-environment-request "env-1" nil)
                  :type 'error)
    (let ((result (dsh-protocol-environment-result--from-alist
                   '((environment . ((environmentId . "env-2")
                                     (resources . [((kind . "dir")
                                                    (path . "/new"))])))))))
      (should (equal (dsh-protocol-environment-environment-id
                      (dsh-protocol-environment-result-environment result))
                     "env-2")))
    (let ((check (dsh-protocol-environment-check--from-alist
                  '((unavailable . [((kind . "dir") (path . "/gone"))])))))
      (should (equal (mapcar #'dsh-protocol-environment-resource-path
                             (dsh-protocol-environment-check-unavailable check))
                     '("/gone"))))))

(ert-deftest dsh-emacs-test-environment-stream-sync-and-replay ()
  :tags '(dsh-unit)
  (let ((dsh-emacs--workspaces nil)
        (dsh-emacs--environments (make-hash-table :test 'equal))
        (dsh-emacs--archived-sessions nil)
        (dsh-emacs--pinned-sessions nil)
        (dsh-emacs-events--host-repaint-last nil)
        (dsh-emacs-events--host-repaint-pending-buffer nil)
        (dsh-emacs-events--host-repaint-pending-ids nil)
        (dsh-emacs-events--host-repaint-timer nil)
        (dsh-emacs-events--defer-host-repaint nil)
        (repaints 0))
    (cl-letf (((symbol-function 'dsh-emacs-events--host-repaint)
               (lambda (&rest _) (cl-incf repaints))))
      (dsh-emacs-events--host-item
       nil (dsh-protocol-core-item--from-alist
            '((type . "environment")
              (environment . ((environmentId . "early")
                              (resources . [((kind . "dir") (path . "/early"))]))))))
      (should (dsh-emacs--environment-by-id "early"))
      (should-not dsh-emacs--workspaces)
      (dsh-emacs-events--host-item
       nil (dsh-protocol-core-item--from-alist
            '((type . "baseline")
              (value . ((items . [((workspaceId . "w1") (title . "Work")
                                    (path . "/old") (sessionIds . [])
                                    (defaultEnvironmentId . "env-1"))])
                        (environments . [((environmentId . "env-1")
                                          (resources . [((kind . "dir")
                                                         (path . "/old"))])
                                          (createdAt . "t0")
                                          (updatedAt . "t1"))])
                        (archivedSessionIds . []) (pinnedSessionIds . []))))))
      (should-not (dsh-emacs--environment-by-id "early"))
      (should (equal (dsh-protocol-environment-resource-path
                      (car (dsh-protocol-environment-resources
                            (dsh-emacs--workspace-environment
                             (car dsh-emacs--workspaces)))))
                     "/old"))
      (dsh-emacs-events--host-item
       nil (dsh-protocol-core-item--from-alist
            '((type . "environment")
              (environment . ((environmentId . "env-1")
                              (resources . [((kind . "dir") (path . "/new"))
                                            ((kind . "dir") (path . "/extra"))])
                              (createdAt . "t0") (updatedAt . "t2"))))))
      (should (equal (mapcar #'dsh-protocol-environment-resource-path
                             (dsh-protocol-environment-resources
                              (dsh-emacs--environment-by-id "env-1")))
                     '("/new" "/extra")))
      (should (equal (dsh-protocol-workspace-path (car dsh-emacs--workspaces))
                     "/old"))
      (dsh-emacs-events--host-item
       nil (dsh-protocol-core-item--from-alist
            '((type . "upsert")
              (workspace . ((workspaceId . "w1") (title . "Work")
                            (path . "/new") (sessionIds . [])
                            (defaultEnvironmentId . "env-1"))))))
      (should (equal (dsh-protocol-workspace-path (car dsh-emacs--workspaces))
                     "/new"))
      (dsh-emacs-events--host-item
       nil (dsh-protocol-core-item--from-alist
            '((type . "environmentRemoved") (environmentId . "env-1"))))
      (should-not (dsh-emacs--environment-by-id "env-1"))
      (should-not (dsh-emacs--workspace-environment (car dsh-emacs--workspaces)))
      (should (> repaints 0))
      ;; A frame arriving inside a refresh span is replayed after an older
      ;; snapshot overwrites the caches.
      (let ((dsh-emacs--host-refresh-depth 0)
            (dsh-emacs--host-refresh-frames nil)
            (dsh-emacs-events--defer-host-repaint nil)
            (newer (dsh-emacs-test-environment--environment
                    "env-1" '("/new" "/extra") "t2"))
            (older (dsh-protocol-workspace-list--from-alist
                    '((items . [((workspaceId . "w1") (title . "Work")
                                  (path . "/old") (sessionIds . [])
                                  (defaultEnvironmentId . "env-1"))])
                      (environments . [((environmentId . "env-1")
                                        (resources . [((kind . "dir")
                                                       (path . "/old"))])
                                        (createdAt . "t0")
                                        (updatedAt . "t1"))])))))
        (dsh-emacs-events--host-refresh-begin)
        (dsh-emacs-events--host-item
         nil (dsh-protocol-core-item--from-alist
              '((type . "environment")
                (environment . ((environmentId . "env-1")
                                (resources . [((kind . "dir") (path . "/new"))
                                              ((kind . "dir") (path . "/extra"))])
                                (createdAt . "t0") (updatedAt . "t2"))))))
        (dsh-emacs-events--host-workspace-baseline older)
        (dsh-emacs-events--host-refresh-drain)
        (should (equal (dsh-protocol-environment-updated-at
                        (dsh-emacs--environment-by-id "env-1"))
                       "t2"))
        (dsh-emacs-events--host-replay-frame
         (list :remove-environment "env-1"))
        (should-not (dsh-emacs--environment-by-id "env-1"))
        (dsh-emacs--upsert-environment newer)
        (dsh-emacs--install-environments nil)
        (should-not (dsh-emacs--environment-by-id "env-1"))))))

(ert-deftest dsh-emacs-test-environment-render-and-describe ()
  :tags '(dsh-unit)
  (let* ((workspace (dsh-emacs-test-environment--workspace
                     "w1" "Work" "/main" "env-1"))
         (environment (dsh-emacs-test-environment--environment
                       "env-1" '("/main" "/extra") "t1"))
         (dsh-emacs--workspaces (list workspace))
         (dsh-emacs--environments (make-hash-table :test 'equal))
         (dsh-emacs-session--workspace-fold-default nil)
         (dsh-emacs-session--workspace-fold-overrides nil))
    (dsh-emacs--upsert-environment environment)
    (with-temp-buffer
      (dsh-emacs-session--render-group
       (list :label "Work" :workspace-id "w1" :sessions nil))
      (should (equal (buffer-substring-no-properties
                      1 (save-excursion (goto-char 1) (line-end-position)))
                     "▾ Work · 2 dirs  (0)"))
      (should (string-match-p "/extra" (get-text-property 1 'help-echo)))
      (should (string-match-p "/main" (get-text-property 1 'help-echo))))
    (let ((info (dsh-emacs-session--workspace-info-text workspace)))
      (should (string-match-p "Workspace ID: w1" info))
      (should (string-match-p "Environment ID: env-1" info))
      (should (string-match-p "^\\* dir     /main (main)$" info))
      (should (string-match-p "^  dir     /extra$" info)))
    (save-window-excursion
      (unwind-protect
          (progn
            (dsh-emacs-describe-workspace "w1")
            (with-current-buffer (help-buffer)
              (should (string-match-p "Workspace ID: w1" (buffer-string)))
              (should (string-match-p "/extra" (buffer-string)))))
        (when (get-buffer (help-buffer))
          (kill-buffer (help-buffer)))))
    ;; Without environment metadata, rendering is unchanged and no help is
    ;; attached; an explicit missing workspace is a user error.
    (let ((dsh-emacs--environments (make-hash-table :test 'equal)))
      (with-temp-buffer
        (dsh-emacs-session--render-group
         (list :label "Work" :workspace-id "w1" :sessions nil))
        (should (equal (buffer-substring-no-properties
                        1 (save-excursion (goto-char 1) (line-end-position)))
                       "▾ Work  (0)"))
        (should-not (get-text-property 1 'help-echo))))
    (should-error (dsh-emacs-describe-workspace "missing") :type 'user-error)))

(ert-deftest dsh-emacs-test-environment-late-reply-keeps-follow-state ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--workspaces
          (list (dsh-emacs-test-environment--workspace "w" "Work" "/a" "env")))
         (dsh-emacs--environments (make-hash-table :test 'equal))
         (original (dsh-emacs-test-environment--environment "env" '("/a")))
         (reply '((environment (environmentId . "env") (updatedAt . "t2")
                               (resources . [((kind . "dir") (path . "/a"))
                                             ((kind . "dir") (path . "/b"))]))))
         pending)
    (cl-letf (((symbol-function 'dsh-emacs-server-ensure) #'ignore)
              ((symbol-function 'dsh-emacs-events--host-repaint) #'ignore)
              ((symbol-function 'completing-read) (lambda (&rest _) "Add folder"))
              ((symbol-function 'read-directory-name) (lambda (&rest _) "/b"))
              ((symbol-function 'dsh-emacs--rpc-async)
               (lambda (method _params callback)
                 (pcase method
                   ("workspace/checkResources" (funcall callback t '((unavailable . []))))
                   ("workspace/updateEnvironment" (setq pending callback))))))
      (dsh-emacs--upsert-environment original)
      (dsh-emacs-edit-workspace-folders "w")
      (dsh-emacs-events--host-item
       nil '((type . "environment")
             (environment (environmentId . "env") (updatedAt . "t3")
                          (resources . [((kind . "dir") (path . "/other"))]))))
      (funcall pending t reply)
      (should (equal "t3" (dsh-protocol-environment-updated-at
                           (dsh-emacs--environment-by-id "env"))))
      (setq pending nil)
      (dsh-emacs-edit-workspace-folders "w")
      (dsh-emacs-events--host-item
       nil '((type . "environmentRemoved") (environmentId . "env")))
      (funcall pending t reply)
      (should-not (dsh-emacs--environment-by-id "env")))))

(ert-deftest dsh-emacs-test-environment-preserves-host-paths ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--workspaces
          (list (dsh-emacs-test-environment--workspace "w" "Work" "/main" "env")))
         (dsh-emacs--environments (make-hash-table :test 'equal))
         (path "/main/")
         calls)
    (dsh-emacs--upsert-environment
     (dsh-emacs-test-environment--environment "env" '("/main" "/alias")))
    (cl-letf (((symbol-function 'dsh-emacs-server-ensure) #'ignore)
              ;; Two different Host folders look identical on this client.
              ((symbol-function 'dsh-emacs--workspace-canonical-path)
               (lambda (p) (if (equal p "/alias") "/main" (directory-file-name p))))
              ((symbol-function 'completing-read) (lambda (&rest _) "Add folder"))
              ((symbol-function 'read-directory-name) (lambda (&rest _) path))
              ((symbol-function 'dsh-emacs--rpc-async)
               (lambda (method params callback)
                 (push (cons method params) calls)
                 (when (equal method "workspace/checkResources")
                   (funcall callback t '((unavailable . [])))))))
      (dsh-emacs-edit-workspace-folders "w")
      (should-not calls)
      (setq path "/new/")
      (dsh-emacs-edit-workspace-folders "w")
      (should (equal (car calls)
                     '("workspace/updateEnvironment"
                       (request (environmentId . "env")
                                (resources . [((kind . "dir") (path . "/main"))
                                              ((kind . "dir") (path . "/alias"))
                                              ((kind . "dir") (path . "/new"))]))))))))

(ert-deftest dsh-emacs-test-environment-replace-missing-main ()
  :tags '(dsh-unit)
  (let* ((dsh-emacs--workspaces
          (list (dsh-emacs-test-environment--workspace "w" "Work" "/lost" "env")))
         (dsh-emacs--environments (make-hash-table :test 'equal))
         (answers '("Remove folder" "Add folder"
                    "Remove folder" "/lost"
                    "Remove folder" "/lost" "/good"))
         checks writes)
    (dsh-emacs--upsert-environment
     (dsh-emacs-test-environment--environment "env" '("/lost")))
    (cl-letf (((symbol-function 'dsh-emacs-server-ensure) #'ignore)
              ((symbol-function 'read-directory-name) (lambda (&rest _) "/good"))
              ((symbol-function 'completing-read)
               (lambda (_prompt choices &rest _)
                 (let ((answer (pop answers)))
                   (should (test-completion answer choices))
                   answer)))
              ((symbol-function 'dsh-emacs--rpc-async)
               (lambda (method params callback)
                 (let* ((resources (alist-get 'resources (alist-get 'request params)))
                        (paths (mapcar (lambda (item) (alist-get 'path item)) resources)))
                   (pcase method
                     ("workspace/checkResources"
                      (push paths checks)
                      (funcall callback t
                               (if (member "/lost" paths)
                                   '((unavailable . [((kind . "dir") (path . "/lost"))]))
                                 '((unavailable . [])))))
                     ("workspace/updateEnvironment" (push paths writes)))))))
      (dsh-emacs-edit-workspace-folders "w")
      (should-not checks)
      (should-not writes)
      (dsh-emacs-edit-workspace-folders "w")
      (should (equal writes '(("/lost" "/good"))))
      ;; With one remaining folder, it becomes main without another prompt.
      (dsh-emacs--upsert-environment
       (dsh-emacs-test-environment--environment "env" '("/lost" "/good") "t2"))
      (dsh-emacs-edit-workspace-folders "w")
      (should (equal (car writes) '("/good")))
      ;; With several remaining folders, pick the replacement explicitly.
      (dsh-emacs--upsert-environment
       (dsh-emacs-test-environment--environment "env" '("/lost" "/other" "/good") "t3"))
      (dsh-emacs-edit-workspace-folders "w")
      (should (equal checks '(("/good") ("/good") ("/good"))))
      (should (equal (car writes) '("/good" "/other")))
      (should-not answers))))

(ert-deftest dsh-emacs-test-environment-edit-add-reorder-remove ()
  :tags '(dsh-unit)
  (let* ((workspace (dsh-emacs-test-environment--workspace "w" "Work" "/main" "env"))
         (dsh-emacs--workspaces (list workspace))
         (dsh-emacs--environments (make-hash-table :test 'equal))
         (answers '("Add folder" "Make main folder" "/third" "Remove folder" "/main"))
         (version 1)
         (repaints 0)
         checked writes)
    (dsh-emacs--upsert-environment
     (dsh-emacs-test-environment--environment "env" '("/main" "/extra")))
    (cl-letf (((symbol-function 'dsh-emacs-server-ensure) #'ignore)
              ((symbol-function 'dsh-emacs-events--host-repaint)
               (lambda (&rest _) (cl-incf repaints)))
              ((symbol-function 'read-directory-name) (lambda (&rest _) "/third"))
              ((symbol-function 'completing-read) (lambda (&rest _) (pop answers)))
              ((symbol-function 'dsh-emacs--rpc-async)
               (lambda (method params callback)
                 (let* ((request (alist-get 'request params))
                        (resources (alist-get 'resources request))
                        (paths (mapcar (lambda (item) (alist-get 'path item)) resources)))
                   (pcase method
                     ("workspace/checkResources"
                      (push paths checked)
                      (funcall callback t '((unavailable . []))))
                     ("workspace/updateEnvironment"
                      (should (equal (alist-get 'environmentId request) "env"))
                      (push paths writes)
                      (let ((before (dsh-emacs--environment-by-id "env"))
                            (wire `((environmentId . "env") (resources . ,resources)
                                    (updatedAt . ,(format "t%d" (cl-incf version))))))
                        (funcall callback t `((environment . ,wire)))
                        (should (eq before (dsh-emacs--environment-by-id "env")))
                        (dsh-emacs-events--host-item
                         nil `((type . "environment") (environment . ,wire)))))
                     (_ (ert-fail method)))))))
      (dotimes (_ 3) (dsh-emacs-edit-workspace-folders "w"))
      (should-not answers)
      (should (equal (nreverse writes) '(("/main" "/extra" "/third")
                                         ("/third" "/main" "/extra")
                                         ("/third" "/extra"))))
      (should (equal checked '(("/third") ("/third"))))
      (should (equal (dsh-protocol-environment-updated-at
                      (dsh-emacs--environment-by-id "env")) "t4"))
      (should (= repaints 3))
      (should (equal (dsh-protocol-workspace-path workspace) "/main")))))

(ert-deftest dsh-emacs-test-environment-edit-rejections ()
  :tags '(dsh-unit)
  (let* ((root (file-truename (make-temp-file "dsh-env-reject-" t)))
         (main (expand-file-name "main" root))
         (extra (expand-file-name "extra" root)))
    (unwind-protect
        (progn
          (make-directory main)
          (make-directory extra)
          (let* ((workspace (dsh-emacs-test-environment--workspace
                             "w1" "Work" main "env-1"))
                 (environment (dsh-emacs-test-environment--environment
                               "env-1" (list main) "t1"))
                 (dsh-emacs--workspaces (list workspace))
                 (dsh-emacs--environments (make-hash-table :test 'equal))
                 (calls nil))
            (dsh-emacs--upsert-environment environment)
            ;; Unavailable resources block updateEnvironment for that action.
            (cl-letf (((symbol-function 'dsh-emacs-server-ensure) #'ignore)
                      ((symbol-function 'dsh-emacs-events--host-repaint) #'ignore)
                      ((symbol-function 'read-directory-name)
                       (lambda (&rest _) extra))
                      ((symbol-function 'completing-read)
                       (lambda (&rest _) "Add folder"))
                      ((symbol-function 'dsh-emacs--rpc-async)
                       (lambda (method _params callback)
                         (push method calls)
                         (when (equal method "workspace/checkResources")
                           (funcall callback
                                    t '((unavailable . [((kind . "dir")
                                                         (path . "/missing"))])))))))
              (dsh-emacs-edit-workspace-folders "w1")
              (should (equal (nreverse calls) '("workspace/checkResources")))
              (should (equal (dsh-protocol-environment-updated-at
                              (dsh-emacs--environment-by-id "env-1"))
                             "t1")))
            ;; A follow update while reading the action invalidates the snapshot.
            (let ((calls nil))
              (cl-letf (((symbol-function 'dsh-emacs-server-ensure) #'ignore)
                        ((symbol-function 'dsh-emacs-events--host-repaint) #'ignore)
                        ((symbol-function 'read-directory-name)
                         (lambda (&rest _) extra))
                        ((symbol-function 'completing-read)
                         (lambda (&rest _)
                           (dsh-emacs--upsert-environment
                            (dsh-emacs-test-environment--environment
                             "env-1" (list main) "t2"))
                           "Add folder"))
                        ((symbol-function 'dsh-emacs--rpc-async)
                         (lambda (&rest _) (push t calls))))
                (should-error (dsh-emacs-edit-workspace-folders "w1")
                              :type 'user-error)
                (should-not calls)))
            ;; Unknown resource kinds refuse the whole edit before prompting.
            (let ((dsh-emacs--environments (make-hash-table :test 'equal)))
              (dsh-emacs--upsert-environment
               (dsh-protocol-environment--from-alist
                '((environmentId . "env-1")
                  (resources . [((kind . "dir") (path . "/main"))
                                ((kind . "host") (path . "remote"))])
                  (createdAt . "t0") (updatedAt . "t1"))))
              (cl-letf (((symbol-function 'dsh-emacs-server-ensure) #'ignore)
                        ((symbol-function 'completing-read)
                         (lambda (&rest _) (ert-fail "Must not prompt")))
                        ((symbol-function 'dsh-emacs--rpc-async)
                         (lambda (&rest _) (ert-fail "Must not call RPC"))))
                (should-error (dsh-emacs-edit-workspace-folders "w1")
                              :type 'user-error)))))
      (delete-directory root t))))

(provide 'dsh-test-environment)
;;; dsh-test-environment.el ends here
