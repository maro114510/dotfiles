# AGENTS.md premises

The plan to remove `~/.claude/CLAUDE.md` and add DSH rests on three claims.
This page records what was observed for each, on which tool version, and what is still unconfirmed.

## Results

| Claim | Tool and version | Result | How it was checked |
|---|---|---|---|
| DSH loads the global `$DSH_HOME/AGENTS.md`, defaulting to `~/.dsh/AGENTS.md` | DSH 0.2.2-rc.1 | Confirmed from the installed source, and from a live session that followed the common body once the file was deployed | Read the README of `@deepseek-ai/dsh-agent-instructions`, which `dsh-base` enables by default, and asked a new session for a completion report |
| A live DSH session loads a shared skill from `~/.agents/skills` | DSH, version not reported by the session, 2026-11-13 | Confirmed | Asked a new session what the `commit` skill does, and it described the skill's own steps |
| Claude Code with no `~/.claude/CLAUDE.md` loads `~/.claude/AGENTS.md` | Claude Code 2.1.316 | Refuted: a user-level `AGENTS.md` is never read | A marker in each of `~/.claude/CLAUDE.md` and `~/.claude/AGENTS.md` showed only the first loaded, recorded in the description of the pull request that moved the file |
| Claude Code loads `~/.claude/rules/AGENTS.md` as user-level rules with no `CLAUDE.md` anywhere under `~/.claude` | Claude Code 2.1.316 | Confirmed by the same record, not rerun for this page | The same marker under `~/.claude/rules/` loaded, and after `chezmoi apply` `/context all` listed `~/.claude/rules/AGENTS.md` under Memory Files |
| The APM Claude target still deploys skills and agents without a `CLAUDE.md` | APM 0.35.0 | Confirmed | Observed in a temporary `HOME` |

## DSH

- The first request carries a baseline message with the user-global chain first, `$DSH_HOME/AGENTS.md` and then `<agentsHome>/AGENTS.md`, and the project chain after it.
- `$DSH_HOME` defaults to `~/.dsh` and `<agentsHome>` to `~/.agents`.
- A `CLAUDE.md` that duplicates an `AGENTS.md` is loaded once.

Live session on 2026-11-13, run by the user in the browser; the session did not report its version, and 0.2.2-rc.1 above is the version installed by pnpm for the source check:

- Asked what the `commit` skill does, the session described its steps, such as the secret screening and the `STOPPED: foreign changes` stop. These come from the skill file, so the shared skill was loaded.
- Asked to quote its instructions, the session declined. This neither confirms nor refutes that the managed `AGENTS.md` was loaded.
- Asked to write a completion report, the first session used its own headings. `~/.dsh/AGENTS.md` had not been deployed on this machine yet, so that answer says nothing about the common body.
- After `chezmoi apply` deployed `~/.dsh/AGENTS.md`, a new session asked for the same report answered with the conclusion, decision needed and next step headings in that order, said it had no work to report, and left other worktrees untouched. These follow the common body, so DSH loads the deployed file.
- The session still declines to quote its instructions, so the common body was shown by behavior and not by a quote.

## Claude Code

- The global instructions are deployed to `~/.claude/rules/AGENTS.md`, from `dot_claude/rules/AGENTS.md.tmpl`.
- `chezmoi apply` deletes `~/.claude/CLAUDE.md` and `~/.claude/AGENTS.md` through `.chezmoiremove`.
- Claude Code reads `AGENTS.md` as project instructions, from the working directory and the directories above it, and only when no `CLAUDE.md` is there. The documentation does not describe a user-level `~/.claude/AGENTS.md`, and the observation above shows it is not read. The plan to rely on it was dropped.
- The documentation says Claude Code loads personal rules in `~/.claude/rules/` for every project, before the project rules.
- The observations above are from the description of the pull request that moved the file, on Claude Code 2.1.316. The version of the session after `chezmoi apply` is not recorded there, and the pull request left its manual check on macOS unchecked.
- Unconfirmed: that a new session on the installed Claude Code 2.1.330 quotes the deployed rules file. On this machine only the deployed file and the absence of the two removed files were checked, not a session.
- To confirm, start a new session in a directory with no project instructions, run `/context all`, ask it to quote a sentence of the common body, and record the Claude Code version here.

## APM

Steps run, with `~/.claude` empty and no `CLAUDE.md` anywhere:

```bash
HOME=$tmp apm install -g
```

- The manifest was `dot_apm/apm.yml` without `maro114510/private-skills`, which a temporary `HOME` cannot fetch.
- `~/.claude/skills` received the skills, such as `commit` and `implement`.
- `~/.claude/agents` received `pr-owner.md` and `pr-verify.md`.
- Neither `CLAUDE.md` nor `AGENTS.md` was created.
