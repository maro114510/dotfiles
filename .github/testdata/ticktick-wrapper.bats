#!/usr/bin/env bats
#
# Verifies that the ticktick wrapper returns instead of blocking when 1Password
# cannot answer, and that it still serves reads from the token the CLI keeps on
# disk. Every test runs in a sandbox HOME with a fake mise, a fake CLI and a fake
# op, so no credential and no network leaves the machine.
#
# Usage: bats .github/testdata/ticktick-wrapper.bats

setup() {
  repo_root="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  wrapper="${repo_root}/dot_local/bin/executable_ticktick"
  sandbox="$(mktemp -d /tmp/ticktick-wrapper.XXXXXX)"
  export HOME="${sandbox}/home"
  mkdir -p "${HOME}/.config/ticktick-cli" "${sandbox}/bin" "${sandbox}/cli"

  # The pinned CLI is a shell entry point; the wrapper must run it as a script.
  cat >"${sandbox}/cli/ticktick" <<'EOF'
#!/bin/sh
printf 'cli-ok %s\n' "$*"
EOF
  chmod +x "${sandbox}/cli/ticktick"

  # mise resolves the node and the CLI; both point inside the sandbox.
  cat >"${sandbox}/bin/mise" <<EOF
#!/bin/sh
case "\$2" in
  node) printf '%s\n' "${sandbox}/bin/node" ;;
  ticktick) printf '%s\n' "${sandbox}/cli/ticktick" ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "${sandbox}/bin/mise"
  printf '#!/bin/sh\nexit 0\n' >"${sandbox}/bin/node"
  chmod +x "${sandbox}/bin/node"

  export PATH="${sandbox}/bin:${PATH}"
}

teardown() {
  rm -rf "${sandbox}"
}

# The token the CLI keeps on disk, as the operator's fallback.
file_token() {
  printf '{"access_token":"test-token-123"}\n' >"${HOME}/.config/ticktick-cli/config.json"
  chmod 600 "${HOME}/.config/ticktick-cli/config.json"
}

# A vault that accepts the call and never answers, the way a locked 1Password
# blocks `op read`. It records that it was asked.
vault_that_never_answers() {
  cat >"${sandbox}/bin/op" <<EOF
#!/bin/sh
printf 'asked\n' >>"${sandbox}/op.log"
sleep 15
EOF
  chmod +x "${sandbox}/bin/op"
}

# Runs the wrapper under a deadline, because the defect is that it never
# returns. A run that has to be killed reports 124, so no test can hang.
run_within() {
  local seconds="$1"
  shift
  : >"${sandbox}/stdout"
  "${wrapper}" "$@" >"${sandbox}/stdout" 2>"${sandbox}/stderr" &
  local pid=$!
  local waited=0
  while kill -0 "${pid}" 2>/dev/null; do
    if [ "${waited}" -ge $((seconds * 10)) ]; then
      pkill -P "${pid}" 2>/dev/null || true
      kill -9 "${pid}" 2>/dev/null || true
      output="$(cat "${sandbox}/stdout")"
      status=124
      return 0
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  if wait "${pid}"; then status=0; else status=$?; fi
  output="$(cat "${sandbox}/stdout")"
}

# A terminal makes `[ -t 0 ]` true, which is the condition the defect needs: the
# wrapper only asks the vault when a person could answer its prompt.
run_in_pty() {
  local seconds="$1"
  shift
  : >"${sandbox}/stdout"
  if script -q /dev/null true >/dev/null 2>&1; then
    script -q "${sandbox}/stdout" "${wrapper}" "$@" >/dev/null 2>&1 &
  else
    script -qec "$(printf '%q ' "${wrapper}" "$@")" /dev/null >"${sandbox}/stdout" 2>&1 &
  fi
  local pid=$!
  local waited=0
  while kill -0 "${pid}" 2>/dev/null; do
    if [ "${waited}" -ge $((seconds * 10)) ]; then
      pkill -P "${pid}" 2>/dev/null || true
      kill -9 "${pid}" 2>/dev/null || true
      output="$(cat "${sandbox}/stdout")"
      status=124
      return 0
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  if wait "${pid}"; then status=0; else status=$?; fi
  output="$(cat "${sandbox}/stdout")"
}

@test "vault never answers, file token present: returns in time and serves the read" {
  file_token
  vault_that_never_answers
  run_in_pty 8 project list
  [ "${status}" -eq 0 ]
  [ -e "${sandbox}/op.log" ]
  [[ "${output}" == *"cli-ok project list"* ]]
}

@test "no terminal attached: never asks the vault" {
  file_token
  vault_that_never_answers
  run_within 3 project list
  [ "${status}" -eq 0 ]
  [ ! -e "${sandbox}/op.log" ]
}

@test "no token in the vault and none on disk: exits 4 and names the cause" {
  cat >"${sandbox}/bin/op" <<'EOF'
#!/bin/sh
exit 1
EOF
  chmod +x "${sandbox}/bin/op"
  run_within 5 project list
  [ "${status}" -eq 4 ]
  [[ "$(cat "${sandbox}/stderr")" == *"no token"* ]]
}

@test "destructive subcommand with no terminal: reaches the CLI" {
  file_token
  printf '#!/bin/sh\nexit 1\n' >"${sandbox}/bin/op"
  chmod +x "${sandbox}/bin/op"
  run_within 8 task delete some-task-id
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"cli-ok task delete some-task-id"* ]]
}
@test "token on disk: never reaches the CLI's argv or environment" {
  file_token
  cat >"${sandbox}/cli/ticktick" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"${SANDBOX_ARGV}"
env >"${SANDBOX_ENV}"
printf 'cli-ok\n'
EOF
  chmod +x "${sandbox}/cli/ticktick"
  export SANDBOX_ARGV="${sandbox}/argv" SANDBOX_ENV="${sandbox}/env"
  printf '#!/bin/sh\nexit 1\n' >"${sandbox}/bin/op"
  chmod +x "${sandbox}/bin/op"
  run_within 8 project list
  [ "${status}" -eq 0 ]
  ! grep -q 'test-token-123' "${SANDBOX_ARGV}"
  ! grep -q 'test-token-123' "${SANDBOX_ENV}"
}
@test "login: leaves the token where an unattended run reads it" {
  cat >"${sandbox}/cli/ticktick" <<'EOF'
#!/bin/sh
if [ "$1" = auth ] && [ "$2" = login ]; then
  mkdir -p "${HOME}/.config/ticktick-cli"
  printf '{"access_token":"fresh-token-999"}\n' >"${HOME}/.config/ticktick-cli/config.json"
  exit 0
fi
printf 'cli-ok %s\n' "$*"
EOF
  chmod +x "${sandbox}/cli/ticktick"
  cat >"${sandbox}/bin/op" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"${sandbox}/op-args"
cat >"${sandbox}/op-stdin"
exit 0
EOF
  chmod +x "${sandbox}/bin/op"
  run_in_pty 10 login
  [ "${status}" -eq 0 ]
  [ -s "${HOME}/.config/ticktick-cli/config.json" ]
  [ "$(printf '%s' "$(stat -f '%Lp' "${HOME}/.config/ticktick-cli/config.json" 2>/dev/null || stat -c '%a' "${HOME}/.config/ticktick-cli/config.json")")" = "600" ]
  grep -q 'fresh-token-999' "${HOME}/.config/ticktick-cli/config.json"
  ! grep -q 'fresh-token-999' "${sandbox}/op-args"
}
