<#
.SYNOPSIS
    Installs LineageOS 23.2 (Android 16) on the Lumia 950 XL (cityman), or prepares
    and installs LineageOS 24.0 (Android 17) on the Lumia 950 (talkman).

.DESCRIPTION
    -Device cityman (default) is the Lumia 950 XL, -Device talkman the Lumia 950.
    Each phone has its own LK, TWRP and official files. The SoC of the phone is
    checked in TWRP before anything is erased.

    -PrepareOnly does everything except the ROM: Full stops after LK, partitions,
    recovery, modem and provisioning; Update only replaces the LK.

    Full    Phone still on Windows (10 Mobile or WOA), unlocked with WPInternals.
            Runs the steps of the official Android4Lumia950 installer (Developer
            Menu, boot shim and LK on EFIESP; Android partitions; backup of the
            provisioning partitions; recovery and modem; provisioning), then boots
            the TWRP for the ROM, formats data and sideloads the ROM.
    Clean   Phone that already has LK and the Android partitions (for example
            LineageOS 18.1 from the official installer). Boots the TWRP for the ROM,
            formats data and sideloads the ROM.
    Update  Phone already on this LineageOS port. Boots the TWRP for the ROM
            and sideloads the ROM. Data is kept.

    Bootloader: every mode installs the LK in the 'lk' folder (lk2nd with a driver
    for the phone's panel: the fastboot menu is shown on screen). Full writes it to
    EFIESP instead of the official LK; Clean and Update replace the LK in the aboot
    partition when it is a different one, unless -KeepLk is given.

    Google apps: put the GApps zip in the 'gapps' folder (or pass -Gapps) and it is
    sideloaded right after the ROM. An update over a system with GApps needs it:
    without them again Android does not finish booting.

    Every file is checked (SHA-256) before it is written, and the installer stops
    with a message at the first error.

.EXAMPLE
    .\installer.ps1
.EXAMPLE
    .\installer.ps1 -Device talkman -Mode Full -PrepareOnly
.EXAMPLE
    .\installer.ps1 -Mode Update -Rom D:\lineage-23.2-20261030-UNOFFICIAL-cityman.zip
#>
[CmdletBinding()]
param(
    [ValidateSet('', 'Full', 'Clean', 'Update')]
    [string]$Mode = '',
    # Phone: cityman = Lumia 950 XL, talkman = Lumia 950.
    [ValidateSet('cityman', 'talkman')]
    [string]$Device = 'cityman',
    # Do everything except installing a ROM (Full and Update).
    [switch]$PrepareOnly,
    # Full: put the official Android4Lumia950 LK on EFIESP instead of the one in 'lk'.
    [switch]$OfficialLk,
    # ROM zip. Default: the only lineage-*-<device>.zip, or -<device>_mainline.zip (7.3
    # kernel), for this phone in the 'rom' folder.
    [string]$Rom = '',
    # Expected SHA-256 of the ROM zip. Default: SHA256SUMS (or <zip>.sha256) next to the zip.
    [string]$RomSha256 = '',
    # GApps zip sideloaded after the ROM. Default: the only .zip in the 'gapps' folder.
    [string]$Gapps = '',
    # Update without GApps even if the installed system has them (Android may not boot).
    [switch]$NoGapps,
    # Clean and Update: leave the LK in the aboot partition as it is.
    [switch]$KeepLk,
    # TWRP image. Default: twrp\twrp-cityman-a16.img or twrp\twrp-talkman-a17.img.
    [string]$Twrp = '',
    # EFIESP folder of the phone in mass storage mode (Full mode). Default: folder dialog.
    [string]$EfiEsp = '',
    # Folder with the official Android4Lumia950 installer (Full mode). Default: 'official'.
    [string]$OfficialDir = '',
    # adb and fastboot. Default: PATH, then a platform-tools folder next to the installer.
    [string]$AdbPath = '',
    [string]$FastbootPath = '',
    # Serial of the phone ('adb devices', 'fastboot devices') when several are
    # connected. Default: the installer asks which one.
    [string]$Serial = '',
    # Full mode, resume after an interruption, with the phone in LK:
    #   Partition = EFIESP already prepared (phone boots into LK)
    #   Modem     = Android partitions already created
    [ValidateSet('', 'Partition', 'Modem')]
    [string]$Resume = '',
    # Do not ask for administrator rights in Full mode.
    [switch]$NoElevate,
    # Wait for Enter before closing (used by the elevated window).
    [switch]$PauseAtEnd
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Root = $PSScriptRoot
# What changes between the two phones. The official installer keeps the 950 XL in
# the branch cityman-temp and the 950 in main: BCD, boot shim, Developer Menu,
# modem image and scripts are the same files, Stage2, LK and TWRP are not.
$Profiles = @{
    cityman = @{
        Phone = 'Lumia 950 XL'; SocIds = '207'; Lineage = '23.2'; LineageMajor = '23'; Android = '16'; Sdk = 36
        OfficialCommit = '5c215fda5daf73866a93dfad3b6473253552dfe5'; OfficialBranch = 'cityman-temp'; Pin = 'official'
        Twrp = 'twrp-cityman-a16.img'; TwrpUrl = 'https://github.com/giannoccarol/android_device_msft_cityman/releases'
        Lk = 'lk/emmc_appsboot.mbn'; OfficialLk = 'in fastboot the screen stays black'
    }
    talkman = @{
        Phone = 'Lumia 950'; SocIds = '251'; Lineage = '24.0'; LineageMajor = '24'; Android = '17'; Sdk = 37
        OfficialCommit = 'be3ed2323e6ab020e9f4e22e21d6f8b32c8b2341'; OfficialBranch = 'main'; Pin = 'official-talkman'
        Twrp = 'twrp-talkman-a17.img'; TwrpUrl = 'https://github.com/giannoccarol/android_device_msft_talkman/releases'
        Lk = 'lk/talkman/emmc_appsboot.mbn'; OfficialLk = 'in fastboot the screen has START at the top'
    }
}
# Everything that depends on the phone; called again when it is chosen in the menu.
function Set-Phone([string]$Name) {
    $script:Device = $Name
    $script:Phone = $Profiles[$Name]
    $script:PhoneName = "$($script:Phone.Phone) ($Name)"
    $script:RomFilter = "lineage-$($script:Phone.Lineage)-*-$Name*.zip"
    $script:OfficialCommit = $script:Phone.OfficialCommit
    $script:OfficialZipUrl = "https://github.com/Android4Lumia950/installer/archive/$($script:OfficialCommit).zip"
    $script:TwrpReleaseUrl = $script:Phone.TwrpUrl
    # LK with the bootloader menu on screen (lk2nd, one branch per phone; see lk/README.txt).
    $script:LkRel = $script:Phone.Lk
}
$DeviceGiven = $PSBoundParameters.ContainsKey('Device')
Set-Phone $Device
$PlatformToolsUrl = 'https://developer.android.com/tools/releases/platform-tools'
# Offered for download when adb or fastboot is missing (SHA-256 in checksums.sha256).
$PlatformToolsVersion = '37.0.1'
$PlatformToolsZip = "platform-tools_r$PlatformToolsVersion-win.zip"
$PlatformToolsZipUrl = "https://dl.google.com/android/repository/$PlatformToolsZip"
$UsbDriverUrl = 'https://developer.android.com/studio/run/win-usb'
$RemoteHelper = '/tmp/cityman-a16-helper.sh'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

$Provisioned = @('APDP', 'DBI', 'DDR', 'DPO', 'DPP', 'LIMITS', 'MODEM_FS1', 'MODEM_FS2',
    'MODEM_FSC', 'MODEM_FSG', 'MSADP', 'SEC', 'SSD', 'UEFI_BS_NV', 'UEFI_RT_NV')
$OfficialFiles = @('DATA/BCD', 'DATA/bootshim.efi', 'DATA/Stage2.efi', 'DATA/developermenu.efi',
    'DATA/emmc_appsboot.mbn', 'DATA/modem.img', 'DATA/twrp.img',
    'ui/boot.ums.connected.bmpx', 'ui/boot.ums.disconnected.bmpx', 'ui/boot.ums.waiting.bmpx')
# Upstream partition.sh finds the partition it just created with a substring grep:
# creating "boot" also matches "aboot", and mke2fs then formats aboot (where LK
# lives). The fix matches the exact name at the end of the line.
$PartitionFixOld = 'grep "${androidPartitions[i]}" | awk ''{print $1}'')'
$PartitionFixNew = 'grep -E "[[:space:]]${androidPartitions[i]}\$" | awk ''{print $1}'')'

$script:Adb = $null
$script:Fastboot = $null
$script:Pinned = $null
$script:OfficialRoot = $null
$script:WorkDir = $null
$script:BackupDir = $null
$script:TwrpPath = $null
$script:LkPath = $null
$script:LkSha = $null
$script:RomPath = $null
# The ROM is a build with the 7.3 kernel: its system is inside a super partition.
$script:RomMainline = $false
# The zip of the ROM puts back the Google apps of the installed system by itself.
$script:RomKeepsGapps = $false
$script:GappsPath = $null
$script:InstalledGapps = $false
$script:BootSha = $null
$script:BootSize = 0
$script:LogFile = $null
# The phone of this run: once chosen, every adb and fastboot command names it.
$script:PhoneSerial = $Serial
# Serials of the other connected phones, which are never touched.
$script:OtherPhones = @()
# Added to 'run the installer again' when a full install has to be resumed.
$script:RetryHint = ''

# ---------------------------------------------------------------------------
# Output and questions
# ---------------------------------------------------------------------------

function Write-Step([string]$Text) {
    Write-Host ''
    Write-Host "==> $Text" -ForegroundColor Cyan
}
function Write-Info([string]$Text) { Write-Host "    $Text" }
function Write-Ok([string]$Text) { Write-Host "    OK: $Text" -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host "    WARNING: $Text" -ForegroundColor Yellow }

# Stops the installer with a message for the user (caught at the bottom).
function Stop-Install([string]$Text) { throw "INSTALLER: $Text" }

function Read-Answer([string]$Prompt) {
    $a = Read-Host $Prompt
    if ($null -eq $a) { return '' }
    return $a.Trim()
}
function Confirm-Word([string]$Text, [string]$Word, [string]$StopText) {
    Write-Host ''
    Write-Host "    $Text" -ForegroundColor Yellow
    $a = Read-Answer "    Type $Word to continue (anything else stops)"
    # The word is case-sensitive on purpose; say so instead of stopping on 'yes'.
    if ($a -cne $Word -and $a -ieq $Word) {
        $a = Read-Answer "    Type $Word in capital letters"
    }
    if ($a -cne $Word) { Stop-Install $StopText }
}
function Confirm-YesNo([string]$Prompt) {
    $a = Read-Answer "    $Prompt [y/N]"
    return ($a -match '^(y|yes)$')
}
function Wait-Enter([string]$Text) {
    [void](Read-Host "    $Text Press Enter when ready")
}

# ---------------------------------------------------------------------------
# Files and hashes
# ---------------------------------------------------------------------------

function Join-Parts([string[]]$Parts) { return [System.IO.Path]::Combine($Parts) }

function Get-FullPath([string]$Path) {
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Get-Sha256Bytes([byte[]]$Bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') }) -join '') }
    finally { $sha.Dispose() }
}
function Get-Sha256Stream([System.IO.Stream]$Stream) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash($Stream) | ForEach-Object { $_.ToString('x2') }) -join '') }
    finally { $sha.Dispose() }
}
function Get-Sha256File([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# Text file with LF line endings, as the phone's shell needs it.
function Get-LfText([string]$Path) { return ([System.IO.File]::ReadAllText($Path) -replace "`r", '') }
function Get-Utf8Bytes([string]$Text) { return (New-Object System.Text.UTF8Encoding($false)).GetBytes($Text) }
function Save-LfText([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllBytes($Path, (Get-Utf8Bytes $Text))
}

function Read-Pinned {
    $file = Join-Parts @($Root, 'checksums.sha256')
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        Stop-Install "checksums.sha256 is missing next to installer.ps1. Download the installer again."
    }
    $map = @{}
    foreach ($line in Get-Content -LiteralPath $file) {
        $l = $line.Trim()
        if ($l -eq '' -or $l.StartsWith('#')) { continue }
        if ($l -notmatch '^([0-9a-fA-F]{64})\s+\*?(.+)$') { Stop-Install "Bad line in checksums.sha256: $l" }
        $key = $Matches[2].Trim()
        if (-not $map.ContainsKey($key)) { $map[$key] = @() }
        $map[$key] += $Matches[1].ToLowerInvariant()
    }
    return $map
}
function Assert-Pinned([string]$Key, [string]$Hash, [string]$What, [string]$Hint) {
    if (-not $script:Pinned.ContainsKey($Key)) { Stop-Install "checksums.sha256 has no entry for $Key." }
    if (@($script:Pinned[$Key]) -notcontains $Hash) {
        Stop-Install "$What has SHA-256 $Hash, which is not the expected file. $Hint"
    }
}

# ---------------------------------------------------------------------------
# Running adb and fastboot
# ---------------------------------------------------------------------------

# Quotes arguments for a Windows command line (CommandLineToArgvW rules).
function ConvertTo-ArgString([string[]]$Arguments) {
    $quoted = foreach ($a in $Arguments) {
        if ($a -eq '') { '""' }
        elseif ($a -notmatch '[\s"]') { $a }
        else {
            $s = $a -replace '(\\*)"', '$1$1\"'
            $s = $s -replace '(\\+)$', '$1$1'
            '"' + $s + '"'
        }
    }
    return ($quoted -join ' ')
}

function New-ToolProcess([string]$Exe, [string[]]$Arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ConvertTo-ArgString $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.CreateNoWindow = $true
    Write-Verbose ("run: {0} {1}" -f $Exe, $psi.Arguments)
    $p = [System.Diagnostics.Process]::Start($psi)
    $p.StandardInput.Close()
    return $p
}

# Runs a tool with captured output and a timeout.
function Invoke-Tool([string]$Exe, [string[]]$Arguments, [int]$TimeoutSec = 60) {
    $p = New-ToolProcess $Exe $Arguments
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $timedOut = $false
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        $timedOut = $true
        try { $p.Kill() } catch { }
        [void]$p.WaitForExit(5000)
    }
    $out = ''
    $err = ''
    if ($outTask.Wait(5000)) { $out = $outTask.Result }
    if ($errTask.Wait(5000)) { $err = $errTask.Result }
    $code = -1
    if (-not $timedOut) { $code = $p.ExitCode }
    $p.Dispose()
    return [pscustomobject]@{ ExitCode = $code; Out = $out; Err = $err; TimedOut = $timedOut }
}

# Runs a tool on the console (the user sees its output and progress). Waits for
# the process only, not for children such as an adb server it may start.
function Invoke-Console([string]$Exe, [string[]]$Arguments) {
    $argString = ConvertTo-ArgString $Arguments
    Write-Verbose ("run: {0} {1}" -f $Exe, $argString)
    $p = Start-Process -FilePath $Exe -ArgumentList $argString -NoNewWindow -PassThru
    $null = $p.Handle  # keeps ExitCode readable after exit (Windows PowerShell 5.1)
    $p.WaitForExit()
    return $p.ExitCode
}

function Get-Lines([string]$Text) {
    return @(($Text -replace "`r", '') -split "`n" | Where-Object { $_.Trim() -ne '' })
}

# Looks for adb or fastboot: PATH, then the usual folders next to the installer
# (platform-tools, bin, the installer folder itself, the official installer's bin),
# then a platform-tools folder extracted one or two levels deeper (Windows
# "Extract All" adds a folder named after the zip), then the usual SDK places.
function Find-Tool([string]$Name, [string]$FallbackDir) {
    $cmd = @(Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue)
    if ($cmd.Count -gt 0) { return $cmd[0].Path }
    $exe = $Name
    if (Test-IsWindows) { $exe = "$Name.exe" }
    $dirs = @((Join-Parts @($Root, 'platform-tools')), (Join-Parts @($Root, 'bin')), $Root,
        (Join-Parts @($Root, 'official', 'bin')))
    if ($FallbackDir) { $dirs += (Join-Parts @($FallbackDir, 'bin')) }
    foreach ($d in $dirs) {
        $p = Join-Parts @($d, $exe)
        if (Test-Path -LiteralPath $p -PathType Leaf) { return (Get-FullPath $p) }
    }
    $rootFull = Get-FullPath $Root
    $deeper = @(Get-ChildItem -LiteralPath $rootFull -Filter $exe -File -Recurse -Depth 3 -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName.Substring($rootFull.Length) -notmatch '^[\\/]?(downloads|work|backups|logs|tests)[\\/]' } |
        Sort-Object { $_.FullName.Length })
    if ($deeper.Count -gt 0) { return $deeper[0].FullName }
    $more = @()
    if ($env:LOCALAPPDATA) { $more += (Join-Parts @($env:LOCALAPPDATA, 'Android', 'Sdk', 'platform-tools')) }
    if (Test-IsWindows) { $more += 'C:\platform-tools'; $more += 'C:\adb' }
    foreach ($d in $more) {
        $p = Join-Parts @($d, $exe)
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    return $null
}

# Downloads Google's Platform Tools into the 'platform-tools' folder next to the installer.
function Get-PlatformTools {
    $dest = Join-Parts @($Root, 'platform-tools')
    if (Test-Path -LiteralPath $dest) {
        Stop-Install "$dest exists but has no adb or fastboot. Delete that folder and run the installer again."
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $dl = Join-Parts @($Root, 'downloads')
    New-Item -ItemType Directory -Force -Path $dl | Out-Null
    $zip = Join-Parts @($dl, $PlatformToolsZip)
    Write-Info "Downloading $PlatformToolsZipUrl ..."
    try { Invoke-WebRequest -Uri $PlatformToolsZipUrl -OutFile $zip -UseBasicParsing }
    catch { Stop-Install "Download failed: $($_.Exception.Message). Download the Platform Tools yourself ($PlatformToolsUrl) and extract the platform-tools folder next to installer.bat." }
    Assert-Pinned $PlatformToolsZip (Get-Sha256File $zip) "The downloaded $PlatformToolsZip" "Delete $zip and run the installer again."
    $tmp = Join-Parts @($dl, "platform-tools-$Stamp")
    Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
    $inner = Join-Parts @($tmp, 'platform-tools')
    if (-not (Test-Path -LiteralPath (Join-Parts @($inner, 'adb.exe')) -PathType Leaf)) { Stop-Install "Unexpected content in $zip." }
    Move-Item -LiteralPath $inner -Destination $dest
    Remove-Item -LiteralPath $tmp -Recurse -Force
    Write-Ok "Platform Tools $PlatformToolsVersion extracted to $dest."
}

function Resolve-Tool([string]$Name, [string]$Override, [string]$FallbackDir) {
    if ($Override) {
        if (-not (Test-Path -LiteralPath $Override -PathType Leaf)) { Stop-Install "$Name not found at $Override." }
        return (Get-FullPath $Override)
    }
    $p = Find-Tool $Name $FallbackDir
    if ($p) { return $p }
    if (Test-IsWindows) {
        Write-Info "$Name was not found on PATH or in the installer folder."
        if (Confirm-YesNo "Download Google's Android SDK Platform Tools $PlatformToolsVersion (about 8 MB) into the installer folder?") {
            Get-PlatformTools
            $p = Find-Tool $Name $FallbackDir
            if ($p) { return $p }
        }
    }
    Stop-Install "$Name was not found. Download the Android SDK Platform Tools ($PlatformToolsUrl) and extract the platform-tools folder next to installer.bat (or add it to PATH, or pass -AdbPath and -FastbootPath)."
}

function Initialize-Tools([string]$FallbackDir) {
    $script:Adb = Resolve-Tool 'adb' $AdbPath $FallbackDir
    $script:Fastboot = Resolve-Tool 'fastboot' $FastbootPath $FallbackDir
    $v = Invoke-Tool $script:Adb @('version') 30
    $first = @(Get-Lines $v.Out)
    if ($v.ExitCode -ne 0 -or $first.Count -eq 0) { Stop-Install "adb does not run ($($script:Adb)): $($v.Err.Trim())" }
    Write-Info "adb: $($script:Adb) ($($first[0]))"
    Write-Info "fastboot: $($script:Fastboot)"
    # Start the adb server outside our redirected pipes, so it does not hold them open.
    $p = Start-Process -FilePath $script:Adb -ArgumentList 'start-server' -NoNewWindow -PassThru
    [void]$p.WaitForExit(60000)
}

function Get-AdbDevices {
    $r = Invoke-Tool $script:Adb @('devices') 30
    $list = @()
    foreach ($line in Get-Lines $r.Out) {
        if ($line -match '^(\S+)\s+(device|recovery|sideload|unauthorized|offline|bootloader|rescue|no permissions.*)\s*$') {
            $p = [pscustomobject]@{ Serial = $Matches[1]; State = $Matches[2] }
            # adb over Wi-Fi: often the same phone that is on the cable, and it
            # cannot be installed that way.
            if ($p.Serial -notmatch ':\d+$|\._adb') { $list += $p }
        }
    }
    return $list
}
function Get-FastbootDevices {
    $r = Invoke-Tool $script:Fastboot @('devices') 30
    $list = @()
    foreach ($line in Get-Lines $r.Out) {
        if ($line -match '^(\S+)\s+fastboot\s*$') { $list += [pscustomobject]@{ Serial = $Matches[1]; State = 'fastboot' } }
    }
    return $list
}

# Which phone is it? The SoC id on adb, the name given by our LK in fastboot.
# Returns the -Device name, 'other' for another SoC, or '' when the phone does not
# say (official LK, or an Android that does not let adb read the SoC id).
function Get-PhoneModel($P) {
    if ($P.State -eq 'fastboot') {
        $r = Invoke-Tool $script:Fastboot @('-s', $P.Serial, 'getvar', 'lk2nd:compatible') 10
        foreach ($n in $Profiles.Keys) {
            if (($r.Out + "`n" + $r.Err) -match "microsoft,$n\b") { return $n }
        }
        return ''
    }
    if (@('device', 'recovery') -notcontains $P.State) { return '' }
    $r = Invoke-Tool $script:Adb @('-s', $P.Serial, 'shell', 'cat /sys/devices/soc0/soc_id') 10
    $id = $r.Out.Trim()
    if ($id -notmatch '^\d+$') { return '' }
    foreach ($n in $Profiles.Keys) {
        if (($Profiles[$n].SocIds -split ' ') -contains $id) { return $n }
    }
    return 'other'
}
function Get-ModelText([string]$Model) {
    if ($Profiles.ContainsKey($Model)) { return $Profiles[$Model].Phone }
    if ($Model) { return 'another model' }
    return 'model not known'
}
function Get-StateText([string]$State) {
    switch ($State) {
        'fastboot' { return 'in the bootloader (fastboot)' }
        'device' { return 'in Android' }
        'recovery' { return 'in TWRP' }
        'sideload' { return 'in TWRP (sideload)' }
        'unauthorized' { return 'in Android, USB debugging not allowed yet' }
        default { return $State }
    }
}

function Read-PhoneChoice($Phones) {
    Write-Host ''
    Write-Host '    More than one phone is connected:' -ForegroundColor Yellow
    for ($i = 0; $i -lt $Phones.Count; $i++) {
        Write-Host "      $($i + 1)) $($Phones[$i].Serial)  $(Get-StateText $Phones[$i].State), $(Get-ModelText $Phones[$i].Model)"
    }
    $a = Read-Answer '    Which one is the phone to work on? Type its number (anything else stops)'
    if ($a -match '^\d{1,2}$' -and [int]$a -ge 1 -and [int]$a -le $Phones.Count) { return $Phones[[int]$a - 1] }
    Stop-Install 'No phone chosen. Nothing was written.'
}

# Looks once for the phone of this run: { Serial; State }, or $null when it is not
# there now. The first time it chooses it, and from then on only that serial counts.
# Phones of another model, and those that were there before a full install started,
# are left alone; if more than one is left, it asks.
function Find-Phone([switch]$FastbootOnly) {
    $all = @(Get-FastbootDevices)
    if (-not $FastbootOnly) { $all += @(Get-AdbDevices) }
    $fit = @()
    foreach ($p in $all) {
        if ($script:PhoneSerial) {
            if ($p.Serial -cne $script:PhoneSerial) { continue }
        } elseif ($script:OtherPhones -ccontains $p.Serial) { continue }
        if (@('fastboot', 'device', 'recovery', 'sideload', 'unauthorized') -notcontains $p.State) { continue }
        $m = Get-PhoneModel $p
        if ($m -and $m -ne $Device) {
            if ($script:PhoneSerial) {
                Stop-Install "The phone $($p.Serial) is not a $($PhoneName) ($(Get-ModelText $m)). Check the -Device and -Serial options. Nothing was written."
            }
            $script:OtherPhones += $p.Serial
            Write-Info "$($p.Serial) is not a $($Phone.Phone) ($(Get-ModelText $m)): it is not touched."
            continue
        }
        $fit += [pscustomobject]@{ Serial = $p.Serial; State = $p.State; Model = $m }
    }
    if ($fit.Count -eq 0) { return $null }
    $pick = $fit[0]
    if ($fit.Count -gt 1) { $pick = Read-PhoneChoice $fit }
    if (-not $script:PhoneSerial) {
        $script:PhoneSerial = $pick.Serial
        Write-Ok "Phone $($pick.Serial), $(Get-StateText $pick.State), $(Get-ModelText $pick.Model)."
    }
    return $pick
}

# A full install starts with the phone in mass storage mode: what is on adb or in
# fastboot at that moment is another phone.
function Save-OtherPhones {
    foreach ($p in (@(Get-FastbootDevices) + @(Get-AdbDevices))) {
        if ($p.Serial -ceq $script:PhoneSerial) { continue }
        $script:OtherPhones += $p.Serial
        Write-Info "$($p.Serial) is another phone, $(Get-StateText $p.State): it is not touched."
    }
}

# adb or fastboot arguments with the serial of the chosen phone. Without one it
# stops: a command must never reach a phone that was not chosen.
function Add-Serial([string[]]$Arguments) {
    if (-not $script:PhoneSerial) { Stop-Install "No phone chosen before '$($Arguments[0])' (error of the installer). Nothing was sent." }
    return (@('-s', $script:PhoneSerial) + $Arguments)
}
function Invoke-Adb([string[]]$Arguments, [int]$TimeoutSec = 60) {
    return (Invoke-Tool $script:Adb (Add-Serial $Arguments) $TimeoutSec)
}

# State of the chosen phone on adb, '' when it is not there.
function Get-AdbState {
    foreach ($d in @(Get-AdbDevices)) {
        if ($d.Serial -ceq $script:PhoneSerial) { return $d.State }
    }
    return ''
}

function Wait-AdbState([string[]]$States, [int]$TimeoutSec, [string]$Hint) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $nextHint = (Get-Date).AddSeconds(45)
    $authHint = $false
    while ((Get-Date) -lt $deadline) {
        $state = Get-AdbState
        if ($States -contains $state) { return $state }
        if ($state -eq 'unauthorized' -and -not $authHint) {
            Write-Info 'Allow USB debugging on the phone screen (tick "Always allow").'
            $authHint = $true
        }
        if ($Hint -and (Get-Date) -gt $nextHint) {
            Write-Info $Hint
            $nextHint = (Get-Date).AddSeconds(45)
        }
        Start-Sleep -Seconds 2
    }
    return $null
}

function Wait-Fastboot([int]$TimeoutSec, [string]$Hint) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $nextHint = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline) {
        if (Find-Phone -FastbootOnly) { return $true }
        if ($Hint -and (Get-Date) -gt $nextHint) {
            Write-Info $Hint
            $nextHint = (Get-Date).AddSeconds(45)
        }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Invoke-Fastboot([string[]]$Arguments, [int]$TimeoutSec) {
    Write-Info ('fastboot ' + ($Arguments -join ' '))
    $r = Invoke-Tool $script:Fastboot (Add-Serial $Arguments) $TimeoutSec
    foreach ($l in (Get-Lines ($r.Out + "`n" + $r.Err))) { Write-Info "  $l" }
    if ($r.TimedOut) { Stop-Install "fastboot $($Arguments[0]) did not finish within $TimeoutSec s." }
    if ($r.ExitCode -ne 0) { Stop-Install "fastboot $($Arguments[0]) failed (exit code $($r.ExitCode))." }
}

function Send-File([string]$Local, [string]$Remote) {
    $r = Invoke-Adb @('push', $Local, $Remote) 300
    if ($r.TimedOut -or $r.ExitCode -ne 0) {
        Stop-Install "Could not copy $Local to the phone: $(($r.Out + ' ' + $r.Err).Trim())"
    }
}

# Pushes the helper script (LF line endings) to TWRP's /tmp.
function Send-Helper {
    $src = Join-Parts @($Root, 'device', 'cityman-a16-helper.sh')
    if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { Stop-Install "Missing file: $src" }
    $dst = Join-Parts @($script:WorkDir, 'cityman-a16-helper.sh')
    Save-LfText $dst (Get-LfText $src)
    Send-File $dst $RemoteHelper
}

# Waits until TWRP is back on adb with a working shell (TWRP restarts its USB
# connection while it starts, for MTP), then pushes the helper again.
function Wait-TwrpShell([int]$TimeoutSec) {
    if (-not (Wait-AdbState @('recovery') $TimeoutSec '')) { return $false }
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $r = Invoke-Adb @('shell', 'echo cityman-shell-ok') 15
        if (-not $r.TimedOut -and $r.Out -match 'cityman-shell-ok') {
            Send-Helper
            return $true
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

# Runs one helper command in TWRP. Returns { Ok; Message; Lines }.
# Every helper command can be run again safely, so a lost adb connection
# (no RESULT line, for example "error: closed") is retried.
function Invoke-Helper([string]$Arguments, [int]$TimeoutSec = 120, [switch]$AllowFail, [switch]$Quiet) {
    $attempts = 4
    for ($i = 1; $i -le $attempts; $i++) {
        $r = Invoke-Adb @('shell', "bash $RemoteHelper $Arguments") $TimeoutSec
        if ($r.TimedOut) { Stop-Install "The phone did not answer within $TimeoutSec s ($Arguments)." }
        $lines = @(Get-Lines $r.Out)
        $results = @($lines | Where-Object { $_ -match '^RESULT=' })
        if ($results.Count -gt 0) { break }
        $said = ($r.Out + ' ' + $r.Err).Trim()
        if ($i -eq $attempts) {
            Stop-Install "No answer from the phone for '$Arguments' after $attempts attempts. adb said: $said"
        }
        Write-Warn "No answer from the phone for '$Arguments' (adb said: $said). Reconnecting and trying again ($($i + 1)/$attempts)..."
        Start-Sleep -Seconds 5
        if (-not (Wait-TwrpShell 120)) {
            Stop-Install "TWRP did not come back on adb after '$Arguments'. adb said: $said"
        }
    }
    $other = @($lines | Where-Object { $_ -notmatch '^RESULT=' })
    if (-not $Quiet) { foreach ($l in $other) { Write-Info "  $l" } }
    $last = $results[$results.Count - 1]
    if ($last -match '^RESULT=OK(:(.*))?$') {
        return [pscustomobject]@{ Ok = $true; Message = ("" + $Matches[2]).Trim(); Lines = $other }
    }
    $msg = ($last -replace '^RESULT=FAIL:?', '').Trim()
    if ($AllowFail) { return [pscustomobject]@{ Ok = $false; Message = $msg; Lines = $other } }
    Stop-Install "On the phone: $msg."
}

# Copies what adb and TWRP report into the log of this run, for a bug report.
function Write-TwrpDiagnostics {
    Write-Info 'For a bug report (also in the log of this run):'
    $d = Invoke-Tool $script:Adb @('devices', '-l') 30
    foreach ($l in (Get-Lines ($d.Out + "`n" + $d.Err))) { Write-Info "  adb devices: $l" }
    $r = Invoke-Adb @('shell', 'tail -n 40 /tmp/recovery.log') 30
    foreach ($l in (Get-Lines ($r.Out + "`n" + $r.Err))) { Write-Info "  recovery.log: $l" }
}

# Waits for TWRP: adb in recovery state, a working shell, and (with -NeedOrs)
# the 'twrp' command interface. TWRP is not ready right after boot.
function Wait-Twrp([switch]$NeedOrs) {
    Write-Info 'Waiting for TWRP (up to 4 minutes)...'
    $state = Wait-AdbState @('recovery') 240 'Still waiting for TWRP. If the phone shows TWRP but nothing happens here, check the Android USB driver in Device Manager.'
    if (-not $state) {
        Stop-Install "TWRP did not appear on adb within 4 minutes. Check the cable and the Android USB driver ($UsbDriverUrl), then run the installer again."
    }
    $deadline = (Get-Date).AddSeconds(120)
    $shellOk = $false
    while ((Get-Date) -lt $deadline) {
        $r = Invoke-Adb @('shell', 'echo cityman-shell-ok') 15
        if (-not $r.TimedOut -and $r.Out -match 'cityman-shell-ok') { $shellOk = $true; break }
        Start-Sleep -Seconds 3
    }
    if (-not $shellOk) { Stop-Install 'TWRP is on adb but its shell does not answer. Reboot the phone to the bootloader and run the installer again.' }
    if ($NeedOrs) {
        $deadline = (Get-Date).AddSeconds(180)
        $nextHint = (Get-Date).AddSeconds(45)
        $ready = $false
        $said = ''
        while ((Get-Date) -lt $deadline) {
            # Blocks while the TWRP interface is not up; returns once TWRP reads commands.
            $r = Invoke-Adb @('shell', 'twrp print cityman-twrp-ready') 20
            $said = (($r.Out + ' ' + $r.Err) -replace '\s+', ' ').Trim()
            if ($r.TimedOut) { $said = ("no answer within 20 s " + $said).Trim() }
            if (-not $r.TimedOut -and $r.ExitCode -eq 0 -and $said -notmatch 'does not appear to be running') {
                $ready = $true
                break
            }
            if ($r.TimedOut) { [void](Invoke-Adb @('shell', "pkill -f 'twrp [p]rint'") 15) }
            if ((Get-Date) -gt $nextHint) {
                Write-Info "Still waiting for TWRP to accept commands (adb said: $said)."
                Write-Info 'If TWRP on the phone shows a question or a password screen, answer it (swipe, or Cancel).'
                $nextHint = (Get-Date).AddSeconds(45)
            }
            Start-Sleep -Seconds 5
        }
        if (-not $ready) {
            Write-TwrpDiagnostics
            Stop-Install ("The TWRP command interface did not start within 3 minutes (last adb answer: $said). " +
                "Hold power until the phone restarts in the bootloader (LK), then run the installer again$($script:RetryHint). " +
                'If it happens again, send the log of this run.')
        }
    }
    # Once the interface is up TWRP has also restarted its USB connection (MTP):
    # check the shell again before sending the helper.
    if (-not (Wait-TwrpShell 120)) {
        Stop-Install 'TWRP stopped answering on adb while it was starting. Check the cable, reboot the phone to the bootloader and run the installer again.'
    }
    Write-Ok 'TWRP is ready.'
}

# Runs a TWRP command ('twrp format data', 'twrp wipe cache', ...).
function Invoke-Twrp([string]$Command, [int]$TimeoutSec) {
    Write-Info "twrp $Command"
    $r = Invoke-Adb @('shell', "twrp $Command") $TimeoutSec
    $text = ($r.Out + "`n" + $r.Err) -replace "`r", ''
    foreach ($l in (Get-Lines $text)) { Write-Info "  $l" }
    if ($r.TimedOut) { Stop-Install "TWRP did not finish '$Command' within $TimeoutSec s." }
    if ($text -match '(?im)^.*(unable to (wipe|format)|failed to (wipe|format)|format_data_err|wipe_err|does not appear to be running).*$') {
        Stop-Install "TWRP reported an error during '$Command': $($Matches[0].Trim())"
    }
    if ($text -notmatch 'Done processing') { Write-Warn "TWRP did not confirm '$Command'; the result is checked below." }
}

# ---------------------------------------------------------------------------
# Inputs: ROM, TWRP, official installer
# ---------------------------------------------------------------------------

function Find-RomChecksum([string]$Path) {
    $dir = Split-Path -Parent $Path
    $name = Split-Path -Leaf $Path
    $candidates = @("$Path.sha256", "$Path.sha256sum", (Join-Parts @($dir, 'SHA256SUMS')),
        (Join-Parts @($dir, 'SHA256SUMS.txt')), (Join-Parts @($dir, 'sha256sums.txt')))
    foreach ($c in $candidates) {
        if (-not (Test-Path -LiteralPath $c -PathType Leaf)) { continue }
        $perFile = $c.EndsWith('.sha256') -or $c.EndsWith('.sha256sum')
        foreach ($line in Get-Content -LiteralPath $c) {
            if ($line -notmatch '^\s*([0-9a-fA-F]{64})(\s+\*?(.+?))?\s*$') { continue }
            $hash = $Matches[1].ToLowerInvariant()
            $file = '' + $Matches[3]
            if ($file -ne '') { $file = ($file -split '[\\/]')[-1] }
            if ($file -ieq $name -or ($perFile -and $file -eq '')) {
                return @($hash, $c)
            }
        }
    }
    Stop-Install "No SHA-256 found for $name. Put the SHA256SUMS file from the download page next to the zip, or pass -RomSha256 <hash>."
}

function Get-RomZips {
    return @(Get-ChildItem -LiteralPath (Join-Parts @($Root, 'rom')) -Filter $RomFilter -File -ErrorAction SilentlyContinue)
}

function Resolve-Rom {
    Write-Step 'Checking the ROM'
    $path = $Rom
    if (-not $path) {
        $dir = Join-Parts @($Root, 'rom')
        $zips = @(Get-RomZips)
        if ($zips.Count -eq 0) {
            Stop-Install "No ROM found. Put lineage-$($Phone.Lineage)-...-UNOFFICIAL-$Device.zip and its SHA256SUMS in $dir, or pass -Rom <path>."
        }
        if ($zips.Count -gt 1) {
            Stop-Install "More than one ROM zip in $dir ($(($zips | ForEach-Object { $_.Name }) -join ', ')). Keep one, or pass -Rom <path>."
        }
        $path = $zips[0].FullName
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Stop-Install "ROM not found: $path" }
    $path = Get-FullPath $path
    $name = Split-Path -Leaf $path

    if ($RomSha256) {
        $expected = $RomSha256.Trim().ToLowerInvariant()
        $source = '-RomSha256'
    } else {
        $found = Find-RomChecksum $path
        $expected = $found[0]
        $source = $found[1]
    }
    if ($expected -notmatch '^[0-9a-f]{64}$') { Stop-Install "The expected SHA-256 '$expected' is not a valid hash." }
    Write-Info "$name"
    Write-Info 'Computing SHA-256 (about a minute)...'
    $actual = Get-Sha256File $path
    if ($actual -ne $expected) {
        Stop-Install "The ROM zip does not match its checksum (zip $actual, expected $expected from $source). The download is damaged or it is another file: download it again."
    }
    Write-Ok "SHA-256 matches ($source)."

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try { $zip = [System.IO.Compression.ZipFile]::OpenRead($path) }
    catch { Stop-Install "$name is not a valid zip file: $($_.Exception.Message)" }
    try {
        $boot = $zip.GetEntry('boot.img')
        $binary = $zip.GetEntry('META-INF/com/google/android/update-binary')
        if ($null -eq $boot -or $null -eq $binary) { Stop-Install "$name is not a flashable ROM zip (no boot.img or update-binary)." }
        $meta = $zip.GetEntry('META-INF/com/android/metadata')
        if ($null -ne $meta) {
            $reader = New-Object System.IO.StreamReader($meta.Open())
            try { $metaText = $reader.ReadToEnd() } finally { $reader.Dispose() }
            $devices = ''
            $sdk = ''
            foreach ($l in Get-Lines $metaText) {
                if ($l -match '^pre-device=(.*)$') { $devices = $Matches[1].Trim() }
                if ($l -match '^post-sdk-level=(\d+)') { $sdk = $Matches[1] }
            }
            if ($devices -and (($devices -split ',') -notcontains $Device)) {
                Stop-Install "$name is for '$devices', not for the $PhoneName."
            }
            $script:RomMainline = ($devices -split ',') -contains "$($Device)_mainline"
            if ($sdk -and [int]$sdk -lt $Phone.Sdk) {
                Stop-Install "$name is an Android SDK $sdk build. This installer and its TWRP are for LineageOS $($Phone.Lineage) (Android $($Phone.Android), SDK $($Phone.Sdk))."
            }
        } else {
            Write-Warn 'The zip has no OTA metadata; device and Android version not checked.'
        }
        $script:RomKeepsGapps = $null -ne $zip.GetEntry('backuptool.sh')
        $script:BootSize = [long]$boot.Length
        $s = $boot.Open()
        try { $script:BootSha = Get-Sha256Stream $s } finally { $s.Dispose() }
    } finally {
        $zip.Dispose()
    }
    $script:RomPath = $path
    $k = ''
    if ($script:RomMainline) { $k = ', with the 7.3 kernel' }
    Write-Ok "Flashable zip for $Device$k; boot.img $($script:BootSize) bytes."
}

function Resolve-Gapps {
    Write-Step 'Checking the Google apps (GApps)'
    $path = $Gapps
    if (-not $path) {
        $dir = Join-Parts @($Root, 'gapps')
        $zips = @(Get-ChildItem -LiteralPath $dir -Filter '*.zip' -File -ErrorAction SilentlyContinue)
        if ($zips.Count -eq 0) {
            Write-Info "No GApps zip in $dir, so the ROM is installed without Google apps."
            return
        }
        if ($zips.Count -gt 1) {
            Stop-Install "More than one zip in $dir ($(($zips | ForEach-Object { $_.Name }) -join ', ')). Keep one, or pass -Gapps <path>."
        }
        $path = $zips[0].FullName
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Stop-Install "GApps zip not found: $path" }
    $path = Get-FullPath $path
    $name = Split-Path -Leaf $path
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try { $zip = [System.IO.Compression.ZipFile]::OpenRead($path) }
    catch { Stop-Install "$name is not a valid zip file: $($_.Exception.Message)" }
    try {
        if ($null -eq $zip.GetEntry('META-INF/com/google/android/update-binary')) {
            Stop-Install "$name is not a flashable zip (no update-binary)."
        }
        if ($null -ne $zip.GetEntry('boot.img')) {
            Stop-Install "$name contains a boot.img: it looks like a ROM, not GApps."
        }
    } finally {
        $zip.Dispose()
    }
    $script:GappsPath = $path
    Write-Ok "$name (sideloaded after the ROM). Use GApps for Android $($Phone.Android), arm64."
}

function Resolve-Twrp {
    Write-Step "Checking the Android $($Phone.Android) TWRP"
    $name = $Phone.Twrp
    $path = $Twrp
    if (-not $path) { $path = Join-Parts @($Root, 'twrp', $name) }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Stop-Install "Android $($Phone.Android) TWRP not found at $path. Download $name from $TwrpReleaseUrl into the 'twrp' folder, or pass -Twrp <path>."
    }
    $path = Get-FullPath $path
    $sha = Get-Sha256File $path
    $script:TwrpPath = $path
    # Without a ROM to install the official TWRP is enough: it is the way out when
    # the newer one does not start on a phone.
    $officialKey = "$($Phone.Pin)/DATA/twrp.img"
    if ($PrepareOnly -and $script:Pinned.ContainsKey($officialKey) -and @($script:Pinned[$officialKey]) -contains $sha) {
        Write-Warn "$path is the official TWRP: it cannot install an Android $($Phone.Android) ROM later."
        return
    }
    Assert-Pinned $name $sha "The TWRP image $path" "Download $name again from the release page (or update checksums.sha256 if you use a newer TWRP release)."
    Write-Ok "$path"
}

function Resolve-Lk {
    if ($OfficialLk) {
        # Checked by Resolve-Official.
        $script:LkPath = Get-OfficialFile 'DATA/emmc_appsboot.mbn'
        $script:LkSha = Get-Sha256File $script:LkPath
        Write-Ok "Official LK ($($script:Phone.OfficialLk)): $($script:LkPath)"
        return
    }
    $path = Join-Parts (@($Root) + $LkRel.Split('/'))
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Stop-Install "$path is missing. Download the installer again (the lk folder comes with it)."
    }
    $sha = Get-Sha256File $path
    Assert-Pinned $LkRel $sha "The LK file $path" 'Download the installer again.'
    $script:LkPath = $path
    $script:LkSha = $sha
    Write-Ok "LK with the bootloader menu: $path"
}

function Get-OfficialFile([string]$Rel) {
    return (Join-Parts (@($script:OfficialRoot) + $Rel.Split('/')))
}

function Get-OfficialInstaller([string]$Dest) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $dl = Join-Parts @($Root, 'downloads')
    New-Item -ItemType Directory -Force -Path $dl | Out-Null
    $zip = Join-Parts @($dl, "installer-$OfficialCommit.zip")
    Write-Info "Downloading $OfficialZipUrl ..."
    try { Invoke-WebRequest -Uri $OfficialZipUrl -OutFile $zip -UseBasicParsing }
    catch { Stop-Install "Download failed: $($_.Exception.Message)" }
    $tmp = Join-Parts @($dl, "installer-$OfficialCommit")
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    Write-Info 'Extracting...'
    Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
    $inner = @(Get-ChildItem -LiteralPath $tmp -Directory)
    if ($inner.Count -ne 1) { Stop-Install "Unexpected content in $zip." }
    Move-Item -LiteralPath $inner[0].FullName -Destination $Dest
    Remove-Item -LiteralPath $tmp -Recurse -Force
}

