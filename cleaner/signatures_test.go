package cleaner

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEncodeTWM(t *testing.T) {
	// '0'..'9' (48..57) + 16 = 64..73 = '@','A','B','C','D','E','F','G','H','I'
	got := EncodeTWM(1925519725)
	want := "AIBEEAIGBE"
	if got != want {
		t.Fatalf("EncodeTWM(1925519725) = %q, want %q", got, want)
	}
	if EncodeTWMString("") != "" {
		t.Fatal("empty string should return empty")
	}
}

func TestParseSTR(t *testing.T) {
	cfg := ParseSTR("rsu|abcFolder|defStartup|svcnost|svcnosts")
	if cfg == nil {
		t.Fatal("expected non-nil WormConfig")
	}
	if cfg.Position != "rsu" || cfg.Folder != "abcFolder" || cfg.StartupFolder != "defStartup" || cfg.MainExeName != "svcnost" || cfg.GuardExeName != "svcnosts" {
		t.Fatalf("unexpected cfg: %+v", cfg)
	}
}

func TestIsSpoofedSystemVolumeInfo(t *testing.T) {
	if IsSpoofedSystemVolumeInfo("System Volume Information") {
		t.Fatal("must NEVER flag genuine System Volume Information")
	}
	if !IsSpoofedSystemVolumeInfo("System_VoIume_lnformation") {
		t.Fatal("must flag spoofed System_VoIume_lnformation")
	}
}

func TestUpdateHostsContent(t *testing.T) {
	orig := "127.0.0.1 localhost\r\n"
	updated, changed := UpdateHostsContent(orig)
	if !changed {
		t.Fatal("expected hosts content to change")
	}
	if !strings.Contains(updated, "0.0.0.0 "+WormC2Domain) || !strings.Contains(updated, ":: "+WormC2Domain) {
		t.Fatalf("expected IPv4 + IPv6 C2 block lines, got: %s", updated)
	}
	if !IsHostsBlocked(updated) {
		t.Fatal("expected IsHostsBlocked to return true")
	}
	if IsHostsBlocked("# 0.0.0.0 " + WormC2Domain + "\r\n# :: " + WormC2Domain) {
		t.Fatal("commented lines must not count as blocked")
	}
	// Idempotent second call
	_, changed2 := UpdateHostsContent(updated)
	if changed2 {
		t.Fatal("expected second UpdateHostsContent call to be idempotent")
	}
}

func TestRealSamplesIfPresent(t *testing.T) {
	if sampleDir := os.Getenv("SAMPLE_DIR"); sampleDir != "" {
		stage1 := filepath.Join(sampleDir, "More documents                                      .exe")
		if _, err := os.Stat(stage1); err == nil {
			ok, reason := IsWormExecutable(stage1)
			if !ok {
				t.Fatalf("failed to detect Stage-1 sample %s", stage1)
			}
			t.Logf("Detected Stage-1 sample: %s", reason)
		}

		bat := filepath.Join(sampleDir, "Open Document.bat")
		if _, err := os.Stat(bat); err == nil {
			if !IsWormBatchFile(bat) {
				t.Fatalf("failed to detect batch dropper %s", bat)
			}
		}
	}

	// Ensure our own compiled cleaner executables are NEVER flagged (even if placed on a USB drive!)
	for _, selfBin := range []string{
		filepath.Join("..", "dist", "EthiopiaWormCleaner_64bit.exe"),
		filepath.Join("..", "dist", "EthiopiaWormCleaner_32bit.exe"),
	} {
		if _, err := os.Stat(selfBin); err == nil {
			if ok, reason := IsWormExecutable(selfBin); ok {
				t.Fatalf("self false positive on %s: %s", selfBin, reason)
			}
		}
	}

	selfBat := filepath.Join("..", "dist", "EthiopiaWormCleaner.bat")
	if _, err := os.Stat(selfBat); err == nil {
		if IsWormBatchFile(selfBat) {
			t.Fatalf("self false positive on %s", selfBat)
		}
	}

	// Ensure legitimate non-worm files are not flagged
	tmp := t.TempDir()
	benignBat := filepath.Join(tmp, "hello.bat")
	_ = os.WriteFile(benignBat, []byte("@echo off\necho Hello World\n"), 0644)
	if IsWormBatchFile(benignBat) {
		t.Fatal("false positive on benign .bat")
	}
	benignExe := filepath.Join(tmp, "fake.exe")
	_ = os.WriteFile(benignExe, append([]byte("MZ\x90\x00"), make([]byte, 4096)...), 0644)
	if ok, _ := IsWormExecutable(benignExe); ok {
		t.Fatal("false positive on benign .exe")
	}
}
