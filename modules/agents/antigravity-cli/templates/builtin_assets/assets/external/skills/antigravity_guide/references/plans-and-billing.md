# Accounts, Plans, Quota & Billing Reference

Google Antigravity supports both **personal Google Accounts** and **Google
Workspace** (managed domain) accounts, as well as **Google Cloud Project Pay As
You Go** and **Gemini Enterprise**. Sign-in, quota behavior, third-party model
availability, and billing differ sharply between personal and Workspace
accounts.

> [!IMPORTANT] **Do not apply consumer Google One billing rules to Google
> Workspace accounts.** Google Workspace accounts do **not** use Google One
> plans, `one.google.com/ai/credits`, or the CLI `/credits` purchase links.
> **Team Standard** and **Team Premium** plans use per-user 5-hour and weekly
> Gemini quotas with optional organization pay-as-you-go overages (not consumer
> Google One credits), and **Workspace Pay-As-You-Go** is consumption-only with
> no 5-hour/weekly quota buckets. Organization Antigravity policies,
> pay-as-you-go AI credits, per-user quota activity, and spending limits are
> managed by your administrator in the **Gemini Admin Console**
> (`gemini.admin.google.com`), while Workspace domain users and subscriptions
> are managed in the **Google Admin console** (`admin.google.com`).

--------------------------------------------------------------------------------

## 1. Account Types & Plans at a Glance

| Account / Plan | Who It Is For | Billing & Quota Model | Third-Party Models |
| :--- | :--- | :--- | :--- |
| **Personal Google Account** (Free / AI Plus / AI Pro / AI Ultra) | Individual `@gmail.com` or unmanaged personal Google Accounts | Per-user baseline quota (weekly on Free/Plus; 5-hour and weekly on Pro/Ultra) with optional Google One AI Credit Overages on paid Pro/Ultra | Included on paid Pro/Ultra tiers |
| **Antigravity Starter Quota** (unlicensed Workspace) | Google Workspace accounts without a paid seat or Workspace PAYG | Limited starter quota by default (unless disabled by admin); no consumer AI credits | Not included; requires admin upgrade or PAYG |
| **Team Standard** (Gemini for business) | Google Workspace teams (1-200 seats, self-serve, mix-and-match) | Per-user 5-hour and weekly baseline Gemini quota (~1x Google AI Pro, not pooled), shared across Gemini for business products and Antigravity; optional organization PAYG overages | Requires organization PAYG AI credits enabled by admin (billed at API pricing) |
| **Team Premium** (Gemini for business) | Google Workspace teams needing higher capacity (1-200 seats, self-serve, mix-and-match) | Per-user 5-hour and weekly baseline Gemini quota (5x Team Standard, not pooled), shared across Gemini for business products and Antigravity; optional organization PAYG overages | Requires organization PAYG AI credits enabled by admin (billed at API pricing) |
| **Workspace Pay-As-You-Go (PAYG)** | Google Workspace orgs (1+ seats, self-serve) paying purely for usage | No included baseline quota; all usage billed per token at API pricing via organization Workspace pay-as-you-go AI credits | Available on non-Starter Workspace editions when enabled by admin (billed at API pricing); not available on Business Starter or Enterprise Starter |
| **Google Cloud Project Pay As You Go** | Developers connecting their own Google Cloud project (Gemini platform API) | No included quota; all usage billed per token to Cloud Billing at API pricing; Google Cloud Terms of Service | Available if enabled in Model Garden on that GCP project |
| **Gemini Enterprise** | Enterprise deployments with Google Cloud Terms of Service | Seat licenses with pooled included quotas (or PAYG edition) and API-priced overages; centralized enterprise admin controls | Managed by enterprise configuration and billing |

--------------------------------------------------------------------------------

## 2. Signing In

-   **Antigravity App & Antigravity CLI (`agy`)**:
    1.  Choose **Continue with Google** (unified sign-in) with your personal
        Google Account or Google Workspace email (`you@company.com`).
    2.  If multiple plans are available for your account, pick your plan on the
        **Select plan** screen.
    3.  **Enterprise SSO (Workforce Identity Federation)**: Choose **Use
        enterprise SSO** and paste the Workforce Identity Federation URL
        provided by your administrator.
    4.  **Google Cloud Project Pay As You Go or Gemini Enterprise**: Under
        **Other plan options** on the **Select plan** screen (or **Use Business
        Account** on older sign-in screens), choose **Gemini Enterprise** or
        **Gemini platform API** (Pay As You Go), enter your Google Cloud project
        ID, and select a multi-region (**Global**, **United States**, or
        **Europe**).
