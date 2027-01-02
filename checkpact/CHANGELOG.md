# Changelog of `checkpact`

## [1.3.0] - 2027-01-02

- ⚠ Needs a den newer than v0.5.0. Update den first with `den update`.
- `/settings` shows a row with the minutes for each of your providers, so you see which one has none. Before, you typed `claude-code=50, openai=25`. For a router, add a name with the start of a model, such as `router/gpt`. den keeps your old minutes.

## [1.2.1] - 2027-01-02

- The summary is shorter after a checkpoint: it lists only the steps and errors that came after it. The tool `recall` still finds the earlier ones.
- The texts that ask the model for a checkpoint are shorter. The tool `checkpoint` no longer tells the model to go on with the work after `/checkpoint`.

## [1.2.0] - 2027-01-02

- `/checkpoint` asks the model for a checkpoint at once. Use it when you stop and want to go on another day: `/resume` the session then, and type `/compact` before your next prompt.

## [1.1.0] - 2027-01-02

- When you are away, `checkpact` asks the model once for a checkpoint, while the prompt cache is still warm. Type `/compact` when you come back, before your next prompt: with the checkpoint, only a short context is then sent. It asks from 30,000 tokens.
- The setting `idle_ask` has the minutes for each provider: `claude-code=50, openai=25`. Claude subscriptions keep the cache for an hour, and OpenAI for 30 minutes (GPT-5.6 and later). Add your own providers by their name in `providers.json`. For a router, add the start of a model: `router/gpt=25`. 0 turns it off.
- It needs the new capability `prompt`, to send that request.

## [1.0.0] - 2027-01-01

- The first version. ⚠ It needs a den newer than v0.5.0.
