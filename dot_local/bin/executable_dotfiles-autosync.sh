#!/bin/bash
# dotfiles-autosync.sh: one scope, apm | mise | nvim
# Do:   chezmoi re-add scope targets into a temporary worktree of origin/main, commit only on change
# Stop: origin/main changed a file the sync would write since the local base; a person pulls and applies
# Ship: push chore/autosync, then open or update its PR; it merges by itself once
#       its required checks pass when only lock files changed, and a person merges
#       any other. main must require a status check, or --auto merges at once
# Need: nothing from the source checkout; it may be on any branch and dirty
# Mute: DOTFILES_AUTOSYNC_NO_NOTIFY=1 skips the desktop notification

set -euo pipefail

PROG="dotfiles-autosync"
BASE_BRANCH="main"
AUTOSYNC_BRANCH="chore/autosync"
SCOPE=""
DRY_RUN=0

SOURCE_DIR=""
WORKTREE_DIR=""
ORIGINAL_DIR="${PWD}"
LOG_DIR="${XDG_STATE_HOME:-${HOME}/.local/state}"
LOG_FILE="${LOG_DIR}/${PROG}.log"
LOCK_DIR="${XDG_CACHE_HOME:-${HOME}/.cache}/${PROG}.lock"
LOCK_STALE_SECONDS=900
LOCK_WAIT_SECONDS=600
LOCK_POLL_SECONDS=2
TIMEOUT_NETWORK=120
TIMEOUT_GH=60
TIMEOUT_MISE=600

LOCK_HELD=0
NOTIFIED=0
PR_URL=""

TARGETS=()

usage() {
  cat <<EOF
Usage: ${PROG} [--dry-run] <apm|mise|nvim>

  -n, --dry-run   print the plan, change nothing
  -h, --help      print this help
EOF
}

log() {
  local line
  line="$(date '+%Y-%m-%dT%H:%M:%S%z') ${PROG}: ${*}"
  mkdir -p "${LOG_DIR}" 2>/dev/null || true
  printf '%s\n' "${line}" >>"${LOG_FILE}" 2>/dev/null || true
  if [ "${DRY_RUN}" = 1 ]; then
    printf '%s\n' "${line}"
  fi
}

with_timeout() {
  local secs="${1}" pid watcher rc=0
  shift
  "${@}" &
  pid=${!}
  (
    sleep "${secs}"
    kill -TERM "${pid}" 2>/dev/null || true
    sleep 5
    kill -KILL "${pid}" 2>/dev/null || true
  ) >/dev/null 2>&1 &
  watcher=${!}
  wait "${pid}" || rc=${?}
  kill "${watcher}" 2>/dev/null || true
  wait "${watcher}" 2>/dev/null || true
  return "${rc}"
}

notify() {
  local message="${1}" escaped
  NOTIFIED=1
  # The zsh wrapper keeps this script's stderr and discards its stdout, so this
  # line is what puts the reason in the terminal that started the run.
  printf '%s\n' "${PROG}: ${message}" >&2
  log "FAILURE: ${message}"
  if [ "${DOTFILES_AUTOSYNC_NO_NOTIFY:-0}" = 1 ]; then
    return 0
  fi
  if command -v osascript >/dev/null 2>&1; then
    escaped="${message//\"/}"
    osascript -e "display notification \"${escaped}\" with title \"${PROG}\"" >/dev/null 2>&1 || true
  fi
}

fail() {
  notify "${*}"
  exit 1
}

release_lock() {
  if [ "${LOCK_HELD}" = 1 ]; then
    local owner
    owner="$(readlink "${LOCK_DIR}" 2>/dev/null || true)"
    if [ -z "${owner}" ] || [ "${owner}" = "${$}" ]; then
      rm -f "${LOCK_DIR}" 2>/dev/null || true
    fi
    LOCK_HELD=0
  fi
}

