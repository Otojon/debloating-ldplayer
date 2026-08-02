param(
    [int]$InstanceIndex = 2,
    [string]$DeviceSerial = "",
    [string]$LDPlayerDir = "C:\LDPlayer\LDPlayer9",
    [string]$KitsuneUrl = "https://raw.githubusercontent.com/Otojon/debloating-ldplayer/main/apks/kitsune-mask-26.4-current.apk",
    [string]$BeerusUrl = "https://github.com/hakaioffsec/beerus-android/releases/download/1.1.0/Beerus-Framework-V1.1.0.apk",
    [switch]$ForceKitsuneSystemInstall,
    [switch]$SkipBeerus,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

function Info($Message) {
    Write-Host "[*] $Message"
}

function Ok($Message) {
    Write-Host "[+] $Message"
}

function Fail($Message) {
    throw "[-] $Message"
}

function Run-Exe {
    param(
        [string]$File,
        [string[]]$ArgumentList,
        [switch]$AllowFail
    )

    $display = "$File $($ArgumentList -join ' ')"
    if ($DryRun) {
        Info "DRY: $display"
        return ""
    }

    $output = & $File @ArgumentList 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0 -and -not $AllowFail) {
        $text = ($output | Out-String).Trim()
        Fail "$display failed with exit code $code`n$text"
    }
    return ($output | Out-String)
}

function Set-JsonProperty {
    param(
        [object]$Object,
        [string]$Name,
        [object]$Value
    )

    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) {
        $prop.Value = $Value
    } else {
        $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value
    }
}

function Wait-ForAdbDevice {
    param(
        [string]$Adb,
        [string]$WantedSerial
    )

    if ($DryRun) {
        if ($WantedSerial) { return $WantedSerial }
        return "emulator-5558"
    }

    if (-not $DryRun) {
        Run-Exe $Adb @("wait-for-device") | Out-Null
    }

    for ($i = 0; $i -lt 60; $i++) {
        $devices = Run-Exe $Adb @("devices") -AllowFail
        $lines = $devices -split "`r?`n" | Where-Object { $_ -match "`tdevice$" }
        if ($WantedSerial) {
            if ($lines | Where-Object { $_.StartsWith("$WantedSerial`t") }) {
                return $WantedSerial
            }
        } elseif ($lines.Count -gt 0) {
            return (($lines[0] -split "`t")[0]).Trim()
        }
        Start-Sleep -Seconds 2
    }

    Fail "No ADB device became ready"
}

function Adb {
    param(
        [string[]]$AdbArgs,
        [switch]$AllowFail
    )

    return Run-Exe $script:AdbPath (@("-s", $script:Serial) + $AdbArgs) -AllowFail:$AllowFail
}

function AdbShell {
    param(
        [string]$Command,
        [switch]$Root,
        [switch]$AllowFail
    )

    if ($Root) {
        return Adb @("shell", "su", "-c", $Command) -AllowFail:$AllowFail
    }
    return Adb @("shell", $Command) -AllowFail:$AllowFail
}

function Download-File {
    param(
        [string]$Url,
        [string]$OutFile
    )

    if (Test-Path -LiteralPath $OutFile) {
        Ok "Already downloaded: $OutFile"
        return
    }

    Info "Downloading: $Url"
    if ($DryRun) {
        Info "DRY: save to $OutFile"
        return
    }
    Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $OutFile
}

function Test-MagiskActive {
    $out = AdbShell "magisk -v" -Root -AllowFail
    return ($out -match "MAGISK|kitsune|delta|Magisk")
}

function Install-KitsuneSystemMode {
    param([string]$ApkPath)

    Info "Installing Kitsune APK app"
    Adb @("install", "-r", "-d", $ApkPath) | Out-Null
    Adb @("push", $ApkPath, "/sdcard/Download/kitsune-systemmagisk.apk") | Out-Null

    $installer = @'
set -eu
APK=/sdcard/Download/kitsune-systemmagisk.apk
TMP=/data/local/tmp/kitsune-system-install
rm -rf "$TMP"
mkdir -p "$TMP"
cd "$TMP"
unzip -o "$APK" "META-INF/com/google/android/update-binary" >/dev/null
chmod 755 META-INF/com/google/android/update-binary
SYSTEMMODE=true sh META-INF/com/google/android/update-binary dummy 1 "$APK"
'@

    $tmpScript = Join-Path $script:WorkDir "install-kitsune-system.sh"
    Set-Content -LiteralPath $tmpScript -Value $installer -Encoding ASCII
    Adb @("push", $tmpScript, "/data/local/tmp/install-kitsune-system.sh") | Out-Null

    Info "Running Kitsune system-mode installer"
    AdbShell "sh /data/local/tmp/install-kitsune-system.sh" -Root | Write-Host
}

