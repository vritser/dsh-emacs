# Streaming performance audit

## Offline performance checks

Run from the checkout with Emacs 28.1 or later. The [driver](../scripts/dsh-benchmark.el)
and [worker](../scripts/dsh-replay.el) use built-in Elisp. No server, package
installation, Git command or network access is needed. Use trusted source
trees and baseline directories, since Emacs executes the code under test.

```sh
# One checked replay of the current tree.
emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- replay

# Choose a new directory outside the checkout. Capture before editing.
emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- baseline /tmp/dsh-before

# Run once before editing for an A/A control, then again after the change.
emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- compare /tmp/dsh-before > /tmp/dsh-aa.json
emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- compare /tmp/dsh-before > /tmp/dsh-ab.json
```

Append a source directory to any command to measure a different checkout.
For example, append the candidate's root after `compare /tmp/dsh-before`.
The default is the checkout containing the driver. Capture copies the
top-level `dsh-emacs*.el` sources and writes one checked sample to
`baseline.json`. Existing baselines are never overwritten. To promote a
candidate, capture it under a new name after reviewing its results.

Compare verifies the script and baseline source fingerprints. It times
the frozen sources (A) again alongside a fresh copy of the candidate (B).
The capture sample supplies the reference environment and stays out of the
paired statistics. Each side runs under `-Q --batch` in a new Emacs with
source files only. The six pairs run in order AB, BA, BA, AB, AB, BA.
Check the A/A control for machine noise before interpreting small changes.

| Scenario | Timed work | Additional checks |
|---|---|---|
| `control`, `hidden` | Ten pressure updates in a 500-session directory, with no list or a hidden list | Check the chat pressure and list text. Count renders in a separate burst. A title received while hidden must appear on return |
| `snapshot` | One packed record with 5,000 deltas and 10,000 characters | Include final flush and explicitly run pending Markdown work |
| `split` | One unmasked WebSocket text frame with 512 KiB of JSON padding in nine reads | Count read pauses and require pacing after the complete frame |
| `stream` | 240 indexed bilingual deltas in 48 five-frame reads | Count pauses and bursts with deferred text. Check timers before forcing queued writes |

Both wire workloads replay bytes through the real chat filter on a local
pipe after seeding the handshake and attempt. They exercise parsing,
JSON decoding, ordered dispatch and rendering. Read resumes, dispatch
continuations and pending writes run immediately. Text scenarios check the
exact reply, draft, revision, next index, durable cursor and pending work.
The default probe measures synchronous cost. It excludes network waits,
timer delays, input latency, window layout and animation. A reduction in
deferred writes alone does not establish a reduction in elapsed time.

### Session list updates during subagent work

A separate local comparison of `dfe1b23` and the
[deferred repaint change](../postmortem/242-hidden-session-list.md)
used Emacs 31.1.50 on macOS. Each fresh interpreted process held 1,325
synthetic sessions, a warm 607-line list and one expanded running child.
The table shows median elapsed time for 12 successive projection batches
across four pairs with alternating order. Each batch advanced the sequence.
The test used `gc-cons-threshold` 800000 and `gc-cons-percentage` 0.1.

| Update | Before (ms) | After (ms) | List renders before → after |
|---|---:|---:|---:|
| Hidden, token usage | 1,411 | 0.38 | 12 → 0 |
| Displayed, token usage | 1,275 | 0.45 | 12 → 0 |
| Displayed, elapsed time | 1,221 | 0.42 | 12 → 0 |
| Hidden, title including return | 1,237 | 106 | 12 → 1 |
| Displayed, title | 1,344 | 1,209 | 12 → 12 |

Hidden usage updates allocated 7,201 cons cells, down from 4,635,498.
The run checked cached values, unchanged row text and properties for metrics,
and the latest title after switching back. With GC deferred, displayed title
updates took 219 ms before and 220 ms after. At that point each displayed
title change still required a full list render. These batch times exclude
network and GUI input delays.

### Incremental session rows

The baseline includes [242](../postmortem/242-hidden-session-list.md).
The candidate adds [row updates](../postmortem/243-live-session-rows.md).
Both ran under Emacs 31.1.50 on macOS with interpreted sources,
`gc-cons-threshold` set to 800,000 and `gc-cons-percentage` set to 0.1.

In a fresh graphical Emacs, one window showed the parent chat and another
showed the 607-line session list with the parent and child in view. Each
step toggled the child's running status through the host event handler,
executed the chat's bound movement command and forced redisplay. After
two warmup steps each run moved down 12 lines and back up 12. Three pairs
ran in order AB, BA, AB. These are synthetic events with no live service.

| GUI measurement with the default 50 ms coalescing window | Before | After |
|---|---:|---:|
| Single step, median | 1.09 ms | 0.98 ms |
| Single step, P95 | 148.94 ms | 2.84 ms |
| Sum of 24 steps | 343.14 ms | 36.18 ms |
| Whole run including a final 150 ms wait and checks | 576.65 ms | 197.93 ms |
| Full renders including the trailing timer | 3 | 0 |
| Garbage collections including the trailing timer | 17 | 0 |

Single-step statistics pool 72 samples per version. Other figures are
medians across three runs. The timed steps exclude the final wait used to
drain the trailing timer. All runs checked movement, viewport and focus
at every step, then verified the parent dot, child status, original chat
position and absence of pending work. The main gain was in the slow steps.

