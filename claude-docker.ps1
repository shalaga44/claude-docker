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

$Rest = @($args)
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

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Fail 'claude-docker: docker not found. Install Docker Desktop and retry.'
}
$null = Invoke-DockerQuiet info
if ($LASTEXITCODE -ne 0) {
    Fail "claude-docker: Docker isn't running (or isn't reachable). Start Docker Desktop and retry."
}

if (-not $env:CLAUDE_DOCKER_IMAGE) {
    $dockerfile = Join-Path $PSScriptRoot 'Dockerfile'
    if (-not (Test-Path -LiteralPath $dockerfile)) {
        Fail "claude-docker: no Dockerfile next to the script ($PSScriptRoot)."
    }
    $want = (Get-FileHash -LiteralPath $dockerfile -Algorithm SHA256).Hash.Substring(0, 16).ToLower()

    $have = ''
    $labelsJson = Invoke-DockerQuiet image inspect --format '{{json .Config.Labels}}' $Image
    $exists = ($LASTEXITCODE -eq 0)
    if ($exists -and $labelsJson) {
        $labels = ([string]$labelsJson) | ConvertFrom-Json
        if ($labels -and $labels.PSObject.Properties['claude-docker.sha']) {
            $have = [string]$labels.'claude-docker.sha'
        }
    }

    if ($env:CLAUDE_DOCKER_REBUILD -or $have -ne $want) {
        if (-not $exists) {
            Note "claude-docker: image '$Image' not found - building it (first run takes a minute)..."
        } else {
            Note "claude-docker: rebuilding image '$Image'..."
        }
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & docker build -q --label "claude-docker.sha=$want" -t $Image $PSScriptRoot | Out-Null
        $code = $LASTEXITCODE
        $ErrorActionPreference = $prev
        if ($code -ne 0) {
            Fail "claude-docker: image build failed (re-run without -q: docker build -t $Image `"$PSScriptRoot`")."
        }
    }
}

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

$base = ([IO.Path]::GetFileName($ProjectTrim) -replace '[^A-Za-z0-9_.-]', '-') -replace '^[^A-Za-z0-9]+', ''
if (-not $base) { $base = 'project' }
$name = "claude-$base"
$running = Invoke-DockerQuiet ps -q --filter ('name=^' + $name + '$')
if ($running) { $name = "$name-$PID" }

$runArgs = New-Object 'System.Collections.Generic.List[string]'
$runArgs.AddRange([string[]]@('run', '-it', '--rm', '--name', $name, '--hostname', $name, '-v', "${Project}:/workspace"))
$runArgs.AddRange($HideArgs)
if ($env:CLAUDE_DOCKER_SHELL) { $runArgs.AddRange([string[]]@('--entrypoint', 'bash')) }
$runArgs.AddRange([string[]]@('-v', "${Volume}:/home/claude/.claude-config"))
if ($env:ANTHROPIC_API_KEY) { $runArgs.AddRange([string[]]@('-e', 'ANTHROPIC_API_KEY')) }
$runArgs.Add($Image)
foreach ($a in $Rest) { $runArgs.Add([string]$a) }

$ErrorActionPreference = 'Continue'
& docker @runArgs
exit $LASTEXITCODE