function Resolve-Official {
    Write-Step 'Checking the official Android4Lumia950 installer files'
    $dir = $OfficialDir
    if (-not $dir) { $dir = Join-Parts @($Root, $Phone.Pin) }
    $dir = Get-FullPath $dir
    if (-not (Test-Path -LiteralPath (Join-Parts @($dir, 'DATA', 'emmc_appsboot.mbn')) -PathType Leaf)) {
        if ($OfficialDir) { Stop-Install "No official installer files (DATA\emmc_appsboot.mbn) in $dir." }
        if (Test-Path -LiteralPath $dir) { Stop-Install "$dir exists but does not contain the official installer. Remove it and run the installer again." }
        Write-Info "The official installer (branch $($Phone.OfficialBranch), commit $($OfficialCommit.Substring(0, 7))) is not in $dir."
        if (-not (Confirm-YesNo 'Download it now from GitHub (about 110 MB)?')) {
            Stop-Install "The official installer is needed for the full install. Download $OfficialZipUrl and extract it to $dir (or pass -OfficialDir)."
        }
        Get-OfficialInstaller $dir
    }
    $script:OfficialRoot = $dir
    $mismatch = "It differs from the official installer at commit $($OfficialCommit.Substring(0, 7)), the version this installer was checked with. Delete the folder $dir and let the installer download that commit."
    foreach ($rel in $OfficialFiles) {
        $p = Get-OfficialFile $rel
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { Stop-Install "Missing official file $p." }
        Assert-Pinned "$($Phone.Pin)/$rel" (Get-Sha256File $p) "Official file $rel" $mismatch
    }
    $part = Get-LfText (Get-OfficialFile 'partition.sh')
    Assert-Pinned 'official/partition.sh' (Get-Sha256Bytes (Get-Utf8Bytes $part)) 'Official file partition.sh' $mismatch
    $prov = Get-LfText (Get-OfficialFile 'provision.sh')
    Assert-Pinned 'official/provision.sh' (Get-Sha256Bytes (Get-Utf8Bytes $prov)) 'Official file provision.sh' $mismatch

    $count = ([regex]::Matches($part, [regex]::Escape($PartitionFixOld))).Count
    if ($count -ne 1) { Stop-Install "partition.sh: the line to fix was found $count times instead of once." }
    $part = $part.Replace($PartitionFixOld, $PartitionFixNew)
    Assert-Pinned 'official/partition.sh+exact-name-fix' (Get-Sha256Bytes (Get-Utf8Bytes $part)) 'Fixed partition.sh' 'Internal error: the fix did not give the expected script.'
    Save-LfText (Join-Parts @($script:WorkDir, 'partition.sh')) $part
    Save-LfText (Join-Parts @($script:WorkDir, 'provision.sh')) $prov
    Write-Ok "All files match commit $($OfficialCommit.Substring(0, 7)) ($dir)."
}

