// File Copier's engine: reads Copy lists, checks them and copies the files on background
// threads (one per destination drive) with Windows' own CopyFileEx (the same call robocopy and Explorer use), so the window
// never freezes and the progress bars are exact.
//
// Robocopy's habits, done here: missing folders are made, files that are already there can be
// skipped, a failed copy is tried again after a wait (a NAS or USB drive that drops out for a
// moment), big files are copied without Windows' cache (robocopy /J), and a copy that stops
// part-way never leaves a half file under the real name (it is copied as <name>.fcpart and only
// renamed when it is whole).
//
// Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace FileCopierApp {

    public class CopyItem : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        void Changed(string n) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }

        public int Line { get; set; }
        public string Raw { get; set; }
        public string Source { get; set; }
        public string Dest { get; set; }

        long size = -1;
        public long Size { get { return size; } set { size = value; Changed("Size"); Changed("SizeText"); } }

        string kind = "Waiting";
        // Waiting, Copying, Checking, Done, Skipped, Failed, Problem (a line that can't be read: never copied)
        public string Kind { get { return kind; } set { kind = value; Changed("Kind"); Changed("StatusText"); Changed("BarShown"); } }

        string note = "";
        public string Note { get { return note; } set { note = value ?? ""; Changed("Note"); Changed("HasNote"); } }
        public bool HasNote { get { return note.Length > 0; } }

        bool warn;
        public bool Warn { get { return warn; } set { warn = value; Changed("Warn"); } }

        double percent;
        public double Percent { get { return percent; } set { percent = value; Changed("Percent"); } }

        public bool BarShown { get { return kind == "Copying" || kind == "Checking"; } }

        public string StatusText {
            get {
                switch (kind) {
                    case "Copying": return "Copying";
                    case "Checking": return "Checking";
                    case "Done": return "Copied";
                    case "Skipped": return "Skipped";
                    case "Failed": return "Failed";
                    case "Problem": return "Can't read";
                    default: return "Waiting";
                }
            }
        }

        public string Name {
            get {
                if (kind == "Problem" && string.IsNullOrEmpty(Dest)) return "Line " + Line + " can't be read";
                return SafeName(Dest);
            }
        }

        public string Route {
            get {
                if (string.IsNullOrEmpty(Source) || string.IsNullOrEmpty(Dest)) return Raw ?? "";
                string r = "From " + SafeFolder(Source) + "   \u2192   " + SafeFolder(Dest);
                string a = SafeName(Source), b = SafeName(Dest);
                if (!string.Equals(a, b, StringComparison.OrdinalIgnoreCase)) r += "   (renamed from " + a + ")";
                return r;
            }
        }

        public string SizeText { get { return size < 0 ? "" : Engine.FormatSize(size); } }

        public string Search {
            get { return ((Source ?? "") + "|" + (Dest ?? "") + "|" + (Raw ?? "") + "|" + note).ToLowerInvariant(); }
        }

        public void Reset() { Kind = "Waiting"; Note = ""; Warn = false; Percent = 0; }

        static string SafeName(string p) { try { return Path.GetFileName(p); } catch { return p ?? ""; } }
        static string SafeFolder(string p) { try { return Path.GetDirectoryName(p); } catch { return p ?? ""; } }
    }

    public class LoadResult {
        public List<CopyItem> Items = new List<CopyItem>();
        public int Ignored;          // blank lines, rem, echo, chcp and the like
        public string EncodingName = "";
    }

    public class CheckResult {
        public List<string> Warnings = new List<string>();
        public long Bytes;           // what would be copied
        public int Missing, There, Same;
    }

    public static class Engine {
        // ------------------------------------------------------------------
        //  Reading a list
        // ------------------------------------------------------------------
        public static string ReadText(string path, out string encodingName) {
            byte[] b = File.ReadAllBytes(path);
            if (b.Length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) { encodingName = "UTF-8"; return new UTF8Encoding(false).GetString(b, 3, b.Length - 3); }
            if (b.Length >= 2 && b[0] == 0xFF && b[1] == 0xFE) { encodingName = "UTF-16"; return Encoding.Unicode.GetString(b, 2, b.Length - 2); }
            if (b.Length >= 2 && b[0] == 0xFE && b[1] == 0xFF) { encodingName = "UTF-16 BE"; return Encoding.BigEndianUnicode.GetString(b, 2, b.Length - 2); }
            try { string s = new UTF8Encoding(false, true).GetString(b); encodingName = "UTF-8"; return s; }
            catch (DecoderFallbackException) { }   // not UTF-8: read with the code page below instead
            // Not UTF-8: a .bat or .cmd is read the way cmd reads it (the OEM code page), anything else as Windows' ANSI.
            string ext = Path.GetExtension(path).ToLowerInvariant();
            Encoding e = (ext == ".bat" || ext == ".cmd") ? Encoding.GetEncoding(CultureInfo.CurrentCulture.TextInfo.OEMCodePage) : Encoding.Default;
            encodingName = e.EncodingName;
            return e.GetString(b);
        }

        public static LoadResult LoadFile(string path) {
            string enc;
            string text = ReadText(path, out enc);
            LoadResult r = Parse(text, Path.GetDirectoryName(Path.GetFullPath(path)));
            r.EncodingName = enc;
            return r;
        }

        public static LoadResult Parse(string text, string baseDir) {
            LoadResult r = new LoadResult();
            string[] lines = text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
            Dictionary<string, int> seen = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < lines.Length; i++) {
                string line = lines[i].Trim();
                int n = i + 1;
                if (line.Length == 0 || IsIgnored(line)) { r.Ignored++; continue; }
                foreach (CopyItem it in ParseLine(line, n, baseDir)) {
                    if (it.Kind != "Problem") {
                        int first;
                        if (seen.TryGetValue(it.Dest, out first)) { it.Kind = "Problem"; it.Note = "Copies to the same place as line " + first + ", so it's left out."; }
                        else seen[it.Dest] = n;
                    }
                    r.Items.Add(it);
                }
            }
            return r;
        }

        static bool IsIgnored(string line) {
            string l = line.TrimStart('@').Trim().ToLowerInvariant();
            if (l.StartsWith("::") || l.StartsWith("#") || l.StartsWith(";")) return true;
            string w = FirstWord(l);
            switch (w) {
                case "rem": case "echo": case "echo.": case "chcp": case "pause": case "cls": case "title":
                case "setlocal": case "endlocal": case "exit": case "goto": case "cd": case "cd..": case "pushd": case "popd":
                    return true;
            }
            if (l.StartsWith(":")) return true;           // a batch label
            if (l.Length == 2 && l[1] == ':') return true;  // "G:" (change drive)
            return false;
        }

        static string FirstWord(string l) {
            int k = 0;
            while (k < l.Length && !char.IsWhiteSpace(l[k]) && l[k] != '"' && l[k] != '/') k++;
            return l.Substring(0, k);
        }

        // Splits a command line the way cmd does: spaces separate, quotes keep spaces together.
        public static List<string> Tokens(string line) {
            List<string> t = new List<string>();
            StringBuilder cur = new StringBuilder();
            bool q = false, any = false;
            foreach (char c in line) {
                if (c == '"') { q = !q; any = true; continue; }
                if (!q && char.IsWhiteSpace(c)) { if (any) { t.Add(cur.ToString()); cur.Length = 0; any = false; } continue; }
                cur.Append(c); any = true;
            }
            if (any) t.Add(cur.ToString());
            return t;
        }

        static CopyItem Problem(string raw, int n, string why) {
            CopyItem it = new CopyItem(); it.Line = n; it.Raw = raw; it.Kind = "Problem"; it.Note = why; return it;
        }

        static string FullPath(string p, string baseDir) {
            p = Environment.ExpandEnvironmentVariables(p.Trim());
            if (p.StartsWith("\\\\?\\")) return p;
            if (!Path.IsPathRooted(p) && baseDir != null) p = Path.Combine(baseDir, p);
            if (HasWild(p)) {
                // .NET Framework won't tidy a path with * or ? in it, so tidy the folder part only.
                int k = p.LastIndexOfAny(new[] { '\\', '/' });
                if (k < 0 || HasWild(p.Substring(0, k))) throw new ArgumentException("a * or ? can only be in the file name, not the folders");
                return Path.Combine(Path.GetFullPath(p.Substring(0, k + 1)), p.Substring(k + 1));
            }
            return Path.GetFullPath(p);
        }

        static bool HasWild(string p) { return p.IndexOf('*') >= 0 || p.IndexOf('?') >= 0; }

        public static List<CopyItem> ParseLine(string raw, int n, string baseDir) {
            List<CopyItem> list = new List<CopyItem>();
            List<string> tk = Tokens(raw.TrimStart('@'));
            if (tk.Count == 0) return list;
            string cmd = tk[0].ToLowerInvariant();
            if (cmd.EndsWith(".exe")) cmd = cmd.Substring(0, cmd.Length - 4);
            List<string> args = new List<string>(), sw = new List<string>();
            for (int i = 1; i < tk.Count; i++) {
                string a = tk[i];
                if (a.StartsWith("/") && a.Length <= 16 && a.IndexOf('\\') < 0) sw.Add(a.ToLowerInvariant()); else args.Add(a);
            }
            try {
                if (cmd == "copy" || cmd == "xcopy") {
                    if (args.Count < 2) return One(list, Problem(raw, n, "A " + cmd + " line needs a file to copy and where to copy it to."));
                    if (args.Count > 2 || args[0].IndexOf('+') >= 0) return One(list, Problem(raw, n, "This line has more than two paths. Put each path in quotes, like  Copy \"from\" \"to\"."));
                    string src = FullPath(args[0], baseDir), dst = FullPath(args[1], baseDir);
                    bool toFolder = args[1].EndsWith("\\") || args[1].EndsWith("/") || HasWild(src) || SafeDirExists(dst);
                    if (cmd == "xcopy" && !toFolder && !string.Equals(Path.GetExtension(src), Path.GetExtension(dst), StringComparison.OrdinalIgnoreCase)) toFolder = true;
                    bool deep = cmd == "xcopy" && (sw.Contains("/s") || sw.Contains("/e"));
                    if (HasWild(src) || SafeDirExists(src)) return Expand(list, raw, n, src, dst, deep, null);
                    Add(list, raw, n, src, toFolder ? Path.Combine(dst, Path.GetFileName(src)) : dst);
                    return list;
                }
                if (cmd == "robocopy") {
                    if (args.Count < 2) return One(list, Problem(raw, n, "A robocopy line needs a source folder and a destination folder."));
                    string sdir = FullPath(args[0], baseDir), ddir = FullPath(args[1], baseDir);
                    bool deep = sw.Contains("/s") || sw.Contains("/e") || sw.Contains("/mir");
                    List<string> pats = new List<string>();
                    for (int i = 2; i < args.Count; i++) pats.Add(args[i]);
                    if (pats.Count == 0) pats.Add("*");
                    foreach (string p in pats) {
                        if (!HasWild(p) && !deep) { Add(list, raw, n, Path.Combine(sdir, p), Path.Combine(ddir, p)); continue; }
                        Expand(list, raw, n, Path.Combine(sdir, p), ddir, deep, null);
                    }
                    return list;
                }
                if (cmd == "move") return One(list, Problem(raw, n, "Move lines are left alone: File Copier only copies, it never deletes the original."));
                return One(list, Problem(raw, n, "File Copier reads Copy, Xcopy and Robocopy lines. This one starts with \"" + tk[0] + "\"."));
            } catch (Exception ex) {
                return One(list, Problem(raw, n, "This line's paths can't be read: " + ex.Message));
            }
        }

        static List<CopyItem> One(List<CopyItem> list, CopyItem it) { list.Add(it); return list; }

        static void Add(List<CopyItem> list, string raw, int n, string src, string dst) {
            CopyItem it = new CopyItem(); it.Line = n; it.Raw = raw; it.Source = src; it.Dest = dst;
            if (string.Equals(src, dst, StringComparison.OrdinalIgnoreCase)) { it.Kind = "Problem"; it.Note = "It would copy the file onto itself."; }
            list.Add(it);
        }

        static bool SafeDirExists(string p) { try { return !HasWild(p) && Directory.Exists(LongPath(p)); } catch { return false; } }

        // A wildcard, or a whole folder: one item per file found now.
        static List<CopyItem> Expand(List<CopyItem> list, string raw, int n, string src, string dstDir, bool deep, string sub) {
            string dir, pat;
            if (SafeDirExists(src)) { dir = src; pat = "*"; } else { dir = Path.GetDirectoryName(src); pat = Path.GetFileName(src); }
            if (!Directory.Exists(LongPath(dir))) { list.Add(Problem(raw, n, "The folder " + dir + " can't be found, so its files can't be listed.")); return list; }
            int before = list.Count;
            ExpandDir(list, raw, n, dir, pat, dstDir, deep);
            if (list.Count == before) list.Add(Problem(raw, n, "No files match " + Path.Combine(dir, pat) + "."));
            return list;
        }

        static void ExpandDir(List<CopyItem> list, string raw, int n, string dir, string pat, string dstDir, bool deep) {
            string[] files = Directory.GetFiles(LongPath(dir), pat);
            Array.Sort(files, StringComparer.OrdinalIgnoreCase);
            foreach (string f in files) { string name = Path.GetFileName(f); Add(list, raw, n, Path.Combine(dir, name), Path.Combine(dstDir, name)); }
            if (!deep) return;
            string[] subs = Directory.GetDirectories(LongPath(dir));
            Array.Sort(subs, StringComparer.OrdinalIgnoreCase);
            foreach (string s in subs) { string name = Path.GetFileName(s); ExpandDir(list, raw, n, Path.Combine(dir, name), pat, Path.Combine(dstDir, name), true); }
        }

        // Dropped files and folders: copy them into one folder (a folder keeps its own files and subfolders).
        public static List<CopyItem> FromDropped(string[] paths, string destFolder) {
            List<CopyItem> list = new List<CopyItem>();
            foreach (string p in paths) {
                string raw = "Copy \"" + p + "\" \"" + destFolder + "\\\"";
                if (Directory.Exists(LongPath(p))) ExpandDir(list, raw, 0, p, "*", Path.Combine(destFolder, Path.GetFileName(p.TrimEnd('\\'))), true);
                else Add(list, raw, 0, p, Path.Combine(destFolder, Path.GetFileName(p)));
            }
            return list;
        }

        public static string ToLines(IList<CopyItem> items) {
            StringBuilder sb = new StringBuilder();
            foreach (CopyItem it in items) {
                if (string.IsNullOrEmpty(it.Source) || string.IsNullOrEmpty(it.Dest)) { if (!string.IsNullOrEmpty(it.Raw)) sb.Append("rem Can't be read: ").Append(it.Raw).Append("\r\n"); continue; }
                sb.Append("Copy \"").Append(it.Source).Append("\" \"").Append(it.Dest).Append("\"\r\n");
            }
            return sb.ToString();
        }

        // ------------------------------------------------------------------
        //  Checking first: is each source there, is it already copied, is there room?
        // ------------------------------------------------------------------
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool GetDiskFreeSpaceEx(string dir, out ulong freeForUser, out ulong total, out ulong totalFree);

        public static long FreeSpace(string path) {
            string d = path;
            try {
                while (!string.IsNullOrEmpty(d) && !Directory.Exists(LongPath(d))) d = Path.GetDirectoryName(d);
                if (string.IsNullOrEmpty(d)) return -1;
                ulong a, b, c;
                if (GetDiskFreeSpaceEx(d.EndsWith("\\") ? d : d + "\\", out a, out b, out c)) return (long)a;
            } catch { }   // free space unknown: -1 below
            return -1;
        }

        public static string RootOf(string p) { try { return Path.GetPathRoot(p).TrimEnd('\\'); } catch { return ""; } }

        public static bool Same(FileInfo a, FileInfo b) {
            return a.Length == b.Length && Math.Abs((a.LastWriteTimeUtc - b.LastWriteTimeUtc).TotalSeconds) <= 2;
        }

        // clash: 0 = skip if the same (else copy over it), 1 = always skip, 2 = copy over it if the source is newer, 3 = always copy over it
        public static CheckResult Check(IList<CopyItem> items, int clash) {
            CheckResult r = new CheckResult();
            Dictionary<string, bool> rootOk = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            Dictionary<string, long> need = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
            Dictionary<string, string> rootPath = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (CopyItem it in items) {
                if (it.Kind == "Problem" || it.Kind == "Done") continue;
                if (it.Kind == "Skipped") it.Reset();
                if (it.Kind != "Waiting" && it.Kind != "Failed") continue;
                it.Warn = false; it.Note = it.Kind == "Failed" ? it.Note : "";
                string sr = RootOf(it.Source), dr = RootOf(it.Dest);
                if (!RootReady(rootOk, sr)) { it.Note = "The drive " + sr + " can't be found. Is it plugged in or on the network?"; it.Warn = true; r.Missing++; continue; }
                FileInfo s = new FileInfo(LongPath(it.Source));
                if (!s.Exists) { it.Note = "The file to copy can't be found."; it.Warn = true; it.Size = -1; r.Missing++; continue; }
                it.Size = s.Length;
                if (!RootReady(rootOk, dr)) { it.Note = "The drive " + dr + " can't be found. Is it plugged in or on the network?"; it.Warn = true; r.Missing++; continue; }
                FileInfo d = new FileInfo(LongPath(it.Dest));
                long add = s.Length;
                if (d.Exists) {
                    r.There++;
                    bool same = Same(s, d);
                    if (same) r.Same++;
                    string w = Will(clash, s, d);
                    if (w == null) { it.Note = same ? "Already there (same size and date): it'll be skipped." : "A file with this name is already there: it'll be skipped."; add = 0; }
                    else { it.Note = w; add = Math.Max(0, s.Length - d.Length); }
                }
                bool skipped = d.Exists && it.Note.Contains("skipped");
                if (!skipped) r.Bytes += s.Length;
                if (add > 0) {
                    long v; need.TryGetValue(dr, out v); need[dr] = v + add;
                    if (!rootPath.ContainsKey(dr)) rootPath[dr] = it.Dest;
                }
            }
            foreach (KeyValuePair<string, long> kv in need) {
                long free = FreeSpace(rootPath[kv.Key]);
                if (free >= 0 && free < kv.Value)
                    r.Warnings.Add(kv.Key + " has " + FormatSize(free) + " free, but this list needs " + FormatSize(kv.Value) + " there. Make room, or the last files won't fit.");
            }
            return r;
        }

        static bool RootReady(Dictionary<string, bool> cache, string root) {
            if (string.IsNullOrEmpty(root)) return false;
            bool ok;
            if (cache.TryGetValue(root, out ok)) return ok;
            try { ok = Directory.Exists(root + "\\"); } catch { ok = false; }
            cache[root] = ok;
            return ok;
        }

        // null = skip; otherwise the note for a file that will be copied over the one that's there.
        static string Will(int clash, FileInfo s, FileInfo d) {
            switch (clash) {
                case 1: return null;
                case 2: return s.LastWriteTimeUtc > d.LastWriteTimeUtc.AddSeconds(2) ? "An older copy is there: it'll be copied over." : null;
                case 3: return "A file with this name is there: it'll be copied over.";
                default: return Same(s, d) ? null : "A different file with this name is there: it'll be copied over.";
            }
        }

        // ------------------------------------------------------------------
        //  Helpers
        // ------------------------------------------------------------------
        public static string LongPath(string p) {
            if (string.IsNullOrEmpty(p) || p.StartsWith("\\\\?\\") || p.Length < 240) return p;
            if (p.StartsWith("\\\\")) return "\\\\?\\UNC\\" + p.Substring(2);
            return "\\\\?\\" + p;
        }

        public static string FormatSize(long b) {
            if (b < 0) return "";
            if (b < 1024) return b + " bytes";
            double v = b; string[] u = { "KB", "MB", "GB", "TB" }; int i = -1;
            do { v /= 1024; i++; } while (v >= 1024 && i < u.Length - 1);
            return v.ToString(v >= 100 ? "0" : (v >= 10 ? "0.0" : "0.00"), CultureInfo.CurrentCulture) + " " + u[i];
        }
    }

    // ----------------------------------------------------------------------
    //  One lane: a background thread working down the files for one
    //  destination drive. With "two drives at once" each drive gets its own
    //  lane, so a list that goes to G: and J: copies to both side by side.
    // ----------------------------------------------------------------------
    public class Lane {
        public string Drive = "";
        public volatile CopyItem Item;    // the file being copied now, or null
        public long Done, Size;           // of that file
        internal long LastDone;
        internal List<CopyItem> Work = new List<CopyItem>();
        internal Thread Thread;
    }

    public class Copier {
        delegate uint ProgressRoutine(long total, long done, long streamSize, long streamDone, uint stream, uint reason, IntPtr src, IntPtr dst, IntPtr data);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool CopyFileEx(string src, string dst, ProgressRoutine cb, IntPtr data, ref int cancel, uint flags);
        [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);

        const uint COPY_FILE_NO_BUFFERING = 0x1000;
        const uint PROGRESS_CONTINUE = 0, PROGRESS_CANCEL = 1;

        // Settings, set before Start
        public int Clash;                 // see Engine.Check
        public int Retries = 3;
        public int WaitSeconds = 5;
        public bool CompareContents;
        public bool KeepAwake = true;
        public bool NoCacheForBig = true; // robocopy /J for files of 256 MB and more
        public bool DrivesAtOnce = true;  // one lane per destination drive
        public int TestDelayMs;           // tests only: slows the copy so Pause and Stop can be tried

        // Control, from the window
        public volatile bool Paused;
        public volatile bool Cancel;
        public volatile string PauseReason = "";

        // What the window shows
        public volatile bool Running;
        public Lane[] Lanes = new Lane[0];
        public long TotalBytes;           // everything this run will go through
        public long Transferred;          // bytes really copied this run (for the speed)
        public int Copied, Skipped, Failed, Changes;
        public long CopiedBytes;
        public DateTime Started, Finished;
        public volatile bool Stopped;

        long finishedBytes;
        int lanesRunning;

        // Finished files (copied or skipped) + the files part-way now
        public long DoneBytes {
            get { long d = Interlocked.Read(ref finishedBytes); foreach (Lane l in Lanes) if (l.Item != null) d += Interlocked.Read(ref l.Done); return d; }
        }
        // The first lane's file (one drive at a time, this is the only one)
        public CopyItem Current { get { foreach (Lane l in Lanes) if (l.Item != null) return l.Item; return null; } }
        public long CurrentDone { get { foreach (Lane l in Lanes) if (l.Item != null) return Interlocked.Read(ref l.Done); return 0; } }
        public long CurrentSize { get { foreach (Lane l in Lanes) if (l.Item != null) return Interlocked.Read(ref l.Size); return 0; } }

        public void Start(IList<CopyItem> items) {
            if (Running) return;
            TotalBytes = 0;
            Dictionary<string, Lane> byDrive = new Dictionary<string, Lane>(StringComparer.OrdinalIgnoreCase);
            List<Lane> lanes = new List<Lane>();
            foreach (CopyItem it in items) {
                if (it.Kind != "Waiting") continue;
                string key = DrivesAtOnce ? Engine.RootOf(it.Dest) : "";
                Lane l;
                if (!byDrive.TryGetValue(key, out l)) { l = new Lane(); l.Drive = key; byDrive[key] = l; lanes.Add(l); }
                l.Work.Add(it);
                if (it.Size > 0) TotalBytes += it.Size;
            }
            Lanes = lanes.ToArray();
            Transferred = 0; finishedBytes = 0;
            Copied = 0; Skipped = 0; Failed = 0; CopiedBytes = 0; Stopped = false;
            Cancel = false; Paused = false; PauseReason = "";
            Started = DateTime.Now;
            if (Lanes.Length == 0) { Finished = Started; Interlocked.Increment(ref Changes); return; }
            lanesRunning = Lanes.Length;
            Running = true;
            foreach (Lane l in Lanes) {
                Lane lane = l;
                lane.Thread = new Thread(() => Run(lane));
                lane.Thread.IsBackground = true;
                lane.Thread.Name = "File Copier " + lane.Drive;
                lane.Thread.Start();
            }
        }

        public bool Wait(int ms) {
            DateTime end = DateTime.Now.AddMilliseconds(ms);
            foreach (Lane l in Lanes) {
                Thread t = l.Thread;
                if (t == null) continue;
                int left = (int)Math.Max(0, (end - DateTime.Now).TotalMilliseconds);
                if (!t.Join(left)) return false;
            }
            return true;
        }

        void Run(Lane lane) {
            if (KeepAwake) SetThreadExecutionState(0x80000000 | 0x00000001);   // ES_CONTINUOUS | ES_SYSTEM_REQUIRED: no sleep while copying
            try {
                foreach (CopyItem it in lane.Work) {
                    while (Paused && !Cancel) Thread.Sleep(150);
                    if (Cancel) { Stopped = true; break; }
                    if (it.Kind != "Waiting") continue;   // removed or changed meanwhile
                    DoOne(lane, it);
                    Interlocked.Increment(ref Changes);
                    if (Cancel && it.Kind == "Waiting") { Stopped = true; break; }
                }
            } finally {
                lane.Item = null;
                if (KeepAwake) SetThreadExecutionState(0x80000000);
                if (Interlocked.Decrement(ref lanesRunning) == 0) { Finished = DateTime.Now; Running = false; }
                Interlocked.Increment(ref Changes);
            }
        }

        void Finish(Lane lane, long size) {
            Interlocked.Add(ref finishedBytes, size);
            lane.Item = null;
            Interlocked.Exchange(ref lane.Done, 0);
        }

        void DoOne(Lane lane, CopyItem it) {
            it.Warn = false; it.Note = ""; it.Percent = 0;
            it.Kind = "Copying";
            Interlocked.Exchange(ref lane.Done, 0);
            Interlocked.Exchange(ref lane.Size, it.Size > 0 ? it.Size : 0);
            lane.Item = it;
            Interlocked.Increment(ref Changes);
            long planned = it.Size > 0 ? it.Size : 0;
            for (int attempt = 0; ; attempt++) {
                string err = null; bool full = false, gone = false;
                try {
                    string what = CopyOne(lane, it, ref planned);
                    if (what == "skip") { it.Kind = "Skipped"; Interlocked.Increment(ref Skipped); Finish(lane, planned); return; }
                    if (what == "cancel") { it.Kind = "Waiting"; it.Percent = 0; it.Note = "Stopped part-way. Press Start to copy it again."; Finish(lane, 0); return; }
                    it.Kind = "Done"; it.Note = ""; it.Percent = 100; Interlocked.Increment(ref Copied); Interlocked.Add(ref CopiedBytes, planned); Finish(lane, planned);
                    return;
                } catch (CopyError ex) { err = ex.Message; full = ex.DiskFull; gone = ex.NoRetry; }
                catch (Exception ex) { err = ex.Message; }
                it.Kind = "Copying";
                if (full) {
                    it.Kind = "Failed"; it.Note = err; it.Warn = true; Interlocked.Increment(ref Failed); Finish(lane, planned);
                    PauseReason = "The drive " + Engine.RootOf(it.Dest) + " is full. Make room there, then press Resume (or Stop).";
                    Paused = true;
                    return;
                }
                if (gone || attempt >= Retries || Cancel) { it.Kind = "Failed"; it.Note = err; it.Warn = true; Interlocked.Increment(ref Failed); Finish(lane, planned); return; }
                for (int s = WaitSeconds; s > 0 && !Cancel; s--) {
                    it.Note = err + "  Trying again in " + s + " s (" + (attempt + 1) + " of " + Retries + ")...";
                    for (int k = 0; k < 10 && !Cancel; k++) Thread.Sleep(100);
                    while (Paused && !Cancel) Thread.Sleep(150);
                }
                if (Cancel) { it.Kind = "Waiting"; it.Note = "Stopped. Press Start to copy it again."; Finish(lane, 0); return; }
                it.Note = "Trying again...";
            }
        }

        // "done", "skip" or "cancel"; throws CopyError when it can't.
        string CopyOne(Lane lane, CopyItem it, ref long planned) {
            string src = Engine.LongPath(it.Source), dst = Engine.LongPath(it.Dest);
            FileInfo s = new FileInfo(src);
            if (!s.Exists) {
                string root = Engine.RootOf(it.Source);
                bool rootThere = false; try { rootThere = Directory.Exists(root + "\\"); } catch { }   // a drive that can't be checked counts as missing
                throw new CopyError(rootThere ? "The file to copy can't be found." : "The drive " + root + " can't be found.", false, rootThere);
            }
            if (s.Length != it.Size) {
                long old = planned;
                it.Size = s.Length; planned = s.Length;
                Interlocked.Add(ref TotalBytes, planned - old);
            }
            Interlocked.Exchange(ref lane.Size, planned);
            FileInfo d = new FileInfo(dst);
            if (d.Exists) {
                bool same = Engine.Same(s, d);
                bool copy;
                switch (Clash) {
                    case 1: copy = false; break;
                    case 2: copy = s.LastWriteTimeUtc > d.LastWriteTimeUtc.AddSeconds(2); break;
                    case 3: copy = true; break;
                    default: copy = !same; break;
                }
                if (!copy) { it.Note = same ? "Already there (same size and date)." : "A file with this name is already there."; return "skip"; }
            }
            string folder = Path.GetDirectoryName(dst);
            try { Directory.CreateDirectory(folder); }
            catch (Exception ex) { throw new CopyError("The folder " + Path.GetDirectoryName(it.Dest) + " can't be made: " + ex.Message, false, false); }

            string part = dst + ".fcpart";
            TryDelete(part);
            uint flags = (NoCacheForBig && s.Length >= 256L * 1024 * 1024) ? COPY_FILE_NO_BUFFERING : 0;
            int cancel = 0;
            lane.LastDone = 0;
            ProgressRoutine routine = (total, done, ss, sd, st, rs, h1, h2, data) => OnProgress(lane, it, total, done);
            bool ok = CopyFileEx(src, part, routine, IntPtr.Zero, ref cancel, flags);
            GC.KeepAlive(routine);
            if (!ok) {
                int code = Marshal.GetLastWin32Error();
                TryDelete(part);
                if (code == 1235 && Cancel) return "cancel";   // ERROR_REQUEST_ABORTED: we stopped it
                throw Explain(code);
            }
            FileInfo p = new FileInfo(part);
            if (!p.Exists || p.Length != s.Length) { TryDelete(part); throw new CopyError("The copy came out a different size from the original.", false, false); }
            if (CompareContents) {
                it.Kind = "Checking"; it.Note = "Checking the copy matches...";
                string c = Compare(src, part, it);
                if (c == "cancel") { TryDelete(part); return "cancel"; }
                if (c != null) { TryDelete(part); throw new CopyError(c, false, false); }
                it.Kind = "Copying";
            }
            try {
                if (File.Exists(dst)) { File.SetAttributes(dst, FileAttributes.Normal); File.Delete(dst); }
                File.Move(part, dst);
            } catch (Exception ex) {
                TryDelete(part);
                throw new CopyError("The copy was made, but it couldn't be given its name: " + ex.Message, false, false);
            }
            return "done";
        }

        uint OnProgress(Lane lane, CopyItem it, long total, long done) {
            long delta = done - lane.LastDone;
            if (delta > 0) { Interlocked.Add(ref Transferred, delta); lane.LastDone = done; }
            Interlocked.Exchange(ref lane.Done, done);
            if (total > 0) it.Percent = done * 100.0 / total;
            if (TestDelayMs > 0) Thread.Sleep(TestDelayMs);
            while (Paused && !Cancel) Thread.Sleep(150);
            return Cancel ? PROGRESS_CANCEL : PROGRESS_CONTINUE;
        }

        string Compare(string a, string b, CopyItem it) {
            const int Size = 4 * 1024 * 1024;
            byte[] x = new byte[Size], y = new byte[Size];
            using (FileStream fa = new FileStream(a, FileMode.Open, FileAccess.Read, FileShare.Read, 4096, FileOptions.SequentialScan))
            using (FileStream fb = new FileStream(b, FileMode.Open, FileAccess.Read, FileShare.Read, 4096, FileOptions.SequentialScan)) {
                long len = fa.Length, pos = 0;
                while (true) {
                    if (Cancel) return "cancel";
                    while (Paused && !Cancel) Thread.Sleep(150);
                    int na = Fill(fa, x), nb = Fill(fb, y);
                    if (na != nb) return "The copy doesn't match the original.";
                    if (na == 0) return null;
                    for (int i = 0; i < na; i++) if (x[i] != y[i]) return "The copy doesn't match the original (it differs " + Engine.FormatSize(pos + i) + " in).";
                    pos += na;
                    if (len > 0) it.Percent = pos * 100.0 / len;
                }
            }
        }

        static int Fill(FileStream f, byte[] buf) {
            int got = 0;
            while (got < buf.Length) { int n = f.Read(buf, got, buf.Length - got); if (n == 0) break; got += n; }
            return got;
        }

        static void TryDelete(string p) {
            try { if (File.Exists(p)) { File.SetAttributes(p, FileAttributes.Normal); File.Delete(p); } } catch { }   // best effort: a part-copied file that can't be removed is copied over next time
        }

        static CopyError Explain(int code) {
            switch (code) {
                case 2: return new CopyError("The file to copy can't be found.", false, true);
                case 3: return new CopyError("Part of the path can't be found.", false, false);
                case 5: return new CopyError("Windows wouldn't allow it (access denied).", false, false);
                case 32: case 33: return new CopyError("Another program is using the file.", false, false);
                case 39: case 112: return new CopyError("There isn't enough space on the destination drive.", true, false);
                case 53: case 64: case 67: case 121: case 1231: case 59: case 51:
                    return new CopyError("The network drive stopped answering.", false, false);
                case 23: case 1117: case 483: return new CopyError("Windows couldn't read part of the file (a disk error).", false, false);
                case 206: return new CopyError("The path is too long.", false, true);
                case 123: return new CopyError("The name has characters Windows doesn't allow.", false, true);
                default: return new CopyError(new Win32Exception(code).Message.TrimEnd('.') + ".", false, false);
            }
        }
    }

    public class CopyError : Exception {
        public bool DiskFull, NoRetry;
        public CopyError(string m, bool full, bool noRetry) : base(m) { DiskFull = full; NoRetry = noRetry; }
    }
}
