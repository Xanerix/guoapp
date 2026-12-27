param(
    [Parameter(Mandatory)][string]$Device,
    [Parameter(Mandatory)][ValidateSet('before','after')][string]$Variant,
    [ValidateRange(1,1000)][int]$Round = 1,
    [string]$OutputDirectory = 'build/video-lab/drag'
)

$ErrorActionPreference = 'Stop'
$package = 'com.guoapp.bench'
$remote = "/sdcard/Android/data/$package/files/video-fixture/last.log"
$route = "/$($Variant.ToLowerInvariant())drag"
$base = Join-Path $OutputDirectory "drag-$Variant-$Round"
$metrics = Join-Path $PSScriptRoot 'metrics.py'

function Get-PlaybackSurface {
    $pattern = '(?:^|\{)((?:[a-fA-F0-9]+ )?SurfaceView\[com\.guoapp\.bench/com\.guoapp\.MainActivity\]\(BLAST\)#\d+)(?:\s|$)'
    $layers = adb -s $Device shell dumpsys SurfaceFlinger --list | Select-String -Pattern $pattern
    if ($layers) { return $layers[-1].Matches[0].Groups[1].Value }
}

if (!(adb -s $Device shell pm path $package)) { throw '找不到独立测试应用' }
if ((adb -s $Device shell dumpsys window policy | Select-String '^\s*showing=true')) { throw '手机已锁定' }
foreach ($suffix in '.log','.sf','.periods') {
    if (Test-Path -LiteralPath "$base$suffix") { throw "记录已存在 $base$suffix" }
}
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$temperature = adb -s $Device shell dumpsys battery | Select-String 'temperature:'
if ($temperature -and [int](($temperature.Line -split ':')[-1].Trim()) -ge 420) { throw '请先等待手机降温' }
$screen = [System.Collections.Generic.HashSet[string]]::new()
$periods = [System.Collections.Generic.List[int]]::new()
adb -s $Device shell am force-stop $package
$launch = adb -s $Device shell am start -W -n "$package/com.guoapp.MainActivity" --es route $route
if (!($launch -match 'Status: ok')) { throw '启动失败' }

try {
    $appPid = adb -s $Device shell pidof $package
    if (!$appPid) { throw '测试进程已退出' }
    Start-Sleep -Milliseconds 1100
    $layer = Get-PlaybackSurface
    $complete = $false
    for ($i = 0; $i -lt 220; $i++) {
        if (!$layer) { $layer = Get-PlaybackSurface }
        if ($layer) {
            $rows = adb -s $Device shell "dumpsys SurfaceFlinger --latency '$layer'"
            if ($rows.Count -gt 2 -and $rows[0] -match '^\d+$') {
                $periods.Add([int]$rows[0])
                foreach ($row in $rows) {
                    if ($row -match '^\d+\s+\d+\s+\d+$') { [void]$screen.Add($row) }
                }
            } else {
                $layer = $null
            }
        }
        if ($i % 4 -eq 0) {
            if ($i -gt 15 -and ((adb -s $Device shell "test -s $remote && echo finished") -match 'finished')) {
                $complete = $true
                break
            }
            $errors = adb -s $Device logcat -d "--pid=$appPid" -v tag -s 'flutter:I' | Select-String 'GUO_VIDEO \d+ (failure|waiting)|E/flutter'
            if ($errors -or !(adb -s $Device shell pidof $package)) { throw '未完成拖动测试，请查看测试应用日志' }
        }
        Start-Sleep -Milliseconds 315
    }
    if (!$complete -or $screen.Count -lt 120) { throw '未取得完整的应用图层帧记录' }
    adb -s $Device pull $remote "$base.log"
    if ($LASTEXITCODE) { throw '读取记录失败' }
    $lines = Get-Content -LiteralPath "$base.log"
    if (!($lines -match "suite $route$") -or !($lines -match "variant $Variant$")) { throw '记录版本不匹配' }
    $screen | Set-Content -LiteralPath "$base.sf" -Encoding utf8NoBOM
    $periods | Set-Content -LiteralPath "$base.periods" -Encoding utf8NoBOM
    python $metrics "$base.log"
    if ($LASTEXITCODE) { throw '记录未通过校验' }
} finally {
    adb -s $Device shell am force-stop $package
}