# ---------------------------------------------------------------------------
# Steps
# ---------------------------------------------------------------------------

function Test-IsWindows { return ($env:OS -eq 'Windows_NT') }
function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Select-Device {
    Write-Host ''
    # Names and versions from the table above, so that they follow it.
    $n = 0
    foreach ($k in @('cityman', 'talkman')) {
        $n++
        $p = $Profiles[$k]
        Write-Host ('  {0}) {1,-12}  - LineageOS {2} (Android {3})' -f $n, $p.Phone, $p.Lineage, $p.Android)
    }
    Write-Host ''
    switch (Read-Answer '  Which phone? 1 or 2') {
        '1' { return 'cityman' }
        '2' { return 'talkman' }
        default { Stop-Install 'No phone chosen.' }
    }
}

function Select-Mode {
    Write-Host ''
    Write-Host '  1) Full install   - phone still on Windows, unlocked with WPInternals.'
    Write-Host '                      Erases Windows. Installs LK, creates the Android partitions.'
    Write-Host '  2) Clean install  - phone already has LK and Android partitions'
    Write-Host '                      (for example LineageOS 18.1). Erases all data.'
    Write-Host '  3) Update         - phone already runs this LineageOS port. Keeps data.'
    Write-Host '                      If you use Google apps, put their zip in the gapps folder.'
    Write-Host ''
    switch (Read-Answer '  Choose 1, 2 or 3') {
        '1' { return 'Full' }
        '2' { return 'Clean' }
        '3' { return 'Update' }
        default { Stop-Install 'No mode chosen.' }
    }
}

