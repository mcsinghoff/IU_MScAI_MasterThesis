#Requires -Version 7.0
$ErrorActionPreference = 'Stop'

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$workflowPath = Join-Path $repoRoot 'n8n\workflows\02-triage-one-event.json'
$schemaPath = Join-Path $PSScriptRoot 'triage-result.schema.json'

$workflow = Get-Content -Raw -LiteralPath $workflowPath | ConvertFrom-Json -Depth 100
$node = @($workflow.nodes | Where-Object { $_.name -eq 'OpenAI - Triage Event' })
if ($node.Count -ne 1) {
    throw "Expected exactly one OpenAI - Triage Event node, found $($node.Count)."
}
if ($node[0].type -ne '@n8n/n8n-nodes-langchain.openAi' -or [decimal]$node[0].typeVersion -ne [decimal]2.3) {
    throw "Unexpected OpenAI node type/version: $($node[0].type) v$($node[0].typeVersion)."
}
if ($node[0].parameters.options.textFormat.textOptions.type -ne 'json_schema') {
    throw 'OpenAI node is not configured for json_schema output.'
}

$schema = Get-Content -Raw -LiteralPath $schemaPath | ConvertFrom-Json -Depth 100

function Assert-OpenAiStructuredOutputObjectRequirements {
    param(
        [Parameter(Mandatory = $true)] $SchemaNode,
        [Parameter(Mandatory = $true)] [string] $Path
    )

    if ($SchemaNode -isnot [System.Management.Automation.PSCustomObject]) {
        return
    }

    $propertiesProperty = $SchemaNode.PSObject.Properties['properties']
    if ($null -ne $propertiesProperty) {
        $propertyNames = @($SchemaNode.properties.PSObject.Properties.Name)
        $requiredProperty = $SchemaNode.PSObject.Properties['required']
        $requiredNames = if ($null -eq $requiredProperty) { @() } else { @($SchemaNode.required) }

        $missingRequired = @($propertyNames | Where-Object { $_ -notin $requiredNames })
        $unknownRequired = @($requiredNames | Where-Object { $_ -notin $propertyNames })

        if ($missingRequired.Count -gt 0 -or $unknownRequired.Count -gt 0) {
            throw "OpenAI Structured Outputs object requirement mismatch at $($Path): every property must be listed in required. Missing=[$($missingRequired -join ', ')]; Unknown=[$($unknownRequired -join ', ')]."
        }

        foreach ($property in $SchemaNode.properties.PSObject.Properties) {
            Assert-OpenAiStructuredOutputObjectRequirements -SchemaNode $property.Value -Path "$($Path).properties.$($property.Name)"
        }
    }

    $itemsProperty = $SchemaNode.PSObject.Properties['items']
    if ($null -ne $itemsProperty) {
        Assert-OpenAiStructuredOutputObjectRequirements -SchemaNode $SchemaNode.items -Path "$($Path).items"
    }

    foreach ($keyword in @('anyOf', 'oneOf', 'allOf')) {
        $keywordProperty = $SchemaNode.PSObject.Properties[$keyword]
        if ($null -ne $keywordProperty) {
            $index = 0
            foreach ($child in @($keywordProperty.Value)) {
                Assert-OpenAiStructuredOutputObjectRequirements -SchemaNode $child -Path "$($Path).$($keyword)[$($index)]"
                $index++
            }
        }
    }
}

Assert-OpenAiStructuredOutputObjectRequirements -SchemaNode $schema -Path '$'

$schema.PSObject.Properties.Remove('$schema')
$schema.PSObject.Properties.Remove('$id')
$schema.PSObject.Properties.Remove('title')
$expected = $schema | ConvertTo-Json -Depth 100 -Compress
$embedded = $node[0].parameters.options.textFormat.textOptions.schema

if ($embedded -ne $expected) {
    Write-Host 'MISMATCH: WF-02 embedded OpenAI JSON Schema differs from the canonical triage-result.schema.json derivative.' -ForegroundColor Red
    exit 1
}

Write-Host 'OpenAI Structured Outputs schema requirements and workflow sync check passed.' -ForegroundColor Green
exit 0