# The temporary worktree lives outside the source checkout, so every exit path,
# success or failure, has to take it away or it accumulates registrations that
# block the next run.
remove_worktree() {
  [ -n "${WORKTREE_DIR}" ] || return 0
  if [ -n "${SOURCE_DIR}" ]; then
    git -C "${SOURCE_DIR}" worktree remove --force "${WORKTREE_DIR}" >/dev/null 2>&1 || true
    git -C "${SOURCE_DIR}" worktree prune >/dev/null 2>&1 || true
  fi
  rm -rf "${WORKTREE_DIR}" 2>/dev/null || true
  WORKTREE_DIR=""
}

restore() {
  local code=${?}
  trap - EXIT
  remove_worktree
  release_lock
  if [ "${code}" -ne 0 ] && [ "${NOTIFIED}" = 0 ]; then
    notify "unexpected failure, exit ${code}"
    code=1
  fi
  exit "${code}"
}
trap restore EXIT

scope_targets() {
  case "${SCOPE}" in
    apm)
      printf '%s\n' \
        "${HOME}/.apm" \
        "${HOME}/.claude" \
        "${HOME}/.codex" \
        "${HOME}/.config/opencode"
      ;;
    mise)
      printf '%s\n' \
        "${HOME}/.config/mise/config.toml" \
        "${HOME}/.config/mise/mise.lock"
      ;;
    nvim)
      printf '%s\n' "${HOME}/.config/nvim/lazy-lock.json"
      ;;
  esac
}

commit_subject() {
  case "${SCOPE}" in
    apm) printf '%s' 'chore(autosync): sync apm-managed files' ;;
    mise) printf '%s' 'chore(autosync): sync mise global config and lock' ;;
    nvim) printf '%s' 'chore(autosync): sync nvim lazy-lock.json' ;;
  esac
}

pr_body() {
  local target
  printf 'scope: %s\n\ntargets:\n' "${SCOPE}"
  for target in "${TARGETS[@]}"; do
    printf -- '- %s\n' "${target}"
  done
}

path_age_seconds() {
  local path="${1}" mtime now
  # Stat the link itself, not its target, which is a pid and does not exist.
  # GNU stat takes -c; BSD stat takes -f. GNU stat also accepts -f but prints a
  # filesystem report, so only a plain integer counts as a time.
  mtime="$(stat -c %Y "${path}" 2>/dev/null || stat -f %m "${path}" 2>/dev/null || true)"
  case "${mtime}" in
    '' | *[!0-9]*) mtime="" ;;
  esac
  if [ -z "${mtime}" ]; then
    printf '0'
    return 0
  fi
  now="$(date +%s)"
  printf '%s' "$((now - mtime))"
}

lock_age_seconds() {
  path_age_seconds "${LOCK_DIR}"
}

# Two runs may both find the lock stale. The stale link is renamed to a name
# only this run uses, and only the run whose rename succeeds removes it, so a
# second run cannot delete a lock that a third run has just taken.
try_reclaim_lock() {
  local claimed="${LOCK_DIR}.stale.${$}"
  if [ -L "${LOCK_DIR}" ] && [ "$(lock_age_seconds)" -ge "${LOCK_STALE_SECONDS}" ]; then
    if mv "${LOCK_DIR}" "${claimed}" 2>/dev/null; then
      rm -f "${claimed}" 2>/dev/null || true
      return 0
    fi
  fi
  return 1
}

acquire_lock() {
  local waited=0
  mkdir -p "$(dirname "${LOCK_DIR}")" 2>/dev/null || true
  while :; do
    # A symlink is created atomically and its target is the owner, so taking
    # the lock and recording who holds it are one step. mkdir is not used: the
    # uutils mkdir on current Ubuntu returns success to two racing callers.
    if ln -s "${$}" "${LOCK_DIR}" 2>/dev/null; then
      LOCK_HELD=1
      return 0
    fi
    if [ -L "${LOCK_DIR}" ] && [ "$(lock_age_seconds)" -ge "${LOCK_STALE_SECONDS}" ]; then
      if try_reclaim_lock; then
        log "removed stale lock"
        continue
      fi
    fi
    if [ "${waited}" -ge "${LOCK_WAIT_SECONDS}" ]; then
      return 1
    fi
    sleep "${LOCK_POLL_SECONDS}"
    waited=$((waited + LOCK_POLL_SECONDS))
  done
}