With coalescing disabled for both versions, every step had to publish the
new state immediately. The 24 steps took 3,025.57 → 69.39 ms, with 24 → 0
full renders and 133 → 1 garbage collections. This run checked both rows
after each update. These timings include the event handler and synchronous
redisplay. They exclude physical keyboard, network and server delays.

A separate batch replay over 1,325 synthetic sessions counted row visits
for 12 uncoalesced updates. A root title or status change took 7,212 → 12
visits. Child status took 7,212 → 24 visits, including the parent. A title
in Recents and its workspace took 7,188 → 24 visits. That fixture used
fewer roots to keep the list at 607 lines. Hidden usage and elapsed-time
updates stayed at zero visits. The replay compared text and properties
against a cold full render and checked command targets and focus.

### Chat redisplay

At `cac6441` a hidden list already skipped row updates. To isolate
[mode-line redraws](../postmortem/244-subagent-redisplay.md), a graphical
Emacs 31.1.50 on macOS alternated the old and new functions in the same
frame. Both versions used interpreted sources, Doom Modeline, global
current-line highlighting and no Motion Line. The parent had 11 direct
children and 480 lines of mixed Chinese and English. Its window was 87
columns wide. The second window showed either an unrelated text buffer
or the expanded session list.

Each run moved down 36 visual rows and back up 36 with the chat's keys.
The probe checked focus, window bounds and the final point and modification
tick. It measured event handling, the key and synchronous `redisplay`
separately. Checking the cached window bounds matters here.
`pos-visible-in-window-p` itself triggered extra mode-line evaluations
in a preliminary run. Status cases alternated one child's running flag
before every key with list coalescing disabled, a stress test.

| Workload | CPU per 72 steps (ms) | Cons cells during redisplay | GC count | Step P95 (ms) |
|---|---:|---:|---:|---:|
| Child running, no status traffic | 361 → 356 | 247,501 → 189,898 | 4 → 3 | 25.69 → 25.88 |
| Child starts and stops, list hidden | 503 → 427 | 467,835 → 295,469 | 9 → 7 | 25.08 → 24.33 |
| Child starts and stops, list displayed | 729 → 714 | 497,413 → 439,728 | 12 → 11 | 28.69 → 26.67 |

Medians cover six pairs in order AB, BA, BA, AB, AB, BA. P95 pools all
432 wall-clock samples per version and workload. With status traffic and
the list hidden, the other window's mode line went from 72 evaluations to
zero. The biggest reductions were in allocation and unnecessary redraws.
Wall-clock times varied substantially, including in separate fresh
processes. The results do not establish a consistent improvement in tail
latency. They exclude network traffic and physical screen presentation.

To isolate current-line highlighting with the stock global mode enabled,
evaluate this in an existing chat with `M-:` and repeat the same movement.
This temporarily disables the global mode's overlay in this buffer alone.

```elisp
(progn (setq-local global-hl-line-mode nil) (global-hl-line-unhighlight))
```

Restore the inherited setting with
`M-: (kill-local-variable 'global-hl-line-mode)`. In four additional runs
of the new code without status traffic, this buffer-local test lowered
the median step from 2.93 to 0.79 ms and median CPU per 72 steps from
289 to 167 ms. Both cases scrolled the window 21 times. Fonts, wrapping
and theme can change this result.

### Motion Line GUI replay

Use a graphical Emacs with GIF support. Supply the directory containing
`motion-line.el` before the command. The GUI profile freezes the engine
alongside the client, so either or both can change between A and B.
Use a new baseline when the driver or the selected worker changes.

```sh
emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- motion ../motion-line replay
emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- motion ../motion-line baseline /tmp/motion-before
# Run before editing for A/A and after editing for A/B.
emacs -Q --batch -l scripts/dsh-benchmark.el -f dsh-bench-batch -- motion ../motion-line compare /tmp/motion-before > /tmp/motion-result.json
```

The batch driver opens a fresh graphical Emacs for each observation.
Allow about two minutes for twelve sequential windows. Each
[GUI worker](../scripts/dsh-motion-replay.el) requests keyboard focus.
Leave the windows alone during the run. The worker checks visibility and
focus on redisplay, on focus changes and at phase boundaries. An unfocused
frame or a mismatch between environments invalidates the comparison.

| Phase | Measured workload |
|---|---|
| `animation` | 3.1 s of the running caption and whale in a visible chat |
| `typing` | 3.1 s including 50 timed assistant deltas and 28 scheduled self-inserts |
| `background` | 1.5 s with an unrelated buffer displayed and the running chat hidden |

The worker checks the exact draft, reply, next index and progress of
the animation after restoring the chat. It counts window redisplay hooks
and reads changed GIF indices in the native mode line. Frame gaps cover
increasing indices 8–45 to exclude the static ends of the loop. Key
latency adds timer lateness to the time from enqueue through
`post-command-hook`. Both use nearest-rank P95 and retain individual
observations. The measurements exclude hardware input, physical frame
presentation, network transport and third-party mode-line layouts.

The `typing` sample also measures allocation and startup work.
`conses` counts cons cells allocated in the process during the phase.
`gcs` and `gc-ms` give the number and total duration of collections
after the setup GC.
`first-chunk-ms` measures the first bilingual delta from entry into the
event handler through its return, including any synchronous font lookup
and layout. It excludes timer lateness and the subsequent display pass.
These measurements participate in the paired regression verdict.
Capture a fresh GUI baseline when adopting this version of the worker.

