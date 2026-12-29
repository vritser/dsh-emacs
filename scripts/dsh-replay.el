;;; dsh-replay.el --- Offline benchmark worker -*- lexical-binding: t; -*-
;; Package-Requires: ((emacs "28.1"))

;; Run by dsh-benchmark.el with exactly one source tree on load-path.
(require 'dsh-emacs)
(require 'json)

(defun dsh-bench--measure (run)
  "Measure synchronous RUN including any collections during replay."
  (garbage-collect)
  (let ((collections gcs-done)
        (gc gc-elapsed)
        (conses (car (memory-use-counts)))
        (cpu (get-internal-run-time))
        (start (current-time)))
    (funcall run)
    (let ((elapsed (float-time (time-since start)))
          (runtime (float-time (time-subtract (get-internal-run-time) cpu))))
      `((ms . ,(* 1000 elapsed))
        (cpu-ms . ,(* 1000 runtime))
        (conses . ,(- (car (memory-use-counts)) conses))
        (gcs . ,(- gcs-done collections))
        (gc-ms . ,(* 1000 (- gc-elapsed gc)))))))

(defun dsh-bench--projection (hidden)
  "Send ten pressure updates with a HIDDEN session list or no list."
  (with-temp-buffer
    (setq major-mode 'dsh-emacs-session-mode)
    (let* ((dsh-emacs--sessions-buffer (and hidden (buffer-name)))
           (dsh-emacs--connection-session-status 'ready)
           (dsh-emacs--chat-buffers (make-hash-table :test #'equal))
           (dsh-emacs--sessions
            (cl-loop for i below 500 collect
                     (dsh-protocol-session--from-alist
                      `((sessionId . ,(format "s%d" i))
                        (updatedAt . ,(+ 100 i))
                        (projections (values (title . ,(format "Row %d" i))))))))
           (frames
            (cl-loop for i from 1 to 10 collect
                     `((type . "projection") (sessionId . "s0")
                       (changes . [((key . "contextPressure")
                                    (val (pressureTokens . ,i)
                                         (contextWindow . 100)))]))))
           (burst (lambda ()
                    (dolist (frame frames)
                      (dsh-emacs-events--host-item nil frame))))
           (render (symbol-function 'dsh-emacs-session--render))
           (renders 0)
           result)
      (when hidden (dsh-emacs-session--render))
      (let ((before (buffer-string)))
        (with-temp-buffer
          (dsh-emacs-mode)
          (puthash "s0" (current-buffer) dsh-emacs--chat-buffers)
          (setq result (dsh-bench--measure burst))
          (cl-assert (equal 10 dsh-emacs--modeline-context-pressure))
          ;; Keep call counting outside the timed burst.
          (cl-letf (((symbol-function 'dsh-emacs-session--render)
                     (lambda () (cl-incf renders) (funcall render))))
            (funcall burst))
          (remhash "s0" dsh-emacs--chat-buffers))
        (cl-assert (equal before (buffer-string))))
      ;; A plain buffer switch must reveal changes received while hidden.
      (when hidden
        (dsh-emacs-events--host-item
         nil '((type . "projection") (sessionId . "s0")
               (changes . [((key . "title") (val . "Updated title"))])))
        (save-window-excursion
          (set-window-buffer (selected-window) (current-buffer))
          (run-hook-with-args 'pre-redisplay-functions (selected-window))
          (cl-assert (string-match-p "Updated title" (buffer-string)))))
      (cons (cons 'renders renders) result))))

(defun dsh-bench--frame (index text &optional padding)
  "Encode one unmasked server frame carrying INDEX and TEXT plus PADDING."
  (let* ((json (dsh-protocol-write-json
                `((streamId . "f") (type . "item")
                  (value (type . "assistant-stream")
                         (frame (type . "chunk") (attemptId . "a")
                                (revision . ,(+ 2 index)) (index . ,index)
                                (chunk (type . "text-delta")
                                       (index . 0) (text . ,text))))
                  ,@(when padding `((padding . ,padding))))))
         (bytes (if (multibyte-string-p json)
                    (encode-coding-string json 'utf-8)
                  json))
         (n (length bytes)))
    ;; These fixtures are always larger than a short frame.
    (cl-assert (>= n 126))
    (concat (if (< n 65536)
                (unibyte-string 129 126 (ash n -8) (logand n 255))
              (unibyte-string 129 127 0 0 0 0 0 (ash n -16)
                              (logand (ash n -8) 255) (logand n 255)))
            bytes)))

(defun dsh-bench--socket (reads)
  "Replay READS through the chat filter and drain each burst synchronously.
Count read pauses and bursts that still need a text flush.  Run callbacks
immediately so wall time covers work without simulated network sleeps."
  (let ((chat (current-buffer))
        (socket (generate-new-buffer " *dsh-replay*"))
        (pauses 0) (deferred 0) proc result)
    (unwind-protect
        (progn
          (setq proc (make-pipe-process :name "dsh-replay" :buffer socket
                                        :filter #'dsh-emacs-events--filter
                                        :noquery t))
          (setq-local dsh-emacs--event-process proc)
          (process-put proc 'dsh-server-owner (dsh-emacs--server-capture-owner))
          (process-put proc 'dsh-emacs-chat-buffer chat)
          (process-put proc 'dsh-emacs-event-ready t)
          (process-put proc 'dsh-emacs-follow-stream-id "f")
          (dsh-emacs-events--assistant-stream-frame
           chat '((type . "start") (attemptId . "a") (revision . 1)
                  (turn . 1) (step . 1)))
          (setq result
                (dsh-bench--measure
                 (lambda ()
                   (dolist (bytes reads)
                     (funcall (process-filter proc) proc bytes)
                     ;; Only a partial frame can legitimately skip pacing.
                     (if-let* ((timer (process-get
                                       proc 'dsh-emacs-event-read-timer)))
                         (progn
                           (cl-assert (and (memq timer timer-list)
                                           (eq t (process-filter proc))))
                           (cl-incf pauses)
                           (dsh-emacs-events--resume-reads proc))
                       (unless (process-get proc 'dsh-emacs-event-input-head)
                         (error "Complete read lost its resume timer")))
                     ;; At most five complete messages per read.
                     (cl-loop repeat 5
                              while (process-get
                                     proc 'dsh-emacs-event-dispatch-timer)
                              do (dsh-emacs-events--resume-dispatch proc))
                     (when (plist-get dsh-emacs--streaming-assistant :pending)
                       (unless (memq (plist-get dsh-emacs--streaming-assistant
                                                :timer)
                                     timer-list)
                         (error "Pending text lost its flush timer"))
                       (cl-incf deferred)
                       (dsh-emacs-render--flush-stream)))
                   (dsh-emacs-render--flush-stream chat t))))
          (cl-assert (process-live-p proc))
          (cl-assert (eq (process-filter proc) #'dsh-emacs-events--filter))
          (cl-assert (equal "" (process-get proc 'dsh-emacs-event-input)))
          (dolist (key '(dsh-emacs-event-messages dsh-emacs-event-input-head
                         dsh-emacs-event-fragment dsh-emacs-event-read-timer
                         dsh-emacs-event-dispatch-timer))
            (cl-assert (null (process-get proc key))))
          `((pauses . ,pauses) (deferred . ,deferred) ,@result))
      (setq dsh-emacs--event-process nil)
      (when proc
        (dsh-emacs-events--cancel-read-timer proc)
        (dsh-emacs-events--cancel-dispatch proc)
        (delete-process proc))
      (kill-buffer socket))))

(defun dsh-bench--packed (parts)
  "Replay PARTS as one packed record, including deferred Markdown work."
  (let* ((n (length parts))
         (snapshot
          `((type . "snapshot") (cursor . 42) (records . [])
            (assistantStream
             (revision . ,(1+ n))
             (activeAttempt
              (attemptId . "a") (startedAfterSeq . 40)
              (turn . 1) (step . 1) (nextIndex . ,n)
              (stream . [((type . "text-chunks") (index . 0)
                          (time0 . 2) (dt . ,(make-vector (1- n) 1))
                          (texts . ,(vconcat parts)))]))))))
    (dsh-bench--measure
     (lambda ()
       (dsh-emacs-events--follow-snapshot (current-buffer) snapshot)
       (dsh-emacs-render--flush-stream (current-buffer) t)
       (when dsh-emacs--markdown-pending
         (dsh-emacs-render--run-markdown (current-buffer)))))))

(defun dsh-bench--text (scenario)
  "Replay SCENARIO in a fresh chat and check the complete published reply."
  (with-temp-buffer
    (dsh-emacs-mode)
    (setq-local dsh-emacs--buffer-session "offline")
    (setq-local dsh-emacs--history-earliest-seq 1)
    (setq-local dsh-emacs--anchor-seq 42)
    (goto-char dsh-emacs--input-marker)
    (insert "draft")
    (let* ((parts (pcase scenario
                    ('snapshot (cl-loop for i below 5000 collect
                                        (format "%02d" (% i 97))))
                    ('split '("one large frame"))
                    ('stream (cl-loop for i below 240 collect
                                      (format "文本 %03d text\n" i)))))
           (n (length parts))
           (result
            (pcase scenario
              ('snapshot (dsh-bench--packed parts))
              ('split
               (let* ((padding (make-string 524288 ?z))
                      (frame (dsh-bench--frame 0 (car parts) padding)))
                 (dsh-bench--socket
                  (cl-loop for i from 0 below (length frame) by 65536
                           for end = (min (length frame) (+ i 65536))
                           collect (substring frame i end)))))
              ('stream
               (let ((frames (cl-loop for text in parts for i from 0
                                      collect (dsh-bench--frame i text))))
                 (dsh-bench--socket
                  (cl-loop while frames collect
                           (cl-loop repeat 5 concat (pop frames))))))))
           (state dsh-emacs--streaming-assistant))
      (cl-assert (equal (apply #'concat parts)
                        (buffer-substring-no-properties
                         (plist-get state :start) (plist-get state :end))))
      (cl-assert (equal "draft" (buffer-substring-no-properties
                                 dsh-emacs--input-marker (dsh-emacs--input-end))))
      (cl-assert (equal n (plist-get dsh-emacs--assistant-stream-attempt
                                     :next-index)))
      (cl-assert (equal (1+ n) dsh-emacs--assistant-stream-revision))
      (cl-assert (equal 42 dsh-emacs--anchor-seq))
      (cl-assert (not (or (plist-get state :pending) (plist-get state :timer)
                          dsh-emacs--markdown-pending dsh-emacs--markdown-timer)))
      result)))

(defun dsh-bench-replay ()
  "Print one checked offline replay for the benchmark driver."
  ;; Pay for lazy context/modeline loading before timing the small control.
  (dsh-bench--projection nil)
  (princ
   (json-encode
    `((environment (emacs . ,emacs-version)
                   (system . ,system-configuration)
                   (gc-threshold . ,gc-cons-threshold)
                   (gc-percentage . ,gc-cons-percentage)
                   (motion-line . ,(or (symbol-file 'motion-line-play 'defun)
                                       "absent"))
                   (json . ,(if dsh-protocol--native-json-p "native" "lisp")))
      (control . ,(dsh-bench--projection nil))
      (hidden . ,(dsh-bench--projection t))
      (snapshot . ,(dsh-bench--text 'snapshot))
      (split . ,(dsh-bench--text 'split))
      (stream . ,(dsh-bench--text 'stream))))))

(provide 'dsh-replay)
;;; dsh-replay.el ends here
