#!/usr/bin/env bats
#
# Integration tests for dotfiles-autosync.sh. One command runs every case:
#   - a sync from a work branch or a dirty checkout never changes the source
#     checkout, and its temporary worktree of origin/main is removed on success
#     and on failure
#   - a sync stops when origin/main changed a file it would write
#   - two runs started at once never push or open a PR at the same time
#   - a run with nothing to sync exits without a PR
#
# Each test builds a throwaway chezmoi source, destination, and bare origin in
# a sandbox, then runs the script against them with a fake gh and a fake
# notifier. Pushes go to the bare repository inside the sandbox: nothing leaves
# the machine, and no notification reaches the desktop.
#
# Usage: CHEZMOI=/path/to/chezmoi bats .github/testdata/autosync-isolation.bats
# Set CHEZMOI to the chezmoi binary when it is not on PATH.

setup() {
  repo_root="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  chezmoi_bin="${CHEZMOI:-chezmoi}"

  sandbox="$(mktemp -d)"
  home_dir="${sandbox}/home"
  source_dir="${sandbox}/source"
  remote_dir="${sandbox}/origin.git"
  tmp_dir="${sandbox}/tmp"
  bin_dir="${sandbox}/bin"
  mkdir -p \
    "${home_dir}/.config/chezmoi" \
    "${home_dir}/.config/nvim" \
    "${source_dir}/dot_config/nvim" \
    "${tmp_dir}" \
    "${bin_dir}"

  GH_LOG="${sandbox}/gh.log"
  GH_PR_URL='https://example.invalid/dotfiles/pull/1'
  cat > "${bin_dir}/gh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${GH_LOG}"
case "${1:-} ${2:-}" in
  'api repos/{owner}/{repo}/pulls')
    [[ "$*" == *'-f state=open -f base=main -F head={owner}:chore/autosync'* ]] || exit 1
    [ "${GH_LOOKUP_FAIL:-0}" = 0 ] || exit 1
    jq -r "${!#}" <<< "${GH_PRS:-[]}"
    ;;
  "pr create") printf '%s\n' "${GH_PR_URL}" ;;
  "pr view")
    [ "${3}" = "${GH_PR_URL}" ] || exit 1
    if [[ "$*" == *autoMergeRequest* ]]; then
      case "${AUTO_MERGE_STATE:-off}" in
        error) exit 1 ;;
        on) jq -r "${!#}" <<< '{"autoMergeRequest":{}}' ;;
        off) jq -r "${!#}" <<< '{"autoMergeRequest":null}' ;;
      esac
    else
      created='{"state":"OPEN","isCrossRepository":false,"baseRefName":"main","headRefName":"chore/autosync"}'
      jq -r "${!#}" <<< "${GH_CREATED_PR:-${created}}"
    fi
    ;;
  "pr merge")
    [ "${3}" = "${GH_PR_URL}" ] || exit 1
    [ "${GH_MERGE_FAIL:-0}" = 0 ] || exit 1
    if [ "${4}" = '--auto' ]; then
      [ "${6}" = '--match-head-commit' ] || exit 1
      if [ "${GH_MOVE_HEAD:-0}" = 1 ]; then
        git --git-dir="${TEST_REMOTE}" update-ref refs/heads/chore/autosync refs/heads/main || exit 1
      fi
      [ "$(git --git-dir="${TEST_REMOTE}" rev-parse chore/autosync)" = "${7}" ] || exit 1
    fi
    ;;
esac
EOF
  chmod +x "${bin_dir}/gh"

  # The notifier is stubbed like gh: a real failing run would otherwise pop a
  # macOS banner on the machine running this suite, and a test could not tell
  # what the script asked to show.
  NOTIFY_LOG="${sandbox}/notify.log"
  : > "${NOTIFY_LOG}"
  cat > "${bin_dir}/osascript" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${NOTIFY_LOG}"
exit 0
EOF
  chmod +x "${bin_dir}/osascript"

  cat > "${home_dir}/.config/chezmoi/chezmoi.toml" <<EOF
sourceDir = "${source_dir}"
destDir = "${home_dir}"

[git]
  autoCommit = false
  autoPush   = false