function Get-NewPackageAfterInstall {
    param(
        [string[]]$Before,
        [string[]]$After
    )

    $beforeSet = @{}
    foreach ($line in $Before) {
        if ($line -match "^package:(.+)$") {
            $beforeSet[$Matches[1].Trim()] = $true
        }
    }

    $new = @()
    foreach ($line in $After) {
        if ($line -match "^package:(.+)$") {
            $pkg = $Matches[1].Trim()
            if (-not $beforeSet.ContainsKey($pkg)) {
                $new += $pkg
            }
        }
    }

    $beerus = $new | Where-Object { $_ -match "beerus|hakai|hakaioffsec" } | Select-Object -First 1
    if ($beerus) { return $beerus }
    if ($new.Count -eq 1) { return $new[0] }
    return ""
}

function Grant-MagiskRoot {
    param([string]$PackageName)

    if (-not $PackageName) {
        Info "No package name found for root policy. Skipping Magisk policy grant."
        return
    }

    $grant = @'
pkg="$1"
uid="$(cmd package list packages -U "$pkg" | sed -n 's/.* uid:\([0-9][0-9]*\).*/\1/p' | head -n 1)"
if [ -z "$uid" ]; then
  echo "No UID found for $pkg"
  exit 1
fi
magisk --sqlite "DELETE FROM policies WHERE uid=$uid;"
magisk --sqlite "INSERT INTO policies (uid,policy,until,logging,notification) VALUES($uid,2,0,1,1);"
echo "Granted Magisk root policy to $pkg uid=$uid"
'@

    $tmpScript = Join-Path $script:WorkDir "grant-magisk-root.sh"
    Set-Content -LiteralPath $tmpScript -Value $grant -Encoding ASCII
    Adb @("push", $tmpScript, "/data/local/tmp/grant-magisk-root.sh") | Out-Null
    AdbShell "sh /data/local/tmp/grant-magisk-root.sh '$PackageName'" -Root | Write-Host
}

$LdConsole = Join-Path $LDPlayerDir "ldconsole.exe"
$script:AdbPath = Join-Path $LDPlayerDir "adb.exe"
$ConfigPath = Join-Path $LDPlayerDir "vms\config\leidian$InstanceIndex.config"
$VmDir = Join-Path $LDPlayerDir "vms\leidian$InstanceIndex"
$SharedSystemVmdk = Join-Path $LDPlayerDir "system.vmdk"
$LocalSystemVmdk = Join-Path $VmDir "system.vmdk"
$script:WorkDir = Join-Path $PSScriptRoot ".work"
$DownloadDir = Join-Path $script:WorkDir "downloads"
$BackupDir = Join-Path $script:WorkDir ("backup-" + (Get-Date -Format "yyyyMMdd-HHmmss"))

if (-not (Test-Path -LiteralPath $LdConsole)) { Fail "ldconsole.exe not found: $LdConsole" }
if (-not (Test-Path -LiteralPath $script:AdbPath)) { Fail "adb.exe not found: $script:AdbPath" }
if (-not (Test-Path -LiteralPath $ConfigPath)) { Fail "LDPlayer config not found: $ConfigPath" }
if (-not (Test-Path -LiteralPath $VmDir)) { Fail "LDPlayer VM dir not found: $VmDir" }
if (-not (Test-Path -LiteralPath $SharedSystemVmdk)) { Fail "Shared system.vmdk not found: $SharedSystemVmdk" }

New-Item -ItemType Directory -Force -Path $DownloadDir | Out-Null
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null

Info "Stopping LDPlayer index $InstanceIndex before disk/config edits"
Run-Exe $LdConsole @("quit", "--index", "$InstanceIndex") -AllowFail | Out-Null
Start-Sleep -Seconds 5

