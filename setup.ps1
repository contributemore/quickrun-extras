<#
.SYNOPSIS
    Optional setup helper for QuickRun extras (Local LLM, Gemini CLI, Translation).
.DESCRIPTION
    Readable, user-run setup script for QuickRun / QuickRun Bar (Microsoft Store and standard installs).
    Pick all three components or just the ones you want.

    Sections / documentation: https://github.com/contributemore/quickrun-extras
.EXAMPLE
    .\setup.ps1
    Launches the interactive menu.
.EXAMPLE
    .\setup.ps1 -LocalLlm
    Sets up a local LLM (auto-detects GPU for llama.cpp, or lets you pick Ollama).
.EXAMPLE
    .\setup.ps1 -Gemini
    Installs Google's official gemini-api CLI and runs auth login.
.EXAMPLE
    .\setup.ps1 -Translate -TranslateProvider deepl
    Configures DeepL in QuickRun's settings.txt (prompts securely for your API key).
.EXAMPLE
    .\setup.ps1 -Status
    Shows detected QuickRun installs and whether each optional backend is ready.
.EXAMPLE
    .\setup.ps1 -Uninstall
    Reverts settings managed by this script and optionally removes downloaded llama-server files.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$All,
    [switch]$LocalLlm,
    [switch]$Gemini,
    [switch]$Translate,
    [switch]$Status,
    [switch]$Uninstall,

    [ValidateSet('auto', 'llamacpp', 'ollama')]
    [string]$LlmProvider = 'auto',

    [ValidateSet('auto', 'cuda', 'vulkan', 'cpu')]
    [string]$Backend = 'auto',

    [string]$Model = '',
    [switch]$AlsoForGeneralLlm,
    [switch]$AutoStart,

    [ValidateSet('', 'llm', 'deepl', 'libretranslate', 'mymemory')]
    [string]$TranslateProvider = '',

    [string]$TranslateEndpoint = '',
    [string]$TranslateApiKey = '',

    [string]$SettingsPath = ''
)

$ErrorActionPreference = 'Stop'

# Constants
$LlamaInstallDir    = Join-Path $env:LOCALAPPDATA 'Programs\llama-server'
$LlamaModelsDir     = Join-Path $LlamaInstallDir 'models'
$LlamaExe           = Join-Path $LlamaInstallDir 'llama-server.exe'
$LlamaModelFile     = Join-Path $LlamaModelsDir 'Qwen3.5-4B-UD-Q4_K_XL.gguf'
$LlamaModelUrl      = 'https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/main/Qwen3.5-4B-UD-Q4_K_XL.gguf'
$LlamaModelMinBytes = 2600000000L
$LlamaFallbackTag   = 'b13792'
$LlamaPort          = 8081
$LlamaEndpoint      = "http://127.0.0.1:$LlamaPort/v1/chat/completions"
$LlamaHealthUrl     = "http://127.0.0.1:$LlamaPort/health"
$LlamaLauncherPs1   = Join-Path $LlamaInstallDir 'start-help-llm.ps1'
$LlamaStartupLnk    = Join-Path ([Environment]::GetFolderPath('Startup')) 'QuickRun Help LLM.lnk'

$OllamaEndpoint     = 'http://127.0.0.1:11434/v1/chat/completions'
$OllamaTagsUrl      = 'http://127.0.0.1:11434/api/tags'
$DefaultOllamaModel = 'qwen3.5:4b'

$GeminiInstallUrl   = 'https://raw.githubusercontent.com/google-gemini/gemini-api-cli/main/scripts/install.ps1'

function Write-Section([string]$Title) {
    Write-Host ''
    Write-Host "=== $Title ===" -ForegroundColor Cyan
}

function Write-Info([string]$Msg) {
    Write-Host "  $Msg" -ForegroundColor Gray
}

function Write-Ok([string]$Msg) {
    Write-Host "  [OK] $Msg" -ForegroundColor Green
}

function Write-WarnLine([string]$Msg) {
    Write-Host "  [!] $Msg" -ForegroundColor Yellow
}

function Refresh-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($machine, $user) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $env:Path = $parts -join ';'
}