EOF

  printf '{"old": true}\n' > "${source_dir}/dot_config/nvim/lazy-lock.json"
  printf 'initial\n' > "${source_dir}/README.md"
  git init --quiet --initial-branch=main "${source_dir}"
  git -C "${source_dir}" config user.email "autosync-test@example.com"
  git -C "${source_dir}" config user.name "autosync test"
  git -C "${source_dir}" add -A
  git -C "${source_dir}" commit --quiet --no-verify --message "initial"

  git init --quiet --bare --initial-branch=main "${remote_dir}"
  git -C "${source_dir}" remote add origin "${remote_dir}"
  git -C "${source_dir}" push --quiet origin main

  env -u XDG_CONFIG_HOME -u XDG_DATA_HOME HOME="${home_dir}" \
    "${chezmoi_bin}" apply
}

teardown() {
  rm -rf "${sandbox}"
}

# Runs the script the way a shell on this machine does: only the sandbox home
# and directories, a fake gh and notifier, and a TMPDIR the test can inspect
# afterwards. A run is muted, so no failure pops a banner while the suite runs.
# fd 3 is closed because the script's timeout watchers leave a sleep behind, and
# bats would otherwise wait for it, minutes after the last test finished.
run_autosync() {
  env -u XDG_CONFIG_HOME -u XDG_DATA_HOME \
    HOME="${home_dir}" \
    XDG_STATE_HOME="${sandbox}/state" \
    XDG_CACHE_HOME="${sandbox}/cache" \
    TMPDIR="${tmp_dir}" \
    GH_LOG="${GH_LOG}" \
    GH_PR_URL="${GH_PR_URL}" \
    TEST_REMOTE="${remote_dir}" \
    NOTIFY_LOG="${NOTIFY_LOG}" \
    DOTFILES_AUTOSYNC_NO_NOTIFY=1 \
    PATH="${bin_dir}:${PATH}" \
    bash "${repo_root}/dot_local/bin/executable_dotfiles-autosync.sh" "${AUTOSYNC_SCOPE:-nvim}" 3>&-
}

temporary_worktree_count() {
  git -C "${source_dir}" worktree list --porcelain | grep -c '^worktree '
}

temporary_worktree_dirs() {
  find "${tmp_dir}" -maxdepth 1 -name 'dotfiles-autosync.*' -print
}

@test "syncs from a dirty work branch and leaves the source untouched" {
  git -C "${source_dir}" switch --quiet -c feature/x
  printf 'local edit\n' >> "${source_dir}/README.md"
  printf 'untracked\n' > "${source_dir}/NOTES.md"
  source_head_before="$(git -C "${source_dir}" rev-parse HEAD)"
  source_status_before="$(git -C "${source_dir}" status --porcelain)"

  # Advance origin/main without moving the source checkout's own main: the sync
  # has to build on the remote tip, not on the branch the source left behind.
  git clone --quiet "${remote_dir}" "${sandbox}/other"
  git -C "${sandbox}/other" config user.email "autosync-test@example.com"
  git -C "${sandbox}/other" config user.name "autosync test"
  printf 'remote edit\n' >> "${sandbox}/other/README.md"
  git -C "${sandbox}/other" commit --quiet --no-verify --all --message "remote edit"
  git -C "${sandbox}/other" push --quiet origin main

  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -eq 0 ]
  [ "$(git -C "${source_dir}" branch --show-current)" = "feature/x" ]
  [ "$(git -C "${source_dir}" rev-parse HEAD)" = "${source_head_before}" ]
  [ "$(git -C "${source_dir}" status --porcelain)" = "${source_status_before}" ]

  [ "$(git -C "${remote_dir}" rev-parse 'chore/autosync^')" = "$(git -C "${remote_dir}" rev-parse main)" ]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_config/nvim/lazy-lock.json")" = '{"new": true}' ]
  grep -q -- '--head chore/autosync' "${GH_LOG}"

  [ "$(temporary_worktree_count)" -eq 1 ]
  [ -z "$(temporary_worktree_dirs)" ]
}

