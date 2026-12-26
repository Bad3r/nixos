### Type

deps

### Scope

example

### Summary

Unhyphenated prerelease targets such as `1.0.0rc1` stay pending because the tag filter skips them, so `parse_issue_body` warns the author.

### Unblock condition

Unblocked when `1.0.0rc1` (or newer) ships.

### Upstream pull requests

none

### Upstream issues

none

### Upstream releases and channels

blocker https://github.com/example/proj/releases - target >= 1.0.0rc1
related https://github.com/example/proj/tags - target >= 1.0.0rc1

### Local workaround / affected code

modules/example.nix

### Exit criteria

- [ ] 1.0.0rc1 release published

### Validation

### Notes

### Confirmations

- [x] placeholder