resolve_source() {
  command -v git >/dev/null 2>&1 || fail "git is not available in PATH"
  command -v chezmoi >/dev/null 2>&1 || fail "chezmoi is not available in PATH"
  local resolved
  resolved="$(chezmoi source-path 2>/dev/null)" || fail "cannot resolve the chezmoi source directory"
  if [ -z "${resolved}" ]; then
    fail "chezmoi returned an empty source directory"
  fi
  SOURCE_DIR="$(git -C "${resolved}" rev-parse --show-toplevel 2>/dev/null)" || fail "chezmoi source is not a git worktree: ${resolved}"
  warn_if_not_ghq_source "${SOURCE_DIR}"
}

# The ghq checkout is the canonical source. A run from another clone is still
# useful, so this warns and goes on; a dry run already prints its log lines.
warn_if_not_ghq_source() {
  local source="${1}" expected="${HOME}/ghq/github.com/maro114510/dotfiles"
  local physical_source physical_expected message
  physical_source="$(cd -P "${source}" 2>/dev/null && pwd)" || physical_source="${source}"
  physical_expected="$(cd -P "${expected}" 2>/dev/null && pwd)" || physical_expected="${expected}"
  if [ "${physical_source}" != "${physical_expected}" ]; then
    message="warning: chezmoi source-path is ${source}, not the ghq checkout ${expected}; see docs/setup.md"
    log "${message}"
    if [ "${DRY_RUN}" != 1 ]; then
      printf '%s: %s\n' "${PROG}" "${message}" >&2
    fi
  fi
}

run_mise_lock() {
  command -v mise >/dev/null 2>&1 || fail "mise is not available in PATH"
  log "refreshing the global mise lock"
  if ! (cd "${ORIGINAL_DIR}" && with_timeout "${TIMEOUT_MISE}" mise lock --global >/dev/null 2>&1); then
    fail "mise lock --global failed"
  fi
}

# A fresh worktree of origin/main means the sync never checks out, rebases or
# resets anything the person is working in, and the commit is rebuilt from the
# live files on every run instead of accumulating on a long-lived branch.
prepare_worktree() {
  local base_ref="origin/${BASE_BRANCH}"
  command -v gh >/dev/null 2>&1 || fail "gh is not available in PATH"
  if ! with_timeout "${TIMEOUT_NETWORK}" git -C "${SOURCE_DIR}" fetch origin --prune --quiet; then
    fail "git fetch from origin failed"
  fi
  if ! git -C "${SOURCE_DIR}" rev-parse --verify --quiet "refs/remotes/${base_ref}" >/dev/null; then
    fail "cannot find ${base_ref} in the chezmoi source"
  fi
  # Registrations left by a killed run would otherwise pile up under .git/worktrees.
  git -C "${SOURCE_DIR}" worktree prune >/dev/null 2>&1 || true
  WORKTREE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${PROG}.XXXXXX")" || fail "cannot create a temporary directory"
  if ! git -C "${SOURCE_DIR}" worktree add --detach --quiet "${WORKTREE_DIR}" "${base_ref}"; then
    fail "cannot create a temporary worktree for ${base_ref}"
  fi
}

current_autosync_pr() {
  # Qualify the head owner on the server so fork PRs cannot hide our PR.
  with_timeout "${TIMEOUT_GH}" gh api 'repos/{owner}/{repo}/pulls' --method GET --paginate \
    -f state=open -f "base=${BASE_BRANCH}" -F "head={owner}:${AUTOSYNC_BRANCH}" \
    --jq '.[] | select(.head.repo.id != null and .head.repo.id == .base.repo.id) | .html_url' 2>/dev/null
}

