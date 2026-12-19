@echo off
title Ethiopia USB Worm Cleaner

set "SELF_BAT=%~f0"
set "CLI_ARG=%~1"
set "SYS32=%SystemRoot%\System32"
if defined PROCESSOR_ARCHITEW6432 set "SYS32=%SystemRoot%\Sysnative"
set "PS_EXE=%SYS32%\WindowsPowerShell\v1.0\powershell.exe"

:: Auto-elevate to Administrator if not already elevated (fltmc works even if Server service is stopped)
"%SYS32%\fltmc.exe" >nul 2>&1
if not %errorlevel%==0 (
    "%SYS32%\net.exe" session >nul 2>&1
)
if not %errorlevel%==0 (
    if "%~1"=="" (
        "%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$q=[char]34; Start-Process -FilePath ($env:SystemRoot + '\System32\cmd.exe') -ArgumentList ('/c ' + $q + $q + $env:SELF_BAT + $q + $q) -Verb RunAs -WindowStyle Hidden"
    ) else (
        "%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$q=[char]34; Start-Process -FilePath ($env:SystemRoot + '\System32\cmd.exe') -ArgumentList ('/c ' + $q + $q + $env:SELF_BAT + $q + ' ' + $q + $env:CLI_ARG + $q + $q) -Verb RunAs -Wait"
    )
    exit /b
)

:: Launch native Windows GUI (WinForms, STA mode - compatible with Windows 7/8/8.1/10/11, 32-bit & 64-bit)
if "%~1"=="" (
    "%PS_EXE%" -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$c = [System.IO.File]::ReadAllLines($env:SELF_BAT); $idx = [Array]::IndexOf($c, '###PS_START###'); if ($idx -ge 0) { $code = ($c[($idx+1)..($c.Length-1)] -join [Environment]::NewLine); Invoke-Expression $code }"
) else (
    "%PS_EXE%" -STA -NoProfile -ExecutionPolicy Bypass -Command "$c = [System.IO.File]::ReadAllLines($env:SELF_BAT); $idx = [Array]::IndexOf($c, '###PS_START###'); if ($idx -ge 0) { $code = ($c[($idx+1)..($c.Length-1)] -join [Environment]::NewLine); Invoke-Expression $code }"
)
exit /b

###PS_START###
$ErrorActionPreference = 'SilentlyContinue'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$OrdIC         = [System.StringComparison]::OrdinalIgnoreCase
$WormCopyright = '3F89C700331F900C'
$WormC2Domain  = 'clear-march.firebaseapp.com'
$WormRegSubKey = 'Software\Microsoft\Microsoft'
$WormRegFull   = 'HKEY_CURRENT_USER\' + $WormRegSubKey
$SpoofedExt    = '.exe' + [char]0x009D
$SmadavSubKey  = 'Software\SMAD' + [char]0x0394 + 'V'
$WinDir        = $env:WINDIR
if (-not $WinDir) { $WinDir = 'C:\Windows' }
$WinDir        = $WinDir.Trim().TrimEnd('\')
$Sys32Dir      = "$WinDir\System32"
$IcaclsExe     = "$Sys32Dir\icacls.exe"
$AttribExe     = "$Sys32Dir\attrib.exe"
$TaskkillExe   = "$Sys32Dir\taskkill.exe"
$RegExe        = "$Sys32Dir\reg.exe"
$IpconfigExe   = "$Sys32Dir\ipconfig.exe"
$CmdExe        = "$Sys32Dir\cmd.exe"
$SystrayExe    = "$Sys32Dir\systray.exe"
$HomeDrive     = $env:HOMEDRIVE
if (-not $HomeDrive) { $HomeDrive = 'C:' }
$HomeDrive     = $HomeDrive.Trim().TrimEnd('\')
$UserProfile   = $env:USERPROFILE
$script:CancelRequested  = $false
$script:IsRunning        = $false
$script:CloseAfterCancel = $false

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
        $volOut = (& $CmdExe /c ("vol " + $HomeDrive) 2>$null) -join ' '
        if ($volOut -match '([0-9A-Fa-f]{4})-([0-9A-Fa-f]{4})') {
            $hex = $Matches[1] + $Matches[2]
            return [string]([Convert]::ToUInt32($hex, 16))
        }
    } catch {}
    return ''
}

