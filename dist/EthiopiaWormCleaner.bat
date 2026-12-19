@echo off
title Ethiopia USB Worm Cleaner

set "SELF_BAT=%~f0"
set "CLI_ARG=%~1"

:: Auto-elevate to Administrator if not already elevated (fltmc works even if Server service is stopped)
fltmc >nul 2>&1
if not %errorlevel%==0 (
    net session >nul 2>&1
)
if not %errorlevel%==0 (
    if "%~1"=="" (
        powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$q=[char]34; Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c ' + $q + $q + $env:SELF_BAT + $q + $q) -Verb RunAs -WindowStyle Hidden"
    ) else (
        powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$q=[char]34; Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c ' + $q + $q + $env:SELF_BAT + $q + ' ' + $q + $env:CLI_ARG + $q + $q) -Verb RunAs -WindowStyle Hidden"
    )
    exit /b
)

:: Launch native Windows GUI (WinForms, STA mode - compatible with Windows 7/8/8.1/10/11, 32-bit & 64-bit)
if "%~1"=="" (
    start "" powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$c = [System.IO.File]::ReadAllLines($env:SELF_BAT); $idx = [Array]::IndexOf($c, '###PS_START###'); if ($idx -ge 0) { $code = ($c[($idx+1)..($c.Length-1)] -join [Environment]::NewLine); Invoke-Expression $code }"
) else (
    powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -Command "$c = [System.IO.File]::ReadAllLines($env:SELF_BAT); $idx = [Array]::IndexOf($c, '###PS_START###'); if ($idx -ge 0) { $code = ($c[($idx+1)..($c.Length-1)] -join [Environment]::NewLine); Invoke-Expression $code }"
)
exit /b

###PS_START###
$ErrorActionPreference = 'SilentlyContinue'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$WormCopyright = '3F89C700331F900C'
$WormC2Domain  = 'clear-march.firebaseapp.com'
$WormRegSubKey = 'Software\Microsoft\Microsoft'
$WormRegFull   = 'HKEY_CURRENT_USER\' + $WormRegSubKey
$SpoofedExt    = '.exe' + [char]0x009D
$SmadavSubKey  = 'Software\SMAD' + [char]0x0394 + 'V'
$WinDir        = $env:WINDIR
if (-not $WinDir) { $WinDir = 'C:\Windows' }
$HomeDrive     = $env:HOMEDRIVE
if (-not $HomeDrive) { $HomeDrive = 'C:' }
$HomeDrive     = $HomeDrive.Trim().TrimEnd('\')
$UserProfile   = $env:USERPROFILE
$script:CancelRequested = $false
$script:IsRunning       = $false

# --- Reliable .NET Registry helpers (consistent across PowerShell 2.0 through 5.1) ---
function Reg-ReadStr([string]$fullKey, [string]$valName) {
    try {
        $v = [Microsoft.Win32.Registry]::GetValue($fullKey, $valName, $null)
        if ($v -ne $null) { return [string]$v }
    } catch {}
    return ''
}

function Reg-WriteStr([string]$fullKey, [string]$valName, [string]$valData) {
    try {
        [Microsoft.Win32.Registry]::SetValue($fullKey, $valName, $valData, [Microsoft.Win32.RegistryValueKind]::String)
        return $true
    } catch { return $false }
}

function Reg-WriteDWord([string]$fullKey, [string]$valName, [int]$valData) {
    try {
        [Microsoft.Win32.Registry]::SetValue($fullKey, $valName, $valData, [Microsoft.Win32.RegistryValueKind]::DWord)
        return $true
    } catch { return $false }
}

function Reg-DeleteVal([Microsoft.Win32.RegistryKey]$hive, [string]$subKey, [string]$valName) {
    try {
        $k = $hive.OpenSubKey($subKey, $true)
        if ($k -ne $null) {
            $exists = ($k.GetValue($valName, $null) -ne $null)
            if ($exists) { $k.DeleteValue($valName, $false) }
            $k.Close()
            return $exists
        }
    } catch {}
    return $false
}

function Reg-DeleteSubTree([Microsoft.Win32.RegistryKey]$hive, [string]$subKey) {
    try {
        $k = $hive.OpenSubKey($subKey, $false)
        if ($k -ne $null) {
            $k.Close()
            $hive.DeleteSubKeyTree($subKey)
            return $true
        }
    } catch {}
    return $false
}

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
    try {
        $vol = Get-WmiObject -Class Win32_Volume -Filter ("DriveLetter='" + $HomeDrive + "'")
        if ($vol -and $vol.SerialNumber) { return [string]$vol.SerialNumber }
    } catch {}
    try {
        $ld = Get-WmiObject -Class Win32_LogicalDisk -Filter ("DeviceID='" + $HomeDrive + "'")
        if ($ld -and $ld.VolumeSerialNumber) {
            return [string]([Convert]::ToUInt32($ld.VolumeSerialNumber, 16))
        }
    } catch {}
    try {
        $volOut = (& cmd.exe /c ("vol " + $HomeDrive) 2>$null) -join ' '
        if ($volOut -match '([0-9A-Fa-f]{4})-([0-9A-Fa-f]{4})') {
            $hex = $Matches[1] + $Matches[2]
            return [string]([Convert]::ToUInt32($hex, 16))
        }
    } catch {}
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
        "$w\system32\rundll32.exe",
        "$w\syswow64\rundll32.exe"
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
        $isCandidate = ($fi.Length -ge 150000 -and $fi.Length -le 1500000) -or
                       ($vi -and ($vi.FileDescription -eq 'Windows Explorer' -or $vi.OriginalFilename -like 'Windows Explorer*.exe'))
        if (-not $isCandidate) { return $false }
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
    $fs = $null
    try {
        $fs = [System.IO.File]::OpenRead($path)
        $buf = New-Object byte[] 65536
        $n = $fs.Read($buf, 0, $buf.Length)
        if ($n -le 0) { return $false }
        $txt = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n).ToLower()
        if ($txt.Contains('ethiopia usb worm cleaner')) { return $false }
        if ($txt.Contains('if exist true execute_binary{') -or $txt.Contains('if exist true execute_hex(')) { return $true }
        if ($txt.Contains('unrf.dll') -and $txt.Contains('sk.js') -and $txt.Contains('ins.position=50000')) { return $true }
        if ($txt.Contains('if exist rundll32 (') -and $txt.Contains('rlgms%random%')) { return $true }
    } catch {} finally {
        if ($fs -ne $null) { try { $fs.Close() } catch {} }
    }
    return $false
}