function Find-QuickRunSettingsPaths([switch]$AllowCreate) {
    if (-not [string]::IsNullOrWhiteSpace($SettingsPath)) {
        $resolved = [System.IO.Path]::GetFullPath($SettingsPath)
        if ($AllowCreate -and -not (Test-Path $resolved -PathType Leaf)) {
            $parent = Split-Path -Parent $resolved
            if (-not [string]::IsNullOrEmpty($parent) -and -not (Test-Path $parent -PathType Container)) {
                if ($PSCmdlet.ShouldProcess($parent, 'Create settings directory')) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
            }
            if (-not (Test-Path $resolved -PathType Leaf) -and $PSCmdlet.ShouldProcess($resolved, 'Create settings.txt')) {
                [System.IO.File]::WriteAllText($resolved, "# QuickRun settings`r`n", [System.Text.UTF8Encoding]::new($false))
            }
        }
        return @($resolved)
    }

    $found = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    $standard = Join-Path $env:APPDATA 'QuickRun\settings.txt'
    if (Test-Path $standard -PathType Leaf) {
        $full = [System.IO.Path]::GetFullPath($standard)
        if ($seen.Add($full)) { $found.Add($full) }
    }

    $pkgRoot = Join-Path $env:LOCALAPPDATA 'Packages'
    if (Test-Path $pkgRoot -PathType Container) {
        $pkgs = Get-ChildItem -Path $pkgRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like '*QuickRun*' }
        foreach ($pkg in $pkgs) {
            $cand = Join-Path $pkg.FullName 'LocalState\settings.txt'
            if (Test-Path $cand -PathType Leaf) {
                $full = [System.IO.Path]::GetFullPath($cand)
                if ($seen.Add($full)) { $found.Add($full) }
            }
        }
    }

    return @($found.ToArray())
}

function Get-QuickRunSettingValue([string]$Path, [string]$Key) {
    if (-not (Test-Path $Path -PathType Leaf)) { return $null }
    $pattern = '^\s*' + [regex]::Escape($Key) + ':\s*(.*)$'
    foreach ($line in [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)) {
        if ($line -match $pattern) {
            return $Matches[1].Trim()
        }
    }
    return $null
}

function Set-QuickRunSettingInFile([string]$Path, [string]$Key, [string]$Value, [switch]$CommentOut) {
    $backupPath = "$Path.bak"
    $newLine = if ($CommentOut) { "# ${Key}: $Value".TrimEnd() } else { "${Key}: $Value" }

    if (-not $PSCmdlet.ShouldProcess($Path, "Set '$newLine'")) {
        return $false
    }

    if (-not (Test-Path $backupPath -PathType Leaf) -and (Test-Path $Path -PathType Leaf)) {
        Copy-Item -Path $Path -Destination $backupPath -Force
    }

    $content = if (Test-Path $Path -PathType Leaf) {
        [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    } else {
        ''
    }

    $eol = if ($content.Contains("`r`n")) { "`r`n" } else { "`n" }
    $activeRx = [regex]('(?m)^[ \t]*' + [regex]::Escape($Key) + ':[ \t]*.*$')
    $commentRx = [regex]('(?m)^[ \t]*#[ \t]*' + [regex]::Escape($Key) + ':[ \t]*.*$')
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $null = $m; return $newLine }

    if ($activeRx.IsMatch($content)) {
        $content = $activeRx.Replace($content, $evaluator, 1)
    } elseif ($CommentOut) {
        # Already commented or absent; leave untouched.
        return $false
    } elseif ($commentRx.IsMatch($content)) {
        $content = $commentRx.Replace($content, $evaluator, 1)
    } else {
        $sep = if ($content.Length -eq 0 -or $content.EndsWith("`n")) { '' } else { $eol }
        $content = $content + $sep + $newLine + $eol
    }

    [System.IO.File]::WriteAllText($Path, $content, [System.Text.UTF8Encoding]::new($false))
    return $true
}

function Set-QuickRunSettings([string[]]$Paths, [hashtable]$Values) {
    if ($Paths.Count -eq 0) {
        Write-WarnLine 'No QuickRun settings.txt was found. Run QuickRun once first, or pass -SettingsPath <path>.'
        return
    }
    foreach ($p in $Paths) {
        $wrote = $false
        foreach ($k in $Values.Keys) {
            if (Set-QuickRunSettingInFile -Path $p -Key $k -Value ([string]$Values[$k])) {
                $wrote = $true
            }
        }
        if ($wrote) {
            Write-Ok "Updated $p"
        }
    }
}

function Test-HttpReachable([string]$Url, [int]$TimeoutSec = 2) {
    try {
        $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop
        return ($r.StatusCode -ge 200 -and $r.StatusCode -lt 300)
    } catch {
        return $false
    }
}

function Read-YesNo([string]$Prompt, [bool]$DefaultYes = $false) {
    $hint = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    $ans = (Read-Host "  $Prompt $hint").Trim().ToLowerInvariant()
    if ([string]::IsNullOrEmpty($ans)) { return $DefaultYes }
    return ($ans -eq 'y' -or $ans -eq 'yes')
}

function Find-GeminiExe {
    $cmd = Get-Command gemini-api -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { return $cmd.Source }
    $fallback = Join-Path $env:LOCALAPPDATA 'Programs\gemini-api\gemini-api.exe'
    if (Test-Path $fallback -PathType Leaf) { return $fallback }
    return $null
}

