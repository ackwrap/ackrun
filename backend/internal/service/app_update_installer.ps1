param(
    [Parameter(Mandatory=$true)][string]$Package,
    [Parameter(Mandatory=$true)][string]$Log,
    [Parameter(Mandatory=$true)][string]$Result,
    [Parameter(Mandatory=$true)][string]$Lock,
    [Parameter(Mandatory=$true)][string]$Installer
)

$ErrorActionPreference = 'Stop'
$exitCode = 1
try {
    Add-Content -LiteralPath $Log "[$(Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz')] Installation script started" -Encoding UTF8
    Start-Sleep -Seconds 2
    $process = Start-Process -FilePath $Installer -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /RESTARTEXITCODE=10' -Wait -PassThru
    $exitCode = $process.ExitCode
} finally {
    try {
        if ($exitCode -eq 0) {
            Add-Content -LiteralPath $Log "[$(Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz')] Installation complete" -Encoding UTF8
            Remove-Item -LiteralPath $Result -ErrorAction SilentlyContinue
        } else {
            Add-Content -LiteralPath $Log "[$(Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz')] Installation failed with exit code: $exitCode" -Encoding UTF8
            Set-Content -LiteralPath $Result "system update install failed (exit $exitCode)" -Encoding UTF8
            Start-Service -Name Ackwrap -ErrorAction SilentlyContinue
        }
    } finally {
        Remove-Item -LiteralPath $Package,$Lock,$PSCommandPath -ErrorAction SilentlyContinue
    }
}
exit $exitCode
