# Changelog of `hindsight`

## [1.2.0] - 2027-01-02

- ⚠ Needs a den newer than v0.5.0. Update den first with `den update`.
- After `/hindsight ` the popup shows `refresh` and `refresh all`, with what each does.

## [1.1.0] - 2026-12-30

- ⚠ Needs a den with messages in `before_turn` ([ADR 0024](https://github.com/saifymatteo/den/blob/main/docs/adr/0024-stable-system-prompt.md)). An older den gives the model no memory. Update den first with `den update`.
- The guide, the recalled memory and the reminder are now messages in the conversation, at the turn where they are new. Before, they were in the system prompt, and each change of them cost the prompt cache. `/context` shows them in their place.
- After `/tree` to a point before the memory, the next prompt recalls again.
- A session that goes on counts `pageRefreshEveryTurns` from its first new prompt.

## [1.0.0] - 2026-12-30

- The first version in the collection `den-extensions`. It works like the one that was built into den, with the same options and keys.