function Select-EfiEsp {
    if ($EfiEsp) { return $EfiEsp }
    try {
        $shell = New-Object -ComObject Shell.Application
        $folder = $shell.BrowseForFolder(0, 'Select the EFIESP drive of the phone (mass storage mode).', 0, 0)
        if ($null -ne $folder) { return $folder.Self.Path }
    } catch { }
    return (Read-Answer '    Path of the phone''s EFIESP drive (for example E:\)')
}

# Label of a whole drive ("F:\"); nothing for a folder, or when Windows does not tell.
function Get-DriveLabel([string]$Path) {
    if ($Path -notmatch '^([A-Za-z]):\\?$') { return $null }
    try { return (Get-Volume -DriveLetter $Matches[1] -ErrorAction Stop).FileSystemLabel } catch { return $null }
}

function Install-Efiesp {
    Write-Step 'Developer Menu, boot shim and LK on EFIESP (official installer step)'
    Write-Info 'In WPInternals, switch the phone to mass storage mode. Windows shows the phone''s'
    Write-Info 'partitions as drives. A full backup with Win32DiskImager is recommended now.'
    Wait-Enter 'Phone in mass storage mode?'
    $efi = Select-EfiEsp
    if (-not $efi) { Stop-Install 'No EFIESP folder selected.' }
    if (-not (Test-Path -LiteralPath $efi -PathType Container)) { Stop-Install "Folder not found: $efi" }
    $efi = Get-FullPath $efi
    # MainOS has the same folders as EFIESP, but the phone does not start from it: files
    # written there change nothing and the phone goes on starting Windows.
    $label = Get-DriveLabel $efi
    if ($label -eq 'MainOS') {
        Stop-Install "$efi is the phone's MainOS drive, not EFIESP: with the files there the phone would keep starting Windows. Nothing was written. Run the installer again and select the drive called EFIESP."
    }
    if ($label -and $label -ne 'EFIESP') { Write-Warn "The drive label is '$label', not EFIESP." }
    $bcd = Join-Parts @($efi, 'EFI', 'Microsoft', 'BOOT', 'BCD')
    $bootDir = Join-Parts @($efi, 'Windows', 'System32', 'BOOT')
    if (-not (Test-Path -LiteralPath $bcd -PathType Leaf)) {
        Stop-Install "BCD file not found at $bcd. Select the phone's EFIESP drive (it may also be mounted inside MainOS)."
    }
    if (-not (Test-Path -LiteralPath $bootDir -PathType Container)) {
        Stop-Install "$bootDir not found. This does not look like the phone's EFIESP."
    }
    # LK on EFIESP means Android was installed before: Clean or Update is usually meant.
    if (Test-Path -LiteralPath (Join-Parts @($efi, 'emmc_appsboot.mbn')) -PathType Leaf) {
        Write-Warn 'This EFIESP already has LK (emmc_appsboot.mbn): Android was installed on this phone before.'
        Write-Info 'Full is for a phone still on Windows. If the phone starts LK or Android, choose Clean'
        Write-Info '(erases all data) or Update (keeps data) instead.'
        Write-Info "If an earlier full install stopped after this step, run: $(Get-ResumeCommand 'Partition')"
        Confirm-Word 'Run the full install anyway (EFIESP, Android partitions and provisioning are done again)?' 'FULL' 'Stopped: nothing was written. Run the installer again and choose Clean or Update.'
    }

    $copies = @(
        @{ Src = 'DATA/BCD'; Dst = $bcd },
        @{ Src = 'DATA/bootshim.efi'; Dst = (Join-Parts @($bootDir, 'bootshim.efi')) },
        @{ Src = 'DATA/Stage2.efi'; Dst = (Join-Parts @($efi, 'Stage2.efi')) },
        @{ Src = 'DATA/developermenu.efi'; Dst = (Join-Parts @($bootDir, 'developermenu.efi')) },
        @{ Src = 'ui/boot.ums.connected.bmpx'; Dst = (Join-Parts @($bootDir, 'ui', 'boot.ums.connected.bmpx')) },
        @{ Src = 'ui/boot.ums.disconnected.bmpx'; Dst = (Join-Parts @($bootDir, 'ui', 'boot.ums.disconnected.bmpx')) },
        @{ Src = 'ui/boot.ums.waiting.bmpx'; Dst = (Join-Parts @($bootDir, 'ui', 'boot.ums.waiting.bmpx')) },
        @{ Path = $script:LkPath; Dst = (Join-Parts @($efi, 'emmc_appsboot.mbn')) }
    )
    $lkKind = 'LK (with the bootloader menu)'
    if ($OfficialLk) { $lkKind = 'the official LK' }
    Confirm-Word "EFIESP: $efi. The BCD is replaced and the Developer Menu, boot shim, Stage2 and $lkKind are copied there (the files they replace are backed up first)." 'YES' 'Stopped before changing EFIESP. Nothing was written.'

    $bk = Join-Parts @($script:BackupDir, 'EFIESP')
    foreach ($c in $copies) {
        if (Test-Path -LiteralPath $c.Dst -PathType Leaf) {
            $rel = $c.Dst.Substring($efi.Length).TrimStart('\', '/')
            $target = Join-Parts @($bk, $rel)
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
            Copy-Item -LiteralPath $c.Dst -Destination $target -Force
        }
    }
    Write-Info "Original EFIESP files saved in $bk"
    New-Item -ItemType Directory -Force -Path (Join-Parts @($bootDir, 'ui')) | Out-Null
    foreach ($c in $copies) {
        if ($c.ContainsKey('Path')) { $src = $c.Path } else { $src = Get-OfficialFile $c.Src }
        Copy-Item -LiteralPath $src -Destination $c.Dst -Force
        if ((Get-Sha256File $c.Dst) -ne (Get-Sha256File $src)) {
            Stop-Install "Copy to $($c.Dst) failed (the file on EFIESP differs). Originals are in $bk."
        }
    }
    Write-Ok 'EFIESP prepared.'

    Write-Step 'Reboot the phone into LK'
    Write-Info '1. Eject the phone''s drives in Windows (Safely Remove Hardware).'
    Write-Info '2. Hold the power key until the phone restarts (about 10 seconds).'
    if ($OfficialLk) { Write-Info "3. The phone prints some text, then starts the official LK: $($script:Phone.OfficialLk)." }
    else { Write-Info '3. The phone prints some text, then shows the LK menu (fastboot).' }
    Write-Info "   If Device Manager shows an unknown 'Android' device, install the Android USB driver: $UsbDriverUrl"
    if (-not (Wait-Fastboot 900 'Waiting for the phone in fastboot (LK)...')) {
        Stop-Install ('The phone did not appear in fastboot within 15 minutes. EFIESP is prepared: once the phone is in LK, run: ' + (Get-ResumeCommand 'Partition'))
    }
    Write-Ok 'Phone in LK (fastboot).'
}

function Backup-Provisioned {
    Write-Info 'Backing up the provisioning partitions (IMEI, MAC addresses, calibration)...'
    $dir = Join-Parts @($script:BackupDir, 'provisioned')
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $r = Invoke-Helper 'backup /tmp/cityman-backup' 600 -Quiet
    $sums = @{}
    foreach ($l in $r.Lines) {
        if ($l -match '^SHA ([0-9a-f]{64}) (\S+)$') { $sums[$Matches[2]] = $Matches[1] }
    }
    $sumLines = @()
    foreach ($p in $Provisioned) {
        $name = "$p.bin"
        if (-not $sums.ContainsKey($name)) { Stop-Install "The phone did not back up $p. Nothing was erased." }
        $local = Join-Parts @($dir, $name)
        $pull = Invoke-Adb @('pull', "/tmp/cityman-backup/$name", $local) 300
        if ($pull.TimedOut -or $pull.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $local)) {
            Stop-Install "Could not copy the backup of $p to the PC: $(($pull.Out + ' ' + $pull.Err).Trim()). Nothing was erased."
        }
        if ((Get-Sha256File $local) -ne $sums[$name]) { Stop-Install "The PC copy of $p differs from the phone. Nothing was erased." }
        $sumLines += "$($sums[$name])  $name"
    }
    Set-Content -LiteralPath (Join-Parts @($dir, 'SHA256SUMS')) -Value $sumLines -Encoding Ascii
    Write-Ok "15 partitions saved and verified in $dir"
}

