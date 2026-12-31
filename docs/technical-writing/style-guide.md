# Documentation style guide

Rules for every hand-written Markdown page in this repository.
The reader is a person with a task in hand first, and an agent looking up a fact second.
When a rule here conflicts with another page in this folder, the rule here wins.

## The value test

A sentence stays only when the reader cannot get its content from the code, the tree, or one command.
A fact the code states clearly is never restated; the page names the file when the reader must open it.
Current state is the usual offender: which apps a host enables, which hosts turn a feature on, which groups a profile assigns, which tools a catalog switches on.
Each is one file away, and a page that lists it is wrong the first time the code changes, with no check to catch it.
A rule that a check enforces is documented by naming the check, not by repeating the rule.
A fact another page states is never restated either; one page owns it and the rest link there.
Ownership follows scope: the fact lives on the page whose subject it belongs to.
Two copies drift, and the reader who finds the stale one has no way to tell which is stale.

## Content that never appears

- History: no ISO dates, no narrative of how something changed, no comparison with an earlier state.
  Git history owns it.
- Plans versus reality: only the current truth.
  A value that differs from what was once planned is stated once, without the comparison.
- Status: no markers of completion or progress, no phase tracking, no task lists or item trackers, no counts that drift.
  Issues and pull requests own status.
- Values the code holds: no UUIDs, option values, port numbers, or file-to-option tables.
- Firmware and driver versions: they change with every flash or update.
- Meta commentary: nothing about the page itself, its author, its review, or how a fact was found.
- Filler: hedges, transitions, and reassurance.

The machine-checked phrase list is [banned-phrases.txt](banned-phrases.txt).
A phrase on that list is a symptom; rewording around it while keeping the transient content is still a violation.

### No meta-commentary

A sentence about the material rather than about the subject is meta-commentary.
No check catches it, it drifts as the tree around it moves, and the reader gains nothing from it.
Three shapes, with the wording each takes:

- Completeness narration, giving a reason for content instead of a fact: `Listed for completeness`, `kept here for reference`.
- Doc-set structure, describing where content sits: `there is no dedicated section for them`, `the groupings below are this report's`, `the only copy of this list`.
- Cross-subject contrast, which restates code-readable state on both sides: `enabled on songbird but not the laptop`, `unlike the other hosts`.

A page writing about itself is the fourth shape, and it is left without a wording list on purpose.
Every listed wording teaches the substitution that clears it: `Commands on this page carry` rewritten to `Commands here carry` passes the phrase list with the subject unchanged.
The test is the subject, not the vocabulary.
A sentence whose subject is the page, the section, or the documentation set is rebuilt around the tool, the host, or the reader's task, which is what the fact belongs to.
A page opens on its subject, never on a sentence about the page.
A pointer to another page is a plain link, never a sentence about where the fact lives.
Contrast between subjects is deleted whole, never trimmed to its positive half.
`enabled on songbird` restates `modules/hosts/songbird/apps-enable.nix` exactly as `but not the laptop` restates the laptop's host file, so the shorter sentence is the same violation with one subject instead of two.
The page names the file the reader opens.

## Rationale

A why is one clause attached to the fact it explains, at most one sentence.
Longer rationale belongs in the commit body, in the code comment at the option, or in the external source the page links.

## Shape

- One page, one scope.
  Split a page instead of growing it.
  A split sends each section to the one page that owns its scope, and deletes what a linked page already carries.
  Moving a duplicate into a new file keeps the duplicate and adds a page to maintain.
- A page has at most 150 lines, counted on the file.
- Headings go two levels below the title: `##` and `###`.
- No sections named `Status`, `Decisions`, `Open Items`, `Notes`, or `Tasks`.
- A table cell is one short phrase of about 40 characters.
  A sentence in a cell means the content is a list.
- A list item is one or two sentences.
- A paragraph is at most four sentences.
- A command is a fenced block the reader can paste, with the working directory and privilege on the lead line when they matter.
- Commands stay inline; a procedure is never shortened by moving its steps into a script the reader has to open.
- External sources get one link line per page; nothing is quoted from them.