@test "removes the temporary worktree when the push fails" {
  printf '#!/bin/bash\nexit 1\n' > "${remote_dir}/hooks/pre-receive"
  chmod +x "${remote_dir}/hooks/pre-receive"
  git -C "${source_dir}" switch --quiet -c feature/x
  printf 'local edit\n' >> "${source_dir}/README.md"
  source_head_before="$(git -C "${source_dir}" rev-parse HEAD)"
  source_status_before="$(git -C "${source_dir}" status --porcelain)"
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -ne 0 ]
  [ "$(git -C "${source_dir}" branch --show-current)" = "feature/x" ]
  [ "$(git -C "${source_dir}" rev-parse HEAD)" = "${source_head_before}" ]
  [ "$(git -C "${source_dir}" status --porcelain)" = "${source_status_before}" ]
  [ "$(temporary_worktree_count)" -eq 1 ]
  [ -z "$(temporary_worktree_dirs)" ]
}

# A rejected push is a failure a person would be notified about, so without the
# mute this run would reach the sandbox's osascript stub.
@test "sends no notification when DOTFILES_AUTOSYNC_NO_NOTIFY is set" {
  printf '#!/bin/bash\nexit 1\n' > "${remote_dir}/hooks/pre-receive"
  chmod +x "${remote_dir}/hooks/pre-receive"
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"git push to chore/autosync failed"* ]]
  [ ! -s "${NOTIFY_LOG}" ]
}

@test "exits without a PR when nothing changed" {
  run run_autosync

  [ "${status}" -eq 0 ]
  [ ! -s "${GH_LOG}" ]
  run git -C "${remote_dir}" rev-parse --verify --quiet refs/heads/chore/autosync
  [ "${status}" -ne 0 ]
  [ "$(temporary_worktree_count)" -eq 1 ]
  [ -z "$(temporary_worktree_dirs)" ]
}

# A second clone stands in for "someone else changed origin/main"; the live
# copy here is still the content the local base was applied from, so a sync
# would write it back over the newer remote config.
@test "stops without a PR when origin changed a file in the sync scope" {
  git clone --quiet "${remote_dir}" "${sandbox}/other"
  git -C "${sandbox}/other" config user.email "autosync-test@example.com"
  git -C "${sandbox}/other" config user.name "autosync test"
  printf '{"remote": true}\n' > "${sandbox}/other/dot_config/nvim/lazy-lock.json"
  git -C "${sandbox}/other" commit --quiet --no-verify --all --message "remote change"
  git -C "${sandbox}/other" push --quiet origin main

  printf '{"old": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"
  source_head_before="$(git -C "${source_dir}" rev-parse HEAD)"
  source_status_before="$(git -C "${source_dir}" status --porcelain)"

  run run_autosync

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"dot_config/nvim/lazy-lock.json"* ]]
  [ ! -s "${GH_LOG}" ]
  run git -C "${remote_dir}" rev-parse --verify --quiet refs/heads/chore/autosync
  [ "${status}" -ne 0 ]
  [ "$(git -C "${source_dir}" rev-parse HEAD)" = "${source_head_before}" ]
  [ "$(git -C "${source_dir}" status --porcelain)" = "${source_status_before}" ]
  [ "$(temporary_worktree_count)" -eq 1 ]
  [ -z "$(temporary_worktree_dirs)" ]
}

@test "creates a PR when origin changed only files outside the sync scope" {
  git clone --quiet "${remote_dir}" "${sandbox}/other"
  git -C "${sandbox}/other" config user.email "autosync-test@example.com"
  git -C "${sandbox}/other" config user.name "autosync test"
  printf 'remote edit\n' >> "${sandbox}/other/README.md"
  git -C "${sandbox}/other" commit --quiet --no-verify --all --message "remote edit"
  git -C "${sandbox}/other" push --quiet origin main

  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -eq 0 ]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_config/nvim/lazy-lock.json")" = '{"new": true}' ]
  grep -q -- '--head chore/autosync' "${GH_LOG}"
}

# A slow pre-receive hook and a slow fake gh pr create each log when they enter
# and leave the part of a run that publishes. Two runs overlapping there would
# race on the same branch and PR, so no moment may have two runs inside.
@test "never pushes or opens a PR from two runs at the same time" {
  gh_state="${sandbox}/pr-exists"
  phase_log="${sandbox}/phases.log"
  cat > "${bin_dir}/gh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${GH_LOG}"
case "${1:-} ${2:-}" in
  'api repos/{owner}/{repo}/pulls')
    if [ -e "${GH_STATE}" ]; then printf '%s\n' "${GH_PR_URL}"; fi
    exit 0
    ;;
  "pr create")
    printf 'begin pr-create\n' >> "${PHASE_LOG}"
    sleep 1
    if [ -e "${GH_STATE}" ]; then
      printf 'end pr-create\n' >> "${PHASE_LOG}"
      exit 1
    fi
    : > "${GH_STATE}"
    printf 'end pr-create\n' >> "${PHASE_LOG}"
    printf '%s\n' "${GH_PR_URL}"
    exit 0
    ;;
  "pr view") printf 'true\n'; exit 0 ;;