For each entry of `keys-ms`, `timer-ms` measures how late the timer
enqueued the key, `queue-ms` measures the wait from enqueue to
`pre-command-hook` and `exec-ms` measures the command through
`post-command-hook`. An early timer contributes zero lateness. The
worker keeps the full queue and execution times even when the command
starts before its deadline. The driver checks all
28 sums and recomputes P95 and the share of keys over 20 ms.
It also reports `key-pooled-p95-ms` and `slow-key-pooled-pct` across
all 168 keys per side. Either pooled increase beyond tolerance can turn
a pass into an inconclusive result. Several keys delayed by one pause
do not establish a repeatable regression on their own.

For a cold first chunk, compare fresh Emacs processes with the same
frame, fonts and display backend. A font lookup before the timed phase
can move the cost into startup. Report such a run separately. When a
single key stalls, inspect `keys-ms` as well as P95. With 28 keys, P95
is the second slowest key and can miss the first key entirely.
See [the render costs investigation](../postmortem/234-stream-rendering-costs.md)
and [foreground replay](../postmortem/235-foreground-stream-replay.md).

GUI tolerances use the larger of a relative and an absolute allowance.
The same paired verdict and exit rules below apply.

| Metric | Relative | Absolute |
|---|---:|---:|
| `cpu-ms` | 20% | 12 ms |
| `redisplays` | 15% | 4 calls |
| `gap-p95-ms` | 20% | 12 ms |
| `key-p95-ms`, `key-pooled-p95-ms` | 30% | 8 ms |
| `slow-key-pct`, `slow-key-pooled-pct` | 0 | 5 percentage points |
| `first-chunk-ms` | 20% | 8 ms |
| `conses` | 10% | 1,000 cells |
| `gcs` | 0 | 0 |
| `gc-ms` | 20% | 12 ms |

### Reading the result

Standard output is JSON. Compare prints a short table on standard error.
Each default offline sample records elapsed and process run time in ms,
allocated cons cells, collections and GC time. Setup and the pre-sample GC
are excluded.
GC during replay is included. On platforms without process run time,
Emacs may return wall time for `get-internal-run-time`.

The `pairs` array preserves each observation and its order. Each paired
row in `metrics` gives both medians, the median of paired B − A differences
(`delta`), counts beyond tolerance in either direction and a verdict.
The two pooled GUI rows give the statistic across all 168 keys on each
side, the difference between those statistics (`delta`) and a verdict.
They omit the per-pair counts.

The default offline workloads use the following per-pair tolerances.
They are screening defaults for these fixtures.

| Metric | Allowed absolute difference |
|---|---|
| `ms`, `cpu-ms` | Larger of 1 ms or 20% of A |
| `conses` | Larger of 1,000 cells or 10% of A |
| `renders`, `pauses`, `deferred` | Zero |
| `gcs`, `gc-ms` | Diagnostic only |

Five or six pairs above tolerance in one direction give `regression` or
`improved`. Two to four slower pairs give `inconclusive`. The rest are
`stable` for regression screening. A regression on any metric wins over
improvements elsewhere. Keep all valid samples, including slow ones.

| Exit | Meaning |
|---|---|
| 0 | Capture or replay succeeded, or comparison passed |
| 1 | At least one regression |
| 2 | Usage, source, environment, worker or correctness error |
| 3 | No confirmed regression, but at least one inconclusive metric |

The normal verification gate tests replay integrity and verdict logic
without using machine-dependent timings as CI pass criteria. See the
[decision record](../postmortem/226-offline-performance-replay.md).

## Historical measurements

The first pass compares the working tree at `f61cef6` **with the already staged
029/030 optimizations** against the additional changes in
[031](../postmortem/031-stream-frontier-and-screen-rows.md). It does not
attribute those earlier batching improvements to this change. The continuation
in [032](../postmortem/032-partial-line-styling-and-burst-follow.md), described
below, uses the completed 031 working tree as its own baseline.
The final-face and pixel-probe pass in
[033](../postmortem/033-final-face-pass-and-pixel-probes.md) starts from 032.
The GUI width-measurement follow-up is recorded in
[034](../postmortem/034-full-table-pixel-widths.md).
The final continuation covers render-scoped font metrics in
[035](../postmortem/035-table-render-metrics.md) and bounded immediate formatting
in [036](../postmortem/036-bounded-stream-markdown.md).

## Path and ownership

| Stage | Current work | Finding |
|---|---|---|
| Transport | WebSocket frame decoding by byte offset; incomplete tail retained; fragments joined at FIN | Existing implementation avoids per-frame tail copying; unchanged in this audit |
| Events | Sequence gate and ordered dispatch | Presentation batching stays downstream; no event dropping or reordering introduced |
| Renderer | Immediate first delta; 50ms reply / 100ms reasoning batches | Already present at the audit baseline; reduces write frequency but cannot alone bound redraw work |
| Markdown | Complete-line scan frontier and unstable-tail formatting | Advancing text-property watermark still modified the stable reply prefix; empty deferred regions still ran formatting passes |
| Viewport | Bottom check and window-start adjustment | Logical line counts disagreed with wrapped screen geometry |
| Other UI | Fragment snapshot comparisons and mode-line caches | Existing local caches remain; no new cache or invalidation policy added |

## Stable text and redraw scope

`dsh-emacs-markdown--set-watermark` previously put a new absolute offset on
the reply's first character after every completed-line flush. Its
`with-silent-modifications` avoids modification hooks and preserves the
modified flag; it does not make changes to buffer properties disappear from
display bookkeeping. Thus incremental regex scanning did not imply that only
the tail was modified.

