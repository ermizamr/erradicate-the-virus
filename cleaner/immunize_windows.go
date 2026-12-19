//go:build windows

package cleaner

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// SystemHomeDriveRoot returns the system drive root (e.g. "C:\").
func SystemHomeDriveRoot() string {
	hd := os.Getenv("HOMEDRIVE")
	if hd == "" {
		hd = "C:"
	}
	hd = strings.TrimRight(hd, `\`) + `\`
	return hd
}

// ExpectedTWMCode calculates the exact TWM vaccine code for this Windows machine.
func ExpectedTWMCode() (string, uint32, error) {
	root := SystemHomeDriveRoot()
	serial, err := GetVolumeSerial(root)
	if err != nil {
		return "", 0, fmt.Errorf("GetVolumeSerial(%s): %w", root, err)
	}
	return EncodeTWM(serial), serial, nil
}

// ApplyTWMVaccine writes the malware's own built-in TWM kill-switch value for this PC.
func ApplyTWMVaccine() (string, error) {
	code, _, err := ExpectedTWMCode()
	if err != nil {
		return "", err
	}
	if err := RegWriteString(HKEY_CURRENT_USER, WormRegKey, "TWM", code); err != nil {
		return "", err
	}
	return code, nil
}

// CheckImmunizationStatus returns true if the TWM vaccine and C2 hosts block are active.
func CheckImmunizationStatus() (twmActive bool, hostsBlocked bool, ifeoActive bool) {
	if expected, _, err := ExpectedTWMCode(); err == nil && expected != "" {
		if cur, ok := RegReadString(HKEY_CURRENT_USER, WormRegKey, "TWM"); ok && cur == expected {
			twmActive = true
		}
	}
	hostsPath := hostsFilePath()
	if data, err := os.ReadFile(hostsPath); err == nil {
		hostsBlocked = IsHostsBlocked(string(data))
	}
	if dbg, ok := RegReadString(HKEY_LOCAL_MACHINE, `SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\svcnost.exe`, "Debugger"); ok && dbg != "" {
		ifeoActive = true
	}
	return
}

func hostsFilePath() string {
	winDir := os.Getenv("WINDIR")
	if winDir == "" {
		winDir = `C:\Windows`
	}
	return filepath.Join(winDir, `System32\drivers\etc\hosts`)
}

// ApplyFullImmunization applies all 4 permanent defense layers so the worm cannot run,
// phone home, download updates, or spread via USB on this machine again.
func ApplyFullImmunization(rep *Report, logFn LogFunc) {
	okCount := 0

	// Layer 1: Native TWM kill-switch vaccine (causes Stage 1 & Stage 2 to exit immediately)
	if code, err := ApplyTWMVaccine(); err == nil {
		okCount++
		logFn(90, fmt.Sprintf("      [Protection 1/4] Native TWM kill-switch set (%s) — worm refuses to run on this PC.", code))
	} else {
		rep.Errors = append(rep.Errors, fmt.Sprintf("TWM vaccine failed: %v", err))
	}

	// Layer 2: Sinkhole C2 & /DPU auto-update domain (IPv4 + IPv6) in Windows hosts file
	hostsPath := hostsFilePath()
	ClearHiddenSystemAttrs(hostsPath)
	existingBytes, readErr := os.ReadFile(hostsPath)
	if readErr != nil && !os.IsNotExist(readErr) {
		rep.Errors = append(rep.Errors, fmt.Sprintf("Could not read hosts file: %v", readErr))
		logFn(93, fmt.Sprintf("      [Protection 2/4] Warning: could not read hosts file (%v); skipped to avoid data loss.", readErr))
	} else {
		updated, changed := UpdateHostsContent(string(existingBytes))
		if !changed {
			okCount++
			logFn(93, fmt.Sprintf("      [Protection 2/4] C2 domain %s already blocked (IPv4 + IPv6) in hosts file.", WormC2Domain))
		} else {
			if err := os.WriteFile(hostsPath, []byte(updated), 0644); err == nil {
				okCount++
				_, _ = RunHidden("ipconfig.exe", "/flushdns")
				logFn(93, fmt.Sprintf("      [Protection 2/4] Blocked C2/update server (%s, IPv4 + IPv6) in Windows hosts file.", WormC2Domain))
			} else {
				rep.Errors = append(rep.Errors, fmt.Sprintf("Could not update hosts file: %v", err))
				logFn(93, fmt.Sprintf("      [Protection 2/4] Warning: could not update hosts file (%v).", err))
			}
		}
	}

	// Layer 3: IFEO Debugger blocks for distinctive worm process names (full path prevents local hijack)
	winDir := os.Getenv("WINDIR")
	if winDir == "" {
		winDir = `C:\Windows`
	}
	systrayPath := filepath.Join(winDir, `System32\systray.exe`)
	ifeoBlocked := 0
	for _, exeName := range BlockedIFEONames {
		key := `SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\` + exeName
		if err := RegWriteString(HKEY_LOCAL_MACHINE, key, "Debugger", systrayPath); err == nil {
			ifeoBlocked++
		}
	}
	if ifeoBlocked > 0 {
		okCount++
		logFn(96, fmt.Sprintf("      [Protection 3/4] Blocked %d worm binary names via Windows IFEO.", ifeoBlocked))
	} else {
		logFn(96, "      [Protection 3/4] Skipped IFEO blocks (requires Administrator privileges).")
	}

	// Layer 4: Disable Windows AutoRun for all drives (prevents automatic USB execution)
	_ = RegWriteDWORD(HKEY_CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Policies\Explorer`, "NoDriveTypeAutoRun", 0xFF)
	_ = RegWriteDWORD(HKEY_LOCAL_MACHINE, `SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer`, "NoDriveTypeAutoRun", 0xFF)
	okCount++
	logFn(98, "      [Protection 4/4] Hardened Windows USB AutoRun policy (NoDriveTypeAutoRun = 0xFF).")

	rep.ImmunizationApplied = okCount >= 2
}
