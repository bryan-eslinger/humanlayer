# HumanLayer for Neovim

Task browsing and session conversations: a project tree, a Telescope task spotlight, live transcripts, persistent prompt drafts, and bridge recovery. Host inspection, approvals, and review actions are outside this slice.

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

Bridge/editor restart restores drafts but never sends them. Pending sends are persisted with their exact submitted text. Disconnects/timeouts leave an unknown outcome; check the conversation and queued messages in another HumanLayer client before an explicit resend, which requires confirmation. Newer composer edits survive an earlier send's success. A protocol-2 Lua runtime must be installed with the matching rebuilt bridge; restart Neovim after updating both.

Tests require explicitly installed Telescope and plenary runtimes, supplied through `HUMANLAYER_TEST_TELESCOPE` and `HUMANLAYER_TEST_PLENARY`. Optional `HUMANLAYER_TEST_NVIM` and `HUMANLAYER_TEST_NODE` select executables. `bun --bun run --cwd apps/neovim test` builds and runs bridge, isolated Lua, and real Node/Neovim smoke suites. Missing prerequisites fail rather than skip. Tests use temporary XDG/credential directories and a separate fake-backend entrypoint; production has no fake-backend switch.
