//go:build windows

package main

import (
	"fmt"
	"os"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"unsafe"

	"ethiopia-worm-cleaner/cleaner"
)

var (
	modUser32   = syscall.NewLazyDLL("user32.dll")
	modGdi32    = syscall.NewLazyDLL("gdi32.dll")
	modComctl32 = syscall.NewLazyDLL("comctl32.dll")
	modKernel32 = syscall.NewLazyDLL("kernel32.dll")

	procGetModuleHandleW      = modKernel32.NewProc("GetModuleHandleW")
	procInitCommonControlsEx  = modComctl32.NewProc("InitCommonControlsEx")
	procRegisterClassExW      = modUser32.NewProc("RegisterClassExW")
	procCreateWindowExW       = modUser32.NewProc("CreateWindowExW")
	procShowWindow            = modUser32.NewProc("ShowWindow")
	procUpdateWindow          = modUser32.NewProc("UpdateWindow")
	procGetMessageW           = modUser32.NewProc("GetMessageW")
	procTranslateMessage      = modUser32.NewProc("TranslateMessage")
	procDispatchMessageW      = modUser32.NewProc("DispatchMessageW")
	procDefWindowProcW        = modUser32.NewProc("DefWindowProcW")
	procPostQuitMessage       = modUser32.NewProc("PostQuitMessage")
	procSendMessageW          = modUser32.NewProc("SendMessageW")
	procPostMessageW          = modUser32.NewProc("PostMessageW")
	procSetWindowTextW        = modUser32.NewProc("SetWindowTextW")
	procEnableWindow          = modUser32.NewProc("EnableWindow")
	procLoadCursorW           = modUser32.NewProc("LoadCursorW")
	procLoadIconW             = modUser32.NewProc("LoadIconW")
	procMessageBoxW           = modUser32.NewProc("MessageBoxW")
	procGetSystemMetrics      = modUser32.NewProc("GetSystemMetrics")
	procCreateFontW           = modGdi32.NewProc("CreateFontW")
	procCreateSolidBrush      = modGdi32.NewProc("CreateSolidBrush")
	procSetBkMode             = modGdi32.NewProc("SetBkMode")
	procSetTextColor          = modGdi32.NewProc("SetTextColor")
)

const (
	WS_OVERLAPPEDWINDOW = 0x00CF0000
	WS_MAXIMIZEBOX      = 0x00010000
	WS_THICKFRAME       = 0x00040000
	WS_VISIBLE          = 0x10000000
	WS_CHILD            = 0x40000000
	WS_TABSTOP          = 0x00010000
	WS_VSCROLL          = 0x00200000
	WS_BORDER           = 0x00800000
	WS_EX_CLIENTEDGE    = 0x00000200

	BS_PUSHBUTTON    = 0x00000000
	BS_DEFPUSHBUTTON = 0x00000001
	BS_AUTOCHECKBOX  = 0x00000003
	BM_GETCHECK      = 0x00F0
	BM_SETCHECK      = 0x00F1
	BST_CHECKED      = 1

	ES_MULTILINE   = 0x0004
	ES_AUTOVSCROLL = 0x0040
	ES_READONLY    = 0x0800
	EM_SETSEL      = 0x00B1
	EM_REPLACESEL  = 0x00C2

	PBM_SETRANGE32 = 0x0406
	PBM_SETPOS     = 0x0402

	WM_CREATE         = 0x0001
	WM_DESTROY        = 0x0002
	WM_SETFONT        = 0x0030
	WM_COMMAND        = 0x0111
	WM_CTLCOLORSTATIC = 0x0138
	WM_APP_LOG        = 0x8001
	WM_APP_DONE       = 0x8002

	SW_SHOW       = 5
	IDC_ARROW     = 32512
	SM_CXSCREEN   = 0
	SM_CYSCREEN   = 1
	TRANSPARENT   = 1
	MB_OK         = 0x00000000
	MB_ICONINFO   = 0x00000040
	MB_ICONWARN   = 0x00000030

	ID_BTN_CLEAN_ALL = 101
	ID_BTN_CLEAN_USB = 102
	ID_CHK_DESKTOP   = 103
	ID_PROGRESS      = 104
	ID_LOG_EDIT      = 105
	ID_STATUS_LBL    = 106
)

