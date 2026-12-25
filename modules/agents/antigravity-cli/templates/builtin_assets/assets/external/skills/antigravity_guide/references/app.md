# Antigravity App (Antigravity 2.0) Reference

The Antigravity App (previously Antigravity 2.0) is a desktop Electron
application that can launch and monitor agents on your machine. It provides a
unified platform to orchestrate agent activities independently of an IDE.

## 1. Unified Interface Surfaces

### Left-hand Sidebar

-   **New Conversation**: Start a new chat session with the agent.
-   **Projects**: Manage and switch between different workspaces or
    repositories.
-   **Scheduled Tasks**: Define, monitor, and run recurring background tasks
    (cron) and one-time delayed timers.
-   **Plugins** (labeled **Customizations** in earlier 2.x sidebar layouts):
    Open the **Marketplace** and **Installed** tabs. On the **Installed** tab,
    manage **Plugins**, **Skills & Rules**, **Custom Agents**, and **MCP
    Servers** (in the **Knowledge Work** layout, **Installed** hides **Skills &
    Rules**, **Custom Agents**, and **MCP Servers**, and the **Plugins** header
    hides **Add > Add MCP server**—switch **Settings > General > Interface
    Layout** to **Software Engineering** to add, view, or authenticate custom
    MCP servers). To add a custom remote HTTPS MCP server from the UI where
    available, click **Add** > **Add MCP server** > **`+ Custom`** in the
    **Plugins** header; for `stdio` servers (or when **`+ Custom`** is
    unavailable), use **Copy Config File Path** in the **MCP Servers** section
    header to edit `mcp_config.json` directly.
    Newly created local plugins that are enabled by
    default and need no setup are picked up by the agent on the next turn;
    however, plugins that start disabled or require UI setup (such as
    secret/variable configuration or a sidecar that declares arguments or
    permissions) — as well as remote MCP servers added directly to
    `mcp_config.json` that need sign-in — may require a UI refresh (where
    available) or desktop app restart if they do not yet appear in the UI or a
    `customization://<dir>` link shows "No plugin found".
-   **Settings**: Configure application preferences, model selection, and
    permissions.

### Chat Canvas

The main panel for direct agent interaction, planning, and task execution.

-   **Slash Commands**: Type `/` to invoke built-in workflows. Slash commands
    trigger specialized agent behaviors or launch dedicated subagents. Each
    slash command has a description in the menu.
-   **@ Mentions**: Type `@` to open the mention menu and attach context
    directly to your message. Supported categories include files and folders,
    previous conversations, terminal sessions, rules, and MCP servers/tools.
-   **Media Uploads**: Drag-and-drop or paste images and files into the chat
    canvas to share them with the agent. Uploaded media is included as context
    for the current message.

## 2. Agent Settings & Permissions

The **Settings** sidebar provides global and project-level controls for agent
behavior, security, and permissions.

### Global Settings

These settings apply across all projects and conversations:

-   **Model Selection**: Choose the active reasoning model (such as
    Gemini Neon, Gemini Helium, Gemini Carbon, Gemini Hydrogen, Orchestrator, or
    partner models) and thinking level; fetch
    `https://antigravity.google/docs/models.md` and
    `https://antigravity.google/api/releases.json` for the latest models and
    plan availability.
-   **Tool Execution Policy**: Controls whether terminal commands require
    approval before running (`always-proceed`, `request-review`, `strict`,
    `proceed-in-sandbox`).
-   **Terminal Sandbox**: Run agent commands inside a restricted sandbox
    environment for added security.
-   **Non-Workspace File Access**: Controls whether the agent can read or write
    files outside the current workspace root (`allow`, `ask`, `deny`).
-   **Internet Access Policy**: Controls whether the agent can make network
    requests (`allow`, `ask`, `deny`).
-   **Permission Grants**: Define global allow/deny rules for specific files,
    commands, and URLs.
-   **Command Allowlist / Denylist**: Specify terminal commands that are always
    permitted or always blocked.
-   **Browser Allowlist**: Restrict which domains the agent's browser tools can
    navigate to.
-   **Notifications**: Enable system notifications on task completion.
-   **Appearance**: Theme mode and conversation width.
-   **Models & Usage**: View your active plan and quota in **Settings > Models &
    Usage** or **View Usage** in the model selector. Personal Google AI plans
    and Google Workspace **Team** plans (**Team Standard** and **Team Premium**)
    show live per-user 5-hour and weekly quota limits (alongside a pay-as-you-go
    card for third-party models on Team plans), whereas **Workspace
    Pay-As-You-Go** accounts show an informational pay-as-you-go AI credits
    summary (consumer Google One credits and upgrades do not apply to Workspace
    accounts). See [plans-and-billing.md](plans-and-billing.md) for Workspace,
    Team, and PAYG sign-in, quota, and billing details.
-   **App Settings**: Keep computer awake, run in background, and auto-check
    for updates.

### Project-Level Settings

Each project can override a subset of global settings. Project-level settings
take priority over their global counterparts when a project is active:

-   **File Access Policy**: Override the non-workspace file access policy for
    this project.
-   **Internet Access Policy**: Override the internet access policy for this
    project.
-   **Sandbox Mode**: Enable or disable terminal sandboxing per project.
-   **Auto-Execution Policy**: Override the tool execution policy for this
    project.
-   **Permission Grants**: Define project-scoped permission grants that apply
    only within the project's workspace.

## 3. Further Reading

For sign-in, plan tiers, Google Workspace, Team (Gemini for business),
Pay-As-You-Go, quota, and billing, see
[plans-and-billing.md](plans-and-billing.md). For all other questions, check the live documentation via
`https://antigravity.google/api/learning-index.json` (doc catalog),
`https://antigravity.google/api/releases.json` (latest releases and models), or
`https://antigravity.google/llms.txt` (full index; append `.md` to any docs URL
to fetch its Markdown version).