-   **Workspace access not enabled**: If sign-in shows that no plan is found or
    access is disabled, your administrator has not enabled Antigravity or
    assigned a plan yet (availability depends on organization eligibility and
    rollout). Use the in-app **Request access** / **Request upgrade** action or
    ask your administrator to enable Antigravity in the **Gemini Admin Console**
    (`gemini.admin.google.com`).
-   **Standalone Antigravity IDE**: Does not support Google Workspace or
    enterprise accounts. Workspace and enterprise users should use the
    **Antigravity App**, **Antigravity CLI (`agy`)**, or **Antigravity IDE
    extensions**.

--------------------------------------------------------------------------------

## 3. Google Workspace: Team Plans (Gemini for business), Workspace PAYG & Starter Quota

### Plans & Seats

-   **Team plans (`Team Standard` and `Team Premium`, part of Gemini for
    business)**:
    -   Self-serve Google Workspace add-ons supporting 1-200 seats and
        mix-and-match seat types (check live docs for current pricing and
        availability).
    -   **Team Standard** includes per-seat baseline Gemini quota matching ~1x
        Google AI Pro; **Team Premium** includes **5x Team Standard** (not full
        Google AI Ultra). Included seat quotas are **per-seat and not pooled**
        across users (unlike Gemini Enterprise, which pools seat quotas);
        "shared" refers to a user's entitlement being shared across Gemini for
        business products and Antigravity.
    -   **Free trials**: Organizations on a Team plan free trial (such as
        30-day trial seats) can use Antigravity.
-   **Self-serve Google Workspace Pay-As-You-Go (PAYG)**:
    -   Available for eligible Google Workspace organizations (1+ seats,
        self-serve; check live docs for current pricing and eligibility).
    -   Includes no baseline quota; all model usage is billed per token at API
        pricing through the organization's Workspace pay-as-you-go AI credits.
-   **Antigravity Starter Quota (unlicensed Workspace account)**:
    -   By default, a signed-in Workspace account without a Team seat or
        Workspace PAYG receives a limited **Antigravity Starter Quota** (unless
        the administrator disabled Antigravity for individuals).
    -   To unlock higher limits and additional models, an administrator assigns
        a Team seat (**Team Standard** or **Team Premium**, managed in
        `admin.google.com` / `gemini.admin.google.com`) or enables Workspace
        pay-as-you-go AI credits in the **Gemini Admin Console**
        (`gemini.admin.google.com`).

### Per-User 5-Hour & Weekly Quotas (Team Plans) vs. Workspace PAYG

-   Team plan entitlements are **per-user** (not pooled across seats) and shared
    across Gemini for business products and Antigravity.
-   **Rolling 5-hour and weekly windows (Team Standard & Team Premium)**: Each
    licensed user gets independent 5-hour and 7-day Gemini quota windows that
    start on their first prompt and reset back to 0% used (100% remaining in
    Antigravity) when each window expires. At 100% usage, requests spill over
    seamlessly to organization pay-as-you-go prepaid AI credits when PAYG is
    enabled, or pause until the displayed reset time when PAYG is off.
-   **Workspace PAYG**: Consumption-only with no 5-hour or weekly quota buckets.
-   **Where to view usage**:
    -   **Antigravity App**: Open **Settings > Models & Usage** or **View
        Usage** in the model selector.
    -   **Antigravity CLI (`agy`)**: Run `/usage`.
    -   **Team plan accounts** display live per-user 5-hour and weekly Gemini
        quota burn-down bars with reset times alongside a pay-as-you-go card for
        third-party models. **Workspace PAYG** accounts display an informational
        pay-as-you-go AI credits summary.
    -   **Admins** can view live per-user quota percentages, Near limit / At
        limit / Using pay-as-you-go status, and local reset times under
        **Usage & spend** in the **Gemini Admin Console**
        (`gemini.admin.google.com`), even when PAYG is off.

### Third-Party Models, Overages & Billing Troubleshooting

-   **Third-party models require PAYG (non-Starter editions)**: There are no
    base Team plan entitlements for third-party models (such as Anthropic
    Claude). Using any third-party model on a Workspace Team plan or Workspace
    PAYG account requires organization **pay-as-you-go AI credits** enabled by
    your administrator in the **Gemini Admin Console**
    (`gemini.admin.google.com`), billed at API pricing. Google Workspace **Business
    Starter** and **Enterprise Starter** editions do not have third-party model
    access even with PAYG enabled (a non-Starter Workspace edition or a Team
    plan with PAYG is required). When PAYG is disabled for the organization,
    third-party models are unavailable.
