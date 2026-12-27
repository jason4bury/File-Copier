# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.07] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Copying and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.06] - 2026-12-26

### Changed
- Easier-to-see scrollbars in the light look: the scrollbar handle is now a darker shade, so it stands out from the window behind it. The dark look is unchanged.

## [1.05] - 2026-12-26

### Fixed
- If something goes wrong when you click a button, press a key or drop files on the window, File Copier now says so and keeps going, instead of closing. The error is written to its log.

## [1.04] - 2026-12-25

### Changed
- **Help** names every item on the right-click menu (Open the folder it's copied from or to, Copy the line, Remove from list) and has a new **Settings** part: tries when a copy fails, big files without Windows' cache, byte-by-byte checks, copying to different drives at the same time, keeping the PC awake and the look.

## [1.03] - 2026-12-23

### Changed
- Help, Settings and the question boxes are back to their v1.01 sizes; only the main window stays bigger.

## [1.02] - 2026-12-23

### Changed
- Bigger windows: the main window (1640 x 1080, made to fit the screen), Help, Settings and the question boxes.

## [1.01] - 2026-12-23

### Added
- Normal copying without a list: **Copy files...** and **Copy a folder...** pick what to copy, then where it goes,
  and the copying starts straight away with the same progress bars, Pause and Stop. Dragging files or folders onto
  the window does the same (it used to only add them to the list).
- **When done**: do nothing, play a sound, sleep the PC or shut it down (60 seconds to cancel first).
- **Carry on after a restart**: if the PC or File Copier closes part-way, it offers to carry on next time.
- **Recent lists**: the arrow by Open list... has the last 10 lists opened.
- **Two drives at once**: a list going to more than one drive copies to each at the same time, with a bar per
  drive (Settings; on by default).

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