ensure_pull_request() {
  local created verified
  if [ -n "${PR_URL}" ]; then
    return 0
  fi
  if created="$(with_timeout "${TIMEOUT_GH}" gh pr create \
    --base "${BASE_BRANCH}" \
    --head "${AUTOSYNC_BRANCH}" \
    --title "$(commit_subject)" \
    --body "$(pr_body)" 2>/dev/null)" && [ -n "${created}" ]; then
    if verified="$(with_timeout "${TIMEOUT_GH}" gh pr view "${created}" \
      --json state,isCrossRepository,baseRefName,headRefName \
      --jq ".state == \"OPEN\" and .isCrossRepository == false and .baseRefName == \"${BASE_BRANCH}\" and .headRefName == \"${AUTOSYNC_BRANCH}\"" 2>/dev/null)" &&
      [ "${verified}" = true ]; then
      PR_URL="${created}"
    fi
  else
    # Another run may have created it first.
    PR_URL="$(current_autosync_pr)" || PR_URL=""
  fi
  if [ -z "${PR_URL}" ]; then
    fail "could not create or find the ${AUTOSYNC_BRANCH} pull request"
  fi
}

run_dry_run() {
  local target plan
  log "dry-run: scope=${SCOPE}"
  log "dry-run: source=${SOURCE_DIR}"
  log "dry-run: a temporary worktree of origin/${BASE_BRANCH}, delivered on ${AUTOSYNC_BRANCH}"
  for target in "${TARGETS[@]}"; do
    log "dry-run: target=${target}"
  done
  if [ "${SCOPE}" = "mise" ]; then
    log "dry-run: would run: mise lock --global"
  fi
  plan="$(chezmoi diff --no-pager --color=false "${TARGETS[@]}" 2>&1 | grep -v '^chezmoi: warning:' || true)"
  if [ -n "${plan}" ]; then
    log "dry-run: chezmoi diff shows changes re-add would sync:"
    printf '%s\n' "${plan}"
  else
    log "dry-run: no differences between target and source"
  fi
}

# Serves as a last check before force-pushing: anything on the sync branch that
# autosync did not create is a person's work, and overwriting it loses it.
# Merge ancestry is checked so a conflict-resolved merge of main can be
# replaced. Any hand edits in an accepted merge commit are lost on replacement.
autosync_branch_tip() {
  local tip base range total first_parent commits commit
  local refusal="origin/${AUTOSYNC_BRANCH} has commits autosync did not create; refusing to overwrite it"
  tip="$(git rev-parse --verify --quiet "refs/remotes/origin/${AUTOSYNC_BRANCH}")" || return 0
  base="$(git rev-parse --verify "refs/remotes/origin/${BASE_BRANCH}")" ||
    fail "cannot compare ${AUTOSYNC_BRANCH} with ${BASE_BRANCH}"
  range="${base}..${tip}"

  # Both walks exclude main's history. A larger full count means a merge
  # brought in commits outside the sync branch's first-parent chain.
  total="$(git rev-list --count "${range}")" || fail "cannot compare ${AUTOSYNC_BRANCH} with ${BASE_BRANCH}"
  first_parent="$(git rev-list --count --first-parent "${range}")" || fail "cannot inspect ${AUTOSYNC_BRANCH}"
  [ "${total}" -eq "${first_parent}" ] || fail "${refusal}"

  commits="$(git log --no-merges --format='%H %s' "${range}")" || fail "cannot inspect ${AUTOSYNC_BRANCH}"
  while IFS= read -r commit; do
    if [[ -n "${commit}" && "${commit#* }" != 'chore(autosync): '* ]]; then
      fail "${refusal}"
    fi
  done <<< "${commits}"
  printf '%s\n' "${tip}"
}

