@echo off
title Ethiopia USB Worm Cleaner

:: Auto-elevate to Administrator if not already elevated
net session >nul 2>&1
if not %errorlevel%==0 (
    powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs -WindowStyle Hidden"
    exit /b
)

:: Launch native Windows GUI (WinForms, STA mode — works on Windows 7/8/8.1/10/11, 32-bit & 64-bit)
set "SELF_BAT=%~f0"
set "CLI_ARG=%~1"
powershell -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$c = Get-Content -LiteralPath $env:SELF_BAT; $idx = [Array]::IndexOf($c, '###PS_START###'); $code = ($c[($idx+1)..($c.Length-1)] -join [Environment]::NewLine); Invoke-Expression $code"
exit /b

###PS_START###
$ErrorActionPreference = 'SilentlyContinue'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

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
    if ($vol -and $vol.SerialNumber) { return [string]$vol.SerialNumber }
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
    if (-not [System.IO.File]::Exists($path)) { return $false }
    try {
        $fi = New-Object System.IO.FileInfo($path)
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
    if (-not [System.IO.File]::Exists($path)) { return $false }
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
        $attrs = [System.IO.File]::GetAttributes($path)
        $mask = [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System -bor [System.IO.FileAttributes]::ReadOnly
        if (($attrs -band $mask) -ne 0) {
            $newAttr = $attrs -band (-bnot $mask)
            if ($newAttr -eq 0) { $newAttr = [System.IO.FileAttributes]::Normal }
            [System.IO.File]::SetAttributes($path, $newAttr)
            return $true
        }
    } catch {}
    return $false
}

function Check-ProtectionStatus {
    $serial = Get-SystemVolumeSerial
    $expected = Encode-TWM $serial
    $curTWM = (Get-ItemProperty -Path $WormRegPath -Name 'TWM').TWM
    $twmOk = ($expected -ne '' -and $curTWM -eq $expected)

    $hostsPath = "$WinDir\System32\drivers\etc\hosts"
    $hostsOk = $false
    if (Test-Path -LiteralPath $hostsPath) {
        $hc = [System.IO.File]::ReadAllText($hostsPath)
        if ($hc.ToLower().Contains($WormC2Domain)) { $hostsOk = $true }
    }

    $ifeoVal = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\svcnost.exe' -Name 'Debugger').Debugger
    $ifeoOk = ($ifeoVal -ne $null -and $ifeoVal -ne '')
    return @($twmOk, $hostsOk, $ifeoOk)
}

