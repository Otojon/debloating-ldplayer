# debloating-ldplayer

One-click LDPlayer root + Kitsune setup script.

## Usage

Run PowerShell as normal user:

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
.\Root-LDPlayer-OneClick.ps1
```

Default target is LDPlayer instance index `2`.

Useful options:

```powershell
.\Root-LDPlayer-OneClick.ps1 -InstanceIndex 0
.\Root-LDPlayer-OneClick.ps1 -DeviceSerial emulator-5558
.\Root-LDPlayer-OneClick.ps1 -ForceKitsuneSystemInstall
.\Root-LDPlayer-OneClick.ps1 -SkipBeerus
.\Root-LDPlayer-OneClick.ps1 -DryRun
```

What it does:

- Enables LDPlayer root and ADB debug in the instance config.
- Converts the instance to standalone system VMDK.
- Verifies `/system` is writable.
- Downloads and installs Kitsune Mask from this repo.
- Runs Kitsune system-mode installer when Magisk is not active.
- Downloads and installs Beerus Framework v1.1.0.
- Grants Beerus Magisk root policy when possible.
