$ErrorActionPreference = 'Stop'

function Note([string]$m) { [Console]::Error.WriteLine($m) }
function Fail([string]$m) { [Console]::Error.WriteLine($m); exit 1 }

function Invoke-DockerQuiet {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $out = & docker @args 2>$null; return $out }
    finally { $ErrorActionPreference = $prev }
}

$Image  = if ($env:CLAUDE_DOCKER_IMAGE)  { $env:CLAUDE_DOCKER_IMAGE }  else { 'claude-code' }
$Volume = if ($env:CLAUDE_DOCKER_VOLUME) { $env:CLAUDE_DOCKER_VOLUME } else { 'claude-code-config' }
$ConfDir = Join-Path $env:APPDATA 'claude-docker'
$SetupFile = Join-Path $ConfDir 'setup.sh'
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

function Get-ContainerName([string]$path) {
    $leaf = [IO.Path]::GetFileName($path.TrimEnd('\'))
    $base = ($leaf -replace '[^A-Za-z0-9_.-]', '-') -replace '^[^A-Za-z0-9]+', ''
    if (-not $base) { $base = 'project' }
    return "claude-$base"
}

function Assert-Docker {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Fail 'claude-docker: docker not found. Install Docker Desktop and retry.'
    }
    $null = Invoke-DockerQuiet info
    if ($LASTEXITCODE -ne 0) {
        Fail "claude-docker: Docker isn't running (or isn't reachable). Start Docker Desktop and retry."
    }
}

function Read-Setup {
    if (Test-Path -LiteralPath $SetupFile) { return [IO.File]::ReadAllText($SetupFile) }
    return ''
}

function Write-Setup([string]$text) {
    New-Item -ItemType Directory -Path $ConfDir -Force | Out-Null
    [IO.File]::WriteAllText($SetupFile, $text.Replace("`r`n", "`n"), $Utf8NoBom)
}

function Initialize-Image([bool]$Verbose) {
    if ($env:CLAUDE_DOCKER_IMAGE) { return $true }
    $dockerfile = Join-Path $PSScriptRoot 'Dockerfile'
    if (-not (Test-Path -LiteralPath $dockerfile)) {
        Fail "claude-docker: no Dockerfile next to the script ($PSScriptRoot)."
    }
    $setup = Read-Setup
    $dfText = [IO.File]::ReadAllText($dockerfile)
    $sha = [Security.Cryptography.SHA256]::Create()
    $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($dfText + "`n" + $setup))
    $want = (($bytes | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 16)

    $have = ''
    $labelsJson = Invoke-DockerQuiet image inspect --format '{{json .Config.Labels}}' $Image
    $exists = ($LASTEXITCODE -eq 0)
    if ($exists -and $labelsJson) {
        $labels = ([string]$labelsJson) | ConvertFrom-Json
        if ($labels -and $labels.PSObject.Properties['claude-docker.sha']) {
            $have = [string]$labels.'claude-docker.sha'
        }
    }
    if (-not $env:CLAUDE_DOCKER_REBUILD -and $have -eq $want) { return $true }

    if (-not $exists) {
        Note "claude-docker: image '$Image' not found - building it (first run takes a minute)..."
    } else {
        Note "claude-docker: rebuilding image '$Image'..."
    }

    $tmp = [IO.Path]::GetTempPath()
    $ctx = Join-Path $tmp ('claude-docker-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $ctx | Out-Null
    Copy-Item -LiteralPath $dockerfile -Destination (Join-Path $ctx 'Dockerfile')
    [IO.File]::WriteAllText((Join-Path $ctx 'setup.sh'), $setup, $Utf8NoBom)

    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    if ($Verbose) {
        & docker build --label "claude-docker.sha=$want" -t $Image $ctx | Out-Host
    } else {
        & docker build -q --label "claude-docker.sha=$want" -t $Image $ctx | Out-Null
    }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev

    if ($ctx.StartsWith($tmp, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $ctx)) {
        Remove-Item -LiteralPath $ctx -Recurse -Force
    }
    if ($code -ne 0) {
        Note "claude-docker: image build failed. Saved setup commands: $SetupFile (see: claude-docker install, claude-docker install --clear)."
        return $false
    }
    return $true
}

$Rest = @($args)

if ($Rest.Count -gt 0 -and $Rest[0] -ceq 'install') {
    $cmd = @($Rest | Select-Object -Skip 1)
    if ($env:CLAUDE_DOCKER_IMAGE) {
        Fail "claude-docker: 'install' only works with the built-in image (unset CLAUDE_DOCKER_IMAGE)."
    }
    if ($cmd.Count -eq 0) {
        $current = Read-Setup
        if ($current) { Write-Host $current.TrimEnd() }
        else { Write-Host 'Nothing installed yet. Example: claude-docker install apt-get install -y default-jdk-headless' }
        exit 0
    }
    if ($cmd[0] -eq '--clear') {
        if (Test-Path -LiteralPath $SetupFile) { Remove-Item -LiteralPath $SetupFile }
        Write-Host 'Cleared. The image is rebuilt without them on the next launch.'
        exit 0
    }
    Assert-Docker
    $prevText = Read-Setup
    $line = ($cmd -join ' ')
    Write-Setup ($prevText + $line + "`n")
    Note "claude-docker: adding to the image: $line"
    if (-not (Initialize-Image $true)) {
        if ($prevText) { Write-Setup $prevText }
        elseif (Test-Path -LiteralPath $SetupFile) { Remove-Item -LiteralPath $SetupFile }
        Fail 'claude-docker: that command failed during the build, so it was not saved.'
    }
    Note "claude-docker: done - it's now part of the image."
    exit 0
}

if ($Rest.Count -gt 0 -and $Rest[0] -ceq 'exec') {
    $cmd = @($Rest | Select-Object -Skip 1)
    Assert-Docker
    $name = Get-ContainerName ((Get-Location).ProviderPath)
    $names = @(Invoke-DockerQuiet ps --format '{{.Names}}')
    $cid = $names | Where-Object { $_ -match ('^' + [regex]::Escape($name) + '(-[0-9]+)?$') } | Select-Object -First 1
    if (-not $cid) {
        Fail "claude-docker: no running session for $((Get-Location).ProviderPath). Start 'claude-docker' here in another terminal first."
    }
    if ($cmd.Count -eq 0) { $cmd = @('bash') }
    $ttyFlag = if ([Console]::IsInputRedirected) { '-i' } else { '-it' }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    if ($cmd[0] -eq 'apt' -or $cmd[0] -eq 'apt-get') {
        & docker exec -u root $cid apt-get update -qq | Out-Null
    }
    & docker exec $ttyFlag -u root $cid @cmd
    exit $LASTEXITCODE
}

$Project = (Get-Location).ProviderPath
if ($Rest.Count -gt 0 -and (Test-Path -LiteralPath ([string]$Rest[0]) -PathType Container)) {
    $Project = (Resolve-Path -LiteralPath ([string]$Rest[0])).ProviderPath
    $Rest = @($Rest | Select-Object -Skip 1)
}
$Project = [IO.Path]::GetFullPath($Project)
$ProjectTrim = $Project.TrimEnd('\')

$blocked = @(
    [IO.Path]::GetPathRoot($Project).TrimEnd('\'),
    $env:USERPROFILE,
    (Join-Path $env:USERPROFILE 'Documents'),
    (Join-Path $env:USERPROFILE 'Desktop'),
    (Join-Path $env:USERPROFILE 'AppData'),
    $env:windir,
    $env:ProgramFiles,
    ${env:ProgramFiles(x86)}
) | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') }
foreach ($b in $blocked) {
    if ($ProjectTrim -ieq $b) { Fail "Refusing to mount '$Project' - cd into a specific project first." }
}

$ExtraMounts = New-Object 'System.Collections.Generic.List[string]'
$PassArgs = New-Object 'System.Collections.Generic.List[string]'

function Add-ExtraDir([string]$spec) {
    $readOnly = $true
    if ($spec -match ':rw$') { $readOnly = $false; $spec = $spec.Substring(0, $spec.Length - 3) }
    elseif ($spec -match ':ro$') { $spec = $spec.Substring(0, $spec.Length - 3) }
    if (-not (Test-Path -LiteralPath $spec -PathType Container)) { return $false }
    $hostPath = [IO.Path]::GetFullPath((Resolve-Path -LiteralPath $spec).ProviderPath).TrimEnd('\')
    if ($hostPath -notmatch '^[A-Za-z]:\\') {
        Fail "claude-docker: can't mount '$hostPath' (only drive-letter paths are supported)."
    }
    $rootOfDrive = [IO.Path]::GetPathRoot($hostPath).TrimEnd('\')
    if ($hostPath -ieq $rootOfDrive -or ($blocked | Where-Object { $hostPath -ieq $_ })) {
        Fail "Refusing to mount '$hostPath' - too broad. Pick a specific folder."
    }
    if ($hostPath.Contains(',')) { Fail "claude-docker: can't mount '$hostPath' (name contains ',')." }
    $containerPath = '/mnt/host/' + $hostPath.Substring(0, 1).ToLower() + $hostPath.Substring(2).Replace('\', '/')
    $opts = "type=bind,source=$hostPath,target=$containerPath"
    if ($readOnly) { $opts += ',readonly' }
    $ExtraMounts.Add('--mount')
    $ExtraMounts.Add($opts)
    $PassArgs.Add($containerPath)
    $mode = if ($readOnly) { 'ro' } else { 'rw' }
    Note "claude-docker: mounted $hostPath at $containerPath ($mode)"
    return $true
}

$inArgs = @($Rest)
$i = 0
while ($i -lt $inArgs.Count) {
    $a = [string]$inArgs[$i]
    if ($a -eq '--add-dir') {
        $PassArgs.Add('--add-dir')
        $i++
        while ($i -lt $inArgs.Count -and (Add-ExtraDir ([string]$inArgs[$i]))) { $i++ }
    } elseif ($a.StartsWith('--add-dir=')) {
        $PassArgs.Add('--add-dir')
        if (-not (Add-ExtraDir $a.Substring(10))) { Fail "claude-docker: --add-dir: '$($a.Substring(10))' is not a directory." }
        $i++
    } else {
        $PassArgs.Add($a)
        $i++
    }
}
$Rest = @($PassArgs)

Assert-Docker
if (-not (Initialize-Image $false)) { exit 1 }

$HideArgs = New-Object 'System.Collections.Generic.List[string]'
$HideDirs = New-Object 'System.Collections.Generic.List[string]'
$HideFiles = New-Object 'System.Collections.Generic.List[string]'
$Seen = @{}
$script:Entries = $null
$rulesRead = 0

function Get-Entries {
    if ($null -ne $script:Entries) { return $script:Entries }
    $list = New-Object System.Collections.ArrayList
    $skip = @('node_modules', '.git', 'Pods', 'DerivedData', '.gradle')
    $stack = New-Object System.Collections.Stack
    $stack.Push($Project)
    while ($stack.Count -gt 0) {
        $dir = [string]$stack.Pop()
        try { $items = [IO.Directory]::GetFileSystemEntries($dir) } catch { continue }
        foreach ($p in $items) {
            try { $attr = [IO.File]::GetAttributes($p) } catch { continue }
            if (($attr -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $name = [IO.Path]::GetFileName($p)
            $rel = $p.Substring($ProjectTrim.Length).TrimStart('\', '/').Replace('\', '/')
            if (($attr -band [IO.FileAttributes]::Directory) -ne 0) {
                if ($skip -contains $name) { continue }
                [void]$list.Add(@{ Rel = $rel; Name = $name; IsDir = $true })
                $stack.Push($p)
            } else {
                [void]$list.Add(@{ Rel = $rel; Name = $name; IsDir = $false })
            }
        }
    }
    $script:Entries = $list
    return $list
}

function ConvertTo-GlobRegex([string]$glob) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('^')
    $i = 0
    while ($i -lt $glob.Length) {
        $c = $glob[$i]
        if ($c -eq '*') {
            if (($i + 1) -lt $glob.Length -and $glob[$i + 1] -eq '*') {
                [void]$sb.Append('.*')
                $i += 2
                continue
            }
            [void]$sb.Append('[^/]*')
        } elseif ($c -eq '?') {
            [void]$sb.Append('[^/]')
        } else {
            [void]$sb.Append([regex]::Escape([string]$c))
        }
        $i++
    }
    [void]$sb.Append('$')
    return $sb.ToString()
}

function Add-Hide([string]$rel) {
    if ($rel.Contains(',')) {
        Fail "claude-docker: can't hide '$rel' (name contains ','). Rename it or set CLAUDE_DOCKER_NO_HIDE=1."
    }
    if ($Seen.ContainsKey($rel)) { return }
    $Seen[$rel] = $true
    $full = Join-Path $Project ($rel.Replace('/', '\'))
    $item = Get-Item -LiteralPath $full -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        Note "claude-docker: skipping symlink '$rel' (can't safely hide a symlink)."
        return
    }
    if ($item.PSIsContainer) { $HideDirs.Add($rel) } else { $HideFiles.Add($rel) }
}

function Hide-Pattern([string]$pat) {
    $pat = $pat.Replace('\', '/')
    if ($pat.StartsWith('./')) { $pat = $pat.Substring(2) }
    if ($pat.StartsWith('/') -or $pat.StartsWith('~') -or $pat -match '^[A-Za-z]:') {
        Note "claude-docker: skipping '$pat' (outside the project)."
        return
    }
    $pat = $pat.TrimEnd('/')
    if ($pat.EndsWith('/**')) { $pat = $pat.Substring(0, $pat.Length - 3) }
    $pat = $pat.TrimEnd('/')
    if ($pat -eq '' -or $pat.Contains('..')) { return }

    if ($pat.StartsWith('**/')) {
        $rest = $pat.Substring(3)
        if (-not $rest.Contains('/')) {
            $rx = ConvertTo-GlobRegex $rest
            foreach ($e in (Get-Entries)) {
                if (-not $e.IsDir -and $e.Name -imatch $rx) { Add-Hide $e.Rel }
            }
        } else {
            $rx = '^(.*/)?' + (ConvertTo-GlobRegex $rest).Substring(1)
            foreach ($e in (Get-Entries)) {
                if (-not $e.IsDir -and $e.Rel -imatch $rx) { Add-Hide $e.Rel }
            }
        }
    } elseif ($pat.Contains('**')) {
        $rx = ConvertTo-GlobRegex $pat
        foreach ($e in (Get-Entries)) {
            if (-not $e.IsDir -and $e.Rel -imatch $rx) { Add-Hide $e.Rel }
        }
    } elseif ($pat.Contains('*') -or $pat.Contains('?')) {
        $rx = ConvertTo-GlobRegex $pat
        foreach ($e in (Get-Entries)) {
            if ($e.Rel -imatch $rx) { Add-Hide $e.Rel }
        }
    } else {
        $full = Join-Path $Project ($pat.Replace('/', '\'))
        if (Test-Path -LiteralPath $full) { Add-Hide $pat }
    }
}

if (-not $env:CLAUDE_DOCKER_NO_HIDE) {
    $settingsFiles = @(
        (Join-Path $Project '.claude\settings.json'),
        (Join-Path $Project '.claude\settings.local.json'),
        (Join-Path $env:USERPROFILE '.claude\settings.json')
    )
    foreach ($sf in $settingsFiles) {
        if (-not (Test-Path -LiteralPath $sf -PathType Leaf)) { continue }
        try {
            $cfg = Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json
        } catch {
            Fail "claude-docker: couldn't parse $sf - refusing to start without knowing your deny rules."
        }
        $deny = $null
        if ($cfg -and $cfg.permissions) { $deny = $cfg.permissions.deny }
        foreach ($rule in @($deny)) {
            if ($rule -is [string] -and $rule -match '^Read\((.*)\)$') {
                Hide-Pattern $Matches[1]
                $rulesRead++
            }
        }
        if ($sf.StartsWith((Join-Path $Project '.claude'), [StringComparison]::OrdinalIgnoreCase)) {
            $HideArgs.Add('--mount')
            $HideArgs.Add("type=bind,source=$sf,target=/workspace/.claude/$([IO.Path]::GetFileName($sf)),readonly")
        }
    }

    $emptyFile = Join-Path $PSScriptRoot '.empty'
    if ($HideFiles.Count -gt 0 -and -not (Test-Path -LiteralPath $emptyFile)) {
        New-Item -ItemType File -Path $emptyFile -Force | Out-Null
    }

    $hiddenDirs = 0
    $hiddenFiles = 0
    foreach ($d in $HideDirs) {
        $nested = $false
        foreach ($o in $HideDirs) {
            if ($d -ne $o -and $d.StartsWith("$o/", [StringComparison]::OrdinalIgnoreCase)) { $nested = $true }
        }
        if ($nested) { continue }
        $HideArgs.Add('--tmpfs')
        $HideArgs.Add("/workspace/${d}:ro")
        $hiddenDirs++
    }
    foreach ($f in $HideFiles) {
        $nested = $false
        foreach ($o in $HideDirs) {
            if ($f.StartsWith("$o/", [StringComparison]::OrdinalIgnoreCase)) { $nested = $true }
        }
        if ($nested) { continue }
        $HideArgs.Add('--mount')
        $HideArgs.Add("type=bind,source=$emptyFile,target=/workspace/$f,readonly")
        $hiddenFiles++
    }
    Note "claude-docker: $rulesRead Read-deny rule(s) -> hiding $hiddenFiles file(s) and $hiddenDirs dir(s) from the container."
}

$name = Get-ContainerName $ProjectTrim
$running = Invoke-DockerQuiet ps -q --filter ('name=^' + $name + '$')
if ($running) { $name = "$name-$PID" }

$runArgs = New-Object 'System.Collections.Generic.List[string]'
$runArgs.AddRange([string[]]@('run', '-it', '--rm', '--name', $name, '--hostname', $name, '-v', "${Project}:/workspace"))
$runArgs.AddRange($ExtraMounts)
$runArgs.AddRange($HideArgs)
if ($env:CLAUDE_DOCKER_SHELL) { $runArgs.AddRange([string[]]@('--entrypoint', 'bash')) }
$runArgs.AddRange([string[]]@('-v', "${Volume}:/home/claude/.claude-config"))
if ($env:ANTHROPIC_API_KEY) { $runArgs.AddRange([string[]]@('-e', 'ANTHROPIC_API_KEY')) }
$runArgs.Add($Image)
foreach ($a in $Rest) { $runArgs.Add([string]$a) }

$ErrorActionPreference = 'Continue'
& docker @runArgs
exit $LASTEXITCODE
