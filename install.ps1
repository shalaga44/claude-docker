$ErrorActionPreference = 'Stop'

$Repo = 'shalaga44/claude-docker'
$Branch = 'main'
$InstallDir = if ($env:CLAUDE_DOCKER_HOME) { $env:CLAUDE_DOCKER_HOME } else { Join-Path $env:LOCALAPPDATA 'claude-docker' }
$Files = @('Dockerfile', 'claude-docker.ps1', 'claude-docker.cmd')
$Uninstall = ($args -contains '--uninstall') -or ($args -contains '-Uninstall') -or [bool]$env:CLAUDE_DOCKER_UNINSTALL

function Get-UserPathParts {
    $p = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not $p) { return @() }
    return @($p -split ';' | Where-Object { $_ })
}

if ($Uninstall) {
    foreach ($f in $Files + @('.empty')) {
        $target = Join-Path $InstallDir $f
        if (Test-Path -LiteralPath $target -PathType Leaf) { Remove-Item -LiteralPath $target }
    }
    if ((Test-Path -LiteralPath $InstallDir) -and -not (Get-ChildItem -LiteralPath $InstallDir -Force)) {
        Remove-Item -LiteralPath $InstallDir
    }
    $kept = @(Get-UserPathParts | Where-Object { $_.TrimEnd('\') -ine $InstallDir.TrimEnd('\') })
    [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
    Write-Host 'claude-docker removed.'
    Write-Host "Left in place: docker image 'claude-code' and docker volume 'claude-code-config'."
    Write-Host 'Remove them with: docker rmi claude-code; docker volume rm claude-code-config'
    return
}

$SrcDir = $null
if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'claude-docker.ps1')) -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Dockerfile'))) {
    $SrcDir = $PSScriptRoot
}

New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
$InstallDir = (Resolve-Path -LiteralPath $InstallDir).ProviderPath

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
foreach ($f in $Files) {
    $dest = Join-Path $InstallDir $f
    if ($SrcDir) {
        if ($SrcDir.TrimEnd('\') -ine $InstallDir.TrimEnd('\')) {
            Copy-Item -LiteralPath (Join-Path $SrcDir $f) -Destination $dest -Force
        }
    } else {
        Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/$Repo/$Branch/$f" -OutFile $dest
    }
}

$parts = Get-UserPathParts
if (-not ($parts | Where-Object { $_.TrimEnd('\') -ieq $InstallDir.TrimEnd('\') })) {
    [Environment]::SetEnvironmentVariable('Path', (($parts + $InstallDir) -join ';'), 'User')
    Write-Host "Added $InstallDir to your user PATH - open a new terminal for it to take effect."
}
if (-not (($env:Path -split ';') | Where-Object { $_.TrimEnd('\') -ieq $InstallDir.TrimEnd('\') })) {
    $env:Path = "$env:Path;$InstallDir"
}

Write-Host "Installed to $InstallDir"
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Host 'Warning: docker not found - install Docker Desktop before running claude-docker.'
}
Write-Host 'Next: cd into a project and run: claude-docker'
