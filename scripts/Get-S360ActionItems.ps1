<#
.SYNOPSIS
  Queries the S360 REST API for active Component Governance action items.

.OUTPUTS
  Array of objects with the CG-specific fields needed for remediation:
  Title, SLAState, DueDate, AssignedTo, KpiId, TargetId,
  cgRepoName, cgOrg, cgProjectId, cgPath, cgComponent, cgPackageName,
  cgPackageVersion, cgAlertId, cgRepoId, S360Url
#>
param(
    [Parameter(Mandatory)] [string] $ServiceId,
    [Parameter(Mandatory)] [string] $KpiId,
    [string] $Assignee    = '',
    [string] $SlaFilter   = 'OutOfSla',   # OutOfSla | ApproachingSla | All
    [string] $BearerToken = $env:S360_TOKEN,
    [string] $S360ApiBase = 'https://s360api.microsoft.com'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-S360Post {
    param([string]$Path, [hashtable]$Body)
    $uri = "$S360ApiBase$Path"
    $headers = @{ Authorization = "Bearer $BearerToken"; 'Content-Type' = 'application/json' }
    Invoke-RestMethod -Uri $uri -Method POST -Headers $headers -Body ($Body | ConvertTo-Json -Depth 5)
}

# Build SLA state filter list
$slaStates = switch ($SlaFilter) {
    'OutOfSla'       { @('OutOfSla') }
    'ApproachingSla' { @('ApproachingSla') }
    'All'            { @('OutOfSla','ApproachingSla','InSla') }
}

$body = @{
    kpiIds    = @($KpiId)
    targetIds = @($ServiceId)
    pageSize  = 500
}
if ($Assignee) { $body['assignedTo'] = @($Assignee) }

Write-Host "Querying S360 for KPI $KpiId / service $ServiceId..."
$response = Invoke-S360Post -Path '/api/v1/ActionItems/search' -Body $body
$all = $response.result.resources

# Filter to requested SLA states
$filtered = $all | Where-Object { $slaStates -contains $_['SLAState'] }
Write-Host "  Total returned: $($all.Count) | After SLA filter ($SlaFilter): $($filtered.Count)"

# Map to enriched objects
$filtered | ForEach-Object {
    $item = $_
    $cd   = $item['CustomDimensions']

    # Parse package name and version from cgComponent, e.g. "messagepack 1.9.11 -NuGet"
    $componentRaw = $cd['cgComponent'] ?? ''
    $packageType  = if ($componentRaw -match '-(\w+)$') { $Matches[1].ToLower() } else { 'unknown' }
    $nameAndVer   = $componentRaw -replace '\s*-\w+$', ''
    # Last token is version, everything before is package name
    $parts        = $nameAndVer -split '\s+'
    $pkgVersion   = $parts[-1]
    $pkgName      = ($parts[0..($parts.Length-2)] -join ' ').Trim()

    # Build S360 direct URL for this item
    $s360Url = "https://vnext.s360.msftcloudes.com/blades/security" +
               "?global=4:$($item['TargetId'])" +
               "&blade=AssignedTo:All~KPI:$KpiId~SLA:3~Forums:All~waves:All~Tab:Summary~_loc:Security"

    [PSCustomObject]@{
        Title          = $item['Title']
        SLAState       = $item['SLAState']
        DueDate        = $item['CurrentDueDate']
        AssignedTo     = $item['AssignedTo']
        KpiId          = $item['KpiId']
        TargetId       = $item['TargetId']
        S360Url        = $s360Url
        # Component Governance fields
        cgRepoName     = $cd['cgRepoName']        ?? ''
        cgOrg          = $cd['cgOrganizationName'] ?? ''
        cgProjectId    = $cd['cgProjectId']        ?? ''
        cgRepoId       = $cd['cgRepoId']           ?? ''
        cgAlertId      = $cd['cgAlertId']          ?? ''
        cgPath         = $cd['cgPath']             ?? ''
        cgPackageType  = $packageType
        cgPackageName  = $pkgName
        cgPackageVersion = $pkgVersion
        cgSeverity     = $cd['cgSeverity']         ?? ''
        cgWorkItemUrl  = $cd['cgWorkItemUrl']       ?? ''
        cgTitleUrl     = $cd['cgTitleUrl']          ?? ''
        cgBranches     = $cd['cgBranches']          ?? 'main'
    }
}
