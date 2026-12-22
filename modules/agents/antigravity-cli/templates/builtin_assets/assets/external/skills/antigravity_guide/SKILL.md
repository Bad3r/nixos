---
name: antigravity-guide
description: >-
  Guide and live docs workflow for Google Antigravity (AGY, `agy` CLI, App,
  IDE, extensions, Python SDK). Activate for questions on Antigravity features,
  models, sign-in, plans, Google Workspace, Gemini for business (Team Standard
  and Team Premium), pay-as-you-go (PAYG), pricing, billing, quotas, AI credits,
  upgrades, releases, or customizations—including short names ("Neon", "Carbon",
  "Hydrogen", "Orchestrator") when asking about models or plans, not unrelated
  products like Neon Postgres.
---

# Google Antigravity (AGY) Guide & Sitemap

Google Antigravity is an AI-first development platform.

## 1. Disambiguating Antigravity Models, Plans & Features

When a user in Antigravity asks about **Neon**, **Carbon**, **Hydrogen**, or
**Orchestrator**—especially alongside upgrading, paying, billing, quotas, rate
limits, AI credits, or model selection—**assume they mean Google Antigravity's
own model** unless they explicitly specify an unrelated product (such as Neon
Postgres or Opera Neon):

-   **Gemini 4 Neon ("Neon")**: Google Antigravity's flagship Gemini reasoning
    model (supports `Low`, `Medium`, `High`, and `Extra` / `xhigh` thinking
    levels). Included on **paid Google AI Pro**, **Google AI Ultra**, **Team
    Standard** and **Team Premium** (Gemini for business), **Workspace
    Pay-As-You-Go**, **Google Cloud Project Pay As You Go**, and **Gemini
    Enterprise** plans (not available on Free, Google AI Plus, standard
    free/promotional Pro trials, or unlicensed Workspace **Antigravity Starter
    Quota**).
-   **Gemini 4 Carbon ("Carbon")**: Frontier Gemini model included on paid
    Google AI Pro, Google AI Ultra, Team Standard, Team Premium, Workspace
    Pay-As-You-Go, Google Cloud Project Pay As You Go, and Gemini Enterprise.
-   **Gemini 4 Hydrogen ("Hydrogen")**: Gemini model available on all plans
    (default on Free, Google AI Plus, standard Pro trials, and unlicensed
    Workspace Antigravity Starter Quota).
-   **Orchestrator**: Pairs a planner model (such as Gemini 4 Neon or Gemini 4
    Carbon) with a faster executor model (such as Gemini 4 Hydrogen).

For Google Workspace, Team (Gemini for business), and Pay-As-You-Go accounts,
read [references/plans-and-billing.md](references/plans-and-billing.md) first
for Workspace operational guardrails. For current model availability, plan
pricing, rollout availability, and upgrade steps, always verify against the
live docs (`https://antigravity.google/docs/models.md`,
`https://antigravity.google/docs/plans.md`,
`https://antigravity.google/docs/workspace.md`,
`https://antigravity.google/docs/pay-as-you-go.md`, and
`https://antigravity.google/docs/faq.md`) before answering.

## 2. Surfaces & Topics Sitemap (Offline Subdocs)

When the user asks about a specific surface or topic, read the corresponding
subdocumentation in the `references/` directory of this skill:

-   **Accounts, Plans, Quota & Billing**:
    [references/plans-and-billing.md](references/plans-and-billing.md)
    -   Covers Personal Google Accounts, Google Workspace, **Team** plans
        (**Team Standard** and **Team Premium**, part of **Gemini for
        business**), Workspace Pay-As-You-Go (PAYG), Google Cloud Project Pay As
        You Go, Gemini Enterprise, sign-in, shared quota, overages, prepaid AI
        credits, third-party model eligibility, and Workspace admin controls.

-   **Antigravity CLI (`agy`)**: [references/cli.md](references/cli.md)
    -   Pointers to the authoritative public CLI docs for slash commands,
        features, settings, and best practices.
-   **Antigravity IDE & Extensions**: [references/ide.md](references/ide.md)
    -   Covers the standalone AI-first IDE (Tab, inline commands, sidebar agent)
        and official IDE extensions (VS Code, JetBrains, Android Studio, Visual
        Studio, Zed, Xcode, Eclipse).
-   **Antigravity App (Antigravity 2.0)**: [references/app.md](references/app.md)
    -   Covers the parallel desktop application, left-hand sidebar, chat canvas,
        and the HTML Auxiliary Pane (Subagents, Background Tasks, Artifacts,
        Files Changed, Terminals).
