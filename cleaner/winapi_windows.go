//go:build windows

package cleaner

import (
	"fmt"
	"os/exec"
	"strings"
	"syscall"
	"unsafe"
)

var (
	modKernel32 = syscall.NewLazyDLL("kernel32.dll")
	modAdvapi32 = syscall.NewLazyDLL("advapi32.dll")
	modShell32  = syscall.NewLazyDLL("shell32.dll")

	procCreateToolhelp32Snapshot  = modKernel32.NewProc("CreateToolhelp32Snapshot")
	procProcess32FirstW           = modKernel32.NewProc("Process32FirstW")
	procProcess32NextW            = modKernel32.NewProc("Process32NextW")
	procQueryFullProcessImageName = modKernel32.NewProc("QueryFullProcessImageNameW")
	procGetLogicalDrives          = modKernel32.NewProc("GetLogicalDrives")
	procGetDriveTypeW             = modKernel32.NewProc("GetDriveTypeW")
	procGetVolumeInformationW     = modKernel32.NewProc("GetVolumeInformationW")
	procGetFileAttributesW        = modKernel32.NewProc("GetFileAttributesW")
	procSetFileAttributesW        = modKernel32.NewProc("SetFileAttributesW")

	procRegCreateKeyExW = modAdvapi32.NewProc("RegCreateKeyExW")
	procRegDeleteValueW = modAdvapi32.NewProc("RegDeleteValueW")
	procRegDeleteTreeW  = modAdvapi32.NewProc("RegDeleteTreeW")
	procRegSetValueExW  = modAdvapi32.NewProc("RegSetValueExW")

	procIsUserAnAdmin = modShell32.NewProc("IsUserAnAdmin")
)

const (
	TH32CS_SNAPPROCESS             = 0x00000002
	PROCESS_QUERY_LIMITED_INFO     = 0x1000
	PROCESS_TERMINATE              = 0x0001
	DRIVE_REMOVABLE                = 2
	DRIVE_FIXED                    = 3
	FILE_ATTRIBUTE_READONLY        = 0x1
	FILE_ATTRIBUTE_HIDDEN          = 0x2
	FILE_ATTRIBUTE_SYSTEM          = 0x4
	FILE_ATTRIBUTE_DIRECTORY       = 0x10
	FILE_ATTRIBUTE_NORMAL          = 0x80
	INVALID_FILE_ATTRIBUTES        = 0xFFFFFFFF
	KEY_ALL_ACCESS                 = 0xF003F
	KEY_SET_VALUE                  = 0x0002
	KEY_QUERY_VALUE                = 0x0001
	REG_SZ                         = 1
	REG_DWORD                      = 4
	HKEY_CURRENT_USER              = syscall.HKEY_CURRENT_USER
	HKEY_LOCAL_MACHINE             = syscall.HKEY_LOCAL_MACHINE
)

type processEntry32W struct {
	Size              uint32
	Usage             uint32
	ProcessID         uint32
	DefaultHeapID     uintptr
	ModuleID          uint32
	Threads           uint32
	ParentProcessID   uint32
	PriClassBase      int32
	Flags             uint32
	ExeFile           [260]uint16
}

// ProcInfo describes a running Windows process.
type ProcInfo struct {
	PID  uint32
	Name string
	Path string
}

// IsAdmin checks whether the current process has Administrator privileges.
func IsAdmin() bool {
	r, _, _ := procIsUserAnAdmin.Call()
	return r != 0
}

// ListProcesses enumerates all running processes and resolves their full image paths.
func ListProcesses() ([]ProcInfo, error) {
	snap, _, err := procCreateToolhelp32Snapshot.Call(TH32CS_SNAPPROCESS, 0)
	if snap == uintptr(syscall.InvalidHandle) {
		return nil, err
	}
	defer syscall.CloseHandle(syscall.Handle(snap))

	var entry processEntry32W
	entry.Size = uint32(unsafe.Sizeof(entry))
	r, _, err := procProcess32FirstW.Call(snap, uintptr(unsafe.Pointer(&entry)))
	if r == 0 {
		return nil, err
	}
	var procs []ProcInfo
	for {
		name := syscall.UTF16ToString(entry.ExeFile[:])
		path := queryProcessPath(entry.ProcessID)
		procs = append(procs, ProcInfo{
			PID:  entry.ProcessID,
			Name: name,
			Path: path,
		})
		r, _, _ = procProcess32NextW.Call(snap, uintptr(unsafe.Pointer(&entry)))
		if r == 0 {
			break
		}
	}
	return procs, nil
}