function Save-PartitionTable([string]$Name) {
    $r = Invoke-Adb @('shell', 'parted /dev/block/mmcblk0 unit s print') 60
    Set-Content -LiteralPath (Join-Parts @($script:BackupDir, $Name)) -Value ($r.Out -replace "`r", '') -Encoding Ascii
}

# The command that resumes a full install, with the options that change what it does.
function Get-ResumeCommand([string]$Step) {
    $c = 'installer.bat'
    if ($Device -ne 'cityman') { $c += " -Device $Device" }
    $c += " -Mode Full -Resume $Step"
    if ($PrepareOnly) { $c += ' -PrepareOnly' }
    if ($OfficialLk) { $c += ' -OfficialLk' }
    if ($Serial) { $c += " -Serial $Serial" }
    return $c
}

# In TWRP, before anything is written: the phone must be the chosen one.
function Test-Soc {
    $r = Invoke-Helper "check-soc $($Phone.SocIds)" 60 -AllowFail -Quiet
    if (-not $r.Ok) { Stop-Install "This phone is not a $($PhoneName): $($r.Message). Check the -Device option. Nothing was erased." }
    if ($r.Message -eq 'unknown') { Write-Warn "The SoC of the phone could not be read: check that it is a $PhoneName."; return }
    Write-Ok "$PhoneName (SoC $($r.Message))."
}

