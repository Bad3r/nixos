# Songbird runbook: LiteRT-LM

- [songbird-litert-lm.md](songbird-litert-lm.md)

## Install or update the model

Precondition: the running generation has the `litert-lm` units, and disk A has 20 GB free.

A timer does this once a day, within an hour of midnight or of the next boot when the machine was off.
Run it by hand for the first download or to skip the wait.

1. Download the latest model, or the parts that changed since the last download:

   ```sh
   sudo systemctl start litert-lm-update
   ```

   An interrupted download starts over, and a failed one retries after 15 minutes.

2. Show the result:

   ```sh
   journalctl -u litert-lm-update -n 20
   ```

3. Stop the server if it is running, since it keeps the previous model until it stops:

   ```sh
   sudo systemctl stop litert-lm
   ```

Verification: the log ends with `Successfully imported`, `Successfully updated`, or `already up to date`.

If the new model does not load, compare its `Min Runtime Version` with `litert-lm --version`, and update the `litert-lm` package when it is older:

```sh
litert-lm describe /var/cache/litert-lm/models/gemma-4-26b-a4b/model.litertlm
```

## Use pi with the local model

Precondition: [Install or update the model](#install-or-update-the-model) passes its verification, and the project is under version control, since pi runs commands and edits files without asking.

1. Start pi in the project directory:

   ```sh
   pi
   ```

2. The first message after an idle period waits while the model loads.

3. Check that the footer names `gemma-4-26b-a4b`, since pi can also use hosted models when their API keys are in the environment.

   The default is set in `~/.pi/agent/settings.json`, which Home Manager creates once and pi then owns.

4. Start a new session for a new task, which keeps the history short.

Verification: `pi -p 'Reply with the word ready'` prints `ready`.

## Check the server

Precondition: none.

1. Show the units and the log:

   ```sh
   systemctl status litert-lm-proxy.socket litert-lm
   journalctl -u litert-lm -b
   ```

2. Show how the model is split between VRAM and RAM:

   ```sh
   journalctl -u litert-lm -b -g 'placement'
   ```

3. Count how often the server had to read a conversation from the start:

   ```sh
   journalctl -u litert-lm -b -g 'Conversation cache miss'
   ```

Verification: the socket is `active (listening)`; `litert-lm` is inactive until a request arrives.

## Free the GPU from LiteRT-LM

Precondition: no pi session is waiting for an answer.

1. Stop the server, which the next request starts again:

   ```sh
   sudo systemctl stop litert-lm
   ```

Verification: `nvidia-smi --query-compute-apps=process_name,used_memory --format=csv` lists no `python` process.
