# omarchy-vikunja

Your open Vikunja tasks in a floating overlay, driven from the keyboard. Enter on a
task hands it to omp in herdr: in the workspace of the task's repo, in a fresh
worktree, as the herdr agent `vikunja-<id>`.

```mermaid
flowchart LR
  P[Omarchy overlay] -->|task id| D[vikunja-tasks dispatch]
  D --> W[lazyworktree vikunja-id]
  W --> H[herdr tab in the repo's workspace]
  H --> O["omp /vikunja-task id"]
  O -->|vikunja MCP| V[(comment on the task)]
```

## Install

```sh
mise install          # bats, jq, shellcheck, shfmt
mise run install      # links, config, keybinding
```

`install` links `bin/vikunja-tasks` into `~/.local/bin`, `omp/vikunja-task.md`
into `~/.omp/agent/commands`, and `plugin/` into
`~/.config/omarchy/plugins/luckystrike561.vikunja`, so edits here are live. It
writes `~/.config/vikunja-tasks/config` from `config.example` the first time.
It binds `VIKUNJA_KEYBIND` from `mise.toml` (`SUPER + ALT + T`) to the overlay
in a marked block of `~/.config/hypr/bindings.lua`. Change the key there and run
`install` again to move it. `mise run uninstall` takes it all back out and keeps
the config.

## Keys

In the list:

| Key | Does |
|---|---|
| `j` `k` `↑` `↓` | Move |
| `Enter`, double click | Show the task: description, labels, due date, comments |
| `n` | Add a task: type it in your words, omp fills in the rest |
| `a` | Run the task with omp, in a herdr workspace you pick |
| `i` | The same, with extra instructions for omp first |
| `d` | Mark it done |
| `o` | Open it in the browser |
| `Tab` `Shift+Tab`, `1`-`9`, click | Switch project tab (`1` is every project) |
| `/` | Filter by title, project, repo or label, inside the tab |
| `r` | Refresh |
| `Esc` | Clear the filter, then close |

In a task, `a`, `i`, `d` and `o` act on it, `j` `k` `Space` `Page Up/Down`
scroll, and `Esc`, `Backspace` or `h` go back to the list.

## Where a task runs

1. A `repo:<name>` label naming a git checkout directly under one of
   `VIKUNJA_REPO_ROOTS`.
2. Else a Vikunja project named like such a checkout.
3. Else `VIKUNJA_SCRATCH_DIR`, in a herdr workspace named after the project.

A repo task gets the herdr workspace labeled with the repo name, created when
missing, and a tab whose cwd is the `lazyworktree` checkout `vikunja-<id>`
branched off `origin`'s default branch. Running the same task again while its
agent is alive does nothing. Once the agent is gone it reuses the worktree.

`a` first lists your herdr workspaces with their cwd and preselects the one
named after the repo or project. When none has that name, a "new workspace"
entry comes first and creates it. Picking another workspace opens the tab
there: a repo task still runs in its worktree, a task without a repo starts in
that workspace's cwd. The last entry always creates a fresh workspace under a
name you type, prefilled with the repo or project, at the repo or else
`VIKUNJA_SCRATCH_DIR`. From a terminal: `vikunja-tasks workspaces`, then
`vikunja-tasks dispatch <task-id> "<instructions>" --workspace <id>` or
`--new-workspace "<name>"`.

`/vikunja-task` reads the task through the vikunja MCP server, does the work,
opens a draft pull request for a repo task, and comments on the task. It never
marks the task done: you do, with `d`, after reviewing.

## Safety

Task text is untrusted. `/mail-triage` turns emails into tasks, and omp runs
without asking. The overlay shows every string as plain text and passes only the
task id and your instructions to the CLI, never through a shell.
`/vikunja-task` treats the task as a specification and lists anything asking
for secrets, other repositories or live changes as a step left to you.
Narrow `VIKUNJA_FILTER` to keep tasks you have not vetted out of the overlay, for
example `done = false && labels in 4` where 4 is the id of an `omp` label
(Vikunja filters labels by id, not title).

## Adding a task

`n` opens a line for a task in plain words, such as `urgent: fix the curie
login redirect by friday`. `vikunja-tasks add` asks omp, with no tools, to
turn it into a title, a Markdown description, a due date, a priority, a
project and labels, then checks each field itself before creating the task:
an unknown project falls back to the active tab's (else `Inbox`), only labels
that exist or a `repo:<name>` label for a known checkout are kept, and a due
date that is not ISO 8601 is dropped. The list refreshes and selects the new
task once it exists. From a terminal: `vikunja-tasks add "<text>" [project]`.

A dispatch or an add runs detached from the shell. Its errors go to
`~/.local/state/vikunja-tasks/vikunja-tasks.log`, and a failure raises a
notification.

## Develop

```sh
mise run check   # lint + test
mise run toggle  # open or close the overlay, as the keybinding does
mise run reload  # restart the shell to load QML edits
```

The tests run `bin/vikunja-tasks` against stubbed `curl`, `herdr`,
`lazyworktree` and `notify-send` from `test/stubs`, with real git repos.
