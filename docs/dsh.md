# DSH configuration

`chezmoi apply` reproduces the DSH runtime, the shared plugin baseline, and the shared policy.
The runtime runs the release pinned in `dot_config/dsh/package.json`, which Dependabot updates, and a LaunchAgent keeps the Web GUI running on the release it was last moved to.
Credentials, sessions, and other runtime state stay out of this repository.

## Ownership

| Path | Owner |
|---|---|
| `~/.dsh/cordis.patch.yml` | dotfiles |
| `~/.dsh/AGENTS.md` | dotfiles |
| `~/.dsh/profiles/web/package.json` | dotfiles merges the managed part, DSH owns the rest |
| `~/.dsh/profiles/headless/package.json` | dotfiles merges the subscriptions plugin, DSH owns the rest |
| `~/.dsh/profiles/web/cordis.patch.yml` | DSH |
| `~/.dsh/profiles/web/pnpm-lock.yaml`, `pnpm-workspace.yaml` | DSH |
| `~/.dsh/.credentials.yaml`, `plugins/`, `storages/`, `sessions/`, `logs/`, `attachments/`, `profiles/web/.dsh-market/`, `profiles/web/.plugin-manager/` | DSH, never tracked |
| `~/.config/dsh/package.json` | dotfiles, the pinned DSH release that Dependabot updates |
| `~/.local/bin/dsh` | dotfiles |
| `~/.local/bin/dsh-web-supervisor` | dotfiles |
| `~/.local/bin/dsh-web-login` | dotfiles |
| `~/Library/LaunchAgents/local.dsh-web.plist` | dotfiles |
| `~/Library/LaunchAgents/local.dsh-web-login.plist` | dotfiles |
| `~/.dsh/web-launch.conf` | the machine, never tracked |
| `~/.dsh/web-allow-same-uid` | the owner's opt-in to running the managed Web GUI for trusted work on this Mac |
| `~/.local/state/dsh/`, `~/.local/state/dsh-web/` | runtime state, never tracked |

## How the layers combine

- DSH applies the bundles, then the profile patch, then the home patch, so a home patch entry wins.
- A patch entry replaces the whole configuration of its target, so each entry restates every setting it keeps.
- The Web settings form refuses to save a setting that the home patch overrides.
- The home patch applies to every profile, so the entry for a plugin that a profile lacks only logs a warning.

## Workflows

