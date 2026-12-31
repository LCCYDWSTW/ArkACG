# Android ARM64 Release APK 构建脚本（自动临时 ASCII 盘符映射，绕过 Gradle/NDK 中文路径问题）
$ErrorActionPreference = "Stop"
# AGP 9.x / Kotlin 2.4 需要 JDK 21（优先选用本机 C:\devtools\jdk21）
if (Test-Path "C:\devtools\jdk21") {
  $javaExe = Get-ChildItem "C:\devtools\jdk21" -Recurse -Filter "java.exe" -ErrorAction SilentlyContinue | Where-Object { $_.FullName -like "*\bin\java.exe" } | Select-Object -First 1
  if ($javaExe) {
    $jdk21Home = Split-Path -Parent (Split-Path -Parent $javaExe.FullName)
    $env:JAVA_HOME = $jdk21Home
    $env:Path = "$jdk21Home\bin;$env:Path"
    Write-Host "Using JDK 21: $jdk21Home"
  }
}
$env:Path = "C:\devtools\flutter\bin;C:\devtools\android-sdk\platform-tools;$env:Path"
$engineVerFile = "C:\devtools\flutter\bin\internal\engine.version"
if ([string]::IsNullOrEmpty($env:FLUTTER_PREBUILT_ENGINE_VERSION) -and (Test-Path $engineVerFile)) {
  $env:FLUTTER_PREBUILT_ENGINE_VERSION = (Get-Content $engineVerFile -Raw).Trim()
}

$projectDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$parentDir = Split-Path -Parent $projectDir
$folderName = Split-Path -Leaf $projectDir

$driveLetter = @("Z", "Y", "X", "W", "V") | Where-Object { -not (Test-Path "${_}:\") } | Select-Object -First 1
if (-not $driveLetter) {
  throw "未找到可用临时盘符用于构建映射"
}

$mappedRoot = "${driveLetter}:"
$mappedProject = "$mappedRoot\$folderName"
Write-Host "Mapping $parentDir -> $mappedRoot for clean Android Gradle/Flutter compilation..."
subst $mappedRoot "$parentDir"
try {
  Push-Location $mappedProject
  flutter pub get
  flutter build apk --release --target-platform android-arm64 --tree-shake-icons --split-debug-info=build\symbols-android
  if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
  }
} finally {
  Pop-Location -ErrorAction SilentlyContinue
  subst $mappedRoot /D | Out-Null
}

$apkPath = Join-Path $projectDir "build\app\outputs\flutter-apk\app-release.apk"
if (-not (Test-Path $apkPath)) {
  throw "未找到构建产物：$apkPath"
}
$apkMb = [math]::Round((Get-Item $apkPath).Length / 1MB, 2)
Write-Host ""
Write-Host "Android ARM64 Release APK Build Complete! Size: $apkMb MB"
Write-Host $apkPath
