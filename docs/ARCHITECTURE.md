# Architecture

## Current components

```mermaid
flowchart LR
 K[KOReader client] -->|Pinned TLS and device token| B[Mac bridge]
 B -->|Local stdio| C[Restricted Codex process]
 C --> SESS[Private Codex book sessions]
 C -->|Authenticated loopback CONNECT| E[Egress proxy]
 E -->|Upstream TLS| O[Allowed OpenAI services]
 B -->|Bounded vectors| V[Local no-network Vision worker]
 V -->|Recognized text| B
 B <-->|Commands and transcript| S[Mac speech worker]
 M[AirPods] --> S
 B --> A[Private chat archives]
 B --> Q[Private export queue]
 P[Obsidian companion] -->|Private Unix socket pull and ack| B
 P -->|Vault API| N[Selected vault notes]
```

The Mac bridge remains central. Questions and answers do not pass through Obsidian.
`bridge.mjs` implements model RPC orchestration, bounded chat state, and authenticated
reader routes; `server.mjs` configures TLS, restricted processes, archive storage, and
the optional companion service. The Node bridge is trusted host-side code; the Codex
process and OCR worker have separate restricted environments and sandboxes. See
[security and privacy](SECURITY.md) for those boundaries.

## Reading and conversations

Each book uses an opaque ID from native KOReader settings and has a separate model
thread, history, retry IDs, Stop, and reset. General/file-manager chat is independent.
IDs route conversations without sending book paths or PDFs. The cached native book
fingerprint is an invalidation hint, not a content-verified document identity.

`selection.lua` captures an attached quote or, for voice without a quote, current page text and its numeric reference.
Explain submits a preset request; Ask opens an editable draft and local attachment.
Follow-ups reuse the book conversation. The bridge retains concise visible questions
separately from the submitted context wrapper. Answers enter client snapshots only
when the turn completes, including interrupted or failed turns with partial text.

Each book's first question starts a persistent Codex thread. The bridge commits
its ID, the request ID and the pending messages together before `turn/start`.
The final answer is committed before display. On restart the bridge loads the
last 12 messages, next sequence number and native thread binding from SQLite.
The bridge looks up request IDs on demand and leaves automatic context compaction
to Codex. Compaction leaves the local transcript intact. Only the next
new question triggers `thread/resume` with the stored ID, `excludeTurns: true`,
the new empty workspace and the same tool restrictions. It verifies the returned
identity, sandbox and approval policy before dispatch. Only the new question and
its attachments enter that turn. The file-manager chat remains ephemeral.

The Mac stores active and archived bindings privately. New chat archives a book
before clearing the active binding. Reopen transfers the selected snapshot's
binding back to the book. Older snapshots never inherit later turns from the
same thread. See [chats and archives](CHATS.md) for recovery.

## Responsive client and rendering

`background.lua` runs pinned-TLS transport in a KOReader subprocess. Results cross an
anonymous pipe; bounded nonblocking reads and a watchdog keep network waits off the UI
thread. Workers balance standby locks, close file descriptors, and reap on completion,
cancellation, timeout, or exit. Request tickets discard stale callbacks; commands are
serialized and duplicate sends are suppressed.

Chat command acknowledgments include the full visible transcript and a per-chat
revision. The first automatic state check can immediately wait for a completed
reply using that revision. The bridge holds a matching active check for up to
two seconds and omits unchanged messages. Opening the chat, manual refresh and
recovery checks request an immediate snapshot. Older bridges without long
polling retain the three-second polling interval.

While the chat is open with updates enabled, a transient socket failure during a
state read schedules up to two retries, after one and three seconds. A successful
read resets the retry count. Pairing, certificate and HTTP errors surface
immediately. Automatic retries never repeat a command. Pause and dismissal
cancel pending state reads without interrupting an accepted turn on the Mac.

The compact note preserves an editable composer, read-only history, drafts, and reader
location. Expand exposes handwriting and full controls. Closing the note does not cancel
an accepted model request. Closing during OCR prevents automatic submission and retains
recoverable text/ink within the reader instance. See [selection flow](SELECTION-FLOW.md)
and [reading UI](NOTE-UI.md).

Visible-text caching avoids formatting/repainting unchanged polls. Related changes are
coalesced to the next UI tick. Stable subwidgets can be repainted regionally when the
chat or its own keyboard is topmost and changed bounds do not overlap the keyboard.
Unknown geometry, popups, layout changes, and mode switches use conservative full-paint
paths. The read-only transcript restores a line anchor rather than an editing cursor.
Tests cover these contracts, not the physical e-ink controller. The unresolved artifact
and controls-only capture procedure are in [display troubleshooting](DISPLAY-ISSUE.md).