-   **Antigravity SDK**: [references/sdk.md](references/sdk.md)
    -   Covers the public Python SDK
        (https://github.com/google-antigravity/antigravity-sdk-python) for
        programmatic agent leasing, orchestration APIs, and custom tool
        exposing.

--------------------------------------------------------------------------------

## 3. Smart Hybrid Retrieval: How to Query Live Docs

The offline subdocs provide quick references. For Google Workspace, Team (Gemini
for business), and Pay-As-You-Go sign-in, quota, and billing questions, **read
[references/plans-and-billing.md](references/plans-and-billing.md) first** for
Workspace operational guardrails (do not direct Workspace users to
`one.google.com/ai/credits` or consumer Google One billing; Team plans use
per-user 5-hour and weekly Gemini quotas with organization PAYG overages, while
Workspace PAYG is consumption-only), and still check the live docs on
`antigravity.google` for current pricing, plan availability, and rollout
updates.

Beyond that, **never guess** current models, plan tiers, quotas, AI credits,
billing/upgrade steps, release versions, or features not covered here. Always
look up the live documentation on `antigravity.google`:

-   **If you can fetch URLs directly**:
    1.  **Browse the doc catalog (JSON)**: Fetch
        `https://antigravity.google/api/learning-index.json` (compact JSON
        index of every published doc with title, description, sidebar section,
        and `.md` URL) or `https://antigravity.google/llms.txt`.
    2.  **Check latest releases & models (JSON)**: Fetch
        `https://antigravity.google/api/releases.json` (compact JSON of the
        latest version per product—App, CLI, IDE, IDE extensions, SDK, and
        models—much smaller than `/docs/changelog.md`).
    3.  **Read any doc as Markdown**: Every docs page has a raw Markdown mirror
        at the same URL with `.md` appended (much smaller than HTML). Always
        fetch the `.md` URL for docs pages.
-   **If you only have `search_web`** (or do not know the exact doc slug): Call
    `search_web` scoped with `domain: "antigravity.google"` (for example,
    `query: "Gemini 4 Neon plan upgrade"`, `domain: "antigravity.google"`).

### Models, Plans, Upgrades & Machine-Readable APIs

-   **Doc Catalog (JSON)**: `https://antigravity.google/api/learning-index.json`
-   **Latest Releases (JSON)**: `https://antigravity.google/api/releases.json`
-   **Models & Thinking Levels**: `https://antigravity.google/docs/models.md`
    (Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen, Orchestrator, effort
    levels, plan availability, BYOK)
-   **Plans, Quotas, AI Credits & Upgrades**:
    `https://antigravity.google/docs/plans.md` (Free, Google AI Plus, Google AI
    Pro paid vs. trial, Google AI Ultra, overage AI credits)
-   **Google Workspace Accounts**:
    `https://antigravity.google/docs/workspace.md`
-   **Pay As You Go (Google Cloud Project)**:
    `https://antigravity.google/docs/pay-as-you-go.md`
-   **FAQ (Upgrades, Billing, Eligibility)**:
    `https://antigravity.google/docs/faq.md`
-   **Gemini Enterprise**:
    `https://antigravity.google/docs/enterprise.md`

### Core Feature Sitemap

<!-- LINT.IfChange(sitemap) -->

-   **Index of all pages**: `https://antigravity.google/llms.txt` (lists every
    docs page; append `.md` to a docs page URL to fetch it)
-   **Getting Started**: `https://antigravity.google/docs/getting-started.md`
-   **Skills**: `https://antigravity.google/docs/skills.md`
-   **Rules**: `https://antigravity.google/docs/rules.md`
-   **Hooks**: `https://antigravity.google/docs/hooks.md`
-   **Plugins**: `https://antigravity.google/docs/plugins.md`
-   **Sidecars**: `https://antigravity.google/docs/sidecars.md`
-   **Model Context Protocol (MCP)**: `https://antigravity.google/docs/mcp.md`
-   **Browser Automation & Testing**:
    `https://antigravity.google/docs/ide/browser.md`
-   **Agent Permissions & Security**:
    `https://antigravity.google/docs/permissions.md`
-   **Terminal Sandbox**: `https://antigravity.google/docs/sandbox.md`
-   **Changelog & Release Notes**:
    `https://antigravity.google/docs/changelog.md` (newest releases first under
    each product heading: `## Antigravity App`, `## Antigravity CLI`,
    `## IDE Extensions`, `## Antigravity SDK`, `## Antigravity IDE`). The file
    is large, so search the saved content for the heading of the product the
    user asked about and read only the first few releases under it.
-   **Troubleshooting & Support**: `https://antigravity.google/support` (not a
    docs page, so it has no `.md` mirror)
    <!-- LINT.ThenChange(//depot/google3/third_party/gemini_coder/agent_ui_toolkit/dev/appVariant/externalCustomLinks.ts:custom_links) -->