function Get-AllUserProfiles {
    $list = New-Object System.Collections.ArrayList
    $seen = @{}
    try {
        $hklm = [Microsoft.Win32.Registry]::LocalMachine
        $pl = $hklm.OpenSubKey('SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList', $false)
        if ($pl -ne $null) {
            foreach ($sid in $pl.GetSubKeyNames()) {
                if (-not $sid -or -not $sid.StartsWith('S-1-5-21-', $OrdIC)) { continue }
                $sk = $pl.OpenSubKey($sid, $false)
                if ($sk -ne $null) {
                    $pp = $sk.GetValue('ProfileImagePath', $null)
                    $sk.Close()
                    if ($pp) {
                        $ppStr = ([string]$pp).Trim().TrimEnd('\')
                        if ($ppStr -and [System.IO.Directory]::Exists($ppStr)) {
                            $k = $ppStr.ToLowerInvariant()
                            if (-not $seen.ContainsKey($k)) {
                                $seen[$k] = $true
                                [void]$list.Add(@{ Sid = $sid; Path = $ppStr })
                            }
                        }
                    }
                }
            }
            $pl.Close()
        }
    } catch {}
    if ($UserProfile -and [System.IO.Directory]::Exists($UserProfile)) {
        $upStr = $UserProfile.Trim().TrimEnd('\')
        $uk = $upStr.ToLowerInvariant()
        if (-not $seen.ContainsKey($uk)) {
            [void]$list.Add(@{ Sid = ''; Path = $upStr })
        }
    }
    return ,$list
}

function Test-SafeSystemBinary([string]$p) {
    if (-not $p) { return $false }
    $low = $p.ToLowerInvariant().Trim()
    $w = $WinDir.ToLowerInvariant()
    $safe = @(
        "$w\explorer.exe",
        "$w\system32\svchost.exe",
        "$w\syswow64\svchost.exe",
        "$w\system32\wscript.exe",
        "$w\syswow64\wscript.exe",
        "$w\system32\cscript.exe",
        "$w\syswow64\cscript.exe",
        "$w\system32\cmd.exe",
        "$w\syswow64\cmd.exe",
        "$w\system32\rundll32.exe",
        "$w\syswow64\rundll32.exe"
    )
    return ($safe -contains $low)
}

function Test-IsSpoofedExeFile([string]$path) {
    if (-not $path -or $path.Length -lt 5) { return $false }
    # Explicit char check + OrdinalIgnoreCase avoids Windows NLS ignoring U+009D
    if ([int][char]$path[$path.Length - 1] -ne 0x009D) { return $false }
    return $path.EndsWith($SpoofedExt, $OrdIC)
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
                       ($vi -and ($vi.FileDescription -eq 'Windows Explorer' -or ($vi.OriginalFilename -and $vi.OriginalFilename.StartsWith('Windows Explorer', $OrdIC))))
        if (-not $isCandidate) { return $false }
        $bytes = [System.IO.File]::ReadAllBytes($path)
        if ($bytes.Length -lt 256 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { return $false }
        $ascii = [System.Text.Encoding]::ASCII.GetString($bytes)
        if ($ascii.Contains('EthiopiaWormCleanerWnd')) { return $false }
        if ($ascii.Contains('ConfusedByAttribute') -and (
            $ascii.Contains('JUfnSfprcyQhwglNpVyDAXMwWSFX') -or
            $ascii.Contains('BEAMjQBEmhtZbAyTGCdAypYAaMsJ') -or
            $ascii.Contains(':gxO*CM@1yysQ{z1QX&8(J>N$')
        )) {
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
        $txt = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n).ToLowerInvariant()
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
    if (-not $name) { return $false }
    if ([string]::Equals($name, 'System Volume Information', $OrdIC)) { return $false }
    $low = $name.ToLowerInvariant().Trim()
    return ($low.StartsWith('system_voiume_lnformation', $OrdIC) -or $low -eq 'system_volume_information')
}

function Test-KnownWormDirPath([string]$dirPath) {
    if (-not $dirPath) { return $false }
    $low = $dirPath.ToLowerInvariant().TrimEnd('\')
    return (
        $low.Contains('\microsoft\microsoft\jnt') -or
        $low.Contains('\microsoft\microsoft\m') -or
        $low.Contains('\sefera\jnt') -or
        $low.Contains('system_voiume_lnformation') -or
        $low.EndsWith('\scr', $OrdIC) -or $low.Contains('\scr\') -or
        $low.EndsWith('\scf', $OrdIC) -or $low.Contains('\scf\') -or
        $low.Contains('\rlgms')
    )
}

function Clear-ItemAttrs([string]$path, [bool]$forceReadOnly) {
    try {
        $attrs = [System.IO.File]::GetAttributes($path)
        $hsMask = [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System
        $hasHS = (($attrs -band $hsMask) -ne 0)
        if (-not $forceReadOnly -and -not $hasHS) { return $false }
        $mask = $hsMask -bor [System.IO.FileAttributes]::ReadOnly
        if (($attrs -band $mask) -ne 0) {
            $newAttr = $attrs -band (-bnot $mask)
            if ($newAttr -eq 0) { $newAttr = [System.IO.FileAttributes]::Normal }
            [System.IO.File]::SetAttributes($path, $newAttr)
            return $true
        }
    } catch {}
    return $false
}

function Get-HostsBlockState([string]$hostsPath) {
    $v4 = $false
    $v6 = $false
    if (-not [System.IO.File]::Exists($hostsPath)) { return @($false, $false) }
    try {
        foreach ($line in ([System.IO.File]::ReadAllLines($hostsPath))) {
            $t = $line.Trim()
            if ($t -eq '' -or $t.StartsWith('#', $OrdIC)) { continue }
            $low = $t.ToLowerInvariant()
            if ($low.Contains($WormC2Domain)) {
                if ($low.StartsWith('::', $OrdIC)) { $v6 = $true }
                else { $v4 = $true }
            }
        }
    } catch {}
    return @($v4, $v6)
}

function Check-ProtectionStatus {
    $serial = Get-SystemVolumeSerial
    $expected = Encode-TWM $serial
    $curTWM = Reg-ReadStr $WormRegFull 'TWM'
    $twmOk = ($expected -ne '' -and $curTWM -eq $expected)

    $hostsPath = "$Sys32Dir\drivers\etc\hosts"
    $hs = Get-HostsBlockState $hostsPath
    $hostsOk = ($hs[0] -and $hs[1])

    $ifeoVal = Reg-ReadStr 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\svcnost.exe' 'Debugger'
    $ifeoOk = ($ifeoVal -ne '')
    return @($twmOk, $hostsOk, $ifeoOk)
}

function Run-CleanerEngine([bool]$usbOnly, [bool]$removeDesktopEth, [bool]$deepClean, [scriptblock]$logCb) {
    $script:CancelRequested = $false
    $stats = @{
        Killed = 0; RegFixed = 0; ItemsRemoved = 0; USBUnhidden = 0; ScannedDirs = 0; LockedItems = 0; Protected = $false; UsersProtected = 0
    }
    $allProfiles = Get-AllUserProfiles

    function Emit([int]$pct, [string]$msg) {
        if ($logCb) { & $logCb $pct $msg }
    }

    function Test-IsProtectedPath([string]$clean) {
        if (-not $clean -or $clean.Length -le 3) { return $true }
        $cLow = $clean.ToLowerInvariant().TrimEnd('\')
        $wLow = $WinDir.ToLowerInvariant()
        if ($cLow -eq $wLow -or $cLow.StartsWith(($wLow + '\'), $OrdIC)) { return $true }
        $sysRoots = @(
            "$HomeDrive\users",
            $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData
        )
        foreach ($sr in $sysRoots) {
            if ($sr -and $cLow -eq $sr.ToLowerInvariant().TrimEnd('\')) { return $true }
        }
        foreach ($up in $allProfiles) {
            $p = $up.Path.ToLowerInvariant().TrimEnd('\')
            $userRoots = @(
                $p, "$p\desktop", "$p\documents", "$p\downloads",
                "$p\onedrive", "$p\onedrive\desktop", "$p\onedrive\documents",
                "$p\appdata", "$p\appdata\roaming", "$p\appdata\local",
                "$p\appdata\roaming\microsoft", "$p\appdata\roaming\microsoft\microsoft",
                "$p\appdata\roaming\microsoft\windows\start menu\programs\startup"
            )
            if ($userRoots -contains $cLow) { return $true }
        }
        try {
            $dkp = [Environment]::GetFolderPath('Desktop')
            $mkp = [Environment]::GetFolderPath('MyDocuments')
            if ($dkp -and $cLow -eq $dkp.ToLowerInvariant().TrimEnd('\')) { return $true }
            if ($mkp -and $cLow -eq $mkp.ToLowerInvariant().TrimEnd('\')) { return $true }
        } catch {}
        return $false
    }

    function Unlock-PathACL([string]$clean) {
        if (-not $clean -or (Test-IsProtectedPath $clean)) { return $false }
        # Step A: Unlock target object ITSELF first (NO /T yet so parent becomes traversable and files never trigger Win7 /T search)
        & $IcaclsExe $clean /setowner "*S-1-5-32-544" /C /Q /L 2>$null | Out-Null
        & $IcaclsExe $clean /remove:d "*S-1-1-0" /C /Q /L 2>$null | Out-Null
        & $IcaclsExe $clean /remove:d "*S-1-5-32-544" /C /Q /L 2>$null | Out-Null
        & $IcaclsExe $clean /remove:d "*S-1-5-11" /C /Q /L 2>$null | Out-Null
        if ($env:USERNAME) { & $IcaclsExe $clean /remove:d $env:USERNAME /C /Q /L 2>$null | Out-Null }
        & $IcaclsExe $clean /grant "*S-1-5-32-544:F" /C /Q /L 2>$null | Out-Null
        & $IcaclsExe $clean /grant "*S-1-1-0:F" /C /Q /L 2>$null | Out-Null

        $isDir = [System.IO.Directory]::Exists($clean)
        $isFile = [System.IO.File]::Exists($clean)
        if (-not $isDir -and -not $isFile) { return $false }

        if ($isDir) {
            $isReparse = $false
            try {
                $da = [System.IO.File]::GetAttributes($clean)
                $isReparse = (($da -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
            } catch {}
            if (-not $isReparse) {
                # Step B: Now that parent is unlocked and confirmed NOT a junction, recursively unlock children with /L
                & $IcaclsExe $clean /setowner "*S-1-5-32-544" /T /C /Q /L 2>$null | Out-Null
                & $IcaclsExe $clean /remove:d "*S-1-1-0" /T /C /Q /L 2>$null | Out-Null
                & $IcaclsExe $clean /remove:d "*S-1-5-32-544" /T /C /Q /L 2>$null | Out-Null
                if ($env:USERNAME) { & $IcaclsExe $clean /remove:d $env:USERNAME /T /C /Q /L 2>$null | Out-Null }
                & $IcaclsExe $clean /grant "*S-1-1-0:(OI)(CI)F" /T /C /Q /L 2>$null | Out-Null
            }
        }
        return $true
    }

    function Unlock-Delete([string]$path) {
        if (-not $path) { return $false }
        $clean = $path.Trim().TrimEnd('\')
        if (Test-IsProtectedPath $clean) { return $false }

        if (-not (Unlock-PathACL $clean)) { return $false }

        $isDir = [System.IO.Directory]::Exists($clean)
        $isFile = [System.IO.File]::Exists($clean)
        if (-not $isDir -and -not $isFile) { return $false }

        if ($isDir) {
            $isReparse = $false
            try {
                $da = [System.IO.File]::GetAttributes($clean)
                $isReparse = (($da -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
            } catch {}
            if ($isReparse) {
                # Never recurse into a junction/reparse point target; remove only the link itself
                try {
                    [System.IO.Directory]::Delete($clean, $false)
                    Emit -1 ("      Removed junction: " + $clean)
                    return $true
                } catch {
                    $stats.LockedItems++
                    Emit -1 ("      Locked junction: " + $clean)
                    return $false
                }
            }
            & $AttribExe -r -s -h $clean 2>$null | Out-Null
            & $AttribExe -r -s -h ($clean + '\*') /S /D 2>$null | Out-Null
        } else {
            & $AttribExe -r -s -h $clean 2>$null | Out-Null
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
            $skipNames = @('system volume information', '$recycle.bin', '.spotlight-v100', '.trashes', '.fseventsd')
        } else {
            $skipNames = @(
                'system volume information', '$recycle.bin', 'windows', 'program files',
                'program files (x86)', 'programdata', 'msocache', 'recovery', 'perflogs',
                'winsxs', 'node_modules', '.git', 'appdata'
            )
        }
        $benignHiddenFiles = @('desktop.ini', 'thumbs.db', '.ds_store', 'autorun.inf')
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
                if (Test-IsSpoofedExeFile $f) {
                    if (Unlock-Delete $f) { $stats.ItemsRemoved++ }
                    continue
                } elseif ($f.EndsWith('.exe', $OrdIC)) {
                    if (Test-WormExecutable $f) {
                        if (Unlock-Delete $f) { $stats.ItemsRemoved++ }
                        continue
                    }
                } elseif ($f.EndsWith('.bat', $OrdIC)) {
                    if (Test-WormBatch $f) {
                        if (Unlock-Delete $f) { $stats.ItemsRemoved++ }
                        continue
                    }
                }
                if ($unhideItems) {
                    $fNameLow = [System.IO.Path]::GetFileName($f).ToLowerInvariant()
                    if ($benignHiddenFiles -notcontains $fNameLow -and -not $fNameLow.StartsWith('._', $OrdIC)) {
                        if (Clear-ItemAttrs $f $false) { $stats.USBUnhidden++ }
                    }
                }
            }

            if ($maxDepth -ge 0 -and $depth -ge $maxDepth) { continue }

            $subDirs = $null
            try { $subDirs = [System.IO.Directory]::GetDirectories($cur) } catch { $subDirs = @() }
            foreach ($sd in $subDirs) {
                $dName = [System.IO.Path]::GetFileName($sd)
                $dLow = $dName.ToLowerInvariant()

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
                    if (-not $dLow.StartsWith('.', $OrdIC)) {
                        if (Clear-ItemAttrs $sd $false) { $stats.USBUnhidden++ }
                    }
                }
                $stack.Push(@($sd, ($depth + 1)))
            }
        }
    }

    function Get-USBDriveRoots {
        $roots = New-Object System.Collections.ArrayList
        $seen = @{}
        $osRoot = ($HomeDrive + '\').ToLowerInvariant()

        # 1. All standard Removable drives (flash drives, SD cards)
        try {
            foreach ($d in ([System.IO.DriveInfo]::GetDrives())) {
                if ($d.DriveType -eq [System.IO.DriveType]::Removable -and $d.IsReady) {
                    $rk = $d.Name.ToLowerInvariant()
                    if ($rk -ne $osRoot -and -not $seen.ContainsKey($rk)) {
                        $seen[$rk] = $true
                        $lbl = ''
                        try { $lbl = $d.VolumeLabel } catch {}
                        [void]$roots.Add(@{ Root = $d.Name; Label = $lbl })
                    }
                }
            }
        } catch {}

        # 2. External USB hard drives & fixed-type USB flash drives via WMI USB bus
        try {
            $usbDisks = Get-WmiObject -Class Win32_DiskDrive -Filter "InterfaceType='USB'"
            if ($usbDisks) {
                foreach ($disk in @($usbDisks)) {
                    if (-not $disk -or -not $disk.DeviceID) { continue }
                    $devEsc = $disk.DeviceID.Replace('\', '\\')
                    $parts = Get-WmiObject -Query ("ASSOCIATORS OF {Win32_DiskDrive.DeviceID='" + $devEsc + "'} WHERE AssocClass=Win32_DiskDriveToDiskPartition")
                    if (-not $parts) { continue }
                    foreach ($pt in @($parts)) {
                        if (-not $pt -or -not $pt.DeviceID) { continue }
                        $lds = Get-WmiObject -Query ("ASSOCIATORS OF {Win32_DiskPartition.DeviceID='" + $pt.DeviceID + "'} WHERE AssocClass=Win32_LogicalDiskToPartition")
                        if (-not $lds) { continue }
                        foreach ($ld in @($lds)) {
                            if (-not $ld -or -not $ld.DeviceID) { continue }
                            $r = $ld.DeviceID.TrimEnd('\') + '\'
                            $rk = $r.ToLowerInvariant()
                            if ($rk -ne $osRoot -and -not $seen.ContainsKey($rk) -and [System.IO.Directory]::Exists($r)) {
                                $seen[$rk] = $true
                                $lbl = ''
                                if ($ld.VolumeName) { $lbl = [string]$ld.VolumeName }
                                [void]$roots.Add(@{ Root = $r; Label = $lbl })
                            }
                        }
                    }
                }
            }
        } catch {}
        return ,$roots
    }

    function Scan-USBs {
        $usbList = Get-USBDriveRoots
        if (-not $usbList -or $usbList.Count -eq 0) {
            Emit 80 "      No USB flash or external USB drives currently connected."
            return
        }
        foreach ($u in $usbList) {
            if ($script:CancelRequested) { break }
            Emit 78 ("      Deep-cleaning USB drive " + $u.Root + " (" + $u.Label + ") across all subfolders...")
            Scan-DirectoryTree $u.Root $true 12 80 $false
        }
    }

    function Extract-ExeFromRegCmd([string]$rawCmd) {
        if (-not $rawCmd) { return '' }
        $t = $rawCmd.Trim()
        if ($t.StartsWith('"', $OrdIC)) {
            $q2 = $t.IndexOf('"', 1)
            if ($q2 -gt 3) { return $t.Substring(1, $q2 - 1) }
        }
        $exeIdx = $t.IndexOf('.exe', $OrdIC)
        if ($exeIdx -gt 0) { return $t.Substring(0, $exeIdx + 4) }
        return $t
    }

    function Clean-SingleUserHive([Microsoft.Win32.RegistryKey]$rootHive, [string]$prefixSub, [string]$fullPrefix, [string]$twmCode, [bool]$isClassesOnly) {
        $p = ''
        if ($prefixSub) { $p = $prefixSub + '\' }

        if ($isClassesOnly) {
            if (Reg-DeleteSubTree $rootHive ($p + $SpoofedExt)) { $stats.RegFixed++ }
            $cv = Reg-ReadStr ($fullPrefix + '\exefiles\shell\open\command') ''
            if ($cv) {
                $cvLow = $cv.ToLowerInvariant()
                if ($cvLow.Contains('explorers.exe') -or $cvLow.Contains(' rts ')) {
                    if (Reg-DeleteSubTree $rootHive ($p + 'exefiles')) { $stats.RegFixed++ }
                }
            }
            return
        }

        if (Reg-DeleteVal $rootHive ($p + 'Software\Microsoft\Windows\CurrentVersion\Run') 'Explorers') { $stats.RegFixed++ }
        if (Reg-DeleteVal $rootHive ($p + 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run') 'Explorers') { $stats.RegFixed++ }
        if (Reg-DeleteVal $rootHive ($p + $SmadavSubKey) 'DateLock') { $stats.RegFixed++ }
        if (Reg-DeleteSubTree $rootHive ($p + 'Software\Classes\' + $SpoofedExt)) { $stats.RegFixed++ }
        if (Reg-DeleteSubTree $rootHive ($p + 'Software\bt')) { $stats.RegFixed++ }

        $cv2 = Reg-ReadStr ($fullPrefix + '\Software\Classes\exefiles\shell\open\command') ''
        if ($cv2) {
            $cv2Low = $cv2.ToLowerInvariant()
            if ($cv2Low.Contains('explorers.exe') -or $cv2Low.Contains(' rts ')) {
                if (Reg-DeleteSubTree $rootHive ($p + 'Software\Classes\exefiles')) { $stats.RegFixed++ }
            }
        }

        foreach ($v in @('STR','SLK','DTX','DTC','ZRP','NMI','MT','EV','EM','CXE','ADN')) {
            if (Reg-DeleteVal $rootHive ($p + $WormRegSubKey) $v) { $stats.RegFixed++ }
        }
        if ($twmCode) {
            if (Reg-WriteStr ($fullPrefix + '\' + $WormRegSubKey) 'TWM' $twmCode) { $stats.UsersProtected++ }
        }
        Reg-WriteDWord ($fullPrefix + '\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer') 'NoDriveTypeAutoRun' 255 | Out-Null
    }

    function Kill-WormProcesses([string[]]$knownNames) {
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
            $cl = $p.Cmd.ToLowerInvariant()
            $nm = $p.Name.ToLowerInvariant()
            $epLow = $ep.ToLowerInvariant()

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
                elseif ($epLow -ne '' -and (
                    $epLow.Contains('\rlgms') -or
                    $epLow.Contains('system_voiume_lnformation') -or
                    $epLow.Contains('\microsoft\microsoft\jnt\') -or
                    $epLow.Contains('\microsoft\microsoft\m\') -or
                    $epLow.Contains('\sefera\jnt\') -or
                    $epLow.EndsWith('\scf\scf.exe', $OrdIC) -or
                    ($epLow.EndsWith('\explorer.exe', $OrdIC) -and ($epLow.Contains('\scr\') -or $epLow.Contains('\bmz\')))
                )) { $hit = $true }
            }

            if ($hit) {
                try {
                    Stop-Process -Id $p.Id -Force -ErrorAction Stop
                    $stats.Killed++
                    Emit 30 ("      Stopped PID " + $p.Id + " (" + $p.Name + ")")
                } catch {
                    & $TaskkillExe /F /PID $p.Id 2>$null | Out-Null
                    if ($LASTEXITCODE -eq 0) {
                        $stats.Killed++
                        Emit 30 ("      Stopped PID " + $p.Id + " (" + $p.Name + ") via taskkill")
                    }
                }
            }
        }
    }

    if ($usbOnly) {
        Emit 15 "Deep-scanning all connected USB flash & external USB drives..."
        Scan-USBs
        $stUsb = Check-ProtectionStatus
        $stats.Protected = ($stUsb[0] -and $stUsb[1])
        Emit 100 ("USB scan complete! Removed " + $stats.ItemsRemoved + " worm items and restored " + $stats.USBUnhidden + " hidden files/folders.")
        return $stats
    }

    # STEP 1: Read STR / CXE / Run / hijack records from HKCU and all loaded user hives
    Emit 6 "[1/8] Reading worm configuration across all user profiles..."
    $strRecords = New-Object System.Collections.ArrayList
    $cxeRecords = New-Object System.Collections.ArrayList
    $runRecords = New-Object System.Collections.ArrayList
    $cmdRecords = New-Object System.Collections.ArrayList

    $hiveRootsToRead = @('HKEY_CURRENT_USER')
    $hku = [Microsoft.Win32.Registry]::Users
    try {
        foreach ($sid in $hku.GetSubKeyNames()) {
            if ($sid.StartsWith('S-1-5-21-', $OrdIC) -and -not $sid.EndsWith('_Classes', $OrdIC)) {
                $hiveRootsToRead += ('HKEY_USERS\' + $sid)
            }
        }
    } catch {}

    foreach ($hr in $hiveRootsToRead) {
        $sv = Reg-ReadStr ($hr + '\' + $WormRegSubKey) 'STR'
        if ($sv) { [void]$strRecords.Add($sv) }
        $cv = Reg-ReadStr ($hr + '\' + $WormRegSubKey) 'CXE'
        if ($cv) { [void]$cxeRecords.Add($cv) }
        $rv = Reg-ReadStr ($hr + '\Software\Microsoft\Windows\CurrentVersion\Run') 'Explorers'
        if ($rv) { [void]$runRecords.Add($rv) }
        $ec = Reg-ReadStr ($hr + '\Software\Classes\exefiles\shell\open\command') ''
        if ($ec) { [void]$cmdRecords.Add($ec) }
    }
    try {
        foreach ($sid in $hku.GetSubKeyNames()) {
            if ($sid.StartsWith('S-1-5-21-', $OrdIC) -and $sid.EndsWith('_Classes', $OrdIC)) {
                $ec2 = Reg-ReadStr ('HKEY_USERS\' + $sid + '\exefiles\shell\open\command') ''
                if ($ec2) { [void]$cmdRecords.Add($ec2) }
            }
        }
    } catch {}

    if ($strRecords.Count -gt 0) {
        Emit 10 ("      Found " + $strRecords.Count + " active worm config record(s).")
    } else {
        Emit 10 "      No STR record found (continuing full system scan)."
    }
    if ($script:CancelRequested) { return $stats }

    # STEP 2: Activate native TWM kill-switch vaccine FIRST for HKCU + all loaded user hives
    Emit 14 "[2/8] Activating native TWM kill-switch vaccine..."
    $serial = Get-SystemVolumeSerial
    $twmCode = Encode-TWM $serial
    if ($twmCode) {
        foreach ($hr in $hiveRootsToRead) {
            Reg-WriteStr ($hr + '\' + $WormRegSubKey) 'TWM' $twmCode | Out-Null
        }
        Emit 18 ("      Vaccine active across loaded profiles: TWM = " + $twmCode)
    }
    if ($script:CancelRequested) { return $stats }

    # STEP 3: Terminate all active worm processes (2 rapid passes)
    Emit 24 "[3/8] Stopping active worm processes..."
    $knownNames = @('svcnost.exe','svcnosts.exe','explorers.exe','renf.exe','rf.exe','rbn.exe','windows explorers.exe')
    $sysProtectNames = @('explorer.exe','svchost.exe','cmd.exe','powershell.exe','wscript.exe','cscript.exe','rundll32.exe','csrss.exe','lsass.exe','winlogon.exe','services.exe','smss.exe','dwm.exe','taskhostw.exe','conhost.exe')
    $dynProcNames = @()
    foreach ($sv in $strRecords) {
        $parts = $sv.Split('|')
        foreach ($idxP in @(3, 4)) {
            if ($parts.Length -gt $idxP -and $parts[$idxP] -and -not [string]::Equals($parts[$idxP].Trim(), 'null', $OrdIC)) {
                $cand = $parts[$idxP].Trim().ToLowerInvariant()
                if (-not $cand.EndsWith('.exe', $OrdIC)) { $cand = $cand + '.exe' }
                if ($sysProtectNames -notcontains $cand -and $knownNames -notcontains $cand) {
                    $knownNames += $cand
                    $dynProcNames += $cand
                }
            }
        }
    }
    Kill-WormProcesses $knownNames
    Start-Sleep -Milliseconds 350
    Kill-WormProcesses $knownNames
    if ($script:CancelRequested) { return $stats }

    # STEP 4: Clean registry persistence & hijacks + vaccinate ALL user profiles (loaded & unloaded)
    Emit 38 "[4/8] Cleaning registry persistence across all Windows accounts..."
    $hkcu = [Microsoft.Win32.Registry]::CurrentUser
    $hklm = [Microsoft.Win32.Registry]::LocalMachine

    if (Reg-DeleteVal $hklm 'Software\Microsoft\Windows\CurrentVersion\Run' 'Explorers') { $stats.RegFixed++; Emit 40 "      Removed HKLM\...\Run\Explorers" }
    if (Reg-DeleteVal $hklm 'Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' 'Explorers') { $stats.RegFixed++; Emit 40 "      Removed HKLM\WOW6432Node\...\Run\Explorers" }

    # Clean & vaccinate current user hive
    Clean-SingleUserHive $hkcu '' 'HKEY_CURRENT_USER' $twmCode $false

    # Clean & vaccinate every real user profile (handles Standard-User UAC & multi-user PCs!)
    $loadedSids = @{}
    try {
        foreach ($s in $hku.GetSubKeyNames()) { $loadedSids[$s.ToLowerInvariant()] = $true }
    } catch {}

    foreach ($up in $allProfiles) {
        if ($script:CancelRequested) { break }
        $sid = $up.Sid
        if (-not $sid) { continue }
        $sidLow = $sid.ToLowerInvariant()
        if ($loadedSids.ContainsKey($sidLow)) {
            Clean-SingleUserHive $hku $sid ('HKEY_USERS\' + $sid) $twmCode $false
            if ($loadedSids.ContainsKey($sidLow + '_classes')) {
                Clean-SingleUserHive $hku ($sid + '_Classes') ('HKEY_USERS\' + $sid + '_Classes') '' $true
            }
        } else {
            # Temporarily load unloaded user's NTUSER.DAT & UsrClass.dat to clean and vaccinate
            $ntuser = $up.Path + '\NTUSER.DAT'
            if ([System.IO.File]::Exists($ntuser)) {
                & $RegExe load 'HKU\EWC_TMP' $ntuser 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    Clean-SingleUserHive $hku 'EWC_TMP' 'HKEY_USERS\EWC_TMP' $twmCode $false
                    [GC]::Collect()
                    [GC]::WaitForPendingFinalizers()
                    & $RegExe unload 'HKU\EWC_TMP' 2>$null | Out-Null
                }
            }
            $usrCls = $up.Path + '\AppData\Local\Microsoft\Windows\UsrClass.dat'
            if ([System.IO.File]::Exists($usrCls)) {
                & $RegExe load 'HKU\EWC_CLS' $usrCls 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    Clean-SingleUserHive $hku 'EWC_CLS' 'HKEY_USERS\EWC_CLS' '' $true
                    [GC]::Collect()
                    [GC]::WaitForPendingFinalizers()
                    & $RegExe unload 'HKU\EWC_CLS' 2>$null | Out-Null
                }
            }
        }
    }
    Emit 48 ("      Cleaned registry keys (" + $stats.RegFixed + ") and vaccinated user profile(s).")
    if ($script:CancelRequested) { return $stats }

    # STEP 5: Unlock ACLs and delete hidden worm folders across all user profiles & fixed drives
    Emit 52 "[5/8] Unlocking and deleting hidden worm folders..."
    $dirs = New-Object System.Collections.ArrayList
    foreach ($up in $allProfiles) {
        $p = $up.Path
        [void]$dirs.Add("$p\AppData\Roaming\Microsoft\Microsoft\Jnt")
        [void]$dirs.Add("$p\AppData\Roaming\Microsoft\Microsoft\m")
        [void]$dirs.Add("$p\scr")
        [void]$dirs.Add("$p\scf")
        if ($removeDesktopEth) {
            [void]$dirs.Add("$p\Desktop\Ethiopia")
            [void]$dirs.Add("$p\OneDrive\Desktop\Ethiopia")
        }
        $uTemp = "$p\AppData\Local\Temp"
        if ([System.IO.Directory]::Exists($uTemp)) {
            try {
                foreach ($td in ([System.IO.Directory]::GetDirectories($uTemp))) {
                    if ([System.IO.Path]::GetFileName($td).ToLowerInvariant().StartsWith('rlgms', $OrdIC)) { [void]$dirs.Add($td) }
                }
            } catch {}
        }
    }
    if ($removeDesktopEth) {
        try {
            $deskKnown = [Environment]::GetFolderPath('Desktop')
            if ($deskKnown) { [void]$dirs.Add("$deskKnown\Ethiopia") }
        } catch {}
    }

    foreach ($sv in $strRecords) {
        $strParts = $sv.Split('|')
        if ($strParts.Length -ge 3) {
            $pos = $strParts[0].Trim()
            $fld = $strParts[1].Trim()
            $stf = $strParts[2].Trim()
            $base = ''
            if ([string]::Equals($pos, 'rsu', $OrdIC)) { $base = "$UserProfile\AppData\Roaming\Microsoft\Microsoft\Jnt" }
            elseif ($pos.Length -eq 1) { $base = "${pos}:\sefera\Jnt" }
            elseif (Test-KnownWormDirPath $pos) { $base = $pos }
            if ($base) {
                if ($fld -and -not [string]::Equals($fld, 'null', $OrdIC)) { [void]$dirs.Add("$base\$fld") }
                [void]$dirs.Add($base)
            }
            if ($stf -and -not [string]::Equals($stf, 'null', $OrdIC)) {
                foreach ($up in $allProfiles) { [void]$dirs.Add(($up.Path + "\scr\" + $stf)) }
            }
        }
    }

    foreach ($ec in $cmdRecords) {
        $ecLow = $ec.ToLowerInvariant()
        if ($ecLow.Contains('explorers.exe') -or $ecLow.Contains(' rts ')) {
            $exeP = Extract-ExeFromRegCmd $ec
            if ($exeP) {
                $cmdDir = [System.IO.Path]::GetDirectoryName($exeP)
                if ($cmdDir -and (Test-KnownWormDirPath $cmdDir)) {
                    [void]$dirs.Add($cmdDir)
                } elseif ([System.IO.File]::Exists($exeP) -and (Test-WormExecutable $exeP)) {
                    [void]$dirs.Add($exeP)
                }
            }
        }
    }

    foreach ($rv in $runRecords) {
        $runExe = Extract-ExeFromRegCmd $rv
        if ($runExe) {
            Unlock-PathACL $runExe | Out-Null
            if (Test-WormExecutable $runExe) { [void]$dirs.Add($runExe) }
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
        [void]$dirs.Add($fid + '\System_VoIume_lnformation')
        [void]$dirs.Add($fid + '\sefera\Jnt')
    }
    if ($env:TEMP -and [System.IO.Directory]::Exists($env:TEMP)) {
        try {
            foreach ($td in ([System.IO.Directory]::GetDirectories($env:TEMP))) {
                if ([System.IO.Path]::GetFileName($td).ToLowerInvariant().StartsWith('rlgms', $OrdIC)) { [void]$dirs.Add($td) }
            }
        } catch {}
    }

    # Unlock candidate directories first and run a post-unlock kill pass if any hidden binary was unreadable earlier
    $seen = @{}
    $uniqueDirs = New-Object System.Collections.ArrayList
    foreach ($dir in $dirs) {
        if (-not $dir) { continue }
        $k = $dir.ToLowerInvariant().TrimEnd('\')
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        [void]$uniqueDirs.Add($dir)
        Unlock-PathACL $dir | Out-Null
    }
    Kill-WormProcesses $knownNames

    foreach ($dir in $uniqueDirs) {
        if ($script:CancelRequested) { break }
        if (Unlock-Delete $dir) { $stats.ItemsRemoved++ }
    }
    if ($script:CancelRequested) { return $stats }

    # STEP 6: Remove Defender exclusions (safely wrapped in try/catch)
    Emit 62 "[6/8] Cleaning Windows Defender exclusions..."
    if (Get-Command Remove-MpPreference -ErrorAction SilentlyContinue) {
        try {
            $exPaths = New-Object System.Collections.ArrayList
            foreach ($up in $allProfiles) {
                [void]$exPaths.Add($up.Path + '\AppData\Roaming\Microsoft\Microsoft\Jnt')
                [void]$exPaths.Add($up.Path + '\AppData\Roaming\Microsoft\Microsoft\m')
                [void]$exPaths.Add($up.Path + '\scr')
                [void]$exPaths.Add($up.Path + '\scf')
            }
            $exProcs = @('svcnost.exe','svcnosts.exe','explorers.exe') + $dynProcNames
            foreach ($cv in $cxeRecords) {
                foreach ($part in $cv.Split('|')) {
                    if ($part -and $part.Trim()) { [void]$exPaths.Add($part.Trim()) }
                }
            }
            $mp = Get-MpPreference -ErrorAction SilentlyContinue
            if ($mp -and $mp.ExclusionPath) {
                foreach ($ep in $mp.ExclusionPath) {
                    $epl = ([string]$ep).ToLowerInvariant()
                    if (Test-KnownWormDirPath $epl) { [void]$exPaths.Add([string]$ep) }
                }
            }
            if ($mp -and $mp.ExclusionProcess) {
                foreach ($pr in $mp.ExclusionProcess) {
                    $prl = ([string]$pr).ToLowerInvariant()
                    if ($prl.Contains('svcnost') -or $prl.Contains('explorers.exe')) { $exProcs += [string]$pr }
                }
            }
            foreach ($ep in $exPaths) {
                if ($ep -and $ep.Trim()) {
                    try { Remove-MpPreference -ExclusionPath $ep.Trim() -ErrorAction SilentlyContinue | Out-Null } catch {}
                }
            }
            foreach ($pn in $exProcs) {
                if ($pn -and $pn.Trim()) {
                    try { Remove-MpPreference -ExclusionProcess $pn.Trim() -ErrorAction SilentlyContinue | Out-Null } catch {}
                }
            }
            Emit 66 "      Cleaned malicious Defender exclusions."
        } catch {
            Emit 66 "      Skipped Defender exclusions (managed or disabled by another antivirus)."
        }
    } else {
        Emit 66 "      Skipped (Defender PowerShell cmdlets not present on this OS)."
    }
    if ($script:CancelRequested) { return $stats }

    # STEP 7: Scan user folders (including OneDrive & Startup folders) + USB drives (+ full drives if Deep Clean)
    Emit 70 "[7/8] Scanning Desktop, Downloads, Documents, Startup & USB drives..."
    $scanFolders = New-Object System.Collections.ArrayList
    foreach ($up in $allProfiles) {
        $p = $up.Path
        [void]$scanFolders.Add("$p\Desktop")
        [void]$scanFolders.Add("$p\Downloads")
        [void]$scanFolders.Add("$p\Documents")
        [void]$scanFolders.Add("$p\OneDrive\Desktop")
        [void]$scanFolders.Add("$p\OneDrive\Documents")
        [void]$scanFolders.Add("$p\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup")
    }
    if ($env:ProgramData) {
        [void]$scanFolders.Add($env:ProgramData + '\Microsoft\Windows\Start Menu\Programs\Startup')
    }
    try {
        $dk = [Environment]::GetFolderPath('Desktop')
        $mk = [Environment]::GetFolderPath('MyDocuments')
        if ($dk) { [void]$scanFolders.Add($dk) }
        if ($mk) { [void]$scanFolders.Add($mk) }
    } catch {}

    $seenScan = @{}
    foreach ($uf in $scanFolders) {
        if ($script:CancelRequested) { break }
        if (-not $uf -or -not [System.IO.Directory]::Exists($uf)) { continue }
        $uk = $uf.ToLowerInvariant().TrimEnd('\')
        if ($seenScan.ContainsKey($uk)) { continue }
        $seenScan[$uk] = $true
        Scan-DirectoryTree $uf $false 3 72 $false
    }
    if (-not $script:CancelRequested) { Scan-USBs }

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
    if ($script:CancelRequested) { return $stats }

    # STEP 8: Apply 4-layer permanent immunization (TWM + IPv4/IPv6 hosts + full-path IFEO + AutoRun)
    Emit 90 "[8/8] Applying 4-layer permanent PC protection..."
    if ($twmCode) { Reg-WriteStr $WormRegFull 'TWM' $twmCode | Out-Null }

    $hostsPath = "$Sys32Dir\drivers\etc\hosts"
    $hs = Get-HostsBlockState $hostsPath
    if (-not $hs[0] -or -not $hs[1]) {
        try {
            Clear-ItemAttrs $hostsPath $true | Out-Null
            $nl = [Environment]::NewLine
            $add = ''
            if (-not $hs[0] -and -not $hs[1]) {
                $add = "${nl}${nl}# Blocked by EthiopiaWormCleaner${nl}0.0.0.0 $WormC2Domain${nl}:: $WormC2Domain${nl}"
            } elseif (-not $hs[0]) {
                $add = "${nl}0.0.0.0 $WormC2Domain${nl}"
            } else {
                $add = "${nl}:: $WormC2Domain${nl}"
            }
            [System.IO.File]::AppendAllText($hostsPath, $add, [System.Text.Encoding]::ASCII)
            & $IpconfigExe /flushdns 2>$null | Out-Null
            Emit 93 ("      [Protection 2/4] Blocked " + $WormC2Domain + " (IPv4 + IPv6) in hosts & flushed DNS.")
        } catch {
            Emit 93 ("      [Protection 2/4] Warning: hosts file is locked (" + $_.Exception.Message + ")")
        }
    } else {
        Emit 93 ("      [Protection 2/4] " + $WormC2Domain + " already blocked (IPv4 + IPv6) in hosts.")
    }

    foreach ($binName in @('svcnost.exe','svcnosts.exe','explorers.exe','RENF.exe','Windows Explorers.exe')) {
        Reg-WriteStr ("HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\" + $binName) 'Debugger' $SystrayExe | Out-Null
    }
    Emit 96 "      [Protection 3/4] Blocked spoofed worm executable names via IFEO."

    Reg-WriteDWord 'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer' 'NoDriveTypeAutoRun' 255 | Out-Null
    Reg-WriteDWord 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' 'NoDriveTypeAutoRun' 255 | Out-Null
    Emit 98 "      [Protection 4/4] Hardened Windows USB AutoRun policy."

    $st = Check-ProtectionStatus
    $stats.Protected = ($st[0] -and $st[1])
    Emit 100 ("Done! Stopped: " + $stats.Killed + " | Registry: " + $stats.RegFixed + " | Removed: " + $stats.ItemsRemoved + " | USB restored: " + $stats.USBUnhidden + " | Folders scanned: " + $stats.ScannedDirs)
    return $stats
}

# Silent CLI mode (/auto, /deep, /usb-only)
$cli = $env:CLI_ARG
if ($cli -ieq '/auto' -or $cli -ieq '--auto' -or $cli -ieq '/deep' -or $cli -ieq '--deep' -or $cli -ieq '/usb-only' -or $cli -ieq '--usb-only') {
    $uOnly = ($cli.ToLowerInvariant().Contains('usb'))
    $isDeep = ($cli.ToLowerInvariant().Contains('deep'))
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
$lblSub.Text = "Removes Open Document.bat / More documents .exe / Brigadier across all accounts, restores hidden USB files, and permanently immunizes Windows 7 / 8 / 10 / 11."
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

$form.Add_FormClosing({
    param($sender, $e)
    if ($script:IsRunning) {
        $e.Cancel = $true
        $script:CancelRequested = $true
        $script:CloseAfterCancel = $true
        $lblStatus.Text = "Status: Cancelling safely, please wait..."
        $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(180, 83, 9)
    }
})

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
    $script:CloseAfterCancel = $false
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

    if ($script:CloseAfterCancel) {
        $form.Close()
        return
    }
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