| Change | How |
|---|---|
| Add a plugin on every Mac | Add the package to `modify_private_package.json` in `private_dot_dsh/profiles/web`, then apply |
| Try a plugin on one Mac | Install it from the DSH UI; it stays as a local addition |
| Change a shared setting | Edit `private_dot_dsh/cordis.patch.yml`, then apply |
| Change a machine-local setting | Change it in the DSH UI; it stays in the profile patch |
| Restore a new Mac | Follow [setup.md](setup.md) and run `chezmoi apply`. See [Web GUI runtime](#web-gui-runtime) before enabling the managed Web GUI |
| Update DSH | Merge the Dependabot pull request that raises `@deepseek-ai/dsh` in `dot_config/dsh/package.json`, or edit that version by hand, then apply. A manual `dsh` runs the pinned release, and `DSH_VERSION=<version>` overrides it for one run. A wrapper with no pin and no `DSH_VERSION` exits 3 |
| Move the Web GUI to the pinned release | Run `dsh-web-supervisor takeover` from outside the session after applying a new pin. It records the pinned release, stops the running server, loads the LaunchAgent, and starts it. `DSH_VERSION=<version> dsh-web-supervisor takeover` records that release instead, and refuses one that failed in the last six hours until its marker in `~/.local/state/dsh/failing/` is removed. Before recording, it warns when the release would skip a profile bundle for a version mismatch, using a `dsh web --dump-config` dry run. After the restart it reports every skipped bundle and disabled plugin row from `server.log`; neither stops the takeover |
| Change the tested plugin versions | Edit the dependency versions in `modify_private_package.json`, then apply |

## Login gateway

A Mac must opt in to the [managed Web GUI](#web-gui-runtime) before the gateway will start or serve a login redirect. Use the gateway only for trusted work. Its loopback listener trusts Tailscale Serve to set `Tailscale-User-Login`, so processes on the Mac must also be trusted.

A device with no cookie cannot open the Web GUI, because the process token changes at every start and the URL is not stored anywhere a person could read it without the Mac. `dsh-web-login` closes that gap without a new secret: Tailscale Serve forwards each tailnet request to it and puts the caller's login in `Tailscale-User-Login`, dropping any copy a client sent. A request from the one allowed login gets a redirect to the current token URL in `~/.local/state/dsh-web/url`, and the Web GUI turns that into its usual cookie. Any other login, or none, gets 403.

Add the allowed login to `~/.dsh/web-launch.conf`, then load the agent and publish the port:

```sh
LOGIN_ALLOWED_USER=<your Tailscale login>
LOGIN_PORT=3081
```

```sh
if launchctl print "gui/$(id -u)/local.dsh-web-login" >/dev/null 2>&1; then
  launchctl kickstart -k "gui/$(id -u)/local.dsh-web-login"
else
  launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/local.dsh-web-login.plist
fi
tailscale serve --bg --https=10000 http://127.0.0.1:3081
```

Open `https://<host>:10000/` on the device. To remove it, run `tailscale serve --https=10000 off` and `launchctl bootout "gui/$(id -u)/local.dsh-web-login"`.

- The gateway listens on loopback. For tailnet requests, Tailscale Serve supplies the caller's login.
- Never expose the gateway with `tailscale funnel`, and never forward it from another proxy that lets a client set `Tailscale-User-Login`. Either lets anyone claim the allowed login.
- The gateway reads the URL file at each request, so a restart of the server needs no change here.
- A device the tailnet marks with a tag sends no login header and is refused.
- The log `~/.local/state/dsh-web/login.log` never holds the token URL.

## Headless profile

- The home patch picks a Claude model for every profile, and only `dsh-plugin-subscriptions` provides it, so the `headless` profile carries that plugin. Without it a headless run, such as the separate-context review, ends in `NO_ADAPTER`.
- The plugin keeps its sign-in in `~/.dsh/plugins/subscriptions/auth.json`, which the Web GUI writes, so the sign-in happens once in the Web GUI and the headless profile only reads it.
- Apply installs the plugin with `dsh plugin --profile headless install`; run it by hand when the apply printed a failure.

## Notion server

- The patch defines the Notion MCP server as disabled, because an unused server adds tool definitions to every request.
- A profile patch that defines the same id as well produces two entries, so remove the profile copy after the first apply.

## Tool result inline cap

The home patch sets `maxInlineTokens` of `@deepseek-ai/dsh-spill-policy` to 5000, down from the plugin default of 12500.
A tool result above the cap stays fully recoverable from its spill file.
The set of tools the cap covers does not change.

### Unit

- The cap counts characters divided by 4, so 5000 is about 20000 characters.
- It is not a calibrated token count. A setting of 4000 is about 15900 characters, or about 6566 calibrated tokens.

### Baseline

The data are local DSH session logs from 2026-11-12 to 2026-11-26, one user on one machine, 753 root sessions and 1062 child sessions.

| Measure | Value |
|---|---|
| Carried tool results, share of total cost | About 24%, 95% interval 22.8% to 25.8% |
| Spills at the plugin default | 101 in 79 of 1815 sessions |
| Spilled results later retrieved | 13 of 101, 12.9%, 95% interval 7.7% to 20.8% |
| Break-even retrieval rate | 55% overall, and 9.5% per item in the 4000 to 5000 band |
| Re-issue of a similar command within 3 steps after a spilled result | 25.0%, against 15.4% for comparable unspilled results |
| Error rate within 3 steps | 8.7% |

Simulated saving at a cap of 5000, as a share of total cost, is 1.48% gross and 1.09% net in the middle retrieval scenario.
The simulation extrapolates from 101 spills observed at 12500, and the retrieval rate at 5000 has not been observed.

### Decision rules

- A global setting cannot be split into arms, so the effect is judged by comparing rates before and after over a 14-day window.
- At least 479 new spills are needed to estimate the retrieval rate within 3 points.
- Total cost per session tree is observed and not used for the decision.

| Indicator | Reverts when |
|---|---|
| Retrieval rate of new spills | The upper 95% bound reaches the break-even rate of 55% |
| Realized net saving per new spill | The lower 95% bound is at or below zero |
| Re-issue rate within 3 steps | It exceeds the baseline of 25.0% by 5 points, so it passes 30.0% |
| Error rate within 3 steps | It exceeds the baseline of 8.7% by 5 points, so it passes 13.7% |

- The cap steps down to 4000 only after the results at 5000 are measured.

### Revert

Meeting any one condition above reverts the cap.
Reverting means setting `maxInlineTokens` in the `spill-policy` entry of `private_dot_dsh/cordis.patch.yml` back to 12500, then applying.

## Not shared

- Web UI preferences such as language, transcript view, and dismissed notices.
- The scheduled preset, which mounts a plugin from a local repository.
- The `headless` profile beyond the subscriptions plugin, and any other profile than `web`.
- The managed plugin versions, which stay at the last set tested against the runtime.

## Risks

- The shared policy defaults every profile to `danger-full-access` with approval `never`. The owner [kept `never` for unattended runs](https://github.com/maro114510/dotfiles/issues/444#issuecomment-7190105310) because a prompt would stall a scheduled job. The interactive default is pending the owner's decision in [#481](https://github.com/maro114510/dotfiles/issues/481). Revisit the shared default when the Web host has a verified execution boundary and the unattended profile can keep its own approval policy, or sooner if an agent accesses protected host data.
- The pinned release is a prerelease, so a release may regress. The supervisor marks a release that fails its health check, records the last good one, and the next restart runs it.
- The managed plugin versions can lag the runtime. A plugin that rejects the runtime fails the start, and the supervisor rolls back.
- The first restore needs network access for `npx` and `pnpm`. A failed install prints a message and the apply still succeeds, so run `dsh plugin --profile web install` again before `dsh web`.
- The home patch applies to every profile, so a Notion server that someone enables is defined in profiles that did not load it before.
- The home patch sets the Claude prompt cache to one hour. A one-hour cache write costs 2 times the base input price instead of 1.25 times, and a read costs the same, so a session that never pauses past five minutes pays more for its writes. Whether it lowers the subscription quota is not established.
- The `llm-subscriptions` entry replaces the plugin's whole configuration, so a setting added to it later must restate every other setting that the plugin should keep.
- A UI change to a setting that the home patch overrides is refused, and a change to a managed dependency or bundle is restored by the next apply.
- Local additions are preserved, but their transitive versions can differ between Macs.

## Web GUI runtime

The managed Web GUI and login gateway are off by default. `chezmoi apply` unloads both services if `~/.dsh/web-allow-same-uid` is absent. Run the first apply from outside the Web GUI so launchd can stop the running host. Manually started servers must be stopped separately.

The host, token files, browser session credentials, and agent tools share the macOS account. The managed launch disables Node's signal-triggered inspector, and modes 700 and 600 protect the state from other OS users. Treat the Web host and its approvals as trusted by any agent running in the account, including under `workspace-write`. Upstream supports separate SSH execution for headless profiles, and its Web workspace UI still assumes the host filesystem. [DSH SSH provider limitations](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.2.2-rc.5/packages/ssh/ssh/README.md#known-limitations-and-deferred-work)

For trusted work, the owner can create the empty `~/.dsh/web-allow-same-uid` file on that Mac and run `dsh-web-supervisor takeover`. Use the managed launcher so the Node flag is applied. To revoke the opt-in, remove the file and apply from outside the Web GUI.

Before enabling the Web GUI by default again, verify on the deployed Mac that the agent cannot signal or inspect the host or read its credential files, and that owner sign-in and approval still work across a restart.

`~/Library/LaunchAgents/local.dsh-web.plist` runs `dsh-web-supervisor run`, which starts `dsh web` on the release recorded in `~/.local/state/dsh-web/version`. A first start records the pinned release. With the opt-in, launchd starts it after login and restarts it on the same release after an unexpected exit. It also passes its stop request to the server.

Machine-local flags live in `~/.dsh/web-launch.conf`, which this repository never tracks. The listener binds to loopback. `PUBLIC_URL` and `TRUSTED_HOST` configure the advertised proxy address and accepted host header.

```sh
PORT=3080
PUBLIC_URL=https://<host>/
TRUSTED_HOST=<host>
PATCH_FILE=/Users/<you>/.dsh/web-extra.patch.yml
```

- `dsh-web-supervisor status` shows the recorded release, the pinned release, the last good release, the listener and the health code.
- `dsh-web-supervisor check` prints the resolved and last good releases only.
- The server writes its process-token URL to `~/.local/state/dsh-web/url`. The browser cookie stays valid across restarts, so a reload recovers an authenticated page.
- The state directory `~/.local/state/dsh-web` is mode 700 and its logs are mode 600, because `server.log` carries the process-token URL.
- After each start, including a restart by launchd, `launchd.log` names every skipped bundle and disabled plugin row that the server wrote to `server.log` during that start, with the version range that excluded it. The warning never stops the server.
- Every exit of the server adds one line to `~/.local/state/dsh-web/launchd.log` with its status, and the signal name when the status is above 128. A stop that launchd or a person requested is marked `stopped on request`. A server killed by SIGKILL leaves status 137 there.
- A release that fails the health check is marked in `~/.local/state/dsh/failing/` and skipped for six hours, while the last good release runs.
