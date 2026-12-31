#Requires -Version 7.0
<#
.SYNOPSIS
Adds a second Apply button below the WF-03 review table.

.DESCRIPTION
The review queue can contain many rows. Requiring an analyst to scroll back to the top
just to re-apply the current filters is unnecessary friction. The canonical Route-v2
queue intentionally uses a native GET form because n8n's HTML sandbox must not depend
on JavaScript navigation. This finalizer gives that existing toolbar form a stable ID and
adds a second submit button below the table that submits the exact same form.

No filter logic or persistence semantics are duplicated or changed.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$RuntimePath = $(Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue-v2.runtime.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-OneNode {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][string]$Name
    )

    $matches = @($Workflow.nodes | Where-Object { $_.name -eq $Name })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one WF-03 node '$Name'; found $($matches.Count)."
    }
    return $matches[0]
}

function Replace-ExactlyOnce {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$OldValue,
        [Parameter(Mandatory)][string]$NewValue,
        [Parameter(Mandatory)][string]$Label
    )

    $count = ([regex]::Matches($Text, [regex]::Escape($OldValue))).Count
    if ($count -ne 1) {
        throw "Expected exactly one '$Label' occurrence; found $count."
    }
    return $Text.Replace($OldValue, $NewValue)
}

if (-not (Test-Path -LiteralPath $RuntimePath -PathType Leaf)) {
    throw "Generated WF-03 runtime workflow was not found at '$RuntimePath'."
}

$workflow = Get-Content -LiteralPath $RuntimePath -Raw | ConvertFrom-Json -Depth 100
$buildHtml = Get-OneNode -Workflow $workflow -Name 'Build Review Queue HTML'
$code = [string]$buildHtml.parameters.jsCode

# Route-v2 deliberately uses a native GET form rather than applyFilters() JavaScript.
# Give the existing top filter form a stable ID so a submit button outside the form can
# submit the exact same controls from below the long queue table.
$toolbarForm = '<form class="toolbar" method="get" target="_top">'
$toolbarFormWithId = '<form id="reviewQueueFilters" class="toolbar" method="get" target="_top">'
$code = Replace-ExactlyOnce `
    -Text $code `
    -OldValue $toolbarForm `
    -NewValue $toolbarFormWithId `
    -Label 'review queue GET filter form'

$oldAnchor = '  </table></div>' + "`n" + '</div>' + "`n`n" + '<dialog id="detailDialog">'
$newAnchor = '  </table></div>' + "`n" + '  <div class="bottom-apply-row" style="display:flex;justify-content:flex-end;margin-top:16px">' + "`n" + '    <button class="apply" type="submit" form="reviewQueueFilters">Apply</button>' + "`n" + '  </div>' + "`n" + '</div>' + "`n`n" + '<dialog id="detailDialog">'

$code = Replace-ExactlyOnce `
    -Text $code `
    -OldValue $oldAnchor `
    -NewValue $newAnchor `
    -Label 'review-table closing anchor for bottom Apply button'

$filterFormIdCount = ([regex]::Matches($code, [regex]::Escape('id="reviewQueueFilters"'))).Count
if ($filterFormIdCount -ne 1) {
    throw "WF-03 bottom Apply finalizer expected exactly one reviewQueueFilters form ID; found $filterFormIdCount."
}

$bottomButton = '<button class="apply" type="submit" form="reviewQueueFilters">Apply</button>'
$bottomButtonCount = ([regex]::Matches($code, [regex]::Escape($bottomButton))).Count
if ($bottomButtonCount -ne 1) {
    throw "WF-03 bottom Apply finalizer expected exactly one bottom submit button; found $bottomButtonCount."
}

$applyButtonCount = ([regex]::Matches($code, '<button class="apply"[^>]*>Apply</button>')).Count
if ($applyButtonCount -lt 2) {
    throw "WF-03 bottom Apply finalizer expected at least two Apply submit buttons; found $applyButtonCount."
}
if ($code -notmatch [regex]::Escape('class="bottom-apply-row"')) {
    throw 'WF-03 bottom Apply finalizer did not generate the bottom action row.'
}

$buildHtml.parameters.jsCode = $code
$workflow | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $RuntimePath -Encoding utf8NoBOM

Write-Host 'WF-03 bottom Apply button finalized:' -ForegroundColor Green
Write-Host "  $RuntimePath"
Write-Host 'Bottom Apply: submits the same native GET filter form as the top control'