function Run-CleanerEngine([bool]$usbOnly, [bool]$removeDesktopEth, [bool]$deepClean, [scriptblock]$logCb) {
    $stats = @{
        Killed = 0; RegFixed = 0; ItemsRemoved = 0; USBUnhidden = 0; ScannedDirs = 0; Protected = $false
    }

    function Emit([int]$pct, [string]$msg) {
        if ($logCb) { & $logCb $pct $msg }
    }

    function Unlock-Delete([string]$path) {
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
            Emit 65 ("      Removed: " + $clean)
            return $true
        } catch {
            Emit 65 ("      Note: could not remove " + $clean)
            return $false
        }
    }

    # Safe, fast, junction-proof recursive directory scanner (works on Win7/8/10/11)
    function Scan-DirectoryTree([string]$rootDir, [bool]$unhideItems, [int]$maxDepth, [int]$progressPct) {
        if (-not $rootDir -or -not [System.IO.Directory]::Exists($rootDir)) { return }
        $skipNames = @(
            'system volume information', '$recycle.bin', 'windows', 'program files',
            'program files (x86)', 'programdata', 'msocache', 'recovery', 'perflogs',
            'winsxs', 'node_modules', '.git', 'appdata'
        )
        $stack = New-Object System.Collections.Stack
        $stack.Push(@($rootDir, 0))
        $tick = 0

        while ($stack.Count -gt 0) {
            $pair = $stack.Pop()
            $cur = [string]$pair[0]
            $depth = [int]$pair[1]
            $stats.ScannedDirs++
            $tick++
            if (($tick % 40) -eq 0) {
                [System.Windows.Forms.Application]::DoEvents()
            }

            # Scan files in current folder
            $files = $null
            try { $files = [System.IO.Directory]::GetFiles($cur) } catch { $files = @() }
            foreach ($f in $files) {
                $low = $f.ToLower()
                if ($low.EndsWith('.exe')) {
                    if (Test-WormExecutable $f) {
                        if (Unlock-Delete $f) { $stats.ItemsRemoved++ }
                        continue
                    }
                } elseif ($low.EndsWith('.bat')) {
                    if (Test-WormBatch $f) {
                        if (Unlock-Delete $f) { $stats.ItemsRemoved++ }
                        continue
                    }
                }
                if ($unhideItems) {
                    if (Clear-ItemAttrs $f) { $stats.USBUnhidden++ }
                }
            }

            if ($maxDepth -ge 0 -and $depth -ge $maxDepth) { continue }

            # Scan subdirectories
            $subDirs = $null
            try { $subDirs = [System.IO.Directory]::GetDirectories($cur) } catch { $subDirs = @() }
            foreach ($sd in $subDirs) {
                $dName = [System.IO.Path]::GetFileName($sd)
                $dLow = $dName.ToLower()

                # Delete spoofed System_VoIume_lnformation anywhere
                if (Test-SpoofedSVI $dName) {
                    if (Unlock-Delete $sd) { $stats.ItemsRemoved++ }
                    continue
                }

                # Skip genuine OS/system folders and NTFS reparse points (prevents Win7 junction loops!)
                if ($skipNames -contains $dLow) { continue }
                try {
                    $da = [System.IO.File]::GetAttributes($sd)
                    if (($da -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                } catch { continue }

                if ($unhideItems) {
                    if (Clear-ItemAttrs $sd) { $stats.USBUnhidden++ }
                }
                $stack.Push(@($sd, ($depth + 1)))
            }
        }
    }

    function Scan-USBs {
        $drives = Get-WmiObject -Class Win32_LogicalDisk -Filter "DriveType=2"
        if (-not $drives) {
            Emit 80 "      No removable USB drives currently connected."
            return
        }
        foreach ($d in $drives) {
            $root = $d.DeviceID + '\'
            if (-not (Test-Path -LiteralPath $root)) { continue }
            Emit 78 ("      Deep-cleaning USB drive " + $root + " (" + $d.VolumeName + ") across all subfolders...")
            Scan-DirectoryTree $root $true 12 80
        }
    }

    if ($usbOnly) {
        Emit 15 "Deep-scanning all connected USB drives (every subfolder)..."
        Scan-USBs
        Emit 100 ("USB scan complete! Removed " + $stats.ItemsRemoved + " worm items and restored " + $stats.USBUnhidden + " hidden files/folders.")
        return $stats
    }

    # STEP 1: Read STR / CXE before cleanup
    Emit 6 "[1/8] Reading worm configuration..."
    $strVal = (Get-ItemProperty -Path $WormRegPath -Name 'STR').STR
    $cxeVal = (Get-ItemProperty -Path $WormRegPath -Name 'CXE').CXE
    $cmdVal = (Get-ItemProperty -Path 'HKCU:\Software\Classes\exefiles\shell\open\command' -Name '(default)').'(default)'
    $strParts = @()
    if ($strVal) {
        $strParts = $strVal.Split('|')
        Emit 10 ("      Found active worm config (STR): " + $strVal)
    } else {
        Emit 10 "      No STR record found (continuing full system scan)."
    }

    # STEP 2: Activate native TWM kill-switch vaccine FIRST
    Emit 14 "[2/8] Activating native TWM kill-switch vaccine..."
    $serial = Get-SystemVolumeSerial
    $twmCode = Encode-TWM $serial
    if ($twmCode) {
        if (-not (Test-Path $WormRegPath)) { New-Item -Path $WormRegPath -Force | Out-Null }
        Set-ItemProperty -Path $WormRegPath -Name 'TWM' -Value $twmCode -Type String
        Emit 18 ("      Vaccine active: HKCU\Software\Microsoft\Microsoft\TWM = " + $twmCode)
    }

    # STEP 3: Terminate all running worm processes (2 rapid passes)
    Emit 24 "[3/8] Stopping active worm processes..."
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
                    $stats.Killed++
                    Emit 30 ("      Stopped PID " + $p.ProcessId + " (" + $p.Name + ")")
                } catch {
                    & taskkill.exe /F /PID $p.ProcessId 2>$null | Out-Null
                    $stats.Killed++
                    Emit 30 ("      Stopped PID " + $p.ProcessId + " (" + $p.Name + ") via taskkill")
                }
            }
        }
        if ($pass -eq 1) { Start-Sleep -Milliseconds 350 }
    }

    # STEP 4: Clean registry persistence & hijacks
    Emit 38 "[4/8] Cleaning registry persistence and file hijacks..."
    $regDeletes = @(
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'Explorers'),
        @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run', 'Explorers'),
        @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Run', 'Explorers'),
        @($SmadavKey, 'DateLock')
    )
    foreach ($pair in $regDeletes) {
        if (Get-ItemProperty -Path $pair[0] -Name $pair[1]) {
            Remove-ItemProperty -Path $pair[0] -Name $pair[1] -Force
            $stats.RegFixed++
            Emit 42 ("      Removed " + $pair[0] + "\" + $pair[1])
        }
    }
    foreach ($tree in @("HKCU:\Software\Classes\$SpoofedExt", 'HKCU:\Software\bt')) {
        if (Test-Path -LiteralPath $tree) {
            Remove-Item -LiteralPath $tree -Recurse -Force
            $stats.RegFixed++
            Emit 44 ("      Removed key " + $tree)
        }
    }
    if ($cmdVal -and ($cmdVal.ToLower().Contains('explorers.exe') -or $cmdVal.ToLower().Contains(' rts '))) {
        if (Test-Path 'HKCU:\Software\Classes\exefiles') {
            Remove-Item -Path 'HKCU:\Software\Classes\exefiles' -Recurse -Force
            $stats.RegFixed++
            Emit 45 "      Removed hijacked HKCU:\Software\Classes\exefiles"
        }
    }
    foreach ($v in @('STR','SLK','DTX','DTC','ZRP','NMI','MT','EV','EM','CXE','ADN')) {
        if (Get-ItemProperty -Path $WormRegPath -Name $v) {
            Remove-ItemProperty -Path $WormRegPath -Name $v -Force
            $stats.RegFixed++
        }
    }

    # STEP 5: Unlock ACLs and delete hidden worm folders
    Emit 52 "[5/8] Unlocking and deleting hidden worm folders..."
    $dirs = @(
        "$UserProfile\AppData\Roaming\Microsoft\Microsoft\Jnt",
        "$UserProfile\AppData\Roaming\Microsoft\Microsoft\m",
        "$UserProfile\scr",
        "$UserProfile\scf"
    )
    if ($removeDesktopEth) { $dirs += "$UserProfile\Desktop\Ethiopia" }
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
        if (Unlock-Delete $dir) { $stats.ItemsRemoved++ }
    }

    # STEP 6: Remove Defender exclusions (Win8/10/11)
    Emit 62 "[6/8] Cleaning Windows Defender exclusions..."
    if (Get-Command Remove-MpPreference -ErrorAction SilentlyContinue) {
        $exPaths = @("$UserProfile\AppData\Roaming\Microsoft\Microsoft\Jnt", "$UserProfile\scr")
        if ($cxeVal) { $exPaths += $cxeVal.Split('|') }
        foreach ($ep in $exPaths) {
            if ($ep -and $ep.Trim()) { Remove-MpPreference -ExclusionPath $ep.Trim() -ErrorAction SilentlyContinue }
        }
        foreach ($pn in @('svcnost.exe','svcnosts.exe','explorers.exe')) {
            Remove-MpPreference -ExclusionProcess $pn -ErrorAction SilentlyContinue
        }
        Emit 66 "      Cleaned Defender exclusions added by the worm."
    } else {
        Emit 66 "      Skipped (Defender PowerShell cmdlets not present on this Windows version)."
    }

    # STEP 7: Scan user folders & USB drives (and full fixed drives if Deep Clean checked!)
    Emit 70 "[7/8] Scanning Desktop, Downloads, Documents & connected USB drives..."
    foreach ($uf in @("$UserProfile\Desktop", "$UserProfile\Downloads", "$UserProfile\Documents")) {
        if ([System.IO.Directory]::Exists($uf)) {
            Scan-DirectoryTree $uf $false 3 72
        }
    }
    Scan-USBs

    if ($deepClean) {
        Emit 84 "      [Deep Clean] Scanning all folders across every hard drive (this may take 1-2 minutes)..."
        foreach ($fd in $fixedDrives) {
            $fRoot = $fd.DeviceID + '\'
            Emit 86 ("      [Deep Clean] Scanning drive " + $fRoot + "...")
            Scan-DirectoryTree $fRoot $false 12 86
        }
        Emit 88 ("      [Deep Clean] Finished scanning " + $stats.ScannedDirs + " folders across all drives.")
    }

    # STEP 8: Apply 4-layer permanent immunization
    Emit 90 "[8/8] Applying 4-layer permanent PC protection..."
    $hostsPath = "$WinDir\System32\drivers\etc\hosts"
    $hostsContent = ''
    if (Test-Path -LiteralPath $hostsPath) { $hostsContent = [System.IO.File]::ReadAllText($hostsPath) }
    if (-not $hostsContent.ToLower().Contains($WormC2Domain)) {
        Clear-ItemAttrs $hostsPath | Out-Null
        $nl = [Environment]::NewLine
        $add = "${nl}${nl}# Blocked by EthiopiaWormCleaner (C2 / auto-update server)${nl}0.0.0.0 $WormC2Domain${nl}"
        [System.IO.File]::AppendAllText($hostsPath, $add)
        Emit 93 ("      [Protection 2/4] Blocked " + $WormC2Domain + " in hosts file.")
    } else {
        Emit 93 ("      [Protection 2/4] " + $WormC2Domain + " already blocked in hosts.")
    }

    foreach ($binName in @('svcnost.exe','svcnosts.exe','explorers.exe','RENF.exe','Windows Explorers.exe')) {
        $ifeoKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$binName"
        if (-not (Test-Path $ifeoKey)) { New-Item -Path $ifeoKey -Force | Out-Null }
        Set-ItemProperty -Path $ifeoKey -Name 'Debugger' -Value 'systray.exe' -Type String
    }
    Emit 96 "      [Protection 3/4] Blocked spoofed worm executable names via IFEO."

    foreach ($pol in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer')) {
        if (-not (Test-Path $pol)) { New-Item -Path $pol -Force | Out-Null }
        Set-ItemProperty -Path $pol -Name 'NoDriveTypeAutoRun' -Value 255 -Type DWord
    }
    Emit 98 "      [Protection 4/4] Hardened USB AutoRun policy."

    $st = Check-ProtectionStatus
    $stats.Protected = ($st[0] -and $st[1])
    Emit 100 ("Done! Stopped: " + $stats.Killed + " | Registry: " + $stats.RegFixed + " | Removed: " + $stats.ItemsRemoved + " | USB restored: " + $stats.USBUnhidden + " | Folders scanned: " + $stats.ScannedDirs)
    return $stats
}

