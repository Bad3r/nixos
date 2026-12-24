# Review guidance

This is one person's NixOS configuration, and nothing outside this repository
consumes it.

Mark a finding `important` only when something the repository shows can trigger
it: a value a host sets or inherits from a default or a shared module, a
documented command or workflow, or an ordinary switch, boot, login or launch.
Name that trigger in the finding. When the trigger is a value no host sets or
inherits, a mistyped or unusual argument, or a sequence of steps that no doc or
module describes, report the finding as a `nit`.

Two kinds of finding stay `important` however unlikely the trigger is:

- A guard that can be bypassed or fail open: network isolation, sandboxing,
  command approval, secrets or access control.
- An interrupted or failed step that leaves state behind which breaks later
  runs until someone repairs it by hand.
