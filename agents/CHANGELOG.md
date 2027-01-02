# Changelog of `agents`

## [3.0.0] - 2027-01-02

- A subagent has a turn budget: 50, or what you set in `/settings`. At its end the subagent must write its report. 5 turns later no tool works, and after 5 more den stops it. `maxTurns` in an agent file wins, and `/agents turns <agent> <number>` writes it there.
- den stops a subagent that does nothing for 10 minutes. A `bash` command with a longer timeout gets that time. `/settings` changes the limit.
- `/new`, `/resume` and `/fork` stop the subagents of the session that you leave. Before, they went on, but nobody got their reports.
- At 80 % of the budget the model gets a notice with what the subagent did last. It can extend the budget, up to three times its size.
- The widget shows the turn and the context of each subagent, such as `turn 12/50 · 34k`. The context turns orange from 50 % and red from 70 %. The tasks no longer stand there: `/agents` shows them.
- More subagents than may run at once wait in a queue, at most 32. Before, den refused them.
- A report starts with `done`, `question` or `blocked`, and its title shows that word.
- The model can go on with a subagent that is over, such as to answer its question. The subagent keeps its context. This also works after `/reload` and a restart.
- The model can choose the directory where a subagent works, such as a git worktree.
- `/agents stop all` stops all subagents. When you stop one, or `/reload` ends it, the model learns that no report will come.
- The option "Extensions off in subagents" keeps extensions such as `hindsight` out of them.

## [2.1.0] - 2027-01-02

- ⚠ Needs a den newer than v0.5.0. Update den first with `den update`.
- `/agents` opens a list of the runs and of your agents. Enter shows the report of a run, or its task while it goes on. Ctrl+X stops it. The list stays open and shows what changes.
- After `/agents stop ` the popup shows the runs that go on, with their tasks.
- `/resume` shows each subagent under the session that started it. Those that ran before this version do not show.
- A subagent gets its task first and the instructions of its agent file after it, so the first line of its session says what it did.

## [2.0.0] - 2026-12-30

- ⚠ `agents` no longer reads the agents of pi. Copy the files of `~/.pi/agent/agents` to `~/.den/agents`.
- ⚠ The names in `tools` are those of den. Write `bash` in place of `grep`, `find` and `ls`: an agent does not get a tool that den does not know.
- The sessions of subagents are now in `~/.den/sessions/agents`, so `~/.den/agents` has only your agent files. Move or delete the old `~/.den/agents/sessions`.

## [1.0.0] - 2026-12-30

- The first version in the collection `den-extensions`. It works like the one that was built into den, with the same options and keys.