The stream now owns a `:watermark` marker alongside `:scan` and `:pending`.
Only the newly ready range receives formatting properties. Tests retain the
complete stable prefix, including properties, and assert no subsequent
`put-text-property` calls target its first character. Standalone Markdown
conversion still uses its original serializable property.

This removes a source of broad display invalidation. It is not a measurement
of how many pixels Emacs redraws or a claim that GUI CPU use falls by the same
amount as the removed writes.

## Empty deferred-block work

An unfinished table advances the complete-line scanner but holds the render
frontier at its opening line. Previously each flush still constructed
range collections, invoked inline/block formatting passes and updated the
watermark over an empty ready range. The formatter now returns the empty
range directly, after scanning new lines, with finalization cleanup preserved.

A **fence** is different: since a card's chrome can be written before its body
exists, the opening fence line is rendered as soon as it completes (the card
label and panel lines) and the body then streams raw inside it. Each flush
inside an open block styles only the lines that arrived since the last call —
properties, never text — and no range scan runs at all, so a streamed code
block costs less per flush than the old hold-everything-raw path while never
rewriting text the user has already seen.

## Wrapped viewport reproduction

In an 80-column, 23-row batch window, a 10,000-character line followed by
the input prompt put the anchor at character 10,002. The previous predicate
reported that a window starting at character 1 was at the bottom. Moving
33 screen rows reached only character 2,608. Logical lines also made pinning
choose the start of the entire long paragraph instead of its last screenful.

Both operations now use `vertical-motion` with the target window. Tests
exercise real batch window geometry and verify the input point is preserved.
GUI fonts, pixel scrolling and multiple frame configurations were not timed.

## Measurements

macOS, Emacs 31.1.50, interpreted package code, median of three samples.
Each sample uses a fresh `dsh-emacs-mode` temporary buffer, performs a GC
before timing, and includes GC time. It starts a stream with `intro\n`
(or `intro\n` followed by an opening text fence), then calls
`dsh-emacs-render--start-assistant-stream` and
`dsh-emacs-render--flush-stream` for every delta. A wrapper around
`put-text-property` counts watermark writes before the prior body end.
First-chunk rendering and final highlighting are outside the timed loop.
These intentionally frequent flushes isolate per-refresh cost; they do not
simulate the wall-clock arrival rate of a real model.

| Workload | Before | After |
|---|---:|---:|
| 1,500 `word text\n` deltas | 143 ms | 142 ms |
| First-character watermark writes in that workload | 1,500 | 0 |
| 500 `word text ` deltas, no newlines | 171 ms | 175 ms |
| 1,500 `row\n` deltas inside an unfinished fence | 129 ms | 24 ms |
| GC cycles during the fence loop | 5 | 0 |

The approximately 82% fence-loop reduction comes from removing empty passes.
Ordinary text CPU timings are effectively unchanged; long-paragraph parsing
remained a separate bottleneck for the continuation. A regression test also
confirms that an open fence invokes no source-block parsing pass until its
closing fence arrives.

## Continuation: partial lines and large writes (032)

An `elp` profile of 1,500 plain `word text ` deltas attributed 0.384s to
bold matching and 0.190s to italic matching out of 1.160s inside the Markdown
formatter. The boundary-heavy regexes searched whitespace throughout the
paragraph even though no emphasis delimiters existed. A native delimiter
search now gates these passes and narrows them to one character before the
first delimiter. That retained character preserves the whitespace/BOL rule;
`word*literal*` must not become italic just because scanning starts later.
Other passes continue to see the complete ready range.

Inspecting rich-text properties exposed a second cost: the renderer appended
`dsh-emacs-assistant-body-face` to all ready text on every pass. After twenty
`**bold** text ` deltas, the first bold word had twenty-one copies of that
base face. The renderer now adds it only to runs where it is absent. Reusing
a constant named yank-handler registration also makes a second plain-text
formatting pass preserve `buffer-modified-tick`; paste still strips properties.

The continuation benchmark uses 1,500 deltas per workload, with the same
fresh-buffer / pre-sample GC / per-delta flush method as above. It does not
instrument property writes. Three-sample medians on the same Emacs 31.1.50
environment include GC time and exclude first-chunk and final rendering.
Absolute times across the two passes should not be compared: workloads and
instrumentation differ. These are interpreter batch costs, not GUI frame times.

| Workload | After 031 | After 032 |
|---|---:|---:|
| `word text `, growing plain paragraph | 1.598s | 0.932s |
| `word text\n`, completed lines | 0.176s | 0.153s |
| `**bold** text `, growing rich-text paragraph | 11.204s | 3.917s |
| GC cycles in rich-text workload | 207 | 34 |
| Copies of the base face on the first word after twenty rich-text deltas | 21 | 1 |

The plain and rich-text paragraph costs fall by approximately 42% and 65%.
One thousand deterministic generated inputs retain the 031 formatter's text
and per-character faces, covering whitespace, Chinese, emphasis combinations,
inline code, links, headings and fences. Regression tests also preserve the
left context of an emphasis candidate, plain paste and bounded face lists.

The large-write reproduction starts at the input with a following window,
then writes 100 lines in one operation. The old post-edit bottom check loses
following for first assistant/reasoning chunks, queued text/reasoning flushes,
and corrected final replies. These paths now capture the eligible window list
immediately before editing and pin that list afterward. Tests cover all five
paths, draft preservation, an unselected history reader and a user scroll
between scheduling and flushing. The list is local to the synchronous edit;
it does not lock a window into a persistent follow mode. Hidden buffers skip
the prompt lookup used for following.