function Find-OllamaExe {
    $cmd = Get-Command ollama -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { return $cmd.Source }
    $fallback = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'
    if (Test-Path $fallback -PathType Leaf) { return $fallback }
    return $null
}

function Detect-LlamaBackend {
    if ($Backend -ne 'auto') { return $Backend }
    $gpus = @()
    try {
        $prevWhatIf = $WhatIfPreference
        $WhatIfPreference = $false
        try {
            if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
                $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction Stop | Select-Object -ExpandProperty Name)
            } else {
                $gpus = @(Get-WmiObject Win32_VideoController -ErrorAction Stop | Select-Object -ExpandProperty Name)
            }
        } finally {
            $WhatIfPreference = $prevWhatIf
        }
    } catch {
        $gpus = @()
    }
    foreach ($g in $gpus) {
        if ($g -match 'NVIDIA') { return 'cuda' }
    }
    foreach ($g in $gpus) {
        if ($g -match 'AMD|Radeon|Intel|Arc|Iris') { return 'vulkan' }
    }
    return 'cpu'
}

function Resolve-LlamaReleaseAssets([string]$SelectedBackend) {
    $mainPattern = switch ($SelectedBackend) {
        'cuda'   { '^llama-.+-bin-win-cuda-12\.4-x64\.zip$' }
        'vulkan' { '^llama-.+-bin-win-vulkan-x64\.zip$' }
        default  { '^llama-.+-bin-win-cpu-x64\.zip$' }
    }
    $cudartPattern = '^cudart-llama-bin-win-cuda-12\.4-x64\.zip$'

    try {
        $headers = @{ 'User-Agent' = 'quickrun-extras' }
        $releases = Invoke-RestMethod -Uri 'https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=10' -Headers $headers -TimeoutSec 15
        foreach ($rel in $releases) {
            if (-not $rel.assets) { continue }
            $mainAsset = $rel.assets | Where-Object { $_.name -match $mainPattern } | Select-Object -First 1
            if (-not $mainAsset) { continue }
            $cudartAsset = $null
            if ($SelectedBackend -eq 'cuda') {
                $cudartAsset = $rel.assets | Where-Object { $_.name -match $cudartPattern } | Select-Object -First 1
                if (-not $cudartAsset) { continue }
            }
            return [pscustomobject]@{
                Tag       = [string]$rel.tag_name
                MainName  = [string]$mainAsset.name
                MainUrl   = [string]$mainAsset.browser_download_url
                ExtraName = if ($cudartAsset) { [string]$cudartAsset.name } else { '' }
                ExtraUrl  = if ($cudartAsset) { [string]$cudartAsset.browser_download_url } else { '' }
            }
        }
    } catch {
        Write-WarnLine "Could not query GitHub releases API ($($_.Exception.Message)); using fallback tag $LlamaFallbackTag."
    }

    $base = "https://github.com/ggml-org/llama.cpp/releases/download/$LlamaFallbackTag"
    $mainName = switch ($SelectedBackend) {
        'cuda'   { "llama-$LlamaFallbackTag-bin-win-cuda-12.4-x64.zip" }
        'vulkan' { "llama-$LlamaFallbackTag-bin-win-vulkan-x64.zip" }
        default  { "llama-$LlamaFallbackTag-bin-win-cpu-x64.zip" }
    }
    return [pscustomobject]@{
        Tag       = $LlamaFallbackTag
        MainName  = $mainName
        MainUrl   = "$base/$mainName"
        ExtraName = if ($SelectedBackend -eq 'cuda') { 'cudart-llama-bin-win-cuda-12.4-x64.zip' } else { '' }
        ExtraUrl  = if ($SelectedBackend -eq 'cuda') { "$base/cudart-llama-bin-win-cuda-12.4-x64.zip" } else { '' }
    }
}

function Invoke-DownloadFile([string]$Url, [string]$OutPath, [switch]$Resume) {
    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curlCmd) {
        $curlArgs = @('-fL', '--retry', '3', '--retry-delay', '2')
        if ($Resume) {
            $curlArgs = @('-fL', '--retry', '5', '--retry-all-errors', '--retry-delay', '2', '-C', '-')
        }
        $curlArgs += @('-o', $OutPath, $Url)
        & $curlCmd.Source @curlArgs
        if ($LASTEXITCODE -ne 0) {
            throw "Download failed (curl exit $LASTEXITCODE): $Url"
        }
    } else {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $Url -OutFile $OutPath -UseBasicParsing
    }
}