function Invoke-Partitioning {
    Write-Step 'Android partitions (official installer step, in the official TWRP)'
    Invoke-Fastboot @('boot', (Get-OfficialFile 'DATA/twrp.img')) 180
    # Up to the ERASE confirmation nothing is erased: say so, and how to go on.
    try {
        Wait-Twrp -NeedOrs
        Test-Soc
        $found = (Invoke-Helper 'check-windows').Message
        Save-PartitionTable 'partition-table-before.txt'
        Backup-Provisioned
    } catch {
        $m = $_.Exception.Message -replace '^INSTALLER: ', ''
        Stop-Install ("$m`n" +
            "Nothing was erased: Windows and its partitions are still on the phone, but the phone now starts LK instead of Windows.`n" +
            "To try again, leave the phone connected and run: $(Get-ResumeCommand 'Partition')`n" +
            "To go back to Windows instead, start the phone in mass storage mode with WPInternals and copy the files from the EFIESP folder of the first run's backup (backups\$Device-<date>\EFIESP) back to the phone's EFIESP drive.")
    }

    Confirm-Word "Phone $($script:PhoneSerial): these Windows partitions will be DELETED: $found. Windows will no longer start. The Android partitions are created in their place." 'ERASE' "Stopped before partitioning. Nothing was erased. Backups: $($script:BackupDir)"
    Send-File (Join-Parts @($script:WorkDir, 'partition.sh')) '/tmp/partition.sh'
    Write-Info 'Running partition.sh (official, with the exact-name fix). This takes a few minutes.'
    # partition.sh asks "... not found, proceed?" for each missing Windows partition;
    # the list was confirmed above, so the answers are 'y'.
    [void](Invoke-Console $script:Adb (Add-Serial @('shell', 'cd / && yes y | bash /tmp/partition.sh')))

    Assert-AndroidLayout
    Save-PartitionTable 'partition-table-after.txt'
    Write-Ok 'Android partitions created, LK in aboot.'
}

