$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$composeDirectory = Join-Path $repoRoot '.devcontainer'
$composeFile = Join-Path $composeDirectory 'compose.yaml'
$workspaceFolder = "/workspace/$([System.IO.Path]::GetFileName($repoRoot))"
$serviceName = 'workspace'

$recreateRequested = $args.Count -eq 1 -and $args[0] -ceq '--recreate'
$updateRequested = $args.Count -eq 1 -and $args[0] -ceq '--update'
$stopRequested = $args.Count -eq 1 -and $args[0] -ceq '--stop'
$downRequested = $args.Count -eq 1 -and $args[0] -ceq '--down'
if (
    $args.Count -gt 0 -and
    -not ($recreateRequested -or $updateRequested -or $stopRequested -or $downRequested)
) {
    throw 'Usage: rmz-container [--recreate | --update | --stop | --down]'
}
if (-not (Test-Path -LiteralPath $composeFile -PathType Leaf)) {
    throw "Docker Compose configuration was not found at '$composeFile'."
}

$composePrefix = @(
    'compose'
    '--project-name'
    'rmz-container'
    '--file'
    $composeFile
)

function Invoke-Compose {
    param(
        [string[]]$ComposeArguments,
        [string]$FailureMessage
    )

    $dockerArguments = $composePrefix + $ComposeArguments
    & docker @dockerArguments
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "$FailureMessage failed with exit code $exitCode."
    }
}

Push-Location -LiteralPath $repoRoot
try {
    if ($stopRequested) {
        Invoke-Compose @('stop') 'docker compose stop'
    }
    elseif ($downRequested) {
        Invoke-Compose @('down') 'docker compose down'
    }
    else {
        # Only --recreate and --update replace a container; a missing one is created,
        # and an existing one is reused so shells already running in it keep running.
        $containerCreated = $true
        if ($updateRequested) {
            Invoke-Compose @('build', '--pull', '--no-cache', $serviceName) 'docker compose build'
            Invoke-Compose @('up', '--detach', '--force-recreate') 'docker compose up'
        }
        elseif ($recreateRequested) {
            Invoke-Compose @('up', '--detach', '--build', '--force-recreate') 'docker compose up'
        }
        else {
            $dockerArguments = $composePrefix + @('ps', '--all', '--quiet', $serviceName)
            $containerId = (& docker @dockerArguments | Out-String).Trim()
            $psExitCode = $LASTEXITCODE
            if ($psExitCode -ne 0) {
                throw "docker compose ps failed with exit code $psExitCode."
            }

            if ($containerId) {
                $containerCreated = $false
                Invoke-Compose @('start', $serviceName) 'docker compose start'
            }
            else {
                Invoke-Compose @('up', '--detach', '--build') 'docker compose up'
            }
        }

        if ($containerCreated) {
            Invoke-Compose @(
                'exec'
                '-T'
                '--workdir'
                $workspaceFolder
                $serviceName
                'bash'
                'provision/copilot-init.sh'
            ) 'Copilot initialization'
        }

        $dockerArguments = $composePrefix + @(
            'exec'
            '--interactive'
            '--tty'
            '--workdir'
            '/workspace'
            $serviceName
            '/bin/bash'
        )
        & docker @dockerArguments
    }
}
finally {
    Pop-Location
}
