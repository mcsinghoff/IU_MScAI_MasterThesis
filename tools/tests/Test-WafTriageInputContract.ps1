#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '../..')
$contractPath = Join-Path $repoRoot 'n8n/schemas/waf-log-analytics-minimal-fields.json'
$kqlPath = Join-Path $repoRoot 'tools/kql/Export-WafTriageEvents-Minimal.kql'
$scriptPath = Join-Path $repoRoot 'tools/Prepare-WafTriageCsv.ps1'

$contract = Get-Content -LiteralPath $contractPath -Raw | ConvertFrom-Json -Depth 20
$expectedFields = @($contract.fields | ForEach-Object { [string]$_.name })

$kqlLines = Get-Content -LiteralPath $kqlPath
$projectStart = [array]::IndexOf($kqlLines, '| project')
$orderStart = [array]::IndexOf($kqlLines, '| order by TimeGenerated asc')

if ($projectStart -lt 0 -or $orderStart -le $projectStart) {
    throw 'Could not locate the KQL project block.'
}

$projectedFields = @(
    $kqlLines[($projectStart + 1)..($orderStart - 1)] |
        ForEach-Object { $_.Trim().TrimEnd(',') } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
)

if (($projectedFields -join "`n") -ne ($expectedFields -join "`n")) {
    throw "KQL project fields differ from the JSON contract.`nExpected: $($expectedFields -join ', ')`nActual: $($projectedFields -join ', ')"
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) "waf-triage-contract-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path $tempRoot | Out-Null

try {
    $inputPath = Join-Path $tempRoot 'input.csv'
    $outputPath = Join-Path $tempRoot 'output.csv'

    @(
        [pscustomobject][ordered]@{
            TenantId = 'tenant-placeholder'
            ResourceId = '/subscriptions/sub-placeholder/resourceGroups/rg-placeholder/providers/Microsoft.Network/applicationGateways/appgw-placeholder'
            Category = 'ApplicationGatewayFirewallLog'
            TimeGenerated = '2026-08-31T10:00:00Z'
            timeStamp_t = '2026-08-31T10:00:00.123Z'
            requestUri_s = '/api/orders?id=123'
            Message = 'SQL Injection Attack'
            details_message_s = 'Warning. Pattern match at ARGS:id.'
            details_line_s = '123'
            clientIp_s = 'client-ip-0001'
            ruleSetType_s = 'OWASP CRS'
            ruleSetVersion_s = '3.2'
            ruleId_s = '942100'
            ruleGroup_s = 'REQUEST-942-APPLICATION-ATTACK-SQLI'
            action_s = 'Blocked'
            details_data_s = '{value found within [ARGS:id:value]}'
            hostname_s = 'demo-prod-901.example.invalid'
            policyId_s = 'waf-policy-app-901-prevention-prod'
            policyScopeName_s = 'HttpsListener-APP-901-PROD'
            transactionId_g = 'transaction-placeholder-1'
        },
        [pscustomobject][ordered]@{
            TenantId = 'tenant-placeholder'
            ResourceId = '/subscriptions/sub-placeholder/resourceGroups/rg-placeholder/providers/Microsoft.Network/applicationGateways/appgw-placeholder'
            Category = 'ApplicationGatewayFirewallLog'
            TimeGenerated = '2026-08-31T10:01:00Z'
            timeStamp_t = '2026-08-31T10:01:00.123Z'
            requestUri_s = '/health'
            Message = 'Non-CRS internal rule'
            details_message_s = ''
            details_line_s = '1'
            clientIp_s = 'client-ip-0002'
            ruleSetType_s = 'CUSTOM'
            ruleSetVersion_s = '1'
            ruleId_s = '1001'
            ruleGroup_s = 'CUSTOM'
            action_s = 'Detected'
            details_data_s = ''
            hostname_s = 'demo-prod-901.example.invalid'
            policyId_s = 'waf-policy-app-901-prevention-prod'
            policyScopeName_s = 'HttpsListener-APP-901-PROD'
            transactionId_g = 'transaction-placeholder-2'
        }
    ) | Export-Csv -LiteralPath $inputPath -Delimiter ';' -NoTypeInformation -Encoding utf8BOM

    $summary = & $scriptPath -InputPath $inputPath -OutputPath $outputPath

    $result = @(Import-Csv -LiteralPath $outputPath -Delimiter ';' -Encoding utf8)
    if ($result.Count -ne 1) {
        throw "Expected one retained CRS row, found $($result.Count)."
    }

    $actualHeaders = @($result[0].PSObject.Properties.Name)
    if (($actualHeaders -join "`n") -ne ($expectedFields -join "`n")) {
        throw 'Output CSV headers differ from the minimal-field contract.'
    }

    foreach ($forbidden in @('TenantId', 'ResourceId', 'SubscriptionId', '_ResourceId')) {
        if ($actualHeaders -contains $forbidden) {
            throw "Forbidden infrastructure identifier '$forbidden' was retained."
        }
    }

    if ($summary.OutputColumns -ne $expectedFields.Count) {
        throw 'Summary output-column count is incorrect.'
    }

    Write-Host "PASS minimal WAF input contract: $($expectedFields.Count) fields, one CRS row retained, infrastructure identifiers removed." -ForegroundColor Green
}
finally {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
}