esac
exit 0
EOF
  cat > "${remote_dir}/hooks/pre-receive" <<EOF
#!/bin/bash
printf 'begin push\n' >> "${phase_log}"
sleep 1
printf 'end push\n' >> "${phase_log}"
EOF
  chmod +x "${remote_dir}/hooks/pre-receive"
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  first_status=0
  second_status=0
  GH_STATE="${gh_state}" PHASE_LOG="${phase_log}" run_autosync >/dev/null 2>&1 &
  first_pid=$!
  GH_STATE="${gh_state}" PHASE_LOG="${phase_log}" run_autosync >/dev/null 2>&1 &
  second_pid=$!
  wait "${first_pid}" || first_status=$?
  wait "${second_pid}" || second_status=$?

  [ "${first_status}" -eq 0 ]
  [ "${second_status}" -eq 0 ]

  # Both runs reached the push, so the overlap check below is not vacuous.
  [ "$(grep -c '^begin push$' "${phase_log}")" -eq 2 ]
  max_inside="$(awk '/^begin /{n++; if (n>m) m=n} /^end /{n--} END{print m+0}' "${phase_log}")"
  [ "${max_inside}" -eq 1 ]

  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_config/nvim/lazy-lock.json")" = '{"new": true}' ]
  [ "$(temporary_worktree_count)" -eq 1 ]
  [ -z "$(temporary_worktree_dirs)" ]
}

# The lock is a symlink named after the holder's pid. A run that dies without
# cleaning up leaves it behind, and a later run has to take it over once it is
# old enough instead of waiting out LOCK_WAIT_SECONDS.
@test "takes over a stale lock left by a dead run" {
  lock="${sandbox}/cache/dotfiles-autosync.lock"
  mkdir -p "${sandbox}/cache"
  ln -s 999999 "${lock}"
  touch -h -t 200001010000 "${lock}"
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -eq 0 ]
  [ ! -e "${lock}" ] && [ ! -L "${lock}" ]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_config/nvim/lazy-lock.json")" = '{"new": true}' ]
}

@test "leaves no lock behind after a run" {
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -eq 0 ]
  [ ! -e "${sandbox}/cache/dotfiles-autosync.lock" ] && [ ! -L "${sandbox}/cache/dotfiles-autosync.lock" ]
}

# The canonical source is the ghq checkout under HOME. Here the sandbox source
# lives elsewhere, so it stands for a second clone.
@test "warns and still syncs when the chezmoi source is not the ghq checkout" {
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"dotfiles-autosync: warning:"* ]]
  [[ "${output}" == *"${source_dir}"* ]]
  [[ "${output}" == *"${home_dir}/ghq/github.com/maro114510/dotfiles"* ]]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_config/nvim/lazy-lock.json")" = '{"new": true}' ]
}

@test "stays silent when the chezmoi source resolves to the ghq checkout through a symlink" {
  mkdir -p "${home_dir}/ghq/github.com/maro114510"
  ln -s "${source_dir}" "${home_dir}/ghq/github.com/maro114510/dotfiles"
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -eq 0 ]
  [[ "${output}" != *"dotfiles-autosync: warning:"* ]]
}

# The remote sync branch as a second clone leaves it: one commit autosync made,
# on top of the main the sandbox was created from. The clone stays on that
# branch so a test can add what a person or an agent would add next.
seed_sync_branch() {
  git clone --quiet "${remote_dir}" "${sandbox}/other"
  git -C "${sandbox}/other" config user.email "autosync-test@example.com"
  git -C "${sandbox}/other" config user.name "autosync test"
  git -C "${sandbox}/other" switch --quiet -c chore/autosync
  printf '{"stale": true}\n' > "${sandbox}/other/dot_config/nvim/lazy-lock.json"
  git -C "${sandbox}/other" commit --quiet --no-verify --all --message "chore(autosync): sync nvim lazy-lock.json"
  git -C "${sandbox}/other" push --quiet origin chore/autosync
}

