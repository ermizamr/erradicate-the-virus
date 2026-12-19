@echo off
title Ethiopia USB Worm Cleaner & PC Immunizer (Windows 7/8/10/11 Universal)
color 0A

:: Auto-elevate to Administrator if not already elevated
net session >nul 2>&1
if not %errorlevel%==0 (
    echo Requesting Administrator privileges...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
    exit /b
)

:: Run embedded PowerShell engine directly from this .bat file (compatible with PowerShell 2.0+ on Win7/8/10/11)
set "SELF_BAT=%~f0"
set "CLI_ARG=%~1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$c = Get-Content -LiteralPath $env:SELF_BAT; $idx = [Array]::IndexOf($c, '###PS_START###'); $code = ($c[($idx+1)..($c.Length-1)] -join [Environment]::NewLine); Invoke-Expression $code"
echo.
if /I not "%CLI_ARG%"=="/auto" if /I not "%CLI_ARG%"=="--auto" pause
exit /b

###PS_START###
$ErrorActionPreference = 'SilentlyContinue'

$WormCopyright = '3F89C700331F900C'
$WormC2Domain  = 'clear-march.firebaseapp.com'
$WormRegPath   = 'HKCU:\Software\Microsoft\Microsoft'
$SpoofedExt    = ".exe" + [char]0x009D
$SmadavKey     = "HKCU:\Software\SMAD" + [char]0x0394 + "V"
$WinDir        = $env:WINDIR
if (-not $WinDir) { $WinDir = 'C:\Windows' }
$HomeDrive     = $env:HOMEDRIVE
if (-not $HomeDrive) { $HomeDrive = 'C:' }
$UserProfile   = $env:USERPROFILE

function Encode-TWM([string]$serial) {
    if (-not $serial) { return '' }
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $serial.Length; $i++) {
        $c = [int][char]$serial[$i] + 16
        if ($c -lt 32) { $c += 95 }
        elseif ($c -gt 126) { $c -= 95 }
        [void]$sb.Append([char]$c)
    }
    return $sb.ToString()
}

function Get-SystemVolumeSerial {
    $vol = Get-WmiObject -Class Win32_Volume -Filter ("DriveLetter='" + $HomeDrive + "'")
    if ($vol -and $vol.SerialNumber) {
        return [string]$vol.SerialNumber
    }
    $ld = Get-WmiObject -Class Win32_LogicalDisk -Filter ("DeviceID='" + $HomeDrive + "'")
    if ($ld -and $ld.VolumeSerialNumber) {
        return [string]([Convert]::ToUInt32($ld.VolumeSerialNumber, 16))
    }
    return ''
}

function Test-SafeSystemBinary([string]$p) {
    if (-not $p) { return $false }
    $low = $p.ToLower().Trim()
    $w = $WinDir.ToLower().TrimEnd('\')
    $safe = @(
        "$w\explorer.exe",
        "$w\system32\svchost.exe",
        "$w\syswow64\svchost.exe",
        "$w\system32\wscript.exe",
        "$w\syswow64\wscript.exe",
        "$w\system32\cmd.exe",
        "$w\syswow64\cmd.exe",
        "$w\system32\rundll32.exe"
    )
    return ($safe -contains $low)
}

function Test-WormExecutable([string]$path) {
    if (-not $path -or (Test-SafeSystemBinary $path)) { return $false }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    try {
        $fi = Get-Item -LiteralPath $path -Force
        if ($fi.Length -lt 1024 -or $fi.Length -gt 5242880) { return $false }
        $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($path)
        if ($vi -and $vi.LegalCopyright -eq $WormCopyright) { return $true }
        $bytes = [System.IO.File]::ReadAllBytes($path)
        if ($bytes.Length -lt 256 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { return $false }
        $ascii = [System.Text.Encoding]::ASCII.GetString($bytes)
        if ($ascii.Contains('EthiopiaWormCleanerWnd')) { return $false }
        if ($ascii.Contains('ConfusedByAttribute') -and ($ascii.Contains('JUfnSfprcyQhwglNpVyDAXMwWSFX') -or $ascii.Contains('BEAMjQBEmhtZbAyTGCdAypYAaMsJ'))) {
            return $true
        }
    } catch {}
    return $false
}

function Test-WormBatch([string]$path) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    try {
        $fs = [System.IO.File]::OpenRead($path)
        $buf = New-Object byte[] 65536
        $n = $fs.Read($buf, 0, $buf.Length)
        $fs.Close()
        if ($n -le 0) { return $false }
        $txt = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n).ToLower()
        if ($txt.Contains('ethiopia usb worm cleaner')) { return $false }
        if ($txt.Contains('if exist true execute_binary{') -or $txt.Contains('if exist true execute_hex(')) { return $true }
        if ($txt.Contains('unrf.dll') -and $txt.Contains('sk.js') -and $txt.Contains('ins.position=50000')) { return $true }
        if ($txt.Contains('if exist rundll32 (') -and $txt.Contains('rlgms%random%')) { return $true }
    } catch {}
    return $false
}

