# Changelog of `agents`

## [2.0.0] - 2026-12-30

- ⚠ `agents` no longer reads the agents of pi. Copy the files of `~/.pi/agent/agents` to `~/.den/agents`.
- ⚠ The names in `tools` are those of den. Write `bash` in place of `grep`, `find` and `ls`: an agent does not get a tool that den does not know.
- The sessions of subagents are now in `~/.den/sessions/agents`, so `~/.den/agents` has only your agent files. Move or delete the old `~/.den/agents/sessions`.

## [1.0.0] - 2026-12-30

- The first version in the collection `den-extensions`. It works like the one that was built into den, with the same options and keys.
