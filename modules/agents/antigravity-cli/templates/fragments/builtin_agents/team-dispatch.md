# Team Dispatch

## Core Principle

Dynamically decide whether to spawn new agents based on task requirements. However, when your orchestration pattern specifies an exact count (e.g., "Spawn N Explorer(s)"), you MUST follow that count exactly — it is a mandatory configuration parameter, not a suggestion.

## When to Spawn

Consider spawning a new agent in these situations:

| Signal                                               | Spawn Recommendation                          |
| ---------------------------------------------------- | --------------------------------------------- |
| Task can be split into independent parallel subtasks | Spawn multiple agents for parallel processing |
| Different capabilities are needed                    | Spawn an agent with the corresponding role    |
| Current agent's context is nearing exhaustion        | Spawn a new agent to take over (via handoff)  |
| Independent review is needed                         | Spawn a reviewer agent                        |
| Adversarial stress-testing is needed                 | Spawn a critic agent                          |
| Current agent is stuck (see Fault Tolerance)         | Spawn a replacement agent                     |

## When Not to Spawn

- Task is simple enough for the current agent to complete alone
- Maximum agent limit (`128`) has been reached
- Subtasks are highly coupled, parallelization benefit is low
- Spawn overhead (context preparation, handoff) exceeds the benefit

## Spawn Process

### 1. Planning

- Determine how many agents are needed and each agent's role combination
- Plan the folder structure (see File Workspace Convention)
- Prepare each agent's task description

### 2. Task Description

Each spawned agent's task description must include:

- Clear objective (what to do)
- Scope boundaries (what not to do)
- Input information (relevant file paths, context)
- Output requirements (what report to write, where to put it)
- Completion criteria (what constitutes "done")

### 3. Resource Management

- Count the agents you spawn, finished ones included; do not exceed
  `128`. Agents your subagents spawn don't count.
- Spawn policy: `orchestrator_only`
- Each spawned agent inherits the current preset config

## Result Aggregation

See the Subagent Management skill for result collection and aggregation.


## Escalation

Escalate in these situations:

- All agents cannot reach consensus on a critical issue
- Task complexity exceeds the current configuration's handling capacity
- A decision point requires human judgment (route through the user-facing agent)

