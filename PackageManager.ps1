<#
PackageManager.ps1

One window to list, update and uninstall tools installed by different
package managers on Windows.

Usage:
    powershell -ExecutionPolicy Bypass -File .\PackageManager.ps1

Manager commands live in managers.txt next to this script.
#>
param(
    [string]$ConfigPath = ''
)

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

Set-StrictMode -Version 2.0

if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $PSScriptRoot 'managers.txt'
}

$script:Managers = @()
$script:Tools = @()
$script:Window = $null
$script:ToolsGrid = $null
$script:LogBox = $null
$script:StatusText = $null
$script:RefreshButton = $null
$script:UpdateButton = $null
$script:UninstallButton = $null

# ---------------------------------------------------------------------------
# Read managers.txt
# ---------------------------------------------------------------------------

function Read-ManagerConfig {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Command file not found: $Path"
    }

    $list = New-Object System.Collections.ArrayList
    $cur = $null

    foreach ($raw in (Get-Content -LiteralPath $Path)) {
        $line = $raw.Trim()
        if ($line.Length -eq 0) { continue }
        if ($line.StartsWith('#')) { continue }

        if ($line.StartsWith('[') -and $line.EndsWith(']')) {
            if ($null -ne $cur) { [void]$list.Add($cur) }
            $cur = @{
                Id        = $line.Substring(1, $line.Length - 2).Trim()
                Enabled   = $true
                List      = ''
                Update    = ''
                Uninstall = ''
                Format      = ''
                Fallback    = ''
                FallbackCmd = ''
                Folder      = ''
            }
            continue
        }

        if ($null -eq $cur) { continue }

        $pos = $line.IndexOf('=')
        if ($pos -lt 1) { continue }

        $key = $line.Substring(0, $pos).Trim().ToLowerInvariant()
        $val = $line.Substring($pos + 1).Trim()

        switch ($key) {
            'enabled'   { $cur.Enabled = -not ($val -match '^(false|no|0)$') }
            'list'      { $cur.List = $val }
            'update'    { $cur.Update = $val }
            'uninstall' { $cur.Uninstall = $val }
            'format'    { $cur.Format = $val }
            'fallback'    { $cur.Fallback = $val }
            'fallbackcmd' { $cur.FallbackCmd = $val }
            'folder'      { $cur.Folder = $val }
        }
    }

    if ($null -ne $cur) { [void]$list.Add($cur) }
    return $list.ToArray()
}

# ---------------------------------------------------------------------------
# Parsers: turn manager output into package info
# ---------------------------------------------------------------------------

function New-PackageInfo {
    param(
        [string]$Name,
        [string]$Version = '',
        [string]$Id = ''
    )
    $n = $Name.Trim()
    if ([string]::IsNullOrWhiteSpace($Id)) { $Id = $n }
    return [pscustomobject]@{
        Name    = $n
        Version = ([string]$Version).Trim()
        Id      = $Id.Trim()
    }
}

function Get-JsonText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $a = $Text.IndexOf('{')
    $b = $Text.IndexOf('[')
    $start = -1
    if ($a -ge 0 -and ($b -lt 0 -or $a -lt $b)) { $start = $a }
    elseif ($b -ge 0) { $start = $b }
    if ($start -lt 0) { return '' }
    $endCurly = $Text.LastIndexOf('}')
    $endSquare = $Text.LastIndexOf(']')
    $end = $endCurly
    if ($endSquare -gt $end) { $end = $endSquare }
    if ($end -le $start) { return '' }
    return $Text.Substring($start, $end - $start + 1)
}

function ConvertFrom-NpmJson {
    param([string]$Text)
    $out = @()
    $jsonText = Get-JsonText -Text $Text
    if ($jsonText.Length -eq 0) { return $out }
    $json = $jsonText | ConvertFrom-Json
    $deps = $json.PSObject.Properties['dependencies']
    if ($null -eq $deps -or $null -eq $deps.Value) { return $out }
    foreach ($p in $deps.Value.PSObject.Properties) {
        $ver = ''
        $vp = $p.Value.PSObject.Properties['version']
        if ($null -ne $vp) { $ver = [string]$vp.Value }
        $out += New-PackageInfo -Name $p.Name -Version $ver
    }
    return $out
}

