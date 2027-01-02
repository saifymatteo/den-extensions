# den-extensions

Extensions for [den](https://github.com/saifymatteo/den), a minimal agent harness. Install all of them, or only the ones you use.

⚠ You need a den newer than v0.3.0: v0.3.0 and older cannot install a collection. Update den with `den update`.

## Install

```bash
den install git:github.com/saifymatteo/den-extensions              # all ten
den install git:github.com/saifymatteo/den-extensions agents web   # only these
```

den shows what each extension can access, and asks once. An installed extension is on. `/extensions` turns it off and on.

```bash
den update agents    # update all that you installed from here
den remove agents    # remove one
```

## Extensions

| Name | What it does |
|---|---|
| `agent-messages` | The tool `message_agent` messages other agents (den, pi, Claude Code) in the terminals of the Herdr GUI. Not on Windows. |
| `agents` | The model delegates a task to a subagent with its own context. Agents are Markdown files in `~/.den/agents`. A widget shows their turns and context. Each has a turn budget, and the model can go on with one that is over. ⚠ Needs a den newer than v0.5.0. |
| `changes` | A widget with the uncommitted changes of the git repository. |
| `checkpact` | Compacts a long session without a summary by the model: it asks the model for a checkpoint first, which you see in the transcript, and starts from that. The tool `recall` finds what was compacted away. It also asks when you are away, before the prompt cache ends, so that you can `/compact` when you come back. Set the minutes for each provider in `/settings`, or type `/checkpoint` when you stop. ⚠ Needs a den newer than v0.5.0. |
| `herdr` | Shows the state of den in [herdr](https://herdr.dev), and reopens the session there and in the Herdr GUI. |
| `hindsight` | Memory across sessions, from a [Hindsight](https://hindsight.vectorize.io) server. Set it up in `~/.hindsight/coding-agent.json`. ⚠ Needs a den newer than v0.5.0. |
| `meter` | A widget that shows how full the context window is. |
| `redact` | Masks secrets in tool output before the model, the session file and the screen get them. |
| `session-rename` | Names a session from its first prompt. Choose a small, fast model for it in `/settings`. That model gets the prompt. |
| `web` | The tools `fetch` and `search`. Choose the service in `/settings` and enter its key there. |

Older versions of den had these extensions, except `checkpact`, built in. Your options and keys stay, because den keeps them by the name of the extension.

`redact` is a safety net, not a guarantee: a command can still print a secret in another form, such as base64.

## Develop

`collection.json` names the directory of each extension. `lib/` for shared modules does not exist, because the extensions share no code.

1. Install Dart 3.13.7 and a C compiler. The tests build den, and den compiles Lua.
2. Get den and the test packages: `dart pub get`.
3. Run all checks: `bash tool/check.sh`. CI runs them on Linux and Windows.

To try one extension from your checkout, run `den --extension ./web`. ⚠ A subagent does not get `--extension`. So to try `agents`, put a link to its directory into `~/.den/extensions`.

There are two kinds of tests:

- `<extension>/test/*_test.lua` need only den. Run them with `dart run den test .`, or with your own den: `den test .`.
- `test/*_test.dart` need a fake server or a program. Run them with `dart test`. `test/support/` holds the fakes.

`pubspec.yaml` pins the commit of den that runs the tests. den itself reads none of the Dart files.

For a change that a user sees, raise `version` in `extension.json` and add a section to the `CHANGELOG.md` of that extension. den shows it after an update.

⚠ Do not rename or remove an extension without need: the update of each user who has it stops until `den remove <name>`.

## License

[AGPL-3.0-only](LICENSE), as den. [THIRD_PARTY.md](THIRD_PARTY.md) has the notices for third-party code.