function Show-Status([string[]]$SettingsPaths) {
    Write-Section 'QuickRun Extras Status'

    if ($SettingsPaths.Count -eq 0) {
        Write-WarnLine 'No QuickRun settings.txt found (run QuickRun once or pass -SettingsPath).'
    } else {
        foreach ($p in $SettingsPaths) {
            Write-Info "Settings: $p"
            foreach ($k in @('Help LLM endpoint', 'Help LLM model', 'LLM endpoint', 'LLM model', 'Translation provider', 'Translation endpoint', 'Offline mode')) {
                $v = Get-QuickRunSettingValue -Path $p -Key $k
                if (-not [string]::IsNullOrWhiteSpace($v)) {
                    Write-Info "  ${k}: $v"
                }
            }
            $hasKey = -not [string]::IsNullOrWhiteSpace((Get-QuickRunSettingValue -Path $p -Key 'Translation API key'))
            if ($hasKey) {
                Write-Info '  Translation API key: (set)'
            }
        }
    }

    Write-Host ''
    $llamaOk = Test-Path $LlamaExe -PathType Leaf
    $llamaUp = Test-HttpReachable -Url $LlamaHealthUrl -TimeoutSec 2
    Write-Info ("llama-server: installed={0}, running(8081)={1}, autostart={2}" -f $llamaOk, $llamaUp, (Test-Path $LlamaStartupLnk -PathType Leaf))

    $ollamaExe = Find-OllamaExe
    $ollamaUp = Test-HttpReachable -Url $OllamaTagsUrl -TimeoutSec 2
    Write-Info ("Ollama:       installed={0}, running(11434)={1}" -f ($null -ne $ollamaExe), $ollamaUp)

    $geminiExe = Find-GeminiExe
    Write-Info ("gemini-api:   installed={0} {1}" -f ($null -ne $geminiExe), $(if ($geminiExe) { "($geminiExe)" } else { '' }))
}

