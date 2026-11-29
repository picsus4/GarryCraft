# GarryCraft - diagnostic: gathers what is needed to understand a problem,
# into a text file on the desktop, then opens it.
$ErrorActionPreference = 'Continue'
$out = New-Object Collections.Generic.List[string]
function Add([string]$s) { $out.Add($s) }

$instance = Join-Path $env:LOCALAPPDATA 'GarryCraft\prism\instances\GarryCraft\.minecraft'
$log = Join-Path $instance 'logs\latest.log'
$config = Join-Path $instance 'config\garrycraft.properties'

Add "=== GarryCraft diagnostic $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ==="
Add ''
Add '--- Minecraft mod ---'
$mods = Join-Path $instance 'mods'
if (Test-Path $mods) { Get-ChildItem $mods | ForEach-Object { Add "mod: $($_.Name)  ($($_.LastWriteTime))" } }
else { Add 'mods folder not found' }

$gmodData = $null
if (Test-Path $config) {
    $line = (Get-Content $config | Where-Object { $_ -match '^gmod_data=' } | Select-Object -First 1)
    if ($line) { $gmodData = $line.Substring(10).Replace('\\', '\').Replace('\:', ':') }
    Add "config gmod_data = $gmodData"
} else { Add 'config/garrycraft.properties not found' }

Add ''
Add '--- Minecraft log (GarryCraft lines and errors) ---'
if (Test-Path $log) {
    $lines = Get-Content $log -Encoding UTF8 | Where-Object { $_ -match 'GarryCraft|garrycraft|Exception|ERROR' }
    $lines | Select-Object -Last 80 | ForEach-Object { Add $_ }
} else { Add "latest.log not found: $log" }

Add ''
Add '--- Pose sent to GMod ---'
if ($gmodData) {
    $pose = Join-Path $gmodData 'garrycraft\pose.txt'
    if (Test-Path $pose) {
        Add ("pose.txt: " + (Get-Content $pose -Raw).Trim())
        Add ("modified " + [int]((Get-Date) - (Get-Item $pose).LastWriteTime).TotalSeconds + " s ago")
    } else { Add "pose.txt not found: $pose" }
    $terrain = Join-Path $gmodData 'garrycraft\terrain.txt'
    if (Test-Path $terrain) {
        Add ("terrain.txt: " + (Get-Content $terrain -TotalCount 1))
        Add ("modified " + [int]((Get-Date) - (Get-Item $terrain).LastWriteTime).TotalSeconds + " s ago")
    } else { Add "terrain.txt not found: $terrain" }
    $light = Join-Path $gmodData 'garrycraft\light.txt'
    if (Test-Path $light) { Add ("light.txt: " + (Get-Content $light -TotalCount 1) + " (modified " + (Get-Item $light).LastWriteTime + ")") } else { Add "light.txt not found (Minecraft light not sent)" }
    foreach ($name in @('mobs.txt', 'props.txt', 'vehicle.txt', 'events.txt', 'mc_events.txt', 'pose_frame.txt', 'render_seq.txt', 'destroy_stage_0.png', 'npcs.txt', 'screen.txt')) {
        $f = Join-Path $gmodData "garrycraft\$name"
        if (Test-Path $f) {
            $lines = @(Get-Content $f)
            Add ("$name: " + $lines.Count + " lines, header '" + $lines[0] + "', modified " + (Get-Item $f).LastWriteTime)
        } else { Add "$name: missing" }
    }

    $gmod = Split-Path -Parent $gmodData
    Add ''
    Add '--- Addons Garry''s Mod ---'
    Get-ChildItem (Join-Path $gmod 'addons') -Directory -ErrorAction SilentlyContinue | ForEach-Object { Add "addon: $($_.Name)" }
    $client = Join-Path $gmod 'addons\garrycraft\lua\autorun\client\garrycraft_camera.lua'
    $server = Join-Path $gmod 'addons\garrycraft\lua\autorun\server\garrycraft_server.lua'
    Add ("client lua present: " + (Test-Path $client) + $(if (Test-Path $client) { "  (" + (Get-Item $client).LastWriteTime + ")" } else { '' }))
    Add ("server lua present: " + (Test-Path $server))

    Add ''
    Add '--- GMod addon log ---'
    $journal = Join-Path $gmodData 'garrycraft\journal.txt'
    if (Test-Path $journal) { Get-Content $journal -Encoding UTF8 | Select-Object -Last 60 | ForEach-Object { Add $_ } }
    else { Add "journal.txt not found: the GMod addon may not have loaded" }

    Add ''
    Add '--- Compositor (ReShade) ---'
    $clog = Join-Path $gmodData 'garrycraft\compositeur.txt'
    Add ('Installation: ' + $(if (Test-Path $clog) { (Get-Content $clog -Raw -Encoding UTF8).Trim() } else { 'no record (old installer)' }))
    $root = Split-Path -Parent $gmod
    $exe64 = @((Join-Path $root 'gmod_win64.exe'), (Join-Path $root 'bin\win64\gmod_win64.exe'), (Join-Path $root 'bin\win64\gmod.exe')) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    Add ('GMod 64-bit: ' + $(if ($exe64) { $exe64 } else { 'not found' }))
    $bin = Join-Path $root 'bin\win64'
    foreach ($f in @('bin\win64\d3d9.dll', 'bin\win64\ReShade.ini', 'd3d9.dll', 'garrycraft-addons\GarryCraft.addon64')) {
        $p = Join-Path $root $f
        Add ("$f: " + $(if (Test-Path $p) { 'present (' + (Get-Item $p).LastWriteTime + ')' } else { 'MISSING' }))
    }
    $rlog = Join-Path $bin 'ReShade.log'
    if (Test-Path $rlog) {
        Add 'ReShade.log (useful lines):'
        Get-Content $rlog | Where-Object { $_ -match 'add-on|addon|GarryCraft|ERROR|WARN|Direct3D|d3d9' } | Select-Object -Last 25 | ForEach-Object { Add ('  ' + $_) }
    } else { Add 'ReShade.log missing (ReShade did not load in GMod)' }

    Add ''
    Add '--- GMod autoexec.cfg ---'
    $autoexec = Join-Path $gmod 'cfg\autoexec.cfg'
    if (Test-Path $autoexec) { Get-Content $autoexec | ForEach-Object { Add $_ } } else { Add 'missing' }
}

$file = Join-Path ([Environment]::GetFolderPath('Desktop')) 'diagnostic-garrycraft.txt'
[IO.File]::WriteAllLines($file, $out, (New-Object Text.UTF8Encoding($false)))
Start-Process notepad.exe $file
