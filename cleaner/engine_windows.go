//go:build windows

package cleaner

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Options controls cleanup behavior.
type Options struct {
	RemoveDesktopEthiopia bool
	USBOnly               bool
}

// Report summarizes all actions taken during a cleanup & immunization run.
type Report struct {
	ProcessesKilled     int
	RegistryItemsFixed  int
	FilesRemoved        int
	FoldersRemoved      int
	USBFilesUnhidden    int
	DefenderCleaned     int
	ImmunizationApplied bool
	Errors              []string
}

// LogFunc receives live status messages and progress percent (0..100).
type LogFunc func(percent int, message string)

// RunFullCleanAndProtect performs complete eradication, USB recovery, and permanent PC immunization.
func RunFullCleanAndProtect(opts Options, logFn LogFunc) Report {
	if logFn == nil {
		logFn = func(int, string) {}
	}
	var rep Report

	if opts.USBOnly {
		logFn(10, "Scanning connected USB / removable drives...")
		cleanRemovableDrives(&rep, logFn)
		logFn(100, fmt.Sprintf("USB scan finished: removed %d worm files/folders, restored %d hidden user items.",
			rep.FilesRemoved+rep.FoldersRemoved, rep.USBFilesUnhidden))
		return rep
	}

	// STEP 1: Read worm's own STR & CXE registry config BEFORE modifying registry
	logFn(5, "[1/7] Reading worm configuration and persistence records...")
	strVal, _ := RegReadString(HKEY_CURRENT_USER, WormRegKey, "STR")
	cxeVal, _ := RegReadString(HKEY_CURRENT_USER, WormRegKey, "CXE")
	runVal, _ := RegReadString(HKEY_CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Run`, "Explorers")
	cmdVal, _ := RegReadString(HKEY_CURRENT_USER, `Software\Classes\exefiles\shell\open\command`, "")
	cfg := ParseSTR(strVal)
	if cfg != nil {
		logFn(8, fmt.Sprintf("      Found active worm config: Position=%q Folder=%q Startup=%q Main=%q Guard=%q",
			cfg.Position, cfg.Folder, cfg.StartupFolder, cfg.MainExeName, cfg.GuardExeName))
	} else {
		logFn(8, "      No active STR record in HKCU (will still scan all known paths & processes).")
	}

	// STEP 2: Apply native TWM kill-switch FIRST so the dual-process watchdog cannot respawn during cleanup!
	logFn(14, "[2/7] Activating native TWM kill-switch vaccine (stops watchdog respawn)...")
	if twmCode, err := ApplyTWMVaccine(); err == nil {
		logFn(18, fmt.Sprintf("      Vaccine active: HKCU\\%s\\TWM = %s", WormRegKey, twmCode))
	} else {
		msg := fmt.Sprintf("Warning: could not set TWM vaccine: %v", err)
		rep.Errors = append(rep.Errors, msg)
		logFn(18, "      "+msg)
	}

	// STEP 3: Kill all running worm processes (2 rapid passes to beat watchdog pair)
	logFn(24, "[3/7] Scanning and terminating all running worm processes...")
	killWormProcesses(cfg, &rep, logFn)
	time.Sleep(400 * time.Millisecond)
	killWormProcesses(cfg, &rep, logFn)

	// STEP 4: Remove registry persistence & tracking keys (preserving TWM vaccine!)
	logFn(42, "[4/7] Removing registry persistence and file-association hijacks...")
	cleanRegistry(runVal, cmdVal, &rep, logFn)

	// STEP 5: Unlock ACLs (undoing cacls /d deny locks) & delete all hidden worm folders/files
	logFn(56, "[5/7] Unlocking hidden directories and removing worm files...")
	cleanLocalWormFiles(cfg, runVal, cmdVal, opts, &rep, logFn)

	// STEP 6: Remove Windows Defender exclusions the worm added
	logFn(72, "[6/7] Removing malicious Windows Defender exclusions...")
	cleanDefenderExclusions(cfg, cxeVal, &rep, logFn)

	// STEP 7: Clean all connected USB / removable drives & restore hidden user files
	logFn(82, "[7/7] Cleaning USB drives and applying permanent PC immunization...")
	cleanRemovableDrives(&rep, logFn)

	// Permanent multi-layer immunization (TWM + hosts C2 block + IFEO + AutoRun disable)
	ApplyFullImmunization(&rep, logFn)

	logFn(100, fmt.Sprintf(
		"Done! Processes killed: %d | Registry cleaned: %d | Files/folders removed: %d | USB items restored: %d | PC Immunized: %v",
		rep.ProcessesKilled, rep.RegistryItemsFixed, rep.FilesRemoved+rep.FoldersRemoved,
		rep.USBFilesUnhidden, rep.ImmunizationApplied,
	))
	return rep
}

func killWormProcesses(cfg *WormConfig, rep *Report, logFn LogFunc) {
	procs, err := ListProcesses()
	if err != nil {
		rep.Errors = append(rep.Errors, fmt.Sprintf("ListProcesses error: %v", err))
		return
	}
	myPID := uint32(os.Getpid())

	// Collect dynamic target process names from STR
	dynNames := map[string]bool{
		"svcnost.exe":           true,
		"svcnosts.exe":          true,
		"explorers.exe":         true,
		"renf.exe":              true,
		"rf.exe":                true,
		"rbn.exe":               true,
		"windows explorers.exe": true,
	}
	if cfg != nil {
		if cfg.MainExeName != "" {
			dynNames[strings.ToLower(cfg.MainExeName)+".exe"] = true
		}
		if cfg.GuardExeName != "" {
			dynNames[strings.ToLower(cfg.GuardExeName)+".exe"] = true
		}
	}

	tempLow := strings.ToLower(os.TempDir())
	for _, p := range procs {
		if p.PID == 0 || p.PID == 4 || p.PID == myPID {
			continue
		}
		if p.Path != "" && IsSafeSystemBinary(p.Path) {
			continue
		}
		nameLow := strings.ToLower(p.Name)
		pathLow := strings.ToLower(p.Path)

		matched := false
		reason := ""

		// 1. Exact PE signature check (catches renamed copies & invisible-unicode names!)
		if p.Path != "" {
			if ok, r := IsWormExecutable(p.Path); ok {
				matched = true
				reason = r
			}
		}
		// 2. Known spoofed process names
		if !matched && dynNames[nameLow] {
			matched = true
			reason = "known worm process name"
		}
		// 3. Batch dropper wscript clone running from %TEMP%\rlgms*\eng.exe or scf\scf.exe
		if !matched && pathLow != "" {
			if strings.Contains(pathLow, `\rlgms`) && (nameLow == "eng.exe" || nameLow == "rf.exe" || nameLow == "rbn.exe") {
				matched = true
				reason = "worm temp dropper process"
			} else if strings.HasSuffix(pathLow, `\scf\scf.exe`) || strings.HasSuffix(pathLow, `\scr\scr\explorer.exe`) {
				matched = true
				reason = "worm helper process"
			} else if strings.Contains(pathLow, `system_voiume_lnformation`) || strings.Contains(pathLow, `\microsoft\microsoft\jnt\`) {
				matched = true
				reason = "process running from hidden worm directory"
			} else if tempLow != "" && strings.HasPrefix(pathLow, tempLow) && strings.Contains(pathLow, "rlgms") {
				matched = true
				reason = "temp rlgms process"
			}
		}

		if matched {
			if err := TerminatePID(p.PID); err == nil {
				rep.ProcessesKilled++
				logFn(32, fmt.Sprintf("      Terminated PID %d (%s) [%s]", p.PID, p.Name, reason))
			} else {
				// Fallback to taskkill /F /PID
				if _, err2 := RunHidden("taskkill.exe", "/F", "/PID", fmt.Sprintf("%d", p.PID)); err2 == nil {
					rep.ProcessesKilled++
					logFn(32, fmt.Sprintf("      Terminated PID %d (%s) via taskkill [%s]", p.PID, p.Name, reason))
				} else {
					rep.Errors = append(rep.Errors, fmt.Sprintf("Failed to kill PID %d (%s): %v", p.PID, p.Name, err))
				}
			}
		}
	}
}

func cleanRegistry(runVal, cmdVal string, rep *Report, logFn LogFunc) {
	// 1. HKCU Run & StartupApproved
	if RegDeleteValue(HKEY_CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Run`, "Explorers") {
		rep.RegistryItemsFixed++
		logFn(45, `      Removed HKCU\...\Run\Explorers`)
	}
	if RegDeleteValue(HKEY_CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run`, "Explorers") {
		rep.RegistryItemsFixed++
		logFn(46, `      Removed HKCU\...\StartupApproved\Run\Explorers`)
	}
	// Also check HKLM Run just in case
	if RegDeleteValue(HKEY_LOCAL_MACHINE, `Software\Microsoft\Windows\CurrentVersion\Run`, "Explorers") {
		rep.RegistryItemsFixed++
		logFn(46, `      Removed HKLM\...\Run\Explorers`)
	}

	// 2. Spoofed file-class hijack: HKCU\Software\Classes\.exe\u009d and HKCU\Software\Classes\exefiles
	if RegDeleteTree(HKEY_CURRENT_USER, `Software\Classes\`+SpoofedExeExt) {
		rep.RegistryItemsFixed++
		logFn(48, `      Removed spoofed extension HKCU\Software\Classes\.exe<U+009D>`)
	}
	if cmdVal != "" && (strings.Contains(strings.ToLower(cmdVal), ` rts `) || strings.Contains(strings.ToLower(cmdVal), `explorers.exe`)) {
		if RegDeleteTree(HKEY_CURRENT_USER, `Software\Classes\exefiles`) {
			rep.RegistryItemsFixed++
			logFn(49, `      Removed hijacked class HKCU\Software\Classes\exefiles`)
		}
	} else {
		// Check if exefiles exists with worm command
		if v, ok := RegReadString(HKEY_CURRENT_USER, `Software\Classes\exefiles\shell\open\command`, ""); ok &&
			(strings.Contains(strings.ToLower(v), `explorers.exe`) || strings.Contains(strings.ToLower(v), ` rts `)) {
			if RegDeleteTree(HKEY_CURRENT_USER, `Software\Classes\exefiles`) {
				rep.RegistryItemsFixed++
				logFn(49, `      Removed hijacked class HKCU\Software\Classes\exefiles`)
			}
		}
	}

	// 3. Batch dropper key HKCU\Software\bt
	if RegDeleteTree(HKEY_CURRENT_USER, `Software\bt`) {
		rep.RegistryItemsFixed++
		logFn(50, `      Removed batch dropper key HKCU\Software\bt`)
	}

	// 4. Smadav DateLock tampering
	if RegDeleteValue(HKEY_CURRENT_USER, "Software\\SMAD\u0394V", "DateLock") {
		rep.RegistryItemsFixed++
		logFn(51, `      Removed tampered Smadav DateLock registry value`)
	}

	// 5. Remove all malware state values under HKCU\Software\Microsoft\Microsoft EXCEPT TWM (our vaccine!)
	wormVals := []string{"STR", "SLK", "DTX", "DTC", "ZRP", "NMI", "MT", "EV", "EM", "CXE", "ADN"}
	for _, v := range wormVals {
		if RegDeleteValue(HKEY_CURRENT_USER, WormRegKey, v) {
			rep.RegistryItemsFixed++
		}
	}
	logFn(53, `      Cleared worm tracking values under HKCU\Software\Microsoft\Microsoft (kept TWM vaccine).`)
}

func unlockAndDeletePath(path string, rep *Report, logFn LogFunc) {
	if path == "" {
		return
	}
	clean := filepath.Clean(path)
	// Safety guard: never delete a drive root, Windows dir, or UserProfile root!
	if len(clean) <= 3 {
		return
	}
	low := strings.ToLower(clean)
	userProfile := strings.ToLower(filepath.Clean(os.Getenv("USERPROFILE")))
	winDir := strings.ToLower(filepath.Clean(os.Getenv("WINDIR")))
	if low == userProfile || low == winDir || strings.HasPrefix(low, winDir+`\`) {
		return
	}

	info, err := os.Stat(clean)
	if err != nil {
		// Might be denied by cacls! Try unlocking ACLs first before assuming non-existent.
		_, _ = RunHidden("icacls.exe", clean, "/grant", "Everyone:F", "/T", "/C", "/Q")
		_, _ = RunHidden("icacls.exe", clean, "/remove:d", "Everyone", "/T", "/C", "/Q")
		_, _ = RunHidden("icacls.exe", clean, "/remove:d", "Administrators", "/T", "/C", "/Q")
		info, err = os.Stat(clean)
		if err != nil {
			return
		}
	}

	// Remove deny ACEs placed by worm's cacls /d commands
	_, _ = RunHidden("icacls.exe", clean, "/remove:d", "Everyone", "/T", "/C", "/Q")
	_, _ = RunHidden("icacls.exe", clean, "/remove:d", "Administrators", "/T", "/C", "/Q")
	_, _ = RunHidden("icacls.exe", clean, "/grant", "Everyone:F", "/T", "/C", "/Q")
	if user := os.Getenv("USERNAME"); user != "" {
		_, _ = RunHidden("icacls.exe", clean, "/remove:d", user, "/T", "/C", "/Q")
	}

	if info.IsDir() {
		// Clear hidden/system/readonly recursively before removing
		_ = filepath.Walk(clean, func(p string, fi os.FileInfo, e error) error {
			if e == nil {
				ClearHiddenSystemAttrs(p)
			}
			return nil
		})
		ClearHiddenSystemAttrs(clean)
		if err := os.RemoveAll(clean); err == nil {
			rep.FoldersRemoved++
			logFn(62, fmt.Sprintf("      Removed worm folder: %s", clean))
		} else {
			rep.Errors = append(rep.Errors, fmt.Sprintf("Could not remove folder %s: %v", clean, err))
		}
	} else {
		ClearHiddenSystemAttrs(clean)
		if err := os.Remove(clean); err == nil {
			rep.FilesRemoved++
			logFn(62, fmt.Sprintf("      Removed worm file: %s", clean))
		} else {
			rep.Errors = append(rep.Errors, fmt.Sprintf("Could not remove file %s: %v", clean, err))
		}
	}
}

func cleanLocalWormFiles(cfg *WormConfig, runVal, cmdVal string, opts Options, rep *Report, logFn LogFunc) {
	userProfile := os.Getenv("USERPROFILE")
	var candidateDirs []string

	// Known hardcoded worm directories
	if userProfile != "" {
		candidateDirs = append(candidateDirs,
			filepath.Join(userProfile, `AppData\Roaming\Microsoft\Microsoft\Jnt`),
			filepath.Join(userProfile, `AppData\Roaming\Microsoft\Microsoft\m`),
			filepath.Join(userProfile, `scr`),
			filepath.Join(userProfile, `scf`),
		)
		if opts.RemoveDesktopEthiopia {
			ethDir := filepath.Join(userProfile, `Desktop`, `Ethiopia`)
			if _, err := os.Stat(ethDir); err == nil {
				candidateDirs = append(candidateDirs, ethDir)
			}
		}
	}

	// Dynamic paths recovered from STR
	if cfg != nil && cfg.Position != "" {
		var base string
		if strings.EqualFold(cfg.Position, "rsu") {
			base = filepath.Join(userProfile, `AppData\Roaming\Microsoft\Microsoft\Jnt`)
		} else if len(cfg.Position) == 1 {
			base = cfg.Position + `:\sefera\Jnt`
		} else {
			base = cfg.Position
		}
		if cfg.Folder != "" {
			candidateDirs = append(candidateDirs, filepath.Join(base, cfg.Folder))
		}
		candidateDirs = append(candidateDirs, base)
		if cfg.StartupFolder != "" {
			// Check both userprofile\scr and System_VoIume_lnformation\Jnt
			if userProfile != "" {
				candidateDirs = append(candidateDirs, filepath.Join(userProfile, `scr`, cfg.StartupFolder))
			}
			if len(base) >= 2 && base[1] == ':' {
				candidateDirs = append(candidateDirs, filepath.Join(base[:2]+`\`, `System_VoIume_lnformation`, `Jnt`, cfg.StartupFolder))
			}
		}
	}

	// Extract directory from exefiles command ONLY if it matches the worm hijack
	cmdLow := strings.ToLower(cmdVal)
	if cmdVal != "" && (strings.Contains(cmdLow, `explorers.exe`) || strings.Contains(cmdLow, ` rts `)) {
		trimmed := strings.TrimSpace(cmdVal)
		if strings.HasPrefix(trimmed, `"`) {
			if end := strings.Index(trimmed[1:], `"`); end > 0 {
				exePath := trimmed[1 : 1+end]
				dir := filepath.Dir(exePath)
				if dir != "" && len(dir) > 3 {
					candidateDirs = append(candidateDirs, dir)
				}
			}
		}
	}

	// Check all fixed drives for spoofed System_VoIume_lnformation and sefera\Jnt
	for _, drv := range ListDrives() {
		if drv.DriveType == DRIVE_FIXED {
			candidateDirs = append(candidateDirs,
				filepath.Join(drv.Root, `System_VoIume_lnformation`),
				filepath.Join(drv.Root, `sefera\Jnt`),
			)
		}
	}

	// Clean %TEMP%\rlgms* dropper temp directories
	tempDir := os.TempDir()
	if entries, err := os.ReadDir(tempDir); err == nil {
		for _, e := range entries {
			if e.IsDir() && strings.HasPrefix(strings.ToLower(e.Name()), "rlgms") {
				candidateDirs = append(candidateDirs, filepath.Join(tempDir, e.Name()))
			}
		}
	}

	// Deduplicate and remove
	seen := map[string]bool{}
	for _, d := range candidateDirs {
		k := strings.ToLower(filepath.Clean(d))
		if seen[k] {
			continue
		}
		seen[k] = true
		unlockAndDeletePath(d, rep, logFn)
	}
}

