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
(defvar dsh-bench--frame nil)
(defvar dsh-bench--display-changed nil)
(defvar dsh-bench--frames nil)
(defvar dsh-bench--targets nil)
(defvar dsh-bench--timings nil)
(defvar dsh-bench--typing-start nil)
(defvar dsh-bench--first-chunk-ms nil)
(defconst dsh-bench--line "测试 example text.\n")

(defun dsh-bench--check-focus ()
  "Remember any focus loss, even between two sampled redisplays."
  (when (and dsh-bench--frame
             (not (and (eq dsh-bench--frame (selected-frame))
                       (eq (frame-focus-state dsh-bench--frame) t)
                       (eq (frame-visible-p dsh-bench--frame) t))))
    (setq dsh-bench--display-changed t)))

(defun dsh-bench--redisplay (_window)
  "Count window redisplay passes even while the chat is hidden."
  (when dsh-bench--phase
    (dsh-bench--check-focus)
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

(defun dsh-bench--before-key ()
  "Timestamp dispatch of a scheduled key in the normal command loop."
  (when (and dsh-bench--targets (eq this-command 'self-insert-command))
    (aset (car dsh-bench--targets) 2 (float-time))))

(defun dsh-bench--after-key ()
  "Timestamp completion of a scheduled self-insert command."
  (when (and dsh-bench--targets (eq this-command 'self-insert-command))
    (aset (pop dsh-bench--targets) 3 (float-time))))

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
    (when (eq phase 'typing)
      (pcase-let ((`(,conses ,gcs ,gc) dsh-bench--typing-start))
        (push (cons 'conses (- (car (memory-use-counts)) conses)) metrics)
        (push (cons 'gcs (- gcs-done gcs)) metrics)
        (push (cons 'gc-ms (* 1000 (- gc-elapsed gc))) metrics)
        (push (cons 'first-chunk-ms dsh-bench--first-chunk-ms) metrics)))
    (dsh-bench--check-focus)
    (cl-assert (not dsh-bench--display-changed))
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
        (cl-assert (= 28 (length dsh-bench--timings)))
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
        ;; An early timer still incurs the full queue and command delays.
        (let* ((n (length dsh-bench--timings))
               (timer (make-vector n nil))
               (queue (make-vector n nil))
               (exec (make-vector n nil))
               (keys
                (cl-loop for row in dsh-bench--timings for i from 0
                         collect
                         (pcase-let ((`[,due ,enqueued ,pre ,post] row))
                           (aset timer i (* 1000 (max 0 (- enqueued due))))
                           (aset queue i (* 1000 (- pre enqueued)))
                           (aset exec i (* 1000 (- post pre)))
                           (+ (aref timer i) (* 1000 (- post enqueued)))))))
          (push (cons 'timer-ms timer) metrics)
          (push (cons 'queue-ms queue) metrics)
          (push (cons 'exec-ms exec) metrics)
          (push (cons 'slow-key-pct
                      (/ (* 100.0 (cl-count-if (lambda (ms) (> ms 20)) keys)) n))
                metrics)
          (push (cons 'key-p95-ms (dsh-bench--p95 keys)) metrics)
          (push (cons 'keys-ms (vconcat keys)) metrics))))
    (push (cons phase metrics) dsh-bench--result)))

(defun dsh-bench--begin-phase (phase)
  "Schedule a fixed amount of work on the normal GUI event loop for PHASE."
  (garbage-collect)
  (setq dsh-bench--frames nil dsh-bench--redisplays 0
        dsh-bench--phase phase
        dsh-bench--start (float-time)
        dsh-bench--cpu (float-time (get-internal-run-time)))
  (when (eq phase 'typing)
    (setq dsh-bench--typing-start
          (list (car (memory-use-counts)) gcs-done gc-elapsed)
          dsh-bench--first-chunk-ms nil
          ;; Scheduled, enqueued, pre-command and post-command timestamps.
          dsh-bench--timings
          (cl-loop for i below 28
                   collect (vector (+ dsh-bench--start 0.08 (* i 0.097)) nil nil nil))
          dsh-bench--targets dsh-bench--timings)
    (dolist (target dsh-bench--targets)
      (run-at-time (seconds-to-time (aref target 0)) nil
                   #'dsh-bench--gui-step 'key target))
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
         (select-frame-set-input-focus (selected-frame))
         (cl-assert (dsh-emacs-modeline-animation-available-p))
         (setq dsh-bench--chat (generate-new-buffer "*DSH replay*"))
         (switch-to-buffer dsh-bench--chat)
         (dsh-emacs-mode)
         (dsh-emacs-modeline-setup)
         (goto-char dsh-emacs--input-marker)
         (add-hook 'pre-command-hook #'dsh-bench--before-key -100 t)
         (add-hook 'post-command-hook #'dsh-bench--after-key 100 t)
         (add-hook 'pre-redisplay-functions #'dsh-bench--redisplay)
         (advice-add 'dsh-emacs-modeline-animation-text :filter-return
                     #'dsh-bench--observe-frame)
         (dsh-emacs--ml-busy-set t)
         (run-at-time 0.3 nil #'dsh-bench--gui-step 'begin 'animation))
        ('begin
         (when (eq arg 'animation)
           (setq dsh-bench--frame (selected-frame))
           (add-function :after after-focus-change-function #'dsh-bench--check-focus))
         (dsh-bench--check-focus)
         (cl-assert (not dsh-bench--display-changed))
         (dsh-bench--begin-phase arg))
        ('chunk
         ;; Include decoding, rendering and synchronous window layout.
         (let ((start (and (zerop arg) (float-time))))
           (dsh-emacs-events--assistant-stream-frame
            dsh-bench--chat
            `((type . "chunk") (revision . ,(+ 2 arg))
              (attemptId . "a") (index . ,arg)
              (chunk (type . "text-delta") (index . 0) (text . ,dsh-bench--line))))
           (when start
             (setq dsh-bench--first-chunk-ms (* 1000 (- (float-time) start))))))
        ('key
         (cl-assert (and (eq (window-buffer) dsh-bench--chat)
                         (not (active-minibuffer-window))))
         (aset arg 1 (float-time))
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
         (dsh-bench--check-focus)
         (cl-assert (not dsh-bench--display-changed))
         (cl-assert (>= (length dsh-bench--frames) 2))
         (with-current-buffer dsh-bench--chat (dsh-emacs--ml-busy-clear))
         (let ((env `((emacs . ,emacs-version) (system . ,system-configuration)
                      (gui . ,(symbol-name window-system))
                      (focus . ,(symbol-name (frame-focus-state dsh-bench--frame)))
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