# An agent that merges main into the sync branch leaves a commit with no work
# of its own, and the next run rebuilds the branch from the live files anyway.
@test "force-pushes over a sync branch whose extra commit only merges main" {
  seed_sync_branch
  git -C "${sandbox}/other" switch --quiet main
  printf 'remote edit\n' >> "${sandbox}/other/README.md"
  git -C "${sandbox}/other" commit --quiet --no-verify --all --message "remote edit"
  git -C "${sandbox}/other" push --quiet origin main
  git -C "${sandbox}/other" switch --quiet chore/autosync
  git -C "${sandbox}/other" merge --quiet --no-ff --no-verify --message "merge: sync main into chore/autosync" main
  git -C "${sandbox}/other" push --quiet origin chore/autosync
  [ "$(git -C "${remote_dir}" rev-list --count --merges main..chore/autosync)" -eq 1 ]

  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -eq 0 ]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_config/nvim/lazy-lock.json")" = '{"new": true}' ]
  [ "$(git -C "${remote_dir}" rev-parse 'chore/autosync^')" = "$(git -C "${remote_dir}" rev-parse main)" ]
}

@test "refuses to overwrite a sync branch that holds a commit a person made" {
  seed_sync_branch
  printf 'person edit\n' >> "${sandbox}/other/README.md"
  git -C "${sandbox}/other" commit --quiet --no-verify --all --message "docs: a person's edit"
  git -C "${sandbox}/other" push --quiet origin chore/autosync
  branch_tip_before="$(git -C "${remote_dir}" rev-parse chore/autosync)"

  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"has commits autosync did not create"* ]]
  [ "$(git -C "${remote_dir}" rev-parse chore/autosync)" = "${branch_tip_before}" ]
}

@test "refuses to overwrite a sync branch that merged in an outside commit with an autosync subject" {
  seed_sync_branch
  git -C "${sandbox}/other" switch --quiet -c person/work main
  printf 'person edit\n' >> "${sandbox}/other/README.md"
  git -C "${sandbox}/other" commit --quiet --no-verify --all --message "chore(autosync): sync mise global config and lock"
  git -C "${sandbox}/other" switch --quiet chore/autosync
  git -C "${sandbox}/other" merge --quiet --no-ff --no-verify --message "merge: bring in person/work" person/work
  git -C "${sandbox}/other" push --quiet origin chore/autosync
  branch_tip_before="$(git -C "${remote_dir}" rev-parse chore/autosync)"

  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"has commits autosync did not create"* ]]
  [ "$(git -C "${remote_dir}" rev-parse chore/autosync)" = "${branch_tip_before}" ]
}

@test "refuses to overwrite a sync branch when only a commit body quotes an autosync subject" {
  seed_sync_branch
  printf 'person edit\n' >> "${sandbox}/other/README.md"
  git -C "${sandbox}/other" commit --quiet --no-verify --all \
    --message "docs: explain a sync" --message "chore(autosync): sync mise global config and lock"
  git -C "${sandbox}/other" push --quiet origin chore/autosync
  branch_tip_before="$(git -C "${remote_dir}" rev-parse chore/autosync)"

  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"has commits autosync did not create"* ]]
  [ "$(git -C "${remote_dir}" rev-parse chore/autosync)" = "${branch_tip_before}" ]
}

# Source files for the apm and mise scopes, committed to origin so that the
# script's worktree of origin/main holds them. Each file starts with the old
# content that the live copy then differs from. A fake mise stands in for the
# one `mise lock --global` runs.
add_scope_sources() {
  mkdir -p \
    "${source_dir}/dot_apm" \
    "${source_dir}/dot_claude" \
    "${source_dir}/dot_codex" \
    "${source_dir}/dot_config/opencode" \
    "${source_dir}/dot_config/mise"
  printf 'lock: old\n' > "${source_dir}/dot_apm/apm.lock.yaml"
  printf '{"old": true}\n' > "${source_dir}/dot_claude/settings.json"
  printf 'old = true\n' > "${source_dir}/dot_codex/config.toml"
  printf '{}\n' > "${source_dir}/dot_config/opencode/opencode.jsonc"
  printf 'tools = "old"\n' > "${source_dir}/dot_config/mise/config.toml"
  printf 'lock = "old"\n' > "${source_dir}/dot_config/mise/private_mise.lock"
  git -C "${source_dir}" add -A
  git -C "${source_dir}" commit --quiet --no-verify --message "scope sources"
  git -C "${source_dir}" push --quiet origin main
  env -u XDG_CONFIG_HOME -u XDG_DATA_HOME HOME="${home_dir}" "${chezmoi_bin}" apply
  printf '#!/bin/bash\nexit 0\n' > "${bin_dir}/mise"
  chmod +x "${bin_dir}/mise"
}

