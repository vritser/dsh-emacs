;;; dsh-motion-replay.el --- Graphical animation replay -*- lexical-binding: t; -*-
;; Package-Requires: ((emacs "28.1"))

;; One fresh graphical Emacs per side.  Only the explicit worker entry
;; installs probes.  The driver reads a file because GUI stdout can be empty.
(require 'dsh-emacs)
(require 'json)
(defvar motion-line-interval)

(defvar dsh-bench--chat nil)
(defvar dsh-bench--phase nil)
(defvar dsh-bench--result nil)
(defvar dsh-bench--start nil)
(defvar dsh-bench--cpu nil)
(defvar dsh-bench--redisplays 0)
(defvar dsh-bench--focus nil)
(defvar dsh-bench--display-changed nil)
(defvar dsh-bench--frames nil)
(defvar dsh-bench--keys nil)
(defvar dsh-bench--targets nil)
(defconst dsh-bench--line "测试 example text.\n")

(defun dsh-bench--redisplay (_window)
  "Count window redisplay passes even while the chat is hidden."
  (when dsh-bench--phase
    (unless (and (eq (frame-focus-state) dsh-bench--focus)
                 (eq (frame-visible-p (selected-frame)) t))
      (setq dsh-bench--display-changed t))
    (cl-incf dsh-bench--redisplays)))

(defun dsh-bench--observe-frame (text)
  "Record each changed GIF index when the mode line reads TEXT."
  (when (and dsh-bench--phase (eq (current-buffer) dsh-bench--chat)
             (stringp text) (> (length text) 0))
    (let* ((display (get-text-property 0 'display text))
           (index (plist-get (cdr-safe display) :index)))
      (when (and (integerp index) (not (equal index (caar dsh-bench--frames))))
        (push (cons index (float-time)) dsh-bench--frames))))
  text)

(defun dsh-bench--after-key ()
  "Include timer lateness and the actual self-insert command in latency."
  (when (and dsh-bench--targets (eq this-command 'self-insert-command))
    (push (* 1000 (- (float-time) (pop dsh-bench--targets))) dsh-bench--keys)))

(defun dsh-bench--p95 (values)
  "Return the nearest-rank 95th percentile of nonempty VALUES."
  (nth (1- (ceiling (* 95 (length values)) 100)) (sort (copy-sequence values) #'<)))

(defun dsh-bench--moving-gaps (frames)
  "Collect gaps in ms within the moving part of chronological FRAMES.
Exclude the static masks and the wrap around the three-second loop."
  (cl-loop for ((i . start) (j . end)) on frames
           when (and j (<= 8 i) (< i j) (<= j 45))
           collect (* 1000 (- end start))))

(defun dsh-bench--finish-phase ()
  "Validate the workload before accepting a phase's timings."
  (let* ((cpu (* 1000 (- (float-time (get-internal-run-time)) dsh-bench--cpu)))
         (wall (- (float-time) dsh-bench--start))
         (phase (prog1 dsh-bench--phase (setq dsh-bench--phase nil)))
         (frames (nreverse dsh-bench--frames))
         (metrics `((cpu-ms . ,cpu) (redisplays . ,dsh-bench--redisplays)
                    (seconds . ,wall) (frames . ,(length frames)))))
    (cl-assert (and (not dsh-bench--display-changed)
                    (eq (frame-focus-state) dsh-bench--focus)
                    (eq (frame-visible-p (selected-frame)) t)))
    (cl-assert (not (active-minibuffer-window)))
    (cl-assert (<= 0 (- wall (if (eq phase 'background) 1.5 3.1)) 0.4))
    (with-current-buffer dsh-bench--chat
      (cl-assert (dsh-emacs-modeline-animation-playing-p 'dsh-running))
      (if (eq phase 'background)
          (cl-assert (not (or (get-buffer-window dsh-bench--chat t) frames)))
        (cl-assert (eq (window-buffer) dsh-bench--chat))
        (let ((gaps (dsh-bench--moving-gaps frames)))
          (cl-assert (>= (length gaps) 18))
          (push (cons 'gap-p95-ms (dsh-bench--p95 gaps)) metrics)
          (push (cons 'gaps-ms (vconcat gaps)) metrics)))
      (when (eq phase 'typing)
        (cl-assert (= 28 (length dsh-bench--keys)))
        (cl-assert (null dsh-bench--targets))
        (cl-assert (equal (make-string 28 ?x)
                          (buffer-substring-no-properties
                           dsh-emacs--input-marker (dsh-emacs--input-end))))
        (let ((state dsh-emacs--streaming-assistant))
          (cl-assert (= 50 (plist-get dsh-emacs--assistant-stream-attempt
                                      :next-index)))
          (cl-assert (not (plist-get state :pending)))
          (cl-assert (equal (apply #'concat (make-list 50 dsh-bench--line))
                            (buffer-substring-no-properties
                             (plist-get state :start) (plist-get state :end)))))
        (push (cons 'key-p95-ms (dsh-bench--p95 dsh-bench--keys)) metrics)
        (push (cons 'keys-ms (vconcat (nreverse dsh-bench--keys))) metrics)))
    (push (cons phase metrics) dsh-bench--result)))

(defun dsh-bench--begin-phase (phase)
  "Schedule a fixed amount of work on the normal GUI event loop for PHASE."
  (garbage-collect)
  (setq dsh-bench--frames nil dsh-bench--redisplays 0
        dsh-bench--phase phase
        dsh-bench--start (float-time)
        dsh-bench--cpu (float-time (get-internal-run-time)))
  (when (eq phase 'typing)
    (setq dsh-bench--targets
          (cl-loop for i below 28 collect (+ dsh-bench--start 0.08 (* i 0.097))))
    (dolist (target dsh-bench--targets)
      (run-at-time (seconds-to-time target) nil #'dsh-bench--gui-step 'key))
    (dotimes (i 50)
      (run-at-time (seconds-to-time (+ dsh-bench--start 0.02 (* i 0.05)))
                   nil #'dsh-bench--gui-step 'chunk i)))
  (run-at-time (if (eq phase 'background) 1.5 3.1) nil
               #'dsh-bench--gui-step 'end phase))

(defun dsh-bench--gui-step (step &optional arg)
  "Run STEP with ARG in the isolated GUI process, reporting timer failures."
  (condition-case err
      (pcase step
        ('start
         (cl-assert (and (display-graphic-p) (image-type-available-p 'gif)))
         (cl-assert (dsh-emacs-modeline-animation-available-p))
         (setq dsh-bench--chat (generate-new-buffer "*DSH replay*"))
         (switch-to-buffer dsh-bench--chat)
         (dsh-emacs-mode)
         (dsh-emacs-modeline-setup)
         (goto-char dsh-emacs--input-marker)
         (add-hook 'post-command-hook #'dsh-bench--after-key 100 t)
         (add-hook 'pre-redisplay-functions #'dsh-bench--redisplay)
         (advice-add 'dsh-emacs-modeline-animation-text :filter-return
                     #'dsh-bench--observe-frame)
         (dsh-emacs--ml-busy-set t)
         (run-at-time 0.3 nil #'dsh-bench--gui-step 'begin 'animation))
        ('begin
         (when (eq arg 'animation) (setq dsh-bench--focus (frame-focus-state)))
         (dsh-bench--begin-phase arg))
        ('chunk
         (dsh-emacs-events--assistant-stream-frame
          dsh-bench--chat
          `((type . "chunk") (revision . ,(+ 2 arg))
            (attemptId . "a") (index . ,arg)
            (chunk (type . "text-delta") (index . 0) (text . ,dsh-bench--line)))))
        ('key
         (cl-assert (and (eq (window-buffer) dsh-bench--chat)
                         (not (active-minibuffer-window))))
         (setq unread-command-events
               (append unread-command-events (list (cons t ?x)))))
        ('end
         (dsh-bench--finish-phase)
         (pcase arg
           ('animation
            (dsh-emacs-events--assistant-stream-frame
             dsh-bench--chat '((type . "start") (revision . 1)
                               (attemptId . "a") (turn . 1) (step . 1)))
            (dsh-bench--begin-phase 'typing))
           ('typing
            (switch-to-buffer (get-buffer-create "*Other buffer*"))
            (run-at-time 0.3 nil #'dsh-bench--gui-step 'begin 'background))
           ('background
            (setq dsh-bench--frames nil dsh-bench--phase 'restore)
            (switch-to-buffer dsh-bench--chat)
            (run-at-time 0.8 nil #'dsh-bench--gui-step 'finish))))
        ('finish
         (cl-assert (>= (length dsh-bench--frames) 2))
         (with-current-buffer dsh-bench--chat (dsh-emacs--ml-busy-clear))
         (let ((env `((emacs . ,emacs-version) (system . ,system-configuration)
                      (gui . ,(symbol-name window-system))
                      (focus . ,(symbol-name dsh-bench--focus))
                      (width . ,(frame-pixel-width)) (height . ,(frame-pixel-height))
                      (interval . ,motion-line-interval)
                      (gc-threshold . ,gc-cons-threshold)
                      (gc-percentage . ,gc-cons-percentage))))
           (with-temp-file (getenv "DSH_BENCH_RESULT")
             (insert (json-encode (cons (cons 'environment env) dsh-bench--result)))))
         (kill-emacs 0)))
    (error
     (with-temp-file (getenv "DSH_BENCH_RESULT")
       (insert (format "%s/%s: %s" step arg (error-message-string err))))
     (kill-emacs 1))))

(defun dsh-bench-motion-replay ()
  "Start the isolated GUI replay after the first frame is ready."
  (unless (getenv "DSH_BENCH_RESULT") (error "Missing driver output file"))
  (run-with-idle-timer 0.2 nil #'dsh-bench--gui-step 'start))

(provide 'dsh-motion-replay)
;;; dsh-motion-replay.el ends here
