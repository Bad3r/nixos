# Review guidance

This is one person's NixOS configuration, and nothing outside this repository
consumes it.

Mark a finding `important` only when something the repository shows can trigger
it: a value a host sets or inherits from a default or a shared module, a
documented command, workflow or setup, even one no host uses yet, an ordinary
switch, boot, login or launch, or everyday use of a program the change installs
or configures. Name that trigger in the finding. When the trigger is a value
that no host sets or inherits and no doc describes, a mistyped or unusual
argument, or a sequence of steps that is neither documented nor everyday use,
report the finding as a `nit`.

A documented setup or everyday use makes a finding `important` only when a
feature stops working or data is lost. A wrong message, an awkward default or a
stale comment stays a `nit`.

Two kinds of finding stay `important` however unlikely the trigger is:

- A guard that can be bypassed or fail open: network isolation, sandboxing,
  command approval, secrets or access control.
- An interrupted or failed step that leaves state behind which breaks later
  runs until someone repairs it by hand.

Report as a `nit` when a change adds more than 15 lines of another language
inside a Nix string, except where `AGENTS.md` lets it stay inline. In a change
that only moves such code to its own file, mark a bug that was already there as
pre-existing.

Before you finish, check what the change relies on against the rest of the
repository. For each path, service, domain, option or setting that it adds or
depends on, search for other modules, docs and comments that mention the same
thing. Report a finding when they contradict the change, and quote the file and
line that does. Do not report a mismatch that you cannot point to.