## Final face work and pixel probes (033)

The next rich-text profile moved the hotspot to face mirroring: 1.317s of
2.024s inside Markdown for 1,500 deltas. The renderer subsequently traversed
the same runs to add the assistant base face. The order also produced a
concrete inconsistency on completed code: `face` contained the source-block
and assistant faces, while `font-lock-face` contained only the source-block
face.

Markdown's final pass now accepts the renderer's base-face symbol, appends it
only where absent, and mirrors that complete value. Transcript read-only,
stickiness and event properties are then applied in a single call. This
removes a duplicate face traversal and repeated metadata walks, without a new
cache or another render frontier. Standalone conversion defaults to no base
face. Code/table tests compare the final face properties and retain one base
face.

The table pixel probe had a separate correctness problem. Its temporary
insert/delete entered undo history, and a `window-text-pixel-size` error left
the probe string in the destination buffer. Probes now disable undo recording,
clean up through `unwind-protect`, preserve point and markers, and use
`restore-buffer-modified-p` to avoid explicitly refreshing the mode line.
Tests exercise success and a signaled measurement error with both clean and
modified read-only buffers. The pixel-size primitive is controlled in these
tests; they validate cleanup, not real GUI font metrics.

Fresh before/after three-sample medians, using the 032 benchmark method:

| Workload | After 032, remeasured | After 033 |
|---|---:|---:|
| 1,500 `word text ` deltas | 1.032s | 0.832s |
| 1,500 `word text\n` deltas | 0.177s | 0.162s |
| 1,500 `**bold** text ` deltas | 4.210s | 2.720s |
| GC cycles in rich-text workload | 32 | 19 |
| Finalize a 1,000-line Elisp fence | 17ms | 14ms |
| Finalize a 100-row, four-column wrapping table | 111ms | 103ms |

The rich-text loop improves by about 35% in this pass. Absolute results vary
between runs; each table compares its own fresh baseline. The block tests
insert and flush the unfinished source before timing completion, with a GC
before each sample. Code repeats `(message "value %s" (+ 1 2))` on each line.
The table uses the four long cell strings described in 030, with a header and
separator. Finalization includes actual Elisp font-lock and table formatting
in batch, but no GUI redisplay or real pixel probes. Large final blocks remain
synchronous despite the smaller property-processing overhead.

## GUI table width measurement (034)

An isolated graphical Emacs 31.1.50 process exposed a clipping error in the
pixel-width boundary. The default X limit of `window-text-pixel-size` capped
long strings at the window width. With default fonts and text-scale levels
0/2, 500 `W` characters measured 560 pixels in both cases, instead of their
full 3500/5000 pixels. The compatibility path now passes an unlimited X limit.

On Emacs 31 the helper uses `string-pixel-width` with the destination buffer
and temporarily selects the destination window. This public API copies face
remappings into an internal work buffer and avoids edits to the transcript.
Its buffer argument is new in 31; function availability alone is insufficient
on Emacs 29/30. Older versions retain the protected temporary probe.

Real GUI measurements agree between modern and corrected fallback paths for
spaces, Latin text, Chinese, emoji, bold text, variable-pitch text and the long
string above, at both text scales. Three samples of 1000 measurements of
`中文 🙂 **bold**`, with GC before each sample, produced these medians:

| Pixel-measurement path | Elapsed time | Destination character-tick increase |
|---|---:|---:|
| 033 temporary probe | 5.8ms | 8000 |
| Corrected fallback, full width | 6.4ms | 8000 |
| Emacs 31 buffer-aware string measurement | 5.3ms | 0 |

These time differences are small. The primary benefit is eliminating
destination edits during width measurement and correcting clipped widths.
This measures actual GUI font primitives, without timing full redisplay.
The new regressions failed before the fix and pass afterward, asserting full
query bounds, target buffer/window context, restored window selection and
unchanged buffer modification ticks on the modern path.

## Render-scoped font metrics (035)

Height scales were global per character; face-width ratios persisted per
buffer, with no font-change invalidation. Height probes measured a temporary
buffer in the selected window without copying the destination's remapping.
The cache now belongs to one table render, and all pixel paths use the target
window/frame. Emacs 29+ measures height in an undisplayed buffer; the pre-29
fallback preserves the window configuration. ASCII characters in mixed text
skip height probes while variation selectors retain their correction.

An isolated GUI process with default fonts measured these real glyph heights:

| Glyph | Old scale 0 / 2 | New scale 0 / 2 |
|---|---:|---:|
| `A` | 14 / 14 px | 14 / 20 px |
| `中` | 16 / 16 px | 16 / 23 px |
| `🙂` | 20 / 20 px | 20 / 27 px |

The old measurement ignored scaling. Reproduction tests also change metrics
between two renders and assert fresh space/face measurements, correct height
ratios and destination-window selection. Existing rendered tables are not
automatically reflowed by this cache change.

## Bounded immediate formatting and idle preparation (036)

The default `dsh-emacs-stream-markdown-limit` is 8192 pending characters.
Beyond that size, a partial line continues appearing as text but stops being
reparsed on every delta. Its newline/final message makes the region eligible
for full formatting. Large ready regions, including final-only/history replies,
are prepared after 0.1 seconds idle under `while-no-input`. A complete result
is published only if the source character tick still matches. Interruption
retains the visible source and retries later; errors are reported.