# re-add copies the live file over the source, so syncing a file that origin
# changed since our base writes the older local target back and reverts that
# change. Refuse instead and let the live files catch up.
# Rename detection is off on both diffs: a rename reports only its destination,
# so an upstream rename would hide the old path that re-add recreates from the
# stale live file.
refuse_upstream_changes() {
  local synced upstream overlap
  synced="$(git diff --cached --name-only --no-renames)" ||
    fail "cannot list the staged sync paths"
  upstream="$(git diff --name-only --no-renames "refs/heads/${BASE_BRANCH}" "origin/${BASE_BRANCH}")" ||
    fail "cannot compare origin/${BASE_BRANCH} with ${BASE_BRANCH}"
  if [ -n "${synced}" ] && [ -n "${upstream}" ]; then
    overlap="$(printf '%s\n' "${synced}" | grep -Fxf <(printf '%s\n' "${upstream}") || true)"
    if [ -n "${overlap}" ]; then
      fail "refusing to sync $(printf '%s' "${overlap}" | tr '\n' ' ') because origin/${BASE_BRANCH} changed it since ${BASE_BRANCH}; pull and apply before syncing"
    fi
  fi
}

warn() {
  log "warning: ${*}"
  printf '%s: warning: %s\n' "${PROG}" "${*}" >&2
}

# The apm and mise scopes also write agent settings and the tool list, so
# inspect the diff before publishing the commit.
changes_outside_locks() {
  local base="${1}" head="${2}" live source_path
  local excludes=()
  for live in \
    "${HOME}/.apm/apm.lock.yaml" \
    "${HOME}/.config/mise/mise.lock" \
    "${HOME}/.config/nvim/lazy-lock.json"; do
    source_path="$(chezmoi --source "${WORKTREE_DIR}" source-path "${live}" 2>/dev/null || true)"
    if [ -n "${source_path}" ]; then
      excludes+=(":(exclude,literal)${source_path}")
    fi
  done

  git diff --name-only --no-renames "${base}" "${head}" -- . ${excludes[@]+"${excludes[@]}"}
}

auto_merge_is_off() {
  local state
  # GitHub can retain auto-merge after a push. A failed disable is safe only
  # when GitHub confirms there is no auto-merge request.
  if with_timeout "${TIMEOUT_GH}" gh pr merge "${PR_URL}" --disable-auto >/dev/null 2>&1; then
    return 0
  fi
  state="$(with_timeout "${TIMEOUT_GH}" gh pr view "${PR_URL}" --json autoMergeRequest --jq '.autoMergeRequest == null' 2>/dev/null)" &&
    [ "${state}" = true ]
}