type wndClassExW struct {
	Size       uint32
	Style      uint32
	WndProc    uintptr
	ClsExtra   int32
	WndExtra   int32
	Instance   uintptr
	Icon       uintptr
	Cursor     uintptr
	Background uintptr
	MenuName   *uint16
	ClassName  *uint16
	IconSm     uintptr
}

type msgStruct struct {
	Hwnd    uintptr
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	Pt      struct{ X, Y int32 }
}

type initCommonControlsExStruct struct {
	Size uint32
	ICC  uint32
}

type uiState struct {
	hwndMain     uintptr
	hwndTitle    uintptr
	hwndSub      uintptr
	hwndStatus   uintptr
	hwndBtnAll   uintptr
	hwndBtnUSB   uintptr
	hwndChkDesk  uintptr
	hwndProgress uintptr
	hwndLog      uintptr

	fontTitle  uintptr
	fontBody   uintptr
	fontBold   uintptr
	fontMono   uintptr
	brushBg    uintptr

	mu         sync.Mutex
	busy       bool
	pendingLog []string
	lastPct    int
	lastReport *cleaner.Report
}

var app uiState

func u16(s string) *uint16 {
	p, _ := syscall.UTF16PtrFromString(s)
	return p
}

func makeFont(name string, height int32, weight int32) uintptr {
	h, _, _ := procCreateFontW.Call(
		uintptr(height), 0, 0, 0,
		uintptr(weight), 0, 0, 0,
		1, 0, 0, 5, 0,
		uintptr(unsafe.Pointer(u16(name))),
	)
	return h
}

func setFont(hwnd, font uintptr) {
	procSendMessageW.Call(hwnd, WM_SETFONT, font, 1)
}

func appendLogUI(text string) {
	// Move caret to end and insert text
	procSendMessageW.Call(app.hwndLog, EM_SETSEL, ^uintptr(0), ^uintptr(0))
	procSendMessageW.Call(app.hwndLog, EM_REPLACESEL, 0, uintptr(unsafe.Pointer(u16(text+"\r\n"))))
}

func refreshStatusLabel() {
	twm, hosts, ifeo := cleaner.CheckImmunizationStatus()
	adminStr := "Administrator"
	if !cleaner.IsAdmin() {
		adminStr = "Standard User (re-run as Admin for full protection)"
	}
	var status string
	if twm && hosts && ifeo {
		status = fmt.Sprintf("Status: PROTECTED  |  Kill-switch: ON  |  C2 Block: ON  |  IFEO Block: ON  (%s)", adminStr)
	} else if twm {
		status = fmt.Sprintf("Status: PARTIALLY PROTECTED  |  Click below to finish full cleanup & hardening  (%s)", adminStr)
	} else {
		status = fmt.Sprintf("Status: NOT PROTECTED YET  |  Click 'Clean & Protect PC' to remove worm & immunize  (%s)", adminStr)
	}
	procSetWindowTextW.Call(app.hwndStatus, uintptr(unsafe.Pointer(u16(status))))
}