func cleanDefenderExclusions(cfg *WormConfig, cxeVal string, rep *Report, logFn LogFunc) {
	var paths []string
	var procs []string

	if cxeVal != "" {
		for _, p := range strings.Split(cxeVal, "|") {
			p = strings.TrimSpace(p)
			if p != "" {
				paths = append(paths, p)
			}
		}
	}
	userProfile := os.Getenv("USERPROFILE")
	if userProfile != "" {
		paths = append(paths,
			filepath.Join(userProfile, `AppData\Roaming\Microsoft\Microsoft\Jnt`),
			filepath.Join(userProfile, `scr`),
		)
	}
	procs = append(procs, "svcnost.exe", "svcnosts.exe", "explorers.exe")
	if cfg != nil {
		if cfg.MainExeName != "" {
			procs = append(procs, cfg.MainExeName+".exe")
		}
		if cfg.GuardExeName != "" {
			procs = append(procs, cfg.GuardExeName+".exe")
		}
	}

	// Build a single fast PowerShell command to remove any matching exclusions safely
	var cmds []string
	for _, p := range paths {
		safe := strings.ReplaceAll(p, "'", "''")
		cmds = append(cmds, fmt.Sprintf("Remove-MpPreference -ExclusionPath '%s' -ErrorAction SilentlyContinue", safe))
	}
	for _, pr := range procs {
		safe := strings.ReplaceAll(pr, "'", "''")
		cmds = append(cmds, fmt.Sprintf("Remove-MpPreference -ExclusionProcess '%s' -ErrorAction SilentlyContinue", safe))
	}
	if len(cmds) > 0 {
		script := strings.Join(cmds, "; ")
		_, err := RunHidden("powershell.exe", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", script)
		if err == nil {
			rep.DefenderCleaned += len(paths) + len(procs)
			logFn(78, "      Cleaned Windows Defender exclusions added by the worm.")
		} else {
			logFn(78, "      Skipped Defender exclusion cleanup (Defender unavailable or no exclusions set).")
		}
	}
}

func cleanRemovableDrives(rep *Report, logFn LogFunc) {
	drives := ListDrives()
	foundUSB := false
	for _, drv := range drives {
		if drv.DriveType != DRIVE_REMOVABLE {
			continue
		}
		foundUSB = true
		logFn(84, fmt.Sprintf("      Cleaning removable drive %s (%s)...", drv.Root, drv.Label))
		cleanSingleDrive(drv.Root, true, rep, logFn)
	}
	if !foundUSB {
		logFn(86, "      No USB / removable drives currently connected.")
	}
}

func cleanSingleDrive(root string, unhideUserFiles bool, rep *Report, logFn LogFunc) {
	entries, err := os.ReadDir(root)
	if err != nil {
		return
	}
	for _, e := range entries {
		name := e.Name()
		full := filepath.Join(root, name)
		low := strings.ToLower(name)

		// Skip genuine Windows system folders on drives
		if e.IsDir() && (strings.EqualFold(name, "System Volume Information") || strings.EqualFold(name, "$RECYCLE.BIN")) {
			continue
		}

		// 1. Remove spoofed System_VoIume_lnformation folder
		if e.IsDir() && IsSpoofedSystemVolumeInfo(name) {
			unlockAndDeletePath(full, rep, logFn)
			continue
		}

		// 2. Check for Ethiopia folder on USB containing the worm dropper
		if e.IsDir() && low == "ethiopia" {
			// Delete only the worm executables/droppers inside it (or remove if worm-dropped)
			subEntries, _ := os.ReadDir(full)
			for _, se := range subEntries {
				sp := filepath.Join(full, se.Name())
				if !se.IsDir() {
					if strings.HasSuffix(strings.ToLower(se.Name()), ".exe") {
						if ok, _ := IsWormExecutable(sp); ok {
							unlockAndDeletePath(sp, rep, logFn)
						}
					} else if strings.HasSuffix(strings.ToLower(se.Name()), ".bat") && IsWormBatchFile(sp) {
						unlockAndDeletePath(sp, rep, logFn)
					}
				}
			}
		}

		// 3. Remove spoofed .exe<U+009D> files and confirmed worm .exe files
		if !e.IsDir() && strings.HasSuffix(low, SpoofedExeExt) {
			logFn(86, fmt.Sprintf("      Found spoofed .exe<U+009D> worm file on %s: %s", root, name))
			unlockAndDeletePath(full, rep, logFn)
			continue
		}
		if !e.IsDir() && strings.HasSuffix(low, ".exe") {
			if ok, reason := IsWormExecutable(full); ok {
				logFn(86, fmt.Sprintf("      Found worm executable on %s: %s (%s)", root, name, reason))
				unlockAndDeletePath(full, rep, logFn)
				continue
			}
		}

		// 4. Remove confirmed worm .bat droppers ("Open Document.bat", "Unhide Files.bat", "Show Hidden Files.bat")
		if !e.IsDir() && strings.HasSuffix(low, ".bat") && IsWormBatchFile(full) {
			logFn(86, fmt.Sprintf("      Found worm batch dropper on %s: %s", root, name))
			unlockAndDeletePath(full, rep, logFn)
			continue
		}

		// 5. Unhide genuine user files & top-level folders that the worm hid with attrib +h +s
		if unhideUserFiles {
			if ClearHiddenSystemAttrs(full) {
				rep.USBFilesUnhidden++
			}
			// Also scan 1 level deep inside user folders for worm executables/bats and hidden items
			if e.IsDir() {
				sub, _ := os.ReadDir(full)
				for _, se := range sub {
					sp := filepath.Join(full, se.Name())
					slow := strings.ToLower(se.Name())
					if !se.IsDir() && strings.HasSuffix(slow, ".exe") {
						if ok, _ := IsWormExecutable(sp); ok {
							unlockAndDeletePath(sp, rep, logFn)
							continue
						}
					}
					if !se.IsDir() && strings.HasSuffix(slow, ".bat") && IsWormBatchFile(sp) {
						unlockAndDeletePath(sp, rep, logFn)
						continue
					}
					if ClearHiddenSystemAttrs(sp) {
						rep.USBFilesUnhidden++
					}
				}
			}
		}
	}
}