function ConvertFrom-PnpmJson {
    param([string]$Text)
    $out = @()
    $jsonText = Get-JsonText -Text $Text
    if ($jsonText.Length -eq 0) { return $out }
    $json = $jsonText | ConvertFrom-Json
    foreach ($item in @($json)) {
        if ($null -eq $item) { continue }
        $deps = $item.PSObject.Properties['dependencies']
        if ($null -eq $deps -or $null -eq $deps.Value) { continue }
        foreach ($p in $deps.Value.PSObject.Properties) {
            $ver = ''
            $vp = $p.Value.PSObject.Properties['version']
            if ($null -ne $vp) { $ver = [string]$vp.Value }
            $out += New-PackageInfo -Name $p.Name -Version $ver
        }
    }
    return $out
}

function ConvertFrom-PipxJson {
    param([string]$Text)
    $out = @()
    $jsonText = Get-JsonText -Text $Text
    if ($jsonText.Length -eq 0) { return $out }
    $json = $jsonText | ConvertFrom-Json
    $venvs = $json.PSObject.Properties['venvs']
    if ($null -eq $venvs -or $null -eq $venvs.Value) { return $out }
    foreach ($v in $venvs.Value.PSObject.Properties) {
        $ver = ''
        $meta = $v.Value.PSObject.Properties['metadata']
        if ($null -ne $meta -and $null -ne $meta.Value) {
            $mp = $meta.Value.PSObject.Properties['main_package']
            if ($null -ne $mp -and $null -ne $mp.Value) {
                $pv = $mp.Value.PSObject.Properties['package_version']
                if ($null -ne $pv) { $ver = [string]$pv.Value }
            }
        }
        $out += New-PackageInfo -Name $v.Name -Version $ver
    }
    return $out
}

function ConvertFrom-TreeAt {
    param([string[]]$Lines)
    $out = @()
    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $t = $line.Trim()
        if ($t -match 'node_modules') { continue }
        # strip tree drawing characters
        $t = $t -replace '^[\s\u2500-\u257F|`+\-]+', ''
        $at = $t.LastIndexOf('@')
        if ($at -le 0) { continue }
        $name = $t.Substring(0, $at).Trim()
        $ver = $t.Substring($at + 1).Trim()
        if ($name.Length -eq 0) { continue }
        if ($ver -notmatch '^[0-9]') { continue }
        $out += New-PackageInfo -Name $name -Version $ver
    }
    return $out
}

function ConvertFrom-UvText {
    param([string[]]$Lines)
    $out = @()
    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        # indented lines list entry points, not packages
        if ($line -match '^\s') { continue }
        $t = $line.Trim()
        if ($t -match '^([^\s]+)\s+v?([0-9][^\s]*)$') {
            $out += New-PackageInfo -Name $Matches[1] -Version $Matches[2]
        }
    }
    return $out
}

function ConvertFrom-CargoList {
    param([string[]]$Lines)
    $out = @()
    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        # indented lines list binaries, not packages
        if ($line -match '^\s') { continue }
        # package line looks like "ripgrep v14.1.0:"
        if ($line -match '^(\S+)\s+v([^\s:]+)') {
            $out += New-PackageInfo -Name $Matches[1] -Version $Matches[2]
        }
    }
    return $out
}

function ConvertFrom-GemList {
    param([string[]]$Lines)
    $out = @()
    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        # package line looks like "bundler (2.4.10, default: 2.4.10)"
        if ($line -match '^\s*(\S+)\s+\(([^)]+)\)\s*$') {
            $name = $Matches[1]
            $ver = @($Matches[2] -split ',')[0]
            $ver = ($ver -replace '^\s*default:\s*', '').Trim()
            $out += New-PackageInfo -Name $name -Version $ver
        }
    }
    return $out
}

function ConvertFrom-SpacesTable {
    param([string[]]$Lines)
    $out = @()
    # use the last separator line, so text above the table (like the
    # .NET first-run banner) does not break the parse
    $sep = -1
    for ($k = 0; $k -lt $Lines.Count; $k++) {
        if ($Lines[$k] -match '^\s*-{3,}') { $sep = $k }
    }
    if ($sep -lt 0 -or ($sep + 1) -ge $Lines.Count) { return $out }

    for ($j = $sep + 1; $j -lt $Lines.Count; $j++) {
        $t = $Lines[$j].Trim()
        if ($t.Length -eq 0) { continue }
        $parts = @($t -split '\s{2,}')
        if ($parts.Count -lt 2) { continue }
        if ([string]::IsNullOrWhiteSpace($parts[0])) { continue }
        if ([string]::IsNullOrWhiteSpace($parts[1])) { continue }
        $out += New-PackageInfo -Name $parts[0] -Version $parts[1]
    }
    return $out
}

