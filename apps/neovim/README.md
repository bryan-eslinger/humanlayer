# HumanLayer for Neovim

Read-only task browsing: a project tree, a Telescope task spotlight, session identity/status, and bridge recovery. Conversation, host inspection, and review actions are outside this slice.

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

Tests require explicitly installed Telescope and plenary runtimes, supplied through `HUMANLAYER_TEST_TELESCOPE` and `HUMANLAYER_TEST_PLENARY`. Optional `HUMANLAYER_TEST_NVIM` and `HUMANLAYER_TEST_NODE` select executables. `bun --bun run --cwd apps/neovim test` builds and runs bridge, isolated Lua, and real Node/Neovim smoke suites. Missing prerequisites fail rather than skip. Tests use temporary XDG/credential directories and a separate fake-backend entrypoint; production has no fake-backend switch.