## Handwriting

The reader submits bounded pen vectors over its existing authenticated transport.
`recognition.mjs` runs a separately sandboxed Swift/Apple Vision helper with no network
or Codex-profile access. It rasterizes in memory and returns recognized text. Send
continues with text submission; preview does not start a model turn. See
[handwriting](../HANDWRITING.md).

## Push-to-talk

The Swift AppKit menu bar app launches a bundled copy of the Node server
in the paired installation's working directory. Its private stdin pipe
controls voice availability and cancellation. The server reports fixed
status words on stdout. Closing the pipe shuts down the server and any
active voice worker. The Node server handles both typed and transcribed
questions and talks to the sandboxed Codex app server over stdio.

If the port is in use, the app checks for a single listener at the paired
address owned by the current user. It verifies the Node executable, paired
working directory and exact Terminal launch arguments before offering
**Switch to Menu Bar**. On selection it repeats the checks, compares the
process ID and start time, sends SIGTERM and waits for exit before starting
its own bridge. Switching interrupts active work. Unverified listeners are
left alone.

The app compiles the same Swift microphone and speech code into a separate
worker so cancellation and lease expiry can terminate capture immediately.
Setup and local tests first pause new Kobo recordings. An active recording
takes priority. The local test launches its own worker and displays the
result on the Mac without using the reader or chat routes.

While a book is open, Listen snapshots its attachment or calls ReaderUI's
`getCurrentPage()`. For a fixed page, the plugin collects `getPageTextBoxes()`
words in native line order. Rolling books use the visible screen coordinates
and `getTextFromPositions(..., true)` as in KOReader's current-page translation.
No text is sent to start recording. The client rejects blank or oversized
sources and never navigates to gather extra context.

The authenticated POST route `/v1/voice` handles start, poll, stop and cancel.
A single random job ID binds each command after start. The Swift worker captures
the configured device via AVFoundation and feeds PCM buffers to SpeechAnalyzer.
During startup it retries opening the saved input up to four times at 350 ms
intervals. It signals readiness after 400 ms of audio from the first nonzero
packet, or after two seconds of samples if the room is silent. A missing
stream never signals readiness. Capture and submission are never replayed.
Once the Mac confirms audio capture, the reader replaces the chat with a blinking circle.
Tapping it issues Stop and holding it cancels. Six seconds without polls
or a 60-second recording limit ends capture and discards the result. Startup
and finalization each have a separate 20-second deadline. Cancel, Read and
suspend invalidate the local job even if the network is down.

Only a matching final transcript after Stop can trigger the existing book-scoped
prompt request. A voice turn includes its source every time and preserves the
composer. The worker has no Codex credentials in its launch environment. It
runs as the Mac user outside the OCR and Codex sandboxes.

## Obsidian delivery

`companion.mjs` serves its authenticated API over a Unix socket in an owner-only directory when configured.
Its credential lives in Application Support and is distinct from the reader token.
The runtime retains only a nonsecret pairing-location pointer; archives and queued
exports remain in its private directory. No companion route forwards model RPC.

The indexed SQLite queue separates immutable export payloads from delivery status. Conflicted records can be retried independently. The bundled desktop plugin claims one vault, polls the queue, and creates snapshot
notes through the Vault API. It retains private planned/written receipts outside the
vault before acknowledging delivery. Deterministic export IDs and content hashes
support retry recovery without replacing user edits. Closing Obsidian pauses note
delivery while reading chat continues. The implemented import source is saved chat
archives; active-chat/individual-answer save actions on Kobo remain future work. See
[Obsidian integration](OBSIDIAN.md) and the [companion guide](../obsidian-kodex/README.md).

## Future document retrieval

No whole-book import, indexing, retrieval, scanned-page OCR, validated citation jumps,
or freehand PDF annotation is implemented. A future design would explicitly register
local documents, extract bounded page text in a restricted process, retrieve local
chunks by document identity, and attach bounded passages to a question through the
bridge. It must distinguish physical page indices from printed labels and validate
citations against supplied source IDs. The model would not gain general filesystem
access. Summaries spanning an entire book need separate coverage tracking rather
than an assumption that retrieval sees every page. See the [roadmap](ROADMAP.md).
