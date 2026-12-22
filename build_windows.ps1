# Windows Release 构建脚本（自动绕过 MSBuild/gen_snapshot 对中文路径的编码截断问题）
$ErrorActionPreference = "Stop"
$env:Path = "C:\devtools\flutter\bin;$env:Path"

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
  flutter pub get
  flutter build windows --release
  if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
  }
} finally {
  Pop-Location -ErrorAction SilentlyContinue
  subst $mappedRoot /D | Out-Null
}

$releaseDir = Join-Path $projectDir "build\windows\x64\runner\Release"
$tsSrc = Join-Path $projectDir "bin\TorrServer-windows-amd64.exe"
if (Test-Path $tsSrc) {
  $tsDestDir = Join-Path $releaseDir "bin"
  New-Item -ItemType Directory -Force -Path $tsDestDir | Out-Null
  Copy-Item $tsSrc (Join-Path $tsDestDir "TorrServer-windows-amd64.exe") -Force
  Write-Host "Bundled TorrServer-windows-amd64.exe into Release\bin\"
}

Write-Host ""
Write-Host "Build complete! Output directory:"
Write-Host $releaseDir