func startJob(usbOnly bool) {
	app.mu.Lock()
	if app.busy {
		app.mu.Unlock()
		return
	}
	app.busy = true
	app.pendingLog = nil
	app.lastPct = 0
	app.mu.Unlock()

	procEnableWindow.Call(app.hwndBtnAll, 0)
	procEnableWindow.Call(app.hwndBtnUSB, 0)
	procEnableWindow.Call(app.hwndChkDesk, 0)
	procSendMessageW.Call(app.hwndProgress, PBM_SETPOS, 2, 0)
	procSetWindowTextW.Call(app.hwndLog, uintptr(unsafe.Pointer(u16(""))))

	chk, _, _ := procSendMessageW.Call(app.hwndChkDesk, BM_GETCHECK, 0, 0)
	opts := cleaner.Options{
		RemoveDesktopEthiopia: chk == BST_CHECKED,
		USBOnly:               usbOnly,
	}

	go func() {
		rep := cleaner.RunFullCleanAndProtect(opts, func(pct int, msg string) {
			app.mu.Lock()
			app.pendingLog = append(app.pendingLog, msg)
			if pct > app.lastPct {
				app.lastPct = pct
			}
			app.mu.Unlock()
			procPostMessageW.Call(app.hwndMain, WM_APP_LOG, 0, 0)
		})
		app.mu.Lock()
		app.lastReport = &rep
		app.busy = false
		app.mu.Unlock()
		procPostMessageW.Call(app.hwndMain, WM_APP_DONE, 0, 0)
	}()
}

