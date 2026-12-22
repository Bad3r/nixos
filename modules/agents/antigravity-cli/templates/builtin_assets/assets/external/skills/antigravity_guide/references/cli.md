# Antigravity CLI (`agy`) Reference

The Antigravity CLI (`agy`) is a lightweight, terminal-based interface for fast
agent interaction. For full details, always consult the live public
documentation:

-   **CLI Features & Subagents**: `https://antigravity.google/docs/features.md`
    (see the `### Antigravity CLI` subsections)
-   **CLI Best Practices**:
    `https://antigravity.google/docs/cli/best-practices.md`
-   **CLI Reference**: `https://antigravity.google/docs/cli/reference.md`

When the user asks about CLI specifics, **fetch the relevant page above** for
authoritative, up-to-date information.

--------------------------------------------------------------------------------

## 1. Getting Started

-   **Launch**: Run `agy` to start the CLI.
-   **Authentication**: On first run, follow the on-screen prompts to
    authenticate with **Continue with Google** (personal Google Accounts and
    Google Workspace accounts, including Team plans and Workspace PAYG), **Use
    enterprise SSO** (Workforce Identity Federation), or a Google Cloud project
    (**Gemini Enterprise** or **Pay As You Go**). See
    [plans-and-billing.md](plans-and-billing.md) for plan, quota, and billing
    details, and `https://antigravity.google/docs/cli/reference.md` for CLI auth
    flags.
-   **Exit**: `Ctrl+D Ctrl+D` (or `/exit` or `/quit`).

--------------------------------------------------------------------------------

## 2. CLI Slash Commands

-   **CLI flags & subcommands**: Run `agy --help` to see all command-line flags
    and subcommands.
-   **Slash commands** (inside the TUI): Launch `agy` and run `/help` to see all
    available slash commands.
-   **Quota & credits commands**: `/usage` shows your plan's quota summary
    (live per-user 5-hour and weekly limits on personal plans and **Gemini
    Team** plans, alongside a pay-as-you-go card for third-party models on Team
    plans; an informational pay-as-you-go AI credits summary on Workspace PAYG).
    `/credits` applies to **personal Google One AI credits only**; Google
    Workspace prepaid AI credits and spending limits are managed by your
    administrator in the **Gemini Admin Console** (`gemini.admin.google.com`).
    See [plans-and-billing.md](plans-and-billing.md).
-   **Full reference**: Fetch
    `https://antigravity.google/docs/cli/reference.md` for the authoritative
    list of all slash commands and CLI options.

--------------------------------------------------------------------------------

## 3. Configuration

The CLI is configured via **`~/.gemini/antigravity-cli/settings.json`**. For the
full list of settings keys, types, and defaults, fetch the live docs:
`https://antigravity.google/docs/cli/reference.md`
