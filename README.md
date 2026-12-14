# omarchy-vikunja

Your open Vikunja tasks in the Omarchy bar, driven from the keyboard. Enter on a
task hands it to omp in herdr: in the workspace of the task's repo, in a fresh
worktree, as the herdr agent `vikunja-<id>`.

```mermaid
flowchart LR
  P[Omarchy panel] -->|task id| D[vikunja-tasks dispatch]
  D --> W[lazyworktree vikunja-id]
  W --> H[herdr tab in the repo's workspace]
  H --> O["omp /vikunja-task id"]
  O -->|vikunja MCP| V[(comment on the task)]
```

## Install

```sh
mise install          # bats, jq, shellcheck, shfmt
mise run install      # links, config, plugin on the bar
```

`install` links `bin/vikunja-tasks` into `~/.local/bin`, `omp/vikunja-task.md`
into `~/.omp/agent/commands`, and `plugin/` into
`~/.config/omarchy/plugins/luckystrike561.vikunja`, so edits here are live. It
writes `~/.config/vikunja-tasks/config` from `config.example` the first time.
`mise run uninstall` takes it all back out and keeps the config.

Summon the panel from a Hyprland binding with
`omarchy-shell luckystrike561.vikunja toggle`.

## Keys

| Key | Does |
|---|---|
| `j` `k` `↑` `↓` | Move |
| `Enter`, double click | Run the task with omp |
| `i` | Run it with extra instructions for omp |
| `d` | Mark it done |
| `o` | Open it in the browser |
| `/` | Filter by title, project, repo or label |
| `r` | Refresh |
| `Esc` | Clear the filter, then close |
| `Tab` | Next panel on the bar |

## Where a task runs

1. A `repo:<name>` label naming a git checkout directly under one of
   `VIKUNJA_REPO_ROOTS`.
2. Else a Vikunja project named like such a checkout.
3. Else `VIKUNJA_SCRATCH_DIR`, in a herdr workspace named after the project.

A repo task gets the herdr workspace labeled with the repo name, created when
missing, and a tab whose cwd is the `lazyworktree` checkout `vikunja-<id>`
branched off `origin`'s default branch. Running the same task again while its
agent is alive does nothing. Once the agent is gone it reuses the worktree.

`/vikunja-task` reads the task through the vikunja MCP server, does the work,
opens a draft pull request for a repo task, and comments on the task. It never
marks the task done: you do, with `d`, after reviewing.

## Safety

Task text is untrusted. `/mail-triage` turns emails into tasks, and omp runs
without asking. The panel shows every string as plain text and passes only the
task id and your instructions to the CLI, never through a shell.
`/vikunja-task` treats the task as a specification and lists anything asking
for secrets, other repositories or live changes as a step left to you.
Narrow `VIKUNJA_FILTER` to keep tasks you have not vetted out of the panel, for
example `done = false && labels in 4` where 4 is the id of an `omp` label
(Vikunja filters labels by id, not title).

A dispatch runs detached from the shell. Its errors go to
`~/.local/state/vikunja-tasks/dispatch.log`, and a failure raises a
notification.

## Develop

```sh
mise run check   # lint + test
mise run look    # render the bar widget, list QML errors
mise run reload  # force the shell to reload plugins
```

The tests run `bin/vikunja-tasks` against stubbed `curl`, `herdr`,
`lazyworktree` and `notify-send` from `test/stubs`, with real git repos.