function Test-SpoofedSVI([string]$name) {
    if ($name -ieq 'System Volume Information') { return $false }
    $low = $name.ToLower().Trim()
    return ($low.StartsWith('system_voiume_lnformation') -or $low -eq 'system_volume_information')
}

function Clear-ItemAttrs([string]$path, [bool]$includeReadOnly) {
    try {
        $attrs = [System.IO.File]::GetAttributes($path)
        $mask = [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System
        if ($includeReadOnly) {
            $mask = $mask -bor [System.IO.FileAttributes]::ReadOnly
        }
        if (($attrs -band $mask) -ne 0) {
            $newAttr = $attrs -band (-bnot $mask)
            if ($newAttr -eq 0) { $newAttr = [System.IO.FileAttributes]::Normal }
            [System.IO.File]::SetAttributes($path, $newAttr)
            return $true
        }
    } catch {}
    return $false
}

function Test-HostsBlocked([string]$hostsPath) {
    if (-not [System.IO.File]::Exists($hostsPath)) { return $false }
    try {
        foreach ($line in ([System.IO.File]::ReadAllLines($hostsPath))) {
            $t = $line.Trim()
            if ($t -eq '' -or $t.StartsWith('#')) { continue }
            if ($t.ToLower().Contains($WormC2Domain)) { return $true }
        }
    } catch {}
    return $false
}

function Check-ProtectionStatus {
    $serial = Get-SystemVolumeSerial
    $expected = Encode-TWM $serial
    $curTWM = Reg-ReadStr $WormRegFull 'TWM'
    $twmOk = ($expected -ne '' -and $curTWM -eq $expected)

    $hostsPath = "$WinDir\System32\drivers\etc\hosts"
    $hostsOk = Test-HostsBlocked $hostsPath

    $ifeoVal = Reg-ReadStr 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\svcnost.exe' 'Debugger'
    $ifeoOk = ($ifeoVal -ne '')
    return @($twmOk, $hostsOk, $ifeoOk)
}

function Run-CleanerEngine([bool]$usbOnly, [bool]$removeDesktopEth, [bool]$deepClean, [scriptblock]$logCb) {
    $script:CancelRequested = $false
    $stats = @{
        Killed = 0; RegFixed = 0; ItemsRemoved = 0; USBUnhidden = 0; ScannedDirs = 0; LockedItems = 0; Protected = $false
    }

    function Emit([int]$pct, [string]$msg) {
        if ($logCb) { & $logCb $pct $msg }
    }

    function Unlock-Delete([string]$path) {
        if (-not $path -or $path.Length -le 3) { return $false }
        $clean = $path.TrimEnd('\')
        $cLow = $clean.ToLower()
        $protected = @(
            $UserProfile, "$UserProfile\Desktop", "$UserProfile\Documents", "$UserProfile\Downloads",
            "$UserProfile\AppData", "$UserProfile\AppData\Roaming", "$UserProfile\AppData\Local",
            "$UserProfile\AppData\Roaming\Microsoft", "$UserProfile\AppData\Roaming\Microsoft\Microsoft",
            $WinDir, "$WinDir\System32", "$WinDir\SysWOW64",
            $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData
        )
        foreach ($pr in $protected) {
            if ($pr -and $cLow -eq $pr.ToLower().TrimEnd('\')) { return $false }
        }
        if ($WinDir -and $cLow.StartsWith(($WinDir.ToLower().TrimEnd('\') + '\'))) { return $false }

        $isDir = [System.IO.Directory]::Exists($clean)
        $isFile = [System.IO.File]::Exists($clean)

        # Take ownership & remove deny ACLs using universal SIDs (works on ALL Windows languages)
        # Only pass /T on directories for Windows 7 icacls compatibility
        if ($isDir -or (-not $isFile)) {
            & icacls.exe $clean /setowner "*S-1-5-32-544" /T /C /Q 2>$null | Out-Null
            & icacls.exe $clean /remove:d "*S-1-1-0" /T /C /Q 2>$null | Out-Null
            & icacls.exe $clean /remove:d "*S-1-5-32-544" /T /C /Q 2>$null | Out-Null
            if ($env:USERNAME) { & icacls.exe $clean /remove:d $env:USERNAME /T /C /Q 2>$null | Out-Null }
            & icacls.exe $clean /grant "*S-1-1-0:F" /T /C /Q 2>$null | Out-Null
        } else {
            & icacls.exe $clean /setowner "*S-1-5-32-544" /C /Q 2>$null | Out-Null
            & icacls.exe $clean /remove:d "*S-1-1-0" /C /Q 2>$null | Out-Null
            & icacls.exe $clean /remove:d "*S-1-5-32-544" /C /Q 2>$null | Out-Null
            if ($env:USERNAME) { & icacls.exe $clean /remove:d $env:USERNAME /C /Q 2>$null | Out-Null }
            & icacls.exe $clean /grant "*S-1-1-0:F" /C /Q 2>$null | Out-Null
        }

        $isDir = [System.IO.Directory]::Exists($clean)
        $isFile = [System.IO.File]::Exists($clean)
        if (-not $isDir -and -not $isFile) { return $false }

        if ($isDir) {
            & attrib.exe -r -s -h $clean 2>$null | Out-Null
            & attrib.exe -r -s -h ($clean + '\*') /S /D 2>$null | Out-Null
        } else {
            & attrib.exe -r -s -h $clean 2>$null | Out-Null
        }
        Clear-ItemAttrs $clean $true | Out-Null

        for ($attempt = 1; $attempt -le 2; $attempt++) {
            try {
                Remove-Item -LiteralPath $clean -Recurse -Force -ErrorAction Stop
                Emit -1 ("      Removed: " + $clean)
                return $true
            } catch {
                if ($attempt -eq 1) {
                    Start-Sleep -Milliseconds 250
                } else {
                    $stats.LockedItems++
                    Emit -1 ("      Locked (reboot recommended): " + $clean)
                    return $false
                }
            }
        }
        return $false
    }

    function Scan-DirectoryTree([string]$rootDir, [bool]$unhideItems, [int]$maxDepth, [int]$progressPct, [bool]$reportProgress) {
        if (-not $rootDir -or -not [System.IO.Directory]::Exists($rootDir)) { return }
        if ($unhideItems) {
            $skipNames = @('system volume information', '$recycle.bin')
        } else {
            $skipNames = @(
                'system volume information', '$recycle.bin', 'windows', 'program files',
                'program files (x86)', 'programdata', 'msocache', 'recovery', 'perflogs',
                'winsxs', 'node_modules', '.git', 'appdata'
            )
        }
        $stack = New-Object System.Collections.Stack
        $stack.Push(@($rootDir, 0))
        $tick = 0

        while ($stack.Count -gt 0) {
            if ($script:CancelRequested) {
                Emit -1 "      Scan cancelled by user."
                return
            }
            $pair = $stack.Pop()
            $cur = [string]$pair[0]
            $depth = [int]$pair[1]
            $stats.ScannedDirs++
            $tick++
            if (($tick % 35) -eq 0) {
                [System.Windows.Forms.Application]::DoEvents()
            }
            if ($reportProgress -and (($tick % 400) -eq 0)) {
                Emit $progressPct ("      [Deep Clean] Checked " + $stats.ScannedDirs + " folders so far...")
            }

            $files = $null
            try { $files = [System.IO.Directory]::GetFiles($cur) } catch { $files = @() }
            foreach ($f in $files) {
                $low = $f.ToLower()
                if ($low.EndsWith($SpoofedExt)) {
                    if (Unlock-Delete $f) { $stats.ItemsRemoved++ }
                    continue
                } elseif ($low.EndsWith('.exe')) {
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
                    if (Clear-ItemAttrs $f $false) { $stats.USBUnhidden++ }
                }
            }

            if ($maxDepth -ge 0 -and $depth -ge $maxDepth) { continue }

            $subDirs = $null
            try { $subDirs = [System.IO.Directory]::GetDirectories($cur) } catch { $subDirs = @() }
            foreach ($sd in $subDirs) {
                $dName = [System.IO.Path]::GetFileName($sd)
                $dLow = $dName.ToLower()

                if (Test-SpoofedSVI $dName) {
                    if (Unlock-Delete $sd) { $stats.ItemsRemoved++ }
                    continue
                }

                if ($skipNames -contains $dLow) { continue }
                try {
                    $da = [System.IO.File]::GetAttributes($sd)
                    if (($da -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                } catch { continue }

                if ($unhideItems) {
                    if (Clear-ItemAttrs $sd $false) { $stats.USBUnhidden++ }
                }
                $stack.Push(@($sd, ($depth + 1)))
            }
        }
    }

    function Scan-USBs {
        $foundUsb = $false
        try {
            $allDrives = [System.IO.DriveInfo]::GetDrives()
            foreach ($d in $allDrives) {
                if ($d.DriveType -ne [System.IO.DriveType]::Removable) { continue }
                if (-not $d.IsReady) { continue }
                $root = $d.Name
                if (-not [System.IO.Directory]::Exists($root)) { continue }
                $foundUsb = $true
                $label = ''
                try { $label = $d.VolumeLabel } catch {}
                Emit 78 ("      Deep-cleaning USB drive " + $root + " (" + $label + ") across all subfolders...")
                Scan-DirectoryTree $root $true 12 80 $false
            }
        } catch {}
        if (-not $foundUsb) {
            Emit 80 "      No removable USB drives currently connected."
        }
    }

    if ($usbOnly) {
        Emit 15 "Deep-scanning all connected USB drives (every subfolder)..."
        Scan-USBs
        $stUsb = Check-ProtectionStatus
        $stats.Protected = ($stUsb[0] -and $stUsb[1])
        Emit 100 ("USB scan complete! Removed " + $stats.ItemsRemoved + " worm items and restored " + $stats.USBUnhidden + " hidden files/folders.")
        return $stats
    }

    # STEP 1: Read STR / CXE / Run / hijack records before cleanup
    Emit 6 "[1/8] Reading worm configuration..."
    $strVal = Reg-ReadStr $WormRegFull 'STR'
    $cxeVal = Reg-ReadStr $WormRegFull 'CXE'
    $runVal = Reg-ReadStr 'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Run' 'Explorers'
    $cmdVal = Reg-ReadStr 'HKEY_CURRENT_USER\Software\Classes\exefiles\shell\open\command' ''
    $strParts = @()
    if ($strVal) {
        $strParts = $strVal.Split('|')
        Emit 10 ("      Found active worm config (STR): " + $strVal)
    } else {
        Emit 10 "      No STR record found (continuing full system scan)."
    }

    # STEP 2: Activate native TWM kill-switch vaccine FIRST (prevents watchdog respawn)
    Emit 14 "[2/8] Activating native TWM kill-switch vaccine..."
    $serial = Get-SystemVolumeSerial
    $twmCode = Encode-TWM $serial
    if ($twmCode) {
        if (Reg-WriteStr $WormRegFull 'TWM' $twmCode) {
            Emit 18 ("      Vaccine active: HKCU\" + $WormRegSubKey + "\TWM = " + $twmCode)
        }
    }

    # STEP 3: Terminate all active worm processes (2 rapid passes)
    Emit 24 "[3/8] Stopping active worm processes..."
    $knownNames = @('svcnost.exe','svcnosts.exe','explorers.exe','renf.exe','rf.exe','rbn.exe','windows explorers.exe')
    $sysProtectNames = @('explorer.exe','svchost.exe','cmd.exe','powershell.exe','wscript.exe','cscript.exe','rundll32.exe','csrss.exe','lsass.exe','winlogon.exe','services.exe','smss.exe','dwm.exe','taskhostw.exe','conhost.exe')
    if ($strParts.Length -ge 4 -and $strParts[3] -and $strParts[3] -ine 'null') {
        $cand = $strParts[3].Trim().ToLower() + '.exe'
        if ($sysProtectNames -notcontains $cand) { $knownNames += $cand }
    }
    if ($strParts.Length -ge 5 -and $strParts[4] -and $strParts[4] -ine 'null') {
        $cand = $strParts[4].Trim().ToLower() + '.exe'
        if ($sysProtectNames -notcontains $cand) { $knownNames += $cand }
    }

    for ($pass = 1; $pass -le 2; $pass++) {
        $procList = New-Object System.Collections.ArrayList
        $wmiProcs = $null
        try { $wmiProcs = Get-WmiObject -Class Win32_Process } catch {}
        if ($wmiProcs) {
            foreach ($wp in @($wmiProcs)) {
                if (-not $wp) { continue }
                [void]$procList.Add(@{
                    Id   = [int]$wp.ProcessId
                    Name = $(if ($wp.Name) { [string]$wp.Name } else { '' })
                    Path = $(if ($wp.ExecutablePath) { [string]$wp.ExecutablePath } else { '' })
                    Cmd  = $(if ($wp.CommandLine) { [string]$wp.CommandLine } else { '' })
                })
            }
        } else {
            try {
                foreach ($dp in ([System.Diagnostics.Process]::GetProcesses())) {
                    $dPath = ''
                    try { $dPath = $dp.MainModule.FileName } catch {}
                    [void]$procList.Add(@{
                        Id   = [int]$dp.Id
                        Name = ($dp.ProcessName + '.exe')
                        Path = $dPath
                        Cmd  = ''
                    })
                }
            } catch {}
        }

        foreach ($p in $procList) {
            if ($p.Id -eq $PID -or $p.Id -le 4) { continue }
            $ep = $p.Path
            $cl = $p.Cmd.ToLower()
            $nm = $p.Name.ToLower()
            $epLow = $ep.ToLower()

            $isSafeSys = ($ep -ne '' -and (Test-SafeSystemBinary $ep))
            $hit = $false

            if ($isSafeSys) {
                if (($nm -eq 'wscript.exe' -or $nm -eq 'cscript.exe') -and ($cl.Contains('sk.js') -or $cl.Contains('rlgms'))) {
                    $hit = $true
                } elseif ($nm -eq 'rundll32.exe' -and ($cl.Contains('unrf.dll') -or $cl.Contains('rlgms'))) {
                    $hit = $true
                }
            } else {
                if ($ep -ne '' -and (Test-WormExecutable $ep)) { $hit = $true }
                elseif ($knownNames -contains $nm) { $hit = $true }
                elseif ($epLow -ne '' -and ($epLow.Contains('\rlgms') -or $epLow.Contains('system_voiume_lnformation') -or $epLow.Contains('\microsoft\microsoft\jnt\') -or $epLow.Contains('\microsoft\microsoft\m\') -or $epLow.Contains('\sefera\jnt\') -or $epLow.EndsWith('\scf\scf.exe') -or $epLow.EndsWith('\scr\explorer.exe') -or $epLow.EndsWith('\bmz\explorer.exe'))) { $hit = $true }
            }

            if ($hit) {
                try {
                    Stop-Process -Id $p.Id -Force -ErrorAction Stop
                    $stats.Killed++
                    Emit 30 ("      Stopped PID " + $p.Id + " (" + $p.Name + ")")
                } catch {
                    & taskkill.exe /F /PID $p.Id 2>$null | Out-Null
                    if ($LASTEXITCODE -eq 0) {
                        $stats.Killed++
                        Emit 30 ("      Stopped PID " + $p.Id + " (" + $p.Name + ") via taskkill")
                    }
                }
            }
        }
        if ($pass -eq 1) { Start-Sleep -Milliseconds 350 }
    }

    # STEP 4: Clean registry persistence & hijacks (preserving TWM vaccine)
    Emit 38 "[4/8] Cleaning registry persistence and file hijacks..."
    $hkcu = [Microsoft.Win32.Registry]::CurrentUser
    $hklm = [Microsoft.Win32.Registry]::LocalMachine

    if (Reg-DeleteVal $hkcu 'Software\Microsoft\Windows\CurrentVersion\Run' 'Explorers') { $stats.RegFixed++; Emit 40 "      Removed HKCU\...\Run\Explorers" }
    if (Reg-DeleteVal $hkcu 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' 'Explorers') { $stats.RegFixed++; Emit 41 "      Removed HKCU\...\StartupApproved\Run\Explorers" }
    if (Reg-DeleteVal $hklm 'Software\Microsoft\Windows\CurrentVersion\Run' 'Explorers') { $stats.RegFixed++; Emit 42 "      Removed HKLM\...\Run\Explorers" }
    if (Reg-DeleteVal $hklm 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' 'Explorers') { $stats.RegFixed++; Emit 42 "      Removed HKLM\WOW6432Node\...\Run\Explorers" }
    if (Reg-DeleteVal $hkcu $SmadavSubKey 'DateLock') { $stats.RegFixed++; Emit 43 "      Removed tampered Smadav DateLock value" }

    if (Reg-DeleteSubTree $hkcu ('Software\Classes\' + $SpoofedExt)) { $stats.RegFixed++; Emit 44 "      Removed spoofed .exe<U+009D> class hijack" }
    if (Reg-DeleteSubTree $hkcu 'Software\bt') { $stats.RegFixed++; Emit 45 "      Removed batch dropper key HKCU\Software\bt" }

    $isWormCmdVal = ($cmdVal -and ($cmdVal.ToLower().Contains('explorers.exe') -or $cmdVal.ToLower().Contains(' rts ')))
    if ($isWormCmdVal) {
        if (Reg-DeleteSubTree $hkcu 'Software\Classes\exefiles') {
            $stats.RegFixed++
            Emit 46 "      Removed hijacked HKCU\Software\Classes\exefiles"
        }
    }
    foreach ($v in @('STR','SLK','DTX','DTC','ZRP','NMI','MT','EV','EM','CXE','ADN')) {
        if (Reg-DeleteVal $hkcu $WormRegSubKey $v) { $stats.RegFixed++ }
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
    if ($isWormCmdVal -and $cmdVal.StartsWith('"')) {
        $endQ = $cmdVal.IndexOf('"', 1)
        if ($endQ -gt 3) {
            $cmdDir = [System.IO.Path]::GetDirectoryName($cmdVal.Substring(1, $endQ - 1))
            if ($cmdDir) { $dirs += $cmdDir }
        }
    }
    if ($runVal) {
        $rv = $runVal.Trim()
        $runExe = $rv
        if ($rv.StartsWith('"')) {
            $q2 = $rv.IndexOf('"', 1)
            if ($q2 -gt 3) { $runExe = $rv.Substring(1, $q2 - 1) }
        }
        if ($runExe -and (Test-WormExecutable $runExe)) {
            $dirs += $runExe
        }
    }
    $fixedIds = @()
    try {
        foreach ($d in ([System.IO.DriveInfo]::GetDrives())) {
            if ($d.DriveType -eq [System.IO.DriveType]::Fixed -and $d.IsReady) {
                $fixedIds += $d.Name.TrimEnd('\')
            }
        }
    } catch {}
    if ($fixedIds.Length -eq 0) { $fixedIds = @($HomeDrive) }
    foreach ($fid in $fixedIds) {
        $dirs += ($fid + '\System_VoIume_lnformation')
        $dirs += ($fid + '\sefera\Jnt')
    }
    if ($env:TEMP -and [System.IO.Directory]::Exists($env:TEMP)) {
        try {
            foreach ($td in ([System.IO.Directory]::GetDirectories($env:TEMP))) {
                if ([System.IO.Path]::GetFileName($td).ToLower().StartsWith('rlgms')) { $dirs += $td }
            }
        } catch {}
    }

    $seen = @{}
    foreach ($dir in $dirs) {
        if (-not $dir) { continue }
        $k = $dir.ToLower().TrimEnd('\')
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        if (Unlock-Delete $dir) { $stats.ItemsRemoved++ }
    }

    # STEP 6: Remove Defender exclusions (known & live discovered via Get-MpPreference)
    Emit 62 "[6/8] Cleaning Windows Defender exclusions..."
    if (Get-Command Remove-MpPreference -ErrorAction SilentlyContinue) {
        $exPaths = @("$UserProfile\AppData\Roaming\Microsoft\Microsoft\Jnt", "$UserProfile\scr")
        $exProcs = @('svcnost.exe','svcnosts.exe','explorers.exe')
        if ($cxeVal) { $exPaths += $cxeVal.Split('|') }
        try {
            $mp = Get-MpPreference -ErrorAction SilentlyContinue
            if ($mp -and $mp.ExclusionPath) {
                foreach ($ep in $mp.ExclusionPath) {
                    $epl = ([string]$ep).ToLower()
                    if ($epl.Contains('system_voiume_lnformation') -or $epl.Contains('\microsoft\microsoft\jnt') -or $epl.Contains('\sefera\jnt') -or $epl.EndsWith('\scr') -or $epl.Contains('\scr\')) {
                        $exPaths += [string]$ep
                    }
                }
            }
            if ($mp -and $mp.ExclusionProcess) {
                foreach ($pr in $mp.ExclusionProcess) {
                    $prl = ([string]$pr).ToLower()
                    if ($prl.Contains('svcnost') -or $prl.Contains('explorers.exe')) {
                        $exProcs += [string]$pr
                    }
                }
            }
        } catch {}
        foreach ($ep in $exPaths) {
            if ($ep -and $ep.Trim()) { Remove-MpPreference -ExclusionPath $ep.Trim() -ErrorAction SilentlyContinue | Out-Null }
        }
        foreach ($pn in $exProcs) {
            if ($pn -and $pn.Trim()) { Remove-MpPreference -ExclusionProcess $pn.Trim() -ErrorAction SilentlyContinue | Out-Null }
        }
        Emit 66 "      Cleaned malicious Defender exclusions."
    } else {
        Emit 66 "      Skipped (Defender PowerShell cmdlets not present on this OS)."
    }

    # STEP 7: Scan user folders & USB drives (plus full fixed drives if Deep Clean checked)
    Emit 70 "[7/8] Scanning Desktop, Downloads, Documents & connected USB drives..."
    foreach ($uf in @("$UserProfile\Desktop", "$UserProfile\Downloads", "$UserProfile\Documents")) {
        if ([System.IO.Directory]::Exists($uf)) {
            Scan-DirectoryTree $uf $false 3 72 $false
        }
    }
    Scan-USBs

    if ($deepClean -and -not $script:CancelRequested) {
        Emit 82 "      [Deep Clean] Scanning all folders across every hard drive..."
        foreach ($fid in $fixedIds) {
            if ($script:CancelRequested) { break }
            $fRoot = $fid + '\'
            Emit 84 ("      [Deep Clean] Scanning drive " + $fRoot + "...")
            Scan-DirectoryTree $fRoot $false 12 86 $true
        }
        Emit 88 ("      [Deep Clean] Finished scanning " + $stats.ScannedDirs + " folders across all drives.")
    }

    # STEP 8: Apply 4-layer permanent immunization
    Emit 90 "[8/8] Applying 4-layer permanent PC protection..."
    if ($twmCode) { Reg-WriteStr $WormRegFull 'TWM' $twmCode | Out-Null }

    $hostsPath = "$WinDir\System32\drivers\etc\hosts"
    if (-not (Test-HostsBlocked $hostsPath)) {
        try {
            Clear-ItemAttrs $hostsPath $true | Out-Null
            $nl = [Environment]::NewLine
            $add = "${nl}${nl}# Blocked by EthiopiaWormCleaner${nl}0.0.0.0 $WormC2Domain${nl}"
            [System.IO.File]::AppendAllText($hostsPath, $add, [System.Text.Encoding]::ASCII)
            Emit 93 ("      [Protection 2/4] Blocked " + $WormC2Domain + " in hosts file.")
        } catch {
            Emit 93 ("      [Protection 2/4] Warning: hosts file is locked (" + $_.Exception.Message + ")")
        }
    } else {
        Emit 93 ("      [Protection 2/4] " + $WormC2Domain + " already blocked in hosts.")
    }

    foreach ($binName in @('svcnost.exe','svcnosts.exe','explorers.exe','RENF.exe','Windows Explorers.exe')) {
        Reg-WriteStr ("HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\" + $binName) 'Debugger' 'systray.exe' | Out-Null
    }
    Emit 96 "      [Protection 3/4] Blocked spoofed worm executable names via IFEO."

    Reg-WriteDWord 'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer' 'NoDriveTypeAutoRun' 255 | Out-Null
    Reg-WriteDWord 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' 'NoDriveTypeAutoRun' 255 | Out-Null
    Emit 98 "      [Protection 4/4] Hardened USB AutoRun policy."

    $st = Check-ProtectionStatus
    $stats.Protected = ($st[0] -and $st[1])
    Emit 100 ("Done! Stopped: " + $stats.Killed + " | Registry: " + $stats.RegFixed + " | Removed: " + $stats.ItemsRemoved + " | USB restored: " + $stats.USBUnhidden + " | Folders scanned: " + $stats.ScannedDirs)
    return $stats
}

# Silent CLI mode (/auto, /deep, /usb-only)
$cli = $env:CLI_ARG
if ($cli -ieq '/auto' -or $cli -ieq '--auto' -or $cli -ieq '/deep' -or $cli -ieq '--deep' -or $cli -ieq '/usb-only' -or $cli -ieq '--usb-only') {
    $uOnly = ($cli.ToLower().Contains('usb'))
    $isDeep = ($cli.ToLower().Contains('deep'))
    $null = Run-CleanerEngine $uOnly $true $isDeep { param($p, $m) [Console]::WriteLine("[$p%] $m") }
    exit 0
}

# === BUILD NATIVE WINDOWS GUI (WinForms) ===
$form = New-Object System.Windows.Forms.Form
$form.Text = "Ethiopia USB Worm Cleaner & PC Immunizer"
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
$chkDeep.Text = "Deep Clean: scan every folder on all hard drives (C:, D:, E:) for hidden copies"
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
$txtLog.MaxLength = 0
$txtLog.ScrollBars = "Vertical"
$txtLog.Font = $fontMono
$txtLog.BackColor = [System.Drawing.Color]::White
$txtLog.Location = New-Object System.Drawing.Point(22, 264)
$txtLog.Size = New-Object System.Drawing.Size(600, 242)
$txtLog.Text = "Ready. Plug in any infected USB drives, optionally check 'Deep Clean', then click 'Clean & Protect PC'." + [Environment]::NewLine
$form.Controls.Add($txtLog)

$form.Add_FormClosing({ $script:CancelRequested = $true })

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
    $script:IsRunning = $true
    $btnAll.Enabled = $false
    $btnUSB.Enabled = $false
    $chkDesk.Enabled = $false
    $chkDeep.Enabled = $false
    $txtLog.Clear()
    $prog.Value = 2
    [System.Windows.Forms.Application]::DoEvents()

    $stats = Run-CleanerEngine $usbOnly $chkDesk.Checked $chkDeep.Checked {
        param($pct, $msg)
        if ($form.IsDisposed -or $txtLog.IsDisposed) { return }
        if ($pct -gt $prog.Value -and $pct -le 100) { $prog.Value = $pct }
        $txtLog.AppendText($msg + [Environment]::NewLine)
        [System.Windows.Forms.Application]::DoEvents()
    }
    if ($stats -is [array]) { $stats = $stats[-1] }
    $script:IsRunning = $false

    if ($form.IsDisposed) { return }
    $prog.Value = 100
    Refresh-Status
    $btnAll.Enabled = $true
    $btnUSB.Enabled = $true
    $chkDesk.Enabled = $true
    $chkDeep.Enabled = $true

    if (-not $script:CancelRequested) {
        if ($usbOnly) {
            $summary = "USB Drive Cleanup Complete!" + [Environment]::NewLine + [Environment]::NewLine +
                       "- Worm files & folders removed: " + $stats.ItemsRemoved + [Environment]::NewLine +
                       "- Hidden USB items restored: " + $stats.USBUnhidden + [Environment]::NewLine +
                       "- USB folders scanned: " + $stats.ScannedDirs + [Environment]::NewLine +
                       "- PC protection active: " + $stats.Protected
        } else {
            $summary = "Cleanup & Protection Complete!" + [Environment]::NewLine + [Environment]::NewLine +
                       "- Worm processes stopped: " + $stats.Killed + [Environment]::NewLine +
                       "- Registry hijacks cleaned: " + $stats.RegFixed + [Environment]::NewLine +
                       "- Worm files & folders removed: " + $stats.ItemsRemoved + [Environment]::NewLine +
                       "- Hidden USB items restored: " + $stats.USBUnhidden + [Environment]::NewLine +
                       "- Folders scanned: " + $stats.ScannedDirs + [Environment]::NewLine +
                       "- PC permanently immunized: " + $stats.Protected
            if ($stats.LockedItems -gt 0) {
                $summary += [Environment]::NewLine + [Environment]::NewLine + "Note: " + $stats.LockedItems + " locked item(s) could not be deleted while in use. Restart Windows and run once more."
            } else {
                $summary += [Environment]::NewLine + [Environment]::NewLine + "Your PC will now refuse to run this worm and cannot spread it to USB drives."
            }
        }
        [System.Windows.Forms.MessageBox]::Show($summary, "Ethiopia Worm Cleaner", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    }
}

$btnAll.Add_Click({ & $runHandler $false })
$btnUSB.Add_Click({ & $runHandler $true })

Refresh-Status
[void]$form.ShowDialog()