function Install-LlamaCpp([string[]]$SettingsPaths, [bool]$ShareWithGeneralLlm, [bool]$EnableAutoStart) {
    $selectedBackend = Detect-LlamaBackend
    Write-Info "Selected llama.cpp backend: $selectedBackend"

    $assets = Resolve-LlamaReleaseAssets -SelectedBackend $selectedBackend
    Write-Info "Using ggml-org/llama.cpp release $($assets.Tag) ($($assets.MainName))"

    if (-not $PSCmdlet.ShouldProcess($LlamaInstallDir, "Install llama.cpp ($selectedBackend) and Qwen3.5-4B model")) {
        return
    }

    New-Item -ItemType Directory -Path $LlamaModelsDir -Force | Out-Null

    if (-not (Test-Path $LlamaExe -PathType Leaf)) {
        $z1 = Join-Path $LlamaInstallDir $assets.MainName
        Write-Info "Downloading $($assets.MainName)..."
        Invoke-DownloadFile -Url $assets.MainUrl -OutPath $z1
        Expand-Archive -Path $z1 -DestinationPath $LlamaInstallDir -Force
        Remove-Item $z1 -Force -ErrorAction SilentlyContinue

        if (-not [string]::IsNullOrEmpty($assets.ExtraUrl)) {
            $z2 = Join-Path $LlamaInstallDir $assets.ExtraName
            Write-Info "Downloading $($assets.ExtraName)..."
            Invoke-DownloadFile -Url $assets.ExtraUrl -OutPath $z2
            Expand-Archive -Path $z2 -DestinationPath $LlamaInstallDir -Force
            Remove-Item $z2 -Force -ErrorAction SilentlyContinue
        }

        if (-not (Test-Path $LlamaExe -PathType Leaf)) {
            $nested = Get-ChildItem -Path $LlamaInstallDir -Recurse -Filter 'llama-server.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($nested) {
                Copy-Item (Join-Path $nested.DirectoryName '*') $LlamaInstallDir -Recurse -Force
            }
        }
        if (-not (Test-Path $LlamaExe -PathType Leaf)) {
            throw "llama-server.exe was not found after extracting $($assets.MainName)."
        }
        Write-Ok "Installed llama-server to $LlamaInstallDir"
    } else {
        Write-Ok "llama-server already present at $LlamaExe"
    }

    if (-not (Test-Path $LlamaModelFile -PathType Leaf) -or (Get-Item $LlamaModelFile).Length -lt $LlamaModelMinBytes) {
        Write-Info 'Downloading Qwen3.5-4B-UD-Q4_K_XL.gguf (~2.8 GB, resumable)...'
        $ok = $false
        for ($try = 1; $try -le 5; $try++) {
            try {
                Invoke-DownloadFile -Url $LlamaModelUrl -OutPath $LlamaModelFile -Resume
                $ok = $true
                break
            } catch {
                Write-WarnLine "Download attempt $try/5 failed: $($_.Exception.Message)"
                Start-Sleep -Seconds 2
            }
        }
        if (-not $ok) {
            throw 'Failed to download Qwen3.5-4B-UD-Q4_K_XL.gguf.'
        }
        Write-Ok "Downloaded model to $LlamaModelFile"
    } else {
        Write-Ok "Model already present at $LlamaModelFile"
    }

    $gpuLayers = if ($selectedBackend -eq 'cpu') { '0' } else { '99' }
    $flashLine = if ($selectedBackend -eq 'cuda') { "    '--flash-attn', 'on'," } else { '' }
    $launcherLines = @(
        '$ErrorActionPreference = ''Stop''',
        '$dir = Split-Path -Parent $MyInvocation.MyCommand.Path',
        '$exe = Join-Path $dir ''llama-server.exe''',
        '$model = Join-Path $dir ''models\Qwen3.5-4B-UD-Q4_K_XL.gguf''',
        '$log = Join-Path $dir ''llama-server.log''',
        '$argsList = @(',
        '    ''-m'', $model,',
        '    ''--alias'', ''quickrun-help'',',
        '    ''--host'', ''127.0.0.1'',',
        "    '--port', '$LlamaPort',",
        '    ''--ctx-size'', ''4096'',',
        "    '--n-gpu-layers', '$gpuLayers',",
        $flashLine,
        '    ''--parallel'', ''1'',',
        '    ''--reasoning'', ''off'',',
        '    ''--log-file'', $log',
        ')',
        '& $exe @argsList'
    ) | Where-Object { $_ -ne '' }
    Set-Content -Path $LlamaLauncherPs1 -Value $launcherLines -Encoding ASCII
    Write-Ok "Wrote launcher script: $LlamaLauncherPs1"

    if ($EnableAutoStart) {
        $ws = New-Object -ComObject WScript.Shell
        $sc = $ws.CreateShortcut($LlamaStartupLnk)
        $sc.TargetPath = 'powershell.exe'
        $sc.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File `"$LlamaLauncherPs1`""
        $sc.WorkingDirectory = $LlamaInstallDir
        $sc.Save()
        Write-Ok "Created startup shortcut: $LlamaStartupLnk"
    }

    $settingsToSet = @{
        'Help LLM endpoint' = $LlamaEndpoint
        'Help LLM model'    = 'quickrun-help'
    }
    if ($ShareWithGeneralLlm) {
        $settingsToSet['LLM endpoint'] = $LlamaEndpoint
        $settingsToSet['LLM model'] = 'quickrun-help'
    }
    Set-QuickRunSettings -Paths $SettingsPaths -Values $settingsToSet

    if (-not (Test-HttpReachable -Url $LlamaHealthUrl -TimeoutSec 2)) {
        Write-Info "Starting llama-server on http://127.0.0.1:$LlamaPort ..."
        Start-Process -FilePath 'powershell.exe' `
            -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Minimized', '-File', $LlamaLauncherPs1) `
            -WorkingDirectory $LlamaInstallDir | Out-Null

        $ready = $false
        for ($i = 1; $i -le 45; $i++) {
            if (Test-HttpReachable -Url $LlamaHealthUrl -TimeoutSec 2) {
                $ready = $true
                break
            }
            Start-Sleep -Seconds 1
        }
        if ($ready) {
            Write-Ok "llama-server is ready at http://127.0.0.1:$LlamaPort"
        } else {
            Write-WarnLine "llama-server did not answer /health yet. Check $LlamaInstallDir\llama-server.log"
        }
    } else {
        Write-Ok "llama-server is already running on http://127.0.0.1:$LlamaPort"
    }
}