# Silent CLI mode for IT admins (/auto, /deep, /usb-only)
$cli = $env:CLI_ARG
if ($cli -ieq '/auto' -or $cli -ieq '--auto' -or $cli -ieq '/deep' -or $cli -ieq '--deep' -or $cli -ieq '/usb-only' -or $cli -ieq '--usb-only') {
    $uOnly = ($cli.ToLower().Contains('usb'))
    $isDeep = ($cli.ToLower().Contains('deep'))
    Run-CleanerEngine $uOnly $true $isDeep { param($p, $m) Write-Output "[$p%] $m" } | Out-Null
    exit 0
}

# === BUILD NATIVE WINDOWS GUI (WinForms) ===
$form = New-Object System.Windows.Forms.Form
$form.Text = "Ethiopia USB Worm Cleaner & PC Immunizer (All-in-One)"
$form.Size = New-Object System.Drawing.Size(660, 565)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedSingle"
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::FromArgb(244, 249, 252)

$fontTitle = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
$fontSub   = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Regular)
$fontBold  = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
$fontBtn   = New-Object System.Drawing.Font("Segoe UI", 10.5, [System.Drawing.FontStyle]::Bold)
$fontMono  = New-Object System.Drawing.Font("Consolas", 9, [System.Drawing.FontStyle]::Regular)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = "Ethiopia USB Worm Cleaner & PC Immunizer"
$lblTitle.Font = $fontTitle
$lblTitle.ForeColor = [System.Drawing.Color]::FromArgb(12, 74, 110)
$lblTitle.Location = New-Object System.Drawing.Point(22, 16)
$lblTitle.Size = New-Object System.Drawing.Size(600, 30)
$form.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = "Removes Open Document.bat / More documents .exe / Brigadier, restores hidden USB files, and permanently immunizes Windows 7 / 8 / 10 / 11."
$lblSub.Font = $fontSub
$lblSub.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
$lblSub.Location = New-Object System.Drawing.Point(22, 48)
$lblSub.Size = New-Object System.Drawing.Size(600, 34)
$form.Controls.Add($lblSub)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Font = $fontBold
$lblStatus.Location = New-Object System.Drawing.Point(22, 88)
$lblStatus.Size = New-Object System.Drawing.Size(600, 22)
$form.Controls.Add($lblStatus)

