# GarryCraft - automatic installation (Windows 10/11)
# Installs Java 25 and Prism Launcher into %LOCALAPPDATA%\GarryCraft, builds the mod,
# creates the "GarryCraft" Minecraft instance and installs the addon into Garry's Mod.
# Nothing is installed anywhere else in Windows; no game file is replaced.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Source = Split-Path -Parent $PSScriptRoot           # garrycraft folder
$Home_  = Join-Path $env:LOCALAPPDATA 'GarryCraft'
$Tools  = Join-Path $Home_ 'outils'
$PrismData = Join-Path $Home_ 'prism'
$Instance  = Join-Path $PrismData 'instances\GarryCraft'

# Same versions as EldenCraft 0.26.0
$JdkUrl   = 'https://github.com/adoptium/temurin25-binaries/releases/download/jdk-25.0.4.1%2B1/OpenJDK25U-jdk_x64_windows_hotspot_25.0.4.1_1.zip'
$JdkDir   = Join-Path $Tools 'jdk-25.0.4.1+1'
$PrismUrl = 'https://github.com/PrismLauncher/PrismLauncher/releases/download/11.1.1/PrismLauncher-Windows-MinGW-w64-Portable-11.1.1.zip'
$PrismSha = '05841d0b3bfc0a8212658457cc6035e1c29cd7ffae919464e874e384cbe8d062'
$PrismDir = Join-Path $Tools 'prism-11.1.1'
# ReShade with add-ons (same version and same hashes as EldenCraft 0.26.0)
$ReShadeUrl = 'https://reshade.me/downloads/ReShade_Setup_6.8.0_Addon.exe'
$ReShadeSha = 'afe4c8f13048306307983b8b3d41d5bf00a86820440b0e57dea10950e1176445'
$ReShadeDllSha = '0cee63f9c9f13f3ac909c5b4903f4dbb4b719a7ab3b4f13b0deaf83c814b94f7'
$ReShadeDir = Join-Path $Tools 'reshade-6.8.0'

function Step([string]$text) { Write-Host ''; Write-Host "==> $text" -ForegroundColor Cyan }
function Write-Utf8([string]$path, [string]$text) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
}
function Get-Zip([string]$url, [string]$destination, [string]$sha) {
    $zip = "$destination.zip"
    Write-Host "Downloading $url"
    Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
    if ($sha) {
        $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash.ToLowerInvariant()
        if ($actual -ne $sha) { Remove-Item $zip; throw "Unexpected hash for $url" }
    }
    $staging = "$destination.tmp"
    if (Test-Path $staging) { Remove-Item -Recurse -Force $staging }
    Expand-Archive -LiteralPath $zip -DestinationPath $staging
    Remove-Item $zip
    return $staging
}

# The official ReShade installer contains a ZIP archive at the end of the executable: we
# cut it out using its offsets and extract ReShade64.dll from it (method taken from EldenCraft, MIT).
function Expand-ReShade([string]$Installer, [string]$Directory) {
    $dll = Join-Path $Directory 'ReShade64.dll'
    if ((Test-Path -LiteralPath $dll) -and (Get-FileHash -Algorithm SHA256 -LiteralPath $dll).Hash -ieq $ReShadeDllSha) { return $dll }
    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    $bytes = [IO.File]::ReadAllBytes($Installer)
    $record = -1
    for ($i = $bytes.Length - 22; $i -ge [Math]::Max(0, $bytes.Length - 65557); $i--) {
        if ($bytes[$i] -eq 0x50 -and $bytes[$i + 1] -eq 0x4b -and $bytes[$i + 2] -eq 0x05 -and $bytes[$i + 3] -eq 0x06) { $record = $i; break }
    }
    if ($record -lt 0) { throw 'Archive not found in the ReShade installer.' }
    $size = [BitConverter]::ToUInt32($bytes, $record + 12)
    $dirOffset = [BitConverter]::ToUInt32($bytes, $record + 16)
    $offset = [long]$record - $size - $dirOffset
    $length = [long]$record + 22 + [BitConverter]::ToUInt16($bytes, $record + 20) - $offset
    if ($offset -lt 0 -or $offset + $length -gt $bytes.Length) { throw 'Invalid ReShade archive.' }
    $archive = New-Object byte[] ([int]$length)
    [Array]::Copy($bytes, $offset, $archive, 0, $length)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $stream = New-Object IO.MemoryStream (,$archive)
    $zip = New-Object IO.Compression.ZipArchive ($stream, [IO.Compression.ZipArchiveMode]::Read)
    try {
        $entry = $zip.GetEntry('ReShade64.dll')
        if (-not $entry) { throw 'ReShade64.dll missing from the ReShade installer.' }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dll, $true)
    } finally { $zip.Dispose(); $stream.Dispose() }
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $dll).Hash -ine $ReShadeDllSha) { Remove-Item $dll; throw 'Unexpected hash for ReShade64.dll.' }
    return $dll
}

