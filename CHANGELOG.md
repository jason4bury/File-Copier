# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.00] - 2026-12-22
First release.

### Added
- Opens a text list of Copy lines (also Xcopy, Robocopy and wildcards) and copies every file, with a bar for
  the whole list (GB done, speed, time left) and one for the file being copied; progress on the taskbar too.
- Lines it can't read are shown in red with the reason and never copied.
- Checks first: files that can't be found, files already there, and drives without room for the list.
- Pause, Resume and Stop; a failed copy is tried again after a wait (Settings), and the rest carry on.
  A full drive pauses the run. Summary at the end with Retry failed.
- Copies the way robocopy does: makes missing folders, four rules for files that are already there, big files
  copied without Windows' cache, and a copy only gets its real name once it is whole.
- Drag files and folders in to make a list; Save list writes Copy lines (only the ones not copied yet, if you like).
- Optional byte-by-byte check of every copy; keeps the PC awake while copying.
- Find box, counts to show only Waiting / Copied / Skipped / Failed / Can't read, right-click to open a folder.
- Graphite look, Light / Dark / Same as Windows, Help (F1) and About.