function ConvertFrom-WingetTable {
    param([string[]]$Lines)
    $out = @()
    $sep = -1
    for ($k = 0; $k -lt $Lines.Count; $k++) {
        if ($Lines[$k] -match '^-{3,}') { $sep = $k; break }
    }
    if ($sep -lt 1) { return $out }

    $header = $Lines[$sep - 1]
    $tokens = [regex]::Matches($header, '\S+')
    if ($tokens.Count -lt 3) { return $out }

    $idxName = 0
    $idxId = 1
    $idxVer = 2
    for ($t = 0; $t -lt $tokens.Count; $t++) {
        $w = $tokens[$t].Value
        if ($w -eq 'Name') { $idxName = $t }
        elseif ($w -eq 'Id') { $idxId = $t }
        elseif ($w -eq 'Version') { $idxVer = $t }
    }

    $starts = @()
    foreach ($m in $tokens) { $starts += $m.Index }

    for ($j = $sep + 1; $j -lt $Lines.Count; $j++) {
        $row = $Lines[$j]
        if ([string]::IsNullOrWhiteSpace($row)) { continue }
        $trim = $row.TrimStart()
        if ($trim.StartsWith('-')) { continue }
        if ($row.Length -le $starts[$idxId]) { continue }

        $vals = @()
        for ($c = 0; $c -lt $starts.Count; $c++) {
            $s = $starts[$c]
            $e = $row.Length
            if (($c + 1) -lt $starts.Count) { $e = $starts[$c + 1] }
            if ($e -gt $row.Length) { $e = $row.Length }
            if ($s -ge $row.Length) { $vals += '' }
            else { $vals += $row.Substring($s, $e - $s).Trim() }
        }

        $name = $vals[$idxName]
        $id = $vals[$idxId]
        $ver = $vals[$idxVer]
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        if ($id -match '\s') { continue }
        $out += New-PackageInfo -Name $name -Version $ver -Id $id
    }
    return $out
}

function ConvertFrom-ManagerOutput {
    param(
        [string]$Format,
        [string[]]$Lines
    )
    $out = @()
    switch ($Format.ToLowerInvariant()) {
        'npmjson'  { $out = ConvertFrom-NpmJson   -Text ($Lines -join "`n") }
        'pnpmjson' { $out = ConvertFrom-PnpmJson  -Text ($Lines -join "`n") }
        'pipxjson' { $out = ConvertFrom-PipxJson  -Text ($Lines -join "`n") }
        'treeat'   { $out = ConvertFrom-TreeAt    -Lines $Lines }
        'uvtext'   { $out = ConvertFrom-UvText    -Lines $Lines }
        'cargo'    { $out = ConvertFrom-CargoList -Lines $Lines }
        'gem'      { $out = ConvertFrom-GemList  -Lines $Lines }
        'winget'   { $out = ConvertFrom-WingetTable -Lines $Lines }
        'spaces'   { $out = ConvertFrom-SpacesTable -Lines $Lines }
        default    { throw "Unknown format '$Format' in managers.txt" }
    }
    return @($out)
}

# ---------------------------------------------------------------------------
# Fallback: read packages from disk when the command is not on PATH
# ---------------------------------------------------------------------------

