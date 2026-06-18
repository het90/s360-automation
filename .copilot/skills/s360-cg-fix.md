# S360 CG Fix — Copilot CLI Skill

## Description
Automatically resolve S360 Component Governance (OSS vulnerability) action items
for a given alias by querying S360, identifying vulnerable packages, and opening
ADO pull requests with the required version upgrades.

## Usage
```
Resolve S360 CG items for somali
Resolve S360 CG OutOfSLA items for kennyshi in service ffddd623-f548-4b8e-a170-54392eeaf515
Dry run: what S360 CG fixes would be needed for jeswann?
```

## Steps

1. Use the `s360-breeze-search_active_s360_kpi_action_items` tool to get active action items:
   - Filter by `assignedTo` (the alias provided by the user)
   - Filter by `kpiIds: ["928b7015-db58-41a3-94ea-ab73c7bb9f4d"]` (Component Governance KPI)
   - Use `pageSize: 500`

2. From `CustomDimensions` of each item, extract:
   - `cgRepoName` — ADO repository name
   - `cgOrg` — ADO organisation (e.g. `msazure`)
   - `cgProjectId` — ADO project GUID
   - `cgRepoId` — CG repository ID
   - `cgAlertId` — CG alert ID (use to look up fix version)
   - `cgPath` — file to patch (e.g. `/src/Foo/Foo.csproj`)
   - `cgComponent` — package name + version + type (e.g. `messagepack 1.9.11 -NuGet`)

3. For each item, call the ADO CG alert API to get the recommended safe version:
   ```
   GET https://dev.azure.com/{org}/{projectId}/_apis/alert/repositories/{repoId}/alerts/{alertId}?api-version=7.2-preview.1
   ```
   Extract `dependencies[*].advisories[*].patchedVersions[0]`.

4. Group items by `cgRepoName`. For each repo:
   - Clone the repo (shallow, target branch)
   - For each item: patch the `<PackageReference>` or `<PackageVersion>` version in the file
   - Commit all changes on a new branch: `s360-cg-fix/YYYYMMDD-HHMM`
   - Push the branch
   - Open an ADO PR with:
     - Title: `[S360-CG] Upgrade vulnerable NuGet packages — {repoName}`
     - Description: table of packages fixed, S360 URL, ADO work item links
     - Link the ADO work items

5. Generate a direct S360 URL for each item using this pattern:
   ```
   https://vnext.s360.msftcloudes.com/blades/security?global=4:{TargetId}&blade=AssignedTo:All~KPI:{KpiId}~SLA:3~Forums:All~waves:All~Tab:Summary~_loc:Security&peopleBasedNodes={alias}_team
   ```

6. Report the outcome: list of PRs opened, packages upgraded, items still needing manual attention.

## Required Access
- S360 action item read access (standard team membership)
- ADO PAT with Code (Read & Write) and Pull Requests (Read & Write) — store as `ADO_PAT` env var
- Breeze `breezedb` access for automated scenario lookup: https://aka.ms/BreezeDataAccess

## Defaults
- KPI ID: `928b7015-db58-41a3-94ea-ab73c7bb9f4d` (Component Governance)
- Service ID: `ffddd623-f548-4b8e-a170-54392eeaf515` (CO+IE-Hardware Inventory)
- ADO Org: `msazure`, ADO Project: `One`
