;;; dsh-emacs-events.el --- dsh WebSocket event stream -*- lexical-binding: t; no-native-compile: t -*-

;; Copyright (C) 2026 vritser
;; Version: 0.9.1
;; Package-Requires: ((emacs "28.1"))
;; License: GPL-3.0-or-later

;;; Commentary:
;;
;; dsh Web multiplexes all logical Remote streams over one long-lived
;; WebSocket, `/api/remote.mux'.  A chat buffer opens a `session/follow'
;; stream whose snapshot seeds the transcript and whose `event' items
;; render live; a client-wide core connection opens
;; `session/control', `workspace/follow', `sessionStatus/follow' and `$events'.
;; This module implements the small RFC 6455 client for those endpoints
;; on top of `open-network-stream', then routes each decoded frame:
;; follow items to the chat renderer, control/workspace frames to the
;; shared caches, and `$events' frames to session-list updates plus the
;; question / approval waterfalls (answered via `$events/result', see
;; `dsh-emacs--question-requested' / `dsh-emacs--approval-requested' in
;; dsh-emacs-interaction.el).

;;; Code:

(require 'cl-lib)
(require 'url-parse)
(require 'xref)
(require 'dsh-emacs-protocol)
(require 'dsh-emacs-directory)
(require 'dsh-emacs-server)
(require 'dsh-emacs-subagent)
(require 'dsh-emacs-interaction)

(defvar-local dsh-emacs--event-process nil)
(defvar-local dsh-emacs--event-ready nil)
(defvar-local dsh-emacs--event-reconnect-timer nil)
(defvar-local dsh-emacs--event-connect-timer nil)

;; Last accepted process-local revision; dense within an Agent lifecycle.
;; A new lifecycle may send start/revision=1 on the same follow connection.
(defvar-local dsh-emacs--assistant-stream-revision nil)

;; Active attempt's :id, shared TURN/STEP :key, and dense :next-index.
;; Chunk block indices are unrelated to this frame counter.
(defvar-local dsh-emacs--assistant-stream-attempt nil)

(defvar dsh-emacs-events--snapshot-model-slots nil
  "Dynamic stack of (SESSION-ID . SELECTION) slots for active snapshots.
Core model updates delivered while history yields fill matching slots;
the late snapshot projections must not replace those newer live values.")

(defvar dsh-emacs-events--snapshot-team-slots nil
  "Dynamic stack of (SESSION-ID . PROJECTION) slots for active snapshots.
Live Agent Team updates delivered while history yields fill matching slots,
including an explicit nil clear; the late snapshot projections must not
replace those newer live values.")

(defconst dsh-emacs-events--snapshot-team-unset (make-symbol "team-snapshot-unset")
  "Sentinel for an Agent Team snapshot slot that saw no live update.
An explicit nil clear is a real update, so it must differ from this value.")

;; Last wall-clock time (float-time) at which the stream delivered an event,
;; and watchdog bookkeeping for confirming the stream stays healthy mid-turn.
(defvar-local dsh-emacs--ws-last-event-time nil)
(defvar-local dsh-emacs--ws-last-probe-time nil)
(defvar-local dsh-emacs--ws-probe-inflight nil)
(defvar-local dsh-emacs--ws-watchdog-timer nil)

(defun dsh-emacs-events--stream-id ()
  "Return a fresh client stream id for a `/api/remote.mux' logical stream."
  (format "emacs-%d-%d" (random 999999) (truncate (float-time))))

;; A client-wide core `/api/remote.mux' connection carries the event,
;; control, reading and workspace streams.  It is not scoped
;; to one buffer.  The session list, live chats and interactions awaiting a
;; decision all retain it until the last owner goes away (see
;; `dsh-emacs-events--host-maybe-disconnect').  Workspace/session/archive
;; changes refresh the caches and the list in place, and a chat opened
;; without the list still receives queue projections and question/approval
;; waterfalls.
;; Client-wide state.  These stay plain `defvar': `defvar-local' would give
;; every chat its own connection, and the handshake's ownership check would
;; then miss the socket it is completing (no `$events' after a reload).
(defvar dsh-emacs-events--host-process nil
  "Live client-wide core-stream network process, or nil.")
(defvar dsh-emacs-events--host-ready nil
  "Non-nil once the core-stream handshake completed.")
(defvar dsh-emacs-events--host-reconnect-timer nil
  "Timer scheduling a core-stream reconnect after a drop.")
(defvar dsh-emacs-events--host-health-timer nil
  "Timer checking that the core socket completes its WebSocket handshake.")

(defvar dsh-emacs-events--client-id nil
  "clientId of the current `$events' generation (from its `ready' frame).
Answers to waterfalls must carry this id; each core reconnect yields a new
generation and a new clientId.")

;; Refresh in-flight protection (mirrors dsh web's `refreshFrames'): a
;; `session/list' response is a snapshot at request time.
;; When the response is in flight, core/mux frames may already have advanced
;; the caches to a newer state (another client reordered/renamed/archived… );
;; blindly replacing the caches with the snapshot would roll them back.  The
;; frames arriving during the refresh are recorded here and replayed over the
;; snapshot when the last in-flight refresh completes.
(defvar dsh-emacs--host-refresh-depth 0
  "Nested refresh span count; frames are only recorded while > 0.")
(defvar dsh-emacs--host-refresh-frames nil
  "Frames (in arrival order) received while a refresh was in flight.")

(defvar dsh-emacs-events--defer-host-repaint nil
  "Batch state for session-list updates, nil outside a batch.
Start a projection at `collect', accumulate affected session IDs, or
use t when the batch requires a full repaint.")

(defconst dsh-emacs-events--host-repaint-interval 0.05
  "Seconds grouped activity/status repaints are coalesced into one paint.
The first repaint in a quiet period is immediate; later requests within
this window after it finishes collapse into one trailing timer repaint.")

(defvar dsh-emacs-events--host-repaint-timer nil
  "Pending trailing timer for a coalesced session-list repaint, or nil.")

(defvar dsh-emacs-events--host-repaint-pending-buffer nil
  "Session-list buffer awaiting a coalesced trailing repaint, or nil.")

(defvar dsh-emacs-events--host-repaint-pending-ids nil
  "Session IDs to repaint when the pending timer fires, nil for a full list.")

(defvar dsh-emacs-events--host-repaint-last nil
  "Time the last coalescible repaint finished, or nil when reset.")

;; `:nowait' network process filters installed as native-compiled subrs are
;; never invoked (repeatedly) on some Emacs builds: the socket is read once
;; at most, then Emacs stops dispatching to the subr while HTTP/url-retrieve
;; keeps working.  Install BYTECODE delegates instead — the symbolic
;; `defun's stay native-compilable, but the process callbacks assigned below
;; are plain closures, which every build delivers events to reliably.
(defvar dsh-emacs-events--filter-fn
  (lambda (process string)
    (dsh-emacs-events--filter process string))
  "Bytecode alias of `dsh-emacs-events--filter', for `set-process-filter'.")

(defvar dsh-emacs-events--sentinel-fn
  (lambda (process event)
    (dsh-emacs-events--sentinel process event))
  "Bytecode alias of `dsh-emacs-events--sentinel', for `set-process-sentinel'.")

(defvar dsh-emacs--chat-buffers)
(defvar dsh-emacs--sessions-buffer)
(defvar dsh-emacs--input-history-by-session)
;; Owned by dsh-emacs-render.el (`defvar-local', default 0); the dispatch
;; seq gate reads it without loading order guarantees.
(defvar dsh-emacs--anchor-seq)
(defvar dsh-emacs--history-earliest-seq)
(defvar dsh-emacs-base-url)
(defvar dsh-emacs--buffer-subagent)
(defvar dsh-emacs--subagent-departure)
;; Owned by dsh-emacs-interaction.el (`defvar-local'); projection consumers
;; and the late-answer command share it with the result renderer.
(defvar dsh-emacs--session-questions)
(defvar dsh-emacs--question-queue)
(defvar dsh-emacs--modeline-run-start)
(defvar dsh-emacs-history-window)
(declare-function dsh-emacs-history--start-load "dsh-emacs-history"
                  (count &optional visit))
(declare-function dsh-emacs--approval-find "dsh-emacs-interaction" (event-id))
(declare-function dsh-emacs--question-find "dsh-emacs-interaction" (event-id))
(declare-function dsh-emacs--question-restore "dsh-emacs-interaction" (session-id))
(declare-function dsh-emacs--refresh-continuation "dsh-emacs" (&optional update))
(declare-function dsh-emacs--seed-input-history "dsh-emacs-input" (events session-id &optional older))
(declare-function dsh-emacs--chat-buffer-sync "dsh-emacs" (session-id))
(declare-function dsh-emacs--chat-buffer-model-sync "dsh-emacs"
                  (session-id buf &optional selection))
(declare-function dsh-emacs-session--render "dsh-emacs-session" (&optional window))
(declare-function dsh-emacs-session--refresh-rows "dsh-emacs-session" (ids))
(declare-function dsh-emacs-modeline-set-context-snapshot "dsh-emacs-modeline" (pressure window))
(declare-function dsh-emacs-modeline-set-permission "dsh-emacs-modeline" (permission))
(declare-function dsh-emacs-queue-apply "dsh-emacs-queue" (chat process items))
(defvar dsh-emacs--queue-process)
(declare-function dsh-emacs-composer-set-goal "dsh-emacs-composer" (goal))
(declare-function dsh-emacs-jobs-reopen "dsh-emacs-jobs" (chat))
(declare-function dsh-emacs-team-apply "dsh-emacs-team" (projection))

;; Defined in dsh-emacs-modeline.el, which loads after this module.  Referenced
;; at runtime from teardown only.
(declare-function dsh-emacs--ml-busy-clear "dsh-emacs-modeline" ())
(declare-function dsh-emacs--ml-busy-set "dsh-emacs-modeline" (flag))
(declare-function dsh-emacs-modeline-reset-execution
                  "dsh-emacs-modeline" (&optional events))
(declare-function dsh-emacs-modeline-set-plan "dsh-emacs-modeline" (plan))
(declare-function dsh-emacs-render--flush-stream "dsh-emacs-render"
                  (&optional buffer final))
(declare-function dsh-emacs-render--discard-stream "dsh-emacs-render"
                  (&optional key))
;; Runtime dependencies defined in dsh-emacs-render.el.
(declare-function dsh-emacs-render-history-events "dsh-emacs-render"
                  (events &optional before-seq))
(declare-function dsh-emacs-render--note-history-window "dsh-emacs-render" (entries has-more))
(declare-function dsh-emacs-render-session-error "dsh-emacs-render" (text))
(declare-function dsh-emacs-render-event "dsh-emacs-render"
                  (event &optional references))
(declare-function dsh-emacs-render-assistant-chunk "dsh-emacs-render" (chunk))
(declare-function dsh-emacs-render--follow-stream "dsh-emacs-render" (&optional windows))

(defun dsh-emacs-events--chat (process)
  "Return the chat buffer attached to PROCESS."
  (process-get process 'dsh-emacs-chat-buffer))

(defun dsh-emacs-events--process-owner-current-p (process)
  "Whether PROCESS belongs to the active server generation and endpoint."
  (let ((owner (and (processp process) (process-get process 'dsh-server-owner))))
    (and owner (dsh-emacs--server-current-p (car owner) (cdr owner)))))

(defun dsh-emacs-events--process-current-p (process)
  "Whether PROCESS is unretired and still belongs to the active server."
  (and (processp process)
       (not (process-get process 'dsh-emacs-event-retired))
       (dsh-emacs-events--process-owner-current-p process)))

(defun dsh-emacs-events--write-error-p (err)
  "Whether ERR is a socket write that found the peer gone.
`process-live-p' can stay true until the sentinel observes the reset;
the failed write is the first evidence that the stream is lost."
  (let ((text (error-message-string err)))
    (or (string-prefix-p "Writing to process" text)
        (string-match-p "no longer connected to pipe" text)
        (string-match-p "\\`Process .* not running" text))))

(defun dsh-emacs-events--socket-loss-p (process err)
  "Whether ERR on an unretired PROCESS is socket loss rather than a bug.
Once `dsh-emacs-event-retired' is set, any error escaping teardown is a
stream cleanup failure and must surface instead of being swallowed."
  (and (processp process)
       (not (process-get process 'dsh-emacs-event-retired))
       (or (not (process-live-p process))
           (dsh-emacs-events--write-error-p err))))

(defun dsh-emacs-events--send (process bytes)
  "Write BYTES to a current, live event PROCESS; return non-nil if sent.
A peer reset can surface here before the sentinel runs; retire the socket
through `dsh-emacs-events--lost' instead of surfacing a write error."
  (when (and (process-live-p process)
             (dsh-emacs-events--process-current-p process))
    (condition-case err
        (progn
          (process-send-string process bytes)
          t)
      (error
       (if (dsh-emacs-events--socket-loss-p process err)
           (progn
             (dsh-emacs-events--lost process)
             nil)
         (signal (car err) (cdr err)))))))

(defun dsh-emacs-events--send-handshake (process)
  "Send the WebSocket upgrade request for PROCESS.
Every logical Remote stream is multiplexed over one `/api/remote.mux'
socket.  The caller opens a chat's `session/follow' or the core streams
right after the handshake."
  (let* ((dsh-emacs--server-work-owner (process-get process 'dsh-server-owner))
         (_owner (dsh-emacs--server-capture-owner))
         (url (url-generic-parse-url dsh-emacs-base-url))
         (host (url-host url))
         (default-port (if (equal (url-type url) "https") 443 80))
         (port (or (url-port url) default-port))
         (host-header (if (= port default-port) host
                        (format "%s:%s" host port)))
         (seed (format "%s-%s-%s" (float-time) (random) (emacs-pid)))
         (key (base64-encode-string
               (substring (secure-hash 'sha1 seed nil nil t) 0 16) t))
         (path "/api/remote.mux")
         (origin (format "%s://%s" (url-type url) host-header)))
    (let* ((headers (dsh-emacs--server-auth-header t))
           (request (concat
                     (format "GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\nOrigin: %s\r\n"
                             path host-header key origin)
                     (mapconcat (lambda (header)
                                  (format "%s: %s\r\n"
                                          (car header) (cdr header)))
                                headers "")
                     "\r\n")))
      (dsh-emacs--server-capture-owner)
      (dsh-emacs-events--send process request))))

(defun dsh-emacs-events--random-mask ()
  "Return four random bytes as a unibyte string."
  (apply #'unibyte-string
         (cl-loop repeat 4 collect (random 256))))

(defun dsh-emacs-events--frame (opcode payload)
  "Encode client WebSocket PAYLOAD with OPCODE."
  (let* ((payload (or payload ""))
         (payload (if (multibyte-string-p payload)
                      (string-to-unibyte (encode-coding-string payload 'utf-8))
                    payload))
         (length (length payload))
         (mask (dsh-emacs-events--random-mask))
         (header (cond
                  ((< length 126)
                   (unibyte-string 129 (logior 128 length)))
                  ((< length 65536)
                   (concat (unibyte-string 129 254)
                           (unibyte-string (logand (ash length -8) 255)
                                           (logand length 255))))
                  (t
                   (concat (unibyte-string 129 255)
                           (apply #'unibyte-string
                                  (cl-loop for shift from 56 downto 0 by 8
                                           collect (logand (ash length (- shift))
                                                           255)))))))
         ;; Replace the FIN/opcode byte after building the generic text header.
         (header (concat (unibyte-string (logior 128 opcode))
                         (substring header 1)))
         (masked (copy-sequence payload)))
    (dotimes (i length)
      (aset masked i
            (logxor (aref masked i) (aref mask (mod i 4)))))
    (concat header mask masked)))

(defun dsh-emacs-events--send-pong (process payload)
  "Reply to a WebSocket ping PAYLOAD on PROCESS."
  (dsh-emacs-events--send process (dsh-emacs-events--frame 10 payload)))

(cl-defun dsh-emacs-events--read-frame (input &optional (start 0))
  "Read INPUT at START; return (OPCODE FIN PAYLOAD NEXT), or nil.
NEXT is the byte offset following this frame; INPUT is never copied as a tail."
  (let ((length (length input)))
    (when (>= (- length start) 2)
      (let* ((first (aref input start))
             (second (aref input (1+ start)))
             (fin (/= 0 (logand first 128)))
             (opcode (logand first 15))
             (masked (/= 0 (logand second 128)))
             (size (logand second 127))
             (offset (+ start 2)))
        (cond
         ((= size 126)
          (when (< length (+ offset 2)) (cl-return-from dsh-emacs-events--read-frame nil))
          (setq size (+ (ash (aref input offset) 8)
                        (aref input (1+ offset)))
                offset (+ offset 2)))
         ((= size 127)
          (when (< length (+ offset 8)) (cl-return-from dsh-emacs-events--read-frame nil))
          (setq size 0)
          (dotimes (i 8)
            (setq size (+ (ash size 8) (aref input (+ offset i)))))
          (setq offset (+ offset 8))))
        (let ((mask (when masked
                      (when (< length (+ offset 4))
                        (cl-return-from dsh-emacs-events--read-frame nil))
                      (prog1 (substring input offset (+ offset 4))
                        (setq offset (+ offset 4))))))
          (when (< length (+ offset size))
            (cl-return-from dsh-emacs-events--read-frame nil))
          (let ((payload (substring input offset (+ offset size))))
            (when mask
              (dotimes (i size)
                (aset payload i
                      (logxor (aref payload i) (aref mask (mod i 4))))))
            (list opcode fin payload (+ offset size))))))))

(defun dsh-emacs-events--apply-title (_chat session-id title)
  "Apply a live `session/title' event: update the session cache, the chat\n buffer name (when SESSION-ID is the buffer's session) and the session list\n row, without touching the transcript."
  (when (and session-id title (not (string-empty-p title))
             (listp dsh-emacs--sessions))
    ;; Refresh the cached session row so the session list and any future
    ;; buffer-name computation see the new title.  The summary title lives in
    ;; `projections.values.title' (dsh web convention); a real title also
    ;; clears the placeholder `blank' flag, or `display-title' would keep
    ;; showing "New Session" on top of it.
    (let* ((item (dsh-emacs--chat-session-item session-id))
           (blank (and item (dsh-protocol-session-blank item))))
      (when item
        (setf (dsh-protocol-session-title-value item) title
              (dsh-protocol-session-blank item) nil))
      ;; A first title can reveal a previously hidden row and change Recents.
      (dsh-emacs-events--host-repaint nil (unless blank (list session-id))))
    ;; The live chat buffer of that session (if any) renames immediately;
    ;; `dsh-emacs--chat-buffer-sync' also refreshes default-directory.
    (when (and (hash-table-p dsh-emacs--chat-buffers)
               (gethash session-id dsh-emacs--chat-buffers))
      (dsh-emacs--chat-buffer-sync session-id))))

(defun dsh-emacs-events--apply-model-projection (session-id selection)
  "Apply decoded last-used SELECTION to SESSION-ID's cache and live chat.
Record the update even before its row exists, so a pending list refresh
can replay it after installing its older snapshot."
  (when selection
    (when-let* ((item (dsh-emacs--chat-session-item session-id)))
      (setf (dsh-protocol-session-model-selection item) selection))
    (when-let* ((chat (dsh-emacs-events--chat-buffer session-id)))
      (dsh-emacs--chat-buffer-model-sync session-id chat selection))
    (dsh-emacs-events--host-frame-record
     (list :apply-model-selection session-id selection))
    (dsh-emacs-events--host-repaint nil (list session-id))))

(defun dsh-emacs--events-apply-context-projection (session-id value)
  "Update SESSION-ID's mode-line ctx% from context projection VALUE.
VALUE is a `dsh-protocol-context-pressure' or a wire alist.  Only the
session's live chat buffer is touched; the snapshot setter lands usage and
window together.  Live projections prefer a positive projected estimate
over raw pressure once the raw sample is trusted.

The whole pair is trusted only while the RAW usage sample is positive: a
provider-rejected run (quota/rate) reports usage 0/0 and the last-wins
sample collapses to 0; the projected estimate — raw pressure plus surface
movement — then just tracks the surface's later
growth (a small lying value after the user submits again).  While the
sample stays 0 the previous snapshot is kept; the next real usage sample
lands the genuine pair."
  (when (hash-table-p dsh-emacs--chat-buffers)
    (pcase-let* (((cl-struct dsh-protocol-context-pressure
                            pressure projected window)
                 (dsh-protocol--struct
                  #'dsh-protocol-context-pressure-p
                  #'dsh-protocol-context-pressure--from-alist value))
                (used (and (numberp pressure) (> pressure 0)
                           (or (and (numberp projected) (> projected 0)
                                    projected)
                               pressure)))
                (buf (gethash session-id dsh-emacs--chat-buffers)))
      (when (and used window (> window 0) (buffer-live-p buf))
        (with-current-buffer buf
          (dsh-emacs-modeline-set-context-snapshot used window))))))

(defun dsh-emacs--events-apply-permission-projection (session-id current)
  "Update SESSION-ID's permission segment from decoded preset CURRENT.
The protocol decoder supplies a preset name, including `auto', `custom'
and host-defined names.  Empty or absent values leave the segment as it
was.  The selectable catalog is independent of this current value.
Only the session's live chat buffer is touched."
  (when-let* (((and current (hash-table-p dsh-emacs--chat-buffers)))
              (buf (gethash session-id dsh-emacs--chat-buffers))
              ((buffer-live-p buf)))
    (with-current-buffer buf
      (dsh-emacs-modeline-set-permission current))))

(defun dsh-emacs-events--dispatch-event (chat event)
  "Dispatch EVENT received for CHAT, respecting seq and optimistic input.
The seq gate is the dedup line: a `session/follow' reconnect re-seeds the
transcript with a fresh snapshot (see `dsh-emacs-events--dispatch-json'),
whose records carry their ORIGINAL seq — and that includes MID-SESSION
reconnects, not just the initial open.  `dsh-emacs--anchor-seq' tracks the
newest event this buffer has rendered or consumed, so a replayed record —
already on screen — must be dropped: without the gate a reconnect painted
the whole transcript a second time (doubled user messages and assistant
replies, interleaved by the second pass).  Events that arrived while the
socket was down carry seq > anchor and render here as the catch-up, exactly
like the follow snapshot's reseed is anchor-gated."
  (when (and (buffer-live-p chat) (listp event))
    (with-current-buffer chat
      (let ((seq (dsh-protocol-event-sequence--from-alist event)))
        (when (or (not (integerp seq))
                  (> seq (or dsh-emacs--anchor-seq 0)))
          (dsh-emacs-render-event event)
          ;; Chunks capture followers before the edit and follow on first
          ;; paint or flush.  Queued deltas have no viewport work yet.
          (unless (equal (dsh-protocol-event-kind--from-alist event)
                         "assistant/chunk")
            (dsh-emacs-render--follow-stream)))))
      ;; The stream just delivered (even a replayed frame): note it for
      ;; the stall watchdog.
      (setq dsh-emacs--ws-last-event-time (float-time))))

(defun dsh-emacs-events--dispatch-json (process json)
  "Route one decoded WebSocket text message from PROCESS.
A process flagged `dsh-emacs-host-stream' (the core connection) routes to
`dsh-emacs-events--host-dispatch'.  Otherwise the message belongs to one of
the chat connection's logical `/api/remote.mux' streams: `session/follow'
(see `dsh-emacs-events--dispatch-follow') or any stream a feature module
opened through `dsh-emacs-events-open-stream' (e.g. the `job' namespace
streams), each routed by its own `streamId' to the handler registered for
it.  A message without a `streamId' is not a frame the protocol sends and
is dropped."
  (condition-case err
      (if (and (processp process)
               (process-get process 'dsh-emacs-host-stream))
          (dsh-emacs-events--host-dispatch process json)
        (let ((frame (dsh-protocol-mux-frame--from-alist
                      (dsh-protocol-read-json json))))
          (when (dsh-protocol-mux-frame-stream-id frame)
            (dsh-emacs-events--dispatch-stream process frame))))
    (error
     (if (dsh-emacs-events--socket-loss-p process err)
         (dsh-emacs-events--lost process)
       (message "dsh event decode error: %S" err)))))

(defun dsh-emacs-events--dispatch-stream (process frame)
  "Route a decoded follow or feature stream FRAME on PROCESS."
  (let ((stream-id (dsh-protocol-mux-frame-stream-id frame))
        (type (dsh-protocol-mux-frame-type frame)))
    (if (equal stream-id (process-get process 'dsh-emacs-follow-stream-id))
        (dsh-emacs-events--dispatch-follow process frame)
      (let* ((handlers (process-get process 'dsh-emacs-stream-handlers))
             (entry (assoc stream-id handlers))
             (handler (cddr entry)))
        (when (functionp handler)
          (pcase type
            ("item" (funcall handler (dsh-protocol-mux-frame-value frame)))
            ((and "error" (guard (not (process-get process 'dsh-emacs-host-stream))))
             (message "dsh %s stream error: %S" (car entry)
                      (dsh-protocol-mux-frame-error frame)))
            ((or "error" "end")
             ;; The peer already closed this stream.  Drop its registration
             ;; before invoking the handler, without sending a cancel back.
             (process-put process 'dsh-emacs-stream-handlers (delq entry handlers))
             (if (equal type "error")
                 (funcall handler nil (dsh-protocol-mux-frame-error frame))
               (funcall handler nil)))))))))

(defun dsh-emacs-events-open-stream (process endpoint args name handler)
  "Open a logical Remote stream ENDPOINT on PROCESS and route it to HANDLER.
ARGS is the content of the wire `args' object (an alist, or nil).  NAME
labels the stream in error messages.  HANDLER is called with each `item'
frame's `value'; on the server's `end' (or on
`dsh-emacs-events-close-stream') it is called once with nil so the owner
can retire its state, and the registration is dropped.
On the core socket a terminal `error' calls HANDLER with nil and the
error payload.  Chat subscriptions report errors and wait for `end'.

Returns the fresh stream id, or nil when PROCESS is not live — a caller
must treat nil as \"could not subscribe\" rather than assume frames will
arrive.  The stream is cancelled automatically when the socket drops,
because the registration lives on the process."
  (when (and (process-live-p process)
             (dsh-emacs-events--process-current-p process))
    (let ((stream-id (dsh-emacs-events--stream-id)))
      (when (dsh-emacs-events--send
             process
             (dsh-emacs-events--frame
              1 (dsh-protocol-mux-open-json stream-id endpoint args)))
        (process-put process 'dsh-emacs-stream-handlers
                     (cons (cons stream-id (cons name handler))
                           (process-get process 'dsh-emacs-stream-handlers)))
        stream-id))))

(defun dsh-emacs-events-close-stream (process stream-id)
  "Cancel STREAM-ID on PROCESS and retire its handler.
Sends the `cancel' uplink (so the host stops producing frames) and calls
the handler once with nil, which is the same signal a server `end' gives.
Safe on an unknown STREAM-ID or a dead PROCESS."
  (when (processp process)
    (let* ((handlers (process-get process 'dsh-emacs-stream-handlers))
           (entry (assoc stream-id handlers))
           (handler (cddr entry)))
      (when entry
        ;; `assq-delete-all' is not reliable here (observed leaving the entry
        ;; in place on Emacs 30), so filter explicitly by the same `equal'
        ;; the lookup above used.
        (process-put process 'dsh-emacs-stream-handlers
                     (cl-remove-if (lambda (e) (equal (car e) stream-id))
                                   handlers)))
      (dsh-emacs-events--send
       process
       (dsh-emacs-events--frame 1 (dsh-protocol-mux-cancel-json stream-id)))
      (when (and entry (functionp handler))
        (funcall handler nil)))))

(defun dsh-emacs-events--close-streams (process)
  "Retire custom streams on PROCESS independently, with one cleanup retry.
Run all handlers even if one fails.  Retain only failures for one retry;
a second failure is reported and quarantined on the dead process so it
cannot prevent transport recovery.  Ignore reentrant close-all requests."
  (when (and (processp process)
             (not (process-get process 'dsh-emacs-event-closing-streams)))
    (process-put process 'dsh-emacs-event-closing-streams t)
    (unwind-protect
        (let (problem)
          (dolist (entry (copy-sequence (process-get process 'dsh-emacs-stream-handlers)))
            (when (memq entry (process-get process 'dsh-emacs-stream-handlers))
              (let ((failed nil)
                    (failures (process-get process 'dsh-emacs-stream-close-failures)))
                (condition-case err
                    (when (functionp (cddr entry)) (funcall (cddr entry) nil))
                  ((error quit)
                   (if (assq entry failures)
                       (progn
                         (process-put process 'dsh-emacs-quarantined-streams
                                      (cons entry (process-get process 'dsh-emacs-quarantined-streams)))
                         (message "dsh: quarantined failing %s stream cleanup: %s"
                                  (cadr entry) (error-message-string err)))
                     (setq failed t problem (or problem err))
                     (process-put process 'dsh-emacs-stream-close-failures
                                  (cons (cons entry t) failures)))))
                (unless failed
                  (process-put process 'dsh-emacs-stream-close-failures
                               (assq-delete-all entry failures))
                  (process-put process 'dsh-emacs-stream-handlers
                               (delq entry (process-get process 'dsh-emacs-stream-handlers)))))))
          (when problem (signal (car problem) (cdr problem))))
      (process-put process 'dsh-emacs-event-closing-streams nil))))

(defun dsh-emacs-events--retire-process (process)
  "Invalidate PROCESS and release its transport resources.
Mark it retired before callbacks or deletion can reenter the event layer.
Release the socket and its private buffer even if a feature's close handler
fails.  Retain unfinished handlers on the process for a cleanup retry."
  (when (processp process)
    (when (process-get process 'dsh-emacs-event-retiring)
      (error "dsh event stream cleanup is already in progress"))
    (process-put process 'dsh-emacs-event-retired t)
    (process-put process 'dsh-emacs-event-retiring t)
    (unwind-protect
        (progn
          (dsh-emacs-events--cancel-read-timer process)
          (dsh-emacs-events--cancel-dispatch process)
          (dolist (property '(dsh-emacs-event-input dsh-emacs-event-input-head
                                                    dsh-emacs-event-input-tail
                                                    dsh-emacs-event-input-size
                                                    dsh-emacs-event-fragment
                                                    dsh-emacs-event-ready dsh-emacs-follow-stream-id
                                                    dsh-emacs-host-ws-stream-id dsh-emacs-inboxes))
            (process-put process property nil))
          (dsh-emacs-events--close-streams process))
      (process-put process 'dsh-emacs-event-retiring nil)
      (when (process-live-p process) (delete-process process))
      ;; Only chat sockets own private transport buffers.  Neither the
      ;; shared core nor an arbitrary process buffer belongs to this socket.
      (when-let* ((buffer (process-get process 'dsh-emacs-event-buffer))
                  ((buffer-live-p buffer)))
        (unless (kill-buffer buffer)
          (error "Event buffer refused cleanup: %s" (buffer-name buffer)))))))

(defun dsh-emacs-events--follow-open (process)
  "Send the `session/follow' open frame for PROCESS's chat stream.
The follow endpoint needs the session the chat buffer is attached to
(process property `dsh-emacs-follow-session', set at connect).  No-op for
connections without a session (see `dsh-emacs-events--host-open').

`assistantStream: true' opts into the process-local `assistant-stream'
frames (dsh 0.1.5).  They are the only incremental text source left:
`assistant/chunk' is no longer a durable Session event, so without the
opt-in a reply would appear only once its `assistant/message' settles.
The opening snapshot replaces the local revision and attempt baseline."
  (let ((session-id (process-get process 'dsh-emacs-follow-session)))
    (if (not session-id)
        t
      (when (and (process-live-p process)
                 (dsh-emacs-events--process-current-p process))
        (let* ((stream-id (or (process-get process 'dsh-emacs-follow-stream-id)
                              (let ((id (dsh-emacs-events--stream-id)))
                                (process-put process 'dsh-emacs-follow-stream-id id)
                                id)))
               (chat (dsh-emacs-events--chat process))
               (json (dsh-protocol-mux-open-json
                      stream-id "session/follow"
                      (dsh-protocol-session-follow-request
                       session-id (process-get process 'dsh-emacs-follow-address)
                       (bound-and-true-p dsh-emacs-history-window) 1))))
          (when (buffer-live-p chat)
            (with-current-buffer chat
              (setq dsh-emacs--assistant-stream-revision nil
                    dsh-emacs--assistant-stream-attempt nil)))
          (dsh-emacs-events--send process (dsh-emacs-events--frame 1 json)))))))

(defun dsh-emacs-events--dispatch-follow (process frame)
  "Dispatch one decoded `session/follow' mux FRAME on PROCESS.
Only messages for the stream this connection opened (process property
`dsh-emacs-follow-stream-id') are consumed: `item' frames carry the
snapshot/event values, `error' and `end' close the stream and reconnect."
  (when (equal (dsh-protocol-mux-frame-stream-id frame)
               (process-get process 'dsh-emacs-follow-stream-id))
    (pcase (dsh-protocol-mux-frame-type frame)
      ("item"
       (let ((chat (dsh-emacs-events--chat process)))
         (when (buffer-live-p chat)
           (dsh-emacs-events--follow-item
            chat (dsh-protocol-mux-frame-value frame)))))
      ("error"
       (message "dsh follow stream error: %S"
                (dsh-protocol-mux-frame-error frame))
       (dsh-emacs-events--lost process))
      ("end"
       ;; The server closed the stream: reconnect so a fresh follow
       ;; snapshot reseeds the transcript (the seq anchor dedups).
       (dsh-emacs-events--lost process)))))

(defun dsh-emacs-events--follow-item (chat value)
  "Consume one `session/follow' item VALUE on the stream of CHAT.
`snapshot' frames seed the transcript; `event' frames feed the live
event path; `assistant-stream' frames carry the process-local token
deltas that used to arrive as `assistant/chunk' events.
VALUE may already be a decoded `dsh-protocol-follow-item'."
  (when (buffer-live-p chat)
    (pcase-let* (((cl-struct dsh-protocol-follow-item type payload)
                  (dsh-protocol--struct #'dsh-protocol-follow-item-p
                                        #'dsh-protocol-follow-item--from-alist
                                        value)))
      (pcase type
        ("snapshot" (dsh-emacs-events--follow-snapshot chat payload))
        ("event" (dsh-emacs-events--follow-event chat payload))
        ("assistant-stream"
         (dsh-emacs-events--assistant-stream-frame chat payload))))))

(defun dsh-emacs-events--follow-rebaseline ()
  "Replace this chat's logical follow stream after a presentation gap.
Retire the stream id before reopening so queued frames from the old stream
cannot affect the replacement snapshot. Keep the socket and durable anchor."
  (let ((process dsh-emacs--event-process))
    (when (and (process-live-p process)
               (process-get process 'dsh-emacs-follow-session))
      (let ((old (process-get process 'dsh-emacs-follow-stream-id)))
        (when (or (not old)
                  (dsh-emacs-events--send
                   process (dsh-emacs-events--frame
                            1 (dsh-protocol-mux-cancel-json old))))
          (process-put process 'dsh-emacs-follow-stream-id
                       (dsh-emacs-events--stream-id))
          (dsh-emacs-modeline-reset-execution)
          (dsh-emacs-events--follow-open process))))))

(defun dsh-emacs-events--assistant-stream-render-chunk (chunk)
  "Render a sequence-free CHUNK using the current chat's attempt key."
  (when-let* ((key (plist-get dsh-emacs--assistant-stream-attempt :key))
              ((listp chunk)))
    (dsh-emacs-render-assistant-chunk
     (dsh-protocol-chunk--from-alist chunk key))
    (setq dsh-emacs--ws-last-event-time (float-time))))

(defun dsh-emacs-events--assistant-stream-frame (chat frame)
  "Render one assistant-stream FRAME for CHAT.
FRAME is `start' / `chunk' / `end' (dsh 0.1.5).  Frames are process-local
presentation state, not durable events: they carry no `seq', so they bypass
the seq gate and never advance `dsh-emacs--anchor-seq'. Keep the attempt id,
turn/step and next frame index from start or the opening baseline. A gap
requests a fresh baseline instead of publishing an incomplete body.
FRAME may already be a decoded `dsh-protocol-assistant-frame'."
  (when (buffer-live-p chat)
    (with-current-buffer chat
      (let* ((frame (dsh-protocol--struct
                     #'dsh-protocol-assistant-frame-p
                     #'dsh-protocol-assistant-frame--from-alist frame))
             (type (dsh-protocol-assistant-frame-type frame))
             (revision (dsh-protocol-assistant-frame-revision frame))
             (id (dsh-protocol-assistant-frame-attempt-id frame))
             (attempt dsh-emacs--assistant-stream-attempt))
        ;; An attached Agent can restart its counter without reconnecting.
        ;; Revision 1 is emitted once per Agent lifecycle, so it is a reset
        ;; whenever the watermark has already advanced past it; the attempt
        ;; id cannot stand in for that (ids restart per lifecycle too).
        (when (and (equal type "start") (equal revision 1)
                   (integerp dsh-emacs--assistant-stream-revision)
                   (> dsh-emacs--assistant-stream-revision 1))
          (dsh-emacs-render--discard-stream)
          (setq dsh-emacs--assistant-stream-revision nil
                dsh-emacs--assistant-stream-attempt nil
                attempt nil))
        (when (and (integerp revision)
                   (or (null dsh-emacs--assistant-stream-revision)
                       (> revision dsh-emacs--assistant-stream-revision)))
          (if (or (and dsh-emacs--assistant-stream-revision
                       (/= revision
                           (1+ dsh-emacs--assistant-stream-revision)))
                  (if (equal type "start")
                      (or attempt (not (stringp id))
                          (not (integerp
                                (dsh-protocol-assistant-frame-turn frame)))
                          (not (integerp
                                (dsh-protocol-assistant-frame-step frame))))
                    (or (null attempt)
                        (not (equal id (plist-get attempt :id)))
                        (not (equal (dsh-protocol-assistant-frame-index frame)
                                    (plist-get attempt :next-index))))))
              (dsh-emacs-events--follow-rebaseline)
            (setq dsh-emacs--assistant-stream-revision revision)
            (pcase type
              ("start"
               (setq dsh-emacs--assistant-stream-attempt
                     (list :id id :next-index 0
                           :key (dsh-protocol-stream-key
                                 (dsh-protocol-assistant-frame-turn frame)
                                 (dsh-protocol-assistant-frame-step frame)))))
              ("chunk"
               (cl-incf (plist-get attempt :next-index))
               (dsh-emacs-events--assistant-stream-render-chunk
                (dsh-protocol-assistant-frame-chunk frame)))
              ("end"
               ;; A committed attempt settles through its durable
               ;; `assistant/message' / `assistant/attempt' (which finishes or
               ;; takes over the live body); an abandoned one has no such event,
               ;; so publish what arrived.
               (when (equal (dsh-protocol-assistant-frame-outcome-kind frame)
                            "abandoned")
                 (dsh-emacs-render--flush-stream (current-buffer) t))
               (setq dsh-emacs--assistant-stream-attempt nil))
              (_ nil))))))))

(defun dsh-emacs-events--follow-event (chat event)
  "Handle one live follow EVENT for CHAT.
`session/title' events update the session cache and buffer name for any
session; transcript events render into CHAT's own buffer."
  (when (and (buffer-live-p chat) (listp event))
    (let ((session-id (with-current-buffer chat
                        dsh-emacs--buffer-session)))
      (when-let* ((update (dsh-protocol-session-title--from-alist event)))
        (let ((title (dsh-protocol-session-title-title update)))
          (dsh-emacs-events--apply-title chat session-id title)
          (dsh-emacs-events--host-frame-record
           (list :apply-title session-id title))))
      (dsh-emacs-events--dispatch-event chat event))))

(defun dsh-emacs-events--follow-snapshot (chat value)
  "Seed CHAT's transcript from a `session/follow' snapshot VALUE.
Renders the message-aligned `records' tail (each record is one durable
event; there is no packed-row form any more) — then advances
`dsh-emacs--anchor-seq' to the snapshot CURSOR, replays any mid-attempt
`assistantStream' baseline so a reconnect continues the live body, and
decodes and applies the remaining snapshot projections.  The snapshot is the
opening history tail; no separate history fetch precedes the connect.  On
first open, bounded backward pages complete only the latest round after
applying the snapshot, without moving point.  Live follow stays connected;
rendering a long completed range can still block the main thread.
VALUE may already be a decoded `dsh-protocol-follow-snapshot'."
  (when (buffer-live-p chat)
    (with-current-buffer chat
      (pcase-let* (((cl-struct dsh-protocol-follow-snapshot
                              cursor (records entries) has-more
                              human-round-count
                              execution plan (assistant baseline) projections)
                   (dsh-protocol--struct
                    #'dsh-protocol-follow-snapshot-p
                    #'dsh-protocol-follow-snapshot--from-alist value))
                  (initial (null dsh-emacs--history-earliest-seq))
                  (session-id dsh-emacs--buffer-session)
                  (model-slot (cons session-id nil))
                  (dsh-emacs-events--snapshot-model-slots
                   (cons model-slot dsh-emacs-events--snapshot-model-slots))
                  (team-slot (cons session-id
                                   dsh-emacs-events--snapshot-team-unset))
                  (dsh-emacs-events--snapshot-team-slots
                   (cons team-slot dsh-emacs-events--snapshot-team-slots)))
        ;; A snapshot replaces transient output with its durable window
        ;; and active prefix; it must not append onto the disconnected
        ;; socket's partial text or folded Think fragments.
        (dsh-emacs-render--discard-stream)
        (setq dsh-emacs--assistant-stream-attempt nil)
        ;; Fold the whole window before rendering can yield to newer events.
        ;; This includes starts below the transcript anchor; absent starts
        ;; leave an operation unknown rather than retaining stale feedback.
        (dsh-emacs-modeline-reset-execution execution)
        ;; Plan is projection-owned and must be seeded before history can
        ;; yield to a newer control increment.  History never folds Plan.
        (dsh-emacs-modeline-set-plan plan)
        ;; Seed pagination before the renderer can trim the snapshot.  A
        ;; reconnect skips records through the live anchor, so its raw tail
        ;; cannot describe the top of the transcript already on screen.
        (when initial
          (dsh-emacs-render--note-history-window entries has-more))
        (when (integerp cursor)
          (setq dsh-emacs--history-cursor cursor))
        (when entries
          (dsh-emacs-render-history-events entries)
          (dsh-emacs--seed-input-history entries session-id))
        (when (integerp cursor)
          (setq dsh-emacs--anchor-seq
                (max (or dsh-emacs--anchor-seq 0) cursor)))
        ;; A reconnect opening can land mid-attempt: replay the accumulated
        ;; process-local stream so the live body continues instead of starting
        ;; empty.  These frames are presentation state, so the anchor must not
        ;; move (and the records carry no seq to move it with).
        (let* ((id (dsh-protocol-assistant-baseline-attempt-id baseline))
               (turn (dsh-protocol-assistant-baseline-turn baseline))
               (step (dsh-protocol-assistant-baseline-step baseline))
               (next (dsh-protocol-assistant-baseline-next-index baseline)))
          (setq dsh-emacs--assistant-stream-revision
                (dsh-protocol-assistant-baseline-revision baseline))
          (when (and (stringp id) (integerp turn) (integerp step)
                     (integerp next) (>= next 0))
            (setq dsh-emacs--assistant-stream-attempt
                  (list :id id :key (dsh-protocol-stream-key turn step)
                        :next-index next))
            (dolist (record (dsh-protocol-assistant-baseline-stream baseline))
              (pcase (dsh-protocol-assistant-record-type record)
                ("chunk"
                 (dsh-emacs-events--assistant-stream-render-chunk
                  (dsh-protocol-assistant-record-chunk record)))
                ((and type (or "text-chunks" "reasoning-chunks"))
                 ;; Each packed run belongs to one block.  Keep its index
                 ;; and the host's next frame index when replaying it once.
                 (when-let* ((texts (cl-remove-if-not
                                     #'stringp
                                     (dsh-protocol-assistant-record-texts record))))
                   (dsh-emacs-events--assistant-stream-render-chunk
                    `((type . ,(if (equal type "text-chunks")
                                   "text-delta" "reasoning-delta"))
                      (index . ,(dsh-protocol-assistant-record-index record))
                      (text . ,(apply #'concat texts))))))))))
        (dsh-emacs-events--apply-snapshot-projections
         session-id projections)
        (dsh-emacs--approval-restore session-id)
        (dsh-emacs--question-restore session-id)
        (when (markerp dsh-emacs--subagent-departure)
          (when (marker-buffer dsh-emacs--subagent-departure)
            (xref-push-marker-stack dsh-emacs--subagent-departure))
          (setq dsh-emacs--subagent-departure nil))
        (setq dsh-emacs--ws-last-event-time (float-time))
        ;; Complete only the latest human round on opening.  A snapshot that
        ;; starts at a child/goal wake has no user prompt, so it backs up to
        ;; the preceding human round.  The manual pagination target must not
        ;; multiply automatic work for long rounds.  Reconnects must not
        ;; restart a canceled load or extend a browsed transcript.
        (when (and initial entries has-more (integerp cursor)
                   (zerop human-round-count))
          (dsh-emacs-history--start-load 1))))))

(defun dsh-emacs-events--apply-snapshot-projections (session-id projections)
  "Apply decoded follow PROJECTIONS after history and the assistant prefix.
Raw baseline fixtures enter through the protocol gate here, so a migration
error cannot prevent history from rendering.  Plan is seeded earlier, before
history can yield to newer updates; questions settle the cards just rendered
in the current chat.  Inbox is owned by the control stream."
  (pcase-let (((cl-struct dsh-protocol-follow-projections
                         subagents title context permission
                         goal goal-update-p questions model-selection
                         continuation agent-team agent-team-update-p)
               (dsh-protocol--struct
                #'dsh-protocol-follow-projections-p
                #'dsh-protocol-follow-projections--from-alist projections)))
    (dsh-emacs-subagent-apply session-id subagents)
    (dsh-emacs--refresh-continuation continuation)
    (dsh-emacs-subagent--sync-animation)
    (when (and title (not (string-empty-p title)))
      (dsh-emacs-events--apply-title nil session-id title)
      (dsh-emacs-events--host-frame-record (list :apply-title session-id title)))
    (when context
      (dsh-emacs--events-apply-context-projection session-id context))
    (when permission
      (dsh-emacs--events-apply-permission-projection session-id permission))
    (dsh-emacs-events--apply-model-projection
     session-id (or (cdr (assoc session-id dsh-emacs-events--snapshot-model-slots))
                    model-selection))
    (when goal-update-p
      (dsh-emacs-events--apply-goal-projection session-id goal))
    (when agent-team-update-p
      (let* ((slot (assoc session-id dsh-emacs-events--snapshot-team-slots))
             (live-p (and slot
                          (not (eq (cdr slot)
                                   dsh-emacs-events--snapshot-team-unset)))))
        (dsh-emacs-team-apply (if live-p (cdr slot) agent-team))))
    (when questions
      (dsh-emacs--session-questions-apply questions))))

(defconst dsh-emacs-events--dispatch-budget 0.01
  "Maximum seconds of business-message dispatch before yielding to Emacs.
A single message is atomic and may exceed this budget.")

(defvar dsh-emacs-events--dispatching nil
  "Non-nil while the WebSocket dispatcher runs a batch of business messages.
Waterfall prompts check this so they open outside the dispatcher: a reader
started here would keep the dispatcher from consuming the host's `cancel'
frame (sent when another client answers) until the local user acted.")

(defun dsh-emacs-events--enqueue-messages (process messages)
  "Append MESSAGES to PROCESS's pending dispatch queue in O(1) per append.
The queue head stays in `dsh-emacs-event-messages' and the last cons is
cached in `dsh-emacs-event-messages-tail' so bursty backpressure never
rescans or copies the pending list."
  (when messages
    (let* ((head (process-get process 'dsh-emacs-event-messages))
           (tail (process-get process 'dsh-emacs-event-messages-tail)))
      (unless head
        (setq tail nil))
      (when (and head (not (and (consp tail) (null (cdr tail)))))
        (setq tail (last head)))
      (if tail
          (setcdr tail messages)
        (process-put process 'dsh-emacs-event-messages messages))
      (process-put process 'dsh-emacs-event-messages-tail (last messages)))))

(defun dsh-emacs-events--cancel-dispatch (process)
  "Cancel queued business messages and continuation for PROCESS."
  (when (processp process)
    (when-let* ((timer (process-get process 'dsh-emacs-event-dispatch-timer)))
      (cancel-timer timer))
    (process-put process 'dsh-emacs-event-dispatch-timer nil)
    (process-put process 'dsh-emacs-event-messages nil)
    (process-put process 'dsh-emacs-event-messages-tail nil)))

(defun dsh-emacs-events--resume-dispatch (process)
  "Resume queued business messages for a still-live PROCESS."
  (when-let* ((timer (process-get process 'dsh-emacs-event-dispatch-timer)))
    (cancel-timer timer))
  (process-put process 'dsh-emacs-event-dispatch-timer nil)
  (if (and (dsh-emacs-events--process-current-p process)
           (process-live-p process)
           (buffer-live-p (process-buffer process)))
      (with-current-buffer (process-buffer process)
        (dsh-emacs-events--dispatch-pending process))
    (dsh-emacs-events--cancel-dispatch process)))

(defun dsh-emacs-events--dispatch-pending (process)
  "Dispatch a bounded batch of PROCESS's messages in wire order.
Reentrant filters may enqueue messages and answer Pings, but only this
consumer dispatches business messages.  Keep an already-pending timer's
deadline when more input arrives."
  (unless (or (process-get process 'dsh-emacs-event-retired)
              (process-get process 'dsh-emacs-event-draining)
              (process-get process 'dsh-emacs-event-dispatch-timer))
    (let ((dsh-emacs-events--dispatching t)
          (deadline (+ (float-time) dsh-emacs-events--dispatch-budget)))
      (process-put process 'dsh-emacs-event-draining t)
      (unwind-protect
          (condition-case err
              (let (queue)
                (while (and (dsh-emacs-events--process-current-p process)
                            (< (float-time) deadline)
                            (setq queue
                                  (process-get process
                                               'dsh-emacs-event-messages)))
                  ;; Remove the message before dispatch can reenter the filter.
                  (process-put process 'dsh-emacs-event-messages (cdr queue))
                  (when (null (cdr queue))
                    (process-put process 'dsh-emacs-event-messages-tail nil))
                  (if (= (caar queue) 8)
                      (progn
                        (dsh-emacs-events--cancel-dispatch process)
                        (delete-process process))
                    (dsh-emacs-events--dispatch-json process (cdar queue)))))
            (error
             (if (dsh-emacs-events--socket-loss-p process err)
                 (dsh-emacs-events--lost process)
               (message "dsh WebSocket frame error: %S" err))))
        (process-put process 'dsh-emacs-event-draining nil)
        (when (and (dsh-emacs-events--process-current-p process)
                   (process-live-p process)
                   (buffer-live-p (process-buffer process))
                   (process-get process 'dsh-emacs-event-messages))
          (process-put process 'dsh-emacs-event-dispatch-timer
                       (run-at-time 0.001 nil
                                    #'dsh-emacs-events--resume-dispatch
                                    process)))))))

(defun dsh-emacs-events--queue-input-chunk (process chunk)
  "Append unibyte CHUNK to PROCESS's pending frame-input queue in O(1)."
  (when (> (length chunk) 0)
    (let ((cell (list chunk))
          (tail (process-get process 'dsh-emacs-event-input-tail)))
      (if tail
          (setcdr tail cell)
        (process-put process 'dsh-emacs-event-input-head cell))
      (process-put process 'dsh-emacs-event-input-tail cell)
      (process-put process 'dsh-emacs-event-input-size
                   (+ (or (process-get process 'dsh-emacs-event-input-size) 0)
                      (length chunk))))))

(defun dsh-emacs-events--harvest-event-input (process)
  "Move PROCESS's legacy `dsh-emacs-event-input' string into its chunk queue."
  (let ((legacy (process-get process 'dsh-emacs-event-input)))
    (when (stringp legacy)
      (when (> (length legacy) 0)
        (dsh-emacs-events--queue-input-chunk process legacy))
      (process-put process 'dsh-emacs-event-input nil))))

(defun dsh-emacs-events--input-prefix (process limit)
  "Return up to LIMIT leading bytes of PROCESS's queued input as a string."
  (let ((parts (process-get process 'dsh-emacs-event-input-head))
        (remaining limit)
        out)
    (while (and parts (> remaining 0))
      (let* ((chunk (car parts))
             (take (min remaining (length chunk))))
        (push (if (= take (length chunk))
                  chunk
                (substring chunk 0 take))
              out)
        (setq remaining (- remaining take)
              parts (cdr parts))))
    (apply #'concat (nreverse out))))

(defun dsh-emacs-events--frame-total-length (prefix)
  "Return the total byte length of the WebSocket frame header in PREFIX.
Return nil while the header itself is incomplete."
  (let ((length (length prefix)))
    (when (>= length 2)
      (let* ((second (aref prefix 1))
             (masked (/= 0 (logand second 128)))
             (size (logand second 127))
             (offset 2)
             (header-end nil))
        (cond
         ((< size 126)
          (setq header-end offset))
         ((= size 126)
          (when (>= length (+ offset 2))
            (setq size (+ (ash (aref prefix offset) 8)
                          (aref prefix (1+ offset)))
                  header-end (+ offset 2))))
         ((and (= size 127) (>= length (+ offset 8)))
          (setq size 0)
          (dotimes (i 8)
            (setq size (+ (ash size 8) (aref prefix (+ offset i)))))
          (setq header-end (+ offset 8))))
        (when header-end
          (when masked (setq header-end (+ header-end 4)))
          (when (>= length header-end)
            (+ header-end size)))))))

(defun dsh-emacs-events--complete-frame-available-p (process)
  "Whether PROCESS's queued input contains at least one complete frame."
  (let ((size (or (process-get process 'dsh-emacs-event-input-size) 0)))
    (and (>= size 2)
         (let ((needed (dsh-emacs-events--frame-total-length
                        (dsh-emacs-events--input-prefix process 14))))
           (and needed (>= size needed))))))

(defun dsh-emacs-events--pending-input (process)
  "Return all unparsed input bytes of PROCESS without consuming them."
  (let ((legacy (process-get process 'dsh-emacs-event-input))
        (chunks (process-get process 'dsh-emacs-event-input-head)))
    (cond (chunks (if (null (cdr chunks))
                      (car chunks)
                    (apply #'concat chunks)))
          ((stringp legacy) legacy)
          (t ""))))

(defun dsh-emacs-events--take-input (process)
  "Remove and concatenate PROCESS's queued input chunks exactly once."
  (let ((chunks (process-get process 'dsh-emacs-event-input-head)))
    (process-put process 'dsh-emacs-event-input-head nil)
    (process-put process 'dsh-emacs-event-input-tail nil)
    (process-put process 'dsh-emacs-event-input-size 0)
    (cond ((null chunks) "")
          ((null (cdr chunks)) (car chunks))
          (t (apply #'concat chunks)))))

(defun dsh-emacs-events--reset-frame-input (process)
  "Reset PROCESS's raw frame-input accumulator."
  (process-put process 'dsh-emacs-event-input "")
  (process-put process 'dsh-emacs-event-input-head nil)
  (process-put process 'dsh-emacs-event-input-tail nil)
  (process-put process 'dsh-emacs-event-input-size 0))

(defconst dsh-emacs-events--read-batch-interval 0.05
  "Seconds to accumulate chat input after a complete WebSocket frame.
Kept aligned with `dsh-emacs-render--stream-batch-interval'.")

(defun dsh-emacs-events--feed-frame-input (process chunk)
  "Queue unibyte CHUNK for PROCESS and parse only once a frame is complete.
A fresh CHUNK that already contains a complete first frame goes straight to
the frame reader without allocating a chunk cell; only fragmented or
backlogged input is accumulated in the chunk queue."
  (dsh-emacs-events--harvest-event-input process)
  (let* ((needed (and (null (process-get process 'dsh-emacs-event-input-head))
                      (dsh-emacs-events--frame-total-length chunk)))
         (input (if (and needed (>= (length chunk) needed))
                    chunk
                  (dsh-emacs-events--queue-input-chunk process chunk)
                  (when (dsh-emacs-events--complete-frame-available-p process)
                    (dsh-emacs-events--take-input process)))))
    (when input
      ;; Pace complete chat frames, never the reads needed to assemble one.
      ;; Pause before dispatch, which can reenter the filter or disconnect.
      (when (and (process-live-p process)
                 (not (process-get process 'dsh-emacs-host-stream))
                 (not (process-get process 'dsh-emacs-event-read-timer)))
        (process-put process 'dsh-emacs-event-read-timer
                     (run-at-time dsh-emacs-events--read-batch-interval nil
                                  #'dsh-emacs-events--resume-reads process))
        (process-put process 'dsh-emacs-event-read-filter
                     (process-filter process))
        (set-process-filter process t))
      (process-put process 'dsh-emacs-event-input input)
      (dsh-emacs-events--consume-frames process))))

(defun dsh-emacs-events--consume-frames (process)
  "Decode buffered WebSocket frames, then dispatch a bounded message batch.
Answer control Pings before rendering business messages, so a busy chat
cannot hold its own connection's heartbeat behind a rendering backlog."
  (unless (or (process-get process 'dsh-emacs-event-retired)
              (process-get process 'dsh-emacs-event-parsing))
    (let ((offset 0) messages)
      (process-put process 'dsh-emacs-event-parsing t)
      (unwind-protect
          (condition-case err
              (let (input frame)
                (while (and (dsh-emacs-events--process-current-p process)
                            (setq input (process-get process 'dsh-emacs-event-input))
                            (setq frame (dsh-emacs-events--read-frame input offset)))
                  (setq offset (nth 3 frame))
                  (let ((opcode (nth 0 frame))
                        (fin (nth 1 frame))
                        (payload (nth 2 frame)))
                    (cond
                     ((= opcode 9) (dsh-emacs-events--send-pong process payload))
                     ((= opcode 10)
                      (let ((chat (dsh-emacs-events--chat process)))
                        (when (buffer-live-p chat)
                          (with-current-buffer chat
                            (when (and (eq process dsh-emacs--event-process)
                                       (equal payload dsh-emacs--ws-probe-inflight))
                              (setq dsh-emacs--ws-probe-inflight nil))))))
                     ;; Close follows preceding messages; it must not discard
                     ;; business messages already accepted from the wire.
                     ((= opcode 8) (push (cons 8 nil) messages))
                     ((or (= opcode 1) (= opcode 0))
                      (let ((fragment
                             (cons payload
                                   (unless (= opcode 1)
                                     (process-get process 'dsh-emacs-event-fragment)))))
                        (if fin
                            (progn
                              (process-put process 'dsh-emacs-event-fragment nil)
                              (push (cons 1 (if (cdr fragment)
                                                (apply #'concat (nreverse fragment))
                                              (car fragment)))
                                    messages))
                          (process-put process 'dsh-emacs-event-fragment fragment))))))))
            (error
             (if (dsh-emacs-events--socket-loss-p process err)
                 (dsh-emacs-events--lost process)
               (message "dsh WebSocket frame error: %S" err))))
        ;; Teardown can run while replying to a control frame.  Its cleared
        ;; input and queues must stay cleared when this parser unwinds.
        (when (dsh-emacs-events--process-current-p process)
          (let ((input (or (process-get process 'dsh-emacs-event-input) "")))
            (process-put process 'dsh-emacs-event-input
                         (cond ((zerop offset) input)
                               ((>= offset (length input)) "")
                               (t (substring input offset)))))
          (when messages
            (dsh-emacs-events--enqueue-messages process (nreverse messages))))
        (process-put process 'dsh-emacs-event-parsing nil)))
    (dsh-emacs-events--dispatch-pending process)))

(defun dsh-emacs-events--cancel-read-timer (process)
  "Cancel PROCESS's pending socket-read resume and clear its saved filter."
  (when (processp process)
    (when-let* ((timer (process-get process 'dsh-emacs-event-read-timer)))
      (cancel-timer timer))
    (process-put process 'dsh-emacs-event-read-timer nil)
    (process-put process 'dsh-emacs-event-read-filter nil)))

(defun dsh-emacs-events--resume-reads (process)
  "Resume PROCESS after a short burst of chat input.
No repeating timer is needed: a quiet socket stays normally readable."
  (when (process-get process 'dsh-emacs-event-read-timer)
    (let ((filter (process-get process 'dsh-emacs-event-read-filter)))
      (dsh-emacs-events--cancel-read-timer process)
      (when (and (process-live-p process)
                 (buffer-live-p (process-buffer process))
                 (eq (process-filter process) t))
        (set-process-filter process filter)))))

(defun dsh-emacs-events--filter (process string)
  "Process raw HTTP/WebSocket STRING received by PROCESS."
  (when (and (dsh-emacs-events--process-current-p process)
             (buffer-live-p (process-buffer process)))
    (condition-case err
        (with-current-buffer (process-buffer process)
          (if (process-get process 'dsh-emacs-event-ready)
              ;; Data is already past the handshake: accumulate chunks without
              ;; copying the pending tail and only join once a frame is whole.
              (dsh-emacs-events--feed-frame-input
               process (string-to-unibyte string))
            (let ((input (concat (or (process-get process 'dsh-emacs-event-input) "")
                                 (string-to-unibyte string))))
              (let ((header-end (string-match "\r\n\r\n" input)))
                (when header-end
                  (if (string-match-p "\\`HTTP/[0-9.]+ 101" input)
                      (progn
                        (process-put process 'dsh-emacs-event-ready t)
                        (process-put process 'dsh-emacs-event-input
                                     (substring input (+ header-end 4)))
                        (if (process-get process 'dsh-emacs-host-stream)
                            ;; The core stream has no owning chat buffer: mark
                            ;; the client-wide handshake and open its logical
                            ;; streams only when this is still the current
                            ;; socket (a late handshake from a replaced socket
                            ;; must not take over).
                            (when (eq process dsh-emacs-events--host-process)
                              (dsh-emacs-events--host-health-stop)
                              (setq dsh-emacs-events--host-ready t)
                              (dsh-emacs-events--host-open process))
                          (let ((chat (dsh-emacs-events--chat process)))
                            (when (buffer-live-p chat)
                              (with-current-buffer chat
                                (setq dsh-emacs--event-ready t)
                                (setq dsh-emacs--ws-last-event-time (float-time))
                                (dsh-emacs-events--health-stop)))
                            ;; 0.1.2: open the chat's `session/follow' logical
                            ;; stream once the socket upgrade completed, then
                            ;; re-open per-connection feature streams.
                            (when (dsh-emacs-events--follow-open process)
                              (dsh-emacs-jobs-reopen chat)
                              (dsh-emacs--question-watch-reopen chat))))
                        (dsh-emacs-events--consume-frames process))
                    (delete-process process)))))))
      (error
       (when (dsh-emacs-events--process-owner-current-p process)
         (unless (dsh-emacs-events--socket-loss-p process err)
           (message "dsh: event stream error: %S" err))
         (unless (process-get process 'dsh-emacs-event-retired)
           (condition-case close-err
               (dsh-emacs-events--lost process)
             (error
              (message "dsh: event stream error: %S" close-err)))))))))

(defun dsh-emacs-events--schedule-reconnect ()
  "Arm a one-shot reconnect for the current chat buffer, unless one is pending.
Reconnects after 1s via `dsh-emacs-events-connect', which runs the full
teardown + rebuild cycle.  Guarded so concurrent loss/connect-error paths
never stack parallel reconnect timers."
  (unless (timerp dsh-emacs--event-reconnect-timer)
    (let ((timer nil)
          (buffer (current-buffer)))
      (setq timer
            (run-at-time 1 nil
                         (lambda ()
                           (when (buffer-live-p buffer)
                             (with-current-buffer buffer
                               (when (eq timer dsh-emacs--event-reconnect-timer)
                                 (setq dsh-emacs--event-reconnect-timer nil)
                                 (dsh-emacs-events-connect buffer)))))))
      (setq dsh-emacs--event-reconnect-timer timer))))

(defun dsh-emacs-events--lost (process)
  "Handle a closed event stream PROCESS and arrange a reconnect."
  (when (dsh-emacs-events--process-current-p process)
    (dsh-emacs-events--cancel-dispatch process)
    (dsh-emacs-events--cancel-read-timer process)
    (if (process-get process 'dsh-emacs-host-stream)
        (dsh-emacs-events--host-lost process)
      (let ((chat (dsh-emacs-events--chat process)))
        (if (and (buffer-live-p chat)
                 (eq process (with-current-buffer chat dsh-emacs--event-process)))
            (progn
              (process-put process 'dsh-emacs-event-retired t)
              (with-current-buffer chat
                (setq dsh-emacs--event-ready nil)
                (unwind-protect
                    (progn
                      (dsh-emacs--refresh-continuation)
                      (dsh-emacs-subagent--sync-animation)
                      (dsh-emacs-modeline-reset-execution))
                  (dsh-emacs-events--health-stop)
                  (dsh-emacs-events--watchdog-stop)
                  (dsh-emacs-events--schedule-reconnect)
                  ;; Keep the old handle if a feature needs its bounded retry.
                  ;; Recovery is already scheduled before invoking feature code.
                  (dsh-emacs-events--retire-process process)
                  (when (eq process dsh-emacs--event-process)
                    (setq dsh-emacs--event-process nil)))))
          (dsh-emacs-events--retire-process process))))))

(defun dsh-emacs-events--sentinel (process _event)
  "Handle PROCESS lifecycle changes."
  (when (dsh-emacs-events--process-current-p process)
    (condition-case err
        (progn
          (when (and (process-live-p process)
                     (eq (process-status process) 'open)
                     (not (process-get process 'dsh-emacs-event-handshake-sent)))
            (process-put process 'dsh-emacs-event-handshake-sent t)
            (dsh-emacs-events--send-handshake process))
          (when (memq (process-status process) '(closed failed exit signal))
            (dsh-emacs-events--lost process)))
      (error
       (when (dsh-emacs-events--process-owner-current-p process)
         (unless (dsh-emacs-events--socket-loss-p process err)
           (message "dsh: event stream error: %S" err))
         (unless (process-get process 'dsh-emacs-event-retired)
           (condition-case close-err
               (dsh-emacs-events--lost process)
             (error
              (message "dsh: event stream error: %S" close-err)))))))))

(defun dsh-emacs-events--watchdog-tick (buffer)
  "Probe BUFFER's quiet WebSocket while a turn runs.
After three seconds without business events, send a ping.  Only an
unanswered ping times out the connection; a slow model or tool may stay
silent indefinitely while its transport continues to answer pings."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (if (and (bound-and-true-p dsh-emacs--ml-busy)
               dsh-emacs--event-ready
               (process-live-p dsh-emacs--event-process))
          (let ((now (float-time)))
            (cond
             (dsh-emacs--ws-probe-inflight
              (when (> (- now dsh-emacs--ws-last-probe-time) 3.0)
                (delete-process dsh-emacs--event-process)))
             ((and (> (- now (or dsh-emacs--ws-last-event-time 0)) 3.0)
                   (> (- now (or dsh-emacs--ws-last-probe-time 0)) 3.0))
              (setq dsh-emacs--ws-probe-inflight (format "dsh-%s" now)
                    dsh-emacs--ws-last-probe-time now)
              (let ((process dsh-emacs--event-process)
                    (frame (dsh-emacs-events--frame
                            9 dsh-emacs--ws-probe-inflight)))
                (condition-case err
                    (process-send-string process frame)
                  (error
                   (message "dsh: event stream probe failed: %S" err)
                   ;; A live check cannot predict a failed socket write.  The
                   ;; send may already have closed it, with its sentinel pending.
                   (when (process-live-p process)
                     (delete-process process))
                   (dsh-emacs-events--lost process)))))))
        (dsh-emacs-events--watchdog-stop)))))

(defun dsh-emacs-events--watchdog-start ()
  "Start the mid-turn stream-health watchdog for the current buffer."
  (setq dsh-emacs--ws-last-event-time (float-time))
  (unless (timerp dsh-emacs--ws-watchdog-timer)
    (let ((buffer (current-buffer))
          (timer nil))
      (setq timer
            ;; 1s probe cadence: probes are anchor-diffed and cheap.
            (run-with-timer 2 1.0
                            (lambda ()
                              (when (and (buffer-live-p buffer)
                                         (eq timer (buffer-local-value
                                                    'dsh-emacs--ws-watchdog-timer
                                                    buffer)))
                                (dsh-emacs-events--watchdog-tick
                                 buffer)))))
      (setq-local dsh-emacs--ws-watchdog-timer timer))))

(defun dsh-emacs-events--watchdog-stop ()
  "Cancel the stream-health watchdog timer."
  (when (timerp dsh-emacs--ws-watchdog-timer)
    (cancel-timer dsh-emacs--ws-watchdog-timer))
  (setq-local dsh-emacs--ws-watchdog-timer nil))

(defun dsh-emacs-events-ensure-follow ()
  "Watch the current chat's accepted turn and recover a missing event socket.
A live socket still upgrading is left to the connection health check.  Only
an absent or dead socket needs another connect; callers need not inspect the
event layer's buffer-local readiness and process state."
  (dsh-emacs-events--watchdog-start)
  (unless (or dsh-emacs--event-ready
              (process-live-p dsh-emacs--event-process))
    (dsh-emacs-events-connect (current-buffer))))

(defun dsh-emacs-events--health-tick (buffer)
  "Health-check the stream socket of BUFFER every repeat.
A `:nowait' socket on affected builds can stay `open' while the kernel queue
fills and the filter never runs (handshake never processed).  If BUFFER's
handshake has not completed, delete the socket so the sentinel schedules a
fresh connect; stop once ready or the socket is gone.
Errors are CONTAINED here on purpose: a repeating timer whose function
signals is silently dropped from `timer-list' by Emacs (Lisp errors only
message when the timer code path reports them), which would leave the socket
wedged with no recovery scheduled — the exact limbo observed on this build."
  (when (buffer-live-p buffer)
    (condition-case err
        (with-current-buffer buffer
          (if (or dsh-emacs--event-ready
                  (not (process-live-p dsh-emacs--event-process)))
              (dsh-emacs-events--health-stop)
            (delete-process dsh-emacs--event-process)))
      (error
       (message "dsh: connection health check error (loop continues): %S" err)))))

(defun dsh-emacs-events--health-start ()
  "Start the connect-handshake health check for the current buffer."
  (dsh-emacs-events--health-stop)
  (let ((buffer (current-buffer))
        (timer nil))
    (setq timer
          (run-with-timer
           2 2 (lambda ()
                 (when (and (buffer-live-p buffer)
                            (eq timer (buffer-local-value
                                       'dsh-emacs--event-connect-timer buffer)))
                   (dsh-emacs-events--health-tick buffer)))))
    (setq-local dsh-emacs--event-connect-timer timer)))

(defun dsh-emacs-events--health-stop ()
  "Cancel the connect-handshake health check."
  (when (timerp dsh-emacs--event-connect-timer)
    (cancel-timer dsh-emacs--event-connect-timer))
  (setq-local dsh-emacs--event-connect-timer nil))

(defun dsh-emacs-events-connect (chat)
  "Connect CHAT to dsh's `/api/remote.mux' WebSocket stream.

Socket creation is failure-contained: `open-network-stream' can signal
synchronously (unresolvable host, malformed `dsh-emacs-base-url'); the
disconnect below has already torn down the reconnect timer, so a throw
from here used to leave the chat permanently deaf — no socket, no
reconnect — while other sessions' sockets kept rendering.  On error the
reconnect is re-armed and another connect scheduled."
  (when (buffer-live-p chat)
    (with-current-buffer chat
      (dsh-emacs--server-capture-owner)
      (let* ((owner (dsh-emacs--server-capture-owner))
             (dsh-emacs--server-sync-active t)
             (session (and dsh-emacs--buffer-session
                           (dsh-emacs--chat-session-item
                            dsh-emacs--buffer-session)))
             (was-busy (or (bound-and-true-p dsh-emacs--ml-busy)
                           (and (zerop (or dsh-emacs--anchor-seq 0))
                                session
                                (dsh-protocol-session-running session))))
             (run-start (and was-busy dsh-emacs--modeline-run-start))
             buffer process)
        (dsh-emacs-events-disconnect chat)
        ;; The core stream can outlive this chat.  Reopening does not send
        ;; another control baseline, so seed from its latest inbox cell.
        ;; A follow-only reconnect must preserve this core's existing mirror,
        ;; including successful edits awaiting their confirming projection.
        (when-let* ((core dsh-emacs-events--host-process)
                    ((process-live-p core))
                    ((not (eq core dsh-emacs--queue-process)))
                    (inboxes (process-get core 'dsh-emacs-inboxes)))
          (let ((items (gethash dsh-emacs--buffer-session inboxes 'missing)))
            (unless (eq items 'missing)
              (dsh-emacs-queue-apply
               chat core (mapcar #'copy-dsh-protocol-queue-item items)))))
        ;; Teardown clears busy, but a failed connection is not a turn end.
        ;; Restore before opening the socket so every retry retains liveness;
        ;; a bounded snapshot after compaction may omit the original start.
        ;; Only fresh transcripts seed from the host cache (above): an old
        ;; cached running flag must never undo an already consumed turn/end.
        (when was-busy
          ;; Reconnecting the stream does not start a new turn.  Restore the
          ;; clock before busy-set synchronizes the animation timer.
          (setq dsh-emacs--modeline-run-start run-start)
          (dsh-emacs--ml-busy-set t))
        (condition-case err
            (let* ((url (url-generic-parse-url dsh-emacs-base-url))
                   (host (url-host url))
                   (port (or (url-port url)
                             (if (equal (url-type url) "https") 443 80))))
              ;; A session id is not a socket identity.  Retiring a previous
              ;; socket must never kill a replacement's buffer.
              (setq buffer (generate-new-buffer
                            (format " *dsh-events:%s*"
                                    (or dsh-emacs--buffer-session
                                        dsh-emacs--current-session))))
              (setq process (let ((url-proxy-services nil))
                              (open-network-stream
                               (buffer-name buffer) buffer host port
                               :type (if (equal (url-type url) "https")
                                         'tls 'plain)
                               :nowait t)))
              (process-put process 'dsh-emacs-event-buffer buffer)
              (process-put process 'dsh-server-owner owner)
              (with-current-buffer buffer
                (set-buffer-multibyte nil)
                (setq-local dsh-emacs--server-buffer-owner owner))
              (set-process-query-on-exit-flag process nil)
              ;; Preserve CRLF in the HTTP 101 response on every connect.
              ;; WebSocket text frames are decoded explicitly.
              (set-process-coding-system process 'no-conversion
                                         'no-conversion)
              (process-put process 'dsh-emacs-chat-buffer chat)
              ;; The chat's `session/follow' stream needs the session id at
              ;; handshake completion (see `dsh-emacs-events--follow-open').
              (process-put process 'dsh-emacs-follow-session
                           (buffer-local-value 'dsh-emacs--buffer-session chat))
              (process-put process 'dsh-emacs-follow-address
                           dsh-emacs--buffer-subagent)
              (dsh-emacs-events--reset-frame-input process)
              (process-put process 'dsh-emacs-event-ready nil)
              ;; Install the bytecode delegates, not the native subrs directly:
              ;; `:nowait' sockets whose filter is a native-compiled subr stop
              ;; being read on affected Emacs builds (see
              ;; `dsh-emacs-events--filter-fn').
              (set-process-filter process dsh-emacs-events--filter-fn)
              (set-process-sentinel process dsh-emacs-events--sentinel-fn)
              (setq dsh-emacs--event-process process
                    dsh-emacs--event-ready nil
                    dsh-emacs--ws-last-event-time (float-time)
                    dsh-emacs--ws-last-probe-time nil
                    dsh-emacs--ws-probe-inflight nil)
              ;; Connect health (repeating): while the handshake is pending,
              ;; every 2s check that the socket is really being read; a wedged
              ;; socket is killed so `dsh-emacs-events--lost' schedules a
              ;; fresh connect and retries.
              (dsh-emacs-events--health-start))
          ((error quit)
           (dsh-emacs-events--retire-process process)
           ;; Opening the socket can fail before it takes ownership.
           (when (buffer-live-p buffer) (kill-buffer buffer))
           (when (eq process dsh-emacs--event-process)
             (setq dsh-emacs--event-process nil))
           (when (eq (car err) 'quit) (signal (car err) (cdr err)))
           (message "dsh: event stream connect failed for %s: %S"
                    (buffer-name chat) err)
           ;; A synchronous connect failure ran inside this timer (or inside
           ;; `dsh-emacs-open-session'): the disconnect above already canceled
           ;; every recovery timer, so without this the chat would sit deaf —
           ;; no socket, no reconnect — while other sessions' sockets keep
           ;; rendering.  Re-arm the reconnect so the stream recovers.
           (dsh-emacs-events--schedule-reconnect)))))))

(defun dsh-emacs-events-disconnect (&optional chat)
  "Disconnect CHAT's dsh event stream without scheduling recovery.
If a close handler fails, keep the retired process handle for a retry."
  (let ((chat (or chat (current-buffer))))
    (when (buffer-live-p chat)
      (with-current-buffer chat
        (when (timerp dsh-emacs--event-reconnect-timer)
          (cancel-timer dsh-emacs--event-reconnect-timer))
        (dsh-emacs-events--health-stop)
        (setq dsh-emacs--event-reconnect-timer nil)
        (dsh-emacs-events--watchdog-stop)
        (let ((process dsh-emacs--event-process))
          (setq dsh-emacs--event-ready nil)
          (dsh-emacs--refresh-continuation)
          (dsh-emacs-events--retire-process process)
          ;; Preserve the retired handle on failure for a cleanup retry.
          (when (eq process dsh-emacs--event-process)
            (setq dsh-emacs--event-process nil)))
        (dsh-emacs-render--flush-stream nil t)
        ;; Tearing down the stream: stop the mode-line running spinner so it
        ;; never keeps ticking in a detached conversation.
        (dsh-emacs--ml-busy-clear)))))

;;; ---------------------------------------------------------------------------
;;; Core connection (control, workspace, events and reading reminders)
;;; --- workspace/session/archive changes
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-events--host-baselines-ready-p ()
  "Return non-nil when the current core can keep the directory up to date."
  (let ((core dsh-emacs-events--host-process))
    (and (processp core) dsh-emacs-events--host-ready
         dsh-emacs-events--client-id
         (process-get core 'dsh-control-baseline)
         (process-get core 'dsh-workspace-baseline))))

(defun dsh-emacs-events--host-repaint-eligible-p ()
  "Return non-nil when the current session-list buffer should be painted.
Wait for the first directory before painting workspace-only frames.
A loaded directory can be empty, including after its last removal."
  (and (derived-mode-p 'dsh-emacs-session-mode)
       (or dsh-emacs--sessions
           (memq dsh-emacs--connection-session-status '(ready stale))
           ;; A refresh can fail or still be pending while the stream
           ;; removes the last previously displayed row.
           (text-property-not-all (point-min) (point-max)
                                  'dsh-emacs-row-id nil))))

(defun dsh-emacs-events--host-repaint-cancel ()
  "Cancel a pending coalesced session-list repaint and reset its timing."
  (when (timerp dsh-emacs-events--host-repaint-timer)
    (cancel-timer dsh-emacs-events--host-repaint-timer))
  (setq dsh-emacs-events--host-repaint-timer nil
        dsh-emacs-events--host-repaint-pending-buffer nil
        dsh-emacs-events--host-repaint-pending-ids nil
        dsh-emacs-events--host-repaint-last nil))

(defun dsh-emacs-events--host-repaint-flush ()
  "Paint the buffer waiting for a coalesced session-list repaint.
Also the trailing timer callback.  A killed or replaced list buffer is
dropped without rendering, leaving no pending state behind."
  (let ((buffer dsh-emacs-events--host-repaint-pending-buffer)
        (ids dsh-emacs-events--host-repaint-pending-ids))
    (dsh-emacs-events--host-repaint-cancel)
    ;; Recheck visibility.  Clearing the previous timestamp above makes
    ;; this the leading paint of a new window if the list is still shown.
    (when (and (buffer-live-p buffer)
               (bound-and-true-p dsh-emacs--sessions-buffer)
               (eq buffer (get-buffer dsh-emacs--sessions-buffer)))
      (dsh-emacs-events--host-repaint t ids))))

(cl-defun dsh-emacs-events--host-repaint (&optional coalesce ids)
  "Repaint a displayed session list or defer until the buffer is shown.
IDS lists affected sessions.  Nil requests a full list, which takes
precedence over individual rows when batching or coalescing updates.
Wait for the first directory before painting workspace-only frames.
A loaded directory can be empty, including after its last removal.
COALESCE non-nil marks a low-priority repaint (session status/activity):
the first paint in a quiet period is immediate, while later requests
within `dsh-emacs-events--host-repaint-interval' after it finishes collapse
into one trailing timer repaint.  Without COALESCE a displayed list
repaints immediately and supersedes any pending coalesced repaint."
  (when dsh-emacs-events--defer-host-repaint
    (setq dsh-emacs-events--defer-host-repaint
          (cond
           ((or (eq dsh-emacs-events--defer-host-repaint t) (null ids)) t)
           ((eq dsh-emacs-events--defer-host-repaint 'collect) ids)
           (t (cl-union ids dsh-emacs-events--defer-host-repaint :test #'equal))))
    (cl-return-from dsh-emacs-events--host-repaint nil))
  (when-let* ((name (bound-and-true-p dsh-emacs--sessions-buffer))
              (buffer (get-buffer name))
              ((buffer-live-p buffer)))
    (with-current-buffer buffer
      (when (dsh-emacs-events--host-repaint-eligible-p)
        ;; An immediate request must include the rows of the timer it cancels.
        (when (eq buffer dsh-emacs-events--host-repaint-pending-buffer)
          (setq ids (and ids dsh-emacs-events--host-repaint-pending-ids
                         (cl-union ids dsh-emacs-events--host-repaint-pending-ids
                                   :test #'equal))))
        (cond
         ((not (get-buffer-window buffer t))
          (dsh-emacs-events--host-repaint-cancel)
          ;; The local hooks themselves mark a pending paint.  A plain
          ;; buffer switch can skip the list command, and queued input
          ;; can reach a row command before redisplay.
          (add-hook 'pre-redisplay-functions #'dsh-emacs-session--render nil t)
          (add-hook 'pre-command-hook #'dsh-emacs-session--render t t))
         ((and coalesce dsh-emacs-events--host-repaint-last
               (< (- (float-time) dsh-emacs-events--host-repaint-last)
                  dsh-emacs-events--host-repaint-interval))
          (setq dsh-emacs-events--host-repaint-pending-buffer buffer
                dsh-emacs-events--host-repaint-pending-ids ids)
          (unless (timerp dsh-emacs-events--host-repaint-timer)
            (setq dsh-emacs-events--host-repaint-timer
                  (run-at-time dsh-emacs-events--host-repaint-interval nil
                               #'dsh-emacs-events--host-repaint-flush))))
         (t
          (dsh-emacs-events--host-repaint-cancel)
          (if ids
              (dsh-emacs-session--refresh-rows ids)
            (dsh-emacs-session--render))
          (when coalesce
            (setq dsh-emacs-events--host-repaint-last (float-time)))))))))

(defun dsh-emacs-events--host-frame-record (frame)
  "Record FRAME while a list refresh is in flight (best-effort).
FRAME is a handler-description list, e.g. (:upsert-workspace WS) or
(:session-status ID RUNNING).  Replayed by
`dsh-emacs-events--host-refresh-drain' once the refresh completes, so a
late-arriving snapshot response never rolls the caches back below the
state the stream already delivered."
  (when (> dsh-emacs--host-refresh-depth 0)
    (push frame dsh-emacs--host-refresh-frames)))

(defun dsh-emacs-events--host-refresh-begin ()
  "Mark a list-refresh span: snapshot responses arriving inside it are
drained through recorded frames before being installed."
  (setq dsh-emacs--host-refresh-depth (1+ dsh-emacs--host-refresh-depth))
  (when (= dsh-emacs--host-refresh-depth 1)
    (setq dsh-emacs--host-refresh-frames nil)))

(defun dsh-emacs-events--host-replay-frame (frame)
  "Apply one recorded refresh FRAME to the caches.
FRAME is a handler description recorded by
`dsh-emacs-events--host-frame-record'.  The incremental mutations do not
repaint themselves here; the drain batches them and repaints once."
  (pcase (car frame)
    (:replace-workspaces
     (dsh-emacs-events--host-workspace-baseline (cadr frame)))
    (:upsert-workspace
     (dsh-emacs-events--host-upsert-workspace (cadr frame)))
    (:remove-workspace
     (dsh-emacs-events--host-remove-workspace (cadr frame)))
    (:upsert-environment
     (dsh-emacs-events--host-upsert-environment (cadr frame)))
    (:remove-environment
     (dsh-emacs-events--host-remove-environment (cadr frame)))
    (:reorder-workspaces
     (dsh-emacs-events--host-reorder-workspaces (cadr frame)))
    (:set-archived
     (dsh-emacs-events--host-set-archived (cadr frame)))
    (:set-pinned
     (dsh-emacs-events--host-set-pinned (cadr frame)))
    (:session-added
     (dsh-emacs-events--host-session-added (cadr frame)))
    (:session-removed
     (dsh-emacs-events--host-session-removed (cadr frame)))
    (:session-status
     (dsh-emacs-events--host-session-status
      (cadr frame) (car (cddr frame))))
    (:session-activity
     (dsh-emacs-events--host-session-activity
      (cadr frame) (car (cddr frame))))
    (:apply-model-selection
     (dsh-emacs-events--apply-model-projection
      (cadr frame) (car (cddr frame))))
    (:apply-title
     (dsh-emacs-events--apply-title
      nil (cadr frame) (car (cddr frame))))))

(defun dsh-emacs-events--host-refresh-drain ()
  "End a refresh span; when the last one ends, replay recorded frames.
The replay is batched: the recorded frames mutate the caches with the
repaint deferred, then the list is repainted once.  A `session/control'
baseline that lands mid-refresh records one `:apply-title' frame per
session (hundreds on a large host), and repainting per frame is what made
the first open block for seconds before any row appeared."
  (when (> dsh-emacs--host-refresh-depth 0)
    (setq dsh-emacs--host-refresh-depth
          (1- dsh-emacs--host-refresh-depth)))
  (when (= dsh-emacs--host-refresh-depth 0)
    (let ((frames (nreverse dsh-emacs--host-refresh-frames))
          (dsh-emacs-events--defer-host-repaint t))
      (setq dsh-emacs--host-refresh-frames nil)
      (dolist (frame frames)
        (dsh-emacs-events--host-replay-frame frame))
      ;; A directory alone can change a parent's availability.  Update
      ;; child inputs from the final rows, after replay, in the same batch.
      (when dsh-emacs--subagent-host-live
        (dsh-emacs-subagent--sync-chats)))
    ;; Issue the request in the caller's scope so an enclosing projection
    ;; batch retains it even if none of its own cells affect the list.
    (dsh-emacs-events--host-repaint)))

(defun dsh-emacs-events--host-upsert-workspace (workspace)
  "Insert or replace WORKSPACE (a protocol struct) in the cache.
The `workspace/follow' stream is authoritative for workspace membership, so
the cached workspace (including its `session-ids') is replaced wholesale."
  (let* ((id (dsh-protocol-workspace-workspace-id workspace))
         (found nil)
         (result nil))
    (dolist (ws dsh-emacs--workspaces)
      (if (equal id (dsh-protocol-workspace-workspace-id ws))
          (progn (push workspace result) (setq found t))
        (push ws result)))
    (unless found
      (push workspace result))
    (setq dsh-emacs--workspaces (nreverse result)))
  (dsh-emacs-events--host-repaint))

(defun dsh-emacs-events--host-remove-workspace (workspace-id)
  "Remove WORKSPACE-ID from the cache."
  (setq dsh-emacs--workspaces
        (cl-remove-if-not
         (lambda (ws)
           (not (equal workspace-id
                       (dsh-protocol-workspace-workspace-id ws))))
         dsh-emacs--workspaces))
  (dsh-emacs-events--host-repaint))

(defun dsh-emacs-events--host-upsert-environment (environment)
  "Insert or replace ENVIRONMENT in the cache and repaint workspace headers."
  (dsh-emacs--upsert-environment environment)
  (dsh-emacs-events--host-repaint))

(defun dsh-emacs-events--host-remove-environment (environment-id)
  "Remove ENVIRONMENT-ID from the cache and repaint workspace headers."
  (dsh-emacs--remove-environment environment-id)
  (dsh-emacs-events--host-repaint))

(defun dsh-emacs-events--host-reorder-workspaces (workspace-ids)
  "Apply WORKSPACE-IDS from the host and repaint the directory."
  (dsh-emacs--reorder-workspaces workspace-ids)
  (dsh-emacs-events--host-repaint))

(defun dsh-emacs-events--host-set-archived (archived-ids)
  "Replace the archived-session set with ARCHIVED-IDS."
  (setq dsh-emacs--archived-sessions
        (dsh-emacs--normalize-archived archived-ids)))

(defun dsh-emacs-events--host-summary-changed (session-id change &optional ids)
  "Refresh commands and views after a summary CHANGE for SESSION-ID.
IDS limits a status repaint to the affected rows."
  (dsh-emacs-subagent-summary-changed session-id (eq change 'status))
  (when-let* ((chat (dsh-emacs-events--chat-buffer session-id))
              ((buffer-live-p chat)))
    (with-current-buffer chat
      (dsh-emacs--refresh-continuation (and (eq change 'removed) :reset))))
  (dsh-emacs-events--host-repaint (eq change 'status) ids))

(defun dsh-emacs-events--host-session-added (summary)
  "Merge live facts from SUMMARY without replacing newer projection cells."
  (let* ((incoming (dsh-protocol-session--from-alist summary))
         (id (dsh-protocol-session-session-id incoming))
         (existing (and id (dsh-emacs--chat-session-item id))))
    (when id
      (if existing
          (setf (dsh-protocol-session-running existing)
                (dsh-protocol-session-running incoming)
                (dsh-protocol-session-blank existing)
                (dsh-protocol-session-blank incoming)
                (dsh-protocol-session-agent-available existing)
                (dsh-protocol-session-agent-available incoming)
                (dsh-protocol-session-updated-at existing)
                (dsh-protocol-session-updated-at incoming))
        (dsh-emacs--sessions-add incoming))
      (dsh-emacs-events--host-summary-changed id 'added))))

(defun dsh-emacs-events--host-session-removed (session-id)
  "Drop SESSION-ID from the cached session list and retained inboxes."
  (when-let* ((core dsh-emacs-events--host-process)
              (inboxes (process-get core 'dsh-emacs-inboxes)))
    (remhash session-id inboxes))
  (dsh-emacs--sessions-remove session-id)
  (remhash session-id dsh-emacs--input-history-by-session)
  (dsh-emacs-events--host-summary-changed session-id 'removed))

(defun dsh-emacs-events--host-session-status (session-id running)
  "Set cached SESSION-ID's decoded RUNNING flag; repaint the list."
  (let ((item (dsh-emacs--chat-session-item session-id))
        (ids (list session-id)))
    (when item
      (setf (dsh-protocol-session-running item) running)
      ;; A collapsed top-level row also shows direct child activity.
      ;; Hidden lists and baseline replays will repaint in full.
      (when-let* (((equal (dsh-protocol-session-origin item) "subagent"))
                  (dsh-emacs--subagent-host-live)
                  ((not (eq dsh-emacs-events--defer-host-repaint t)))
                  (name (bound-and-true-p dsh-emacs--sessions-buffer))
                  ((get-buffer-window name t))
                  (parent (or (dsh-protocol-session-parent-session-id item)
                              (car (dsh-emacs-subagent--catalog-owner session-id)))))
        (push parent ids)))
    (dsh-emacs-events--host-summary-changed session-id 'status ids)))

(defvar dsh-emacs-events--readings nil
  "Current Host reading records by session id, nil until a baseline arrives.")

(declare-function dsh-emacs--schedule-reading "dsh-emacs" (&rest _))

(defun dsh-emacs-events--reset-readings ()
  "Detach the current Host's reading reminders and focus observer."
  (when dsh-emacs-events--readings
    (setq dsh-emacs-events--readings nil)
    (remove-function after-focus-change-function #'dsh-emacs--schedule-reading)))

(defun dsh-emacs-events--reading-frame (frame)
  "Apply one decoded mux FRAME from the independent reading stream."
  (if (equal (dsh-protocol-mux-frame-type frame) "item")
      (pcase-let ((`(,kind . ,records)
                   (dsh-protocol-reading-frame--from-alist
                    (dsh-protocol-mux-frame-value frame))))
        (when (eq kind 'baseline)
          (unless dsh-emacs-events--readings
            (add-function :after after-focus-change-function
                          #'dsh-emacs--schedule-reading))
          (setq dsh-emacs-events--readings (make-hash-table :test #'equal)))
        (when dsh-emacs-events--readings
          (dolist (record records)
            (puthash (dsh-protocol-reading-id record) record
                     dsh-emacs-events--readings))
          (dsh-emacs--schedule-reading))
        (dsh-emacs-events--host-repaint
         nil (and (eq kind 'changed)
                  (mapcar #'dsh-protocol-reading-id records))))
    ;; An unavailable optional stream must not take the core down with it.
    (dsh-emacs-events--reset-readings)
    (message "Session reading reminders unavailable: %s"
             (dsh-emacs-rpc-error-text (dsh-protocol-mux-frame-error frame)))
    (dsh-emacs-events--host-repaint)))

(defun dsh-emacs-events--host-dispatch (process json)
  "Route one decoded `/api/remote.mux' message from PROCESS.
Route reading and feature streams by id before the other core streams.
The control, workspace and event streams send server frames as
`item' (value = a control/workspace/$events logical frame), `error' or
`end'; the logical frame `type' routes to the shared caches and chat
buffers (see `dsh-emacs-events--host-item').  Frames from a retired
`workspace/follow' stream are dropped, and an `end' frame only triggers
transport recovery when it belongs to the active `session/control' or
`$events' stream."
  (condition-case err
      (let* ((frame (dsh-protocol-mux-frame--from-alist
                     (dsh-protocol-read-json json)))
             (type (dsh-protocol-mux-frame-type frame))
             (stream-id (dsh-protocol-mux-frame-stream-id frame))
             (streams (and (processp process)
                           (process-get process 'dsh-emacs-host-streams)))
             (endpoint (cdr (assoc stream-id streams))))
        (pcase type
          ((guard (and (processp process)
                       stream-id
                       (equal (process-get process 'dsh-reading-stream)
                              stream-id)))
           (when (eq process dsh-emacs-events--host-process)
             (dsh-emacs-events--reading-frame frame)))
          ;; On a registered core, unknown IDs can also be late frames for
          ;; a cancelled search.  Never send them to the directory caches.
          ((guard (and stream-id (not endpoint) (processp process)
                       (or streams (process-get process 'dsh-emacs-stream-handlers))))
           (when (and (eq process dsh-emacs-events--host-process)
                      (dsh-emacs-events--process-current-p process))
             (dsh-emacs-events--dispatch-stream process frame)))
          ((guard (and (equal endpoint "workspace/follow")
                       (not (equal stream-id
                                   (process-get process
                                                'dsh-emacs-host-ws-stream-id)))
                       (member type '("item" "error" "end"))))
           nil)
          ("item"
           (dsh-emacs-events--host-item
            process (dsh-protocol-mux-frame-value frame)))
          ("error"
           (message "dsh core stream error: %S"
                    (dsh-protocol-mux-frame-error frame)))
          ("end"
           ;; A logical stream ending is not socket loss.  Only an active
           ;; core-critical stream needs transport recovery; retired
           ;; workspace/follow ends and unknown legacy ends are ignored.
           (when (member endpoint '("session/control" "$events"))
             (dsh-emacs-events--host-lost process)))
          (_ nil)))
    (error
     (if (dsh-emacs-events--socket-loss-p process err)
         (dsh-emacs-events--lost process)
       (message "dsh core event decode error: %S" err)))))

(defun dsh-emacs-events--host-item (process item)
  "Consume one logical core ITEM arriving on PROCESS.
`session/control' frames feed the queue mirrors (through the `inbox'
projection) and the other projections, `workspace/follow' frames mutate
the workspace caches, `$events' frames
carry the session list's live changes and the question/approval
waterfalls: `ready' captures the generation `clientId', `emit' delivers
`api-session/*' events, `waterfall' routes an approval/question request
to its chat buffer (passing new requests on when closed), and `cancel'
retires a pending waterfall by `eventId'."
  (pcase-let (((cl-struct dsh-protocol-core-item type (payload value))
               (dsh-protocol--struct #'dsh-protocol-core-item-p
                                     #'dsh-protocol-core-item--from-alist item)))
    (pcase type
      ((or "baseline" "replace")
       (if (dsh-protocol-workspace-list-p value)
           (progn
             (dsh-emacs-events--host-workspace-baseline value)
             (dsh-emacs-events--host-frame-record (list :replace-workspaces value))
             (when (and (equal type "baseline") (processp process))
               (process-put process 'dsh-workspace-baseline t)))
         (dsh-emacs-events--host-control-baseline process value)
         (when (processp process) (process-put process 'dsh-control-baseline t))))
      ("projection"
       ;; Only list consumers request a paint.  A chat-only update must
       ;; also leave any pending activity repaint on its original timer.
       (pcase (let ((dsh-emacs-events--defer-host-repaint 'collect))
                (dolist (projection value)
                  (dsh-emacs-events--host-apply-projection process projection))
                dsh-emacs-events--defer-host-repaint)
         ('collect nil)
         ('t (dsh-emacs-events--host-repaint))
         (ids (dsh-emacs-events--host-repaint nil ids))))
      ("upsert"
       (when value
         (dsh-emacs-events--host-upsert-workspace value)
         (dsh-emacs-events--host-frame-record (list :upsert-workspace value))))
      ("remove"
       (dsh-emacs-events--host-remove-workspace value)
       (dsh-emacs-events--host-frame-record (list :remove-workspace value)))
      ("environment"
       (when value
         (dsh-emacs-events--host-upsert-environment value)
         (dsh-emacs-events--host-frame-record (list :upsert-environment value))))
      ("environmentRemoved"
       (when value
         (dsh-emacs-events--host-remove-environment value)
         (dsh-emacs-events--host-frame-record
          (list :remove-environment value))))
      ("order"
       (dsh-emacs-events--host-reorder-workspaces value)
       (dsh-emacs-events--host-frame-record (list :reorder-workspaces value)))
      ("archived"
       (dsh-emacs-events--host-set-archived value)
       (dsh-emacs-events--host-frame-record (list :set-archived value))
       (dsh-emacs-events--host-repaint))
      ("pinned"
       (dsh-emacs-events--host-set-pinned value)
       (dsh-emacs-events--host-frame-record (list :set-pinned value))
       (dsh-emacs-events--host-repaint))
      ("ready"
       ;; $events ready: this generation's clientId.  Each reconnect yields a
       ;; new generation/clientId; the old generation's still-queued waterfalls
       ;; can no longer be answered meaningfully, so retire them.
       (when value
         (when (and dsh-emacs-events--client-id
                    (not (equal value dsh-emacs-events--client-id)))
           (dsh-emacs--waterfall-generation-retired))
         (setq dsh-emacs-events--client-id value)))
      ("emit"
       (pcase-let (((cl-struct dsh-protocol-session-notice
                               name session-id (value payload)) value))
         (pcase name
           ("api-session/added"
            (when (listp payload)
              (dsh-emacs-events--host-session-added payload)
              (dsh-emacs-events--host-frame-record
               (list :session-added payload))))
           ("api-session/removed"
            (dsh-emacs-events--host-session-removed session-id)
            (dsh-emacs-events--host-frame-record
             (list :session-removed session-id)))
           ("api-session/status"
            (when session-id
              (dsh-emacs-events--host-session-status session-id payload)
              (dsh-emacs-events--host-frame-record
               (list :session-status session-id payload))))
           ("api-session/error"
            ;; The host emits this for every agent error, including a failed
            ;; turn.  The renderer decides whether it is a live out-of-turn
            ;; notice or superseded by a turn's durable failure row.  This
            ;; notice has no sequence and must not replay during refresh.
            (when (and (stringp session-id) (stringp payload))
              (when-let* ((chat (dsh-emacs-events--chat-buffer session-id))
                          ((buffer-live-p chat)))
                (with-current-buffer chat
                  (dsh-emacs-render-session-error payload)))))
           ("api-session/activity"
            (when session-id
              (dsh-emacs-events--host-session-activity session-id payload)
              (dsh-emacs-events--host-frame-record
               (list :session-activity session-id payload))))
           (_ nil))))
      ("waterfall"
       ;; Approval / question waterfalls arrive on `$events' and are answered
       ;; via POST /api/$events/result (see `dsh-emacs--events-result-async' in
       ;; dsh-emacs-interaction.el).  Resolve before decoding the request.
       (pcase-let* (((cl-struct dsh-protocol-waterfall
                                (name event-name) event-id agent-id request) value)
                    (chat (and agent-id
                               (dsh-emacs-events--chat-buffer agent-id))))
         (if (not (and event-id (buffer-live-p chat)))
             ;; Pass new requests on, but keep deliveries already claimed
             ;; before this chat closed.
             (when (and event-id dsh-emacs-events--client-id
                        (not (dsh-emacs--question-find event-id))
                        (not (dsh-emacs--approval-find event-id)))
               (dsh-emacs--events-result-async
                dsh-emacs-events--client-id event-id
                (dsh-protocol-events-next-outcome)
                (lambda (_ok _value) nil)))
           (pcase event-name
             ("approval/request"
              (dsh-emacs--approval-requested
               chat event-id agent-id
               (dsh-protocol-approval-request--from-alist request)))
             ("user-questions/request"
              (pcase-let (((cl-struct dsh-protocol-question-request
                                      questions wait timeout-id)
                           (dsh-protocol-question-request--from-alist request)))
                (dsh-emacs--question-requested
                 chat event-id agent-id questions wait timeout-id)))
             (_ nil)))))
      ("cancel"
       ;; Waterfall retirement: drop any still-queued question/approval frame
       ;; for EVENT-ID (replay of the same waterfall never re-asks it).
       (when value
         (dsh-emacs--question-cancelled value)
         (dsh-emacs--approval-cancelled value)))
      ;; Background jobs use the job namespace's own streams.
      (_ nil))
    (when (and (memq dsh-emacs--connection-status '(initial connected))
               (eq dsh-emacs--connection-session-status 'stale)
               (eq process dsh-emacs-events--host-process)
               (dsh-emacs-events--host-baselines-ready-p))
      (dsh-emacs-list-sessions--fetch))))

(defun dsh-emacs-events--chat-buffer (session-id)
  "Live chat buffer of SESSION-ID, or nil."
  (and (hash-table-p dsh-emacs--chat-buffers)
       (gethash session-id dsh-emacs--chat-buffers)))

(defun dsh-emacs-events--host-set-pinned (ids)
  "Replace the complete pin order with IDS from the workspace stream."
  (let ((ranks (make-hash-table :test #'equal)))
    (cl-loop for id in ids for rank from 0 do (puthash id rank ranks))
    (setq dsh-emacs--pinned-sessions ranks)))

(defun dsh-emacs-events--host-workspace-baseline (baseline)
  "Replace registry caches from a workspace BASELINE or a live replacement."
  (pcase-let (((cl-struct dsh-protocol-workspace-list items
                         archived-session-ids pinned-session-ids environments)
               baseline))
    (setq dsh-emacs--workspaces items)
    (dsh-emacs--install-environments environments)
    (dsh-emacs-events--host-set-pinned pinned-session-ids)
    (dsh-emacs-events--host-set-archived archived-session-ids)
    (dsh-emacs-events--host-repaint)))

(defun dsh-emacs-events--apply-agent-team (session-id value)
  "Apply live decoded Agent Team VALUE to SESSION-ID's chat.
Record VALUE in any active snapshot slot, including an explicit nil clear,
so the older follow snapshot cannot replace this newer state."
  (let ((slot (assoc session-id dsh-emacs-events--snapshot-team-slots)))
    (when slot (setcdr slot value)))
  (let ((chat (dsh-emacs-events--chat-buffer session-id)))
    (when (buffer-live-p chat)
      (with-current-buffer chat
        (dsh-emacs-team-apply value)))))

(defun dsh-emacs-events--host-control-baseline (process value)
  "Seed the projection caches from a `session/control' baseline VALUE.
Decode and apply each session in wire order.  Subagent cells land as one
batch before Plan/questions and the remaining projections; repaint only
after every session has been applied."
  (let ((dsh-emacs-events--defer-host-repaint t))
    (when (and (processp process) (not dsh-emacs--subagent-host-live))
      (dsh-emacs-subagent-host-reset t))
    (dolist (entry (dsh-protocol-control-baseline--from-alist value))
      (pcase-let (((cl-struct dsh-protocol-control-session
                             session-id subagents projections)
                  (dsh-protocol-control-session--from-alist entry)))
        (dsh-emacs-subagent-apply session-id subagents)
        (dolist (projection projections)
          (dsh-emacs-events--host-apply-projection process projection))
        ;; A replacement baseline omits a projection that is no longer
        ;; registered or supported; clear any chat-local Agent Team mirror.
        (unless (cl-find 'agent-team projections
                         :key #'dsh-protocol-projection-key)
          (dsh-emacs-events--apply-agent-team session-id nil)))))
  (dsh-emacs-events--host-repaint))

(defun dsh-emacs-events--host-apply-projection (process projection)
  "Apply a decoded control PROJECTION arriving on PROCESS.
Legacy fixtures may supply a wire update frame.  Buffer-local projections
only reach their session's live chat; other cells update the shared caches."
  (pcase-let (((cl-struct dsh-protocol-projection session-id key value update-p)
               (dsh-protocol--struct
                #'dsh-protocol-projection-p
                #'dsh-protocol-projection--from-alist projection)))
    (when session-id
      (pcase key
        ('subagent-cell
         (dsh-emacs-subagent-apply session-id (list value)))
        ('context-pressure
         (dsh-emacs--events-apply-context-projection session-id value))
        ('permissions
         (dsh-emacs--events-apply-permission-projection session-id value))
        ('model-selection
         (dsh-emacs-events--apply-model-projection session-id value)
         (when value
           (dolist (slot dsh-emacs-events--snapshot-model-slots)
             (when (equal session-id (car slot)) (setcdr slot value)))))
        ('goal
         (dsh-emacs-events--apply-goal-projection session-id value))
        ('agent-team
         (when update-p
           (dsh-emacs-events--apply-agent-team session-id value)))
        ('continuation
         (when-let* ((chat (dsh-emacs-events--chat-buffer session-id))
                     ((buffer-live-p chat)))
           (with-current-buffer chat
             (dsh-emacs--refresh-continuation value))))
        ('plan
         (let ((chat (dsh-emacs-events--chat-buffer session-id)))
           (when (buffer-live-p chat)
             (with-current-buffer chat
               (dsh-emacs-modeline-set-plan value)))))
        ('inbox
         ;; Keep closed sessions current too.  Process ownership prevents a
         ;; replacement connection from seeding chats with an old snapshot.
         (when (processp process)
           (let ((inboxes (or (process-get process 'dsh-emacs-inboxes)
                              (make-hash-table :test #'equal))))
             (process-put process 'dsh-emacs-inboxes inboxes)
             ;; Queue actions may mutate the chat's items optimistically.
             (puthash session-id
                      (mapcar #'copy-dsh-protocol-queue-item value) inboxes)))
         (let ((chat (dsh-emacs-events--chat-buffer session-id)))
           (when (buffer-live-p chat)
             (dsh-emacs-queue-apply chat process value))))
        ('user-questions
         (let ((chat (dsh-emacs-events--chat-buffer session-id)))
           (when (buffer-live-p chat)
             (with-current-buffer chat
               (dsh-emacs--session-questions-apply value)))))
        ('title
         (when (and value (not (string-empty-p value)))
           (dsh-emacs-events--apply-title nil session-id value)
           (dsh-emacs-events--host-frame-record
            (list :apply-title session-id value))))))))

(defun dsh-emacs-events--apply-goal-projection (session-id goal)
  "Apply decoded GOAL to SESSION-ID's live chat buffer.
Render the Composer Goal Row there (hidden when GOAL is nil).
Unlike the ctx/title consumers this touches only
the session's own chat buffer — the Goal Row is composer chrome, not list or
mode-line state."
  (when (and (boundp 'dsh-emacs--chat-buffers)
             (hash-table-p dsh-emacs--chat-buffers))
    (let ((buf (gethash session-id dsh-emacs--chat-buffers)))
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (dsh-emacs-composer-set-goal goal))))))

(defun dsh-emacs-events--host-session-activity (session-id updated-at)
  "Advance SESSION-ID's cached activity time to UPDATED-AT and repaint roots.
Ignore older or repeated timestamps, including refresh replay over a newer
snapshot.  UPDATED-AT is the host's timestamp in milliseconds."
  (let ((item (dsh-emacs--chat-session-item session-id)))
    (when (and item (> updated-at (or (dsh-protocol-session-updated-at item) 0)))
      (setf (dsh-protocol-session-updated-at item) updated-at)
      (dsh-emacs--sessions-promote item)
      ;; Only top-level rows are sorted by time.  Children follow their
      ;; catalog order and display activity in place of a timestamp.
      (unless (member (dsh-protocol-session-origin item) '("subagent" "side"))
        (dsh-emacs-events--host-repaint t)))))

(defun dsh-emacs-events--host-schedule-reconnect ()
  "Schedule one core reconnect while a list or chat still needs it.
One-shot and idempotent: a drop and a failed connect never stack parallel
timers, and the timer does nothing once the last owner is gone."
  (unless (timerp dsh-emacs-events--host-reconnect-timer)
    (let ((timer nil))
      (setq timer
            (run-at-time 1 nil
                         (lambda ()
                           (when (eq timer dsh-emacs-events--host-reconnect-timer)
                             (setq dsh-emacs-events--host-reconnect-timer nil)
                             (when (dsh-emacs-events--host-needed-p)
                               (dsh-emacs-events-host-connect))))))
      (setq dsh-emacs-events--host-reconnect-timer timer))))

(defun dsh-emacs-events--retire-host-actions ()
  "Withdraw actions authorized by the previous core connection."
  (dsh-emacs--waterfall-generation-retired)
  (maphash (lambda (_id chat)
             (when (buffer-live-p chat)
               (with-current-buffer chat
                 (dsh-emacs--refresh-continuation :reset))))
           dsh-emacs--chat-buffers))

(defun dsh-emacs-events--host-lost (process)
  "Handle a closed core-stream PROCESS: reset and schedule reconnect.
PROCESS need not be the current owner: a socket from before a reload can
outlive its ownership, and losing it must still reconnect while the list or
a chat needs the stream."
  (when (dsh-emacs-events--process-current-p process)
    (process-put process 'dsh-emacs-event-retired t)
    (when (eq process dsh-emacs-events--host-process)
      (dsh-emacs-events--host-health-stop)
      (setq dsh-emacs-events--host-ready nil
            dsh-emacs-events--client-id nil)
      (dsh-emacs-events--reset-readings)
      (when (memq dsh-emacs--connection-status '(initial connected))
        (setq dsh-emacs--connection-session-status 'stale))
      (dsh-emacs-subagent-host-reset)
      (dsh-emacs-events--retire-host-actions))
    (when (and (not (dsh-emacs-events-host-connected-p))
               (dsh-emacs-events--host-needed-p))
      (dsh-emacs-events--host-schedule-reconnect))
    (dsh-emacs-events--retire-process process)
    (when (eq process dsh-emacs-events--host-process)
      (setq dsh-emacs-events--host-process nil))))

(defun dsh-emacs-events--host-retire-stale-peer ()
  "Retire the core stream after the login Peer that owns it is stale.
`$events' binds its client id to the login Peer that opened the
stream.  A 401 drops the cached cookie; the next exchange creates a
new login Peer while this stream still belongs to the old one.  Its
waterfall results then fail with `gateway/interactions-forbidden'.
Treat the stream as lost so a fresh connection and client id receive
pending waterfalls again."
  (when (processp dsh-emacs-events--host-process)
    (dsh-emacs-events--host-lost dsh-emacs-events--host-process)))

(defun dsh-emacs-events--host-adoptable-process ()
  "The single live core socket that completed its handshake, or nil.
A reload can leave the previous build's socket live under a renamed
ownership variable.  Only one such socket can be adopted: its `$events'
client id must still be the one this build holds, so two candidates are
ambiguous and force a rebuild."
  (let (found)
    (catch 'one
      (dolist (process (process-list))
        (when (and (process-get process 'dsh-emacs-host-stream)
                   (dsh-emacs-events--process-current-p process)
                   (process-live-p process)
                   (process-get process 'dsh-emacs-event-ready)
                   (process-get process 'dsh-emacs-host-ws-stream-id))
          (if found
              (throw 'one nil)
            (setq found process))))
      found)))

(defun dsh-emacs-events--host-reap ()
  "Close core sockets that are no longer the client-wide connection.
A reload can leave sockets from before the shared-connection design; only
`dsh-emacs-events--host-process' may stay live, so a stale socket cannot
keep answering waterfalls with an outdated client id."
  (dolist (process (process-list))
    (when (and (process-get process 'dsh-emacs-host-stream)
               (not (eq process dsh-emacs-events--host-process))
               (process-live-p process))
      (dsh-emacs-events--retire-process process))))

(defun dsh-emacs-events-host-restore ()
  "Re-establish ownership of the client-wide core stream after a reload.
A reload that renames the ownership variables leaves the previous build's
socket live but unowned; nothing else reconnects on reload.  Adopt that
socket when it completed the core handshake, otherwise close the leftovers
and rebuild the connection from the list or live chat that needs it."
  (cond
   ((not (dsh-emacs-events--host-needed-p)) nil)
   ((dsh-emacs-events-host-connected-p) (dsh-emacs-events--host-reap))
   ((when-let* ((legacy (dsh-emacs-events--host-adoptable-process)))
      (setq dsh-emacs-events--host-process legacy
            dsh-emacs-events--host-ready t)
      (dsh-emacs-events--host-reap)
      t))
   (t
    (dsh-emacs-events--host-reap)
    (dsh-emacs-events-host-connect))))

(defun dsh-emacs-events-host-connected-p ()
  "Non-nil when the client's core stream is already live.
A live process covers a handshake still in flight: keeping it preserves the
work already done instead of starting the connect over."
  (and (processp dsh-emacs-events--host-process)
       (dsh-emacs-events--process-current-p dsh-emacs-events--host-process)
       (process-live-p dsh-emacs-events--host-process)))

(defvar dsh-emacs-events--workspace-drafts nil
  "Drafts using the core stream to resolve a project workspace.")

(defun dsh-emacs-events--release-workspace-draft ()
  "Release the draft's core stream ownership on close or activation."
  (setq dsh-emacs-events--workspace-drafts
        (delq (current-buffer) dsh-emacs-events--workspace-drafts))
  ;; Activation registers the chat before changing its major mode.
  (unless (dsh-emacs-events--host-needed-p)
    (dsh-emacs-events-host-disconnect)))

(defun dsh-emacs-events--host-needed-p (&optional except)
  "Return non-nil while a connection, UI or live interaction needs the core stream.
EXCEPT is a buffer releasing ownership on death or a major mode change."
  (or dsh-emacs--connection-attempt
      dsh-emacs-events--workspace-drafts
      (eq dsh-emacs--connection-status 'connected)
      dsh-emacs--question-queue
      dsh-emacs--approval-queue
      (when-let* ((name (bound-and-true-p dsh-emacs--sessions-buffer))
                  (buffer (get-buffer name))
                  ((buffer-live-p buffer))
                  ((not (eq buffer except))))
        (with-current-buffer buffer (derived-mode-p 'dsh-emacs-session-mode)))
      (and (boundp 'dsh-emacs--chat-buffers)
           (hash-table-p dsh-emacs--chat-buffers)
           (catch 'found
             (maphash (lambda (_id buf)
                        (when (and (buffer-live-p buf)
                                   (not (eq buf except)))
                          (throw 'found t)))
                      dsh-emacs--chat-buffers)
             nil))))

(defun dsh-emacs-events--host-maybe-disconnect ()
  "Close the core stream if this buffer was its last owner.
Pending questions and approvals retain it even when their chat is closed."
  (unless (dsh-emacs-events--host-needed-p (current-buffer))
    (dsh-emacs-events-host-disconnect)))

(defun dsh-emacs-events--host-health-tick ()
  "Drop the core socket while its WebSocket handshake stays incomplete.
A `:nowait' socket can remain `open' while its filter never runs.  Deleting
it lets the sentinel retire the connection and schedule a fresh connect;
stop once the handshake is ready or the socket is gone."
  (condition-case err
      (let ((process dsh-emacs-events--host-process))
        (if (and (processp process)
                 (dsh-emacs-events--process-current-p process)
                 (process-live-p process)
                 (not dsh-emacs-events--host-ready))
            (progn
              (dsh-emacs-events--host-health-stop)
              (delete-process process))
          (dsh-emacs-events--host-health-stop)))
    (error
     (message "dsh: core handshake health check error (loop continues): %S" err))))

(defun dsh-emacs-events--host-health-start ()
  "Start the core connect-handshake health check."
  (dsh-emacs-events--host-health-stop)
  (let ((timer nil))
    (setq timer
          (run-with-timer
           2 2 (lambda ()
                 (when (eq timer dsh-emacs-events--host-health-timer)
                   (dsh-emacs-events--host-health-tick)))))
    (setq dsh-emacs-events--host-health-timer timer)))

(defun dsh-emacs-events--host-health-stop ()
  "Cancel the core connect-handshake health check."
  (when (timerp dsh-emacs-events--host-health-timer)
    (cancel-timer dsh-emacs-events--host-health-timer))
  (setq dsh-emacs-events--host-health-timer nil))

(defun dsh-emacs-events-host-connect ()
  "Connect the client's core stream to dsh's `/api/remote.mux'.
The core connection is client-wide, not list-owned: the session list or
any live chat ensures it, so a chat opened directly still receives
`session/control' queue projections and `$events' question/approval
waterfalls.  It opens the control, workspace, event and reading streams
after the handshake
\(`dsh-emacs-events--host-open') and repaints the list when it is open.

Already connected is a no-op: opening the list and every chat activation
call this, and a live stream (handshake included) must not be torn down
and re-handshaken.  A dropped connection clears
`dsh-emacs-events--host-process' first (see
`dsh-emacs-events--host-lost'), so the reconnect path still connects.

Socket creation is failure-contained: `open-network-stream' can signal
synchronously (unresolvable host, malformed `dsh-emacs-base-url').  The
error is reported and a retry armed instead of propagating, so a caller's
chat activation still reaches its `session/follow' connect — the same
contract as `dsh-emacs-events-connect'."
  (dsh-emacs--server-capture-owner)
  (when (derived-mode-p 'dsh-emacs-draft-mode)
    (cl-pushnew (current-buffer) dsh-emacs-events--workspace-drafts)
    (add-hook 'kill-buffer-hook #'dsh-emacs-events--release-workspace-draft nil t)
    (add-hook 'change-major-mode-hook
              #'dsh-emacs-events--release-workspace-draft nil t))
  (dsh-emacs-events--host-reap)
  (unless (dsh-emacs-events-host-connected-p)
    (dsh-emacs-events-host-disconnect)
    (let ((process nil)
          (owner (dsh-emacs--server-capture-owner))
          (dsh-emacs--server-sync-active t))
      (condition-case err
          (when (and (bound-and-true-p dsh-emacs-base-url)
                     (not (string-empty-p dsh-emacs-base-url)))
            (let* ((url (url-generic-parse-url dsh-emacs-base-url))
                   (host (url-host url))
                   (port (or (url-port url)
                             (if (equal (url-type url) "https") 443 80))))
              (when (and host port)
                (let ((stream-buffer (get-buffer-create " *dsh-host*")))
                  (with-current-buffer stream-buffer
                    (set-buffer-multibyte nil))
                  (setq process
                        (let ((url-proxy-services nil))
                          (open-network-stream
                           "dsh-host" stream-buffer host port
                           :type (if (equal (url-type url) "https")
                                     'tls 'plain)
                           :nowait t)))
                  (process-put process 'dsh-server-owner owner)
                  (with-current-buffer (process-buffer process)
                    (setq-local dsh-emacs--server-buffer-owner owner))
                  (set-process-query-on-exit-flag process nil)
                  ;; Keep CRLF handshake bytes untouched.  Without this the
                  ;; process coding system is inferred as nil (the stream
                  ;; buffer is converted to unibyte BEFORE opening, unlike the
                  ;; mux connect), and Emacs then folds the response's CRLF
                  ;; line endings to LF, so `\r\n\r\n' never matches and
                  ;; the handshake never completes.  `no-conversion'
                  ;; preserves the raw bytes so `dsh-emacs-events--filter'
                  ;; sees the exact HTTP/1.1 101 upgrade response.
                  (set-process-coding-system process 'no-conversion
                                             'no-conversion)
                  (process-put process 'dsh-emacs-host-stream t)
                  (dsh-emacs-events--reset-frame-input process)
                  (process-put process 'dsh-emacs-event-ready nil)
                  ;; Reuse the mux sentinel: it routes by the host-stream
                  ;; property to `dsh-emacs-events--host-lost', and the
                  ;; handshake path is taken from the process property
                  ;; (defaults to /api/remote.mux).  Bytecode delegates, as
                  ;; with the mux (native subrs are not reliably invoked as
                  ;; `:nowait' filters on this build).
                  (set-process-filter process dsh-emacs-events--filter-fn)
                  (set-process-sentinel process dsh-emacs-events--sentinel-fn)
                  (setq dsh-emacs-events--host-process process
                        dsh-emacs-events--host-ready nil)
                  (dsh-emacs-events--host-health-start)))))
        (error
         (when (and (processp process) (process-live-p process))
           (delete-process process))
         (message "dsh: core stream connect failed: %S" err)
         (dsh-emacs-events--host-schedule-reconnect))))))

(defun dsh-emacs-events--host-open (process)
  "Open the core logical streams on PROCESS after its handshake.
`session/control' and `workspace/follow' carry the whole-host control and
workspace state.  `$events' broadcasts host events and waterfalls.
`sessionStatus/follow' tracks reading reminders independently.
Each stream uses a fresh stream id.  The `workspace/follow'
stream id is recorded on PROCESS so a later re-baseline
(`dsh-emacs-events--core-workspace-rebaseline') can retire it before
re-opening (never two live workspace streams on one socket)."
  (when (and (process-live-p process)
             (dsh-emacs-events--process-current-p process))
    ;; A new Host generation may replay a Session in a new sequence space.
    ;; Drop the previous cuts before its baselines and increments arrive.
    (maphash (lambda (_session-id chat)
               (when (buffer-live-p chat)
                 (with-current-buffer chat
                   (dsh-emacs-modeline-set-plan nil)
                   (dsh-emacs--refresh-continuation :reset)
                   (dsh-emacs--session-questions-apply nil))))
             dsh-emacs--chat-buffers)
    (process-put process 'dsh-emacs-host-streams nil)
    (cl-loop for endpoint in '("session/control" "workspace/follow" "$events"
                               "sessionStatus/follow")
             for stream-id = (dsh-emacs-events--stream-id)
             for json = (dsh-protocol-mux-open-json stream-id endpoint nil)
             do (process-put process 'dsh-emacs-host-streams
                             (append (process-get process 'dsh-emacs-host-streams)
                                     (list (cons stream-id endpoint))))
             when (equal endpoint "workspace/follow")
             do (process-put process 'dsh-emacs-host-ws-stream-id stream-id)
             when (equal endpoint "sessionStatus/follow")
             do (process-put process 'dsh-reading-stream stream-id)
             always (dsh-emacs-events--send
                     process (dsh-emacs-events--frame 1 json)))))

(defun dsh-emacs-events--core-workspace-rebaseline ()
  "Ask the core connection to resend the `workspace/follow' baseline.
The 0.1.2 protocol has no `workspace/list' RPC: a re-baseline re-opens the
`workspace/follow' stream on the live core socket, whose fresh baseline
seeds workspaces, archives and pins.  Because `dsh-emacs-events--host-item'
dispatches on logical frame type and ignores `streamId', a second live
`workspace/follow' stream would feed the same caches as the one opened at
connect — a stale `order'/'remove' from the retired stream could revert a
newer reorder.  The prior stream is therefore cancelled first (its frames
are dropped once the host closes it), then a fresh one is opened and its
id recorded.  Returns non-nil when a READY core process existed and the
request was sent; a process still in its handshake returns nil, so the
caller can leave the baseline to `dsh-emacs-events--host-open' instead of
writing mux frames into the unfinished upgrade."
  (let ((proc dsh-emacs-events--host-process))
    (when (and (processp proc) (process-live-p proc)
               (dsh-emacs-events--process-current-p proc)
               dsh-emacs-events--host-ready)
      ;; Retire the workspace/follow stream opened at connect (or by the last
      ;; re-baseline) so exactly one live workspace stream feeds the caches.
      (let ((old (process-get proc 'dsh-emacs-host-ws-stream-id)))
        (when (or (not old)
                  (dsh-emacs-events--send
                   proc (dsh-emacs-events--frame
                         1 (dsh-protocol-mux-cancel-json old))))
          (let* ((stream-id (dsh-emacs-events--stream-id))
                 (json (dsh-protocol-mux-open-json
                        stream-id "workspace/follow" nil)))
            (when (dsh-emacs-events--send
                   proc (dsh-emacs-events--frame 1 json))
              (process-put proc 'dsh-emacs-host-streams
                           (append (process-get proc 'dsh-emacs-host-streams)
                                   (list (cons stream-id "workspace/follow"))))
              (process-put proc 'dsh-emacs-host-ws-stream-id stream-id)
              t)))))))

(defun dsh-emacs-events-host-disconnect ()
  "Disconnect the client's core stream without scheduling recovery.
Clear its client id and transport queues.  A failed close handler retains
the retired process handle so another call can finish cleanup."
  (when (timerp dsh-emacs-events--host-reconnect-timer)
    (cancel-timer dsh-emacs-events--host-reconnect-timer))
  (setq dsh-emacs-events--host-reconnect-timer nil)
  (dsh-emacs-events--host-health-stop)
  (dsh-emacs-events--host-repaint-cancel)
  (let ((process dsh-emacs-events--host-process))
    (setq dsh-emacs-events--host-ready nil
          dsh-emacs-events--client-id nil)
    (dsh-emacs-events--reset-readings)
    (dsh-emacs-events--retire-process process)
    (when (eq process dsh-emacs-events--host-process)
      (setq dsh-emacs-events--host-process nil))
    (when process (dsh-emacs-subagent-host-reset))
    (dsh-emacs-events--retire-host-actions)))

(defvar dsh-emacs-events--retiring-processes nil
  "Transport handles retained across failed connection cleanup.")

(defun dsh-emacs-events--disconnect-state ()
  "Clear service-wide event replay state after all streams are closed."
  (dolist (process (process-list))
    (when (or (process-get process 'dsh-emacs-host-stream)
              (process-get process 'dsh-emacs-chat-buffer))
      (cl-pushnew process dsh-emacs-events--retiring-processes)))
  (while dsh-emacs-events--retiring-processes
    (dsh-emacs-events--retire-process (car dsh-emacs-events--retiring-processes))
    (pop dsh-emacs-events--retiring-processes))
  (dsh-emacs-events-host-disconnect)
  (setq dsh-emacs--host-refresh-depth 0 dsh-emacs--host-refresh-frames nil
        dsh-emacs-events--snapshot-model-slots nil
        dsh-emacs-events--snapshot-team-slots nil))

(provide 'dsh-emacs-events)

;;; dsh-emacs-events.el ends here
