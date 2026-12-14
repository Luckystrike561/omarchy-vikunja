# Working on omarchy-vikunja

## Layout

| Path | Is |
|---|---|
| `bin/vikunja-tasks` | The only code that talks to Vikunja, herdr and lazyworktree. Bash, `curl`, `jq` |
| `plugin/` | The Omarchy shell overlay `luckystrike561.vikunja`, linked whole into `~/.config/omarchy/plugins` |
| `omp/vikunja-task.md` | The omp command a dispatched task runs |
| `mise-tasks/` | `install` and `uninstall` |
| `test/` | bats suite, stubs on `PATH`, fixtures |

## Commands

`mise run check` before every commit: shellcheck, shfmt, `omarchy plugin validate`
and the bats suite. `mise run toggle` opens the overlay. The shell caches the
overlay's compiled QML: neither saving nor `reloadPlugins` picks up an edit
under `plugin/`, so run `mise run reload` (a shell restart) before looking.

## Invariants

- The plugin never holds the Vikunja token and never builds a shell line. It
  starts `vikunja-tasks` with an argv array and passes only a task id and the
  instructions typed into the overlay.
- Every string from Vikunja is untrusted: `PlainText` in QML, bounded lengths in
  both the CLI's `jq` and the overlay's `sanitizedTask`.
- The token reaches `curl` through a file descriptor, never its argv. A test
  asserts it.
- The JSON `vikunja-tasks list` prints is the contract with `Vikunja.qml`. Change
  both sides and the bats assertions together.
