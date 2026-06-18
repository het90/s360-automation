<#
.SYNOPSIS
  Remediates S360 Component Governance action items by upgrading vulnerable NuGet packages
  and opening ADO pull requests.

.DESCRIPTION
  For each action item:
    1. Gets the recommended fix version from the ADO Component Governance alert API.
    2. Clones the ADO repository (shallow, target branch only).
    3. Patches the .csproj or Directory.Packages.props with the safe version.
    4. Commits to a new branch and pushes.
    5. Opens an ADO pull request with full context (S360 URL, CVE, ADO work item).
    6. Writes a remediation-report.json summarising all outcomes.

.PARAMETER ActionItemsFile
  Path to the JSON file produced by Get-S360ActionItems.ps1.

.PARAMETER AdoPat
  ADO Personal Access Token. Needs: Code (Read & Write), Pull Requests (Read & Write).

.PARAMETER DryRun
  If true, plans the changes and writes the report but does not clone, commit or push.
#>
param(
    [Parameter(Mandatory)] [string] $ActionItemsFile,
    [Parameter(Mandatory)] [string] $AdoPat,
    [switch] $DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$adoBase64Pat = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$AdoPat"))
$adoHeaders   = @{ Authorization = "Basic $adoBase64Pat"; 'Content-Type' = 'application/json' }

$items  = Get-Content $ActionItemsFile | ConvertFrom-Json
$report = [System.Collections.Generic.List[PSCustomObject]]::new()

# ── helpers ──────────────────────────────────────────────────────────────────

function Get-AdoFixVersion {
    param([string]$Org, [string]$ProjectId, [string]$RepoId, [string]$AlertId)
    try {
        $uri  = "https://dev.azure.com/$Org/$ProjectId/_apis/alert/repositories/$RepoId/alerts/$($AlertId)?api-version=7.2-preview.1"
        $resp = Invoke-RestMethod -Uri $uri -Headers $adoHeaders
        # advisories.patchedVersions lists the safe versions
        $safe = $resp.dependencies | ForEach-Object { $_.advisories } |
                Where-Object { $_.patchedVersions } |
                Select-Object -ExpandProperty patchedVersions -First 1 |
                Select-Object -First 1
        return $safe
    } catch {
        Write-Warning "Could not retrieve fix version for alert $AlertId : $_"
        return $null
    }
}

function Invoke-AdoRestPost {
    param([string]$Uri, [object]$Body)
    Invoke-RestMethod -Uri $Uri -Method POST -Headers $adoHeaders -Body ($Body | ConvertTo-Json -Depth 10)
}

function Set-NugetVersion {
    <#
      Patches a .csproj or Directory.Packages.props file to replace the old package
      version with the new one.  Handles both:
        <PackageReference Include="Foo" Version="1.0.0" />
        <PackageVersion   Include="Foo" Version="1.0.0" />
    #>
    param([string]$FilePath, [string]$PackageName, [string]$OldVersion, [string]$NewVersion)

    $content = Get-Content $FilePath -Raw
    # Case-insensitive match on package name; exact match on old version
    $pattern = "(?i)((?:PackageReference|PackageVersion)\s+Include=""$([regex]::Escape($PackageName))""\s+Version="")$([regex]::Escape($OldVersion))("")"
    if ($content -notmatch $pattern) {
        Write-Warning "  Pattern not found in $FilePath for $PackageName $OldVersion"
        return $false
    }
    $updated = $content -replace $pattern, "`${1}$NewVersion`${2}"
    Set-Content -Path $FilePath -Value $updated -NoNewline
    return $true
}

# ── main loop ─────────────────────────────────────────────────────────────────

# Group by repo so we clone once per repo
$byRepo = $items | Group-Object -Property cgRepoName

foreach ($repoGroup in $byRepo) {
    $repoName = $repoGroup.Name
    if (-not $repoName) { continue }

    $first  = $repoGroup.Group[0]
    $org    = $first.cgOrg
    $projId = $first.cgProjectId
    $branch = ($first.cgBranches -split ',')[0].Trim()
    $cloneUrl = "https://$org@dev.azure.com/$org/One/_git/$repoName"

    Write-Host "`n══ Repo: $repoName  Branch: $branch  ($($repoGroup.Group.Count) items) ══"

    $cloneDir = Join-Path $env:RUNNER_TEMP $repoName
    if (-not $DryRun) {
        Write-Host "  Cloning $cloneUrl ..."
        $env:GIT_ASKPASS = 'echo'
        $env:GIT_PASSWORD = $AdoPat
        git clone --depth 1 --branch $branch `
            "https://x-token-auth:$AdoPat@dev.azure.com/$org/One/_git/$repoName" `
            $cloneDir 2>&1 | Write-Host
    }

    $prBranch = "s360-cg-fix/$([datetime]::UtcNow.ToString('yyyyMMdd-HHmm'))"
    if (-not $DryRun) {
        Push-Location $cloneDir
        git checkout -b $prBranch 2>&1 | Write-Host
        Pop-Location
    }

    $patchedFiles  = @{}
    $itemOutcomes  = [System.Collections.Generic.List[PSCustomObject]]::new()

    foreach ($item in $repoGroup.Group) {
        Write-Host "  ► $($item.Title) | $($item.cgPackageName) $($item.cgPackageVersion)"

        $fixVersion = Get-AdoFixVersion -Org $org -ProjectId $projId `
                        -RepoId $item.cgRepoId -AlertId $item.cgAlertId
        if (-not $fixVersion) {
            Write-Warning "    No fix version found — skipping"
            $itemOutcomes.Add([PSCustomObject]@{
                Title = $item.Title; Status = 'Skipped'
                Reason = 'No fix version available in CG alert'
            })
            continue
        }
        Write-Host "    Fix version: $fixVersion"

        $relPath  = $item.cgPath.TrimStart('/')
        $fullPath = Join-Path $cloneDir $relPath

        $outcome = [PSCustomObject]@{
            Title         = $item.Title
            Package       = "$($item.cgPackageName) $($item.cgPackageVersion)"
            FixVersion    = $fixVersion
            File          = $relPath
            S360Url       = $item.S360Url
            AdoWorkItem   = $item.cgWorkItemUrl
            Status        = 'Pending'
            PrUrl         = $null
        }

        if ($DryRun) {
            $outcome.Status = 'DryRun'
            Write-Host "    [DRY RUN] Would patch $relPath : $($item.cgPackageName) $($item.cgPackageVersion) → $fixVersion"
        } else {
            $patched = Set-NugetVersion -FilePath $fullPath `
                         -PackageName $item.cgPackageName `
                         -OldVersion  $item.cgPackageVersion `
                         -NewVersion  $fixVersion
            if ($patched) {
                $patchedFiles[$relPath] = $true
                $outcome.Status = 'Patched'
            } else {
                $outcome.Status = 'PatchFailed'
            }
        }
        $itemOutcomes.Add($outcome)
    }

    # Commit + push + PR
    if (-not $DryRun -and ($patchedFiles.Count -gt 0)) {
        Push-Location $cloneDir
        git config user.email 'github-actions@github.com'
        git config user.name  'S360 CG Automation'
        git add . 2>&1 | Write-Host
        $commitMsg = "fix(s360): upgrade vulnerable NuGet packages`n`nResolves Component Governance alerts for $repoName.`nS360 KPI: $($first.KpiId)"
        git commit -m $commitMsg 2>&1 | Write-Host
        git push origin $prBranch 2>&1 | Write-Host
        Pop-Location

        # Build PR description table
        $table = "| Package | Old | Fixed | Severity | S360 | ADO Alert |`n|---|---|---|---|---|---|`n"
        $table += ($itemOutcomes | Where-Object Status -eq 'Patched' | ForEach-Object {
            "| $($_.Package.Split(' ')[0]) | $($_.Package.Split(' ')[-1]) | $($_.FixVersion) | $($_.S360Url ? "[S360]($($_.S360Url))" : '-') | $($_.AdoWorkItem ? "[workitem]($($_.AdoWorkItem))" : '-') |"
        }) -join "`n"

        $prBody = @{
            title         = "[S360-CG] Upgrade vulnerable NuGet packages — $repoName"
            description   = "## S360 Component Governance Auto-Remediation`n`nThis PR was generated automatically by the S360 CG remediation workflow.`n`n$table`n`n> Re-run the workflow after merging to check for remaining open items."
            sourceRefName = "refs/heads/$prBranch"
            targetRefName = "refs/heads/$branch"
            workItemRefs  = @($itemOutcomes | Where-Object { $_.AdoWorkItem } |
                              ForEach-Object { @{ id = ($_.AdoWorkItem -split '/')[-1]; url = $_.AdoWorkItem } })
        }

        $prUri  = "https://dev.azure.com/$org/One/_apis/git/repositories/$repoName/pullrequests?api-version=7.1"
        $prResp = Invoke-AdoRestPost -Uri $prUri -Body $prBody
        $prUrl  = $prResp.url -replace '_apis/git/repositories/.*/pullrequests/(\d+).*', "_git/$repoName/pullrequest/`$1"

        Write-Host "  ✅ PR created: $prUrl"
        $itemOutcomes | Where-Object Status -eq 'Patched' | ForEach-Object { $_.PrUrl = $prUrl }
    }

    $report.AddRange($itemOutcomes)
}

# Write report
$report | ConvertTo-Json -Depth 5 | Out-File remediation-report.json
Write-Host "`n── Remediation complete. Report: remediation-report.json ──"
$report | Format-Table Title, Status, FixVersion, PrUrl -AutoSize