function Find-GarrysMod {
    $libraries = New-Object Collections.Generic.List[string]
    $steam = Get-ItemProperty -LiteralPath 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($steam -and $steam.SteamPath) {
        $libraries.Add([string]$steam.SteamPath)
        $vdf = [IO.Path]::Combine($steam.SteamPath, 'steamapps', 'libraryfolders.vdf')
        if (Test-Path -LiteralPath $vdf) {
            foreach ($m in [regex]::Matches((Get-Content -LiteralPath $vdf -Raw), '"path"\s+"([^"]+)"')) {
                $libraries.Add($m.Groups[1].Value.Replace('\\', '\'))
            }
        }
    }
    $libraries.Add('C:\Program Files (x86)\Steam')
    foreach ($library in $libraries) {
        try {
            $game = [IO.Path]::Combine($library, 'steamapps', 'common', 'GarrysMod', 'garrysmod')
            if (Test-Path -LiteralPath $game -PathType Container) { return [IO.Path]::GetFullPath($game) }
        } catch { continue }
    }
    return $null
}

try {
    Write-Host 'GarryCraft - installation' -ForegroundColor Green
    foreach ($p in @(Get-Process -Name 'javaw', 'prismlauncher', 'gmod', 'hl2' -ErrorAction SilentlyContinue)) {
        if ($p.ProcessName -eq 'prismlauncher' -or $p.ProcessName -eq 'gmod' -or $p.ProcessName -eq 'hl2') {
            throw 'Close Garry''s Mod and Prism Launcher before running the installation.'
        }
    }

    Step 'Looking for Garry''s Mod'
    $gmod = Find-GarrysMod
    if (-not $gmod) { throw 'Garry''s Mod not found in your Steam libraries. Is it installed?' }
    Write-Host "Found: $gmod"

    Step 'Java 25'
    New-Item -ItemType Directory -Force -Path $Tools | Out-Null
    if (-not (Test-Path (Join-Path $JdkDir 'bin\java.exe'))) {
        $staging = Get-Zip $JdkUrl $JdkDir $null
        $inner = Get-ChildItem -LiteralPath $staging -Directory | Select-Object -First 1
        if (Test-Path $JdkDir) { Remove-Item -Recurse -Force $JdkDir }
        Move-Item -LiteralPath $inner.FullName -Destination $JdkDir
        Remove-Item -Recurse -Force $staging
    }
    Write-Host "Java ready: $JdkDir"

    Step 'Prism Launcher'
    $prismExe = Join-Path $PrismDir 'prismlauncher.exe'
    if (-not (Test-Path $prismExe)) {
        $staging = Get-Zip $PrismUrl $PrismDir $PrismSha
        $exe = Get-ChildItem -LiteralPath $staging -Recurse -Filter 'prismlauncher.exe' | Select-Object -First 1
        if (Test-Path $PrismDir) { Remove-Item -Recurse -Force $PrismDir }
        Move-Item -LiteralPath $exe.Directory.FullName -Destination $PrismDir
        if (Test-Path $staging) { Remove-Item -Recurse -Force $staging }
    }
    Write-Host "Prism ready: $prismExe"

    Step 'Building the Minecraft mod (a few minutes the first time)'
    $env:JAVA_HOME = $JdkDir
    $env:Path = (Join-Path $JdkDir 'bin') + ';' + $env:Path
    Push-Location (Join-Path $Source 'minecraft')
    try {
        & .\gradlew.bat build --no-daemon
        if ($LASTEXITCODE -ne 0) { throw 'Building the mod failed (see the messages above).' }
    } finally { Pop-Location }
    $jar = Get-ChildItem (Join-Path $Source 'minecraft\build\libs') -Filter 'garrycraft-*.jar' |
        Where-Object { $_.Name -notmatch 'sources' } | Select-Object -First 1
    if (-not $jar) { throw 'The mod file was not found after the build.' }
    Write-Host "Mod built: $($jar.FullName)"

    Step 'Minecraft instance "GarryCraft"'
    $mc = Join-Path $Instance '.minecraft'
    New-Item -ItemType Directory -Force -Path (Join-Path $mc 'mods'), (Join-Path $mc 'config') | Out-Null
    Write-Utf8 (Join-Path $Instance 'mmc-pack.json') (@'
{
  "formatVersion": 1,
  "components": [
    { "uid": "org.lwjgl3", "version": "3.4.3", "dependencyOnly": true },
    { "uid": "net.minecraft", "version": "26.3", "important": true },
    { "uid": "net.fabricmc.intermediary", "version": "26.3", "dependencyOnly": true },
    { "uid": "net.fabricmc.fabric-loader", "version": "0.19.5" }
  ]
}
'@)
    $javaw = (Join-Path $JdkDir 'bin\javaw.exe').Replace('\', '/')
    Write-Utf8 (Join-Path $Instance 'instance.cfg') (@"
[General]
InstanceType=OneSix
name=GarryCraft
iconKey=grass
OverrideJavaLocation=true
AutomaticJava=false
JavaPath=$javaw
OverrideJavaArgs=true
JvmArgs=--enable-native-access=ALL-UNNAMED
OverrideMemory=true
MinMemAlloc=1024
MaxMemAlloc=4096
OverrideWindow=true
MinecraftWinWidth=1920
MinecraftWinHeight=1080
"@)
    Get-ChildItem (Join-Path $mc 'mods') -Filter 'garrycraft-*.jar' | Remove-Item -Force
    Copy-Item -LiteralPath $jar.FullName -Destination (Join-Path $mc 'mods')
    $gmodData = (Join-Path $gmod 'data').Replace('\', '\\')
    Write-Utf8 (Join-Path $mc 'config\garrycraft.properties') "gmod_data=$gmodData`r`n"
    # Minecraft: 120 frames/s (like GMod) and no pause when the window is not active.
    $options = Join-Path $mc 'options.txt'
    $opts = [string]$(if (Test-Path $options) { Get-Content -LiteralPath $options -Raw } else { '' })
    # Camera effects GMod cannot reproduce (view bobbing, sprint zoom,
    # tilt when hurt, distortion): turned off, so that GMod objects stay aligned.
    $opts = [regex]::Replace($opts, '(?m)^(maxFps|pauseOnLostFocus|bobView|fovEffectScale|damageTiltStrength|screenEffectScale):.*\r?\n?', '')
    $opts = $opts.TrimEnd() + "`r`nmaxFps:120`r`npauseOnLostFocus:false`r`nbobView:false`r`nfovEffectScale:0.0`r`ndamageTiltStrength:0.0`r`nscreenEffectScale:0.0`r`n"
    Write-Utf8 $options $opts.TrimStart()
    if (-not (Test-Path (Join-Path $PrismData 'prismlauncher.cfg'))) {
        Write-Utf8 (Join-Path $PrismData 'prismlauncher.cfg') "[General]`r`nJavaPath=$javaw`r`n"
    }
    Write-Host "Instance ready: $Instance"

    Step 'Garry''s Mod addon'
    $addon = Join-Path $gmod 'addons\garrycraft'
    if (Test-Path $addon) { Remove-Item -Recurse -Force $addon }
    Copy-Item -Recurse -LiteralPath (Join-Path $Source 'gmod\garrycraft') -Destination $addon
    $autoexec = Join-Path $gmod 'cfg\autoexec.cfg'
    $current = [string]$(if (Test-Path $autoexec) { Get-Content -LiteralPath $autoexec -Raw } else { '' })
    # Old setting (no longer exists in GMod) removed, replaced by fps_max_nofocus.
    $current = [regex]::Replace($current, '(?m)^.*GarryCraft.*\r?\n?|^\s*engine_no_focus_sleep.*\r?\n?|^\s*fps_max_nofocus.*\r?\n?|^\s*fps_max\s.*\r?\n?|^\s*snd_mute_losefocus.*\r?\n?|^\s*con_logfile.*\r?\n?|^\s*con_timestamp.*\r?\n?|^\s*mat_setvideomode.*\r?\n?', '')
    $current = $current.TrimEnd() + "`r`n`r`n// GarryCraft: 120 frames/s like Minecraft and sound on, even when GMod is in the background`r`nfps_max 120`r`nfps_max_nofocus 120`r`nsnd_mute_losefocus 0`r`n`r`n// GarryCraft: console log (Lua errors) in garrysmod\console.log`r`ncon_logfile console.log`r`ncon_timestamp 1`r`n"
    Write-Utf8 $autoexec $current.TrimStart()
    Write-Host "Addon installed: $addon"

    Step 'Garry''s Mod shared memory module'
    $luabin = Join-Path $gmod 'lua\bin'
    New-Item -ItemType Directory -Force -Path $luabin | Out-Null
    foreach ($dll in 'gmcl_garrycraft_win64.dll', 'gmsv_garrycraft_win64.dll') {
        try { Copy-Item -LiteralPath (Join-Path $Source "gmodmodule\$dll") -Destination $luabin -Force -ErrorAction Stop }
        catch { Write-Host "$dll not copied (GMod open?): close GMod and run the installation again" }
    }
    Write-Host "Module installed: $luabin"

    Step 'Compositor (ReShade) in Garry''s Mod'
    # The result (or the reason for a failure) is recorded for "Diagnostic GarryCraft.cmd".
    $compositorLog = Join-Path $gmod 'data\garrycraft\compositeur.txt'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $compositorLog) | Out-Null
    try {
        # 64-bit GMod: depending on the version, gmod_win64.exe at the root or gmod.exe in bin\win64.
        # ReShade (d3d9.dll) must be next to the 64-bit executable.
        $root = Split-Path -Parent $gmod
        $exe64 = @(
            (Join-Path $root 'gmod_win64.exe'),
            (Join-Path $root 'bin\win64\gmod_win64.exe'),
            (Join-Path $root 'bin\win64\gmod.exe')
        ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (-not $exe64) {
            $exes = (Get-ChildItem -LiteralPath $root -Filter '*.exe' -Recurse -Depth 2 -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($root.Length + 1) }) -join ', '
            throw "64-bit Garry's Mod not found in $root. Executables found: $exes"
        }
        $bin = Split-Path -Parent $exe64
        Write-Host "GMod 64-bit: $exe64"
        $setup = Join-Path $Tools 'ReShade_Setup_6.8.0_Addon.exe'
        if (-not (Test-Path $setup) -or (Get-FileHash -Algorithm SHA256 -LiteralPath $setup).Hash -ine $ReShadeSha) {
            $lastError = $null
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                try {
                    Write-Host "Downloading ReShade (attempt $attempt)..."
                    Invoke-WebRequest -Uri $ReShadeUrl -OutFile $setup -UseBasicParsing -TimeoutSec 60 -UserAgent 'GarryCraft-Windows-Setup'
                    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $setup).Hash -ine $ReShadeSha) { throw 'unexpected checksum' }
                    $lastError = $null
                    break
                } catch {
                    $lastError = $_.Exception.Message
                    if (Test-Path $setup) { Remove-Item $setup -Force }
                    Start-Sleep -Seconds $attempt
                }
            }
            if ($lastError) { throw "Could not download ReShade ($ReShadeUrl): $lastError" }
        }
        $reshadeDll = Expand-ReShade $setup $ReShadeDir
        # Rendering goes through bin\win64\shaderapidx9.dll, which loads d3d9.dll from its
        # own folder: ReShade must therefore be there, not next to the executable.
        $render = Join-Path $root 'bin\win64'
        if (-not (Test-Path -LiteralPath (Join-Path $render 'shaderapidx9.dll'))) { $render = $bin }
        if ($render -ne $bin) {
            $old = Join-Path $bin 'd3d9.dll'
            if ((Test-Path $old) -and (Get-Item $old).VersionInfo.ProductName -eq 'ReShade') {
                try { Remove-Item -LiteralPath $old -Force; Remove-Item -LiteralPath (Join-Path $bin 'ReShade.ini') -Force -ErrorAction SilentlyContinue }
                catch { Write-Host "Old ReShade at the root not deleted (GMod open?)" }
            }
        }
        $proxy = Join-Path $render 'd3d9.dll'
        if ((Test-Path $proxy) -and (Get-Item $proxy).VersionInfo.ProductName -ne 'ReShade') {
            Move-Item -LiteralPath $proxy -Destination "$proxy.avant-garrycraft" -Force
            Write-Host "Old d3d9.dll set aside: $proxy.avant-garrycraft"
        }
        Copy-Item -LiteralPath $reshadeDll -Destination $proxy -Force
        $addons = Join-Path $bin 'garrycraft-addons'
        New-Item -ItemType Directory -Force -Path $addons | Out-Null
        Copy-Item -LiteralPath (Join-Path $Source 'compositor\GarryCraft.addon64') -Destination $addons -Force
        Write-Utf8 (Join-Path $render 'ReShade.ini') @"
[ADDON]
AddonPath=$addons
[GENERAL]
EffectSearchPaths=
TextureSearchPaths=
[INPUT]
InputProcessing=2
[OVERLAY]
TutorialProgress=4
"@
        $message = "OK $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') : $proxy + $addons\GarryCraft.addon64"
        Write-Host "Compositor installed: $proxy"
    } catch {
        $message = "FAILED $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'): $($_.Exception.Message)"
        Write-Host "Compositor NOT installed: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host 'The rest of GarryCraft works, with the old display (black shadows).' -ForegroundColor Yellow
    }
    Write-Utf8 $compositorLog "$message`r`n"

    Step 'Done!'
    Write-Host 'Prism Launcher will open.'
    Write-Host ' 1. Launch Garry''s Mod on gm_flatgrass, in windowed mode, at 1920x1080.'
    Write-Host ' 2. Launch the "GarryCraft" instance (double-click) and join a superflat world.'
    Write-Host ' 3. In Minecraft: G = drop a GMod object, H = clean everything up.'
    Start-Process -FilePath $prismExe -ArgumentList @('--dir', ('"' + $PrismData + '"'))
}
catch {
    Write-Host ''
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
}
Write-Host ''
Read-Host 'Press Enter to close'
