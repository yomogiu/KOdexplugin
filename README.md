# KOdexplugin

Ask Codex about a passage or the page you’re reading in KOReader on a Kobo.
Type a question, write with a stylus, or tap **Listen** and speak through
AirPods connected to your Mac.

**The KOdex menu bar app runs the entire Mac bridge.** Once the book-and-mic
menu says **Bridge running**, you can close Terminal. Keep KOdex open and the
Mac awake while reading. You can use text chat with the microphone disabled.

The Kobo connects to your Mac over private Wi-Fi. The Swift app starts and
manages a bundled Node.js bridge, which sends questions to the Codex app
server through your dedicated Codex CLI profile. Apple handles handwriting
recognition and speech transcription on the Mac. For voice questions, Codex
receives the transcript and the attached passage or current page text.
Audio stays on the Mac.

[Upgrade an existing pairing](#upgrade-an-existing-pairing) ·
[Set up a new pairing](#set-up-a-new-pairing) ·
[Enable voice questions](#enable-voice-questions)

## What you need

- A Kobo with KOReader already installed. The compatibility baseline
  is **Kobo Elipsa 2E with KOReader v2026.07.1**. Handwriting needs a compatible
  stylus and KOReader **2026.07 or newer**.
- A Mac with **Node.js 22.13 or later in the 22.x series**, **OpenSSL**, macOS `sandbox-exec`, and a native
  **Codex CLI** installed and available on your `PATH`. The CLI version used
  during development was **0.160.0**. Compatibility with other versions may vary.
- A Codex account you can sign into through the CLI.
- A USB cable for installing and pairing the plugin, and a private network that
  lets the Kobo reach the Mac.
- The menu bar app and voice input require **Apple silicon and macOS 26 or
  later**. To build either of them or the handwriting recognizer, install
  Apple’s command-line developer tools with `xcode-select --install`.

The bridge uses Node’s built-in modules and needs no npm dependencies. Building
the optional Obsidian plugin uses the development dependency shown below.

## Upgrade an existing pairing

Keep your existing bridge folder, including `.private/`. KOdex reuses your
pairing, Codex sign-in and saved chats. Skip the new pairing steps.

1. Quit the old menu app if it’s open. If you use the Terminal bridge, leave it
   running and open a second Terminal window.
2. From the updated checkout, build and open the app.

   ```sh
   node build-menu.mjs
   open outputs/KOdex.app
   ```

   If the pairing lives elsewhere, choose the trusted folder containing
   `start-bridge.command` and `.private/` when prompted. To change a saved
   folder, stop the app’s bridge and choose **Choose Bridge Folder…**.
3. Open the book-and-mic menu. If it says **Bridge running in Terminal**,
   finish any reply or recording, then choose **Switch to Menu Bar**. The app
   stops the verified Terminal bridge and starts its own copy. Wait for
   **Bridge running** before closing Terminal.
4. To use AirPods, [enable voice questions](#enable-voice-questions). macOS
   may ask for microphone access again.

**Switching to the menu app alone requires no Kobo restart.** If **Listen**
is missing in an open book, connect the Kobo by USB and copy the updated
`.lua` files from `kobocodex.koplugin/` into
`.adds/koreader/plugins/kobocodex.koplugin/`. Keep `connection.json` in
place. Eject the Kobo and restart KOReader.

## Set up a new pairing

Run these commands from the checkout where you want to keep your pairing.

### 1. Create the pairing

Find the Mac’s private IPv4 address in **System Settings → Network → your active
connection → Details → TCP/IP**. Use an address such as `192.168.1.42`, replacing
the example below with your own address.

```sh
node --version
node setup.mjs 192.168.1.42
```

Setup requires the Mac’s specific private IPv4 address. A DHCP reservation
on your router helps keep that address stable.

Setup creates a private `.private/` directory containing the bridge settings,
TLS certificate and key, device pairing token, and a dedicated Codex profile.
It refuses to overwrite an existing `.private/` directory. If you have multiple
Codex installations, select the intended executable when running setup.

```sh
CODEX_BIN=/absolute/path/to/codex node setup.mjs 192.168.1.42
```

### 2. Sign in

```sh
./sign-in.command
```

Follow the displayed device-authentication instructions in your browser. This
signs into the dedicated profile through the restricted login launcher. Your
normal Codex login stays separate. You can also double-click `sign-in.command`
in Finder.

### 3. Enable handwriting (optional)

```sh
node build-recognizer.mjs
```

This builds the local Apple Vision recognizer. You can skip it for keyboard-only
use. If you build it while the bridge is running, restart the bridge afterward.

### 4. Start the Mac bridge

Choose one launcher. For the menu bar app, run both commands from the paired
checkout. You can also [run the bridge in Terminal](#run-the-bridge-in-terminal).

```sh
node build-menu.mjs
open outputs/KOdex.app
```

Open the book-and-mic menu and check for **Bridge running**. You can now
[install and pair the Kobo](#install-and-pair-the-kobo). On later launches,
open `outputs/KOdex.app` in Finder. **Quit KOdex** stops the bridge.
The app does not start automatically at login.

The app uses the Node 22 and Codex executables configured during pairing.
You can also build with `node build-menu.mjs "/path/to/paired-bridge"`.
A build with a paired folder path is personal to that Mac.

### Enable voice questions

1. Connect your AirPods to the Mac. Choose **Enable Kobo Microphone…** from
   the book-and-mic menu and allow microphone access.
2. On first use, choose the microphone and speech language, then select
   **Save and Enable**. Apple may download a speech model. To change a saved
   selection, choose **Microphone and Language…**.
3. Choose **Test Microphone…** → **Start Test**. Speak when **Test** appears.
   After six seconds, check the transcript on the Mac. The test stays local.
4. On the Kobo, open a book, choose **Tools → Kobo Codex** and tap **Listen**.
   Wait for the blinking circle before speaking. Tap it to send or hold it to
   cancel.

**Disable Kobo Microphone** turns off voice input while keeping the bridge
running. **Cancel Recording** discards a recording in progress. Anyone with
the reader token and network access to an enabled bridge can start a recording
and retrieve its transcript. Keep `connection.json` private.

### Run the bridge in Terminal

To run the bridge in Terminal, quit the menu app first. For optional voice
setup, connect your AirPods and run this in your paired installation.

```sh
node build-voice.mjs
```

Choose the AirPods input by number, confirm the speech locale and allow microphone
access when macOS asks. Setup can download Apple speech assets. The helper
remembers this specific input and will not switch to another microphone if the
AirPods disconnect. Rerun setup to change the input or language. Restart the
bridge after setup. To disable voice, stop the bridge, remove
`.private/voice-input.json` and start it again.

Start the Terminal bridge with the following command.

```sh
./start-bridge.command
```

You should see `Restricted Kobo bridge listening over TLS on port 9443.` Leave
this terminal open and keep the Mac awake while using the plugin. Press
**Ctrl-C** to stop the bridge. You can also double-click `start-bridge.command`
in Finder. No background service or automatic startup is installed.

### Network access for either launcher

If macOS asks about incoming network connections, allow the bridge’s Node
executable on your private network. The Kobo needs to reach the Mac on TCP port
**9443**. Do not forward this port through your router to the Internet.

## Install and pair the Kobo

1. Connect the Kobo by USB and choose **Connect** on the device.
2. Copy the entire `kobocodex.koplugin` folder from this repository into
   `.adds/koreader/plugins/` on the Kobo. In Finder, **Command-Shift-.** shows
   hidden folders such as `.adds`.
3. Copy the generated `.private/connection.json` from the Mac into the plugin
   folder on the Kobo. The resulting layout should be:

   ```text
   .adds/koreader/plugins/kobocodex.koplugin/
     _meta.lua
     main.lua
     …other plugin files…
     connection.json
   ```

4. Safely eject the Kobo and restart KOReader.
5. Connect the Kobo to the same private network as the Mac, keep the bridge
   running, and open KOReader’s main menu → **Kobo Codex**.
6. Look for **refreshed** and the time in the idle chat title. This confirms
   that the Kobo reached the paired Mac without sending a question. To test
   Codex as well, type a short question and tap **Send**.

Copy **only `connection.json`** from `.private/` to the Kobo. The server key,
Codex profile, and OpenAI credentials stay on the Mac. The pairing file contains
a secret token; keep it private.

## Use it while reading

- **Reopen chat without selecting text:** open KOReader's **Tools** tab (wrench)
  and choose **Kobo Codex**. Your current conversation, draft and attachment
  resume. **Resume Codex chat** is also available as a configurable gesture
  action; no gesture binding is changed automatically.
- **Explain a passage:** select text in your book and tap **Explain** in
  KOReader’s selection menu. This immediately submits the selected text with a
  preset explanation request.
- **Ask about a passage:** select text and tap **Ask Codex**. Tap **Passage** to
  preview the attachment or detach it, type your question, then tap **Send**.
  Opening Ask or previewing a passage does not submit it.
  Ask keeps KOReader's existing temporary selection visible. Use KOReader's
  **Highlight** action when you want to save a permanent annotation.
- **Ask by voice.** Open **Ask Codex** on a selection or **Tools → Kobo Codex**
  on a page. Tap **Listen** in either reading layout. When the microphone is
  ready, the chat and keyboard disappear. A blinking circle on a white square
  appears in the upper-right corner. Speak, then **tap the circle to send** or
  **hold it to cancel**. Typed drafts and ink stay separate.
  Each voice question includes the attached quote, even on follow-ups. Use
  **Expand → Detach** to switch back to page text. With no attachment the plugin
  captures the current physical PDF page or visible text in a reflowable book
  when you tap Listen. A scan without text or a page over 12,000 UTF-8 bytes
  blocks recording. Select a shorter quote if available.
- **Continue the conversation:** type a follow-up below the answer. Replies
  appear when the turn finishes. Use **Stop** to interrupt a response.
  Ask Codex can draw on general knowledge, explore broader ideas, and use hosted
  live web search. It receives the excerpts or page text you submit,
  and has no local file-writing tools.
- **Return to the book:** tap **Read**. A question already submitted can finish
  while the note is closed.
- **Recover from a Wi-Fi drop:** With reply updates enabled, the open chat
  retries a failed state check after one second and then three seconds. It
  shows **reconnecting…** during those attempts. Use **More → Refresh**
  (tap **Expand** first in the compact note) to check again immediately.
  Closing the chat or pausing updates cancels pending checks.
- **Write a question:** tap **Expand**, then **Pen**, write on the pad, and tap
  **Send**. Handwriting is recognized on the Mac before the resulting text is
  submitted. **More → Preview handwriting** lets you review it first.
- **Separate book chats:** each PDF or other book has its own conversation.
  The bridge saves a private Codex thread ID for each book. After a Mac or
  Kobo restart, the next question resumes that same thread. Opening the chat
  reads local history without sending a question. There is no exchange cap.
  Codex automatically compacts long conversations while the Mac keeps
  the local transcript.
  In the expanded view, **More → New chat** archives that book's conversation
  before starting a blank one.

For updates that change how the plugin and bridge communicate, update both
from the same checkout.

**Recovering a conversation.** Chats from earlier versions lack a persistent
Codex thread. When you next send a question in one of those chats, choose
**Recover and send** to start a replacement thread with recent saved exchanges
and submit that question. The same choice appears if the original thread is
missing. Cancel keeps the conversation unchanged. Connection errors do not
start a replacement thread.

**Saved conversations:** New chat archives the current book conversation
on the Mac. **Expand → More → Chat history** lists saved conversations for that
book and lets you reopen one, saving the current chat first. Saved archives
survive bridge restarts. See [chats and archives](docs/CHATS.md).

Reading interactions open in a compact note. **Expand** opens the full controls
and writing pad; **Compact** returns to the note. The reader checkpoints drafts and unsent ink locally and restores them when you reopen the composer.

The bridge saves working chats in its private runtime directory. Native book
sessions also persist under `.private/codex-home/` on the Mac. They can include
the text sent with your questions. Keep this directory and the working chat
database together when migrating the bridge. An interrupted turn retains its question. Send, Explain and stopping a voice recording can each start a model turn.

## Obsidian companion preview

The Mac bridge stays central: Kobo questions go directly to the bridge and Codex.
The optional Obsidian companion imports saved conversations into its own vault.
When Obsidian is closed, notes wait in the bridge's private queue.

```sh
npm ci --prefix obsidian-kodex
npm run package:obsidian
npm run pair:obsidian
```

1. Extract `.local/releases/kodex-companion.zip` into your vault's
   `.obsidian/plugins/` folder, so it contains `kodex-companion/main.js` and
   `manifest.json`. In Finder, **Command-Shift-.** shows the hidden `.obsidian`
   folder; create `plugins` inside it if needed.
2. Reload Obsidian and enable **KOdex Companion** under **Settings → Community
   plugins**. Archive working book chats, then restart the Mac bridge to enable
   its private Unix socket. Disable the old Obsidian companion before replacing it. After both components are updated, use `npm run pair:obsidian -- rotate` to retire the old TCP credential.
3. In **Settings → KOdex Companion**, choose **Connect this vault** and enter the
   Application Support pairing path printed by the command. Keep that file
   outside the vault; Documents access is not required for pairing.
4. Choose **Send connection sample**, then **Import a saved conversation** when
   ready. Notes appear in **Reading → KOdex** by default. Change **Notes folder**
   in the plugin's settings, or use **Open last imported note** in the command
   palette to find a note received in the current session.

Existing pre-0.1.2 pairings can be moved with
`npm run pair:obsidian -- migrate` from the configured runtime; reload the updated
plugin afterward.

This development preview supports macOS desktop and explicit archive imports;
Kobo save actions for active chats/individual answers are still pending. It is
not yet listed in the Obsidian community directory. See the
[installation and recovery guide](obsidian-kodex/README.md) and
[integration design](docs/OBSIDIAN.md).

## Books and privacy

Open your books normally in KOReader. For an optional PDF folder convention,
see [the library guide](docs/LIBRARY.md): keep local PDFs in `library/pdfs/` and
copy them by USB to `Books/KOdex/` on the Kobo. The local `library/` tree is
ignored by Git; create it yourself on a fresh checkout if you want to use it.

The plugin sends the selected text, your question, and available numeric page
references when you explicitly tap **Send** or **Explain**. Tapping the recording circle sends
the transcript and the attached quote or current page text. Audio stays in
memory on the Mac. KOdex does not upload
the whole book, download another PDF copy, or create a search index.
Whole-document search, automatic PDF sync, scanned-page OCR,
and handwriting annotations on PDF pages are not available.

The Kobo-to-Mac connection uses pinned TLS and a device token. Handwriting
strokes go to the Mac’s local recognizer; submitted text and conversation
context go to OpenAI. Provider retention follows your account or workspace
settings. Keep `.private/` and `connection.json` out of shared files and backups
you intend to publish. Anyone with the device token can access this bridge’s
conversation while it is running. The bridge includes a sensitive-text filter,
but you should still avoid sending secrets.

## Troubleshooting

| Problem | What to check |
| --- | --- |
| Kobo Codex is missing from the menu | Check that `kobocodex.koplugin` is directly inside `.adds/koreader/plugins/`, then restart KOReader. |
| “Install connection.json by USB first” | Copy `.private/connection.json` into the installed plugin folder and restart KOReader. |
| **Bridge port already in use** | KOdex could not verify the listener. If you recognize your running Terminal bridge, press **Control-C** in that window, then choose **Start Bridge**. Leave unfamiliar processes alone. |
| **Listen** fails or misses the first words | Check that the AirPods are connected to the Mac and the menu shows the correct microphone and language. Run **Test Microphone…**. On the Kobo, wait for the blinking circle before speaking. |
| The Kobo cannot connect | Keep the Mac awake and the bridge running. Check both devices’ network, the Mac’s current IPv4 address, firewall access to port 9443, and whether guest Wi-Fi isolates devices. |
| Send wasn't confirmed | Check **More → Refresh** before trying again. The Mac may already have the question. The reader keeps the draft and never automatically resends it. |
| The bridge asks you to sign in | Stop it, run `./sign-in.command`, finish authentication, then restart it. |
| Setup says `.private` already exists | Use the existing pairing if this is a configured installation. Do not delete it just to retry setup; it contains credentials and pairing state. |
| The Mac’s IP address changed | Update `host` in both `.private/bridge.json` on the Mac and `connection.json` on the Kobo to the new private IPv4 address. Preserve the token and fingerprint, then restart the bridge and KOReader. |
| Certificate or pin verification fails | Check that the Kobo’s pairing file belongs to this bridge. If the certificate was replaced, transfer the matching pairing file deliberately over USB. |
| Pen input is unavailable | Check stylus support and KOReader 2026.07 or newer. Build the Mac recognizer and restart the bridge. Keyboard input remains available. |
| A right-edge black bar appears | This is an unresolved display issue. See [display troubleshooting](docs/DISPLAY-ISSUE.md). |
| Restricted Codex startup fails | Check Node 22 and the configured native Codex executable. macOS or CLI updates can affect sandbox compatibility; retain the sandbox restrictions when investigating. |

## Development and technical details

For contributors, [architecture](docs/ARCHITECTURE.md),
[handoff notes](docs/HANDOFF.md), and the [roadmap](docs/ROADMAP.md) contain
the current implementation and outstanding work. Detailed behavior is documented in
[selection flow](docs/SELECTION-FLOW.md), [reading note UI](docs/NOTE-UI.md), and
[handwriting](HANDWRITING.md). The [security guide](docs/SECURITY.md) explains
current trust boundaries, credential storage, privacy limits, and additional checks.

Run the Node checks with Node 22 (the companion load test builds its installable
bundle, so install the development build dependency first):

```sh
npm ci --prefix obsidian-kodex
npm test
```

Lua client checks include `lua test/selection_test.lua`,
`luajit test/ui_2025_test.lua`, and `lua test/transport_test.lua`.
Run `node build-voice.mjs --check` to compile and launch the helper without accessing a microphone.
To check microphone startup with synthetic samples, run

```sh
mkdir -p outputs
swiftc -parse-as-library -D VOICE_TEST -target arm64-apple-macosx26.0 \
  voice/Voice.swift test/voice_startup.swift -o outputs/voice-startup-test
outputs/voice-startup-test
```

After `node build-menu.mjs`, test the packaged control channel with a simulated
microphone and no network listener.

```sh
swiftc -parse-as-library -D MENU_APP -target arm64-apple-macosx26.0 \
  voice/Voice.swift voice/menu/Bridge.swift test/menu_process.swift -o outputs/menu-process-test
outputs/menu-process-test "$(command -v node)"
```

To test Terminal bridge identification and shutdown with a disposable Node
process and a simulated listener, run

```sh
swiftc -parse-as-library -D MENU_APP -target arm64-apple-macosx26.0 \
  voice/Voice.swift voice/menu/Bridge.swift voice/menu/TerminalBridge.swift \
  test/terminal_bridge.swift -o outputs/terminal-bridge-test
outputs/terminal-bridge-test "$(command -v node)"
```

Live transport, OCR, and macOS sandbox checks have additional prerequisites
described in the technical documentation. Local UI tests do not verify physical
e-ink rendering.