function Find-DistInfoPackage {
    param([string]$Folder, [string]$WantName)

    $sp = Join-Path $Folder 'Lib\site-packages'
    if (-not (Test-Path -LiteralPath $sp -PathType Container)) { return $null }

    $want = ($WantName -replace '[-_.]+', '-').ToLowerInvariant()

    foreach ($di in @(Get-ChildItem -LiteralPath $sp -Directory -Filter '*.dist-info' -ErrorAction SilentlyContinue)) {
        $meta = Join-Path $di.FullName 'METADATA'
        if (-not (Test-Path -LiteralPath $meta -PathType Leaf)) { continue }

        $nm = ''
        $ver = ''
        foreach ($line in @(Get-Content -LiteralPath $meta -TotalCount 40 -ErrorAction SilentlyContinue)) {
            if ($nm.Length -eq 0 -and $line -match '^Name:\s*(.+)$') { $nm = $Matches[1].Trim() }
            elseif ($ver.Length -eq 0 -and $line -match '^Version:\s*(.+)$') { $ver = $Matches[1].Trim() }
            if ($nm.Length -gt 0 -and $ver.Length -gt 0) { break }
        }
        if ($nm.Length -eq 0) { continue }

        $norm = ($nm -replace '[-_.]+', '-').ToLowerInvariant()
        if ($norm -eq $want) { return New-PackageInfo -Name $nm -Version $ver }
    }
    return $null
}

function Get-PackageInfoFromFolder {
    param([string]$Folder)

    # npm, pnpm, bun: each package folder has a package.json
    $pkgJson = Join-Path $Folder 'package.json'
    if (Test-Path -LiteralPath $pkgJson -PathType Leaf) {
        try {
            $raw = Get-Content -LiteralPath $pkgJson -Raw -ErrorAction Stop
            $j = $raw | ConvertFrom-Json
            $nm = ''
            $np = $j.PSObject.Properties['name']
            if ($null -ne $np -and $null -ne $np.Value) { $nm = [string]$np.Value }
            $ver = ''
            $vp = $j.PSObject.Properties['version']
            if ($null -ne $vp -and $null -ne $vp.Value) { $ver = [string]$vp.Value }
            if (-not [string]::IsNullOrWhiteSpace($nm)) {
                return New-PackageInfo -Name $nm -Version $ver
            }
        }
        catch { }
        return $null
    }

    # pipx: the venv folder has pipx_metadata.json
    $pipxMeta = Join-Path $Folder 'pipx_metadata.json'
    if (Test-Path -LiteralPath $pipxMeta -PathType Leaf) {
        try {
            $raw = Get-Content -LiteralPath $pipxMeta -Raw -ErrorAction Stop
            $j = $raw | ConvertFrom-Json
            $mp = $j.PSObject.Properties['main_package']
            if ($null -ne $mp -and $null -ne $mp.Value) {
                $nm = ''
                $ver = ''
                $pp = $mp.Value.PSObject.Properties['package']
                if ($null -ne $pp -and $null -ne $pp.Value) { $nm = [string]$pp.Value }
                $vp = $mp.Value.PSObject.Properties['package_version']
                if ($null -ne $vp -and $null -ne $vp.Value) { $ver = [string]$vp.Value }
                if (-not [string]::IsNullOrWhiteSpace($nm)) {
                    return New-PackageInfo -Name $nm -Version $ver
                }
            }
        }
        catch { }
    }

    $leaf = Split-Path -Path $Folder -Leaf

    # uv tool: the tool folder has uv-receipt.toml
    $receipt = Join-Path $Folder 'uv-receipt.toml'
    if (Test-Path -LiteralPath $receipt -PathType Leaf) {
        $toolName = $leaf
        try {
            foreach ($line in @(Get-Content -LiteralPath $receipt -ErrorAction Stop)) {
                if ($line -match 'name\s*=\s*"([^"]+)"') { $toolName = $Matches[1]; break }
            }
        }
        catch { }
        $di = Find-DistInfoPackage -Folder $Folder -WantName $toolName
        if ($null -ne $di) { return $di }
        return New-PackageInfo -Name $toolName -Version ''
    }

    # pipx venv without a metadata file: use the venv folder name
    if (Test-Path -LiteralPath (Join-Path $Folder 'pyvenv.cfg') -PathType Leaf) {
        $di = Find-DistInfoPackage -Folder $Folder -WantName $leaf
        if ($null -ne $di) { return $di }
        return New-PackageInfo -Name $leaf -Version ''
    }

    # gem: folder name looks like "rails-7.1.0"
    if ($leaf -match '^(.+)-([0-9][0-9A-Za-z.+\-]*)$') {
        return New-PackageInfo -Name $Matches[1] -Version $Matches[2]
    }
    return $null
}