## Prose

- One sentence per line in the source.
  The formatter keeps line breaks, so a diff shows the sentence that changed.
- Present tense for facts, imperative mood for steps.
- No first person; name the code, the host, or the reader.
- ASCII only; no em or en dashes.
- A sentence carries one idea and stays under about 25 words.
- Identifiers that may appear: PCI and USB ids and addresses, drive serial numbers, kernel driver and module names, disk labels, mount points, hostnames.
- Every relative link resolves, and every backticked repository path exists.
  A path in another repository is a link to that repository, not a backticked span, which the hook resolves against this tree.

## Host pages

Each host has four pages under `docs/hosts/<host>/`.
They are named `<host>-hardware.md`, `<host>-configuration.md`, `<host>-runbook.md`, and `<host>-troubleshooting.md`.
A runbook or troubleshooting page that outgrows the cap splits by topic into `<host>-runbook-<topic>.md` or `<host>-troubleshooting-<topic>.md`.
A topic whose host facts fit none of the four, such as measured performance, adds a `<host>-<topic>.md` overview beside its splits.

### Hardware

Parts: one table row per part with product and model number.
Storage: one row per disk with a letter, device, slot or bus address, serial, and role.
Devices: one row per enumerated device with id, address, and driver.
Constraints: facts that limit operation, such as slots that must stay empty, cooling requirements, firmware settings that must hold, and unstable device naming.
Sources: one link to the external hardware record.

### Configuration

One line per deviation from the hosts-common baseline, grouped by domain: boot and kernel, GPU, storage, network, services, policy.
Each line names the effect and its why-clause; the file that carries it is a link.
Nothing the baseline already provides is listed.

### Runbook

One procedure per `##` section, written for the reader who runs it.
Each procedure opens with a precondition line, gives numbered steps with commands inline, and closes with a verification line.
A procedure written before its first run reads exactly like one that has run.

### Troubleshooting

One `##` section per known failure, named by the symptom the reader sees.
Each section gives the cause in one sentence, the diagnostic command, and the fix.

### Topic overview

It opens on the subject in one sentence, then links the topic's runbook and troubleshooting splits.
Its sections cover what the topic does on this host's hardware: how it works, measured numbers, uses, and limits.
A measurement names the workload and the engine it ran on; procedures and failures stay in the splits.

## Enforcement

The pre-commit hook `docs-style` in `modules/meta/hooks/_docs-style.sh` runs on every staged Markdown file.
It is pinned to the pre-commit stage, so the `--hook-stage manual` sweep skips it and an older page comes under the rules when it is next edited.
A change that has to edit such a page brings it into compliance as part of that change, rather than dropping the edit or moving the content to a page that passes.
It fails on more than 150 lines, on a banned phrase outside code, and on a link or backticked repository path that does not resolve.
A target resolves only when git tracks it, so a new page is staged before the page that links to it.
Exempt paths: `docs/drafts/`, the root `README.md` (the GitHub landing page), any `CLAUDE.md` or `AGENTS.md`, `modules/agents/antigravity-cli/templates/`, and `tests/`.
`docs/index.md` is a table of contents that grows with every page, so only the line cap skips it; its phrases and links are still checked.
A phrase this list matches in a technical sense rather than a meta sense is committed with `SKIP=docs-style`, never `--no-verify`, which turns off every other pre-commit hook with it.
The hook's behavior is pinned by `tests/docs-style/run.sh`, which runs as the `script-tests-docs-style` flake check.
Run it by hand on chosen files from the repository root:

```sh
nix develop -c pre-commit run docs-style --files docs/technical-writing/style-guide.md
```

A page that fails the cap is split, not compressed into longer lines.

The `rumdl` hook checks Markdown syntax on commit and in the manual sweep; its rules and exempt paths live in `.rumdl.toml`.