# After partition.sh, in TWRP: Android partitions there, no Windows partition left,
# LK in aboot (copied again when it is missing or different).
function Assert-AndroidLayout {
    $lkSha = $script:LkSha
    $chk = Invoke-Helper "check-android $lkSha" 120 -AllowFail
    if (-not $chk.Ok) {
        if ($chk.Message -notmatch '^LK:') {
            Stop-Install "Partitioning did not complete: $($chk.Message). Do not reboot the phone. Backups: $($script:BackupDir)"
        }
        Write-Warn 'LK is not in the aboot partition: copying it again.'
        Send-File $script:LkPath '/tmp/emmc_appsboot.mbn'
        $fix = Invoke-Helper "put-lk /tmp/emmc_appsboot.mbn $lkSha" 120 -AllowFail
        if (-not $fix.Ok) { Stop-Install "LK could not be written to aboot: $($fix.Message). Do not reboot the phone; ask for help. Backups: $($script:BackupDir)" }
    }
}

# -Resume Modem with the phone still in TWRP after partition.sh (for example when an
# older installer stopped at the partition check): check the layout and LK before
# rebooting, since without LK in aboot the phone would not reach fastboot.
function Test-ResumedLayout {
    $p = Find-Phone
    if (-not $p -or $p.State -ne 'recovery') { return }
    Write-Step 'Checking the Android partitions and LK before rebooting (phone still in TWRP)'
    Wait-Twrp
    Test-Soc
    Assert-AndroidLayout
    Save-PartitionTable 'partition-table-after.txt'
    Write-Ok 'Android partitions in place, LK in aboot.'
}

function Invoke-RecoveryAndModem {
    Write-Step 'Recovery and modem images (official installer step)'
    Write-Info 'Rebooting to the bootloader...'
    [void](Invoke-Adb @('reboot', 'bootloader') 30)
    if (-not (Wait-Fastboot 300 'Waiting for LK (fastboot). If the phone stays on a black screen without fastboot, hold the power key to restart it.')) {
        Stop-Install ('The phone did not come back in fastboot. Restart it (hold power); once it is in LK, run: ' + (Get-ResumeCommand 'Modem'))
    }
    # The official installer flashes its TWRP here; the newer one is flashed
    # instead (LK on this phone does not start the recovery partition anyway).
    Invoke-Fastboot @('flash', 'recovery', $script:TwrpPath) 180
    Invoke-Fastboot @('flash', 'modem', (Get-OfficialFile 'DATA/modem.img')) 600
    Write-Ok 'recovery and modem written.'
}

function Start-RomTwrp {
    Write-Step 'Booting TWRP (fastboot boot, nothing is written)'
    Invoke-Fastboot @('boot', $script:TwrpPath) 180
    Wait-Twrp -NeedOrs
    Test-Soc
}

function Invoke-Provisioning {
    Write-Step 'Provisioning (official installer step): MAC addresses and modem data'
    [void](Invoke-Helper 'pre-provision')
    Send-File (Join-Parts @($script:WorkDir, 'provision.sh')) '/tmp/provision.sh'
    $r = Invoke-Adb @('shell', 'cd / && bash /tmp/provision.sh') 300
    foreach ($l in (Get-Lines ($r.Out + "`n" + $r.Err))) { Write-Info "  $l" }
    if ($r.TimedOut) { Stop-Install 'provision.sh did not finish within 5 minutes.' }
    $chk = Invoke-Helper 'check-provision' 180 -AllowFail
    if ($chk.Ok) {
        Write-Ok 'Wi-Fi/Bluetooth MAC addresses and modem data copied.'
    } else {
        Write-Warn "Provisioning check failed: $($chk.Message)"
        Write-Warn "The originals are in $($script:BackupDir)\provisioned. Without them Wi-Fi/Bluetooth may use random MAC addresses or the modem may lack its data."
        Confirm-Word 'Install the ROM anyway?' 'CONTINUE' "Stopped after provisioning. The phone is partitioned: to provision again run $(Get-ResumeCommand 'Modem') (or Clean mode to install the ROM without provisioning)."
    }
}

# Clean and Update, in TWRP: replace the LK in aboot when it is not this installer's.
function Update-Lk {
    if ($KeepLk) {
        Write-Info 'LK in the aboot partition left as it is (-KeepLk).'
        return
    }
    Write-Step 'Bootloader (LK) with the menu on screen'
    $r = Invoke-Helper 'lk-sha' 120 -AllowFail -Quiet
    if (-not $r.Ok) {
        Write-Warn "Could not read the LK in the aboot partition ($($r.Message)). LK is left as it is."
        return
    }
    if ($r.Message -eq $script:LkSha) {
        Write-Ok 'The LK in aboot is already this one.'
        return
    }
    Write-Info 'Replacing the LK in the aboot partition: fastboot will show its menu on screen.'
    Send-File $script:LkPath '/tmp/emmc_appsboot.mbn'
    $fix = Invoke-Helper "put-lk /tmp/emmc_appsboot.mbn $($script:LkSha)" 120 -AllowFail
    if (-not $fix.Ok) {
        Stop-Install "LK could not be written to aboot: $($fix.Message). Do not reboot the phone (it is in TWRP): run the installer again, or ask for help."
    }
    Write-Ok 'LK updated.'
}

function Invoke-Wipe {
    Write-Step 'Format data, wipe cache and Dalvik'
    Invoke-Twrp 'format data' 900
    Invoke-Twrp 'wipe cache' 300
    Invoke-Twrp 'wipe dalvik' 300
    $r = Invoke-Helper 'data-check'
    if ($r.Message -eq 'not-mounted') { Write-Warn '/data could not be mounted to check the format (normal right after a format on some TWRP builds).' }
    Write-Ok 'Data formatted, cache and Dalvik wiped.'
}

function Enter-SideloadMode([string]$Path) {
    for ($t = 1; $t -le 6; $t++) {
        if ($t -gt 1) {
            Write-Info "TWRP is not in sideload mode yet, retrying ($t/6)..."
            Start-Sleep -Seconds 10
        }
        $p = New-ToolProcess $script:Adb (Add-Serial @('shell', 'twrp sideload'))
        [void]$p.StandardOutput.ReadToEndAsync()
        [void]$p.StandardError.ReadToEndAsync()
        $deadline = (Get-Date).AddSeconds(25)
        $entered = $false
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 2
            if ((Get-AdbState) -eq 'sideload') { $entered = $true; break }
        }
        try { if (-not $p.HasExited) { $p.Kill() } } catch { }
        $p.Dispose()
        if ($entered) { return }
    }
    Stop-Install "TWRP did not enter ADB sideload mode. On the phone choose Advanced > ADB Sideload and swipe, then run: adb sideload `"$Path`""
}

function Invoke-Sideload([string]$Path, [string]$What, [string]$Duration) {
    Write-Step "Installing the $What (adb sideload)"
    $from = (Invoke-Helper 'log-lines' 60 -Quiet).Message
    if ($from -notmatch '^\d+$') { $from = '0' }
    Enter-SideloadMode $Path
    Write-Info "Sending the $What. TWRP installs it while it arrives: $Duration."
    $rc = Invoke-Console $script:Adb (Add-Serial @('sideload', $Path))
    if ($rc -ne 0) {
        Write-Info "adb sideload ended with code $rc. TWRP often reports a transfer error at the end even when the install worked: checking the TWRP log."
    }
    $state = Wait-AdbState @('recovery') 900 'Waiting for TWRP to finish the installation...'
    if (-not $state) { Stop-Install 'TWRP did not come back after the sideload. Look at the phone screen; run the installer again in Update or Clean mode.' }
    Wait-Twrp
    $r = Invoke-Helper "sideload-result $from" 120 -AllowFail
    if (-not $r.Ok) {
        Stop-Install "The $What was not installed: $($r.Message). The phone is in TWRP and was not rebooted; run the installer again."
    }
    Write-Ok "TWRP reports a successful installation of the $What."
}

# The zip of the build with the 7.3 kernel writes its own TWRP to the recovery partition.
# The TWRP running now cannot open the system partition of that build, the new one can.
function Restart-Twrp {
    Write-Step 'Restarting into the TWRP that came with the ROM'
    [void](Invoke-Adb @('reboot', 'recovery') 30)
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline -and (Get-AdbState) -eq 'recovery') { Start-Sleep -Seconds 1 }
    Wait-Twrp -NeedOrs
}

function Test-BootPartition {
    Write-Step 'Checking the boot partition'
    $r = Invoke-Helper "boot-sha $($script:BootSize)" 180 -Quiet
    $h = $r.Message.ToLowerInvariant()
    if ($h -ne $script:BootSha) {
        Stop-Install "The boot partition does not match boot.img from the zip (phone $h, zip $($script:BootSha)). The installation is incomplete: run the installer again."
    }
    Write-Ok 'boot partition = boot.img of the zip.'
}

function Test-InstalledSystem {
    Write-Step 'Checking the installed system'
    $r = Invoke-Helper 'installed-version' 120 -AllowFail
    $sdk = ''
    $los = ''
    $dev = ''
    if ($r.Ok -and $r.Message -eq 'layout=super') {
        if (-not $script:RomMainline) {
            Stop-Install 'The phone has the build with the 7.3 kernel and this ROM has the 3.10 kernel. Going back needs the data formatted: use the Clean mode. Nothing was written; the phone is in TWRP.'
        }
        Write-Ok 'The phone has the build with the 7.3 kernel: data is kept.'
        return
    }
    if ($r.Ok) {
        foreach ($kv in ($r.Message -split ' ')) {
            if ($kv -match '^sdk=(.*)$') { $sdk = $Matches[1] }
            if ($kv -match '^lineage=(.*)$') { $los = $Matches[1] }
            if ($kv -match '^device=(.*)$') { $dev = $Matches[1] }
            if ($kv -eq 'gapps=yes') { $script:InstalledGapps = $true }
        }
        $g = 'without Google apps'
        if ($script:InstalledGapps) { $g = 'with Google apps (GApps)' }
        Write-Info "Installed: LineageOS '$los', Android SDK '$sdk', device '$dev', $g."
        if ($sdk -match '^\d+$' -and [int]$sdk -ge $Phone.Sdk -and $los -like "$($Phone.LineageMajor)*" -and $dev -eq $Device) {
            Write-Ok "The phone runs LineageOS $($Phone.LineageMajor).x for $($Device): data is kept."
            Test-GappsNeeded
            return
        }
        Write-Warn "This is not the LineageOS $($Phone.Lineage) $Device build. Updating over another system without formatting data usually ends in a boot loop; use the Clean mode for that."
    } else {
        Write-Warn "Could not read the installed system: $($r.Message)."
    }
    Confirm-Word 'Update anyway, keeping data?' 'UPDATE' 'Stopped before installing. Nothing was written; the phone is in TWRP (run the installer in Clean mode for a clean install).'
}

# An update replaces the system partition, GApps included: if the installed system
# has them and no GApps zip is given, Android would not finish booting.
function Test-GappsNeeded {
    if (-not $script:InstalledGapps -or $script:GappsPath) { return }
    if ($script:RomKeepsGapps) {
        Write-Info 'The zip of this ROM keeps the Google apps of the installed system.'
        return
    }
    if ($NoGapps) {
        Write-Warn 'The installed system has Google apps and -NoGapps was given: they are removed. Android may not boot until you install GApps again or format data.'
        return
    }
    Stop-Install ("The installed system has Google apps (GApps). An update replaces the system partition and removes them, and Android then does not finish booting.`n" +
        "Put the GApps zip you installed before (Android $($Phone.Android), arm64, for example NikGapps core) in $(Join-Parts @($Root, 'gapps')) and run the installer again; it is installed right after the ROM.`n" +
        "Nothing was written. The phone is in TWRP: to start Android again, run: adb reboot")
}