The queue retains marker ownership across final-message reconciliation and
new replies. Tests verify that one job cannot absorb the next message, that
publication preserves the next job's bounds, and that reset/death/mode changes
cancel work. `replace-region-contents` keeps positions in matching text where
possible, with a 10ms comparison limit. It receives plain characters; a small
Emacs 31 reproduction showed protected strings could affect a subsequent
coding conversion. Prepared properties are installed separately, including
consistent table-header/base-face precedence.

Fresh three-sample batch medians against the completed 034 tree, using the
same 1500-delta method as 032/033 (GC included, first chunk/finalization excluded):

| Workload | After 034 | After 035/036 |
|---|---:|---:|
| `word text `, growing paragraph | 0.783s | 0.291s |
| `word text\n`, completed lines | 0.160s | 0.151s |
| `**bold** text `, growing rich paragraph | 2.668s | 0.987s |
| GC cycles, rich paragraph | 18 | 10 |

The two long-paragraph loops improve by about 63%. Their display policy is
different: beyond the threshold, new markup waits for a line/final boundary.
Final text and faces are checked separately; this is not a claim that every
delta still receives complete styling immediately.

The GUI completion probe uses an isolated graphical Emacs 31.1.50 process,
default fonts, interpreted package code, three samples and a pre-sample GC.
It inserts an unfinished block, then times closing/final flush plus forced
redisplay. The code fixture has 1000 `(message "value %s" (+ 1 2))` lines; the
table has the same 100 rows/four long cells as 030. The new idle attempt and its
forced redisplay are timed separately, excluding the wait for idle:

| GUI stage | Code | Table |
|---|---:|---:|
| Old final callback, complete styling | 62.9ms | 531.7ms |
| New final callback, raw text visible | 2.6ms | 3.7ms |
| New idle attempt, complete styling and publication | 115.7ms | 557.3ms |

The foreground event is much shorter, but total work can increase because
preparation copies text and publication preserves matching positions and
installs properties. The idle samples include 8/36 GC cycles for code/table.
Preparation is input-interruptible; publication, native calls and GC are not
subject to a hard frame-time bound. Controlled interruption tests validate
discard/retry behavior; this GUI probe did not inject physical keystrokes.
An additional isolated GUI event-loop check used the actual scheduled
callbacks, queued two replies and injected a synthetic `x` input event.
Both replies finished styling, the draft retained `x`, and the pending queue
and timer were empty. The scheduler checks current idle time on 100ms clock
ticks; it does not repeatedly rearm an already elapsed idle deadline.

## Remaining limits and verification scope

- Partial lines below the threshold still rescan; oversized ones postpone new
  styling. Setting the limit to nil restores synchronous repeated processing.
- Idle preparation runs on the main Emacs thread. Input can abort it, but
  publication, native primitives, GC and redisplay can still pause the UI.
  Continuous typing may defer full styling and repeat interrupted work.
- Before Emacs 31, table pixel-width probes still edit the buffer temporarily,
  advancing change ticks and potentially invalidating redisplay. Before Emacs
  29, height probes still briefly display a work buffer. Font metrics are now
  render-scoped; existing tables do not automatically reflow on font/resize.
- Long-line screen motion and actual GUI redisplay still have layout costs.
  Pre-edit capture fixes large live-stream writes. Other event renderers keep
  their existing following paths; the ten-row bottom threshold remains a
  heuristic for identifying eligible windows before an edit.
- Timer deadlines depend on the Emacs event loop. Interleaved event boundaries
  can flush before 50/100ms, and expensive callbacks can delay timers.
- Verification covers syntax, checker self-tests, compilation, the full unit
  suite, silent clean load and repository hygiene. The real-server e2e path
  is unchanged and was not exercised. Emacs 28.1 compatibility is retained
  in the API choices; runtime measurements here use Emacs 31.1.50.

## Continuation: GUI event loop and viewport correction (037)

The live Emacs 31.1.50 investigation found process-triggered redisplay and
competing viewport corrections in addition to Markdown work. Ready chat
sockets now batch reads over 50ms; their received frames retain their order.
The running indicator shares pending text redraws. Native `recenter -1`
accounts for line spacing and the selected draft point when pinning input.
See [037](../postmortem/037-streaming-display-cpu.md) for the decision and
rejected alternatives.

Three alternating before/after runs used the same live GUI configuration,
with profilers stopped and the normal GC threshold. A local TCP producer
sent WebSocket frames with TCP_NODELAY: 100 reasoning deltas, 300 text deltas
and `turn/end`, roughly 10ms apart. Text mixed Chinese, English and bold
markup, with a newline every eighth delta. Each run displayed a fresh chat
buffer and preserved a draft. CPU was measured with `current-cpu-time` over
the whole replay, including redisplay and GC. Before runs used the staged
function definitions; after runs used the final working-tree definitions.

| Measurement | Before | After |
|---|---:|---:|
| CPU / wall time, median | 48.1% | 33.8% |
| Input callbacks, median | 148 | 51 |
| Events received, every run | 401 | 401 |
| Final transcript SHA-256 | Identical | Identical |
| Pending text / busy flag at completion | None | None |

The CPU reduction is about 30% for this workload. Absolute CPU use varies
with frame geometry, fonts, other windows and arrival rate; this is not a
promise that every real reply will use the measured percentage.

