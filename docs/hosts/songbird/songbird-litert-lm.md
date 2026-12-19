# Songbird LiteRT-LM

LiteRT-LM runs Gemma 4 26B-A4B on the RTX 5080 with a 65,536-token window and serves it to the pi coding agent.

- [songbird-runbook-litert-lm.md](songbird-runbook-litert-lm.md)
- [songbird-local-ai.md](songbird-local-ai.md)

## How the load is split

- Gemma 4 26B-A4B is a mixture-of-experts model: each token uses a few experts, so most expert weights sit idle at any moment.
- The weights of its 30 expert layers total 11.6 GiB, which does not fit beside the desktop and a long conversation in 16 GB of VRAM.
- At load, LiteRT-LM reads the free VRAM, reserves room for the conversation, and fills the rest with expert layers.
- The remaining layers stay in pinned RAM, and the GPU copies each one in just before it needs it, so every computation still runs on the GPU.
- At the full window about 24 layers sit in VRAM and 6 in RAM; a desktop that holds more VRAM at load time pushes more layers to RAM.
- After the first answer it moves a layer back to VRAM if room is left, then keeps the split until it stops.
- It leaves about 500 MiB of VRAM free, so a game or another model started beside it can run out.

## How it runs

- The first request starts the server and an idle period stops it, since LiteRT-LM never unloads a model by itself: [litert-lm.nix](../../../modules/apps/litert-lm.nix).
- The server has no API key and reads local files named in image URLs, so it listens on loopback only.
- It caches one conversation, so two agent sessions at once each make it read the whole history again on every turn.
- The model is not pinned: a daily timer runs `litert-lm import`, which downloads the sections that changed upstream and then swaps the file.
- A running server keeps the previous model until it stops, and a failed download leaves that model in place.
- An update replaces the only copy, so a new file that needs a newer LiteRT-LM fails to load until the package is updated.

## Speeds

Tokens per second with LiteRT-LM 0.21.0 on the TensorRT-RTX backend, speculative decoding on, at the full window.

| Prompt length | Decode | Wait for the first token |
| ------------- | -----: | -----------------------: |
| 28,483 tokens |    229 |                    4.4 s |
| 59,077 tokens |    208 |                   10.2 s |

- A cached conversation skips that wait, because only the new tokens are read.
- The first start after a model or package update compiles the model for the GPU, which takes about a minute.
- Later starts take 7 to 30 seconds, the shorter time when the model file is still cached in RAM.

## Why pi

- pi sends four tools and a short prompt, so a session starts at about 1,400 tokens plus the project's `AGENTS.md`.
- It sends no side requests for titles or memories, which would evict the server's one cached conversation.
- It compacts a session before the window fills, so long tasks continue from a summary.
- It runs shell commands and edits files without asking, so run it only where every change can be undone.

## Limits

- This model file accepts at most 65,536 tokens on the NVIDIA backend, whatever the configuration asks for.
- `pi -p @<file>` pastes the whole file into the prompt, so a large one overflows the window; an `@<file>` typed inside pi only names it.
- Check results that matter: in pi, Gemma searched for a misspelled word as typed, missed the matches for the intended one, and reported success.
- It also ran a shell command in a task whose prompt ruled out the shell.
- LiteRT-LM and any other engine compete for the same VRAM, so run one at a time.

## Sources

- LiteRT-LM documentation: <https://ai.google.dev/edge/litert-lm/overview>
