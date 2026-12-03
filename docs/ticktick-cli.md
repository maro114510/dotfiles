# TickTick CLI

Why this setup: [ADR](adr/ticktick-cli-pinned-official.md).

## Install

```bash
pnpm-policy.sh --check || pnpm-policy.sh --apply
chezmoi apply
mise install
mise lock --global
```

Never use `npm install -g` or `npx` for this tool.

## Log in

1. Unlock 1Password with its CLI integration enabled.
2. Run `ticktick login` and approve in the browser.
3. Run `ticktick status`.

The token is stored at `op://Personal/TickTick CLI/credential` and copied to
`~/.config/ticktick-cli/config.json` at mode 0600, because an unattended run
never reads the vault.
`TICKTICK_OP_VAULT` and `TICKTICK_OP_ITEM` override the vault and item.
`ticktick auth` is blocked; a token given as an argument would land in argv.

## Use

```bash
ticktick project list --json
ticktick task search --help
```

Exit codes: 0 success, 1 CLI or API error, 2 misuse, 4 no token from either source.

Any subcommand runs unattended, deletion and batch edits included. A caller with no terminal can never
satisfy a prompt, so the wrapper asks for none; keep destructive calls out of the prompts that use it.

The token comes from 1Password when a terminal is attached, and from the CLI's own config file otherwise.
The vault read gives up after five seconds, so a locked 1Password makes the command fall back rather than wait.

`ticktick` in `~/.local/bin` is the wrapper and shadows the mise shim, so any caller gets the guarded path.
The unwrapped CLI stays reachable only through the mise install path.

## Update

1. Read `npm view @ticktick/ticktick-cli versions time`.
2. Fetch the new tarball into an empty directory and diff its `dist/` against the pinned one.
   Check scripts, dependencies and hosts again.
3. Change the pin in `dot_config/mise/config.toml`.
4. Run `chezmoi apply`, `mise install`, `mise lock --global`.

## Roll back or remove

```bash
# Roll back: restore the previous pin, then
chezmoi apply && mise install

# Remove
mise uninstall "npm:@ticktick/ticktick-cli@0.1.15"
```

Then delete the 1Password item "TickTick CLI" and revoke the app in TickTick's account settings.