func wndProc(hwnd uintptr, msg uint32, wParam, lParam uintptr) uintptr {
	switch msg {
	case WM_CREATE:
		hInst, _, _ := procGetModuleHandleW.Call(0)
		app.hwndMain = hwnd
		app.fontTitle = makeFont("Segoe UI", -22, 700)
		app.fontBold = makeFont("Segoe UI", -15, 600)
		app.fontBody = makeFont("Segoe UI", -14, 400)
		app.fontMono = makeFont("Consolas", -13, 400)
		app.brushBg, _, _ = procCreateSolidBrush.Call(0x00F7F9FB) // Soft light gray-white (BGR)

		app.hwndTitle, _, _ = procCreateWindowExW.Call(
			0, uintptr(unsafe.Pointer(u16("STATIC"))),
			uintptr(unsafe.Pointer(u16("Ethiopia USB Worm Cleaner & PC Immunizer"))),
			WS_CHILD|WS_VISIBLE, 22, 18, 600, 30, hwnd, 0, hInst, 0,
		)
		setFont(app.hwndTitle, app.fontTitle)

		app.hwndSub, _, _ = procCreateWindowExW.Call(
			0, uintptr(unsafe.Pointer(u16("STATIC"))),
			uintptr(unsafe.Pointer(u16("Removes 'More documents .exe' / 'Open Document.bat' / Brigadier, restores hidden USB files, and permanently blocks re-infection."))),
			WS_CHILD|WS_VISIBLE, 22, 50, 600, 36, hwnd, 0, hInst, 0,
		)
		setFont(app.hwndSub, app.fontBody)

		app.hwndStatus, _, _ = procCreateWindowExW.Call(
			0, uintptr(unsafe.Pointer(u16("STATIC"))),
			uintptr(unsafe.Pointer(u16("Checking PC protection status..."))),
			WS_CHILD|WS_VISIBLE, 22, 92, 600, 22, hwnd, ID_STATUS_LBL, hInst, 0,
		)
		setFont(app.hwndStatus, app.fontBold)

		app.hwndChkDesk, _, _ = procCreateWindowExW.Call(
			0, uintptr(unsafe.Pointer(u16("BUTTON"))),
			uintptr(unsafe.Pointer(u16(`Also remove Desktop\Ethiopia folder (recommended)`))),
			WS_CHILD|WS_VISIBLE|WS_TABSTOP|BS_AUTOCHECKBOX, 22, 122, 420, 24, hwnd, ID_CHK_DESKTOP, hInst, 0,
		)
		setFont(app.hwndChkDesk, app.fontBody)
		procSendMessageW.Call(app.hwndChkDesk, BM_SETCHECK, BST_CHECKED, 0)

		app.hwndBtnAll, _, _ = procCreateWindowExW.Call(
			0, uintptr(unsafe.Pointer(u16("BUTTON"))),
			uintptr(unsafe.Pointer(u16("Clean && Protect PC (One Click)"))),
			WS_CHILD|WS_VISIBLE|WS_TABSTOP|BS_DEFPUSHBUTTON, 22, 156, 360, 42, hwnd, ID_BTN_CLEAN_ALL, hInst, 0,
		)
		setFont(app.hwndBtnAll, app.fontBold)

		app.hwndBtnUSB, _, _ = procCreateWindowExW.Call(
			0, uintptr(unsafe.Pointer(u16("BUTTON"))),
			uintptr(unsafe.Pointer(u16("Clean USB Drives Only"))),
			WS_CHILD|WS_VISIBLE|WS_TABSTOP|BS_PUSHBUTTON, 396, 156, 226, 42, hwnd, ID_BTN_CLEAN_USB, hInst, 0,
		)
		setFont(app.hwndBtnUSB, app.fontBody)

		app.hwndProgress, _, _ = procCreateWindowExW.Call(
			0, uintptr(unsafe.Pointer(u16("msctls_progress32"))), 0,
			WS_CHILD|WS_VISIBLE, 22, 210, 600, 20, hwnd, ID_PROGRESS, hInst, 0,
		)
		procSendMessageW.Call(app.hwndProgress, PBM_SETRANGE32, 0, 100)

		app.hwndLog, _, _ = procCreateWindowExW.Call(
			WS_EX_CLIENTEDGE, uintptr(unsafe.Pointer(u16("EDIT"))),
			uintptr(unsafe.Pointer(u16("Ready. Plug in any infected USB flash drives now, then click 'Clean & Protect PC (One Click)'.\r\n"))),
			WS_CHILD|WS_VISIBLE|WS_VSCROLL|ES_MULTILINE|ES_AUTOVSCROLL|ES_READONLY,
			22, 240, 600, 230, hwnd, ID_LOG_EDIT, hInst, 0,
		)
		setFont(app.hwndLog, app.fontMono)

		refreshStatusLabel()
		return 0

	case WM_CTLCOLORSTATIC:
		procSetBkMode.Call(wParam, TRANSPARENT)
		if lParam == app.hwndStatus {
			twm, hosts, _ := cleaner.CheckImmunizationStatus()
			if twm && hosts {
				procSetTextColor.Call(wParam, 0x00507F0F) // Emerald green (BGR)
			} else {
				procSetTextColor.Call(wParam, 0x001458B8) // Deep amber/orange (BGR)
			}
		} else {
			procSetTextColor.Call(wParam, 0x00282828)
		}
		return app.brushBg

	case WM_COMMAND:
		id := wParam & 0xFFFF
		switch id {
		case ID_BTN_CLEAN_ALL:
			startJob(false)
		case ID_BTN_CLEAN_USB:
			startJob(true)
		}
		return 0

	case WM_APP_LOG:
		app.mu.Lock()
		msgs := app.pendingLog
		app.pendingLog = nil
		pct := app.lastPct
		app.mu.Unlock()
		procSendMessageW.Call(app.hwndProgress, PBM_SETPOS, uintptr(pct), 0)
		for _, m := range msgs {
			appendLogUI(m)
		}
		return 0

	case WM_APP_DONE:
		app.mu.Lock()
		msgs := app.pendingLog
		app.pendingLog = nil
		rep := app.lastReport
		app.mu.Unlock()
		for _, m := range msgs {
			appendLogUI(m)
		}
		procSendMessageW.Call(app.hwndProgress, PBM_SETPOS, 100, 0)
		procEnableWindow.Call(app.hwndBtnAll, 1)
		procEnableWindow.Call(app.hwndBtnUSB, 1)
		procEnableWindow.Call(app.hwndChkDesk, 1)
		refreshStatusLabel()

		if rep != nil {
			summary := fmt.Sprintf(
				"Cleanup & Protection Complete!\n\n"+
					"• Worm processes stopped: %d\n"+
					"• Registry hijacks cleaned: %d\n"+
					"• Worm files & folders removed: %d\n"+
					"• Hidden USB items restored: %d\n"+
					"• PC permanently immunized: %v\n\n"+
					"Your PC will now refuse to run this worm and cannot spread it to USB drives.",
				rep.ProcessesKilled, rep.RegistryItemsFixed,
				rep.FilesRemoved+rep.FoldersRemoved, rep.USBFilesUnhidden,
				rep.ImmunizationApplied,
			)
			icon := uintptr(MB_ICONINFO)
			if len(rep.Errors) > 0 {
				summary += fmt.Sprintf("\n\nNotes/Warnings: %d (see log window for details).", len(rep.Errors))
				icon = uintptr(MB_ICONWARN)
			}
			procMessageBoxW.Call(
				hwnd,
				uintptr(unsafe.Pointer(u16(summary))),
				uintptr(unsafe.Pointer(u16("Ethiopia Worm Cleaner"))),
				MB_OK|icon,
			)
		}
		return 0

	case WM_DESTROY:
		procPostQuitMessage.Call(0)
		return 0
	}
	ret, _, _ := procDefWindowProcW.Call(hwnd, uintptr(msg), wParam, lParam)
	return ret
}

