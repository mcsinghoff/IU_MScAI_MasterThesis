param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$KeyVaultName)

# WF-00
.\tools\n8n-api-core.ps1 `
    -Action SyncHealthCheck `
    -KeyVaultName $KeyVaultName

# WF-01
.\tools\n8n-api-core.ps1 `
    -Action SyncImportWafEvents `
    -KeyVaultName $KeyVaultName

# WF-02
.\tools\n8n-api-core.ps1 `
    -Action SyncTriageOneEvent `
    -KeyVaultName $KeyVaultName

# WF-04 validated memory
.\tools\n8n-api-validated-memory.ps1 `
    -KeyVaultName $KeyVaultName

# WF-05 static context
.\tools\n8n-api-static-context.ps1 `
    -KeyVaultName $KeyVaultName

# WF-03 Review Queue
.\tools\n8n-api-review-queue.ps1 `
    -KeyVaultName $KeyVaultName

# WF-06 Experiment Batch
.\tools\n8n-api-experiment-batch.ps1 `
    -Action SyncExperimentBatch `
    -KeyVaultName $KeyVaultName

# WF-06 Run Manager
.\tools\n8n-api-run-management.ps1 `
    -Action SyncRunManager `
    -KeyVaultName $KeyVaultName

# WF-07 Evaluation
.\tools\n8n-api-evaluation.ps1 `
    -Action SyncEvaluation `
    -KeyVaultName $KeyVaultName