function Install-OllamaSetup([string[]]$SettingsPaths, [string]$SelectedModel, [bool]$ShareWithGeneralLlm) {
    if ([string]::IsNullOrWhiteSpace($SelectedModel)) {
        $SelectedModel = $DefaultOllamaModel
    }

    $ollamaExe = Find-OllamaExe
    if (-not $ollamaExe) {
        if (-not $PSCmdlet.ShouldProcess('Ollama', 'Install Ollama via winget')) {
            return
        }
        $winget = Get-Command winget -ErrorAction SilentlyContinue
        if ($winget) {
            Write-Info 'Installing Ollama via winget...'
            & $winget.Source install --id Ollama.Ollama -e --source winget
            if ($LASTEXITCODE -ne 0) {
                throw "winget failed to install Ollama (exit $LASTEXITCODE). Install manually from https://ollama.com/download/windows"
            }
            Refresh-SessionPath
            $ollamaExe = Find-OllamaExe
        }
        if (-not $ollamaExe) {
            Write-WarnLine 'Ollama is not installed. Download it from https://ollama.com/download/windows, then re-run .\setup.ps1 -LocalLlm -LlmProvider ollama'
            return
        }
    }

    if (-not $PSCmdlet.ShouldProcess($SelectedModel, "Pull Ollama model '$SelectedModel' and configure QuickRun")) {
        return
    }

    Write-Info "Pulling Ollama model '$SelectedModel'..."
    & $ollamaExe pull $SelectedModel
    if ($LASTEXITCODE -ne 0) {
        throw "ollama pull $SelectedModel failed (exit $LASTEXITCODE). Make sure Ollama is running."
    }

    $settingsToSet = @{
        'Help LLM endpoint' = $OllamaEndpoint
        'Help LLM model'    = $SelectedModel
    }
    if ($ShareWithGeneralLlm) {
        $settingsToSet['LLM endpoint'] = $OllamaEndpoint
        $settingsToSet['LLM model'] = $SelectedModel
    }
    Set-QuickRunSettings -Paths $SettingsPaths -Values $settingsToSet
    Write-Ok "Configured QuickRun to use Ollama ($SelectedModel) on http://127.0.0.1:11434"
}

function Install-LocalLlm([string[]]$SettingsPaths, [bool]$Interactive) {
    Write-Section 'Local LLM Setup'

    $chosenProvider = $LlmProvider
    if ($chosenProvider -eq 'auto') {
        if ($Interactive) {
            Write-Host '  Choose a local LLM runtime:'
            Write-Host '    [1] llama.cpp  (auto-detects NVIDIA CUDA / AMD & Intel Vulkan / CPU)'
            Write-Host '    [2] Ollama     (managed cross-GPU server, easy model switching)'
            $pick = (Read-Host '  Enter 1 or 2 [1]').Trim()
            $chosenProvider = if ($pick -eq '2') { 'ollama' } else { 'llamacpp' }
        } else {
            if (Find-OllamaExe) { $chosenProvider = 'ollama' } else { $chosenProvider = 'llamacpp' }
        }
    }

    $shareGeneral = $AlsoForGeneralLlm.IsPresent -or $All.IsPresent
    if (-not $shareGeneral -and $Interactive) {
        $shareGeneral = Read-YesNo -Prompt 'Also share this local LLM for offline `tr` translation and instant answers?' -DefaultYes $true
    }

    if ($chosenProvider -eq 'ollama') {
        Install-OllamaSetup -SettingsPaths $SettingsPaths -SelectedModel $Model -ShareWithGeneralLlm $shareGeneral
    } else {
        $enableAutoStart = $AutoStart.IsPresent
        if (-not $enableAutoStart -and $Interactive) {
            $enableAutoStart = Read-YesNo -Prompt 'Start llama-server minimized automatically when you sign in to Windows?' -DefaultYes $false
        }
        Install-LlamaCpp -SettingsPaths $SettingsPaths -ShareWithGeneralLlm $shareGeneral -EnableAutoStart $enableAutoStart
    }

    Write-Info 'Try in QuickRun: help how do I sum the prime factors of 360?'
}

function Install-GeminiCli {
    Write-Section 'Gemini CLI Setup (google-gemini/gemini-api-cli)'

    $geminiExe = Find-GeminiExe
    if (-not $geminiExe) {
        if (-not $PSCmdlet.ShouldProcess('gemini-api-cli', "Download and run official installer ($GeminiInstallUrl)")) {
            return
        }
        Write-Info 'Installing google-gemini/gemini-api-cli...'
        $scriptText = (Invoke-WebRequest -Uri $GeminiInstallUrl -UseBasicParsing).Content
        & ([scriptblock]::Create($scriptText))
        Refresh-SessionPath
        $geminiExe = Find-GeminiExe
        if (-not $geminiExe) {
            throw 'gemini-api was not found on PATH after running the installer. Check https://github.com/google-gemini/gemini-api-cli'
        }
        Write-Ok "Installed gemini-api ($geminiExe)"
    } else {
        Write-Ok "gemini-api already installed ($geminiExe)"
    }

    if ($PSCmdlet.ShouldProcess('gemini-api auth login', 'Sign in to Google Gemini API')) {
        Write-Info 'Starting gemini-api auth login...'
        & $geminiExe auth login
        if ($LASTEXITCODE -ne 0) {
            throw "gemini-api auth login exited with code $LASTEXITCODE"
        }
        Write-Ok 'Gemini CLI is ready! Try in QuickRun: gemini -min hello'
    }
}

