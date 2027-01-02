# Changelog of `agents`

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