function Get-PackagesFromSpecialFolder {
    param([string]$DirPath)

    $leaf = Split-Path -Path $DirPath -Leaf
    $out = @()

    # cargo: the .cargo folder has .crates2.json with all installed packages
    $crates = Join-Path $DirPath '.crates2.json'
    if (Test-Path -LiteralPath $crates -PathType Leaf) {
        try {
            $j = (Get-Content -LiteralPath $crates -Raw -ErrorAction Stop) | ConvertFrom-Json
            $inst = $j.PSObject.Properties['installs']
            if ($null -ne $inst -and $null -ne $inst.Value) {
                foreach ($p in $inst.Value.PSObject.Properties) {
                    if ($p.Name -match '^(.+)\s+v?([0-9][^\s]*)\s*\(') {
                        $out += New-PackageInfo -Name $Matches[1] -Version $Matches[2]
                    }
                }
            }
        }
        catch { }
        return @($out)
    }

    # dotnet: .dotnet\tools\.store\<name>\<version>
    if ($leaf -eq '.store' -and $DirPath -match '\\\.dotnet\\tools\\\.store$') {
        foreach ($pkgDir in @(Get-ChildItem -LiteralPath $DirPath -Directory -ErrorAction SilentlyContinue)) {
            $vers = @(Get-ChildItem -LiteralPath $pkgDir.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
            $ver = ''
            if ($vers.Count -gt 0) { $ver = $vers[0].Name }
            $out += New-PackageInfo -Name $pkgDir.Name -Version $ver
        }
        return @($out)
    }

    # scoop: scoop\apps\<name>\<version> (skip the "current" link)
    if ($DirPath -match '\\scoop\\apps$') {
        foreach ($appDir in @(Get-ChildItem -LiteralPath $DirPath -Directory -ErrorAction SilentlyContinue)) {
            $vers = @(Get-ChildItem -LiteralPath $appDir.FullName -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -ne 'current' } | Sort-Object Name -Descending)
            $ver = ''
            if ($vers.Count -gt 0) { $ver = $vers[0].Name }
            $out += New-PackageInfo -Name $appDir.Name -Version $ver
        }
        return @($out)
    }

    # winget portable packages: WinGet\Packages\<Id>_<version>_...
    if ($DirPath -match '\\WinGet\\Packages$') {
        foreach ($pkgDir in @(Get-ChildItem -LiteralPath $DirPath -Directory -ErrorAction SilentlyContinue)) {
            $parts = @($pkgDir.Name -split '_')
            if ($parts.Count -lt 2) { continue }
            $out += New-PackageInfo -Name $parts[0] -Version $parts[1]
        }
        return @($out)
    }

    return $null
}

function Get-FallbackPackages {
    param([string]$Pattern)

    $out = @()
    $seen = @{}
    $expanded = [Environment]::ExpandEnvironmentVariables($Pattern)

    foreach ($part in ($expanded -split ';')) {
        $p = $part.Trim()
        if ($p.Length -eq 0) { continue }

        foreach ($d in @(Resolve-Path -Path $p -ErrorAction SilentlyContinue)) {
            $dirPath = $d.Path
            if (-not (Test-Path -LiteralPath $dirPath -PathType Container)) { continue }

            $special = @(Get-PackagesFromSpecialFolder -DirPath $dirPath | Where-Object { $null -ne $_ })
            if ($special.Count -gt 0) {
                foreach ($info in $special) {
                    $key = ([string]$info.Name).ToLowerInvariant()
                    if (-not $seen.ContainsKey($key)) { $seen[$key] = $true; $out += $info }
                }
                continue
            }

            foreach ($sub in @(Get-ChildItem -LiteralPath $dirPath -Directory -ErrorAction SilentlyContinue)) {
                $info = Get-PackageInfoFromFolder -Folder $sub.FullName

                # scoped npm name folder, for example @anthropic-ai\claude-code
                if ($null -eq $info -and $sub.Name.StartsWith('@')) {
                    foreach ($sc in @(Get-ChildItem -LiteralPath $sub.FullName -Directory -ErrorAction SilentlyContinue)) {
                        $si = Get-PackageInfoFromFolder -Folder $sc.FullName
                        if ($null -ne $si) {
                            $key = ([string]$si.Name).ToLowerInvariant()
                            if (-not $seen.ContainsKey($key)) { $seen[$key] = $true; $out += $si }
                        }
                    }
                    continue
                }

                if ($null -ne $info) {
                    $key = ([string]$info.Name).ToLowerInvariant()
                    if (-not $seen.ContainsKey($key)) { $seen[$key] = $true; $out += $info }
                }
            }
        }
    }
    return $out
}

