$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$scriptsDirectory = Join-Path $repoRoot 'scripts'
$setupScript = Join-Path $scriptsDirectory 'setup-rmz-container.ps1'
$tempDirectory = Join-Path ([System.IO.Path]::GetTempPath()) (
    'rmz-container-tests-' + [System.Guid]::NewGuid().ToString('N')
)
$profilePath = Join-Path $tempDirectory 'Microsoft.PowerShell_profile.ps1'
$workingDirectory = Join-Path $tempDirectory 'working directory outside repository'
$initialLocation = Get-Location
$devcontainerDirectory = Join-Path $repoRoot '.devcontainer'
$composeFile = Join-Path $devcontainerDirectory 'compose.yaml'
$workspaceFolder = "/workspace/$([System.IO.Path]::GetFileName($repoRoot))"
$composePrefix = "compose --project-name rmz-container --file $composeFile"
$usage = 'Usage: rmz-container [--recreate | --update | --stop | --down]'
$psCall = "$composePrefix ps --all --quiet workspace|$repoRoot"
$initCall = "$composePrefix exec -T --workdir $workspaceFolder workspace bash provision/copilot-init.sh|$repoRoot"
$shellCall = "$composePrefix exec --interactive --tty --workdir /workspace workspace /bin/bash|$repoRoot"
$global:DockerCalls = [System.Collections.Generic.List[string]]::new()
$global:DockerContainerId = ''
$global:DockerPsExitCode = 0
$global:DockerStartExitCode = 0
$global:DockerBuildExitCode = 0
$global:DockerUpExitCode = 0
$global:DockerInitExitCode = 0
$global:DockerExecExitCode = 0
$global:DockerStopExitCode = 0
$global:DockerDownExitCode = 0

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if (-not $Condition) {
        throw $Message
    }
}

function Assert-Equal {
    param(
        [string]$Expected,
        [string]$Actual,
        [string]$Message
    )

    if ($Expected -cne $Actual) {
        throw "$Message Expected '$Expected'; got '$Actual'."
    }
}

function Assert-Calls {
    param(
        [string[]]$Expected,
        [string]$Message
    )

    Assert-Equal ($Expected -join "`n") ($global:DockerCalls -join "`n") $Message
}

function Assert-Throws {
    param(
        [scriptblock]$Action,
        [string]$Message
    )

    $thrown = $false
    try {
        & $Action
    }
    catch {
        $thrown = $true
    }
    Assert-True $thrown $Message
}

function docker {
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        [string[]]$DockerArguments
    )

    if ($DockerArguments.Count -eq 0) {
        throw 'The launcher called docker without arguments.'
    }

    [void]$global:DockerCalls.Add(
        "$($DockerArguments -join ' ')|$((Get-Location).Path)"
    )
    $global:LASTEXITCODE = 0
    if ($DockerArguments -contains 'provision/copilot-init.sh') {
        $global:LASTEXITCODE = $global:DockerInitExitCode
    }
    elseif ($DockerArguments -contains 'ps') {
        if ($global:DockerContainerId) {
            Write-Output $global:DockerContainerId
        }
        $global:LASTEXITCODE = $global:DockerPsExitCode
    }
    elseif ($DockerArguments -contains 'start') {
        $global:LASTEXITCODE = $global:DockerStartExitCode
    }
    elseif ($DockerArguments -contains 'build') {
        $global:LASTEXITCODE = $global:DockerBuildExitCode
    }
    elseif ($DockerArguments -contains 'up') {
        $global:LASTEXITCODE = $global:DockerUpExitCode
    }
    elseif ($DockerArguments -contains 'exec') {
        $global:LASTEXITCODE = $global:DockerExecExitCode
    }
    elseif ($DockerArguments -contains 'stop') {
        $global:LASTEXITCODE = $global:DockerStopExitCode
    }
    elseif ($DockerArguments -contains 'down') {
        $global:LASTEXITCODE = $global:DockerDownExitCode
    }
}

