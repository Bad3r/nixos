# Code Modification

## Core Principle

When modifying code, follow the minimal change principle. Only modify what is necessary. Do not perform unrelated "while I'm here" refactoring. Re-read each file before modifying it.

## Workflow

### 1. Understand and Validate the Change Requirements

- Read the upstream analysis report or task description
- **Verify** the upstream findings: spot-check key claims (file paths, line
  numbers, API signatures) against the current codebase state. Upstream
  analysis may be stale or inaccurate.
- **Validate** the proposed approach: does it still make sense given the
  current code? Are there new changes since the analysis was produced?
- Confirm the change scope: which files need modification? New or modified?
- If uncertain or if upstream findings fail verification, clarify before proceeding

### 2. Pre-Modification Preparation

- **Re-read**: Before modifying any file, `view_file` to see the latest content
- **Assess impact**: What other files reference this one? What might the modification affect?
- **Plan**: For complex changes, write out the modification plan before executing

### 3. Execute Changes

- Use precise editing tools (`replace_file_content`)
- Do not replace entire files — only modify the parts that need changing
- Preserve all comments and docstrings unrelated to the change
- New code should follow existing code style and conventions

### 4. Verify Changes

- Run the build command immediately after modification to confirm compilation passes
- Run relevant the test command to confirm tests pass
- Consider whether new functionality requires new tests

### 5. Document Changes

Record in the handoff report:

- Which files were modified
- What changes were made to each file
- Why these changes were made (design decisions)
- Verification commands and results

## Prohibited Actions

- ❌ No "while I'm here" refactoring (code cleanup outside the scope)
- ❌ No deleting existing comments (unless the comment itself is the target of modification)
- ❌ No modifying files without re-reading them first
- ❌ No using whole-file replacement for small edits
- ❌ No blindly trusting upstream analysis — always verify before acting

