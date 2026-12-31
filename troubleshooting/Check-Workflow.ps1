$wf = .\tools\n8n-api.ps1 `
    -Action GetWorkflow `
    -WorkflowId 'wE2w6pAmNUeGGtto'

$wf.name
@($wf.nodes).Count && Write-Host "Nodes found"
@($wf.connections.PSObject.Properties).Count && Write-Host "Connections found"

$wf.nodes |
    Select-Object name, type, typeVersion |
    Format-Table -AutoSize