func queryProcessPath(pid uint32) string {
	h, err := syscall.OpenProcess(PROCESS_QUERY_LIMITED_INFO, false, pid)
	if err != nil {
		return ""
	}
	defer syscall.CloseHandle(h)
	buf := make([]uint16, 1024)
	sz := uint32(len(buf))
	r, _, _ := procQueryFullProcessImageName.Call(
		uintptr(h), 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&sz)),
	)
	if r == 0 {
		return ""
	}
	return syscall.UTF16ToString(buf[:sz])
}

// TerminatePID forcibly terminates a process by PID.
func TerminatePID(pid uint32) error {
	h, err := syscall.OpenProcess(PROCESS_TERMINATE, false, pid)
	if err != nil {
		return err
	}
	defer syscall.CloseHandle(h)
	return syscall.TerminateProcess(h, 1)
}

// DriveDesc describes a mounted Windows drive.
type DriveDesc struct {
	Root      string // e.g. "C:\"
	DriveType uint32
	Label     string
	Serial    uint32
}

// ListDrives enumerates all ready fixed and removable drives.
func ListDrives() []DriveDesc {
	mask, _, _ := procGetLogicalDrives.Call()
	var drives []DriveDesc
	for i := uint(0); i < 26; i++ {
		if (mask & (1 << i)) == 0 {
			continue
		}
		root := fmt.Sprintf(`%c:\`, 'A'+i)
		rootPtr, _ := syscall.UTF16PtrFromString(root)
		dt, _, _ := procGetDriveTypeW.Call(uintptr(unsafe.Pointer(rootPtr)))
		if dt != DRIVE_REMOVABLE && dt != DRIVE_FIXED {
			continue
		}
		volName := make([]uint16, 261)
		var serial uint32
		r, _, _ := procGetVolumeInformationW.Call(
			uintptr(unsafe.Pointer(rootPtr)),
			uintptr(unsafe.Pointer(&volName[0])), uintptr(len(volName)),
			uintptr(unsafe.Pointer(&serial)),
			0, 0, 0, 0,
		)
		if r == 0 {
			// Drive not ready (e.g., empty card reader slot)
			continue
		}
		drives = append(drives, DriveDesc{
			Root:      root,
			DriveType: uint32(dt),
			Label:     syscall.UTF16ToString(volName),
			Serial:    serial,
		})
	}
	return drives
}

// GetVolumeSerial returns the uint32 volume serial of a drive root like "C:\".
func GetVolumeSerial(root string) (uint32, error) {
	if !strings.HasSuffix(root, `\`) {
		root += `\`
	}
	rootPtr, err := syscall.UTF16PtrFromString(root)
	if err != nil {
		return 0, err
	}
	var serial uint32
	r, _, callErr := procGetVolumeInformationW.Call(
		uintptr(unsafe.Pointer(rootPtr)),
		0, 0,
		uintptr(unsafe.Pointer(&serial)),
		0, 0, 0, 0,
	)
	if r == 0 {
		return 0, callErr
	}
	return serial, nil
}

// ClearHiddenSystemAttrs strips Hidden, System, and ReadOnly attributes from a file or directory.
func ClearHiddenSystemAttrs(path string) bool {
	p, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return false
	}
	attrs, _, _ := procGetFileAttributesW.Call(uintptr(unsafe.Pointer(p)))
	if attrs == INVALID_FILE_ATTRIBUTES {
		return false
	}
	mask := uint32(FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM | FILE_ATTRIBUTE_READONLY)
	if (uint32(attrs) & mask) == 0 {
		return false
	}
	newAttrs := uint32(attrs) &^ mask
	if newAttrs == 0 {
		newAttrs = FILE_ATTRIBUTE_NORMAL
	}
	r, _, _ := procSetFileAttributesW.Call(uintptr(unsafe.Pointer(p)), uintptr(newAttrs))
	return r != 0
}

// RegReadString reads a REG_SZ value from the Windows Registry.
func RegReadString(root syscall.Handle, subKey, valName string) (string, bool) {
	subPtr, err := syscall.UTF16PtrFromString(subKey)
	if err != nil {
		return "", false
	}
	var h syscall.Handle
	if err := syscall.RegOpenKeyEx(root, subPtr, 0, KEY_QUERY_VALUE, &h); err != nil {
		return "", false
	}
	defer syscall.RegCloseKey(h)

	var valPtr *uint16
	if valName != "" {
		valPtr, err = syscall.UTF16PtrFromString(valName)
		if err != nil {
			return "", false
		}
	}
	var typ uint32
	var sz uint32
	if err := syscall.RegQueryValueEx(h, valPtr, nil, &typ, nil, &sz); err != nil || sz == 0 {
		return "", false
	}
	buf := make([]uint16, sz/2+1)
	if err := syscall.RegQueryValueEx(h, valPtr, nil, &typ, (*byte)(unsafe.Pointer(&buf[0])), &sz); err != nil {
		return "", false
	}
	return syscall.UTF16ToString(buf), true
}

// RegWriteString creates/opens a registry key and writes a REG_SZ value.
func RegWriteString(root syscall.Handle, subKey, valName, data string) error {
	subPtr, err := syscall.UTF16PtrFromString(subKey)
	if err != nil {
		return err
	}
	var h syscall.Handle
	var disp uint32
	r, _, _ := procRegCreateKeyExW.Call(
		uintptr(root), uintptr(unsafe.Pointer(subPtr)), 0, 0, 0,
		KEY_SET_VALUE|KEY_QUERY_VALUE, 0,
		uintptr(unsafe.Pointer(&h)), uintptr(unsafe.Pointer(&disp)),
	)
	if r != 0 {
		return syscall.Errno(r)
	}
	defer syscall.RegCloseKey(h)

	var valPtr *uint16
	if valName != "" {
		valPtr, err = syscall.UTF16PtrFromString(valName)
		if err != nil {
			return err
		}
	}
	u16, err := syscall.UTF16FromString(data)
	if err != nil {
		return err
	}
	r, _, _ = procRegSetValueExW.Call(
		uintptr(h), uintptr(unsafe.Pointer(valPtr)), 0, REG_SZ,
		uintptr(unsafe.Pointer(&u16[0])), uintptr(len(u16)*2),
	)
	if r != 0 {
		return syscall.Errno(r)
	}
	return nil
}

// RegWriteDWORD creates/opens a registry key and writes a REG_DWORD value.
func RegWriteDWORD(root syscall.Handle, subKey, valName string, val uint32) error {
	subPtr, err := syscall.UTF16PtrFromString(subKey)
	if err != nil {
		return err
	}
	var h syscall.Handle
	var disp uint32
	r, _, _ := procRegCreateKeyExW.Call(
		uintptr(root), uintptr(unsafe.Pointer(subPtr)), 0, 0, 0,
		KEY_SET_VALUE|KEY_QUERY_VALUE, 0,
		uintptr(unsafe.Pointer(&h)), uintptr(unsafe.Pointer(&disp)),
	)
	if r != 0 {
		return syscall.Errno(r)
	}
	defer syscall.RegCloseKey(h)

	valPtr, err := syscall.UTF16PtrFromString(valName)
	if err != nil {
		return err
	}
	r, _, _ = procRegSetValueExW.Call(
		uintptr(h), uintptr(unsafe.Pointer(valPtr)), 0, REG_DWORD,
		uintptr(unsafe.Pointer(&val)), 4,
	)
	if r != 0 {
		return syscall.Errno(r)
	}
	return nil
}

// RegDeleteValue deletes a named value under a registry key (returns true if deleted).
func RegDeleteValue(root syscall.Handle, subKey, valName string) bool {
	subPtr, err := syscall.UTF16PtrFromString(subKey)
	if err != nil {
		return false
	}
	var h syscall.Handle
	if err := syscall.RegOpenKeyEx(root, subPtr, 0, KEY_SET_VALUE, &h); err != nil {
		return false
	}
	defer syscall.RegCloseKey(h)
	valPtr, err := syscall.UTF16PtrFromString(valName)
	if err != nil {
		return false
	}
	r, _, _ := procRegDeleteValueW.Call(uintptr(h), uintptr(unsafe.Pointer(valPtr)))
	return r == 0
}

// RegDeleteTree recursively deletes a registry subkey (returns true if deleted).
func RegDeleteTree(root syscall.Handle, subKey string) bool {
	subPtr, err := syscall.UTF16PtrFromString(subKey)
	if err != nil {
		return false
	}
	r, _, _ := procRegDeleteTreeW.Call(uintptr(root), uintptr(unsafe.Pointer(subPtr)))
	return r == 0
}

// RunHidden executes a Windows utility without flashing a console window.
func RunHidden(name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	out, err := cmd.CombinedOutput()
	return string(out), err
}