function Set-CommandExe {
    param([string]$Command, [string]$Id, [string]$Exe)

    if ([string]::IsNullOrWhiteSpace($Command)) { return $Command }
    $safeExe = $Exe.Replace('$', '$$')
    return [regex]::Replace($Command, '^\s*' + [regex]::Escape($Id) + '(?=\s|$)', $safeExe)
}

function Resolve-FallbackExe {
    param([string]$Pattern)

    $expanded = [Environment]::ExpandEnvironmentVariables($Pattern)
    foreach ($part in ($expanded -split ';')) {
        $p = $part.Trim()
        if ($p.Length -eq 0) { continue }
        foreach ($hit in @(Resolve-Path -Path $p -ErrorAction SilentlyContinue)) {
            if (Test-Path -LiteralPath $hit.Path -PathType Leaf) { return [string]$hit.Path }
        }
    }
    return ''
}

# ---------------------------------------------------------------------------
# Collect tools from all managers
# ---------------------------------------------------------------------------

function Add-ToolEntries {
    param($Tools, $Manager, [string]$Id, $Packages)

    foreach ($p in @($Packages)) {
        if ($null -eq $p) { continue }

        $safeName = ([string]$p.Name).Replace('"', '`"')
        $safeId = ([string]$p.Id).Replace('"', '`"')

        $upd = ''
        $un = ''
        if (-not [string]::IsNullOrWhiteSpace($Manager.Update)) {
            $upd = ([string]$Manager.Update).Replace('{name}', $safeName).Replace('{id}', $safeId)
        }
        if (-not [string]::IsNullOrWhiteSpace($Manager.Uninstall)) {
            $un = ([string]$Manager.Uninstall).Replace('{name}', $safeName).Replace('{id}', $safeId)
        }

        [void]$Tools.Add([pscustomobject]@{
            Manager      = $Id
            Name         = [string]$p.Name
            Version      = [string]$p.Version
            Id           = [string]$p.Id
            UpdateCmd    = $upd
            UninstallCmd = $un
        })
    }
}

function Get-PackageList {
    param($Managers)

    $tools = New-Object System.Collections.ArrayList
    $log = New-Object System.Collections.ArrayList

    foreach ($m in $Managers) {
        $id = [string]$m.Id

        if (-not $m.Enabled) {
            [void]$log.Add("[$id] disabled in managers.txt - skipped")
            continue
        }
        if ([string]::IsNullOrWhiteSpace($m.List)) {
            $folderPattern = ''
            if ($m.ContainsKey('Folder')) { $folderPattern = [string]$m.Folder }
            if ([string]::IsNullOrWhiteSpace($folderPattern)) {
                [void]$log.Add("[$id] no list command set in managers.txt - skipped")
                continue
            }

            [void]$log.Add("[$id] reading folder...")
            try {
                $folderPackages = @(Get-FallbackPackages -Pattern $folderPattern | Where-Object { $null -ne $_ })
            }
            catch {
                [void]$log.Add("[$id] FAILED to read folder: $($_.Exception.Message)")
                continue
            }
            Add-ToolEntries -Tools $tools -Manager $m -Id $id -Packages $folderPackages
            [void]$log.Add("[$id] $($folderPackages.Count) package(s) from folder (read-only, not managed installs)")
            continue
        }

        $cmdInfo = Get-Command -Name $id -ErrorAction SilentlyContinue
        if ($null -eq $cmdInfo) {
            $fb = ''
            if ($m.ContainsKey('Fallback')) { $fb = [string]$m.Fallback }
            if ([string]::IsNullOrWhiteSpace($fb)) {
                [void]$log.Add("[$id] command not found on PATH - skipped")
                continue
            }

            [void]$log.Add("[$id] command not on PATH - trying fallback folders...")
            try {
                $fallbackPackages = @(Get-FallbackPackages -Pattern $fb | Where-Object { $null -ne $_ })
            }
            catch {
                [void]$log.Add("[$id] fallback failed: $($_.Exception.Message)")
                continue
            }
            if ($fallbackPackages.Count -eq 0) {
                [void]$log.Add("[$id] fallback folders gave no packages - skipped")
                continue
            }

            # use the fallback command path for update and uninstall, if set
            $dm = $m
            $fbCmd = ''
            if ($m.ContainsKey('FallbackCmd')) { $fbCmd = [string]$m.FallbackCmd }
            if (-not [string]::IsNullOrWhiteSpace($fbCmd)) {
                $exePath = Resolve-FallbackExe -Pattern $fbCmd
                if ($exePath.Length -gt 0) {
                    $dm = $m.Clone()
                    $prefix = '& "' + $exePath + '"'
                    $dm.Update = Set-CommandExe -Command ([string]$m.Update) -Id $id -Exe $prefix
                    $dm.Uninstall = Set-CommandExe -Command ([string]$m.Uninstall) -Id $id -Exe $prefix
                }
                else {
                    [void]$log.Add("[$id] fallback command not found: $fbCmd")
                }
            }

            Add-ToolEntries -Tools $tools -Manager $dm -Id $id -Packages $fallbackPackages
            [void]$log.Add("[$id] $($fallbackPackages.Count) package(s) from fallback folders")
            continue
        }

        [void]$log.Add("[$id] listing...")
        try {
            $raw = Invoke-Expression $m.List 2>&1 | Out-String
            $lines = @($raw -split "`r?`n")
            $packages = @(ConvertFrom-ManagerOutput -Format ([string]$m.Format) -Lines $lines | Where-Object { $null -ne $_ })

            Add-ToolEntries -Tools $tools -Manager $m -Id $id -Packages $packages

            [void]$log.Add("[$id] $($packages.Count) package(s)")
        }
        catch {
            [void]$log.Add("[$id] FAILED to list: $($_.Exception.Message)")
        }
    }

    return @{
        Tools = $tools.ToArray()
        Log   = $log.ToArray()
    }
}

