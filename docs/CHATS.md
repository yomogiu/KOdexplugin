# Reading chats and saved conversations

Each book has its own conversation. Switching books keeps their questions and
answers separate; reopening Tools → Kobo Codex resumes the current book's chat.
Replies appear when the turn finishes. Stop affects only that conversation.
The file manager has an independent general chat.

## Save and reopen a book conversation

1. Finish the reply or tap Stop.
2. In the expanded chat, choose More → New chat and confirm. The current nonempty
   book conversation is archived on the Mac before a blank chat starts.
3. To return to it, choose More → Chat history. The list contains only the current
   book's archives, newest first, with five entries per page.
4. Choose an entry and confirm. The current nonempty conversation is saved first,
   then the selected archive is reopened. The archive remains available.

Empty chats do not create archives. Drafts and unsent ink stay in the composer;
reopening an archive detaches the previous passage attachment. Failed saves or
reopens preserve the current state. Closing the note during history loading does
not reopen the UI when loading finishes.

General chat has no archive list: New chat clears it. These are KOdex conversations,
separate from other Codex or ChatGPT conversations.

## What survives a restart

| Data | Storage and lifetime |
| --- | --- |
| Native book thread | The dedicated Mac Codex profile holds the session. The private working database maps book and archive IDs to Codex thread IDs. |
| Working conversation | Private Mac database `.private/working-chats.sqlite` stores questions, retry IDs, and completed answers. |
| Saved book conversation | Private files on the Mac; retained across bridge restarts. |
| Draft and unsent ink | Local per-chat JSON in KOReader’s settings directory. Edits are checkpointed at one-second intervals and on close and send. |
| Passage attachment | Reader-instance memory. Select the passage again after a reader restart. |
| Book conversation identity | Native KOReader book settings; flushed when the chat ID is created. |

A restart restores the last committed conversation. An interrupted send retains its question and an interruption notice. Completed answers are committed before display. A hard stop can lose partial output from an unfinished reply. New chat creates a separate archive snapshot. Deleting a book's native KOReader settings can
also lose its route to the saved conversations, so preserve those settings.

Reopening displays local messages immediately. After restart, the next question
uses `thread/resume` on the Mac. A successful resume supplies only the new prompt.
New chat clears the current binding after saving the book conversation. The
next question then starts a new thread. An unchanged archive retains its binding
while you browse history. Once you continue a snapshot, only the latest version
of that conversation can resume its native thread.

### Long conversations

There is no exchange limit. Codex automatically compacts the native thread at
the model's default token threshold. Older details can be summarized. Compaction
keeps the same thread ID and leaves the Mac's local transcript intact.
The bridge reads the last 12 messages at startup and looks up retry IDs in
SQLite as needed. Sending a follow-up does not replay or scan the entire chat.

### Transcript fallback

Older chats created with temporary threads, missing native sessions and earlier
snapshots of a continued conversation need recovery. KOdex asks before creating
a replacement thread. **Recover and send** submits the pending question with
up to 256,000 recent characters of history (UTF-16 code units) including source
text, keeping question and answer pairs together. The sensitive-text guard
checks the replay. Cancel preserves the saved chat. Network failures, an
unexpected thread ID and unsafe sandbox responses never trigger recovery.
The file-manager chat retains its existing transcript replay behaviour.

The Kobo displays the most recent 12 messages. Archives can contain older exchanges
within their storage bounds; browsing every archived message on the Kobo is not yet
supported. The Obsidian companion can import the complete saved snapshot within its
own export size limit. See the [companion guide](../obsidian-kodex/README.md).

## Storage and limits

Archives live in the configured Mac runtime's `.private/chat-archives/`. They contain
questions, submitted passage context, assistant responses, a title, and a timestamp.
New book questions also retain the document basename as display/archive metadata.
Named archive titles append the basename, and the Kobo history heading identifies
the current document. Folder paths stay on the reader; the basename is not added
to model input. Older archives without that metadata remain readable.
They are plaintext local files with owner-only permissions, not encrypted backups.
The model cannot directly access this directory. Keep it out of shared source and
public backups; see [security and privacy](SECURITY.md).

The Mac keeps up to 50 archives per book and 500 overall, sharing 128 MiB.
These quotas apply when saving a snapshot. If the full transcript cannot fit,
New chat and reopening another archive leave the current conversation in place.
You can continue asking questions while the working database has disk space.
There is no archive-deletion UI yet; selected archive files can be removed on the
Mac while the bridge is stopped, with a private backup if needed.

Writes use exclusive temporary files, file/directory fsync, and atomic rename. Per-book
locks prevent Send, New chat, and reopen from racing. Failed storage leaves the working
chat intact. A model-unsubscribe failure after a successful archive can leave an extra
saved copy. Reopening the same untouched archive is a no-op.

## Identity and API

The client creates an opaque 32-hex document ID in native book settings before starting
a network worker. A cached native fingerprint can invalidate it after a book changes;
this is not a content-verified document hash. Neither the fingerprint nor the book path
is sent for routing. Copied metadata can share an identity, so it is not an access-control
boundary. The Kobo pairing token authorizes all book chats and archives on that bridge.

Authenticated pinned-TLS routes are:

```text
GET  /v1/documents/<document-id>/state
POST /v1/documents/<document-id>/prompt
POST /v1/documents/<document-id>/stop
POST /v1/documents/<document-id>/reset
GET  /v1/documents/<document-id>/history
POST /v1/documents/<document-id>/reopen  {"archiveId":"<archive-id>"}
```

Document and archive IDs are 32 lowercase hex characters. Reset archives a nonempty
book chat before clearing it. History returns metadata only; state omits the separately
retained submitted-context wrapper. There are no unscoped history/reopen routes or
caller-selected model thread IDs. Older incompatible bridges are rejected without
falling back to shared chat.

An unavailable book thread returns HTTP 409 with a short-lived `recoveryToken`.
The Kobo submits it only on confirmation with the same book and prompt. Tokens
expire after five minutes and are never stored in the journal. Recovery keeps
the existing retry ID. A bridge restart invalidates outstanding confirmations.

The registry allows 32 document chats and four
simultaneous model operations. It does not evict another book to admit new work.
General state exposes running-reply and pending-change counts for safe maintenance.

## Deployment and verification

Update the bridge and all plugin Lua files together, preserving pairing, archives,
and native book settings. Archive work before stopping a pre-upgrade bridge and restart
KOReader after replacing client files. No book import, copying, or indexing is involved.

Node tests cover isolation, replay, persistence, bounds, storage failures, and local
HTTPS authentication. Lua/LuaJIT tests cover scoped routing, metadata reuse, history
pagination, stale callbacks, draft/ink preservation, and reader lifecycle behavior.
Physical acceptance should verify A/B/A book switching, save/reopen, unchanged reading
position, and archive recovery after a bridge restart. Test commands are in the
[README](../README.md).