function Test-SpoofedSVI([string]$name) {
    if ($name -ieq 'System Volume Information') { return $false }
    $low = $name.ToLower().Trim()
    return ($low -eq 'system_voiume_lnformation' -or $low -eq 'system_volume_information')
}

function Clear-ItemAttrs([string]$path) {
    try {
        $it = Get-Item -LiteralPath $path -Force
        $mask = [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System -bor [System.IO.FileAttributes]::ReadOnly
        if (($it.Attributes -band $mask) -ne 0) {
            $newAttr = $it.Attributes -band (-bnot $mask)
            if ($newAttr -eq 0) { $newAttr = [System.IO.FileAttributes]::Normal }
            $it.Attributes = $newAttr
            return $true
        }
    } catch {}
    return $false
}

function Unlock-AndDelete([string]$path) {
    if (-not $path -or $path.Length -le 3) { return $false }
    $clean = $path.TrimEnd('\')
    if ($clean -ieq $UserProfile -or $clean -ieq $WinDir) { return $false }
    & icacls.exe $clean /remove:d Everyone /T /C /Q 2>$null | Out-Null
    & icacls.exe $clean /remove:d Administrators /T /C /Q 2>$null | Out-Null
    if ($env:USERNAME) { & icacls.exe $clean /remove:d $env:USERNAME /T /C /Q 2>$null | Out-Null }
    & icacls.exe $clean /grant Everyone:F /T /C /Q 2>$null | Out-Null
    if (-not (Test-Path -LiteralPath $clean)) { return $false }
    & attrib.exe -r -s -h $clean /S /D 2>$null | Out-Null
    Clear-ItemAttrs $clean | Out-Null
    try {
        Remove-Item -LiteralPath $clean -Recurse -Force -ErrorAction Stop
        Write-Host "      Removed: $clean" -ForegroundColor Green
        return $true
    } catch {
        Write-Host "      Could not remove: $clean ($($_.Exception.Message))" -ForegroundColor Yellow
        return $false
    }
}

function Clean-USBDrives {
    $removed = 0
    $unhidden = 0
    $drives = Get-WmiObject -Class Win32_LogicalDisk -Filter "DriveType=2"
    if (-not $drives) {
        Write-Host "      No removable USB drives currently connected." -ForegroundColor Gray
        return @($removed, $unhidden)
    }
    foreach ($d in $drives) {
        $root = $d.DeviceID + '\'
        if (-not (Test-Path -LiteralPath $root)) { continue }
        Write-Host "      Cleaning USB drive $root ($($d.VolumeName))..." -ForegroundColor Cyan
        $items = Get-ChildItem -LiteralPath $root -Force
        foreach ($it in $items) {
            if ($it.PSIsContainer -and ($it.Name -ieq 'System Volume Information' -or $it.Name -ieq '$RECYCLE.BIN')) { continue }
            if ($it.PSIsContainer -and (Test-SpoofedSVI $it.Name)) {
                if (Unlock-AndDelete $it.FullName) { $removed++ }
                continue
            }
            if (-not $it.PSIsContainer -and $it.Name.ToLower().EndsWith('.exe') -and (Test-WormExecutable $it.FullName)) {
                if (Unlock-AndDelete $it.FullName) { $removed++ }
                continue
            }
            if (-not $it.PSIsContainer -and $it.Name.ToLower().EndsWith('.bat') -and (Test-WormBatch $it.FullName)) {
                if (Unlock-AndDelete $it.FullName) { $removed++ }
                continue
            }
            if (Clear-ItemAttrs $it.FullName) { $unhidden++ }
            if ($it.PSIsContainer) {
                $subs = Get-ChildItem -LiteralPath $it.FullName -Force
                foreach ($sub in $subs) {
                    if (-not $sub.PSIsContainer -and $sub.Name.ToLower().EndsWith('.exe') -and (Test-WormExecutable $sub.FullName)) {
                        if (Unlock-AndDelete $sub.FullName) { $removed++ }
                        continue
                    }
                    if (-not $sub.PSIsContainer -and $sub.Name.ToLower().EndsWith('.bat') -and (Test-WormBatch $sub.FullName)) {
                        if (Unlock-AndDelete $sub.FullName) { $removed++ }
                        continue
                    }
                    if (Clear-ItemAttrs $sub.FullName) { $unhidden++ }
                }
            }
        }
    }
    return @($removed, $unhidden)
}

Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host "  Ethiopia USB Worm Cleaner & PC Immunizer (Win 7/8/10/11)" -ForegroundColor Cyan
Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host ""

$cli = $env:CLI_ARG
$mode = ''
if ($cli -ieq '/auto' -or $cli -ieq '--auto') { $mode = '1' }
elseif ($cli -ieq '/usb-only' -or $cli -ieq '--usb-only') { $mode = '2' }
else {
    Write-Host "  [1] Clean & Permanently Protect PC + Clean Connected USBs (Recommended)" -ForegroundColor White
    Write-Host "  [2] Clean Connected USB Drives Only (Restore Hidden Files)" -ForegroundColor White
    Write-Host "  [3] Exit" -ForegroundColor Gray
    Write-Host ""
    $mode = Read-Host "Choose an option (1, 2, or 3)"
}

if ($mode -eq '3' -or ($mode -ne '1' -and $mode -ne '2')) {
    Write-Host "Exited without changes."
    exit 0
}

if ($mode -eq '2') {
    Write-Host "`nScanning connected USB drives..." -ForegroundColor Cyan
    $res = Clean-USBDrives
    Write-Host "`nDone! Removed $($res[0]) worm items and restored $($res[1]) hidden user files/folders." -ForegroundColor Green
    exit 0
}

# === FULL CLEAN & PERMANENT IMMUNIZATION ===
$killed = 0; $regFixed = 0; $filesRemoved = 0

Write-Host "`n[1/7] Reading worm configuration before cleanup..." -ForegroundColor Cyan
$strVal = (Get-ItemProperty -Path $WormRegPath -Name 'STR').STR
$cxeVal = (Get-ItemProperty -Path $WormRegPath -Name 'CXE').CXE
$cmdVal = (Get-ItemProperty -Path 'HKCU:\Software\Classes\exefiles\shell\open\command' -Name '(default)').'(default)'
$strParts = @()
if ($strVal) {
    $strParts = $strVal.Split('|')
    Write-Host "      Found active STR record: $strVal" -ForegroundColor Yellow
}

Write-Host "[2/7] Activating native TWM kill-switch vaccine (prevents watchdog respawn)..." -ForegroundColor Cyan
$serial = Get-SystemVolumeSerial
$twmCode = Encode-TWM $serial
if ($twmCode) {
    if (-not (Test-Path $WormRegPath)) { New-Item -Path $WormRegPath -Force | Out-Null }
    Set-ItemProperty -Path $WormRegPath -Name 'TWM' -Value $twmCode -Type String
    Write-Host "      Vaccine active: HKCU\Software\Microsoft\Microsoft\TWM = $twmCode (Serial=$serial)" -ForegroundColor Green
} else {
    Write-Host "      Warning: could not determine system drive volume serial." -ForegroundColor Yellow
}

Write-Host "[3/7] Stopping all running worm processes (2 passes)..." -ForegroundColor Cyan
$knownNames = @('svcnost.exe','svcnosts.exe','explorers.exe','renf.exe','rf.exe','rbn.exe','windows explorers.exe')
if ($strParts.Length -ge 4 -and $strParts[3] -and $strParts[3] -ine 'null') { $knownNames += ($strParts[3].ToLower() + '.exe') }
if ($strParts.Length -ge 5 -and $strParts[4] -and $strParts[4] -ine 'null') { $knownNames += ($strParts[4].ToLower() + '.exe') }

for ($pass = 1; $pass -le 2; $pass++) {
    $procs = Get-WmiObject -Class Win32_Process
    foreach ($p in $procs) {
        if ($p.ProcessId -eq $PID -or $p.ProcessId -le 4) { continue }
        $ep = $p.ExecutablePath
        if ($ep -and (Test-SafeSystemBinary $ep)) { continue }
        $nm = ''
        if ($p.Name) { $nm = $p.Name.ToLower() }
        $hit = $false
        if ($ep -and (Test-WormExecutable $ep)) { $hit = $true }
        elseif ($knownNames -contains $nm) { $hit = $true }
        elseif ($ep -and ($ep.ToLower().Contains('\rlgms') -or $ep.ToLower().Contains('system_voiume_lnformation') -or $ep.ToLower().Contains('\microsoft\microsoft\jnt\') -or $ep.ToLower().EndsWith('\scf\scf.exe') -or $ep.ToLower().EndsWith('\scr\scr\explorer.exe'))) { $hit = $true }
        if ($hit) {
            try {
                Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop
                $killed++
                Write-Host "      Terminated PID $($p.ProcessId) ($($p.Name))" -ForegroundColor Green
            } catch {
                & taskkill.exe /F /PID $p.ProcessId 2>$null | Out-Null
                $killed++
                Write-Host "      Terminated PID $($p.ProcessId) ($($p.Name)) via taskkill" -ForegroundColor Green
            }
        }
    }
    if ($pass -eq 1) { Start-Sleep -Milliseconds 400 }
}

Write-Host "[4/7] Removing registry persistence and file-association hijacks..." -ForegroundColor Cyan
$regDeletes = @(
    @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'Explorers'),
    @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run', 'Explorers'),
    @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Run', 'Explorers'),
    @($SmadavKey, 'DateLock')
)
foreach ($pair in $regDeletes) {
    if (Get-ItemProperty -Path $pair[0] -Name $pair[1]) {
        Remove-ItemProperty -Path $pair[0] -Name $pair[1] -Force
        $regFixed++
        Write-Host "      Removed $($pair[0])\$($pair[1])" -ForegroundColor Green
    }
}
foreach ($tree in @("HKCU:\Software\Classes\$SpoofedExt", 'HKCU:\Software\bt')) {
    if (Test-Path -LiteralPath $tree) {
        Remove-Item -LiteralPath $tree -Recurse -Force
        $regFixed++
        Write-Host "      Removed key $tree" -ForegroundColor Green
    }
}
if ($cmdVal -and ($cmdVal.ToLower().Contains('explorers.exe') -or $cmdVal.ToLower().Contains(' rts '))) {
    if (Test-Path 'HKCU:\Software\Classes\exefiles') {
        Remove-Item -Path 'HKCU:\Software\Classes\exefiles' -Recurse -Force
        $regFixed++
        Write-Host "      Removed hijacked key HKCU:\Software\Classes\exefiles" -ForegroundColor Green
    }
}
foreach ($v in @('STR','SLK','DTX','DTC','ZRP','NMI','MT','EV','EM','CXE','ADN')) {
    if (Get-ItemProperty -Path $WormRegPath -Name $v) {
        Remove-ItemProperty -Path $WormRegPath -Name $v -Force
        $regFixed++
    }
}

Write-Host "[5/7] Unlocking and deleting hidden worm folders and files..." -ForegroundColor Cyan
$dirs = @(
    "$UserProfile\AppData\Roaming\Microsoft\Microsoft\Jnt",
    "$UserProfile\AppData\Roaming\Microsoft\Microsoft\m",
    "$UserProfile\scr",
    "$UserProfile\scf",
    "$UserProfile\Desktop\Ethiopia"
)
if ($strParts.Length -ge 3) {
    $pos = $strParts[0].Trim()
    $fld = $strParts[1].Trim()
    $stf = $strParts[2].Trim()
    if ($pos -ieq 'rsu') { $base = "$UserProfile\AppData\Roaming\Microsoft\Microsoft\Jnt" }
    elseif ($pos.Length -eq 1) { $base = "${pos}:\sefera\Jnt" }
    else { $base = $pos }
    if ($fld -and $fld -ine 'null') { $dirs += "$base\$fld" }
    if ($base) { $dirs += $base }
    if ($stf -and $stf -ine 'null') { $dirs += "$UserProfile\scr\$stf" }
}
$fixedDrives = Get-WmiObject -Class Win32_LogicalDisk -Filter "DriveType=3"
foreach ($fd in $fixedDrives) {
    $dirs += ($fd.DeviceID + '\System_VoIume_lnformation')
    $dirs += ($fd.DeviceID + '\sefera\Jnt')
}
$tmpDirs = Get-ChildItem -LiteralPath $env:TEMP -Force | Where-Object { $_.PSIsContainer -and $_.Name.ToLower().StartsWith('rlgms') }
foreach ($td in $tmpDirs) { $dirs += $td.FullName }

$seen = @{}
foreach ($dir in $dirs) {
    if (-not $dir) { continue }
    $k = $dir.ToLower().TrimEnd('\')
    if ($seen.ContainsKey($k)) { continue }
    $seen[$k] = $true
    if (Unlock-AndDelete $dir) { $filesRemoved++ }
}

Write-Host "[6/7] Removing malicious Windows Defender exclusions (if applicable)..." -ForegroundColor Cyan
if (Get-Command Remove-MpPreference -ErrorAction SilentlyContinue) {
    $exPaths = @("$UserProfile\AppData\Roaming\Microsoft\Microsoft\Jnt", "$UserProfile\scr")
    if ($cxeVal) { $exPaths += $cxeVal.Split('|') }
    foreach ($ep in $exPaths) {
        if ($ep -and $ep.Trim()) { Remove-MpPreference -ExclusionPath $ep.Trim() -ErrorAction SilentlyContinue }
    }
    foreach ($pn in @('svcnost.exe','svcnosts.exe','explorers.exe')) {
        Remove-MpPreference -ExclusionProcess $pn -ErrorAction SilentlyContinue
    }
    Write-Host "      Cleaned Windows Defender exclusions." -ForegroundColor Green
} else {
    Write-Host "      Skipped (Windows Defender PowerShell cmdlets not present on this OS)." -ForegroundColor Gray
}

Write-Host "[7/7] Cleaning USB drives and applying 4-layer permanent immunization..." -ForegroundColor Cyan
$usbRes = Clean-USBDrives
$filesRemoved += $usbRes[0]

# Layer 2: Sinkhole C2 / auto-update server in hosts file
$hostsPath = "$WinDir\System32\drivers\etc\hosts"
$hostsContent = ''
if (Test-Path -LiteralPath $hostsPath) { $hostsContent = [System.IO.File]::ReadAllText($hostsPath) }
if (-not $hostsContent.ToLower().Contains($WormC2Domain)) {
    Clear-ItemAttrs $hostsPath | Out-Null
    $nl = [Environment]::NewLine
    $add = "${nl}${nl}# Blocked by EthiopiaWormCleaner (C2 / auto-update server)${nl}0.0.0.0 $WormC2Domain${nl}"
    [System.IO.File]::AppendAllText($hostsPath, $add)
    Write-Host "      [Protection 2/4] Blocked $WormC2Domain in hosts file." -ForegroundColor Green
} else {
    Write-Host "      [Protection 2/4] $WormC2Domain already blocked in hosts file." -ForegroundColor Green
}

# Layer 3: IFEO Debugger blocks for spoofed worm binary names
foreach ($binName in @('svcnost.exe','svcnosts.exe','explorers.exe','RENF.exe','Windows Explorers.exe')) {
    $ifeoKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$binName"
    if (-not (Test-Path $ifeoKey)) { New-Item -Path $ifeoKey -Force | Out-Null }
    Set-ItemProperty -Path $ifeoKey -Name 'Debugger' -Value 'systray.exe' -Type String
}
Write-Host "      [Protection 3/4] Blocked 5 worm executable names via Windows IFEO." -ForegroundColor Green

# Layer 4: Disable Windows AutoRun for all drives
foreach ($pol in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer')) {
    if (-not (Test-Path $pol)) { New-Item -Path $pol -Force | Out-Null }
    Set-ItemProperty -Path $pol -Name 'NoDriveTypeAutoRun' -Value 255 -Type DWord
}
Write-Host "      [Protection 4/4] Hardened USB AutoRun policy (NoDriveTypeAutoRun = 0xFF)." -ForegroundColor Green

Write-Host "`n=================================================================" -ForegroundColor Green
Write-Host "  CLEANUP & PERMANENT PROTECTION COMPLETE!" -ForegroundColor Green
Write-Host "  Processes killed: $killed | Registry cleaned: $regFixed" -ForegroundColor White
Write-Host "  Worm items removed: $filesRemoved | Hidden USB items restored: $($usbRes[1])" -ForegroundColor White
Write-Host "=================================================================" -ForegroundColor Green