# ---------------------------------------------------------------------------
# Window
# ---------------------------------------------------------------------------

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Installed Tools" Height="620" Width="900"
        WindowStartupLocation="CenterScreen">
  <DockPanel Margin="10">
    <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="0,0,0,8">
      <Button Name="RefreshButton" Content="Refresh" Width="90" Height="28" Margin="0,0,8,0"/>
      <Button Name="UpdateButton" Content="Update Selected" Width="130" Height="28" Margin="0,0,8,0"/>
      <Button Name="UninstallButton" Content="Uninstall Selected" Width="140" Height="28" Margin="0,0,8,0"/>
      <TextBlock Name="StatusText" VerticalAlignment="Center" Text="Ready"/>
    </StackPanel>
    <TextBox Name="LogBox" DockPanel.Dock="Bottom" Height="150"
             IsReadOnly="True"
             VerticalScrollBarVisibility="Auto"
             HorizontalScrollBarVisibility="Auto"
             FontFamily="Consolas"
             Margin="0,8,0,0"/>
    <DataGrid Name="ToolsGrid" AutoGenerateColumns="False" IsReadOnly="True"
              SelectionMode="Single" HeadersVisibility="Column"
              CanUserAddRows="False" CanUserDeleteRows="False">
      <DataGrid.Columns>
        <DataGridTextColumn Header="Manager" Binding="{Binding Manager}" Width="90"/>
        <DataGridTextColumn Header="Name" Binding="{Binding Name}" Width="*"/>
        <DataGridTextColumn Header="Version" Binding="{Binding Version}" Width="140"/>
        <DataGridTextColumn Header="Id" Binding="{Binding Id}" Width="240"/>
      </DataGrid.Columns>
    </DataGrid>
  </DockPanel>
</Window>
'@

function Update-Ui {
    try {
        $script:Window.Dispatcher.Invoke(
            [System.Windows.Threading.DispatcherPriority]::Background,
            [action]{}
        )
    }
    catch { }
}

function Write-Log {
    param([string[]]$Lines)
    foreach ($l in $Lines) {
        if ($null -eq $l) { continue }
        $script:LogBox.AppendText([string]$l + "`r`n")
    }
    $script:LogBox.ScrollToEnd()
}