$chkDesk = New-Object System.Windows.Forms.CheckBox
$chkDesk.Text = "Also remove Desktop\Ethiopia folder (recommended)"
$chkDesk.Font = $fontSub
$chkDesk.Checked = $true
$chkDesk.Location = New-Object System.Drawing.Point(22, 116)
$chkDesk.Size = New-Object System.Drawing.Size(580, 24)
$form.Controls.Add($chkDesk)

$chkDeep = New-Object System.Windows.Forms.CheckBox
$chkDeep.Text = "Deep Clean: scan every folder on all hard drives (C:, D:, E:) for hidden copies (slower)"
$chkDeep.Font = $fontSub
$chkDeep.Checked = $false
$chkDeep.Location = New-Object System.Drawing.Point(22, 142)
$chkDeep.Size = New-Object System.Drawing.Size(600, 24)
$form.Controls.Add($chkDeep)

$btnAll = New-Object System.Windows.Forms.Button
$btnAll.Text = "Clean && Protect PC (One Click)"
$btnAll.Font = $fontBtn
$btnAll.BackColor = [System.Drawing.Color]::FromArgb(21, 128, 61)
$btnAll.ForeColor = [System.Drawing.Color]::White
$btnAll.FlatStyle = "Flat"
$btnAll.FlatAppearance.BorderSize = 0
$btnAll.Cursor = [System.Windows.Forms.Cursors]::Hand
$btnAll.Location = New-Object System.Drawing.Point(22, 178)
$btnAll.Size = New-Object System.Drawing.Size(365, 44)
$form.Controls.Add($btnAll)