Copy-Item -LiteralPath $ConfigPath -Destination (Join-Path $BackupDir "leidian$InstanceIndex.config") -Force

if (-not (Test-Path -LiteralPath $LocalSystemVmdk)) {
    Info "Creating standalone writable system VMDK. This can take time."
    if (-not $DryRun) {
        Copy-Item -LiteralPath $SharedSystemVmdk -Destination $LocalSystemVmdk -Force
    } else {
        Info "DRY: copy $SharedSystemVmdk to $LocalSystemVmdk"
    }
} else {
    Ok "Standalone system VMDK already exists"
}

Info "Enabling LDPlayer root, ADB debug, standalone system VMDK"
$config = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json
Set-JsonProperty $config "basicSettings.rootMode" $true
Set-JsonProperty $config "basicSettings.adbDebug" 2
Set-JsonProperty $config "basicSettings.standaloneSysVmdk" $true
if (-not $DryRun) {
    $json = $config | ConvertTo-Json -Depth 20
    Set-Content -LiteralPath $ConfigPath -Value $json -Encoding UTF8
}

Info "Starting LDPlayer index $InstanceIndex"
Run-Exe $LdConsole @("launch", "--index", "$InstanceIndex") | Out-Null
Start-Sleep -Seconds 12

$script:Serial = Wait-ForAdbDevice $script:AdbPath $DeviceSerial
Ok "ADB device: $script:Serial"

$rootCheck = AdbShell "id" -Root -AllowFail
if ((-not $DryRun) -and $rootCheck -notmatch "uid=0") {
    Fail "LDPlayer su root is not working. Open LDPlayer settings and confirm Root permission is enabled."
}
Ok "LDPlayer root works"

Info "Testing system remount"
AdbShell "mount -o rw,remount /system 2>/dev/null || mount -o rw,remount /; touch /system/.codex_rw_test && rm /system/.codex_rw_test" -Root | Out-Null
Ok "System write test passed"

$KitsuneApk = Join-Path $DownloadDir "kitsune-mask.apk"
$BeerusApk = Join-Path $DownloadDir "Beerus-Framework-V1.1.0.apk"
$BundledKitsuneApk = Join-Path $PSScriptRoot "apks\kitsune-mask-26.4-current.apk"
if (Test-Path -LiteralPath $BundledKitsuneApk) {
    Info "Using bundled Kitsune APK: $BundledKitsuneApk"
    if (-not $DryRun) {
        Copy-Item -LiteralPath $BundledKitsuneApk -Destination $KitsuneApk -Force
    }
} else {
    Download-File $KitsuneUrl $KitsuneApk
}

if ((Test-MagiskActive) -and -not $ForceKitsuneSystemInstall) {
    Ok "Magisk/Kitsune already active. Skipping system installer."
} else {
    Install-KitsuneSystemMode $KitsuneApk
    Info "Rebooting after Kitsune install"
    Adb @("reboot") | Out-Null
    Start-Sleep -Seconds 18
    $script:Serial = Wait-ForAdbDevice $script:AdbPath $DeviceSerial
    Start-Sleep -Seconds 8

    if ((-not $DryRun) -and -not (Test-MagiskActive)) {
        Fail "Kitsune APK installed, but Magisk daemon is not active after reboot"
    }
    Ok "Kitsune/Magisk active"
}

if (-not $SkipBeerus) {
    Download-File $BeerusUrl $BeerusApk
    $before = (Adb @("shell", "pm", "list", "packages")) -split "`r?`n"
    Info "Installing Beerus Framework"
    Adb @("install", "-r", "-d", $BeerusApk) | Out-Null
    $after = (Adb @("shell", "pm", "list", "packages")) -split "`r?`n"
    $beerusPkg = Get-NewPackageAfterInstall $before $after
    if (-not $beerusPkg) {
        $beerusPkg = ((Adb @("shell", "pm", "list", "packages")) -split "`r?`n" |
            Where-Object { $_ -match "beerus|hakai|hakaioffsec" } |
            Select-Object -First 1) -replace "^package:", ""
    }
    Ok "Beerus package: $beerusPkg"
    Grant-MagiskRoot $beerusPkg
}

$magiskVersion = AdbShell "magisk -v" -Root -AllowFail
Ok "Done. Magisk: $($magiskVersion.Trim())"
Ok "Backup saved: $BackupDir"