try {
    New-Item -ItemType Directory -Path $tempDirectory | Out-Null
    New-Item -ItemType Directory -Path $workingDirectory | Out-Null
    [System.IO.File]::WriteAllText(
        $profilePath,
        "# existing profile setting`r`n",
        [System.Text.UTF8Encoding]::new($true)
    )

    & $setupScript -ProfilePath $profilePath | Out-Null
    & $setupScript -ProfilePath $profilePath | Out-Null
    $profileContents = [System.IO.File]::ReadAllText($profilePath)
    Assert-True ($profileContents.Contains('# existing profile setting')) `
        'The setup script must preserve existing PowerShell profile content.'
    Assert-Equal '1' (
        [System.Text.RegularExpressions.Regex]::Matches(
            $profileContents,
            [System.Text.RegularExpressions.Regex]::Escape(
                '# >>> rmz-container setup >>>'
            )
        ).Count.ToString()
    ) 'The setup script must not duplicate its profile block.'

    $newProfileDirectory = Join-Path $tempDirectory 'new-profile'
    $newProfilePath = Join-Path $newProfileDirectory 'profile.ps1'
    & $setupScript -ProfilePath $newProfilePath | Out-Null
    Assert-True (Test-Path -LiteralPath $newProfilePath -PathType Leaf) `
        'The setup script must create a missing profile and its directory.'

    $incompleteProfilePath = Join-Path $tempDirectory 'incomplete-profile.ps1'
    $incompleteProfile = "# >>> rmz-container setup >>>`r`n"
    [System.IO.File]::WriteAllText(
        $incompleteProfilePath,
        $incompleteProfile,
        [System.Text.UTF8Encoding]::new($true)
    )
    $incompleteProfileThrown = $false
    try {
        & $setupScript -ProfilePath $incompleteProfilePath | Out-Null
    }
    catch {
        $incompleteProfileThrown = $true
    }
    Assert-True $incompleteProfileThrown `
        'The setup script must reject an incomplete managed profile block.'
    Assert-Equal $incompleteProfile `
        ([System.IO.File]::ReadAllText($incompleteProfilePath)) `
        'The setup script must preserve a profile with an incomplete block.'

    . $profilePath
    Push-Location -LiteralPath $workingDirectory
    try {
        # No container yet: create it (building only what the definition needs), initialize, open a shell.
        $global:DockerContainerId = ''
        rmz-container
        Assert-Calls @(
            $psCall
            "$composePrefix up --detach --build|$repoRoot"
            $initCall
            $shellCall
        ) 'PRD-011: Without a container, the command must create it from outside the repository, initialize Copilot, and open a shell in /workspace.'
        Assert-Equal $workingDirectory (Get-Location).Path `
            'The launcher must restore the caller location.'

        # Existing container: only start it if needed and attach another shell.
        $global:DockerCalls.Clear()
        $global:DockerContainerId = '0123456789ab'
        rmz-container
        Assert-Calls @(
            $psCall
            "$composePrefix start workspace|$repoRoot"
            $shellCall
        ) 'PRD-011: With an existing container, the command must start it and open another shell without rebuilding, recreating, or reinitializing it.'
        Assert-Equal $workingDirectory (Get-Location).Path `
            'The launcher must restore the caller location after reusing a container.'

        $global:DockerCalls.Clear()
        rmz-container --recreate
        Assert-Calls @(
            "$composePrefix up --detach --build --force-recreate|$repoRoot"
            $initCall
            $shellCall
        ) 'PRD-011: The --recreate option must rebuild the image from cache, recreate the container, initialize Copilot, and open a shell.'

        $global:DockerCalls.Clear()
        rmz-container --update
        Assert-Calls @(
            "$composePrefix build --pull --no-cache workspace|$repoRoot"
            "$composePrefix up --detach --force-recreate|$repoRoot"
            $initCall
            $shellCall
        ) 'PRD-011: The --update option must rebuild the image without cache to update its tools, recreate the container, initialize Copilot, and open a shell.'

        $global:DockerCalls.Clear()
        rmz-container --stop
        Assert-Calls @("$composePrefix stop|$repoRoot") `
            'PRD-011: The --stop option must stop the container from the repository without opening a shell.'

        $global:DockerCalls.Clear()
        rmz-container --down
        Assert-Calls @("$composePrefix down|$repoRoot") `
            'PRD-011: The --down option must stop and remove the container without opening a shell.'

        $global:DockerCalls.Clear()
        $global:DockerPsExitCode = 47
        Assert-Throws { rmz-container } 'The launcher must report a failed container lookup.'
        Assert-Calls @($psCall) 'A failed container lookup must not run additional Docker commands.'
        Assert-Equal $workingDirectory (Get-Location).Path `
            'The launcher must restore the caller location after the lookup fails.'
        $global:DockerPsExitCode = 0

        $global:DockerCalls.Clear()
        $global:DockerStartExitCode = 53
        Assert-Throws { rmz-container } 'The launcher must report a failed start of an existing container.'
        Assert-Calls @($psCall, "$composePrefix start workspace|$repoRoot") `
            'A failed start of an existing container must not open a shell.'
        $global:DockerStartExitCode = 0

        $global:DockerCalls.Clear()
        $global:DockerContainerId = ''
        $global:DockerUpExitCode = 37
        Assert-Throws { rmz-container } 'The launcher must report a failed container creation.'
        Assert-Calls @($psCall, "$composePrefix up --detach --build|$repoRoot") `
            'A failed container creation must not initialize Copilot or open a shell.'
        Assert-Equal $workingDirectory (Get-Location).Path `
            'The launcher must restore the caller location after startup fails.'

        $global:DockerCalls.Clear()
        Assert-Throws { rmz-container --recreate } 'The launcher must report a failed recreation.'
        Assert-Equal '1' $global:DockerCalls.Count.ToString() `
            'A failed recreation must not initialize Copilot or open a shell.'

        $global:DockerCalls.Clear()
        Assert-Throws { rmz-container --update } 'The launcher must report a failed recreation after an update.'
        Assert-Equal '2' $global:DockerCalls.Count.ToString() `
            'A failed recreation after an update must not initialize Copilot or open a shell.'
        $global:DockerUpExitCode = 0

        $global:DockerCalls.Clear()
        $global:DockerBuildExitCode = 59
        Assert-Throws { rmz-container --update } 'The launcher must report a failed image update.'
        Assert-Calls @("$composePrefix build --pull --no-cache workspace|$repoRoot") `
            'A failed image update must not recreate the container.'
        $global:DockerBuildExitCode = 0

        $global:DockerCalls.Clear()
        $global:DockerInitExitCode = 31
        Assert-Throws { rmz-container } 'The launcher must report failed Copilot initialization.'
        Assert-Equal '3' $global:DockerCalls.Count.ToString() `
            'A failed Copilot initialization must not open an interactive shell.'
        $global:DockerInitExitCode = 0

        $global:DockerCalls.Clear()
        $global:DockerStopExitCode = 41
        Assert-Throws { rmz-container --stop } 'The launcher must report a failed container stop.'
        Assert-Equal '1' $global:DockerCalls.Count.ToString() `
            'A failed stop must not run additional Docker commands.'
        $global:DockerStopExitCode = 0

        $global:DockerCalls.Clear()
        $global:DockerDownExitCode = 43
        Assert-Throws { rmz-container --down } 'The launcher must report a failed container removal.'
        Assert-Equal '1' $global:DockerCalls.Count.ToString() `
            'A failed removal must not run additional Docker commands.'
        $global:DockerDownExitCode = 0

        $global:DockerCalls.Clear()
        $global:DockerContainerId = '0123456789ab'
        $global:DockerExecExitCode = 29
        rmz-container
        Assert-Equal '3' $global:DockerCalls.Count.ToString() `
            'The launcher must not treat an interactive shell exit as a startup failure.'
        $global:DockerExecExitCode = 0

        $global:DockerCalls.Clear()
        $legacyOptionThrown = $false
        $legacyOptionMessage = ''
        try {
            rmz-container --off
        }
        catch {
            $legacyOptionThrown = $true
            $legacyOptionMessage = $_.Exception.Message
        }
        Assert-True $legacyOptionThrown `
            'PRD-011: The removed --off option must be rejected.'
        Assert-Equal $usage $legacyOptionMessage `
            'The usage text must list the supported options.'
        Assert-Equal '0' $global:DockerCalls.Count.ToString() `
            'The removed --off option must not run Docker.'

        $global:DockerCalls.Clear()
        Assert-Throws { rmz-container --unknown } 'The launcher must reject unknown options.'
        Assert-Equal '0' $global:DockerCalls.Count.ToString() `
            'An invalid option must not run Docker.'

        Assert-Throws { rmz-container --stop --down } `
            'The launcher must reject multiple lifecycle options.'
        Assert-Throws { rmz-container --recreate --update } `
            'The launcher must reject combining --recreate and --update.'
        Assert-Equal '0' $global:DockerCalls.Count.ToString() `
            'Multiple options must not run Docker.'
    }
    finally {
        Pop-Location
    }
}
finally {
    $global:LASTEXITCODE = 0
    Set-Location -LiteralPath $initialLocation.Path
    if (Test-Path -LiteralPath $tempDirectory) {
        Remove-Item -LiteralPath $tempDirectory -Recurse -Force
    }
}
