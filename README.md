<p align="center">
  <img src="assets/File-Copier.png" alt="File Copier icon" width="128">
</p>

# File Copier

Copies the files in a list of Copy commands, with progress bars, pause and retry.

![Version](https://img.shields.io/badge/version-v1.01-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/File-Copier)

## ✨ Features

File Copier is a PowerShell/WPF tool that reads a text file of `Copy` lines, the kind you'd put in a .bat file, and copies every file for you, with a progress bar for the whole list and one for the file being copied.

- **Your lists as they are**: one `Copy "from" "to"` line per file. Xcopy and Robocopy lines and wildcards are read too; blank lines, `rem` and `@echo off` are passed over, and any other line is shown in red with the reason, never copied.
- **Checks first**: files that can't be found, files already at the other end, and drives without room for the list, before anything is copied.
- **Two progress bars**: the whole list (GB done, speed, time left) and the file being copied, plus progress on the taskbar button and in the title bar.
- **Pause, Resume and Stop**: Pause stops part-way through a file and Resume carries on from the same spot. Stop throws away the part-copied file (the original is never touched).
- **Copies the way robocopy does**: makes missing folders, skips files that are already there (your choice of four rules), tries a failed copy again after a wait, copies big files without Windows' cache (robocopy /J), and never leaves a half copy under the real name.
- **Carries on**: one failed file doesn't stop the rest. A full drive pauses the run and says so. The summary at the end has Retry failed.
- **When done**: play a sound, sleep or shut down the PC when it's finished (with 60 seconds to cancel).
- **Carries on after a restart**: if the PC or the app closes part-way, it offers to carry on next time.
- **Recent lists** and **copies to two drives at once**, each with its own bar.
- **Normal copying too**: Copy files... or Copy a folder... (or drag them onto the window), pick where they go, and it copies straight away with the same bars. Save list writes any list back as Copy lines.
- **Optional byte-by-byte check** of every copy, and the PC is kept awake while copying.

## 🖼️ Screenshots

![File Copier main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.

## 📦 Installation

1. Download `File-Copier-v1.01.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **File Copier.cmd** in the unzipped folder. It makes a **File Copier** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start File Copier.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry (if the version lives in a file of its own, add `"VersionFile": "src\\<file>.ps1"` to `build.json`; that file can call it `$script:<Name>Version`), runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\File Copier v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\File Copier.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start File Copier (the shortcut, the Start menu, or **File Copier.cmd**). You can also drop a list onto the shortcut.
2. **Open list...** (or drag the .txt, .bat or .cmd file onto the window). A list looks like this:

   ```
   Copy "D:\Videos\Holiday 2024.mp4" "E:\Backup\Videos\Holiday 2024.mp4"
   Copy "D:\Videos\Party.mp4" "E:\Backup\Videos\"
   ```

   A destination ending in `\` (or a folder that's already there) keeps the file's own name.
3. Look over the check: anything to know shows under the file, and a red box says if a drive is short of room.
4. Pick what happens when a file is already there, then press **Start** (F5).
5. Pause (Space), Resume or Stop as you like. At the end, the summary shows what was copied, skipped and failed, with **Retry failed**.

**No list?** Press **Copy files...** or **Copy a folder...** (or drag files onto the window), pick where they go, and the copying starts straight away.

Press F1 in the app for the full help.

## ⚙️ Configuration

**Where settings live:** everything File Copier stores (settings.json and File Copier.log) is in `%APPDATA%\File Copier`. Nothing is kept in the program's own folder, so a new version picks up your settings.

**Settings** (the Settings button): how many times to try a failed copy again and how long to wait each time, copying big files without Windows' cache, checking every copy byte by byte, keeping the PC awake, and the look (Dark, Light or Same as Windows). What to do when a file is already there is the drop-down above the list.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