function Invoke-Refresh {
    $keepManager = ''
    $keepName = ''
    $sel = $script:ToolsGrid.SelectedItem
    if ($null -ne $sel) {
        $keepManager = [string]$sel.Manager
        $keepName = [string]$sel.Name
    }

    $script:RefreshButton.IsEnabled = $false
    $script:StatusText.Text = 'Loading tools...'
    Update-Ui
    Write-Log @('', '--- Listing installed tools ---')

    try {
        $result = Get-PackageList -Managers $script:Managers
        $script:Tools = @($result.Tools)
        $script:ToolsGrid.ItemsSource = $script:Tools
        Write-Log $result.Log
        $count = $script:Tools.Count
        $script:StatusText.Text = "$count tool(s) listed"

        if ($keepManager.Length -gt 0) {
            foreach ($t in $script:Tools) {
                if ([string]$t.Manager -eq $keepManager -and [string]$t.Name -eq $keepName) {
                    $script:ToolsGrid.SelectedItem = $t
                    $script:ToolsGrid.ScrollIntoView($t)
                    break
                }
            }
        }
    }
    catch {
        Write-Log @("Refresh failed: $($_.Exception.Message)")
        $script:StatusText.Text = 'Refresh failed'
    }
    finally {
        $script:RefreshButton.IsEnabled = $true
    }
}

function Invoke-ToolAction {
    param($Tool, [string]$Action)

    if ($Action -eq 'update') { $cmd = [string]$Tool.UpdateCmd }
    else { $cmd = [string]$Tool.UninstallCmd }

    if ([string]::IsNullOrWhiteSpace($cmd)) {
        $msg = "No $Action command is set for '$($Tool.Name)' from $($Tool.Manager). Check managers.txt."
        [void][System.Windows.MessageBox]::Show($msg, 'Command missing')
        return
    }

    if ($Action -eq 'uninstall') {
        $msg = "Uninstall '$($Tool.Name)' ($($Tool.Version)) with $($Tool.Manager)?" + "`n`n" + "Command: " + $cmd
        $ans = [System.Windows.MessageBox]::Show(
            $msg,
            'Confirm uninstall',
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Warning
        )
        if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { return }
    }

    $script:StatusText.Text = "$Action $($Tool.Name)..."
    Update-Ui
    Write-Log @('', "> $cmd")

    try {
        $out = Invoke-Expression $cmd 2>&1 | Out-String
        if ([string]::IsNullOrWhiteSpace($out)) {
            Write-Log @('(no output)')
        }
        else {
            Write-Log @($out.TrimEnd() -split "`r?`n")
        }
    }
    catch {
        Write-Log @("FAILED: $($_.Exception.Message)")
    }

    Invoke-Refresh
}

# ---------------------------------------------------------------------------
# Start the window
# ---------------------------------------------------------------------------

try {
    $script:Managers = @(Read-ManagerConfig -Path $ConfigPath)
}
catch {
    [void][System.Windows.MessageBox]::Show($_.Exception.Message, 'Cannot read managers.txt')
    exit 1
}

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$script:Window = [Windows.Markup.XamlReader]::Load($reader)

$script:ToolsGrid       = $script:Window.FindName('ToolsGrid')
$script:LogBox          = $script:Window.FindName('LogBox')
$script:StatusText      = $script:Window.FindName('StatusText')
$script:RefreshButton   = $script:Window.FindName('RefreshButton')
$script:UpdateButton    = $script:Window.FindName('UpdateButton')
$script:UninstallButton = $script:Window.FindName('UninstallButton')

$script:RefreshButton.Add_Click({
    Invoke-Refresh
})

$script:UpdateButton.Add_Click({
    $sel = $script:ToolsGrid.SelectedItem
    if ($null -eq $sel) {
        [void][System.Windows.MessageBox]::Show('Select a tool in the list first.', 'Update')
        return
    }
    Invoke-ToolAction -Tool $sel -Action 'update'
})

$script:UninstallButton.Add_Click({
    $sel = $script:ToolsGrid.SelectedItem
    if ($null -eq $sel) {
        [void][System.Windows.MessageBox]::Show('Select a tool in the list first.', 'Uninstall')
        return
    }
    Invoke-ToolAction -Tool $sel -Action 'uninstall'
})

$script:Window.Add_Loaded({
    Invoke-Refresh
})

[void]$script:Window.ShowDialog()