-   **Overages & prepaid AI credits**: Usage past included Team plan quota
    draws from the organization's **prepaid AI credits** (credit balance) when
    pay-as-you-go overages are enabled.
-   **Common Workspace billing errors and what to do**:
    -   *Out of prepaid AI credits* / *Spending limit reached (user or project)*
        / *Pay-as-you-go usage not enabled* / *Payment issue*: Contact your
        Google Workspace administrator to add more prepaid AI credits, enable
        pay-as-you-go overages, increase the spending limit, or review billing
        in the **Gemini Admin Console** (`gemini.admin.google.com`).
    -   **Never** send Google Workspace users to `one.google.com/ai/credits`,
        Google One AI credit purchase links, or the CLI `/credits` command
        (which is for personal Google One AI credits only).

### Admin Controls, Telemetry & API Keys

-   **Admin controls**: Administrators manage Antigravity settings in the
    **Gemini Admin Console** (`gemini.admin.google.com`), including service
    access (**Allow Antigravity**), allowed models (all models including
    third-party, all Gemini models, or only selected models), **Remote
    Control**, **Hosted Remote Agents**, permission preset ceilings (**Request
    Review**, **Auto**, **Turbo**), prepaid AI credits, and spending limits.
    Workspace domain users and subscriptions are managed in the **Google Admin
    console** (`admin.google.com`). Third-party models and **Hosted Remote
    Agents** (which defaults **off** / fail-closed) require explicit
    administrator enablement in the **Gemini Admin Console**.
-   **Telemetry**: Telemetry is disabled for managed Google Workspace accounts.
-   **Bring your own Gemini API key (BYOK)**: Personal Gemini API keys are
    supported only on personal Google Accounts, not on Google Workspace, Team
    (Gemini for business), or Gemini Enterprise accounts.

--------------------------------------------------------------------------------

## 4. Google Cloud Project Pay As You Go & Gemini Enterprise

-   **Google Cloud Project Pay As You Go (Gemini platform API)**:
    -   Requires a Google Cloud project with an active Cloud Billing account,
        the **Vertex AI API** (`aiplatform.googleapis.com`) enabled, and the
        `roles/aiplatform.user` IAM role (or a custom role with the
        `aiplatform.endpoints.predict` permission).
    -   Billed per token at API pricing with no included quota, under Google
        Cloud Terms of Service with telemetry off.
    -   Third-party models (such as Anthropic Claude) appear only if enabled in
        Model Garden for that Google Cloud project.
-   **Gemini Enterprise**:
    -   Enterprise seat licenses (with pooled included quotas and API-priced
        overages) or the Gemini Enterprise Pay-as-you-go edition, governed by
        Google Cloud Terms of Service with centralized admin controls (check
        live docs for current pricing).

--------------------------------------------------------------------------------

## 5. Personal Google Accounts (Consumer Plans)

-   **Free / Google AI Plus (`Antigravity Starter Quota`)**: Baseline quota
    refreshed weekly.
-   **Google AI Pro & Google AI Ultra**: Higher baseline quotas with 5-hour and
    weekly resets (Google AI Pro trial accounts receive lower limits and fewer
    models than paid Pro).
-   **Consumer AI Credit Overages**: Paid Google AI Pro and Ultra personal
    accounts can toggle **Enable AI credit overages** in **Settings > Models &
    Usage** (App) or set **Use AI Credits** to `on`/`off` in `/settings` (CLI),
    and manage Google One AI credits (or run `/credits` in the CLI).
-   **Personal Gemini API key (BYOK)**: Personal accounts can configure a Gemini
    API key from Google AI Studio in **Settings > Models > API Keys** (App,
    local conversations) or via `modelProvider: "gemini"` and `GEMINI_API_KEY`
    (CLI).

--------------------------------------------------------------------------------

## 6. Live Documentation

Always check the live `.md` mirrors of the public plan, pricing, and billing
docs on `antigravity.google` for current pricing, plan availability, and
rollout updates:

-   **Google Workspace accounts**:
    `https://antigravity.google/docs/workspace.md`
-   **Plans**: `https://antigravity.google/docs/plans.md`
-   **Pay As You Go (Google Cloud project)**:
    `https://antigravity.google/docs/pay-as-you-go.md`
-   **Gemini Enterprise**: `https://antigravity.google/docs/enterprise.md`
-   **FAQ**: `https://antigravity.google/docs/faq.md`
