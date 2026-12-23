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
    Set-Content -LiteralPath $Lock -Value 'installing' -Encoding ASCII
    Start-Sleep -Seconds 2
    $process = Start-Process -FilePath $Installer -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /RESTARTEXITCODE=10' -WindowStyle Hidden -PassThru
    # Keep the process handle available for the exit code in Windows PowerShell.
    $null = $process.Handle
    # Wait for Setup itself, not for a process tree that can outlive Setup.
    Add-Content -LiteralPath $Log "[$(Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz')] Waiting for the system installer" -Encoding UTF8 -ErrorAction SilentlyContinue
    $ticks = 0
    while (-not $process.WaitForExit(10000)) {
        $ticks++
        Set-Content -LiteralPath $Lock -Value 'installing' -Encoding ASCII -ErrorAction SilentlyContinue
        if ($ticks -eq 9) {
            Add-Content -LiteralPath $Log "[$(Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz')] System installer is still running" -Encoding UTF8 -ErrorAction SilentlyContinue
        }
    }
    $exitCode = $process.ExitCode
} finally {
    try {
        if ($exitCode -eq 0) {
            Add-Content -LiteralPath $Log "[$(Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz')] Installation complete" -Encoding UTF8
            Remove-Item -LiteralPath $Result -ErrorAction SilentlyContinue
        } else {
            Add-Content -LiteralPath $Log "[$(Get-Date -Format 'yyyy-MM-ddTHH:mm:sszzz')] Installation failed with exit code: $exitCode" -Encoding UTF8
            Set-Content -LiteralPath $Result "system update install failed (exit $exitCode)" -Encoding UTF8
            # Setup restores the previous service on rollback. A service that
            # was running this update may still be stopped on an early error.
            Start-Service -Name Ackwrap -ErrorAction SilentlyContinue
        }
    } finally {
        Remove-Item -LiteralPath $Package,$PSCommandPath,$Lock -ErrorAction SilentlyContinue
    }
}
exit $exitCode