A separate GUI reproduction required no new text: follow/redisplay pairs
alternated window start between 794 and 885 with empty input, and between
794 and 911 with a multiline draft. After native recentering, those starts
remained at 885 and 911 respectively. The old character-row calculation
ignored the chat's line spacing and left the cursor offscreen, causing Emacs
to correct scrolling on the next redisplay.

## Render work reports (105)

Run the offline developer probe from a source checkout:

```sh
emacs -Q --batch -l scripts/render-report.el -f dsh-render-report-batch
```

[render-report.el](../scripts/render-report.el) is not loaded by the package.
It uses temporary buffers, makes no RPC requests and installs advice/hooks only
for the duration of each synchronous measurement. Errors propagate after
cleanup. It rejects nested measurements and loaded compiled dsh-emacs modules:
primitive advice cannot reliably observe byte/native-compiled setter calls.
The ordinary standard-library loading policy is unchanged.

Each scenario gets one instrumented work report and five **separate,
uninstrumented** timing samples. Every sample creates and warms a fresh
fixture; setup and a forced GC are excluded, subsequent GC is included. The
540-session fixture has no workspaces or child catalogs and changes only
`Title A` to `Title B` for one session. Compare the full `session-title`
with `session-title-row` for the same change through the incremental path.
With 15 Recents, a local run visited 555 → 1 rows and issued 3,909 → 7
property writes. Both built one visual row and made the same 54-character
replacement. Fragment fixtures contain 5,000
`body line\n` lines, use minimal styling and are expanded. Hidden buffers use
the renderer's fixed 80-column fallback (76 body columns). The stream cases
flush a real pending plain-text `delta` beside the card **before** measuring
an unchanged card update; they do not time the flush or a Markdown idle job.

`dsh-render-report-measure` accepts a thunk operating on the current buffer
and returns a plist. Its fields have deliberately narrow meanings:

- `:renders`, `:session-rows`, `:stream-flushes` count observed constructors,
  row visits (including children), and flush calls, respectively. All six
  built-in scenarios have zero measured flush calls because their setup is
  outside the report. Generated characters/lines count the fragment result or
  the session source once at the reconciliation boundary, not recursive
  subtree totals. They do not count intermediate allocations.
- `:session-row-builds` counts calls to title padding/truncation during session
  source construction: one per newly built visual row. Cache hits still count
  as `:session-rows` visits, since metadata and descendants must be refreshed.
- `:text-edits` lists chronological `(START OLD NEW)` character-change-hook
  notifications. Coordinates belong to the buffer at each notification;
  this is neither a minimal final diff nor an ETAF edit list to replay.
- `:property-calls` lists setter names, requested intervals and, for
  `put-text-property`, the property name. String writes and writes to other
  buffers are excluded; explicit target-buffer arguments are included.
  Marker endpoints are saved as integer positions when each setter is called,
  so subsequent edits or marker cleanup cannot change the recorded interval.
  Batch output replaces this list with its count and adds `:property-span`,
  the sum of requested interval lengths. Repeated and unchanged writes count
  again. This is **not** unique changed-property coverage or redisplay damage.
- `:text-changed` and `:modified` compare character/general modification ticks.
  `:build-ms` covers fragment construction, or session render entry through
  source preparation. `:other-ms` includes lookup, comparison, reconciliation,
  writes and navigation; it is not pure publication time. Instrumented times
  include advice overhead. Suppressed hooks and deferred timer work are not
  observed; no report measures GUI redisplay.

A local Emacs 31.1.50/macOS source run based on `e8cf554` plus the working-tree
changes, **before visual row reuse (106)**, produced the following results.
These are synthetic batch samples, separate from the historical streaming and
GUI results above.

| Scenario | Rebuild work | Character notifications | Property calls / summed span | Uninstrumented median (range), ms |
|---|---|---|---:|---:|
| One session title | 540 row visits; 29,241 source chars | One 54→54 row replacement | 3,246 / 29,241 | 12.462 (11.978–13.539) |
| Expanded fragment title | One build; 50,009 chars | Delete one char, insert one char | 1 / 50,009 | 2.712 (2.612–4.120) |
| Warm unchanged fragment | None | None | 0 / 0 | 0.032 (0.028–0.041) |
| Unchanged fragment after nearby stream | One build; 50,009 chars | None | 0 / 0 | 1.678 (1.604–1.982) |
| Same fragment, warmed again | None | None | 0 / 0 | 0.030 (0.027–0.038) |

The title-only fragment update still writes its authoritative full-block state
property; it does not restyle the unchanged body. Nearby stream writes still
invalidate the conservative whole-buffer cache tick. This trades a subsequent
reconstruction for correctness when external code edits a fragment.

A discarded session-property experiment compared both source and target
property boundaries and skipped intervals whose values were all `eq`, keeping
fresh mutable metadata objects. Setter requests fell from 3,246 to 545 and
summed spans from 29,241 to 591, but one five-sample trial had a 17.251 ms median
versus 10.595 ms for the preceding baseline. Later baseline samples also varied;
these observations do not establish a general speed ratio. They showed no
reason to retain the extra comparisons, so property publication remains unchanged.
A comparison of only each source run's first character would also miss stale
metadata inside that run and is not a valid alternative.

Tests cover target-buffer scoping, hook locality, exception cleanup, unchanged
cache behavior and equality of ordinary/instrumented output including text
properties. Millisecond thresholds are not test assertions. The script is in
the normal syntax gate; see [105](../postmortem/105-render-work-reports.md) for
the decision to adopt diagnostics rather than a retained-tree renderer.