function Enter-Fastboot {
    Write-Step 'Looking for the phone'
    $p = Find-Phone
    if ($p -and $p.State -eq 'unauthorized') {
        Write-Info 'Allow USB debugging on the phone screen (tick "Always allow").'
        if (Wait-AdbState @('device') 180 '') { $p = Find-Phone }
    }
    if (-not $p) {
        Write-Info 'Phone not found. Connect it and either start Android with USB debugging enabled,'
        Write-Info 'or put it in the LK bootloader (fastboot). If Android keeps restarting (boot loop),'
        Write-Info 'leave it connected: it is sent to the bootloader as soon as it shows up on adb.'
    }
    # Waits for fastboot, and reboots to the bootloader a phone that appears on adb
    # (this ROM starts adb early in the boot, also when Android does not finish booting).
    $deadline = (Get-Date).AddSeconds(600)
    $nextHint = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline) {
        if ($p -and $p.State -eq 'fastboot') { Write-Ok 'Phone in LK (fastboot).'; return }
        if ($p -and @('device', 'recovery', 'sideload') -contains $p.State) {
            Write-Info "Phone found ($($p.State)): rebooting it to the bootloader."
            [void](Invoke-Adb @('reboot', 'bootloader') 30)
            Start-Sleep -Seconds 5
        }
        if ((Get-Date) -gt $nextHint) {
            Write-Info 'Waiting for the phone in fastboot (LK) or on adb...'
            $nextHint = (Get-Date).AddSeconds(45)
        }
        Start-Sleep -Seconds 2
        $p = Find-Phone
    }
    Stop-Install 'The phone did not appear in fastboot or on adb within 10 minutes.'
}

function Restart-Phone {
    Write-Step 'Rebooting to Android'
    [void](Invoke-Adb @('reboot') 30)
    Write-Ok 'Done. The first boot takes several minutes (longer after a clean install).'
}

function Write-Backups {
    if ($script:BackupDir) { Write-Info "Keep the backups in $($script:BackupDir): they are the only copy of this phone's provisioning data." }
}

function Invoke-Main {
    $menu = -not $Mode
    if ($menu -and -not $DeviceGiven) { Set-Phone (Select-Device) }
    Write-Host ''
    Write-Host "LineageOS $($Phone.Lineage) (Android $($Phone.Android)) installer for the $PhoneName" -ForegroundColor White
    Write-Host 'Unofficial, experimental. Your warranty is void; you do this at your own risk.'

    $mode = $Mode
    if ($menu) { $mode = Select-Mode }
    if ($menu -and $mode -eq 'Full' -and -not $PrepareOnly -and -not $Rom -and @(Get-RomZips).Count -eq 0) {
        Write-Info "There is no ROM for the $PhoneName in the rom folder."
        if (Confirm-YesNo 'Prepare the phone without a ROM (LK, partitions, recovery, modem)? The ROM can be installed later') { $script:PrepareOnly = $true }
    }
    if ($Resume -and $mode -ne 'Full') { Stop-Install '-Resume is only for the Full mode.' }
    if ($PrepareOnly -and $mode -eq 'Clean') { Stop-Install '-PrepareOnly is for the Full mode (all but the ROM) and the Update mode (only the LK).' }
    if ($OfficialLk -and $mode -ne 'Full') { Stop-Install '-OfficialLk is only for the Full mode. To leave the LK of the phone as it is use -KeepLk.' }

    if ($mode -eq 'Full' -and (Test-IsWindows) -and -not $NoElevate -and -not (Test-IsAdmin)) {
        Write-Info 'The full install writes to the phone''s EFIESP: asking for administrator rights.'
        $list = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-Device', $Device, '-Mode', 'Full', '-PauseAtEnd')
        if ($PrepareOnly) { $list += '-PrepareOnly' }
        if ($OfficialLk) { $list += '-OfficialLk' }
        if ($Resume) { $list += '-Resume'; $list += $Resume }
        if ($Serial) { $list += '-Serial'; $list += $Serial }
        foreach ($n in @('Rom', 'Gapps', 'Twrp', 'EfiEsp', 'OfficialDir', 'AdbPath', 'FastbootPath')) {
            $v = Get-Variable -Name $n -ValueOnly
            if ($v) { $list += "-$n"; $list += (Get-FullPath $v) }
        }
        if ($RomSha256) { $list += '-RomSha256'; $list += $RomSha256 }
        try { Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList (ConvertTo-ArgString $list) }
        catch { Stop-Install 'Administrator rights are needed for the full install (as in the official installer).' }
        Write-Info 'The installer continues in the administrator window.'
        return
    }

    $script:Pinned = Read-Pinned
    $script:WorkDir = Join-Parts @($Root, 'work')
    New-Item -ItemType Directory -Force -Path $script:WorkDir | Out-Null
    Write-Info "Mode: $mode. Log: $($script:LogFile)"

    if ($mode -eq 'Full') {
        $script:BackupDir = Join-Parts @($Root, 'backups', "$Device-$Stamp")
        New-Item -ItemType Directory -Force -Path $script:BackupDir | Out-Null
        Resolve-Official
        Write-Step 'Checking adb and fastboot'
        Initialize-Tools $script:OfficialRoot
    } else {
        Write-Step 'Checking adb and fastboot'
        Initialize-Tools ''
    }
    Resolve-Twrp
    Resolve-Lk
    if (-not $PrepareOnly) {
        Resolve-Rom
        Resolve-Gapps
    }

    switch ($mode) {
        'Full' {
            Write-Info ''
            Write-Info 'Requirements: phone unlocked with WPInternals, battery above 50%, Android USB driver installed.'
            if ($Resume -eq '') {
                Save-OtherPhones
                Install-Efiesp
            } else {
                Write-Info "Resuming the full install at: $Resume."
                if ($Resume -eq 'Modem') { Test-ResumedLayout }
                Enter-Fastboot
            }
            if ($Resume -ne 'Modem') {
                $script:RetryHint = ' with: ' + (Get-ResumeCommand 'Partition')
                Invoke-Partitioning
            }
            $script:RetryHint = ' with: ' + (Get-ResumeCommand 'Modem')
            Invoke-RecoveryAndModem
            Start-RomTwrp
            Invoke-Provisioning
            if (-not $PrepareOnly) { Invoke-Wipe }
        }
        'Clean' {
            Enter-Fastboot
            Start-RomTwrp
            [void](Invoke-Helper 'check-android')
            Confirm-Word "Clean install: ALL data on the phone $($script:PhoneSerial) is erased, internal storage included." 'ERASE' 'Stopped before erasing. Nothing was written; the phone is in TWRP.'
            Update-Lk
            Invoke-Wipe
        }
        'Update' {
            Enter-Fastboot
            Start-RomTwrp
            [void](Invoke-Helper 'check-android')
            if (-not $PrepareOnly) { Test-InstalledSystem }
            Update-Lk
        }
    }
    if ($PrepareOnly) {
        Write-Step 'Phone prepared, no ROM installed (-PrepareOnly)'
        Write-Info 'The phone is in TWRP and was not rebooted.'
        if ($mode -eq 'Full') {
            Write-Info 'There is no Android on it yet: when it restarts it stays in the bootloader (LK).'
            Write-Info 'To install a ROM later, run the installer in Clean mode.'
        }
        Write-Backups
        return
    }
    Invoke-Sideload $script:RomPath 'ROM' 'about 4-5 minutes'
    Test-BootPartition
    if ($script:GappsPath) {
        if ($script:RomMainline) { Restart-Twrp }
        Invoke-Sideload $script:GappsPath 'Google apps (GApps)' 'about 2-3 minutes'
    }
    Restart-Phone
    Write-Backups
}

# ---------------------------------------------------------------------------

$exitCode = 0
try {
    $logDir = Join-Parts @($Root, 'logs')
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    $script:LogFile = Join-Parts @($logDir, "installer-$Stamp.log")
    try { Start-Transcript -Path $script:LogFile | Out-Null } catch { $script:LogFile = '(none)' }
    Invoke-Main
} catch {
    $msg = $_.Exception.Message
    Write-Host ''
    if ($msg.StartsWith('INSTALLER: ')) {
        Write-Host ('ERROR: ' + $msg.Substring(11)) -ForegroundColor Red
    } else {
        Write-Host "UNEXPECTED ERROR: $msg" -ForegroundColor Red
        Write-Host $_.ScriptStackTrace
    }
    Write-Host "The installer stopped. Log: $($script:LogFile)"
    $exitCode = 1
} finally {
    try { Stop-Transcript | Out-Null } catch { }
}
if ($PauseAtEnd) { [void](Read-Host 'Press Enter to close') }
exit $exitCode
