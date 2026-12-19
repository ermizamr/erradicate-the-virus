package cleaner

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf16"
)

const (
	// WormCopyrightMarker is the hardcoded LegalCopyright marker checked by both Stage 1 & Stage 2.
	WormCopyrightMarker = "3F89C700331F900C"

	// WormC2Domain is the Firebase backend used by Stage 2 (Brigadier) for telemetry and remote /DPU updates.
	WormC2Domain = "clear-march.firebaseapp.com"

	// WormRegKey is the primary registry key used by the worm under HKCU.
	WormRegKey = `Software\Microsoft\Microsoft`

	// SpoofedExeExt is the hidden extension registered by the worm under HKCU\Software\Classes (".exe" + U+009D).
	SpoofedExeExt = ".exe\u009d"
)

// KnownWormBatNames are the exact decoy batch filenames dropped by the worm.
var KnownWormBatNames = []string{
	"open document.bat",
	"unhide files.bat",
	"show hidden files.bat",
}

// BlockedIFEONames are the distinctive spoofed executable names created by the worm.
// Legitimate Windows binaries (explorer.exe, svchost.exe) are NEVER included here.
var BlockedIFEONames = []string{
	"svcnost.exe",
	"svcnosts.exe",
	"explorers.exe",
	"RENF.exe",
	"Windows Explorers.exe",
}

// WormConfig holds paths/names recovered from HKCU\Software\Microsoft\Microsoft\STR.
type WormConfig struct {
	Position      string
	Folder        string
	StartupFolder string
	MainExeName   string
	GuardExeName  string
}

// EncodeTWM computes the exact TWM kill-switch registry value checked by both
// Stage 1 (More documents.exe M_241/M_243) and Stage 2 (Brigadier M_360/M_362).
// When HKCU\Software\Microsoft\Microsoft\TWM equals EncodeTWM(systemDriveVolumeSerial),
// both stages immediately exit at startup without executing any payload.
func EncodeTWM(volumeSerial uint32) string {
	return EncodeTWMString(fmt.Sprintf("%d", volumeSerial))
}

// EncodeTWMString applies the malware's exact +16 printable-ASCII Caesar shift (range 32..126).
func EncodeTWMString(serial string) string {
	if serial == "" {
		return ""
	}
	out := make([]byte, len(serial))
	for i := 0; i < len(serial); i++ {
		c := int(serial[i]) + 16
		if c < 32 {
			c += 95
		} else if c > 126 {
			c -= 95
		}
		out[i] = byte(c)
	}
	return string(out)
}

// ParseSTR parses the pipe-delimited HKCU\Software\Microsoft\Microsoft\STR value.
func ParseSTR(raw string) *WormConfig {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil
	}
	parts := strings.Split(raw, "|")
	if len(parts) < 3 {
		return nil
	}
	clean := func(s string) string {
		s = strings.TrimSpace(s)
		if strings.EqualFold(s, "null") {
			return ""
		}
		return s
	}
	cfg := &WormConfig{
		Position:      clean(parts[0]),
		Folder:        clean(parts[1]),
		StartupFolder: clean(parts[2]),
	}
	if len(parts) >= 4 {
		cfg.MainExeName = clean(parts[3])
	}
	if len(parts) >= 5 {
		cfg.GuardExeName = clean(parts[4])
	}
	return cfg
}