function Install-Translation([string[]]$SettingsPaths, [bool]$Interactive) {
    Write-Section 'Translation Setup (tr / translate)'

    $prov = $TranslateProvider
    if ([string]::IsNullOrEmpty($prov)) {
        if (-not $Interactive) {
            $prov = 'llm'
        } else {
            Write-Host '  Choose a translation provider:'
            Write-Host '    [1] Local LLM       (free, private, offline; uses your LLM endpoint)'
            Write-Host '    [2] DeepL API       (official; 500k chars/mo free tier, requires your API key)'
            Write-Host '    [3] LibreTranslate  (open-source self-hosted server, default localhost:5000)'
            Write-Host '    [4] MyMemory        (free, no key - KEEPS submitted text; not for confidential text)'
            $pick = (Read-Host '  Enter 1-4 [1]').Trim()
            switch ($pick) {
                '2' { $prov = 'deepl' }
                '3' { $prov = 'libretranslate' }
                '4' { $prov = 'mymemory' }
                default { $prov = 'llm' }
            }
        }
    }

    switch ($prov) {
        'llm' {
            $hasEndpoint = $false
            foreach ($p in $SettingsPaths) {
                if (-not [string]::IsNullOrWhiteSpace((Get-QuickRunSettingValue -Path $p -Key 'LLM endpoint'))) {
                    $hasEndpoint = $true
                }
            }
            if (-not $hasEndpoint) {
                Write-WarnLine 'LLM endpoint is not configured yet in settings.txt.'
                if ($Interactive -and (Read-YesNo -Prompt 'Set up a local LLM right now?' -DefaultYes $true)) {
                    Install-LocalLlm -SettingsPaths $SettingsPaths -Interactive $true
                } else {
                    Write-Info 'Run .\setup.ps1 -LocalLlm -AlsoForGeneralLlm to configure a local LLM endpoint.'
                }
            }
            Set-QuickRunSettings -Paths $SettingsPaths -Values @{ 'Translation provider' = 'llm' }
        }
        'deepl' {
            $key = $TranslateApiKey
            if ([string]::IsNullOrWhiteSpace($key)) {
                Write-Info 'Create a free or pro API key at https://www.deepl.com/pro-api (free keys end in :fx).'
                $secure = Read-Host '  Paste your DeepL API key (input hidden)' -AsSecureString
                $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
                try {
                    $key = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
                } finally {
                    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
                }
            }
            if ([string]::IsNullOrWhiteSpace($key)) {
                Write-WarnLine 'No DeepL API key entered; skipped.'
                return
            }
            $vals = @{
                'Translation provider' = 'deepl'
                'Translation API key'  = $key.Trim()
            }
            if (-not [string]::IsNullOrWhiteSpace($TranslateEndpoint)) {
                $vals['Translation endpoint'] = $TranslateEndpoint.Trim()
            }
            Set-QuickRunSettings -Paths $SettingsPaths -Values $vals
        }
        'libretranslate' {
            $ep = $TranslateEndpoint
            if ([string]::IsNullOrWhiteSpace($ep)) {
                $entered = if ($Interactive) { (Read-Host '  LibreTranslate endpoint [http://localhost:5000/translate]').Trim() } else { '' }
                $ep = if ([string]::IsNullOrWhiteSpace($entered)) { 'http://localhost:5000/translate' } else { $entered }
            }
            Set-QuickRunSettings -Paths $SettingsPaths -Values @{
                'Translation provider' = 'libretranslate'
                'Translation endpoint' = $ep
            }
            Write-Info 'To run LibreTranslate locally with Docker:'
            Write-Info '  docker run -it --rm -p 5000:5000 libretranslate/libretranslate'
            Write-Info 'Or with pip:'
            Write-Info '  pip install libretranslate && libretranslate --load-only en,es,fr,de'
        }
        'mymemory' {
            Write-WarnLine 'Privacy warning: MyMemory (api.mymemory.translated.net) KEEPS the text you send.'
            Write-WarnLine 'QuickRun Live Preview sends tr queries as you type. Do NOT use for confidential text.'
            if ($Interactive -and -not (Read-YesNo -Prompt 'Enable MyMemory anyway?' -DefaultYes $false)) {
                Write-Info 'Cancelled MyMemory setup.'
                return
            }
            Set-QuickRunSettings -Paths $SettingsPaths -Values @{ 'Translation provider' = 'mymemory' }
        }
    }

    Write-Info 'Try in QuickRun: tr af good morning'
}

