# Songbird runbook: LiteRT-LM

- [songbird-litert-lm.md](songbird-litert-lm.md)

## Install the model

Precondition: the running generation has the `litert-lm` units, and disk A has 20 GB free.

1. Download and verify the model, which takes as long as a 17 GB transfer:

   ```sh
   sudo systemctl start litert-lm-model
   ```

   To use a copy that is already on disk, place it first.
   The same command then only verifies it, or discards a copy that does not match and downloads the model:

   ```sh
   sudo install -o litert-lm -g litert-lm -m 0644 <file> /var/cache/litert-lm/models/gemma-4-26b-a4b/model.litertlm.part
   ```

2. When the unit reports a SHA-256 mismatch, delete `model.litertlm.part` in that directory and repeat step 1.

Verification: `/var/cache/litert-lm/models/gemma-4-26b-a4b/model.litertlm` exists.

## Use pi with the local model

Precondition: [Install the model](#install-the-model) passes its verification, and the project is under version control, since pi runs commands and edits files without asking.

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