## Session visual row reuse (106)

Each session-list buffer retains the visual strings for rows emitted by its
last successful publication. A row is rebuilt when its resolved title (including
text properties), status, indentation, disclosure glyph or rendered detail
changes. Title snapshots detect in-place mutation of protocol strings; relative
time is recomputed on every visit, so an unchanged timestamp can age into a new
bucket. Child activity and any read-only mode are part of the rendered detail.

This cache saves title width/truncation, padding and styled-string construction.
Each visit attaches the current session, workspace and direct-parent entry.
A full render walks descendants, emits notices and replaces the cache,
pruning folded, removed and filtered rows. A live row update preserves
descendants and merges only the affected entries. Unrelated relative
timestamps age on their next visit or full render. External edits invalidate
the row index and trigger full reconciliation on the next update. Each list
buffer owns its cache.

The original full-render fixture still visited **540** rows. Visual row
builds fell from **540 to 1** and to zero on a fully unchanged refresh.
The full source had 545 lines / 29,241 characters, one 54→54 character
replacement, and 3,246 property requests covering 29,241 summed characters.
For live updates see [incremental session rows](#incremental-session-rows).

For a separate latency comparison, byte-compile the complete baseline and
cached session modules into temporary directories, with all other compiled
production modules held constant. Load the selected full module outside each
timed sample; alternate baseline/cache order within each pair. Use a fresh
hidden buffer and 540 fresh sessions for each sample, discard two warmup pairs,
and keep all 16 measured pairs. Force GC before timing the full render and
include any GC during it. Cold means an empty destination/cache, not a cold
Emacs process; warm means one initial render followed by one changed title.

The ASCII fixture uses 11-column titles. The CJK/mixed fixture uses five
repeated development-task titles, 37–44 characters / 67–69 columns, which need
46-column truncation. Sessions use a shared numeric Unix-millisecond timestamp
about two hours old. There are no workspaces or children in this timing fixture;
those paths have separate regression coverage. Batch measurements omit GUI
redisplay, network traffic, mode hooks and long-lived allocation/GC effects.

On Emacs 31.1.50 / macOS arm64, the corrected timestamp fixture produced:

| 540-row case | Baseline median ms | Cached median ms | Paired savings median ms | Paired savings median % |
| --- | ---: | ---: | ---: | ---: |
| ASCII, cold | 5.763 | 5.817 | 0.082 | 1.384% |
| ASCII, one-title update | 6.503 | 5.954 | 0.613 | 9.496% |
| CJK/mixed, cold | 6.866 | 6.616 | -0.033 | -0.512% |
| CJK/mixed, one-title update | 7.532 | 6.109 | 1.281 | 16.731% |

Paired savings are computed for each baseline/cache pair before taking the
median; they are not the difference or ratio of the two independent medians.
Positive savings mean faster cached rendering. Warm ASCII improved in 13/16
pairs, and warm CJK in 15/16. Warm paired savings IQRs were 0.202–1.480 ms and
0.787–1.649 ms respectively. The CJK cache timings included a 10.073 ms outlier;
all samples were retained. Both cold paired IQRs cross zero, so this run does
not resolve a consistent cold-start gain or penalty. No timed render triggered
GC, and output including properties matched for all four fixture variants.
These batch results support retaining the cache for repeated updates,
especially truncating titles; they do not establish a GUI latency guarantee.

Regression coverage includes in-place title mutation, property-only title
changes, status and time buckets, fallback titles, replacement metadata,
workspace renaming, child mode/activity, new grandchildren, error notices,
fold/removal pruning, buffer isolation, failed publication and repair of external
text/property edits. Existing regrouping and per-window focus tests still run.
See [106](../postmortem/106-session-row-cache.md) for the decision and measurement
limits.

## Native wire JSON decoding (112)

The first-open investigation measured the live host's 655 sessions across 17
workspaces in the running GUI Emacs 31.1.50. Only durations, payload size, counts
and equality results were recorded; session contents and credentials stayed in
Emacs. The normalized list value encoded to 530,785 UTF-8 bytes. Initial samples
attributed 64–93 ms to Lisp JSON decoding, 9–10 ms to struct conversion and
19–31 ms to rendering into a fresh undisplayed buffer.

A second trial alternated three Lisp and three native reads on real HTTP
responses, with a 64 MiB GC threshold matching the asynchronous RPC path. Each
response was then parsed by the other reader outside its timed section; all six
results were equal, including nested values. Requests used the existing server
and authentication. Numbers include GC and exclude GUI redisplay.

| Reader | Parse samples (ms) | Median (ms) |
|---|---|---:|
| Lisp | 102.74, 89.76, 99.49 | 99.49 |
| Native | 3.57, 7.02, 5.86 | 5.86 |

This is about 94% less time in the measured parsing stage. Response arrival
varied from 257–437 ms for Lisp samples and 243–301 ms for native samples;
request-through-buffer-render times were 397–568 ms and 301–339 ms respectively.
Those totals include server/network variation and do not isolate the parser's
contribution or measure a cold GUI first paint.

HTTP RPC/upload responses and WebSocket envelopes now use
`dsh-protocol-read-json`. It preserves the existing wire shapes with native
JSON support or a forced-shape Lisp fallback. List fetching, grouping, refresh
replay and publication are unchanged. No improvement is claimed for server
processing or builds without native JSON. See
[112](../postmortem/112-native-wire-json.md) for the decision and limitations.
