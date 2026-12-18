# InstallTrace

**Monitor what any Windows installer adds to your PC and clean up leftovers safely.**

InstallTrace is a zero-dependency Windows utility (PowerShell 5.1+ / built-in WPF GUI) that records every file, directory, shortcut, and registry entry created during a software installation, saves a structured session manifest, and lets you cleanly remove everything later.

---

## Key Features

- **Zero External Dependencies**: Built on native Windows PowerShell 5.1 and .NET WPF. Works out of the box on Windows 10 and Windows 11.
- **Portable for Every Windows PC**: Uses Windows environment variables and KnownFolders (`%ProgramFiles%`, `%ProgramData%`, `%APPDATA%`, `%LOCALAPPDATA%`, Desktop, Start Menu) with zero hardcoded paths.
- **Hybrid Snapshot + Real-Time Tracking**:
  - **Before/After Diff**: Captures created/modified files, directories, Start Menu/Desktop shortcuts, and key Registry hives (`Uninstall`, `Run`/`RunOnce`, `Software`).
  - **Multi-Backend Live Watcher**: Supports `FileSystemWatcher` (no setup), Windows Security Audit Log `Event ID 4663`, and `Sysmon` `Event ID 11` (auto-detected).
- **Safe, Reversible Cleanup**:
  - Sends deleted files and shortcuts to the **Recycle Bin** by default (use `-Permanent` to bypass).
  - Automatically exports `.reg` backups before removing any registry keys or values.
  - Built-in **Protected System Path Guards** prevent accidental deletion of Windows system directories or root registry hives.
  - Supports `-DryRun` preview before making any changes.
- **Both Desktop GUI & CLI**: Double-click `Launch-GUI.bat` for a modern dark-mode desktop UI, or use `InstallTrace.ps1` from PowerShell.

---

## Quick Start

### Option 1: Desktop GUI (Recommended)
1. Download or clone the `InstallTrace` folder.
2. Double-click **`Launch-GUI.bat`**.
3. On the **Track Installer** tab, browse for an `.exe`/`.msi` installer (or leave it blank for Manual Watch mode) and click **Start Tracking**.
4. When the installation finishes, go to **Recorded Sessions & Cleanup** to inspect everything that was added or click **Clean to Recycle Bin**.

> **Tip:** Run `Launch-GUI.bat` (or PowerShell) **as Administrator** when tracking installers that write to `C:\Program Files` or `HKLM\SOFTWARE`.

### Option 2: Command Line (CLI)

```powershell
# 1. Track an installer automatically
.\InstallTrace.ps1 track -Installer "C:\Downloads\MyAppSetup.exe" -Name "MyApp"

# 2. Or start a manual watch session (press Q when done)
.\InstallTrace.ps1 watch -Name "ManualApp"

# 3. List all recorded install sessions
.\InstallTrace.ps1 list

# 4. Inspect a session's full report
.\InstallTrace.ps1 show -Session "MyApp_20261218_010500"

# 5. Preview cleanup (Dry Run)
.\InstallTrace.ps1 clean -Session "MyApp_20261218_010500" -DryRun

# 6. Clean up (moves files to Recycle Bin + exports .reg backups)
.\InstallTrace.ps1 clean -Session "MyApp_20261218_010500"
```

---

## Watcher Backends

InstallTrace automatically picks the best available backend (`-Backend Auto`), or you can choose one explicitly:

| Backend | Setup Required | Process Attribution | Notes |
| :--- | :--- | :--- | :--- |
| `FileSystemWatcher` | None | Snapshot + Live | Works out of the box on any Windows PC |
| `SecurityAudit` | Admin (`audit -Enable`) | Exact (Event ID 4663) | Built into Windows; enable via `.\InstallTrace.ps1 audit -Enable` |
| `Sysmon` | Sysmon64 installed | Exact (Event ID 11) | Kernel-level attribution; portable config in `config\sysmon-config.xml` |

---

## Configuration

Default settings live in `config\default-config.json`. To customize watched paths, exclusions, or cleanup defaults without editing repo files, create `%LOCALAPPDATA%\InstallTrace\config.json` with any overrides.

Recorded sessions and `.reg` backups are stored in:
```text
%LOCALAPPDATA%\InstallTrace\sessions\<SessionId>\
├── manifest.json
├── summary.txt
└── backups\
```

---

## Running Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

---

## License

MIT License — see [LICENSE](LICENSE).
