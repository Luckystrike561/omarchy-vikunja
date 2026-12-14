#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export FIXTURES=$BATS_TEST_DIRNAME/fixtures
  export PATH=$BATS_TEST_DIRNAME/stubs:$PATH
  export STUB_LOG=$BATS_TEST_TMPDIR/calls.log
  export STUB_WORKSPACES=$FIXTURES/workspaces.json
  export STUB_WORKTREES=$BATS_TEST_TMPDIR/worktrees
  export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
  export VIKUNJA_TASKS_CONFIG=$BATS_TEST_TMPDIR/config
  export VIKUNJA_URL=https://vikunja.test
  export VIKUNJA_TOKEN_COMMAND="printf secret-token"
  export VIKUNJA_REPO_ROOTS=$BATS_TEST_TMPDIR/project:$BATS_TEST_TMPDIR/Work
  export VIKUNJA_SCRATCH_DIR=$BATS_TEST_TMPDIR/scratch
  export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@test GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@test
  : >"$STUB_LOG"

  git init --quiet --bare --initial-branch=main "$BATS_TEST_TMPDIR/origin/curie.git"
  git clone --quiet "$BATS_TEST_TMPDIR/origin/curie.git" "$BATS_TEST_TMPDIR/project/curie" 2>/dev/null
  git -C "$BATS_TEST_TMPDIR/project/curie" commit --quiet --allow-empty -m init
  git -C "$BATS_TEST_TMPDIR/project/curie" push --quiet origin main
  git -C "$BATS_TEST_TMPDIR/project/curie" remote set-head origin main
  git init --quiet --initial-branch=trunk "$BATS_TEST_TMPDIR/Work/keyboard"
  git -C "$BATS_TEST_TMPDIR/Work/keyboard" commit --quiet --allow-empty -m init
  git init --quiet "$BATS_TEST_TMPDIR/Work/curie"
}

vikunja_tasks() {
  "$BATS_TEST_DIRNAME/../bin/vikunja-tasks" "$@"
}

@test "list targets a repo by label, then by project name, and sorts dated tasks first" {
  run vikunja_tasks list
  [ "$status" -eq 0 ]
  [ "$(jq -c 'map(.id)' <<<"$output")" = '[7,3,5,9]' ]
  [ "$(jq -c 'map(.repo)' <<<"$output")" = '["keyboard","curie",null,null]' ]
  [ "$(jq -r '.[1].repo_path' <<<"$output")" = "$BATS_TEST_TMPDIR/project/curie" ]
  [ "$(jq -r '.[1].project' <<<"$output")" = "Work" ]
  [ "$(jq -r '.[1].url' <<<"$output")" = "https://vikunja.test/tasks/3" ]
}