deliver() {
  cd "${WORKTREE_DIR}" || fail "cannot enter the temporary worktree"
  local base
  base="$(git rev-parse HEAD)" || fail "cannot identify the sync base"

  # apm writes its lockfile owner-only, and re-add would then rename the source
  # to private_apm.lock.yaml, a name Dependabot does not read.
  if [ "${SCOPE}" = apm ] && [ -f "${HOME}/.apm/apm.lock.yaml" ]; then
    chmod 644 "${HOME}/.apm/apm.lock.yaml" || fail "cannot make the apm lockfile readable"
  fi

  # --source keeps re-add writing into the temporary worktree, never into the
  # checkout the person is working in.
  if ! chezmoi --source "${WORKTREE_DIR}" re-add "${TARGETS[@]}" >/dev/null 2>&1; then
    fail "chezmoi re-add failed for scope ${SCOPE}"
  fi

  local stage_paths=()
  local target source_path
  for target in "${TARGETS[@]}"; do
    source_path="$(chezmoi --source "${WORKTREE_DIR}" source-path "${target}" 2>/dev/null || true)"
    if [ -n "${source_path}" ]; then
      stage_paths+=("${source_path}")
    fi
  done

  local scope_changes
  if [ "${#stage_paths[@]}" -gt 0 ]; then
    scope_changes="$(git status --porcelain -- "${stage_paths[@]}")"
  else
    scope_changes="$(git status --porcelain)"
  fi

  if [ -n "${scope_changes}" ]; then
    if [ "${#stage_paths[@]}" -gt 0 ]; then
      git add -A -- "${stage_paths[@]}" || fail "git add failed"
    else
      git add -A || fail "git add failed"
    fi
    refuse_upstream_changes
    if ! git diff --cached --quiet; then
      git commit --quiet -m "$(commit_subject)" || fail "git commit failed"
      log "committed: $(commit_subject)"
    fi
  fi

  local head expected changed other="" auto_merge=0
  head="$(git rev-parse HEAD)" || fail "cannot identify the sync commit"
  if [ "${head}" = "${base}" ]; then
    log "no changes for scope ${SCOPE}; nothing to deliver"
    return 0
  fi

  expected="$(autosync_branch_tip)"
  if changed="$(git diff --name-only --no-renames "${base}" "${head}")" && [ -n "${changed}" ] &&
    other="$(changes_outside_locks "${base}" "${head}")" && [ -z "${other}" ]; then
    auto_merge=1
  else
    other="${other:-unknown}"
    if ! PR_URL="$(current_autosync_pr)"; then
      warn "could not look up the ${AUTOSYNC_BRANCH} pull request; skipping the push"
      return 0
    fi
    if [ -n "${PR_URL}" ] && ! auto_merge_is_off; then
      warn "could not confirm auto-merge is off on PR #${PR_URL##*/}; skipping the push"
      return 0
    fi
  fi

  if ! with_timeout "${TIMEOUT_NETWORK}" git push --quiet \
    --force-with-lease="refs/heads/${AUTOSYNC_BRANCH}:${expected}" \
    origin "${head}:refs/heads/${AUTOSYNC_BRANCH}" >/dev/null 2>&1; then
    fail "git push to ${AUTOSYNC_BRANCH} failed"
  fi

  if [ "${auto_merge}" = 1 ]; then
    PR_URL="$(current_autosync_pr)" || fail "could not look up the ${AUTOSYNC_BRANCH} pull request"
  fi
  ensure_pull_request
  if [ "${auto_merge}" = 1 ]; then
    if with_timeout "${TIMEOUT_GH}" gh pr merge "${PR_URL}" --auto --squash --match-head-commit "${head}" >/dev/null 2>&1; then
      log "auto-merge enabled on PR #${PR_URL##*/}: only lock files changed"
    else
      warn "could not enable auto-merge on PR #${PR_URL##*/}; merge it by hand"
    fi
  else
    log "auto-merge stays off on PR #${PR_URL##*/}: changes outside lock files: $(printf '%s' "${other}" | tr '\n' ' ')"
  fi

  log "opened or updated PR #${PR_URL##*/}"
  return 0
}

main() {
  local target

  while [ ${#} -gt 0 ]; do
    case "${1}" in
      -n | --dry-run) DRY_RUN=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      apm | mise | nvim)
        if [ -n "${SCOPE}" ]; then
          printf '%s\n' "${PROG}: only one scope may be given" >&2
          usage >&2
          exit 2
        fi
        SCOPE="${1}"
        ;;
      *)
        printf '%s\n' "${PROG}: unknown argument: ${1}" >&2
        usage >&2
        exit 2
        ;;
    esac
    shift
  done

  if [ -z "${SCOPE}" ]; then
    printf '%s\n' "${PROG}: a scope is required" >&2
    usage >&2
    exit 2
  fi

  resolve_source

  while IFS= read -r target; do
    if [ -n "${target}" ]; then
      TARGETS+=("${target}")
    fi
  done < <(scope_targets)

  if [ "${DRY_RUN}" = 1 ]; then
    run_dry_run
    exit 0
  fi

  acquire_lock || fail "timed out waiting for another autosync run"

  if [ "${SCOPE}" = "mise" ]; then
    run_mise_lock
  fi

  prepare_worktree
  deliver
  release_lock
  exit 0
}

main "${@}"
