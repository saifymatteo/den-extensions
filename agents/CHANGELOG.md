# Changelog of `agents`

## [3.1.0] - 2027-01-02

- ⚠ Needs a den newer than v0.5.0. Update den first with `den update`.
- `/settings` shows a checklist of the extensions in subagents: `[x]` is on, and Enter turns one on or off. Before, you typed the names. den keeps your old choice.

## [3.0.0] - 2027-01-02

- The widget shows the turn and the context of each subagent, such as `turn 12/50 · 34k`. The context turns orange from 50 % and red from 70 %. `/agents` still shows the tasks.
- Each subagent has a budget of 50 turns. Then it must write its report. den blocks its tools 5 turns later, and stops it after 5 more.
- Change the budget for all agents in `/settings`, or for one with `/agents turns <agent> <number>`. That command writes `maxTurns` into the agent file.
- At 80 % of the budget, the model sees the last steps of the subagent and can extend the budget, up to three times its size.
- den stops a subagent after 10 minutes without activity. A `bash` command with a longer timeout gets that time. Change the limit in `/settings`.
- When all places are taken, up to 32 more subagents wait in a queue. Before, den refused them.
- Each report starts with `done`, `question` or `blocked`. You see that word in its title.
- The model can resume a subagent that ended, for example to answer its question. The subagent keeps its context, also after a restart of den.
- The model can choose the directory of a subagent, such as a git worktree.
- `/agents stop all` stops all subagents. den tells the model about each one that you stop.
- `/new`, `/resume` and `/fork` stop the subagents of the session that you leave. Before, they went on and their reports were lost.
- Turn extensions such as `hindsight` off in subagents with the option "Extensions off in subagents".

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
