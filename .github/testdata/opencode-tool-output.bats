#!/usr/bin/env bats
#
# Verifies that the managed OpenCode configuration caps the output of a tool
# result at 15000 bytes and leaves the line cap at OpenCode's default, so a
# later change to either value is a visible, reviewed edit.
#
# Usage: bats .github/testdata/opencode-tool-output.bats

setup() {
  repo_root="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  config="${repo_root}/dot_config/opencode/opencode.jsonc"
}

# Prints the JSON of one key of `tool_output`, or "undefined" when it is unset.
tool_output() {
  node -e '
    const fs = require("fs");
    const [config, key] = process.argv.slice(1);
    // The file is JSONC: comments and trailing commas are valid in a JS literal.
    const parsed = new Function(`return (${fs.readFileSync(config, "utf8")})`)();
    const value = key === "." ? parsed.tool_output : (parsed.tool_output ?? {})[key];
    console.log(value === undefined ? "undefined" : JSON.stringify(value));
  ' "${config}" "$1"
}

@test "tool output is capped at 15000 bytes" {
  run tool_output max_bytes
  [ "$status" -eq 0 ]
  [ "${output}" = "15000" ]
}

@test "the line cap is left at OpenCode's default" {
  run tool_output max_lines
  [ "$status" -eq 0 ]
  [ "${output}" = "undefined" ]
}

@test "tool_output sets no key besides max_bytes" {
  run tool_output .
  [ "$status" -eq 0 ]
  [ "${output}" = '{"max_bytes":15000}' ]
}