assert_auto_enabled() {
  local head
  head="$(git -C "${remote_dir}" rev-parse chore/autosync)"
  grep -Fxq "pr merge ${GH_PR_URL} --auto --squash --match-head-commit ${head}" "${GH_LOG}"
  [[ "${output}" != *'could not enable auto-merge'* ]]
}

seed_enabled_sync_pr() {
  seed_sync_branch
  old_head="$(git -C "${remote_dir}" rev-parse chore/autosync)"
  export GH_PRS='[{"html_url":"https://example.invalid/dotfiles/pull/1","head":{"repo":{"id":1}},"base":{"repo":{"id":1}}}]'
  export AUTO_MERGE_STATE=on
}

@test "enables squash auto-merge when only the nvim lock changed" {
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync

  [ "${status}" -eq 0 ]
  assert_auto_enabled
  ! grep -q -- '--disable-auto' "${GH_LOG}"
}

@test "selects the same-repo PR when a fork is listed first" {
  seed_enabled_sync_pr
  fork='{"html_url":"https://example.invalid/dotfiles/pull/99","head":{"repo":{"id":99}},"base":{"repo":{"id":1}}}'
  GH_PRS="$(jq -c --argjson fork "${fork}" '[ $fork ] + .' <<< "${GH_PRS}")"
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync
  [ "${status}" -eq 0 ]
  assert_auto_enabled
  ! grep -Eq '^pr (create|merge .*/99)' "${GH_LOG}"
}

@test "creates and verifies a same-repo PR when only a fork is listed" {
  export GH_PRS='[{"html_url":"https://example.invalid/dotfiles/pull/99","head":{"repo":{"id":99}},"base":{"repo":{"id":1}}}]'
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync
  [ "${status}" -eq 0 ]
  grep -q '^pr create --base main --head chore/autosync' "${GH_LOG}"
  grep -Fq "pr view ${GH_PR_URL} --json" "${GH_LOG}"
  assert_auto_enabled
  ! grep -Eq '^pr merge .*/99' "${GH_LOG}"
}

@test "leaves a newly returned PR with another base out of auto-merge" {
  export GH_CREATED_PR='{"state":"OPEN","isCrossRepository":false,"baseRefName":"other","headRefName":"chore/autosync"}'
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  run run_autosync
  [ "${status}" -ne 0 ]
  ! grep -q '^pr merge' "${GH_LOG}"
}

@test "warns when the PR head changes before enabling auto-merge" {
  seed_enabled_sync_pr
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  GH_MOVE_HEAD=1 run run_autosync
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"could not enable auto-merge"* ]]
  [ "$(git -C "${remote_dir}" rev-parse chore/autosync)" = "$(git -C "${remote_dir}" rev-parse main)" ]
}

@test "enables squash auto-merge when only the apm lock changed" {
  add_scope_sources
  printf 'lock: new\n' > "${home_dir}/.apm/apm.lock.yaml"

  AUTOSYNC_SCOPE=apm run run_autosync

  [ "${status}" -eq 0 ]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_apm/apm.lock.yaml")" = 'lock: new' ]
  assert_auto_enabled
}

@test "disables auto-merge before pushing an agent settings change beside the lock" {
  add_scope_sources
  seed_enabled_sync_pr
  cat > "${remote_dir}/hooks/pre-receive" <<EOF
#!/bin/bash
grep -Fxq 'pr merge ${GH_PR_URL} --disable-auto' '${GH_LOG}'
EOF
  chmod +x "${remote_dir}/hooks/pre-receive"
  printf 'lock: new\n' > "${home_dir}/.apm/apm.lock.yaml"
  printf '{"new": true}\n' > "${home_dir}/.claude/settings.json"

  AUTOSYNC_SCOPE=apm run run_autosync

  [ "${status}" -eq 0 ]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_claude/settings.json")" = '{"new": true}' ]
  grep -Fxq "pr merge ${GH_PR_URL} --disable-auto" "${GH_LOG}"
  ! grep -q -- '--auto' "${GH_LOG}"
}