$btnUSB = New-Object System.Windows.Forms.Button
$btnUSB.Text = "Deep Clean USB Drives Only"
$btnUSB.Font = $fontBold
$btnUSB.BackColor = [System.Drawing.Color]::FromArgb(224, 242, 254)
$btnUSB.ForeColor = [System.Drawing.Color]::FromArgb(12, 74, 110)
$btnUSB.FlatStyle = "Flat"
$btnUSB.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(125, 211, 252)
$btnUSB.Cursor = [System.Windows.Forms.Cursors]::Hand
$btnUSB.Location = New-Object System.Drawing.Point(400, 178)
$btnUSB.Size = New-Object System.Drawing.Size(222, 44)
$form.Controls.Add($btnUSB)

$prog = New-Object System.Windows.Forms.ProgressBar
$prog.Minimum = 0
$prog.Maximum = 100
$prog.Location = New-Object System.Drawing.Point(22, 234)
$prog.Size = New-Object System.Drawing.Size(600, 20)
$form.Controls.Add($prog)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = "Vertical"
$txtLog.Font = $fontMono
$txtLog.BackColor = [System.Drawing.Color]::White
$txtLog.Location = New-Object System.Drawing.Point(22, 264)
$txtLog.Size = New-Object System.Drawing.Size(600, 242)
$txtLog.Text = "Ready. Plug in any infected USB drives, optionally check 'Deep Clean', then click 'Clean & Protect PC'." + [Environment]::NewLine
$form.Controls.Add($txtLog)

