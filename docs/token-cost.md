# Token cost across harnesses

This page records a measurement of token cost in OpenCode 1.x, Claude Code, and DSH, so that a later change can be compared with it and no claim is repeated from memory. It records the measurement and decides nothing. A setting applied because of it has its own section.

The DSH-specific baseline stays in [dsh.md](dsh.md) and in the Issue [Lower the tool-result inline cap in the shared DSH policy](https://github.com/maro114510/dotfiles/issues/446). Independent reviewers with fresh contexts tried to break the first-pass result, and several claims were withdrawn. The sections below hold what survived.

## What was measured

| Item | Value |
|---|---|
| OpenCode 1.x | 2026-09-25 to 2026-11-02. 78,976 Claude requests with tokens, 2,037 root and 1,044 child sessions, 5,513 USD of recorded API list-price equivalent. OpenCode 1.x talked to the model provider directly |
| OpenCode 2.x | From 2026-11-02. Claude requests go through Claude Code, so they are the same API requests as in Claude Code's own logs: 48,604 matched against 48,639, token totals within 0.4 percent. They are excluded from OpenCode totals to avoid double counting. About 92 percent of Claude Code requests from 11-02 to 11-26 came through OpenCode 2.x |
| Claude Code | All 17,921 log files, 503,209 requests. 73,568 from 09-25 to 11-02 and 50,543 from 11-03 to 11-26. From 11-03 it is mostly OpenCode 2.x traffic, so it is an independent third harness only before 11-02 |
| DSH | 2026-11-12 to 2026-11-26, as in the DSH Issue linked above |
| Prices, USD per million tokens | Sonnet: input 2, output 10, read 0.10, 5-minute write 2.5, 1-hour write 4. Opus: input 4, output 20, read 0.20, 5-minute write 5, 1-hour write 8. Output includes reasoning |
| Unit of cost | A list-price equivalent computed from token counts, not an invoice |

![Cost composition and wall time](https://raw.githubusercontent.com/maro114510/dotfiles/f72f2fba171d9e93b3b65b2ee4afb96ae7e38a98/docs/assets/token-cost/fig10_composition_time.png)

### Data integrity of the OpenCode records

| Check | Result |
|---|---|
| Recorded cost versus step records and session totals | Identical for every message. No duplicates, orphans, or reverts |
| Recorded cost versus tokens times price | Opus matches exactly. Sonnet recorded 56.1 USD more, because its cache read price was 0.20 instead of 0.10 per session from 2026-09-29 20:08 to 2026-10-08 10:33. The cause was not verified |
| Reasoning tokens | Recorded in a separate column and equal to the API's own reasoning count in 60 of 60 checks, so they are not an allocation. Output plus reasoning matches Claude Code's output within 0.12 percent |
| Request count | 79,968 rows include 992 with zero tokens, mostly task-call wrappers, so 78,976 real requests |
| Coverage | 49 of 64 days have usage. Failed and auxiliary requests such as title generation are not recorded, so usage is probably undercounted |
| Cost shown as 0 in 2.x | By design: OpenCode does not show cost for subscription use. It is not a measurement gap |

## Cache lifetime sets the rebuild rate

The rebuild rate is the share of requests after a gap of 5 to 60 minutes that write the cache again instead of reading it.

| Harness and lifetime | Rebuild rate after a 5 to 60 minute gap | Share of cost spent on rebuilds |
|---|---|---|
| DSH before the 1-hour setting, 5 minutes | 93.9% | 30.4% |
| DSH after, 1 hour | 3.65% | 8.24% |
| OpenCode 1.x, 5 minutes | about 94% | 23.5%, range 8.7% to 24.2% by how a gap is measured |
| Claude Code main thread, 1 hour | 0.40% | 6.08% |
| Claude Code native subagent, 5 minutes | 84.6%, n=26 | 1.46% |
| OpenCode 2.x through Claude Code, 1 hour | 2.45% | 7.78% |

After the lifetime has passed, nearly every harness rebuilds: 90% to 98% for gaps over 1 hour with a 1-hour lifetime. Within the lifetime, gaps of 5 minutes or less rebuild at 1.4% or less everywhere.

![Rebuild rate by cache lifetime](https://raw.githubusercontent.com/maro114510/dotfiles/f72f2fba171d9e93b3b65b2ee4afb96ae7e38a98/docs/assets/token-cost/fig6_rebuild_by_ttl.png)

A 1-hour lifetime writes at 2 times the input price, against 1.25 times for 5 minutes, so it is not free. The table nets the extra write cost against the avoided rebuilds.

| Scope | Extra write cost versus avoided rebuilds, net USD |
|---|---|
| Claude Code interactive parent, 09-25 to 11-02 | +538.8, 19.7% of that scope's cost |
| OpenCode 2.x, 11-03 to 11-26 | +348.5, 12.1% |
| Claude Code non-interactive runs, 09-25 to 11-02 | minus 125.3, minus 27.6%. 1,832 threads of grading, procedure runs, and review batches. Gaps over 5 minutes were 0.09% |
| Claude Code subagents, if moved to 1 hour | minus 206.3. Native subagents default to 5 minutes, which is the better setting |
| OpenCode 2.x child sessions, observed at 1 hour | extra write cost about 85.6 against an upper bound of 34.4 saved, so minus 51.2 at best |
| OpenCode 1.x, had it used 1 hour | about plus 294, 95% interval 154 to 436, at the published price ratio. The sign flips only if the 1-hour write premium were much larger than the pricing page states |

The benefit is an upper-bound estimate that ignores prefixes warmed by other sessions. Switching only the non-interactive runs to 5 minutes would cut about 122 USD in the five weeks before 11-02, 2.85% of cost, and 28 USD, 0.92%, after. The origin of those runs was not found in this repository, so a setting cannot be placed yet.

![Net effect of the 1-hour lifetime](https://raw.githubusercontent.com/maro114510/dotfiles/f72f2fba171d9e93b3b65b2ee4afb96ae7e38a98/docs/assets/token-cost/fig9_ttl_net.png)

## Large tool results

| Harness and period | Share of results with 5,000 or more tokens | Share of result read cost they produce |
|---|---|---|
| DSH | 6.30% | 40.6% |
| OpenCode 1.x | 8.54% | 46.2% |
| Claude Code, 09-25 to 11-02 | 7.64% | 37.7% |
| Claude Code, 11-03 to 11-26 | 6.71% | 41.2% |

Bash or shell output is the largest source of carried read cost in all of them, 35% to 46%. Tool results are 68.6% of carried tokens in OpenCode 1.x, and 50.5% to 54.9% of total read cost once the denominator is all reads, not just itemized ones.

![Large results and their cost](https://raw.githubusercontent.com/maro114510/dotfiles/f72f2fba171d9e93b3b65b2ee4afb96ae7e38a98/docs/assets/token-cost/fig7_result_tail.png)

## Fetch rate of truncated results

The rate at which a truncated or spilled result is fetched later depends on how much preview the model sees and on the model, so one rate does not transfer between harnesses. The rates per harness are in the figure.

| Measure | Value |
|---|---|
| Claude Code, truncated Bash results | A first note of 0 fetches in 600 results was wrong. The spill path had been cut off at 200 characters, so it could not be matched. The corrected rates are in the figure |

![Retrieval of truncated results](https://raw.githubusercontent.com/maro114510/dotfiles/f72f2fba171d9e93b3b65b2ee4afb96ae7e38a98/docs/assets/token-cost/fig11_retrieval.png)

## OpenCode tool-output cap

The shared OpenCode config sets `tool_output.max_bytes` in `dot_config/opencode/opencode.jsonc` to 15000, down from the default of 51200.
`max_lines` stays at its default of 2000.
A result above the cap stays fully recoverable from OpenCode's tool-output file, and retention is unchanged.

### Unit

- The cap counts bytes of UTF-8, not characters.
- A cap of 15000 bytes is about 5000 Japanese characters.

### Baseline

The data are local logs from 2026-11-03 to 2026-11-26, one user on one machine.

| Measure | Value |
|---|---|
| Fetch rate after a spill at Claude Code's own Bash cap of 30000 bytes | 35.3%, 208 of 589, 95% interval 31.6% to 39.3% |
| Fetch rate after a spill in the OpenCode 2.x shell | 30.0%, 15 of 50, 95% interval 19.1% to 43.8% |
| Net saving at 15000 bytes, as a share of 4,420 USD of Claude Code Bash cost | 3.1% low, 2.1% middle, 1.4% high |
| Simulated net saving on the OpenCode route | About 79 USD, 2.8%, in the middle scenario, with 114 USD low and 57 USD high |

- The saving on the OpenCode route assumes that its shell behaves like Claude Code's Bash tool. It is a simulation and was not measured.
- No data exist for a lower OpenCode cap, and the fetch rate was observed only at 30000 bytes.
- A lower cap than 15000, such as 10000, waits until the fetch rate at 15000 is observed.

### Decision rules

- A global setting cannot be split into arms, so the effect is judged by comparing rates before and after over a window.
- The window is 14 days or until at least 351 new truncations exist, whichever is later.

| Indicator | Reverts when |
|---|---|
| Fetch rate of truncated results | The upper 95% bound reaches 75% |
| Realized net saving per new truncation | The lower 95% bound is at or below zero |
| Re-issue rate of a similar command within 3 steps | It exceeds its level before the change by 5 points |
| Error rate within 3 steps | It rises by 5 points |

### Revert

Meeting any one condition above reverts the cap.
Reverting means setting `tool_output.max_bytes` in `dot_config/opencode/opencode.jsonc` back to 51200, then applying.

## Fixed prefix

The first request of a session carries the system text, tool schemas, instructions, and skill list.

| Harness and thread | Median prefix size, tokens | Share of cost |
|---|---|---|
| DSH, root session | 28.9K | 16.2% |
| OpenCode 1.x, root session | 34.8K | 15.1% |
| Claude Code, root session, October | 29.1K | not reported |
| Claude Code, root session, November | 31.8K | not reported |
| Claude Code, interactive main thread | 51.8K | not reported |
| Claude Code, child | 19.1K | not reported |

The prefix dominates short sessions.

![Fixed prefix](https://raw.githubusercontent.com/maro114510/dotfiles/f72f2fba171d9e93b3b65b2ee4afb96ae7e38a98/docs/assets/token-cost/fig8_prefix.png)

## Other measured facts

| Fact | Value |
|---|---|
| Wall time | Waiting for the user is the largest share everywhere: 46.0% OpenCode 1.x, 53.3% DSH, 54.0% Claude Code in October. Without gaps over 1 hour, 26% to 34% for Claude Code |
| Concentration | Steps above 200K context are 29.0% of steps and 46.3% of cost in OpenCode 1.x. The top 5% of roots hold 41.7%, resampled range 36.7% to 46.9% |
| Reasoning carry | Reasoning goes back into the next request one to one in OpenCode and Claude Code, with a fitted coefficient of 1.02 to 1.10, and is 10% to 12% of read cost. DSH's low figure of 3.2% came from how DSH records reasoning text, which is about half of the real tokens, so it is not a behavioral difference. This corrects a statement in the DSH analysis |
| Child share of cost | 43.1% DSH, 17.2% to 23.0% Claude Code, 10.9% OpenCode 1.x. These reflect different delegation designs and are not comparable |
| OpenCode 1.x delegation | 882 children were created by the built-in review command from nearly empty parents, and only 11.3% were cheaper than doing the work in the parent. 196 Claude children launched by the model were cheaper in 82.1% of cases, which follows from the formula and does not show good use. The exploration agent ran on another provider, so its Claude cost is 0 |
| Output and advisor | Output is 17% to 28% of cost. Claude Code's advisor iterations are missing from the top-level usage field, 572 USD or 13.4% of the main cost before 11-02, and are absent in OpenCode 2.x |
| Outcome proxy | 36.3% of OpenCode 1.x root sessions contain a commit or pull request creation and used 78.3% of cost. Review sessions do not commit, so a missing commit is not waste |

## General or harness-specific

General means the same direction and a similar level in all three harnesses. The evidence column names the section that holds the numbers.

| Finding | Class | Evidence |
|---|---|---|
| The prefix is heavy for short sessions | General | Fixed prefix |
| A few large results carry about 40% of result read cost | General | Large tool results, 37.7% to 46.2% |
| Bash or shell output is the largest carried source | General | Large tool results, 35% to 46% |
| After the cache lifetime passes, nearly every request rebuilds | General | Cache lifetime, 90% to 98% |
| A 1-hour lifetime pays off only for threads that idle past 5 minutes | General | Cache lifetime, net table |
| A child pays off depending on parent context and child steps | General | Follows from the break-even formula |
| A child's output share is higher than its parent's | General | Other measured facts |
| Waiting for the user is the largest share of wall time | General | Other measured facts |
| Reasoning goes back into the next request | General for OpenCode and Claude Code. DSH records it differently | Other measured facts, fitted coefficient 1.02 to 1.10 |
| Prefix size | Specific. 19K to 52K by thread type and setup | Fixed prefix |
| Default cache lifetime | Specific. Differs by harness and by thread type | Cache lifetime |
| Child share of cost | Specific. Depends on delegation design | Other measured facts |
| Fetch rate of truncated results | Specific. Depends on preview size and model | Fetch rate of truncated results |
| Advisor iterations missing from usage | Specific to Claude Code | Other measured facts |

## Claims withdrawn or weakened after review

Do not repeat the first-pass claim in the left column.

| First-pass claim | Status | Reason |
|---|---|---|
| 1-hour lifetime for OpenCode 1.x between plus 703 and minus 1,094 | Replaced | The two ends do not exist. At the published ratio the estimate is about plus 294 |
| Rebuilds are 26.0% of cost | Weakened to 23.5% | The first figure included rebuilds after gaps of 5 minutes or less |
| 98.2% rebuild after gaps over 5 minutes | Weakened to about 94% | The first figure counted from the last tool start. From the previous request start it is 94.1% |
| Truncated reads are re-read 15.47% against 0.644% | Withdrawn | 97.7% of flagged reads were model-chosen windows. Overlapping re-reads are 1.54% against 0.10% and the gap is small after matching file size |
| 13.53% of spilled results are fetched | Weakened | It mixes Claude at 34.6% with another provider at 5.3% |
| Switching Opus steps to Sonnet saves 647 USD | Withdrawn | It is half of the matching steps' cost by identity, and changing model rebuilds the cache, so it cannot be done per step |
| Running exploration on another provider saves 1,414 USD | Withdrawn | It moves usage to another allowance and does not reduce total usage. At Opus prices the children's own tokens are worth 329 to 379 |
| OpenCode's error rate is lower than DSH's | Withdrawn | Definitions differ. With non-zero exit codes it is 3.44% against 4.17% |
| Tool results are 64.84% of read cost | Weakened | That denominator is itemized reads only |
| Two verification samples were approved | Withdrawn | Only two sessions |
| Compaction and result dropping from the DSH analysis | Not supported | See the DSH Issue linked above |

## Limitations and unverified points

| No | Statement | Evidence type |
|---|---|---|
| 1 | The data cover one user on one machine. About five weeks use OpenCode 1.x talking to the provider directly. The later weeks use OpenCode 2.x, which calls the installed Claude Code. Findings about the first configuration may not transfer to the second | Observational local logs |
| 2 | All dollar figures are list-price equivalents that OpenCode or the analysis scripts computed from token counts, not invoices. How a subscription allowance weights cache reads, cache writes, output, and models is not published, so a cost ranking may not match allowance use | Vendor documentation gap |
| 3 | Cache reads are 0.05 times the input price for the two models used, five-minute writes 1.25 times, and one-hour writes 2 times, per the vendor pricing page. The read multiplier differs by model generation | Vendor pricing page |
| 4 | In the 1.x period the five-minute lifetime is inferred from rebuilds after gaps, because the record has one write column with no lifetime split. Rebuild shares range from 7.85% to 25.9% by how a gap is measured | Local logs and inference |
| 5 | In the 2.x period Claude requests are the same API requests as in Claude Code's own logs and were excluded from totals. The one-hour lifetime is observed in those logs and not set by OpenCode | Local logs and vendor documentation |
| 6 | Counterfactual figures are mechanical estimates. They ignore behavior change, quality, and cache loss when the model changes. A one-hour lifetime looks positive for long parent threads and negative for short child threads even at the upper bound | Simulation |
| 7 | Comparison between harnesses is limited. Populations, periods, model mixes, child-session designs, and error definitions differ, so child share, error rate, and fetch rate are not like-for-like. Only distributions such as result size compare reasonably | Inference |
| 8 | Outcome was approximated by commit or pull request presence. There is no pass or fail and no human rework measure, so nothing here shows the quality effect of any change | Proxy metric |
| 9 | Failed, aborted, and auxiliary requests are not fully recorded, so usage is probably undercounted. Work moved to another provider shifts usage to another allowance and does not reduce total usage | Local logs |
| 10 | Automation usage and allowance behavior were not analyzed, so claims about allowance savings are unverified | Missing analysis |

External facts were checked against the vendor pages for [pricing](https://platform.claude.com/docs/en/about-claude/pricing), [prompt caching](https://platform.claude.com/docs/en/build-with-claude/prompt-caching), [Claude Code prompt caching](https://code.claude.com/docs/en/prompt-caching), [Claude Code environment variables](https://code.claude.com/docs/en/env-vars), and [OpenCode configuration](https://opencode.ai/docs/config). The behavior of OpenCode's Claude Code integration and of DSH was read from source and local logs, and was not run to confirm.

## Candidate actions

Unless the Status column says otherwise, none of these is decided. They are ordered by how well the evidence supports them. An action that is built is tracked in its own Issue, one config key each, and linked in the Issue column.

| Order | Candidate | Evidence | Reversal | Issue | Status |
|---|---|---|---|---|---|
| 1 | Keep the 1-hour lifetime for interactive parent threads | Strong. Net positive in three harnesses | Not applicable | None | undecided |
| 2 | Lower OpenCode's tool-output cap | Medium. Mechanism clear, effect extrapolated | One config key | [Lower the OpenCode tool-output cap in the shared OpenCode config](https://github.com/maro114510/dotfiles/issues/449) | applied |
| 3 | Lower the DSH inline cap | Medium. Mechanism clear, effect small | One config key | [Lower the tool-result inline cap in the shared DSH policy](https://github.com/maro114510/dotfiles/issues/446) | undecided |
| 4 | Use a 5-minute lifetime for non-interactive evaluation runs, by prefixing the runner's launch line with `CLAUDE_CODE_PROMPT_CACHE_TTL=5m` | Medium. About 2.85% before 11-02 and 0.92% after. The runner is not in this repository. A global setting would also affect interactive threads, so it must not be global | Remove the prefix | None | undecided |
| 5 | Find out whether OpenCode 2.x child sessions can run at 5 minutes | Weak. At best minus 51 USD at 1 hour. No setting path found | Not applicable | None | undecided |
| 6 | Score implementation and verification agents by outcome | Weak. A measurement proposal, not an optimization | Not applicable | None | undecided |
| 7 | Test a lower reasoning effort on a fixed set of tasks | None yet. Documentation says it keeps the cache for the two current models | Revert the setting | None | undecided |

## Indicators worth adding later

| Order | Indicator | Why |
|---|---|---|
| 1 | Allowance use per unit of work | Weights are unpublished, and exhaustion is the real constraint |
| 2 | Pass or fail per work item and human rework amount | Outcome is only approximated by commits |
| 3 | A change ledger of settings, releases, instruction edits, and presets | Before and after comparisons are confounded |
| 4 | Net benefit of the 1-hour lifetime by thread type, with the 5-minute and 1-hour write split | Short child threads may not repay the premium |
| 5 | Wall time and human interruptions from request to first passing result | Human waiting is unmeasured |
| 6 | Whether a carried result was used by a later step | Carry cost is waste only if the result goes unused |
| 7 | Delegation quality such as sibling overlap and use of the returned result | The break-even formula ignores quality |
| 8 | Reasoning and visible output split, and effort setting | Output is up to 28% of cost with no breakdown |
| 9 | A sensitivity table for the read weight at 0, 0.025, 0.05, and 0.1 | Rankings depend on it |

## Not included

- Any setting change other than the OpenCode tool-output cap recorded above, including cache lifetime, other output caps, and models.
- Compaction, result dropping, and Opus to Sonnet routing, which the corrected analysis does not support.
- A script that recomputes the indicators from raw logs, and allowance measurement, which need a separate decision.
