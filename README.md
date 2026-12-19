# Ethiopia USB Worm Cleaner & PC Immunizer

A portable, zero-dependency, one-click Windows tool that completely removes the **"Ethiopia" / `More documents .exe` / `Open Document.bat` / `Brigadier` (`Windows Explorers.exe`)** USB worm, restores hidden USB flash drive files, and **permanently immunizes** the PC so the worm can never run or spread again.

## How to Use (For End Users)
1. Plug in any infected USB flash drives (do **not** open any `.bat` or `.exe` on them).
2. Run the right version for your PC:
   - **Windows 10 / 11 (64-bit, most PCs):** double-click **`EthiopiaWormCleaner_64bit.exe`**
   - **Windows 10 / 11 (32-bit):** double-click **`EthiopiaWormCleaner_32bit.exe`**
   - **Windows 7 / 8 / 8.1 (or any Windows version, universal fallback):** double-click **`EthiopiaWormCleaner_Win7_Universal.bat`**
3. Click **Yes** when Windows asks for Administrator permission.
4. Click **"Clean & Protect PC (One Click)"** (or press **`1`** in the Win7 universal script).

You can also run it anytime later and click **"Clean USB Drives Only"** to safely sanitize a friend's infected USB stick and unhide their files.

### Silent CLI Mode (for IT Admins / Computer Labs)
```cmd
EthiopiaWormCleaner_64bit.exe --auto
EthiopiaWormCleaner_64bit.exe --usb-only
```

## What It Removes & Fixes
1. **Terminates all active worm processes** (including the dual-process watchdog `Life-main` / `Life-Guard`, renamed copies, and temp `%TEMP%\rlgms*\eng.exe` / `rf.exe` droppers) verified by PE signature (`LegalCopyright = 3F89C700331F900C`)—never touches genuine `C:\Windows\explorer.exe` or `svchost.exe`.
2. **Removes all persistence & hijacks:**
   - `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\Explorers` & `StartupApproved\Run\Explorers`
   - Spoofed file-class hijack `HKCU\Software\Classes\.exe<U+009D>` and `HKCU\Software\Classes\exefiles`
   - Batch dropper key `HKCU\Software\bt` and tampered Smadav `HKCU\Software\SMADΔV\DateLock`
   - All worm tracking values under `HKCU\Software\Microsoft\Microsoft` (`STR`, `SLK`, `DTX`, `DTC`, `ZRP`, `NMI`, `MT`, `EV`, `EM`, `CXE`, `ADN`)
3. **Unlocks ACL-denied hidden folders & deletes worm files:**
   - Reads the worm's own randomized install paths from `STR` before deleting them
   - Strips `cacls /d` deny permissions (`icacls /remove:d`) and Recycle Bin `desktop.ini` disguises
   - Removes `%USERPROFILE%\AppData\Roaming\Microsoft\Microsoft\Jnt`, `\m`, `%USERPROFILE%\scr`, `%USERPROFILE%\scf`, `%TEMP%\rlgms*`, spoofed `<Drive>:\System_VoIume_lnformation` (never touching real `System Volume Information`), `<Drive>:\sefera\Jnt`, and optionally `Desktop\Ethiopia`.
4. **Removes malicious Windows Defender exclusions** added by the worm (`Remove-MpPreference`).
5. **Cleans connected USB drives & restores hidden files:** deletes verified worm `.exe` and `.bat` droppers (`Open Document.bat`, `Unhide Files.bat`, `Show Hidden Files.bat`, `More documents   .exe`, spoofed `FoIder.exe`/`FiIe.exe`) and unhides genuine user files/folders.

## How Permanent Immunization Works (4 Layers)
1. **Native Worm Kill-Switch (`TWM` Vaccine):** Computes your system drive's exact `VolumeSerial` kill-switch code (`+16` ASCII shift) and writes it to `HKCU\Software\Microsoft\Microsoft\TWM`. Both Stage 1 and Stage 2 check this value at startup and **exit immediately** if it matches.
2. **C2 / Auto-Update Sinkhole (`hosts` file):** Blocks `clear-march.firebaseapp.com` (`0.0.0.0`) so the worm can never report host data or download remote updates from `/DPU`.
3. **Windows IFEO Execution Blocks:** Blocks the worm's spoofed binary names (`svcnost.exe`, `svcnosts.exe`, `explorers.exe`, `RENF.exe`, `Windows Explorers.exe`) via `Image File Execution Options`.
4. **USB AutoRun Hardening:** Sets `NoDriveTypeAutoRun = 0xFF` in Windows Explorer policies.