// IsSafeSystemBinary returns true if path is a genuine Windows system binary that must never be killed or deleted.
func IsSafeSystemBinary(path string) bool {
	p := strings.ToLower(filepath.Clean(strings.ReplaceAll(path, "/", `\`)))
	winDir := strings.ToLower(os.Getenv("WINDIR"))
	if winDir == "" {
		winDir = `c:\windows`
	}
	winDir = strings.TrimRight(strings.ReplaceAll(winDir, "/", `\`), `\`)
	safeExact := []string{
		winDir + `\explorer.exe`,
		winDir + `\system32\svchost.exe`,
		winDir + `\syswow64\svchost.exe`,
		winDir + `\system32\wscript.exe`,
		winDir + `\syswow64\wscript.exe`,
		winDir + `\system32\cscript.exe`,
		winDir + `\syswow64\cscript.exe`,
		winDir + `\system32\cmd.exe`,
		winDir + `\syswow64\cmd.exe`,
		winDir + `\system32\rundll32.exe`,
		winDir + `\syswow64\rundll32.exe`,
	}
	for _, s := range safeExact {
		if p == s {
			return true
		}
	}
	return false
}

// IsSpoofedSystemVolumeInfo detects the worm's spoofed "System_VoIume_lnformation" folder
// (uses underscores, capital 'I' in Volume, lowercase 'l' in Information), while never matching
// the real Windows "System Volume Information" folder.
func IsSpoofedSystemVolumeInfo(name string) bool {
	n := strings.TrimSpace(name)
	if strings.EqualFold(n, "System Volume Information") {
		return false
	}
	low := strings.ToLower(n)
	return low == "system_voiume_lnformation" ||
		low == "system_volume_information" ||
		(strings.HasPrefix(low, "system_vo") && strings.Contains(low, "formation"))
}

// IsWormBatchFile inspects a .bat file safely (read-only) to confirm it is the worm's dropper script.
func IsWormBatchFile(path string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()

	buf := make([]byte, 64*1024)
	n, _ := io.ReadFull(f, buf)
	if n == 0 {
		return false
	}
	chunk := bytes.ToLower(buf[:n])
	// Never flag our own universal Win7 cleaner script (e.g., when stored on a USB drive)
	if bytes.Contains(chunk, []byte(`ethiopia usb worm cleaner`)) {
		return false
	}

	hasDropperJS := bytes.Contains(chunk, []byte(`unrf.dll`)) &&
		bytes.Contains(chunk, []byte(`sk.js`)) &&
		bytes.Contains(chunk, []byte(`ins.position=50000`))
	hasJunkObf := bytes.Contains(chunk, []byte(`if exist true execute_binary{`)) ||
		bytes.Contains(chunk, []byte(`if exist true execute_hex(`))
	hasFakeUnhide := bytes.Contains(chunk, []byte(`if exist rundll32 (`)) &&
		bytes.Contains(chunk, []byte(`rlgms%random%`))

	return hasDropperJS || hasJunkObf || hasFakeUnhide
}

// utf16LEBytes encodes an ASCII string as UTF-16LE bytes (matching PE VS_VERSION_INFO).
func utf16LEBytes(s string) []byte {
	u := utf16.Encode([]rune(s))
	b := make([]byte, len(u)*2)
	for i, v := range u {
		binary.LittleEndian.PutUint16(b[i*2:], v)
	}
	return b
}

var (
	markerCopyrightUTF16  = utf16LEBytes(WormCopyrightMarker)
	markerExplorersUTF16  = utf16LEBytes("Windows Explorers.exe")
	markerConfuserASCII   = []byte("ConfusedByAttribute")
	markerGoteraOrM       = []byte(":gxO*CM@1yysQ{z1QX&8(J>N$")
	markerBrigadierRes    = []byte("BEAMjQBEmhtZbAyTGCdAypYAaMsJ")
	markerStage1Res       = []byte("JUfnSfprcyQhwglNpVyDAXMwWSFX")
	markerSelfGuard       = []byte("EthiopiaWormCleanerWnd")
)

// IsWormExecutable inspects a PE binary (read-only) for the exact Ethiopia worm markers.
// It checks both Stage 1 (Windows Explorers.exe) and Stage 2 (Brigadier / Windows Explorer.exe).
func IsWormExecutable(path string) (bool, string) {
	if IsSafeSystemBinary(path) {
		return false, ""
	}
	info, err := os.Stat(path)
	if err != nil || info.IsDir() || info.Size() < 1024 || info.Size() > 5*1024*1024 {
		// Both Stage 1 (419KB) and Stage 2 (303KB) are well under 5 MB.
		return false, ""
	}
	data, err := os.ReadFile(path)
	if err != nil || len(data) < 0x100 {
		return false, ""
	}
	// Must be a PE executable ("MZ")
	if data[0] != 'M' || data[1] != 'Z' {
		return false, ""
	}
	// Never flag this cleaner tool itself (e.g., when stored on a USB drive being cleaned)
	if bytes.Contains(data, markerSelfGuard) {
		return false, ""
	}
	// Primary exact marker: LegalCopyright "3F89C700331F900C" in PE VS_VERSION_INFO
	if bytes.Contains(data, markerCopyrightUTF16) {
		if bytes.Contains(data, markerExplorersUTF16) || bytes.Contains(data, markerStage1Res) {
			return true, "Stage-1 Ethiopia Worm (LegalCopyright=3F89C700331F900C)"
		}
		if bytes.Contains(data, markerBrigadierRes) {
			return true, "Stage-2 Ethiopia Worm / Brigadier (LegalCopyright=3F89C700331F900C)"
		}
		return true, "Ethiopia Worm binary (LegalCopyright=3F89C700331F900C)"
	}
	// Secondary exact markers (ConfuserEx + unique internal resource names)
	if bytes.Contains(data, markerConfuserASCII) {
		if bytes.Contains(data, markerStage1Res) || bytes.Contains(data, markerGoteraOrM) {
			return true, "Stage-1 Ethiopia Worm (resource signature)"
		}
		if bytes.Contains(data, markerBrigadierRes) {
			return true, "Stage-2 Ethiopia Worm / Brigadier (resource signature)"
		}
	}
	return false, ""
}

// IsHostsBlocked returns true if hosts content has active (uncommented) IPv4 and IPv6 blocks for WormC2Domain.
func IsHostsBlocked(content string) bool {
	hasV4, hasV6 := hostsBlockState(content)
	return hasV4 && hasV6
}

func hostsBlockState(content string) (hasV4 bool, hasV6 bool) {
	lines := strings.Split(strings.ReplaceAll(content, "\r\n", "\n"), "\n")
	for _, l := range lines {
		trim := strings.TrimSpace(l)
		if trim == "" || strings.HasPrefix(trim, "#") {
			continue
		}
		low := strings.ToLower(trim)
		if strings.Contains(low, WormC2Domain) {
			if strings.HasPrefix(low, "::") {
				hasV6 = true
			} else {
				hasV4 = true
			}
		}
	}
	return hasV4, hasV6
}

// UpdateHostsContent ensures WormC2Domain is sinkholed for both IPv4 (0.0.0.0) and IPv6 (::) idempotently.
func UpdateHostsContent(existing string) (string, bool) {
	hasV4, hasV6 := hostsBlockState(existing)
	if hasV4 && hasV6 {
		return existing, false
	}
	var b strings.Builder
	b.WriteString(strings.TrimRight(existing, "\r\n"))
	if b.Len() > 0 {
		b.WriteString("\r\n\r\n")
	}
	if !hasV4 && !hasV6 {
		b.WriteString("# Blocked by EthiopiaWormCleaner (C2 / auto-update server)\r\n")
		b.WriteString("0.0.0.0 " + WormC2Domain + "\r\n")
		b.WriteString(":: " + WormC2Domain + "\r\n")
	} else if !hasV4 {
		b.WriteString("0.0.0.0 " + WormC2Domain + "\r\n")
	} else {
		b.WriteString(":: " + WormC2Domain + "\r\n")
	}
	return b.String(), true
}