func main() {
	// Optional headless CLI mode for IT admins (--auto or --usb-only)
	for _, arg := range os.Args[1:] {
		low := strings.ToLower(arg)
		if low == "--auto" || low == "/auto" || low == "--usb-only" || low == "/usb-only" {
			opts := cleaner.Options{
				RemoveDesktopEthiopia: true,
				USBOnly:               strings.Contains(low, "usb"),
			}
			cleaner.RunFullCleanAndProtect(opts, func(pct int, msg string) {
				fmt.Printf("[%3d%%] %s\n", pct, msg)
			})
			return
		}
	}

	runtime.LockOSThread()

	icc := initCommonControlsExStruct{Size: 8, ICC: 0x00004020} // ICC_PROGRESS_CLASS | ICC_STANDARD_CLASSES
	procInitCommonControlsEx.Call(uintptr(unsafe.Pointer(&icc)))

	hInst, _, _ := procGetModuleHandleW.Call(0)
	clsName := u16("EthiopiaWormCleanerWnd")

	icon, _, _ := procLoadIconW.Call(hInst, 1)
	cursor, _, _ := procLoadCursorW.Call(0, IDC_ARROW)
	bg, _, _ := procCreateSolidBrush.Call(0x00F7F9FB)

	wc := wndClassExW{
		Size:       uint32(unsafe.Sizeof(wndClassExW{})),
		WndProc:    syscall.NewCallback(wndProc),
		Instance:   hInst,
		Icon:       icon,
		IconSm:     icon,
		Cursor:     cursor,
		Background: bg,
		ClassName:  clsName,
	}
	procRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))

	const winW, winH = 660, 525
	scrW, _, _ := procGetSystemMetrics.Call(SM_CXSCREEN)
	scrH, _, _ := procGetSystemMetrics.Call(SM_CYSCREEN)
	x := (int(scrW) - winW) / 2
	y := (int(scrH) - winH) / 2
	if x < 0 {
		x = 50
	}
	if y < 0 {
		y = 50
	}

	style := uintptr(WS_OVERLAPPEDWINDOW &^ (WS_MAXIMIZEBOX | WS_THICKFRAME))
	hwnd, _, _ := procCreateWindowExW.Call(
		0,
		uintptr(unsafe.Pointer(clsName)),
		uintptr(unsafe.Pointer(u16("Ethiopia USB Worm Cleaner & Immunizer v1.0"))),
		style,
		uintptr(x), uintptr(y), winW, winH,
		0, 0, hInst, 0,
	)
	if hwnd == 0 {
		return
	}

	procShowWindow.Call(hwnd, SW_SHOW)
	procUpdateWindow.Call(hwnd)

	var m msgStruct
	for {
		r, _, _ := procGetMessageW.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0)
		if int32(r) <= 0 {
			break
		}
		procTranslateMessage.Call(uintptr(unsafe.Pointer(&m)))
		procDispatchMessageW.Call(uintptr(unsafe.Pointer(&m)))
	}
}
