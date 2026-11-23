param(
    [string]$Sdk = $env:ANDROID_HOME
)

$ErrorActionPreference = 'Stop'
if (-not $Sdk) { throw 'Set ANDROID_HOME or pass -Sdk.' }

function Invoke-Checked([string]$Tool, [string[]]$Arguments) {
    & $Tool @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Tool failed ($LASTEXITCODE)." }
}

$tools = Join-Path $Sdk 'build-tools/35.0.0'
$platform = Join-Path $Sdk 'platforms/android-35/android.jar'
$app = Join-Path $PSScriptRoot 'app'
$gradle = Get-Content -Raw (Join-Path $app 'build.gradle')
function Read-Setting([string]$Name) {
    $match = [regex]::Match($gradle, "(?m)^\s*$Name\s+'?([\w.]+)'?\s*$")
    if (-not $match.Success) { throw "Missing $Name in app/build.gradle." }
    $match.Groups[1].Value
}
$packageName = Read-Setting 'applicationId'
$minSdk = Read-Setting 'minSdk'
$targetSdk = Read-Setting 'targetSdk'
$compileSdk = Read-Setting 'compileSdk'
$platform = Join-Path $Sdk "platforms/android-$compileSdk/android.jar"
$build = Join-Path $PSScriptRoot ('app/build/sdk-debug/' + [guid]::NewGuid())
$classes = Join-Path $build 'classes'
$dex = Join-Path $build 'dex'
New-Item -ItemType Directory $classes, $dex | Out-Null
$manifest = Join-Path $build 'AndroidManifest.xml'
[xml]$manifestXml = Get-Content -Raw -Encoding UTF8 (Join-Path $app 'src/main/AndroidManifest.xml')
$manifestXml.DocumentElement.SetAttribute('package', $packageName)
$manifestXml.Save($manifest)

$sources = Get-ChildItem (Join-Path $PSScriptRoot 'app/src/main/java') -Recurse -Filter '*.java'
Invoke-Checked 'javac' (@('--release', '17', '-encoding', 'UTF-8',
    '-classpath', $platform, '-d', $classes) + @($sources.FullName))
$classJar = Join-Path $build 'classes.jar'
Invoke-Checked 'jar' @('--create', '--file', $classJar, '-C', $classes, '.')
Invoke-Checked (Join-Path $tools 'd8.bat') @('--lib', $platform,
    '--min-api', $minSdk, '--output', $dex, $classJar)

$unsigned = Join-Path $build 'unsigned.apk'
$aligned = Join-Path $build 'aligned.apk'
Invoke-Checked (Join-Path $tools 'aapt2.exe') @('link', '-I', $platform, '--manifest', $manifest,
    '--min-sdk-version', $minSdk, '--target-sdk-version', $targetSdk,
    '--version-code', (Read-Setting 'versionCode'), '--version-name', (Read-Setting 'versionName'),
    '--debug-mode', '-o', $unsigned)
Invoke-Checked 'jar' @('--update', '--file', $unsigned, '-C', $dex, 'classes.dex')
Invoke-Checked (Join-Path $tools 'zipalign.exe') @('-f', '4', $unsigned, $aligned)

$keyDirectory = Join-Path $PSScriptRoot 'app/build'
$key = Join-Path $env:USERPROFILE '.android/debug.keystore'
if (-not (Test-Path -LiteralPath $key)) {
    New-Item -ItemType Directory (Split-Path $key) -Force | Out-Null
    Invoke-Checked 'keytool' @('-genkeypair', '-keystore', $key, '-storepass', 'android',
        '-alias', 'androiddebugkey', '-keypass', 'android', '-dname', 'CN=Android Debug,O=Android,C=US',
        '-keyalg', 'RSA', '-keysize', '2048', '-validity', '10000')
}
$apk = Join-Path $keyDirectory 'rainstudent-debug.apk'
Invoke-Checked (Join-Path $tools 'apksigner.bat') @('sign', '--ks', $key, '--ks-pass', 'pass:android',
    '--ks-key-alias', 'androiddebugkey', '--out', $apk, $aligned)
Invoke-Checked (Join-Path $tools 'apksigner.bat') @('verify', '--verbose', $apk)
Write-Output $apk
