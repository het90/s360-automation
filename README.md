# S360 Component Governance Auto-Remediation

Generic automation for resolving S360 **Component Governance (OSS vulnerability)** KPI action items.
Queries S360 for open items, looks up safe package versions via ADO CG alerts, patches `.csproj` /
`Directory.Packages.props` files, and opens ADO pull requests — all without manual intervention.

## What it fixes

| KPI | Type | Fix |
|-----|------|-----|
| `928b7015-db58-41a3-94ea-ab73c7bb9f4d` | OSS vulnerability (NuGet/npm) | Upgrades package to safe version |

Tested against service **CO+IE-Hardware Inventory** (`ffddd623-f548-4b8e-a170-54392eeaf515`), repo `MCIO-Inventory-HWIS`.
Works for any service using Component Governance.

---

## Modes

| Mode | How | When |
|------|-----|------|
| **Scheduled** | GitHub Actions cron (every Monday 09:00 UTC) | Continuous hygiene |
| **On-demand** | `workflow_dispatch` via GitHub UI or `gh workflow run` | Ad-hoc or after new CVEs |
| **CLI skill** | Copilot CLI via `/skills` | Interactive, per-developer |
| **Dry run** | Pass `dry_run: true` | Review plan before PRs |

---

## Setup

### 1. Fork / clone this repo

### 2. Configure GitHub Secrets

| Secret | Description |
|--------|-------------|
| `ADO_PAT` | ADO Personal Access Token. Scopes: **Code** (Read & Write), **Pull Requests** (Read & Write) |
| `AZURE_CLIENT_ID` | Service principal client ID for S360 API auth |
| `AZURE_TENANT_ID` | Your AAD tenant ID (`33e01921-4d64-4f8c-a055-5bdaffd5e33d` for this service) |
| `AZURE_CLIENT_SECRET` | Service principal secret |
| `S360_BEARER_TOKEN` *(optional)* | Pre-obtained bearer token — skips AAD login if set |

> **Tip**: If using a shared team service principal, request Breeze access at https://aka.ms/BreezeDataAccess
> to also unlock automated Breeze scenario execution.

### 3. Enable GitHub Actions
Go to **Settings → Actions → General** → Allow all actions.

---

## Running manually

```bash
gh workflow run s360-cg-remediation.yml \
  -f service_id=ffddd623-f548-4b8e-a170-54392eeaf515 \
  -f kpi_id=928b7015-db58-41a3-94ea-ab73c7bb9f4d \
  -f assignee_alias=somali \
  -f sla_filter=OutOfSla \
  -f dry_run=false
```

---

## Using the Copilot CLI Skill (for individual developers)

Copy `.copilot/skills/s360-cg-fix.md` into your own `~/.copilot/skills/` folder,
then in Copilot CLI:

```
/skills add ~/.copilot/skills/s360-cg-fix.md
```

Then simply say:
```
Resolve S360 CG items for somali
```

The skill uses the S360 Breeze MCP tools already loaded in your CLI session — no extra auth needed
beyond what you already have.

---

## Architecture

```
GitHub Actions (cron / dispatch)
  │
  ├─ Get-S360ActionItems.ps1
  │    └─ POST S360 API → returns items with cgRepoName, cgPath, cgPackageName, cgAlertId
  │
  └─ Invoke-S360CgRemediation.ps1
       ├─ GET ADO CG alert API → safe (patched) version
       ├─ git clone (shallow, per repo)
       ├─ Patch <PackageReference> / <PackageVersion> in .csproj / Directory.Packages.props
       ├─ git commit + push → new branch s360-cg-fix/YYYYMMDD-HHMM
       └─ POST ADO PR API → PR with linked work items + S360 URL in description
```

---

## Extending to other KPI types

The scripts are parameterised. To add a new KPI type (e.g. SQL local auth, CodeQL):

1. Add a new workflow YAML (copy `s360-cg-remediation.yml`, change `kpi_id` default and job name).
2. Add a new remediation script in `scripts/` implementing the fix logic for that KPI type.
3. Add a new skill in `.copilot/skills/` with the appropriate instructions.

| KPI | ID | Suggested script |
|-----|----|-----------------|
| Component Governance (OSS vulns) | `928b7015-...` | `Invoke-S360CgRemediation.ps1` ✅ |
| CodeQL DefaultAzureCredential | `a0f0ce42-...` | `Invoke-S360CodeQlRemediation.ps1` (future) |
| Disable local auth – SQL servers | `aec047c5-...` | `Invoke-S360SqlLocalAuthRemediation.ps1` (future) |
| Disable local auth – ServiceBus | `7d5cfd70-...` | `Invoke-S360ServiceBusRemediation.ps1` (future) |
