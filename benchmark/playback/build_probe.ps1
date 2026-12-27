param([string]$NdkPath = "$env:LOCALAPPDATA\Android\Sdk\ndk\28.2.13676358")

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path
$compiler = Join-Path $NdkPath 'toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android24-clang.cmd'
if (!(Test-Path -LiteralPath $compiler)) { throw 'Android ARM64 compiler not found' }
$stage = Join-Path $root 'build/resume-lab/probe'
$destination = Join-Path $root 'android/app/src/profile/jniLibs/arm64-v8a'
New-Item -ItemType Directory -Path $stage,$destination -Force | Out-Null
$bridge = Join-Path $root 'native/bridge/main.go'
$input = Get-Content -LiteralPath $bridge -Raw
if (!$input.Contains('core.NativeRequest(')) { throw 'Unexpected Go bridge' }
$input.Replace('core.NativeRequest(', 'core.PlaybackProbeRequest(') | Set-Content -LiteralPath "$stage/main.go" -NoNewline -Encoding utf8NoBOM
$map = @{}
$map[$bridge] = "$stage/main.go"
$map[(Join-Path $root 'native/core/fixture_mobile.go')] = Join-Path $root 'benchmark/playback/native/fixture.go'
@{ Replace = $map } | ConvertTo-Json | Set-Content -LiteralPath "$stage/overlay.json" -Encoding utf8NoBOM
$settings = @{
    GOOS = 'android'
    GOARCH = 'arm64'
    CGO_ENABLED = '1'
    CC = $compiler
    CGO_CFLAGS = '-O2 -ffunction-sections -fdata-sections'
    CGO_LDFLAGS = '-Wl,-z,max-page-size=16384 -Wl,--pack-dyn-relocs=android -Wl,--gc-sections -Wl,--as-needed'
}
$old = @{}
Push-Location -LiteralPath "$root/native"
try {
    foreach ($name in $settings.Keys) {
        $old[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $settings[$name])
    }
    go build -trimpath -buildvcs=false -buildmode=c-shared "-overlay=$stage/overlay.json" -o "$stage/libguo_player_probe.so" ./bridge
    if ($LASTEXITCODE) { throw 'Unable to compile the proxy probe' }
    Copy-Item -LiteralPath "$stage/libguo_player_probe.so" -Destination "$destination/libguo_player_probe.so"
} finally {
    Pop-Location
    foreach ($name in $old.Keys) { [Environment]::SetEnvironmentVariable($name, $old[$name]) }
}
