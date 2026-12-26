# Windows Release 构建脚本（自动绕过 MSBuild/gen_snapshot 对中文路径的编码截断问题）
$ErrorActionPreference = "Stop"
$env:Path = "C:\devtools\flutter\bin;$env:Path"
$engineVerFile = "C:\devtools\flutter\bin\internal\engine.version"
if ([string]::IsNullOrEmpty($env:FLUTTER_PREBUILT_ENGINE_VERSION) -and (Test-Path $engineVerFile)) {
  $env:FLUTTER_PREBUILT_ENGINE_VERSION = (Get-Content $engineVerFile -Raw).Trim()
}

$projectDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$parentDir = Split-Path -Parent $projectDir
$folderName = Split-Path -Leaf $projectDir

# 寻找一个未占用的盘符用于临时纯 ASCII 映射（无需管理员权限，退出自动解除）
$driveLetter = @("Z", "Y", "X", "W", "V") | Where-Object { -not (Test-Path "${_}:\") } | Select-Object -First 1
if (-not $driveLetter) {
  throw "未找到可用临时盘符用于构建映射"
}

$mappedRoot = "${driveLetter}:"
$mappedProject = "$mappedRoot\$folderName"
Write-Host "Mapping $parentDir -> $mappedRoot for clean MSBuild/Flutter compilation..."
subst $mappedRoot "$parentDir"
try {
  Push-Location $mappedProject
  $cmakeCache = Join-Path $mappedProject "build\windows\x64\CMakeCache.txt"
  if (Test-Path $cmakeCache) {
    $cacheText = Get-Content $cmakeCache -Raw -ErrorAction SilentlyContinue
    if ($cacheText -and ($cacheText -notlike "*$($mappedProject.Replace('\','/'))*")) {
      Write-Host "Clearing stale build\windows cache from previous path..."
      Remove-Item (Join-Path $mappedProject "build\windows") -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
  $staleAssets = Join-Path $mappedProject "build\windows\x64\runner\Release\data\flutter_assets"
  if (Test-Path $staleAssets) {
    Remove-Item $staleAssets -Recurse -Force -ErrorAction SilentlyContinue
  }
  $staleRes = Join-Path $mappedProject "build\windows\x64\runner\anime_client.dir\Release\Runner.res"
  if (Test-Path $staleRes) {
    Remove-Item $staleRes -Force -ErrorAction SilentlyContinue
  }
  flutter pub get
  flutter build windows --release --tree-shake-icons --split-debug-info=build\symbols
  if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
  }
} finally {
  Pop-Location -ErrorAction SilentlyContinue
  subst $mappedRoot /D | Out-Null
}

$releaseDir = Join-Path $projectDir "build\windows\x64\runner\Release"

# 移除桌面端无用的 Web 播放器脚本资源（如 media_kit web hls.js），保持产物干净精简
$unusedWebAssets = Join-Path $releaseDir "data\flutter_assets\packages\media_kit\assets\web"
if (Test-Path $unusedWebAssets) {
  Remove-Item $unusedWebAssets -Recurse -Force -ErrorAction SilentlyContinue
}

$tsSrc = Join-Path $projectDir "bin\TorrServer-windows-amd64.exe"
if (Test-Path $tsSrc) {
  $tsDestDir = Join-Path $releaseDir "bin"
  New-Item -ItemType Directory -Force -Path $tsDestDir | Out-Null
  Copy-Item $tsSrc (Join-Path $tsDestDir "TorrServer-windows-amd64.exe") -Force
  Write-Host "Bundled TorrServer-windows-amd64.exe into Release\bin\"
}

$allFiles = Get-ChildItem $releaseDir -Recurse -File
$totalMb = [math]::Round(($allFiles | Measure-Object Length -Sum).Sum / 1MB, 2)
$coreMb = [math]::Round((($allFiles | Where-Object { $_.Name -ne "TorrServer-windows-amd64.exe" }) | Measure-Object Length -Sum).Sum / 1MB, 2)

Write-Host ""
Write-Host "Build complete! Core App: $coreMb MB (Total with optional TorrServer: $totalMb MB)"
Write-Host $releaseDir