function Invoke-Uninstall([string[]]$SettingsPaths) {
    Write-Section 'Uninstall QuickRun Extras'

    if (Test-Path $LlamaStartupLnk -PathType Leaf) {
        if ($PSCmdlet.ShouldProcess($LlamaStartupLnk, 'Remove startup shortcut')) {
            Remove-Item $LlamaStartupLnk -Force
            Write-Ok "Removed $LlamaStartupLnk"
        }
    }

    $running = @(Get-Process -Name 'llama-server' -ErrorAction SilentlyContinue | Where-Object {
        try { $_.Path -and $_.Path.StartsWith($LlamaInstallDir, [System.StringComparison]::OrdinalIgnoreCase) } catch { $false }
    })
    foreach ($proc in $running) {
        if ($PSCmdlet.ShouldProcess("llama-server (PID $($proc.Id))", 'Stop process')) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            Write-Ok "Stopped llama-server (PID $($proc.Id))"
        }
    }

    foreach ($p in $SettingsPaths) {
        $reverted = $false
        if (Set-QuickRunSettingInFile -Path $p -Key 'Help LLM endpoint' -Value 'http://127.0.0.1:8081/v1/chat/completions' -CommentOut) { $reverted = $true }
        if (Set-QuickRunSettingInFile -Path $p -Key 'Help LLM model' -Value 'local' -CommentOut) { $reverted = $true }
        if (Set-QuickRunSettingInFile -Path $p -Key 'LLM endpoint' -Value 'http://localhost:11434/v1/chat/completions' -CommentOut) { $reverted = $true }
        if (Set-QuickRunSettingInFile -Path $p -Key 'LLM model' -Value 'local' -CommentOut) { $reverted = $true }
        if (Set-QuickRunSettingInFile -Path $p -Key 'Translation provider' -Value 'auto' -CommentOut) { $reverted = $true }
        if (Set-QuickRunSettingInFile -Path $p -Key 'Translation endpoint' -Value 'http://localhost:5000/translate' -CommentOut) { $reverted = $true }
        if (Set-QuickRunSettingInFile -Path $p -Key 'Translation API key' -Value '' -CommentOut) { $reverted = $true }
        if ($reverted) {
            Write-Ok "Reverted managed keys in $p"
        }
    }

    if (Test-Path $LlamaInstallDir -PathType Container) {
        if (Read-YesNo -Prompt "Delete downloaded llama-server binaries and model in $LlamaInstallDir?" -DefaultYes $false) {
            if ($PSCmdlet.ShouldProcess($LlamaInstallDir, 'Remove directory')) {
                Remove-Item $LlamaInstallDir -Recurse -Force
                Write-Ok "Removed $LlamaInstallDir"
            }
        }
    }

    Write-Info 'Note: Ollama and gemini-api (if installed) are separate system tools and were left intact.'
}

# --- Main dispatch ---
$settingsPaths = Find-QuickRunSettingsPaths -AllowCreate:(-not ($Status -or $Uninstall))

if ($Status) {
    Show-Status -SettingsPaths $settingsPaths
    exit 0
}
if ($Uninstall) {
    Invoke-Uninstall -SettingsPaths $settingsPaths
    exit 0
}

$explicit = $All -or $LocalLlm -or $Gemini -or $Translate
if (-not $explicit) {
    Write-Section 'QuickRun Extras Setup'
    if ($settingsPaths.Count -eq 0) {
        Write-WarnLine 'No QuickRun settings.txt found yet (will still install binaries; pass -SettingsPath for portable).'
    } else {
        Write-Info "Detected QuickRun settings: $($settingsPaths -join '; ')"
    }
    Write-Host ''
    Write-Host '  [1] Local LLM for `help` (and optional offline `tr` / answers)'
    Write-Host '  [2] Gemini CLI (`gemini` command via google-gemini/gemini-api-cli)'
    Write-Host '  [3] Translation (`tr` / `translate`)'
    Write-Host '  [4] All three'
    Write-Host '  [5] Status check'
    Write-Host '  [6] Uninstall / revert settings'
    Write-Host ''
    $choice = (Read-Host '  Select option [1-6]').Trim()
    switch ($choice) {
        '1' { Install-LocalLlm -SettingsPaths $settingsPaths -Interactive $true }
        '2' { Install-GeminiCli }
        '3' { Install-Translation -SettingsPaths $settingsPaths -Interactive $true }
        '4' {
            Install-LocalLlm -SettingsPaths $settingsPaths -Interactive $true
            Install-GeminiCli
            Install-Translation -SettingsPaths $settingsPaths -Interactive $true
        }
        '5' { Show-Status -SettingsPaths $settingsPaths }
        '6' { Invoke-Uninstall -SettingsPaths $settingsPaths }
        default { Write-WarnLine 'No valid option selected; exiting.' }
    }
    exit 0
}

if ($All -or $LocalLlm) {
    Install-LocalLlm -SettingsPaths $settingsPaths -Interactive $false
}
if ($All -or $Gemini) {
    Install-GeminiCli
}
if ($All -or $Translate) {
    Install-Translation -SettingsPaths $settingsPaths -Interactive ($TranslateProvider -eq '')
}