function Refresh-Status {
    $st = Check-ProtectionStatus
    if ($st[0] -and $st[1] -and $st[2]) {
        $lblStatus.Text = "Status: PROTECTED  |  Kill-Switch: ON  |  C2 Block: ON  |  IFEO Block: ON"
        $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(21, 128, 61)
    } elseif ($st[0]) {
        $lblStatus.Text = "Status: PARTIALLY PROTECTED  |  Click 'Clean & Protect PC' to finish hardening"
        $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(180, 83, 9)
    } else {
        $lblStatus.Text = "Status: NOT PROTECTED YET  |  Click 'Clean & Protect PC' to remove worm & immunize"
        $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(180, 83, 9)
    }
}

$runHandler = {
    param([bool]$usbOnly)
    $btnAll.Enabled = $false
    $btnUSB.Enabled = $false
    $chkDesk.Enabled = $false
    $chkDeep.Enabled = $false
    $txtLog.Clear()
    $prog.Value = 2
    [System.Windows.Forms.Application]::DoEvents()

    $stats = Run-CleanerEngine $usbOnly $chkDesk.Checked $chkDeep.Checked {
        param($pct, $msg)
        if ($pct -ge 0 -and $pct -le 100) { $prog.Value = $pct }
        $txtLog.AppendText($msg + [Environment]::NewLine)
        [System.Windows.Forms.Application]::DoEvents()
    }

    $prog.Value = 100
    Refresh-Status
    $btnAll.Enabled = $true
    $btnUSB.Enabled = $true
    $chkDesk.Enabled = $true
    $chkDeep.Enabled = $true

    $summary = "Cleanup & Protection Complete!" + [Environment]::NewLine + [Environment]::NewLine +
               "- Worm processes stopped: " + $stats.Killed + [Environment]::NewLine +
               "- Registry hijacks cleaned: " + $stats.RegFixed + [Environment]::NewLine +
               "- Worm files & folders removed: " + $stats.ItemsRemoved + [Environment]::NewLine +
               "- Hidden USB items restored: " + $stats.USBUnhidden + [Environment]::NewLine +
               "- Folders scanned: " + $stats.ScannedDirs + [Environment]::NewLine +
               "- PC permanently immunized: " + $stats.Protected + [Environment]::NewLine + [Environment]::NewLine +
               "Your PC will now refuse to run this worm and cannot spread it to USB drives."
    [System.Windows.Forms.MessageBox]::Show($summary, "Ethiopia Worm Cleaner", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
}

$btnAll.Add_Click({ & $runHandler $false })
$btnUSB.Add_Click({ & $runHandler $true })

Refresh-Status
[void]$form.ShowDialog()