@test "list puts a higher priority first among tasks due the same day, whatever the hour" {
  page=$BATS_TEST_TMPDIR/fixtures
  mkdir -p "$page"
  cp "$FIXTURES"/*.json "$page"
  jq '.items += [{"id": 11, "title": "Urgent", "project_id": 1, "due_date": "2027-01-10T19:00:00+01:00", "priority": 4, "labels": null}]' \
    "$FIXTURES/tasks-page-2.json" >"$page/tasks-page-2.json"
  FIXTURES=$page run vikunja_tasks list
  [ "$status" -eq 0 ]
  [ "$(jq -c 'map(.id)' <<<"$output")" = '[7,11,3,5,9]' ]
}

@test "list drops Vikunja's zero due date and bounds titles" {
  run vikunja_tasks list
  [ "$status" -eq 0 ]
  [ "$(jq -c 'map(.due)' <<<"$output")" = '["2027-01-05T09:00:00+01:00","2027-01-10T18:00:00+01:00",null,null]' ]
  [ "$(jq -r '.[3].title | length' <<<"$output")" -eq 200 ]
}

@test "list reads every page and keeps the token off the curl command line" {
  run vikunja_tasks list
  [ "$status" -eq 0 ]
  grep -q 'GET /api/v2/tasks page=2 filter=done = false' "$STUB_LOG"
  [ "$(grep -c 'auth=Authorization: Bearer secret-token' "$STUB_LOG")" -eq 3 ]
}

@test "the environment overrides the config file, which refuses unknown keys" {
  printf 'VIKUNJA_FILTER=priority > 3\n' >"$VIKUNJA_TASKS_CONFIG"
  VIKUNJA_FILTER='done = true' run vikunja_tasks list
  [ "$status" -eq 0 ]
  grep -q 'filter=done = true' "$STUB_LOG"

  printf 'VIKUNJA_TOKEN=leak\n' >"$VIKUNJA_TASKS_CONFIG"
  run vikunja_tasks list
  [ "$status" -eq 1 ]
  [[ $output == *"unknown key VIKUNJA_TOKEN"* ]]
}

@test "dispatch of a repo task opens a worktree tab in the repo's workspace and prompts omp" {
  run vikunja_tasks dispatch 3 $'add a test\n  for the  redirect'
  [ "$status" -eq 0 ]
  grep -q "lazyworktree cwd=$BATS_TEST_TMPDIR/project/curie create --from-branch origin/main --update-on-existing --silent --output-selection .* vikunja-3$" "$STUB_LOG"
  grep -qx "herdr tab create --workspace w-curie --cwd $STUB_WORKTREES/vikunja-3 --label #3 Fix login --no-focus" "$STUB_LOG"
  grep -qx 'herdr agent start vikunja-3 --kind omp --pane p-task' "$STUB_LOG"
  grep -qx 'herdr agent prompt vikunja-3 /vikunja-task 3 add a test for the redirect' "$STUB_LOG"
  run ! grep -q 'workspace create' "$STUB_LOG"
}

@test "dispatch from a repo without origin branches off its checked-out branch" {
  run vikunja_tasks dispatch 7
  [ "$status" -eq 0 ]
  grep -q "lazyworktree cwd=$BATS_TEST_TMPDIR/Work/keyboard create --from-branch trunk " "$STUB_LOG"
  grep -qx "herdr workspace create --cwd $STUB_WORKTREES/vikunja-7 --label keyboard --no-focus" "$STUB_LOG"
  grep -qx 'herdr agent prompt vikunja-7 /vikunja-task 7' "$STUB_LOG"
}

@test "dispatch of a task without a repo runs in the scratch dir, in a workspace named after its project" {
  run vikunja_tasks dispatch 5
  [ "$status" -eq 0 ]
  run ! grep -q lazyworktree "$STUB_LOG"
  grep -qx "herdr workspace create --cwd $VIKUNJA_SCRATCH_DIR --label Personal --no-focus" "$STUB_LOG"
}

@test "a new workspace runs omp in its own first tab instead of opening a second one" {
  run vikunja_tasks dispatch 5
  [ "$status" -eq 0 ]
  grep -qx 'herdr tab rename w-new:t1 #5 Plan holiday' "$STUB_LOG"
  grep -qx 'herdr agent start vikunja-5 --kind omp --pane w-new:p1' "$STUB_LOG"
  run ! grep -q 'tab create' "$STUB_LOG"
}

@test "dispatch truncates a long title in the tab label" {
  run vikunja_tasks dispatch 9
  [ "$status" -eq 0 ]
  label=$(sed -n 's/^herdr tab rename [^ ]* \(.*\)$/\1/p' "$STUB_LOG")
  [ "${#label}" -eq 40 ]
  [[ $label == "#9 xxx"*"…" ]]
}

@test "workspaces lists each herdr workspace with its focused pane's cwd" {
  run vikunja_tasks workspaces
  [ "$status" -eq 0 ]
  [ "$(jq -c . <<<"$output")" = '[{"id":"w-specs","label":"specs","cwd":"/stub/w-specs/fg"},{"id":"w-curie","label":"curie","cwd":"/stub/w-curie/fg"}]' ]
}

@test "dispatch to a chosen workspace keeps the repo worktree as cwd" {
  run vikunja_tasks dispatch 3 '' --workspace w-specs
  [ "$status" -eq 0 ]
  grep -qx "herdr tab create --workspace w-specs --cwd $STUB_WORKTREES/vikunja-3 --label #3 Fix login --no-focus" "$STUB_LOG"
  run ! grep -q 'workspace create' "$STUB_LOG"
}

@test "dispatch of a task without a repo to a chosen workspace starts in its cwd" {
  run vikunja_tasks dispatch 5 'go' --workspace w-curie
  [ "$status" -eq 0 ]
  grep -qx "herdr tab create --workspace w-curie --cwd /stub/w-curie/fg --label #5 Plan holiday --no-focus" "$STUB_LOG"
  grep -qx 'herdr agent prompt vikunja-5 /vikunja-task 5 go' "$STUB_LOG"
}

@test "dispatch refuses a workspace herdr does not have, or a malformed id" {
  run vikunja_tasks dispatch 3 '' --workspace w-gone
  [ "$status" -ne 0 ]
  run ! grep -q 'tab create' "$STUB_LOG"
  run ! grep -q lazyworktree "$STUB_LOG"
  run vikunja_tasks dispatch 5 '' --workspace 'w; rm -rf ~'
  [ "$status" -eq 1 ]
}

@test "dispatch to a new workspace creates it even when one has that label" {
  run vikunja_tasks dispatch 3 --new-workspace curie
  [ "$status" -eq 0 ]
  grep -qx "herdr workspace create --cwd $STUB_WORKTREES/vikunja-3 --label curie --no-focus" "$STUB_LOG"
  run ! grep -q 'tab create' "$STUB_LOG"
  grep -qx 'herdr agent prompt vikunja-3 /vikunja-task 3' "$STUB_LOG"
}

@test "dispatch to a new workspace for a task without a repo starts in the scratch dir" {
  run vikunja_tasks dispatch 5 'go' --new-workspace 'Holiday plans'
  [ "$status" -eq 0 ]
  grep -qx "herdr workspace create --cwd $VIKUNJA_SCRATCH_DIR --label Holiday plans --no-focus" "$STUB_LOG"
  grep -qx 'herdr tab rename w-new:t1 #5 Plan holiday' "$STUB_LOG"
}

@test "dispatch refuses an empty or multi-line new workspace label" {
  run vikunja_tasks dispatch 5 '' --new-workspace ''
  [ "$status" -eq 1 ]
  run vikunja_tasks dispatch 5 '' --new-workspace $'a\nb'
  [ "$status" -eq 1 ]
  run ! grep -q 'workspace create' "$STUB_LOG"
}

@test "dispatch leaves a task alone when its agent is already running" {
  STUB_RUNNING_AGENT=vikunja-3 run vikunja_tasks dispatch 3
  [ "$status" -eq 0 ]
  run ! grep -q 'tab create' "$STUB_LOG"
  grep -q 'notify-send --app-name=Vikunja Task #3 is already running' "$STUB_LOG"
}

@test "a failed dispatch is logged and raises a notification" {
  STUB_WORKSPACES=$BATS_TEST_TMPDIR/missing.json run vikunja_tasks dispatch 3
  [ "$status" -ne 0 ]
  grep -q 'notify-send --urgency=critical --app-name=Vikunja Dispatch of task #3 failed' "$STUB_LOG"
  grep -q 'dispatch #3' "$XDG_STATE_HOME/vikunja-tasks/vikunja-tasks.log"
}

@test "dispatch and done refuse anything but a task id" {
  run vikunja_tasks dispatch '3; rm -rf ~'
  [ "$status" -eq 1 ]
  run vikunja_tasks 'done' 0
  [ "$status" -eq 1 ]
  [ ! -s "$STUB_LOG" ]
}

@test "show returns the card, the description and the comments, oldest first" {
  run vikunja_tasks show 3
  [ "$status" -eq 0 ]
  [ "$(jq -r '.repo' <<<"$output")" = curie ]
  [ "$(jq -c '[.comments[].author]' <<<"$output")" = '["luc","omp"]' ]
  [ "$(jq -r '.comments[1].comment' <<<"$output")" = 'Draft PR opened' ]
}

@test "show leaves no HTML or image syntax for the Markdown renderer" {
  run vikunja_tasks show 3
  [ "$status" -eq 0 ]
  [ "$(jq -r '.description' <<<"$output")" = 'Users &lt;b>cannot&lt;/b> log in' ]
  [ "$(jq -r '.comments[0].comment' <<<"$output")" = 'Repro: [shot](https://tracker.invalid/pixel.png) then &lt;img src=x>' ]
}

@test "show of a task without comments has an empty comment list" {
  run vikunja_tasks show 5
  [ "$status" -eq 0 ]
  [ "$(jq -c '.comments' <<<"$output")" = '[]' ]
  [ "$(jq -r '.description' <<<"$output")" = '' ]
}

@test "add creates the task omp proposes in its project, with existing and repo labels" {
  export STUB_OMP_RESULT='{"title":"  Fix the\nlogin redirect ","description":"From **Luc**","due":"2027-01-08T18:00:00+01:00","priority":4,"project":"Work","labels":["urgent","repo:curie","made-up","repo:nowhere"]}'
  run vikunja_tasks add 'urgent: fix the curie login redirect by friday'
  [ "$status" -eq 0 ]
  grep -qF 'curl POST /api/v2/projects/2/tasks?format=markdown  body={"title":"Fix the login redirect","description":"From **Luc**","due_date":"2027-01-08T18:00:00+01:00","priority":4}' "$STUB_LOG"
  grep -qF 'curl POST /api/v2/labels  body={"title":"repo:curie"}' "$STUB_LOG"
  grep -qF 'curl PUT /api/v2/tasks/3/labels/bulk  body={"labels":[{"id":1,"title":"urgent"},{"id":99,"title":"repo:curie"}]}' "$STUB_LOG"
  [ "$(jq -r .id "$XDG_STATE_HOME/vikunja-tasks/last-added.json")" = 3 ]
  [ "$(jq -r .id <<<"$output")" = 3 ]
}

@test "add hands omp the request, the projects, labels and repos, and no tools" {
  export STUB_OMP_RESULT='{"title":"Plan","description":"","due":null,"priority":0,"project":"","labels":[]}'
  run vikunja_tasks add 'plan the trip' Personal
  [ "$status" -eq 0 ]
  grep -q -- '--no-tools' "$STUB_LOG"
  grep -qx 'plan the trip' "$BATS_TEST_TMPDIR/omp-prompt"
  grep -q '^Projects: \["Inbox","Work","Personal","keyboard"\]$' "$BATS_TEST_TMPDIR/omp-prompt"
  grep -q '^Default project: Personal$' "$BATS_TEST_TMPDIR/omp-prompt"
  grep -q '^Repositories: \["curie","keyboard"\]$' "$BATS_TEST_TMPDIR/omp-prompt"
  grep -qF 'curl POST /api/v2/projects/3/tasks?format=markdown' "$STUB_LOG"
}

@test "add falls back to the default project and drops a malformed due date and priority" {
  export STUB_OMP_RESULT='{"title":"Call bank","description":"","due":"next friday","priority":9,"project":"Nope","labels":[]}'
  run vikunja_tasks add 'call the bank'
  [ "$status" -eq 0 ]
  grep -qF 'curl POST /api/v2/projects/1/tasks?format=markdown  body={"title":"Call bank","description":"","due_date":null,"priority":5}' "$STUB_LOG"
  run ! grep -q 'labels/bulk' "$STUB_LOG"
}

@test "add writes nothing when omp fails or proposes no title" {
  run vikunja_tasks add 'anything'
  [ "$status" -ne 0 ]
  export STUB_OMP_RESULT='{"title":"   ","description":"","due":null,"priority":0,"project":"","labels":[]}'
  run vikunja_tasks add 'anything'
  [ "$status" -ne 0 ]
  run ! grep -q 'curl POST' "$STUB_LOG"
  [ ! -e "$XDG_STATE_HOME/vikunja-tasks/last-added.json" ]
}

@test "done marks the task done with a merge patch" {
  run vikunja_tasks 'done' 3
  [ "$status" -eq 0 ]
  grep -q 'curl PATCH /api/v2/tasks/3  body={"done":true}' "$STUB_LOG"
}
