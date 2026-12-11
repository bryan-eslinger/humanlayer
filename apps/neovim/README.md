# HumanLayer for Neovim

Task browsing, session conversations, and actionable attention: a project tree, a Telescope task spotlight, live transcripts, persistent prompt drafts, structured approvals/questions, Needs you, and bridge recovery. Host inspection, task launch, and review actions are outside this slice.

Requires Node 24+, Neovim 0.10+, Telescope, and plenary.nvim. Automated validation uses an isolated Neovim 0.11.5 runtime; the user's installed Neovim version remains to be confirmed. No global mappings are installed by default.

Build with `bun --bun run --cwd apps/neovim build`, then add `apps/neovim` to your runtime path (or load it as a local plugin). An installation needs `lua/`, `plugin/`, and `dist/bridge.js`; it does not need a source checkout. Do not install `dist/test-bridge.js`.

```lua
require('humanlayer').setup({
  environment = 'local', -- Same environment as your humanlayer CLI login
  apiOrigin = 'http://localhost:8700', -- Use your actual configured endpoints
  syncOrigin = 'http://localhost:8888',
  mappings = { tasks = '<leader>st', hosts = '<leader>sh', restart = '<leader>hr' },
})
```

Endpoints have no defaults. They may also be supplied through `HUMANLAYER_NVIM_ENVIRONMENT`, `HUMANLAYER_NVIM_API_ORIGIN`, and `HUMANLAYER_NVIM_SYNC_ORIGIN`. Use the exact API/sync pair for the CLI environment; remote origins require HTTPS. Log in using the CLI's environment option, then use `:HumanLayer open`, `:HumanLayer toggle`, `:HumanLayer tasks`, or `:HumanLayer restart`. Enter expands tree groups or opens a session. Session buffers and hidden tree buffers retain interests until wiped. Projects refresh every 30 seconds; task/session shapes are live. The server enforces user/organization access. Tokens never cross into Lua.

Offline buffers remain visible and labeled stale. Recovery replaces backend state, preserving expansion, selection, and windows. Five automatic restart attempts use bounded backoff; login/configuration/protocol failures require an explicit fix and restart. Manual restart waits for the previous child to exit before creating another one.

## Conversations and drafts

Open a session from the tree with Enter. The read-only transcript shows messages and collapsed tool summaries; Enter on a tool toggles its captured input/result/error details. Conversation detail refreshes through the authenticated, paginated per-session events API once per second while a transcript or composer buffer exists, including hidden buffers. It does not subscribe to organization-wide conversation events. This is persisted-event refresh, not token-by-token streaming. Wiping the final session buffer releases its detail follower.

Press `c` in the transcript to open a separate Markdown composer split. Use normal multiline editing, `:write` to save locally without sending, and `:close` to hide the split. Reopen with `c`; `:HumanLayerTranscript` in a composer returns to its transcript. `:HumanLayerSend` (or normal-mode Ctrl-S) sends normally, queuing while the agent is busy. `:HumanLayerInterruptAndSend` (or normal-mode `<localleader>i`) is the separate explicit interruption action. These commands and mappings are buffer-local. Terminal flow control can intercept Ctrl-S; the command works independently of that mapping.

Drafts autosave under `stdpath('state')/humanlayer/`, scoped by verified environment, API/sync endpoints, account, organization, and session. Directories are mode 0700 and immutable revision files are mode 0600, written via fsync and atomic rename. Composer buffers use no swap or persistent undo; `:write` uses a custom local-state writer, not normal file/backup creation. Concurrent editors retain divergent revision heads and offer a draft chooser instead of overwriting each other. Revision history is retained; no automatic cleanup is performed. A failed save reports an error and prevents sending; keep the editor open until storage works again.

Bridge/editor restart restores drafts but never sends them. Pending sends are persisted with their exact submitted text. Disconnects/timeouts leave an unknown outcome; check the conversation and queued messages in another HumanLayer client before an explicit resend, which requires confirmation. Newer composer edits survive an earlier send's success. The protocol-3 Lua runtime must be installed with the matching rebuilt bridge; fully restart Neovim after updating both. Restarting only the bridge does not reload Lua.

## Requests and Needs you

Use the top-level Needs you tree entry or `:HumanLayer needs_you`. Enter opens the originating session. Task rows and spotlight entries aggregate independent `[Unread]` and `[Needs you: N]` labels even when sessions are collapsed. Session status remains separate. Pending tool approvals, plan confirmations, tool-backed questions, and failed/stalled sessions contribute attention; idle status and extracted next-step suggestions do not. Prose-only questions are not classified as durable requests. The overview follows task/session summaries and approvals, not every conversation.

Press `r` or run `:HumanLayerRequests` in a transcript, select a pending request, and inspect its details. Press `r` or run `:HumanLayerRespond` in the request buffer to choose a response. Tools offer approval once or denial with feedback; plans offer building or continued planning with feedback. No standing permission suggestions are applied. Questions offer single/multiple selections and your own answer. Unknown or malformed question inputs show their details and offer a free-text answer instead of guessing a schema. Answers use the backend's denial-feedback compatibility path; this translation is owned by the bridge.

Denial feedback and fallback answers open separate editable Markdown buffers. Enter multiline text, then run the buffer-local `:HumanLayerRespond`. Question selections, feedback, and approvals show a read-only response preview and require explicit confirmation before sending. Cancelling or closing never sends. Feedback and response previews remain in editor memory, not the persistent prompt-draft store; save needed text elsewhere before exiting Neovim. Bridge recovery retains these buffers and unconfirmed-response guards. A rejected response retains text and allows another explicit attempt; a disconnected/timed-out response is unconfirmed and is not replayed. Check the originating conversation or another client to reconcile it. An unconfirmed request revision is blocked from resending in the same editor. Attention remains authoritative until backend updates remove the pending request.

Unread records observed transitions into input-ready state outside conversations visible in the current tab. Viewing the conversation clears only unread, not approvals. Task/artifact/diff navigation does not clear it. Initial and reconnect snapshots do not manufacture historical unread. Unread survives bridge recovery in memory but resets on editor restart or an authenticated identity change. It is not synchronized with other clients.

Tests require explicitly installed Telescope and plenary runtimes, supplied through `HUMANLAYER_TEST_TELESCOPE` and `HUMANLAYER_TEST_PLENARY`. Optional `HUMANLAYER_TEST_NVIM` and `HUMANLAYER_TEST_NODE` select executables. `bun --bun run --cwd apps/neovim test` builds and runs bridge, isolated Lua, and real Node/Neovim smoke suites. Missing prerequisites fail rather than skip. Tests use temporary XDG/credential directories and a separate fake-backend entrypoint; production has no fake-backend switch.