# The mise lock is private_mise.lock in the source, so the allowed path has to
# come from chezmoi and not from a name written into the script.
@test "enables squash auto-merge when only the mise lock changed" {
  add_scope_sources
  printf 'lock = "new"\n' > "${home_dir}/.config/mise/mise.lock"

  AUTOSYNC_SCOPE=mise run run_autosync

  [ "${status}" -eq 0 ]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_config/mise/private_mise.lock")" = 'lock = "new"' ]
  assert_auto_enabled
}

@test "opens a manual PR when a new sync changes the mise config" {
  add_scope_sources
  printf 'tools = "new"\n' > "${home_dir}/.config/mise/config.toml"

  AUTOSYNC_SCOPE=mise run run_autosync

  [ "${status}" -eq 0 ]
  [ "$(git -C "${remote_dir}" show "chore/autosync:dot_config/mise/config.toml")" = 'tools = "new"' ]
  grep -q '^pr create ' "${GH_LOG}"
  ! grep -q '^pr merge ' "${GH_LOG}"
}

@test "warns and still succeeds when gh pr merge fails" {
  printf '{"new": true}\n' > "${home_dir}/.config/nvim/lazy-lock.json"

  GH_MERGE_FAIL=1 run run_autosync
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"could not enable auto-merge"* ]]
}

@test "skips the settings push and warns when PR lookup fails" {
  add_scope_sources
  seed_enabled_sync_pr
  printf '{"new": true}\n' > "${home_dir}/.claude/settings.json"

  GH_LOOKUP_FAIL=1 AUTOSYNC_SCOPE=apm run run_autosync
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"could not look up the chore/autosync pull request; skipping the push"* ]]
  grep -q 'warning: could not look up' "${sandbox}/state/dotfiles-autosync.log"
  [ "$(git -C "${remote_dir}" rev-parse chore/autosync)" = "${old_head}" ]
}

@test "skips the settings push and warns when a failed disable leaves auto-merge on" {
  add_scope_sources
  seed_enabled_sync_pr
  printf '{"new": true}\n' > "${home_dir}/.claude/settings.json"

  GH_MERGE_FAIL=1 AUTOSYNC_SCOPE=apm run run_autosync
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"could not confirm auto-merge is off"* ]]
  grep -q 'warning: could not confirm auto-merge is off' "${sandbox}/state/dotfiles-autosync.log"
  [ "$(git -C "${remote_dir}" rev-parse chore/autosync)" = "${old_head}" ]
}

@test "skips the settings push when the auto-merge state cannot be read" {
  add_scope_sources
  seed_enabled_sync_pr
  printf '{"new": true}\n' > "${home_dir}/.claude/settings.json"

  AUTO_MERGE_STATE=error GH_MERGE_FAIL=1 AUTOSYNC_SCOPE=apm run run_autosync
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"could not confirm auto-merge is off"* ]]
  [ "$(git -C "${remote_dir}" rev-parse chore/autosync)" = "${old_head}" ]
}

@test "pushes settings when a failed disable is followed by confirmation auto-merge is off" {
  add_scope_sources
  seed_enabled_sync_pr
  printf '{"new": true}\n' > "${home_dir}/.claude/settings.json"

  AUTO_MERGE_STATE=off GH_MERGE_FAIL=1 AUTOSYNC_SCOPE=apm run run_autosync
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"could not confirm auto-merge is off"* ]]
  [ "$(git -C "${remote_dir}" show 'chore/autosync:dot_claude/settings.json')" = '{"new": true}' ]
}

@test "logs the paths that keep auto-merge off" {
  add_scope_sources
  printf 'lock: new\n' > "${home_dir}/.apm/apm.lock.yaml"
  printf '{"new": true}\n' > "${home_dir}/.claude/settings.json"

  AUTOSYNC_SCOPE=apm run run_autosync

  [ "${status}" -eq 0 ]
  grep -q 'auto-merge stays off on PR #1: changes outside lock files: .*dot_claude/settings.json' "${sandbox}/state/dotfiles-autosync.log"
}
