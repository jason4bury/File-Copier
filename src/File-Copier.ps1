<#
.SYNOPSIS
    File Copier - Copies the files in a list of Copy commands, with progress bars, pause and retry.

.DESCRIPTION
    PowerShell/WPF tool for copying the files in a text list of Copy commands, with progress bars.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "File Copier v<version>\" release folders, their zips and
                                        "File Copier.lnk", made by Build.cmd (no exe)
    Settings and log: %APPDATA%\File Copier (never inside Source\ or a release folder)

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "File Copier v<version>".
$script:AppName     = 'File Copier'
$script:AppVersion  = '1.06'
$script:Description = 'PowerShell/WPF tool for copying the files in a text list of Copy commands, with progress bars'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/File-Copier'
$script:IsPrivate   = $false  # public tool: settings in %APPDATA%\File Copier
$script:AppId       = 'jason4bury.File-Copier'   # taskbar ID; the shortcut made by New-FileCopierShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\File Copier v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $relaunch = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    if ($args.Count -gt 0) { $relaunch += "`"$($args[0])`"" }
    Start-Process -FilePath $ps -ArgumentList $relaunch
    return
}
# A list to open straight away: File Copier.cmd "C:\Lists\list.txt", or a list dropped on the shortcut.
$script:StartList = if ($args.Count -gt 0 -and $args[0]) { [string]$args[0] } else { '' }

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Private tools: <project>\Data, beside Source\ and
       Builds\, so nothing is written to the unencrypted drive. Never inside Source\ (keeps
       personal data out of git) or a release folder (each version has its own, so data kept
       there would be left behind by the next version). #>
    if ($env:FILE_COPIER_DATA) { return $env:FILE_COPIER_DATA }   # tests point it somewhere else, with made-up data only
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    # Source\src\<script> or Builds\<App> v<x.yy>\<script>: <project> is two levels up.
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')   # an unpacked release zip somewhere else
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:UnfinishedPath = Join-Path $script:DataDir 'unfinished.json'   # the run that didn't finish, offered next time
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# Folder picker: when this tool needs the user to choose a folder, use
#   $dlg = New-Object HomeTools.FolderDialog; $dlg.Description = '...'; if ($dlg.ShowDialog() -eq 'OK') { $dlg.SelectedPath }
# (Windows' own Explorer-style box), never System.Windows.Forms.FolderBrowserDialog.
# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }  // best effort: the picker opens in its usual folder instead
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }  // best effort: a path Windows can't check has no nearest folder
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }  // best effort: the active window is used as the owner instead
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  The copy engine (CopyEngine.cs, beside this script): reading lists, checking
#  them, and the copying itself on a background thread.
# ---------------------------------------------------------------------------
$enginePath = Join-Path $script:ProgramDir 'CopyEngine.cs'
if (-not ('FileCopierApp.Copier' -as [type])) { Add-Type -TypeDefinition ([IO.File]::ReadAllText($enginePath)) }

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $bytes = [IO.File]::ReadAllBytes($path)
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, $bytes)), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar gets a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit(); $img.StreamSource = New-Object IO.MemoryStream (, $bytes); $img.CacheOption = 'OnLoad'; $img.EndInit(); $img.Freeze()
    return $img
}

# ---------------------------------------------------------------------------
#  Settings (settings.json in the data folder)
# ---------------------------------------------------------------------------
$script:Settings = [pscustomobject]@{
    Look = 'Dark'; Clash = 0; Retries = 3; WaitSeconds = 5; CompareContents = $false; KeepAwake = $true; NoCacheForBig = $true
    DrivesAtOnce = $true; Recent = @(); LastFolder = ''; Width = 1640; Height = 1080; SizeV = 0
}
function Read-Settings {
    if (-not (Test-Path -LiteralPath $script:SettingsPath)) { return }
    try {
        $s = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $s.PSObject.Properties) { if ($script:Settings.PSObject.Properties[$p.Name]) { $script:Settings.($p.Name) = $p.Value } }
        if ($script:Settings.Look -notin 'Light', 'Dark', 'System') { $script:Settings.Look = 'Dark' }
        if ([int]$script:Settings.Clash -notin 0..3) { $script:Settings.Clash = 0 }
    } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
}
function Save-Settings {
    try { $script:Settings | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}
Read-Settings

# ---------------------------------------------------------------------------
#  Look: Light, Dark or Same as Windows. Used from the next start.
#  The colour is fixed (Graphite); there's no colour setting in the app.
# ---------------------------------------------------------------------------
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Light' { return $false }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }   # no setting means Windows' light default
        }
        default { return $true }
    }
}
$script:Dark = Test-DarkLook
$script:StartLook = $script:Settings.Look
# Graphite: slate-grey fills with white text (Accent), and a pale steel (Highlight) for the progress bars,
# the selected row and focus lines.
$script:Palette = if ($script:Dark) {
    @{ Page = '#15171C'; Header = '#20232B'; Card = '#20232B'; Card2 = '#2C303A'; Line = '#343844'; Ink = '#E6E8EE'; Soft = '#A3A9B8'
       Accent = '#5E6570'; AccentHover = '#6C7480'; AccentInk = '#FFFFFF'; AccentText = '#C9CED6'; Highlight = '#B9C3D1'; Select = '#30353F'
       Bad = '#FF6467'; Good = '#7FD18B'; BadBack = '#3A1E22'
       ScrollThumb = '#3E4350'; ScrollThumbHover = '#8E95A6'; ScrollThumbDrag = '#A3A9B8' }
} else {
    @{ Page = '#F3F4F6'; Header = '#FFFFFF'; Card = '#FFFFFF'; Card2 = '#E8EAED'; Line = '#D6DAE0'; Ink = '#1F2430'; Soft = '#5A6072'
       Accent = '#4A515C'; AccentHover = '#3A4049'; AccentInk = '#FFFFFF'; AccentText = '#3A4049'; Highlight = '#5E6A7A'; Select = '#E1E5EA'
       Bad = '#B3261E'; Good = '#2E7D32'; BadBack = '#FBE9E8'
       ScrollThumb = '#83899B'; ScrollThumbHover = '#6B7183'; ScrollThumbDrag = '#4F5566' }
}
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

# Shared styles: the slim rounded scrollbar (house style), type-in boxes, tick boxes, option buttons,
# tooltips, menus, drop-down lists, progress bars and the pill buttons. Expand-Xaml puts them into every window.
$script:SharedStyles = @'
    <!-- Slim rounded scrollbar (house style) -->
    <Style TargetType="ScrollViewer">
      <Style.Resources><SolidColorBrush x:Key="{x:Static SystemColors.ControlBrushKey}" Color="Transparent"/></Style.Resources>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType="Thumb">
                  <Border x:Name="ThumbBar" Width="6" Margin="0,3" CornerRadius="4" HorizontalAlignment="Center" Background="{ScrollThumb}"/>
                  <ControlTemplate.Triggers>
                    <DataTrigger Binding="{Binding IsMouseOver, RelativeSource={RelativeSource AncestorType=ScrollBar}}" Value="True"><Setter TargetName="ThumbBar" Property="Width" Value="9"/></DataTrigger>
                    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="{ScrollThumbHover}"/></Trigger>
                    <Trigger Property="IsDragging" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="{ScrollThumbDrag}"/></Trigger>
                  </ControlTemplate.Triggers></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid></ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track">
                <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageLeftCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType="Thumb">
                  <Border x:Name="ThumbBar" Height="6" Margin="3,0" CornerRadius="4" VerticalAlignment="Center" Background="{ScrollThumb}"/>
                  <ControlTemplate.Triggers>
                    <DataTrigger Binding="{Binding IsMouseOver, RelativeSource={RelativeSource AncestorType=ScrollBar}}" Value="True"><Setter TargetName="ThumbBar" Property="Height" Value="9"/></DataTrigger>
                    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="{ScrollThumbHover}"/></Trigger>
                    <Trigger Property="IsDragging" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="{ScrollThumbDrag}"/></Trigger>
                  </ControlTemplate.Triggers></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageRightCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid></ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBlock"><Setter Property="Foreground" Value="{Ink}"/></Style>
    <!-- Type-in boxes: flat, a thin line, a brighter line while typing. -->
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="SelectionBrush" Value="{Accent}"/><Setter Property="Padding" Value="14,0"/><Setter Property="BorderThickness" Value="1"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/><Setter Property="Height" Value="34"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="{Pill}" Padding="{TemplateBinding Padding}">
          <ScrollViewer x:Name="PART_ContentHost" Focusable="False" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="bd" Property="BorderBrush" Value="{Soft}"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="bd" Property="BorderBrush" Value="{Highlight}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="bd" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <Grid Background="Transparent">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Border x:Name="box" Width="17" Height="17" CornerRadius="4" BorderThickness="1.5" BorderBrush="{Soft}" Background="{Page}" VerticalAlignment="Top" Margin="0,1,0,0">
            <Path x:Name="tick" Data="M3.5,8.5 L7,12 L13.5,4.5" Stroke="{AccentInk}" StrokeThickness="2.2" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Grid.Column="1" Margin="8,0,0,0" VerticalAlignment="Center"/>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsChecked" Value="True"><Setter TargetName="box" Property="Background" Value="{Accent}"/><Setter TargetName="box" Property="BorderBrush" Value="{Accent}"/><Setter TargetName="tick" Property="Visibility" Value="Visible"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="box" Property="BorderBrush" Value="{AccentText}"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="box" Property="BorderBrush" Value="{Highlight}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Grid Width="17" Height="17" VerticalAlignment="Center">
            <Ellipse x:Name="ring" StrokeThickness="1.5" Stroke="{Soft}" Fill="{Page}"/>
            <Ellipse x:Name="dot" Width="7" Height="7" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Grid>
          <ContentPresenter Margin="7,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsChecked" Value="True"><Setter TargetName="ring" Property="Fill" Value="{Accent}"/><Setter TargetName="ring" Property="Stroke" Value="{Accent}"/><Setter TargetName="dot" Property="Visibility" Value="Visible"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ring" Property="Stroke" Value="{AccentText}"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="ring" Property="Stroke" Value="{Highlight}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToolTip">
        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8" Padding="10,6" MaxWidth="460">
          <ContentPresenter><ContentPresenter.Resources><Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="Foreground" Value="{Ink}"/></Style></ContentPresenter.Resources></ContentPresenter></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="10" Padding="4">
          <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="bd" Background="Transparent" CornerRadius="6" Padding="12,5,18,5">
          <ContentPresenter ContentSource="Header" RecognizesAccessKey="True" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="bd" Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Foreground" Value="{Soft}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Foreground" Value="{Highlight}"/><Setter Property="Background" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Border x:Name="PART_Track" Background="{TemplateBinding Background}" CornerRadius="{Pill}" ClipToBounds="True">
          <Grid>
            <Border x:Name="PART_Indicator" Background="{TemplateBinding Foreground}" CornerRadius="{Pill}" HorizontalAlignment="Left"/>
            <Border x:Name="slide" Background="{TemplateBinding Foreground}" CornerRadius="{Pill}" Width="80" HorizontalAlignment="Left" Visibility="Collapsed">
              <Border.RenderTransform><TranslateTransform x:Name="slideMove" X="-80"/></Border.RenderTransform></Border>
          </Grid></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsIndeterminate" Value="True">
            <Setter TargetName="PART_Indicator" Property="Visibility" Value="Collapsed"/><Setter TargetName="slide" Property="Visibility" Value="Visible"/>
            <Trigger.EnterActions><BeginStoryboard x:Name="slideRun"><Storyboard RepeatBehavior="Forever">
              <DoubleAnimation Storyboard.TargetName="slideMove" Storyboard.TargetProperty="X" From="-80" To="900" Duration="0:0:1.8"/>
            </Storyboard></BeginStoryboard></Trigger.EnterActions>
            <Trigger.ExitActions><StopStoryboard BeginStoryboardName="slideRun"/></Trigger.ExitActions>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <!-- Drop-down lists in the app's colours -->
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="34"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid SnapsToDevicePixels="True">
          <ToggleButton x:Name="tb" Focusable="False" ClickMode="Press" IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
            <ToggleButton.Template><ControlTemplate TargetType="ToggleButton">
              <Border x:Name="b" Background="{Card2}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="{Pill}">
                <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,14,0"/>
              </Border>
              <ControlTemplate.Triggers>
                <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{Soft}"/></Trigger>
                <Trigger Property="IsChecked" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{Highlight}"/></Trigger>
              </ControlTemplate.Triggers></ControlTemplate></ToggleButton.Template>
          </ToggleButton>
          <Border x:Name="focusRing" BorderBrush="{Highlight}" BorderThickness="2" CornerRadius="{Pill}" Opacity="0" IsHitTestVisible="False"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}" Margin="16,0,34,0" VerticalAlignment="Center" HorizontalAlignment="Left" IsHitTestVisible="False"/>
          <Popup x:Name="PART_Popup" IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" VerticalOffset="4" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="12" Padding="4" MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="320" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
          <Trigger Property="IsKeyboardFocusWithin" Value="True"><Setter TargetName="focusRing" Property="Opacity" Value="1"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="b" Background="Transparent" CornerRadius="8" Padding="12,6"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="b" Property="Background" Value="{Card2}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="b" Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <!-- Pill buttons: the border drawn inside the rounded shape, hover/press only tint it, a ring when reached with Tab -->
    <Style TargetType="Button">
      <Setter Property="FocusVisualStyle"><Setter.Value>
        <Style><Setter Property="Control.Template"><Setter.Value><ControlTemplate><Border CornerRadius="{Pill}" BorderBrush="{Highlight}" BorderThickness="2" Margin="-3" SnapsToDevicePixels="True"/></ControlTemplate></Setter.Value></Setter></Style>
      </Setter.Value></Setter>
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card2}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="16,0"/><Setter Property="Height" Value="34"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Grid x:Name="g" SnapsToDevicePixels="True">
          <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="{Pill}"/>
          <Border x:Name="tint" Background="{Ink}" Opacity="0" CornerRadius="{Pill}" Margin="1"/>
          <ContentPresenter Margin="{TemplateBinding Padding}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="tint" Property="Opacity" Value="0.08"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="tint" Property="Opacity" Value="0.16"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="g" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Style.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter Property="Background" Value="{AccentHover}"/></Trigger></Style.Triggers>
    </Style>
'@

function Expand-Xaml([string]$Xaml) {
    <# Puts the shared styles into a window, then the look's colours in place of {Page}, {Ink} and so on. #>
    if ($Xaml.Contains('<Window.Resources>')) { $Xaml = $Xaml.Replace('<Window.Resources>', "<Window.Resources>`n" + $script:SharedStyles) }
    foreach ($k in ($script:Palette.Keys | Sort-Object Length -Descending)) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    # {Pill}: a corner radius of exactly half the height, so every pill has straight sides and round ends at any size
    if ($Xaml.Contains('{Pill}')) {
        if (-not ('FileCopierUi.PillRadius' -as [type])) {
            Add-Type -ReferencedAssemblies PresentationFramework, PresentationCore, WindowsBase, System.Xaml -TypeDefinition @"
namespace FileCopierUi {
    public class PillRadius : System.Windows.Data.IValueConverter {
        public static readonly PillRadius Half = new PillRadius();
        public object Convert(object v, System.Type t, object p, System.Globalization.CultureInfo c) {
            double h = (v is double) ? (double)v : 0; return new System.Windows.CornerRadius(System.Math.Max(0, h / 2)); }
        public object ConvertBack(object v, System.Type t, object p, System.Globalization.CultureInfo c) { throw new System.NotSupportedException(); }
    }
}
"@
        }
        $asm = [FileCopierUi.PillRadius].Assembly.GetName().Name
        $Xaml = $Xaml.Replace('{Pill}', '{Binding ActualHeight, RelativeSource={RelativeSource Self}, Converter={x:Static t:PillRadius.Half}}')
        $i = $Xaml.IndexOf('xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"')
        $Xaml = $Xaml.Insert($i, "xmlns:t=`"clr-namespace:FileCopierUi;assembly=$asm`" ")
    }
    return $Xaml
}

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('FileCopierDwm' -as [type])) { Add-Type -Namespace '' -Name 'FileCopierDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][FileCopierDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'No dark title bar' }
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'File-Copier.ico'

# ---------------------------------------------------------------------------
#  Help and version history
# ---------------------------------------------------------------------------
$script:VersionHistory = @'
1.06  (26 Dec 2026)
- Easier-to-see scrollbars in the light look: the scrollbar handle is
  now a darker shade. The dark look is unchanged.

1.05  (26 Dec 2026)
- If something goes wrong when you click a button or press a key, File
  Copier says so and keeps going, instead of closing.

1.04  (25 Dec 2026)
- Help names everything on the right-click menu and has a Settings part
  (tries, big files, byte checks, drives at once, keep awake, look).

1.03  (23 Dec 2026)
- Help, Settings and the question boxes are back to their old sizes; only
  the main window stays bigger.

1.02  (23 Dec 2026)
- Bigger windows: the main window, Help, Settings and the question boxes.

1.01  (23 Dec 2026)
- Normal copying, no list needed: Copy files... or Copy a folder..., then
  pick where it goes, and it starts copying straight away with the same
  progress bars, Pause and Stop. Dragging files or folders onto the window
  does the same.
- When done: do nothing, play a sound, sleep the PC or shut it down (with
  60 seconds to cancel).
- Carries on after a restart: if the PC or File Copier closed part-way, it
  offers to carry on next time.
- Recent lists: the arrow by Open list... has the last 10 lists you opened.
- Copies to different drives at the same time, each with its own bar (in
  Settings; on unless you turn it off).

1.00  (22 Dec 2026)
- First version: opens a text list of Copy lines and copies every file, with a
  bar for the whole list and one for the file being copied.
- Checks first: files that can't be found, files already there, and drives
  without room for the list.
- Pause, Resume and Stop; a failed copy is tried again after a wait, and the
  rest carry on. Retry failed when it's done.
- Copies the way robocopy does: makes missing folders, skips files that are
  already there (your choice), copies big files without Windows' cache, and
  never leaves a half-copied file under the real name.
- Drag a list onto the window, or drag files and folders in to make a list;
  save the list back as a text file.
'@

$script:HelpText = @'
WHAT IT DOES
File Copier reads a text file of Copy lines, like the ones you'd put in a .bat file, and copies every file for you, with a bar for the whole list and a bar for the file being copied.

A LIST LOOKS LIKE THIS
    Copy "D:\Videos\Video one.mp4" "E:\Backup\Videos\Video one.mp4"
    Copy "D:\Videos\Video two.mp4" "E:\Backup\Videos\"
One line for each file, both paths in quotes. If the second path ends with \ (or is a folder that's already there) the file keeps its own name. Xcopy and Robocopy lines are read too, and so are wildcards (*.mp4). Blank lines, rem, echo and @echo off are passed over. Any other line is shown in red as "Can't read", with the reason, and is never copied.

COPYING WITHOUT A LIST
- Copy files... picks one or more files; Copy a folder... picks a folder (with everything in it). Then pick where they go and the copying starts straight away, with the same bars, Pause and Stop.
- Dragging files or folders onto the window does the same.
- If the list already has files waiting, they're copied in the same run.

GETTING A LIST IN
- Open list... (Ctrl+O), or drag the .txt, .bat or .cmd file onto the window. The arrow next to Open list... has the last 10 lists you opened.
- Save list... writes the list back out as Copy lines.

CHECKING FIRST
As soon as a list is opened, File Copier looks at every file: is it there, how big is it, is a copy already at the other end, and is there room on each drive. Anything to know about shows under the file, and a red box says if a drive is short of room. Check again looks once more (after plugging a drive in, say).

COPYING
- Start (F5) copies every file that's waiting, from the top.
- Pause stops where it is, part-way through a file if need be. Resume carries on from the same spot.
- Stop ends the run. A file that was part-way is thrown away (the original is never touched) and goes back to waiting.
- If a copy fails (a NAS or USB drive dropping out for a moment), it waits and tries again; how many times is in Settings. Then it carries on with the rest.
- If a drive fills up, File Copier pauses and says so. Make room, then press Resume.
- The PC won't go to sleep while it's copying.
- At the end you get a summary of what was copied, skipped and failed. Retry failed has another go at the failed ones.
- When done (by Start): do nothing, play a sound, sleep the PC or shut it down. Sleep and Shut down count down 60 seconds first, with Cancel. It goes back to Do nothing each time File Copier starts.
- Copying to more than one drive? Each drive gets its own bar and they copy at the same time (files for the same drive still go one at a time). Turn it off in Settings if you'd rather one at a time.

IF IT STOPS PART-WAY
If the PC restarts, the power goes or File Copier is closed while copying, the next time it starts it offers to carry on with the files not copied yet. Files already copied are skipped; the one that was part-way is copied again from the start. Pressing Stop, or a run that finishes, doesn't count: nothing is offered then.

FILES THAT ARE ALREADY THERE
Pick what happens in the drop-down above the list:
- Skip if it's the same (the usual): same size and date means it's skipped; a different file is copied over.
- Always skip: never copies over anything.
- Copy over it if mine is newer.
- Always copy over it.

HOW IT COPIES
The copying is done the way robocopy does it, using Windows' own copy (the one Explorer and robocopy use). Missing folders are made. Big files (256 MB and over) are copied without Windows' cache, like robocopy /J, which is quicker for big videos. The copy is made under a temporary name (name.fcpart) and only given its real name once it's whole, so a half copy never looks finished. The copy is checked for size; tick "Check every copy byte by byte" in Settings to compare the contents too (slower: it reads both files again).

THE LIST
Click the counts (Waiting, Copied, Failed...) to show only those. Type in the find box to show only files whose name or folder has those words; the X clears it. Remove (Delete) takes the picked lines out of the list; Clear empties it. Right-click a file for: Open the folder it's copied from, Open the folder it's copied to, Copy the line (the Copy line for that file, ready to paste) and Remove from list.

SETTINGS
- When a copy fails: how many times to try again, and how long to wait each time.
- Copy big files without Windows' cache (quicker for big videos), and Check every copy byte by byte (safer, slower).
- Copy to different drives at the same time (on to start with).
- Keep the PC awake while copying.
- Look: Dark, Light or Same as Windows. A new look is used the next time File Copier starts.

KEYS
F1 Help   Ctrl+O Open list   Ctrl+S Save list   F5 Start   Space Pause / Resume   Delete Remove   Ctrl+F Find
'@

$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" UseLayoutRounding="True"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False"
        WindowStartupLocation="CenterOwner" Background="{Page}" Foreground="{Ink}" FontFamily="Segoe UI" FontSize="13">
  <Window.Resources>
  </Window.Resources>
  <StackPanel Margin="22" Width="460">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{AccentText}" FocusVisualStyle="{x:Null}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <TextBlock TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}" FontSize="12" Text="Built with Claude (Anthropic)."/>
    <TextBlock x:Name="AboutNewTitle" FontWeight="SemiBold" Margin="0,14,0,6"/>
    <Border Background="{Card}" CornerRadius="10" Padding="12,10" BorderBrush="{Line}" BorderThickness="1">
      <TextBlock x:Name="AboutHistory" FontFamily="Consolas" FontSize="12" TextWrapping="Wrap"/>
    </Border>
    <DockPanel Margin="0,16,0,0">
      <Button x:Name="AboutHistoryBtn" DockPanel.Dock="Left" Content="Version history..." ToolTip="Every version and what changed, in its own window"/>
      <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="90" IsDefault="True" IsCancel="True" Style="{StaticResource Primary}"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

$script:HelpXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" UseLayoutRounding="True"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="640" Height="680" MinWidth="440" MinHeight="360" ShowInTaskbar="False"
        WindowStartupLocation="CenterOwner" Background="{Page}" Foreground="{Ink}" FontFamily="Segoe UI" FontSize="13">
  <Window.Resources>
  </Window.Resources>
  <DockPanel Margin="18">
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="90" Margin="0,14,0,0"
            IsDefault="True" IsCancel="True" Style="{StaticResource Primary}"/>
    <Border Background="{Card}" CornerRadius="14" Padding="18,14">
      <ScrollViewer VerticalScrollBarVisibility="Auto">
        <TextBlock x:Name="HelpText" TextWrapping="Wrap" LineHeight="20"/>
      </ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@

$script:AskXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" UseLayoutRounding="True" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="520" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner"
        Background="{Page}" FontFamily="Segoe UI" FontSize="13" ShowInTaskbar="False">
  <Window.Resources>
  </Window.Resources>
  <Border Background="{Card}" CornerRadius="16" Margin="14" Padding="22,18">
    <StackPanel>
      <TextBlock x:Name="AskTitle" FontSize="17" FontWeight="SemiBold" TextWrapping="Wrap"/>
      <TextBlock x:Name="AskText" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,8,0,18" LineHeight="19"/>
      <WrapPanel x:Name="AskButtons" HorizontalAlignment="Right"/>
    </StackPanel>
  </Border>
</Window>
'@

function Show-Ask {
    <# The first button is the main (Graphite) one; the last one is also Esc. Returns the button's text, or '' if closed. #>
    param([string]$Title, [string]$Text, [string[]]$Buttons, [string]$WindowTitle = $script:AppName, [int]$Countdown = 0)
    $w = New-XamlWindow $script:AskXaml -Owner $window
    $w.Title = $WindowTitle
    $w.FindName('AskTitle').Text = $Title
    $w.FindName('AskText').Text = $Text
    if (-not $Text) { $w.FindName('AskText').Margin = '0,0,0,14' }
    $panel = $w.FindName('AskButtons')
    $w.Tag = ''
    for ($i = 0; $i -lt $Buttons.Count; $i++) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $Buttons[$i]; $b.Tag = $Buttons[$i]; $b.Margin = '8,0,0,0'
        if ($i -eq 0) { $b.Style = $w.FindResource('Primary'); $b.IsDefault = $true }
        if ($i -eq $Buttons.Count - 1) { $b.IsCancel = $true }
        $b.Add_Click({ $win = [Windows.Window]::GetWindow($this); $win.Tag = [string]$this.Tag; $win.Close() })
        [void]$panel.Children.Add($b)
    }
    if ($Countdown -gt 0) {
        # The first button happens by itself when the count reaches 0 (used by "When done").
        $script:AskWin = $w; $script:AskLeft = $Countdown; $script:AskBase = $Text; $script:AskFirst = $Buttons[0]
        $w.FindName('AskText').Text = "$Text`n`nIn $Countdown seconds."
        $script:AskTimer = New-Object Windows.Threading.DispatcherTimer
        $script:AskTimer.Interval = [TimeSpan]::FromSeconds(1)
        $script:AskTimer.Add_Tick({
            $script:AskLeft--
            if ($script:AskLeft -le 0) { $script:AskTimer.Stop(); $script:AskWin.Tag = $script:AskFirst; $script:AskWin.Close(); return }
            $script:AskWin.FindName('AskText').Text = "$script:AskBase`n`nIn $script:AskLeft second$(if ($script:AskLeft -ne 1) { 's' })."
        })
        $script:AskTimer.Start()
    }
    [void]$w.ShowDialog()
    if ($Countdown -gt 0) { $script:AskTimer.Stop() }
    return [string]$w.Tag
}

function Invoke-Safely([scriptblock]$Action) {
    <# Runs a click or key handler. If it goes wrong, File Copier says so and writes the log, instead of closing. #>
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-Ask 'Something went wrong' $_.Exception.Message @('OK'))
    }
}

function Show-About {
    <# The About box (house style): logo, name, version, description, where the data is, repo, copyright and licence. #>
    $w = New-XamlWindow $script:AboutXaml -Owner $window
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source      = Get-AssetImage 'File-Copier.png'
    $w.FindName('AboutName').Text        = $script:AppName
    $w.FindName('AboutVersion').Text     = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text = $script:Description
    $w.FindName('AboutData').Text        = "Settings and log: $script:DataDir"
    $w.FindName('AboutRepoText').Text    = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Invoke-Safely { Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true } })
    $w.FindName('AboutCopyright').Text   = "$script:Copyright  ·  MIT licence"
    $blocks = $script:VersionHistory.Trim() -split "`r?`n\s*`r?`n"
    $w.FindName('AboutNewTitle').Text    = "What's new in $script:AppVersion"
    $w.FindName('AboutHistory').Text     = (($blocks[0] -split "`r?`n") | Select-Object -Skip 1) -join "`n"
    $w.FindName('AboutHistoryBtn').Add_Click({ Invoke-Safely { Show-TextWindow "$script:AppName - Version history" $script:VersionHistory -Mono -Owner ([Windows.Window]::GetWindow($this)) } })
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

function Show-TextWindow {
    param([string]$Title, [string]$Text, [switch]$Mono, [Windows.Window]$Owner = $window)
    $w = New-XamlWindow $script:HelpXaml -Owner $Owner
    $w.Title = $Title
    $t = $w.FindName('HelpText'); $t.Text = $Text.Trim()
    if ($Mono) { $t.FontFamily = 'Consolas'; $t.FontSize = 12; $t.LineHeight = 17 }
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
function Show-Help { Show-TextWindow "$script:AppName - Help" $script:HelpText }

# ---------------------------------------------------------------------------
#  Settings window
# ---------------------------------------------------------------------------
$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" UseLayoutRounding="True" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="560" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner"
        Background="{Page}" FontFamily="Segoe UI" FontSize="13" ShowInTaskbar="False">
  <Window.Resources>
  </Window.Resources>
  <StackPanel Margin="16" Background="{Page}">
    <Border Background="{Card}" CornerRadius="16" Padding="22,18">
      <StackPanel>
        <TextBlock Text="When a copy fails" FontSize="15" FontWeight="SemiBold"/>
        <TextBlock Text="A NAS or USB drive that drops out for a moment usually comes back. File Copier waits, then tries that file again before it moves on." Foreground="{Soft}" TextWrapping="Wrap" Margin="0,4,0,10"/>
        <StackPanel Orientation="Horizontal">
          <TextBlock Text="Try again" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <ComboBox x:Name="SetRetries" Width="90"/>
          <TextBlock Text="times, waiting" VerticalAlignment="Center" Margin="10,0,10,0"/>
          <ComboBox x:Name="SetWait" Width="110"/>
          <TextBlock Text="each time" VerticalAlignment="Center" Margin="10,0,0,0"/>
        </StackPanel>
        <TextBlock Text="Copying" FontSize="15" FontWeight="SemiBold" Margin="0,20,0,8"/>
        <CheckBox x:Name="SetNoCache" Margin="0,0,0,8"><TextBlock TextWrapping="Wrap" Text="Copy big files (256 MB and over) without Windows' cache, like robocopy /J. Quicker for big videos."/></CheckBox>
        <CheckBox x:Name="SetCompare" Margin="0,0,0,8"><TextBlock TextWrapping="Wrap" Text="Check every copy byte by byte against the original. Safer, but slower: it reads both files again."/></CheckBox>
        <CheckBox x:Name="SetDrives" Margin="0,0,0,8"><TextBlock TextWrapping="Wrap" Text="Copy to different drives at the same time. Quicker when a list goes to more than one drive; files for the same drive still go one at a time."/></CheckBox>
        <CheckBox x:Name="SetAwake"><TextBlock TextWrapping="Wrap" Text="Keep the PC awake while copying"/></CheckBox>
        <TextBlock Text="Look" FontSize="15" FontWeight="SemiBold" Margin="0,20,0,8"/>
        <StackPanel Orientation="Horizontal">
          <RadioButton x:Name="LookDark" Content="Dark" GroupName="L" Margin="0,0,20,0"/>
          <RadioButton x:Name="LookLight" Content="Light" GroupName="L" Margin="0,0,20,0"/>
          <RadioButton x:Name="LookSystem" Content="Same as Windows" GroupName="L"/>
        </StackPanel>
        <TextBlock x:Name="LookNote" Text="A new look is used the next time File Copier starts." Foreground="{Soft}" FontSize="12" Margin="0,6,0,0"/>
      </StackPanel>
    </Border>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button x:Name="SetSave" Content="Save" MinWidth="90" Style="{StaticResource Primary}" IsDefault="True"/>
      <Button x:Name="SetCancel" Content="Cancel" MinWidth="90" Margin="8,0,0,0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    $w = New-XamlWindow $script:SettingsXaml -Owner $window
    $w.Title = "$script:AppName - Settings"
    $r = $w.FindName('SetRetries'); foreach ($n in 0, 1, 2, 3, 5, 10) { [void]$r.Items.Add([string]$n) }
    $r.SelectedItem = [string][int]$script:Settings.Retries; if ($r.SelectedIndex -lt 0) { $r.SelectedItem = '3' }
    $wt = $w.FindName('SetWait'); foreach ($n in '5 seconds', '10 seconds', '30 seconds', '1 minute') { [void]$wt.Items.Add($n) }
    $wt.SelectedIndex = switch ([int]$script:Settings.WaitSeconds) { 10 { 1 } 30 { 2 } 60 { 3 } default { 0 } }
    $w.FindName('SetNoCache').IsChecked = [bool]$script:Settings.NoCacheForBig
    $w.FindName('SetCompare').IsChecked = [bool]$script:Settings.CompareContents
    $w.FindName('SetAwake').IsChecked = [bool]$script:Settings.KeepAwake
    $w.FindName('SetDrives').IsChecked = [bool]$script:Settings.DrivesAtOnce
    switch ($script:Settings.Look) { 'Light' { $w.FindName('LookLight').IsChecked = $true } 'System' { $w.FindName('LookSystem').IsChecked = $true } default { $w.FindName('LookDark').IsChecked = $true } }
    $w.FindName('SetCancel').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    $w.FindName('SetSave').Add_Click({ Invoke-Safely {
        $win = [Windows.Window]::GetWindow($this)
        $script:Settings.Retries = [int]$win.FindName('SetRetries').SelectedItem
        $script:Settings.WaitSeconds = @(5, 10, 30, 60)[[Math]::Max(0, $win.FindName('SetWait').SelectedIndex)]
        $script:Settings.NoCacheForBig = [bool]$win.FindName('SetNoCache').IsChecked
        $script:Settings.CompareContents = [bool]$win.FindName('SetCompare').IsChecked
        $script:Settings.KeepAwake = [bool]$win.FindName('SetAwake').IsChecked
        $script:Settings.DrivesAtOnce = [bool]$win.FindName('SetDrives').IsChecked
        $script:Settings.Look = if ($win.FindName('LookLight').IsChecked) { 'Light' } elseif ($win.FindName('LookSystem').IsChecked) { 'System' } else { 'Dark' }
        Save-Settings
        $msg = 'Settings saved.'
        if ($script:Copier.Running) { $msg += ' They apply from the next Start.' }
        if ($script:Settings.Look -ne $script:StartLook) { $msg += ' The new look is used the next time File Copier starts.' }
        Set-Status $msg
        $win.Close()
    } })
    [void]$w.ShowDialog()
}

# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" UseLayoutRounding="True"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1640" Height="1080" MinWidth="960" MinHeight="600" AllowDrop="True"
        WindowStartupLocation="CenterScreen" Background="{Page}" Foreground="{Ink}" FontFamily="Segoe UI" FontSize="13">
  <Window.TaskbarItemInfo><TaskbarItemInfo/></Window.TaskbarItemInfo>
  <Window.Resources>
    <BooleanToVisibilityConverter x:Key="b2v"/>
    <Style x:Key="Count" TargetType="RadioButton">
      <Setter Property="FocusVisualStyle"><Setter.Value>
        <Style><Setter Property="Control.Template"><Setter.Value><ControlTemplate><Border CornerRadius="{Pill}" BorderBrush="{Highlight}" BorderThickness="2" SnapsToDevicePixels="True"/></ControlTemplate></Setter.Value></Setter></Style>
      </Setter.Value></Setter>
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,0,6,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <Border x:Name="b" Background="Transparent" BorderBrush="{Line}" BorderThickness="1" CornerRadius="{Pill}" Padding="14,5" SnapsToDevicePixels="True">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter Property="Foreground" Value="{Ink}"/><Setter TargetName="b" Property="BorderBrush" Value="{Soft}"/></Trigger>
          <Trigger Property="IsChecked" Value="True"><Setter TargetName="b" Property="Background" Value="{Accent}"/><Setter TargetName="b" Property="BorderBrush" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBtn" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Width" Value="34"/><Setter Property="Height" Value="34"/><Setter Property="Padding" Value="0"/><Setter Property="Margin" Value="6,0,0,0"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="10"/><Setter Property="Content" Value="&#xE894;"/>
      <Setter Property="ToolTip" Value="Clear"/>
    </Style>
    <Style x:Key="Icon" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="Foreground" Value="{AccentText}"/><Setter Property="Margin" Value="0,1,8,0"/><Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="Row" TargetType="ListBoxItem">
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="b" Background="Transparent" CornerRadius="10" Padding="12,8" Margin="0,0,0,3" BorderThickness="1.5" BorderBrush="Transparent" SnapsToDevicePixels="True"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{Card2}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="b" Property="Background" Value="{Select}"/><Setter TargetName="b" Property="BorderBrush" Value="{Highlight}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <DataTemplate x:Key="RowTemplate">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="98"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <Border x:Name="pill" Background="{Card2}" CornerRadius="9" Padding="0,2" Width="86" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="0,1,0,0">
          <TextBlock x:Name="st" Text="{Binding StatusText}" FontSize="11.5" FontWeight="SemiBold" Foreground="{Soft}" HorizontalAlignment="Center"/>
        </Border>
        <StackPanel Grid.Column="1">
          <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
          <TextBlock Text="{Binding Route}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,1,0,0"/>
          <TextBlock x:Name="note" Text="{Binding Note}" FontSize="12" Foreground="{AccentText}" TextWrapping="Wrap" Margin="0,2,0,0" Visibility="{Binding HasNote, Converter={StaticResource b2v}}"/>
          <ProgressBar Height="5" Margin="0,6,0,1" Maximum="100" Value="{Binding Percent, Mode=OneWay}" Visibility="{Binding BarShown, Converter={StaticResource b2v}}"/>
        </StackPanel>
        <TextBlock Grid.Column="2" Text="{Binding SizeText}" Foreground="{Soft}" Margin="14,0,4,0" VerticalAlignment="Top"/>
      </Grid>
      <DataTemplate.Triggers>
        <DataTrigger Binding="{Binding Kind}" Value="Copying"><Setter TargetName="pill" Property="Background" Value="{Accent}"/><Setter TargetName="st" Property="Foreground" Value="{AccentInk}"/></DataTrigger>
        <DataTrigger Binding="{Binding Kind}" Value="Checking"><Setter TargetName="pill" Property="Background" Value="{Accent}"/><Setter TargetName="st" Property="Foreground" Value="{AccentInk}"/></DataTrigger>
        <DataTrigger Binding="{Binding Kind}" Value="Done"><Setter TargetName="st" Property="Foreground" Value="{Good}"/></DataTrigger>
        <DataTrigger Binding="{Binding Kind}" Value="Failed"><Setter TargetName="st" Property="Foreground" Value="{Bad}"/><Setter TargetName="pill" Property="Background" Value="{BadBack}"/></DataTrigger>
        <DataTrigger Binding="{Binding Kind}" Value="Problem"><Setter TargetName="st" Property="Foreground" Value="{Bad}"/><Setter TargetName="pill" Property="Background" Value="{BadBack}"/><Setter TargetName="note" Property="Foreground" Value="{Bad}"/></DataTrigger>
        <DataTrigger Binding="{Binding Warn}" Value="True"><Setter TargetName="note" Property="Foreground" Value="{Bad}"/></DataTrigger>
      </DataTemplate.Triggers>
    </DataTemplate>
  </Window.Resources>

  <DockPanel Background="{Page}">
    <!-- Header -->
    <Border DockPanel.Dock="Top" Background="{Header}" Padding="20,12">
      <DockPanel>
        <Button x:Name="HelpBtn" DockPanel.Dock="Right" Content="?" Width="36" Height="36" Padding="0" FontWeight="Bold" ToolTip="Help (F1)"/>
        <Button x:Name="AboutBtn" DockPanel.Dock="Right" Content="About" Height="36" Margin="0,0,8,0"/>
        <Button x:Name="SettingsBtn" DockPanel.Dock="Right" Height="36" Margin="0,0,8,0" ToolTip="Tries, copying and look">
          <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE713;" Style="{StaticResource Icon}"/><TextBlock Text="Settings"/></StackPanel>
        </Button>
        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
          <Image x:Name="HeaderLogo" Width="36" Height="36" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="File Copier" FontSize="19" FontWeight="Bold"/>
              <TextBlock x:Name="HeaderVersion" Foreground="{Soft}" Margin="8,0,0,2" VerticalAlignment="Bottom"/>
            </StackPanel>
            <TextBlock Text="Copies the files in your Copy lists" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Status line -->
    <Border DockPanel.Dock="Bottom" Background="{Header}" Padding="20,7">
      <DockPanel>
        <TextBlock x:Name="ListName" DockPanel.Dock="Right" Foreground="{Soft}" Margin="16,0,0,0" TextTrimming="CharacterEllipsis" MaxWidth="460"/>
        <TextBlock x:Name="StatusText" Foreground="{Soft}" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
      </DockPanel>
    </Border>

    <DockPanel Margin="16,14,16,12">
      <!-- The list's buttons -->
      <DockPanel DockPanel.Dock="Top" Margin="0,0,0,12">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" Margin="16,0,0,0" VerticalAlignment="Top">
          <TextBlock Text="If a file is already there" VerticalAlignment="Center" Foreground="{Soft}" Margin="0,0,10,0"/>
          <ComboBox x:Name="ClashBox" Width="220" ToolTip="What to do when a file with the same name is already where it's going"/>
        </StackPanel>
        <WrapPanel>
          <Button x:Name="OpenBtn" Margin="0,0,2,0" ToolTip="Open a text file of Copy lines (Ctrl+O). You can also drag one onto the window.">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8E5;" Style="{StaticResource Icon}"/><TextBlock Text="Open list..."/></StackPanel>
          </Button>
          <Button x:Name="RecentBtn" Margin="0,0,8,0" Padding="9,0" ToolTip="Lists you opened lately">
            <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="11" VerticalAlignment="Center"/>
            <Button.ContextMenu><ContextMenu x:Name="RecentMenu"/></Button.ContextMenu>
          </Button>
          <Button x:Name="AddBtn" Margin="0,0,8,0" ToolTip="Pick files, then the folder to copy them to, and they copy straight away. You can also drag files and folders onto the window.">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8C8;" Style="{StaticResource Icon}"/><TextBlock Text="Copy files..."/></StackPanel>
          </Button>
          <Button x:Name="AddFolderBtn" Margin="0,0,8,0" ToolTip="Pick a folder, then where to copy it to, and it copies straight away (with everything in it)">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8B7;" Style="{StaticResource Icon}"/><TextBlock Text="Copy a folder..."/></StackPanel>
          </Button>
          <Button x:Name="SaveBtn" Margin="0,0,8,0" ToolTip="Save the list as a text file of Copy lines (Ctrl+S)">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE74E;" Style="{StaticResource Icon}"/><TextBlock Text="Save list..."/></StackPanel>
          </Button>
          <Button x:Name="CheckBtn" Margin="0,0,8,0" ToolTip="Look at every file again: is it there, is a copy already there, is there room">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE72C;" Style="{StaticResource Icon}"/><TextBlock Text="Check again"/></StackPanel>
          </Button>
          <Button x:Name="RemoveBtn" Margin="0,0,8,0" ToolTip="Take the picked lines out of the list (Delete). Nothing is deleted from your drives.">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE738;" Style="{StaticResource Icon}"/><TextBlock Text="Remove"/></StackPanel>
          </Button>
          <Button x:Name="ClearBtn" ToolTip="Empty the list. Nothing is deleted from your drives.">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE74D;" Style="{StaticResource Icon}"/><TextBlock Text="Clear list"/></StackPanel>
          </Button>
        </WrapPanel>
      </DockPanel>

      <!-- Progress card -->
      <Border DockPanel.Dock="Top" Background="{Card}" CornerRadius="16" Padding="20,16" Margin="0,0,0,10">
        <StackPanel>
          <DockPanel>
            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center" Margin="20,0,0,0">
              <Button x:Name="StartBtn" Style="{StaticResource Primary}" MinWidth="110" ToolTip="Copy every file that's waiting (F5)">
                <StackPanel Orientation="Horizontal"><TextBlock x:Name="StartIcon" Text="&#xE768;" FontFamily="Segoe MDL2 Assets" Foreground="{AccentInk}" Margin="0,1,8,0" VerticalAlignment="Center"/><TextBlock x:Name="StartText" Text="Start" Foreground="{AccentInk}"/></StackPanel>
              </Button>
              <Button x:Name="PauseBtn" MinWidth="110" Margin="8,0,0,0" ToolTip="Pause where it is; Resume carries on from the same spot (Space)">
                <StackPanel Orientation="Horizontal"><TextBlock x:Name="PauseIcon" Text="&#xE769;" Style="{StaticResource Icon}"/><TextBlock x:Name="PauseText" Text="Pause"/></StackPanel>
              </Button>
              <Button x:Name="StopBtn" MinWidth="96" Margin="8,0,0,0" ToolTip="End the run. A file that's part-way is thrown away and goes back to waiting; the original is never touched.">
                <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE71A;" Style="{StaticResource Icon}"/><TextBlock Text="Stop"/></StackPanel>
              </Button>
              <Button x:Name="RetryBtn" Margin="8,0,0,0" ToolTip="Copy the failed files again">
                <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE777;" Style="{StaticResource Icon}"/><TextBlock Text="Retry failed"/></StackPanel>
              </Button>
              <TextBlock Text="When done" VerticalAlignment="Center" Foreground="{Soft}" Margin="18,0,10,0"/>
              <ComboBox x:Name="DoneBox" Width="170" ToolTip="What to do when the copying is finished. Sleep and Shut down wait 60 seconds first, so you can cancel. You can change this while it's copying."/>
            </StackPanel>
            <TextBlock x:Name="OverallTitle" FontSize="17" FontWeight="SemiBold" Text="Open a list, or pick files or a folder to copy" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
          </DockPanel>
          <ProgressBar x:Name="OverallBar" Height="12" Margin="0,14,0,0" Maximum="1000"/>
          <TextBlock x:Name="OverallText" Foreground="{Soft}" Margin="0,8,0,0" TextTrimming="CharacterEllipsis"/>
          <!-- One bar per drive being copied to (one when copying to one drive) -->
          <StackPanel x:Name="CurrentPanel" Margin="0,4,0,0" Visibility="Collapsed"/>
        </StackPanel>
      </Border>

      <!-- Warnings: drives short of room, a full drive, lines that can't be read -->
      <Border x:Name="WarnBox" DockPanel.Dock="Top" Background="{BadBack}" BorderBrush="{Bad}" BorderThickness="1" CornerRadius="12" Padding="16,10" Margin="0,0,0,10" Visibility="Collapsed">
        <DockPanel>
          <TextBlock Text="&#xE7BA;" FontFamily="Segoe MDL2 Assets" Foreground="{Bad}" FontSize="16" Margin="0,1,12,0" VerticalAlignment="Top"/>
          <TextBlock x:Name="WarnText" TextWrapping="Wrap" LineHeight="19"/>
        </DockPanel>
      </Border>

      <!-- Counts (click to show only those) and find -->
      <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
          <Grid>
            <TextBox x:Name="FindBox" Width="240" ToolTip="Show only files whose name or folder has these words (Ctrl+F)"/>
            <TextBlock x:Name="FindHint" Text="Find in the list" Foreground="{Soft}" Margin="16,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          </Grid>
          <Button x:Name="FindClear" Style="{StaticResource ClearBtn}"/>
        </StackPanel>
        <WrapPanel x:Name="CountPanel" VerticalAlignment="Center">
          <RadioButton x:Name="ShowAll" Style="{StaticResource Count}" GroupName="Show" IsChecked="True" Tag="All"/>
          <RadioButton x:Name="ShowWaiting" Style="{StaticResource Count}" GroupName="Show" Tag="Waiting"/>
          <RadioButton x:Name="ShowDone" Style="{StaticResource Count}" GroupName="Show" Tag="Done"/>
          <RadioButton x:Name="ShowSkipped" Style="{StaticResource Count}" GroupName="Show" Tag="Skipped"/>
          <RadioButton x:Name="ShowFailed" Style="{StaticResource Count}" GroupName="Show" Tag="Failed"/>
          <RadioButton x:Name="ShowProblem" Style="{StaticResource Count}" GroupName="Show" Tag="Problem"/>
        </WrapPanel>
      </DockPanel>

      <!-- The list -->
      <Border Background="{Card}" CornerRadius="16" Padding="8,8,4,8">
        <Grid>
          <ListBox x:Name="List" Background="Transparent" BorderThickness="0" SelectionMode="Extended" ItemContainerStyle="{StaticResource Row}" ItemTemplate="{StaticResource RowTemplate}"
                   ScrollViewer.HorizontalScrollBarVisibility="Disabled" VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling" VirtualizingPanel.ScrollUnit="Pixel">
            <ListBox.ContextMenu>
              <ContextMenu>
                <MenuItem x:Name="MenuOpenSource" Header="Open the folder it's copied from"/>
                <MenuItem x:Name="MenuOpenDest" Header="Open the folder it's copied to"/>
                <MenuItem x:Name="MenuCopyLine" Header="Copy the line"/>
                <MenuItem x:Name="MenuRemove" Header="Remove from list"/>
              </ContextMenu>
            </ListBox.ContextMenu>
          </ListBox>
          <StackPanel x:Name="EmptyPanel" VerticalAlignment="Center" HorizontalAlignment="Center" IsHitTestVisible="False">
            <TextBlock Text="&#xE8B7;" FontFamily="Segoe MDL2 Assets" FontSize="44" Foreground="{AccentText}" HorizontalAlignment="Center"/>
            <TextBlock x:Name="EmptyTitle" Text="No list open yet" FontSize="17" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,12,0,4"/>
            <TextBlock x:Name="EmptyText" Text="Open a text file of Copy lines, or drag one here. Or use Copy files... / Copy a folder..., or drag files and folders here, to copy them straight away." Foreground="{Soft}" HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap" MaxWidth="460"/>
          </StackPanel>
          <Border x:Name="BusyPanel" Background="{Card}" CornerRadius="16" Visibility="Collapsed">
            <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" Width="360">
              <TextBlock x:Name="BusyText" Text="Reading the list..." FontSize="15" FontWeight="SemiBold" HorizontalAlignment="Center"/>
              <ProgressBar IsIndeterminate="True" Height="6" Margin="0,12,0,0"/>
            </StackPanel>
          </Border>
        </Grid>
      </Border>
    </DockPanel>
  </DockPanel>
</Window>
'@

$window = New-XamlWindow $mainXaml
$ui = @{}
foreach ($n in 'HeaderLogo', 'HeaderVersion', 'HelpBtn', 'AboutBtn', 'SettingsBtn', 'StatusText', 'ListName', 'ClashBox', 'OpenBtn', 'AddBtn', 'AddFolderBtn', 'SaveBtn', 'CheckBtn',
    'RemoveBtn', 'ClearBtn', 'StartBtn', 'StartIcon', 'StartText', 'PauseBtn', 'PauseIcon', 'PauseText', 'StopBtn', 'RetryBtn', 'OverallTitle', 'OverallBar',
    'OverallText', 'CurrentPanel', 'RecentBtn', 'RecentMenu', 'DoneBox', 'WarnBox', 'WarnText', 'FindBox', 'FindClear', 'ShowAll', 'ShowWaiting',
    'ShowDone', 'ShowSkipped', 'ShowFailed', 'ShowProblem', 'List', 'EmptyPanel', 'EmptyTitle', 'EmptyText', 'BusyPanel', 'BusyText',
    'MenuOpenSource', 'MenuOpenDest', 'MenuCopyLine', 'MenuRemove', 'FindHint') {
    $ui[$n] = $window.FindName($n)
}
$window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
$ui.HeaderLogo.Source = Get-AssetImage 'File-Copier.png'
$ui.HeaderVersion.Text = "v$script:AppVersion"
# v1.02 made the window bigger: a size saved by an older version is brought up to the new one once.
if ([int]$script:Settings.SizeV -lt 2) {
    $script:Settings.SizeV = 2
    $script:Settings.Width = [Math]::Max(1640, [double]$script:Settings.Width); $script:Settings.Height = [Math]::Max(1080, [double]$script:Settings.Height)
}
$wa = [Windows.SystemParameters]::WorkArea
$window.Width = [Math]::Min($wa.Width, [Math]::Max(900, [double]$script:Settings.Width))
$window.Height = [Math]::Min($wa.Height, [Math]::Max(560, [double]$script:Settings.Height))

foreach ($c in "Skip it if it's the same", 'Always skip it', 'Copy over it if mine is newer', 'Always copy over it') { [void]$ui.ClashBox.Items.Add($c) }
$ui.ClashBox.SelectedIndex = [int]$script:Settings.Clash

# ---------------------------------------------------------------------------
#  State
# ---------------------------------------------------------------------------
$script:Items = New-Object 'System.Collections.ObjectModel.ObservableCollection[FileCopierApp.CopyItem]'
$ui.List.ItemsSource = $script:Items
$script:View = [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items)
$script:Copier = New-Object FileCopierApp.Copier
$script:ListPath = ''
$script:SpaceWarnings = @()
$script:Busy = $null                 # a background read or check: @{ PS; Handle; Done }
$script:LastChanges = -1
$script:Samples = New-Object System.Collections.Generic.List[object]
$script:WasRunning = $false
$script:ShowKind = 'All'

function Set-Status([string]$Text) { $ui.StatusText.Text = $Text }

function Format-Size([long]$Bytes) { return [FileCopierApp.Engine]::FormatSize($Bytes) }

function Format-Span([TimeSpan]$T) {
    if ($T.TotalSeconds -lt 60) { return '{0} s' -f [Math]::Max(1, [int]$T.TotalSeconds) }
    if ($T.TotalMinutes -lt 60) { return '{0} min' -f [int][Math]::Ceiling($T.TotalMinutes) }
    return '{0} h {1} min' -f [int][Math]::Floor($T.TotalHours), $T.Minutes
}

# ---------------------------------------------------------------------------
#  Background work: reading a list and checking it can take a while on a NAS,
#  so it runs in its own runspace and the window keeps going.
# ---------------------------------------------------------------------------
function Start-Busy {
    param([string]$Text, [scriptblock]$Work, [object[]]$ArgList, [scriptblock]$Done)
    if ($script:Busy) { return }
    $ui.BusyText.Text = $Text
    $ui.BusyPanel.Visibility = 'Visible'
    Update-Buttons
    $rs = [runspacefactory]::CreateRunspace(); $rs.ApartmentState = 'MTA'; $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript("Add-Type -TypeDefinition ([IO.File]::ReadAllText('$($enginePath.Replace("'", "''"))')) -ErrorAction SilentlyContinue")
    [void]$ps.AddStatement().AddScript($Work)
    foreach ($a in $ArgList) { [void]$ps.AddArgument($a) }
    $script:Busy = @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Done = $Done }
}

function Test-Busy {
    $b = $script:Busy
    if (-not $b -or -not $b.Handle.IsCompleted) { return }
    $script:Busy = $null
    $result = $null; $err = $null
    try { $result = $b.PS.EndInvoke($b.Handle) } catch { $err = $_.Exception.InnerException; if (-not $err) { $err = $_.Exception } }
    if (-not $err -and $b.PS.Streams.Error.Count -gt 0) { $err = $b.PS.Streams.Error[0].Exception }
    $b.PS.Dispose(); $b.RS.Dispose()
    $ui.BusyPanel.Visibility = 'Collapsed'
    $value = if ($result -and $result.Count -gt 0) { $result[$result.Count - 1] } else { $null }
    & $b.Done $value $err
    Update-Buttons
}

# The engine's types are made afresh in the background runspace, so items come back as that runspace's
# own CopyItem type. They're rebuilt here as this window's CopyItem, so the list and the copier share one type.
function ConvertTo-Item($o) {
    $it = New-Object FileCopierApp.CopyItem
    $it.Line = $o.Line; $it.Raw = $o.Raw; $it.Source = $o.Source; $it.Dest = $o.Dest; $it.Size = $o.Size
    $it.Kind = $o.Kind; $it.Note = $o.Note; $it.Warn = $o.Warn
    return $it
}

# Recent lists: the last 10 opened, newest first.
function Add-Recent([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    $list = @($full) + @($script:Settings.Recent | Where-Object { $_ -and $_ -ne $full })
    $script:Settings.Recent = @($list | Select-Object -First 10)
}
function Show-RecentMenu {
    $m = $ui.RecentMenu
    $m.Items.Clear()
    $recent = @($script:Settings.Recent | Where-Object { $_ })
    if ($recent.Count -eq 0) {
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = 'No lists opened yet'; $mi.IsEnabled = $false; [void]$m.Items.Add($mi)
    }
    foreach ($p in $recent) {
        $mi = New-Object Windows.Controls.MenuItem
        $there = Test-Path -LiteralPath $p
        $mi.Header = "$(Split-Path -Leaf $p)   ($(Split-Path -Parent $p))$(if (-not $there) { '  - not there now' })"
        $mi.Tag = $p; $mi.IsEnabled = $there
        $mi.Add_Click({ Invoke-Safely { Open-ListAsk ([string]$this.Tag) } })
        [void]$m.Items.Add($mi)
    }
    if ($recent.Count) {
        [void]$m.Items.Add((New-Object Windows.Controls.Separator))
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = 'Clear this list'
        $mi.Add_Click({ Invoke-Safely { $script:Settings.Recent = @(); Save-Settings; Set-Status 'Cleared the recent lists.' } })
        [void]$m.Items.Add($mi)
    }
    $m.PlacementTarget = $ui.RecentBtn; $m.Placement = 'Bottom'; $m.IsOpen = $true
}

function Open-List([string]$Path, [switch]$Add) {
    if ($script:Copier.Running -or $script:Busy) { return }
    if (-not (Test-Path -LiteralPath $Path)) { Set-Status "Can't find $Path"; return }
    $script:Settings.LastFolder = Split-Path -Parent $Path
    Add-Recent $Path
    Save-Settings
    $script:PendingAdd = [bool]$Add
    $script:PendingPath = $Path
    Start-Busy -Text "Reading $(Split-Path -Leaf $Path)..." -ArgList @($Path) -Work {
        param($p)
        $r = [FileCopierApp.Engine]::LoadFile($p)
        [pscustomobject]@{ Items = @($r.Items | ForEach-Object { [pscustomobject]@{ Line = $_.Line; Raw = $_.Raw; Source = $_.Source; Dest = $_.Dest; Size = $_.Size; Kind = $_.Kind; Note = $_.Note; Warn = $_.Warn } }); Ignored = $r.Ignored; Encoding = $r.EncodingName }
    } -Done {
        param($r, $err)
        if ($err) { Write-AppLog "Reading $script:PendingPath failed: $($err.Message)"; Show-Ask "That list can't be read" $err.Message @('OK') | Out-Null; return }
        if (-not $script:PendingAdd) { $script:Items.Clear(); $script:ListPath = $script:PendingPath }
        $have = @{}
        foreach ($i in $script:Items) { if ($i.Dest) { $have[$i.Dest.ToLowerInvariant()] = $true } }
        $added = 0; $dupes = 0
        foreach ($o in $r.Items) {
            if ($o.Dest -and $o.Kind -ne 'Problem' -and $have.ContainsKey($o.Dest.ToLowerInvariant())) { $dupes++; continue }
            $script:Items.Add((ConvertTo-Item $o)); $added++
        }
        $ui.ListName.Text = if ($script:ListPath) { $script:ListPath } else { '' }
        $problems = @($r.Items | Where-Object { $_.Kind -eq 'Problem' }).Count
        $msg = "Read $added line$(if ($added -ne 1) { 's' }) from $(Split-Path -Leaf $script:PendingPath)"
        if ($problems) { $msg += ", $problems can't be read (in red)" }
        if ($dupes) { $msg += ", $dupes already in the list" }
        Set-Status "$msg."
        Write-AppLog "$msg ($($r.Encoding))."
        Start-Check
    }
}

function Add-Paths([string[]]$Paths) {
    if ($script:Copier.Running -or $script:Busy -or -not $Paths) { return }
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = "Copy $(if ($Paths.Count -eq 1) { Split-Path -Leaf $Paths[0] } else { "these $($Paths.Count) items" }) to which folder?"
    $dlg.OkButtonLabel = 'Copy here'
    if ($script:Settings.PSObject.Properties['LastDest'] -and $script:Settings.LastDest) { $dlg.SelectedPath = $script:Settings.LastDest }
    if ($dlg.ShowDialog($window) -ne 'OK') { return }
    $dest = $dlg.SelectedPath
    $script:Settings | Add-Member -NotePropertyName LastDest -NotePropertyValue $dest -Force; Save-Settings
    $have = @{}
    foreach ($i in $script:Items) { if ($i.Dest) { $have[$i.Dest.ToLowerInvariant()] = $true } }
    $added = 0
    foreach ($it in [FileCopierApp.Engine]::FromDropped($Paths, $dest)) {
        if ($have.ContainsKey($it.Dest.ToLowerInvariant())) { continue }
        $script:Items.Add($it); $added++
    }
    if ($added -eq 0) { Set-Status "Those are already in the list."; return }
    Set-Status "Added $added file$(if ($added -ne 1) { 's' }) to copy to $dest."
    $script:StartAfterCheck = $true   # normal copy: pick, choose where, and it starts once the check is done
    Start-Check
}

function Start-Check {
    if ($script:Copier.Running -or $script:Busy) { return }
    $todo = @($script:Items | Where-Object { $_.Kind -in 'Waiting', 'Failed', 'Skipped' })
    if ($todo.Count -eq 0) { $script:StartAfterCheck = $false; Update-View; return }
    $plain = @($todo | ForEach-Object { [pscustomobject]@{ Source = $_.Source; Dest = $_.Dest; Kind = $_.Kind; Note = $_.Note } })
    $script:CheckTargets = $todo
    Start-Busy -Text "Checking $($todo.Count) file$(if ($todo.Count -ne 1) { 's' })..." -ArgList @($plain, [int]$ui.ClashBox.SelectedIndex) -Work {
        param($list, $clash)
        $items = New-Object 'System.Collections.Generic.List[FileCopierApp.CopyItem]'
        foreach ($o in $list) { $i = New-Object FileCopierApp.CopyItem; $i.Source = $o.Source; $i.Dest = $o.Dest; $i.Kind = $o.Kind; $i.Note = $o.Note; $items.Add($i) }
        $c = [FileCopierApp.Engine]::Check($items, $clash)
        [pscustomobject]@{ Items = @($items | ForEach-Object { [pscustomobject]@{ Size = $_.Size; Kind = $_.Kind; Note = $_.Note; Warn = $_.Warn } }); Warnings = @($c.Warnings); Bytes = $c.Bytes; Missing = $c.Missing; Same = $c.Same; There = $c.There }
    } -Done {
        param($r, $err)
        if ($err) { Write-AppLog "Checking failed: $($err.Message)"; Set-Status "The check didn't finish: $($err.Message)"; Update-View; return }
        for ($i = 0; $i -lt $script:CheckTargets.Count -and $i -lt $r.Items.Count; $i++) {
            $t = $script:CheckTargets[$i]; $o = $r.Items[$i]
            $t.Size = $o.Size; $t.Kind = $o.Kind; $t.Note = $o.Note; $t.Warn = $o.Warn
        }
        $script:SpaceWarnings = @($r.Warnings)
        $parts = @()
        if ($r.Missing) { $parts += "$($r.Missing) can't be found" }
        if ($r.There) { $parts += "$($r.There) already there" }
        $msg = 'Checked: ' + $(if ($parts) { $parts -join ', ' } else { 'everything is ready to copy' }) + '.'
        Set-Status $msg
        Update-View
        if ($script:StartAfterCheck) { $script:StartAfterCheck = $false; Start-Copy }
    }
}

# ---------------------------------------------------------------------------
#  The list: counts, filter, empty and warning boxes, buttons
# ---------------------------------------------------------------------------
function Get-Counts {
    $c = @{ All = 0; Waiting = 0; Copying = 0; Done = 0; Skipped = 0; Failed = 0; Problem = 0; Bytes = [long]0; Warn = 0 }
    foreach ($i in $script:Items) {
        $c.All++
        $k = if ($i.Kind -eq 'Checking') { 'Copying' } else { $i.Kind }
        $c[$k]++
        if ($i.Kind -in 'Waiting', 'Copying', 'Checking' -and $i.Size -gt 0) { $c.Bytes += $i.Size }
        if ($i.Warn -and $i.Kind -eq 'Waiting') { $c.Warn++ }
    }
    return $c
}

function Update-View {
    $c = Get-Counts
    $ui.ShowAll.Content = "All $($c.All)"
    $ui.ShowWaiting.Content = "Waiting $($c.Waiting + $c.Copying)"
    $ui.ShowDone.Content = "Copied $($c.Done)"
    $ui.ShowSkipped.Content = "Skipped $($c.Skipped)"
    $ui.ShowFailed.Content = "Failed $($c.Failed)"
    $ui.ShowProblem.Content = "Can't read $($c.Problem)"
    $ui.ShowSkipped.Visibility = if ($c.Skipped) { 'Visible' } else { 'Collapsed' }
    $ui.ShowFailed.Visibility = if ($c.Failed) { 'Visible' } else { 'Collapsed' }
    $ui.ShowProblem.Visibility = if ($c.Problem) { 'Visible' } else { 'Collapsed' }

    $ui.EmptyPanel.Visibility = if ($script:Items.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    if ($script:Items.Count -gt 0 -and -not $script:View.IsEmpty) { $ui.EmptyPanel.Visibility = 'Collapsed' }
    elseif ($script:Items.Count -gt 0) {
        $ui.EmptyPanel.Visibility = 'Visible'; $ui.EmptyTitle.Text = 'Nothing to show'; $ui.EmptyText.Text = 'No files match what you picked. Click All, or clear the find box.'
    }
    if ($script:Items.Count -eq 0) { $ui.EmptyTitle.Text = 'No list open yet'; $ui.EmptyText.Text = 'Open a text file of Copy lines, or drag one here. Or use Copy files... / Copy a folder..., or drag files and folders here, to copy them straight away.' }

    $warn = @()
    if ($script:Copier.Running -and $script:Copier.Paused -and $script:Copier.PauseReason) { $warn += $script:Copier.PauseReason }
    $warn += $script:SpaceWarnings
    if ($c.Warn) { $warn += "$($c.Warn) file$(if ($c.Warn -ne 1) { "s can't" } else { " can't" }) be found or reached. They're shown in red; Check again after plugging a drive in." }
    if ($c.Problem) { $warn += "$($c.Problem) line$(if ($c.Problem -ne 1) { 's' }) of the list can't be read and won't be copied. Click Can't read to see why." }
    $ui.WarnText.Text = $warn -join "`n"
    $ui.WarnBox.Visibility = if ($warn) { 'Visible' } else { 'Collapsed' }

    if (-not $script:Copier.Running) {
        $ui.CurrentPanel.Visibility = 'Collapsed'
        $waiting = $c.Waiting
        if ($c.All -eq 0) { $ui.OverallTitle.Text = 'Open a list, or pick files or a folder to copy'; $ui.OverallText.Text = ''; $ui.OverallBar.Value = 0 }
        elseif ($waiting -gt 0) {
            $ui.OverallTitle.Text = "Ready to copy $waiting file$(if ($waiting -ne 1) { 's' })"
            $ui.OverallText.Text = (Format-Size $c.Bytes) + $(if ($c.Done) { "  ·  $($c.Done) already copied" } else { '' })
            if (-not $script:WasRunning) { $ui.OverallBar.Value = 0 }
        } else {
            $ui.OverallTitle.Text = if ($c.Failed) { "Finished, $($c.Failed) failed" } elseif ($c.Done -or $c.Skipped) { 'All done' } else { 'Nothing to copy' }
            $ui.OverallText.Text = "$($c.Done) copied  ·  $($c.Skipped) skipped  ·  $($c.Failed) failed"
        }
    }
    Update-Buttons
}

function Update-Buttons {
    $running = $script:Copier.Running
    $busy = [bool]$script:Busy
    $c = Get-Counts
    $ui.StartBtn.IsEnabled = -not $running -and -not $busy -and $c.Waiting -gt 0
    $ui.PauseBtn.IsEnabled = $running
    $ui.StopBtn.IsEnabled = $running
    $ui.RetryBtn.IsEnabled = -not $running -and -not $busy -and $c.Failed -gt 0
    $ui.RetryBtn.Visibility = if ($c.Failed -gt 0) { 'Visible' } else { 'Collapsed' }
    foreach ($b in 'OpenBtn', 'RecentBtn', 'AddBtn', 'AddFolderBtn', 'CheckBtn', 'ClearBtn', 'ClashBox') { $ui[$b].IsEnabled = -not $running -and -not $busy }
    $ui.CheckBtn.IsEnabled = $ui.CheckBtn.IsEnabled -and $c.All -gt 0
    $ui.ClearBtn.IsEnabled = $ui.ClearBtn.IsEnabled -and $c.All -gt 0
    $ui.SaveBtn.IsEnabled = -not $busy -and $c.All -gt 0
    $ui.RemoveBtn.IsEnabled = -not $running -and -not $busy -and $ui.List.SelectedItems.Count -gt 0
    $paused = $running -and $script:Copier.Paused
    $ui.PauseText.Text = if ($paused) { 'Resume' } else { 'Pause' }
    $ui.PauseIcon.Text = if ($paused) { [string][char]0xE768 } else { [string][char]0xE769 }
}

function Update-Filter {
    $k = $script:ShowKind
    $words = @(([string]$ui.FindBox.Text).ToLowerInvariant() -split '\s+' | Where-Object { $_ })
    if ($k -eq 'All' -and $words.Count -eq 0) { $script:View.Filter = $null }
    else {
        $script:FilterWords = $words
        $script:View.Filter = [Predicate[object]] {
            param($o)
            if ($script:ShowKind -ne 'All') {
                $kind = if ($o.Kind -in 'Copying', 'Checking') { 'Waiting' } else { $o.Kind }
                if ($kind -ne $script:ShowKind) { return $false }
            }
            $s = $o.Search
            foreach ($w in $script:FilterWords) { if (-not $s.Contains($w)) { return $false } }
            return $true
        }
    }
    Update-View
}

# ---------------------------------------------------------------------------
#  Copying
# ---------------------------------------------------------------------------
function Start-Copy {
    if ($script:Copier.Running -or $script:Busy) { return }
    $waiting = @($script:Items | Where-Object { $_.Kind -eq 'Waiting' })
    if ($waiting.Count -eq 0) { return }
    if ($script:SpaceWarnings.Count -gt 0) {
        $a = Show-Ask 'Not enough room' (($script:SpaceWarnings -join "`n`n") + "`n`nCopy anyway? File Copier pauses if a drive fills up.") @('Copy anyway', 'Cancel')
        if ($a -ne 'Copy anyway') { return }
    }
    $cp = $script:Copier
    $cp.Clash = [int]$ui.ClashBox.SelectedIndex
    $cp.Retries = [int]$script:Settings.Retries
    $cp.WaitSeconds = [int]$script:Settings.WaitSeconds
    $cp.CompareContents = [bool]$script:Settings.CompareContents
    $cp.KeepAwake = [bool]$script:Settings.KeepAwake
    $cp.NoCacheForBig = [bool]$script:Settings.NoCacheForBig
    $cp.DrivesAtOnce = [bool]$script:Settings.DrivesAtOnce
    if ($env:FILE_COPIER_TEST_SLOW) { $cp.TestDelayMs = [int]$env:FILE_COPIER_TEST_SLOW }   # tests only
    $script:SpaceWarnings = @()
    $script:Samples.Clear()
    $cp.Start([FileCopierApp.CopyItem[]]$script:Items)
    $script:WasRunning = $true
    New-LanePanels
    $ui.CurrentPanel.Visibility = 'Visible'
    Save-Unfinished -Force
    $window.TaskbarItemInfo.ProgressState = 'Normal'
    Write-AppLog "Started copying $($waiting.Count) files$(if ($script:ListPath) { " from $script:ListPath" })$(if ($cp.Lanes.Count -gt 1) { " to $($cp.Lanes.Count) drives at once" })."
    Set-Status 'Copying...'
    Update-View
}

# One name + bar per lane (drive). Made at Start, filled in by Update-Progress.
function New-LanePanels {
    $ui.CurrentPanel.Children.Clear()
    $script:LaneUi = @()
    $lanes = @($script:Copier.Lanes)
    foreach ($l in $lanes) {
        $g = New-Object Windows.Controls.Grid
        $g.Margin = '0,10,0,0'
        foreach ($h in 'Auto', 'Auto') { $rd = New-Object Windows.Controls.RowDefinition; $rd.Height = $h; $g.RowDefinitions.Add($rd) }
        $c1 = New-Object Windows.Controls.ColumnDefinition; $c1.Width = '*'; $g.ColumnDefinitions.Add($c1)
        $c2 = New-Object Windows.Controls.ColumnDefinition; $c2.Width = 'Auto'; $g.ColumnDefinitions.Add($c2)
        $name = New-Object Windows.Controls.TextBlock; $name.FontWeight = 'SemiBold'; $name.TextTrimming = 'CharacterEllipsis'
        $text = New-Object Windows.Controls.TextBlock; $text.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString($script:Palette['Soft']); $text.Margin = '14,0,0,0'
        [Windows.Controls.Grid]::SetColumn($text, 1)
        $bar = New-Object Windows.Controls.ProgressBar; $bar.Height = 6; $bar.Margin = '0,8,0,0'; $bar.Maximum = 1000
        [Windows.Controls.Grid]::SetRow($bar, 1); [Windows.Controls.Grid]::SetColumnSpan($bar, 2)
        foreach ($x in $name, $text, $bar) { [void]$g.Children.Add($x) }
        [void]$ui.CurrentPanel.Children.Add($g)
        $script:LaneUi += [pscustomobject]@{ Lane = $l; Name = $name; Text = $text; Bar = $bar; Panel = $g; Prefix = $(if ($lanes.Count -gt 1 -and $l.Drive) { "To $($l.Drive)   " } else { '' }) }
    }
}

# The unfinished run, saved while copying so it can be carried on after a restart or crash.
function Save-Unfinished([switch]$Force) {
    if (-not $Force -and ([DateTime]::Now - $script:LastUnfinishedSave).TotalSeconds -lt 3) { return }
    $script:LastUnfinishedSave = [DateTime]::Now
    $left = @($script:Items | Where-Object { $_.Source -and $_.Dest -and $_.Kind -in 'Waiting', 'Copying', 'Checking', 'Failed' } |
        ForEach-Object { [pscustomobject]@{ Source = $_.Source; Dest = $_.Dest; Size = $_.Size } })
    try {
        if ($left.Count -eq 0) { Remove-Unfinished; return }
        [pscustomobject]@{ Saved = [DateTime]::Now.ToString('s'); List = [string]$script:ListPath; Items = $left } |
            ConvertTo-Json -Depth 4 -Compress | Set-Content -LiteralPath $script:UnfinishedPath -Encoding UTF8
    } catch { Write-AppLog "unfinished.json couldn't be saved: $($_.Exception.Message)" }
}
function Remove-Unfinished { if (Test-Path -LiteralPath $script:UnfinishedPath) { Remove-Item -LiteralPath $script:UnfinishedPath -Force -ErrorAction SilentlyContinue } }
$script:LastUnfinishedSave = [DateTime]::MinValue

function Resume-Unfinished {
    <# At start: if the last run didn't finish (PC restarted, app closed part-way), offer to carry on. #>
    if (-not (Test-Path -LiteralPath $script:UnfinishedPath)) { return }
    try { $u = Get-Content -LiteralPath $script:UnfinishedPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Write-AppLog "unfinished.json couldn't be read: $($_.Exception.Message)"; Remove-Unfinished; return }
    $items = @($u.Items | Where-Object { $_.Source -and $_.Dest })
    if ($items.Count -eq 0) { Remove-Unfinished; return }
    $bytes = [long]0; foreach ($i in $items) { if ([long]$i.Size -gt 0) { $bytes += [long]$i.Size } }
    $when = try { ([DateTime]$u.Saved).ToString('d MMM \a\t HH:mm') } catch { 'last time' }   # an odd saved date just reads 'last time'
    $from = if ($u.List) { " from $(Split-Path -Leaf $u.List)" } else { '' }
    $a = Show-Ask 'Carry on copying?' "The copying$from stopped part-way ($when). $($items.Count) file$(if ($items.Count -ne 1) { 's' }) ($(Format-Size $bytes)) weren't copied yet.`n`nFiles that were already copied are skipped, and a file that was part-way is copied again from the start." @('Carry on copying', 'Show them in the list', 'Forget it')
    if ($a -ne 'Carry on copying' -and $a -ne 'Show them in the list') { Remove-Unfinished; Set-Status 'Forgot the unfinished copying.'; return }
    $script:Items.Clear()
    foreach ($i in $items) {
        $it = New-Object FileCopierApp.CopyItem
        $it.Source = $i.Source; $it.Dest = $i.Dest; $it.Size = [long]$i.Size; $it.Kind = 'Waiting'
        $it.Raw = "Copy `"$($i.Source)`" `"$($i.Dest)`""
        $script:Items.Add($it)
    }
    $script:ListPath = [string]$u.List
    $ui.ListName.Text = $script:ListPath
    Set-Status "Back to the $($items.Count) file$(if ($items.Count -ne 1) { 's' }) not copied yet."
    $script:StartAfterCheck = ($a -eq 'Carry on copying')
    Start-Check
}

function Switch-Pause {
    $cp = $script:Copier
    if (-not $cp.Running) { return }
    if ($cp.Paused) { $cp.PauseReason = ''; $cp.Paused = $false; Set-Status 'Copying...' }
    else { $cp.Paused = $true; Set-Status 'Paused. Press Resume to carry on from the same spot.' }
    Update-View
}

function Stop-Copy {
    $cp = $script:Copier
    if (-not $cp.Running) { return }
    $cp.Cancel = $true
    Set-Status 'Stopping...'
}

function Update-Progress {
    $cp = $script:Copier
    $total = [Math]::Max([long]1, $cp.TotalBytes)
    $done = [Math]::Min($cp.DoneBytes, $total)
    $ui.OverallBar.Value = 1000.0 * $done / $total
    $now = [DateTime]::Now
    $script:Samples.Add([pscustomobject]@{ T = $now; B = $cp.Transferred })
    while ($script:Samples.Count -gt 2 -and ($now - $script:Samples[0].T).TotalSeconds -gt 8) { $script:Samples.RemoveAt(0) }
    $speed = 0
    if ($script:Samples.Count -ge 2) {
        $a = $script:Samples[0]; $span = ($now - $a.T).TotalSeconds
        if ($span -gt 0.5) { $speed = ($cp.Transferred - $a.B) / $span }
    }
    $c = Get-Counts
    $active = @($cp.Lanes | Where-Object { $_.Item }).Count
    $number = [Math]::Max(1, $c.Done + $c.Skipped + $c.Failed + $active)
    $all = $c.Done + $c.Skipped + $c.Failed + $c.Waiting + $c.Copying
    $ui.OverallTitle.Text = if ($cp.Paused) { "Paused at file $number of $all" } elseif ($active -gt 1) { "Copying files $($number - $active + 1)-$number of $all, to $active drives at once" } else { "Copying file $number of $all" }
    $line = "$(Format-Size $done) of $(Format-Size $cp.TotalBytes)"
    if ($cp.Paused) { $line += '  ·  paused' }
    elseif ($speed -gt 0) {
        $line += "  ·  $(Format-Size ([long]$speed))/s"
        $left = ($cp.TotalBytes - $done) / $speed
        if ($left -gt 0 -and $left -lt 360000) { $line += "  ·  about $(Format-Span ([TimeSpan]::FromSeconds($left))) left" }
    }
    if ($c.Failed) { $line += "  ·  $($c.Failed) failed" }
    $ui.OverallText.Text = $line
    foreach ($lu in $script:LaneUi) {
        $it = $lu.Lane.Item
        if (-not $it) { continue }   # between files, or this drive's files are all done
        $ldone = [long]$lu.Lane.Done
        $size = [Math]::Max([long]1, [long]$lu.Lane.Size)
        $lu.Name.Text = $lu.Prefix + $it.Name
        if ($it.Kind -eq 'Checking') {
            $lu.Bar.Value = 10 * $it.Percent
            $lu.Text.Text = 'Checking the copy  ·  {0:0}%' -f $it.Percent
        } else {
            $lu.Bar.Value = 1000.0 * [Math]::Min($ldone, $size) / $size
            $lu.Text.Text = "$(Format-Size $ldone) of $(Format-Size $size)  ·  {0:0}%" -f (100.0 * [Math]::Min($ldone, $size) / $size)
        }
    }
    $window.TaskbarItemInfo.ProgressValue = $done / $total
    $window.TaskbarItemInfo.ProgressState = if ($cp.Paused) { 'Paused' } elseif ($c.Failed) { 'Error' } else { 'Normal' }
    $window.Title = "{0:0}% - $script:AppName v$script:AppVersion" -f (100.0 * $done / $total)
}

function Complete-Copy {
    <# The run has ended: the summary, with Retry failed. #>
    $cp = $script:Copier
    $script:WasRunning = $false
    $window.Title = "$script:AppName v$script:AppVersion"
    $window.TaskbarItemInfo.ProgressState = if ($cp.Failed) { 'Error' } else { 'None' }
    $took = Format-Span ($cp.Finished - $cp.Started)
    $c = Get-Counts
    if (-not $cp.Stopped) { $ui.OverallBar.Value = 1000 }
    $ui.CurrentPanel.Visibility = 'Collapsed'
    $lines = @()
    $lines += "Copied: $($cp.Copied) file$(if ($cp.Copied -ne 1) { 's' }) ($(Format-Size $cp.CopiedBytes)) in $took."
    if ($cp.Skipped) { $lines += "Skipped: $($cp.Skipped) (already there)." }
    if ($cp.Failed) { $lines += "Failed: $($cp.Failed). Each one says why in the list." }
    if ($cp.Stopped -and $c.Waiting) { $lines += "Not copied yet: $($c.Waiting) (you pressed Stop)." }
    Write-AppLog (($lines -join ' ') -replace '\s+', ' ')
    Set-Status ($lines -join '  ')
    Remove-Unfinished   # it finished (or you pressed Stop): nothing to carry on next time
    Update-View
    $after = [string]$ui.DoneBox.SelectedItem
    if (-not $cp.Stopped -and $after -and $after -ne 'Do nothing') { if (Invoke-WhenDone $after ($lines -join "`n")) { return } }
    $title = if ($cp.Stopped) { 'Stopped' } elseif ($cp.Failed) { "Finished, but $($cp.Failed) failed" } else { 'All done' }
    $buttons = if ($cp.Failed) { @('Retry failed', 'Show failed', 'Close') } else { @('Close') }
    $a = Show-Ask $title ($lines -join "`n") $buttons
    if ($window.TaskbarItemInfo.ProgressState -eq 'Error' -and -not $cp.Failed) { $window.TaskbarItemInfo.ProgressState = 'None' }
    switch ($a) {
        'Retry failed' { Start-Retry }
        'Show failed' { $ui.ShowFailed.IsChecked = $true }
    }
}

# "When done": a sound, or sleep / shut down after a 60 second countdown you can cancel.
function Invoke-WhenDone([string]$What, [string]$Summary) {
    $test = [bool]$env:FILE_COPIER_TEST_NOPOWER   # tests only: say what would happen, don't do it
    switch ($What) {
        'Play a sound' {
            try { $snd = Join-Path $env:WINDIR 'Media\Windows Notify System Generic.wav'; if (Test-Path -LiteralPath $snd) { (New-Object Media.SoundPlayer $snd).Play() } else { [Media.SystemSounds]::Asterisk.Play() } } catch { Write-AppLog "The sound couldn't be played: $($_.Exception.Message)" }
            return $false
        }
        { $_ -in 'Sleep the PC', 'Shut down the PC' } {
            $verb = if ($What -eq 'Sleep the PC') { 'go to sleep' } else { 'shut down' }
            $btn = if ($What -eq 'Sleep the PC') { 'Sleep now' } else { 'Shut down now' }
            $secs = if ($env:FILE_COPIER_TEST_COUNTDOWN) { [int]$env:FILE_COPIER_TEST_COUNTDOWN } else { 60 }
            $a = Show-Ask "Copying finished. The PC will $verb." $Summary @($btn, 'Cancel') -Countdown $secs
            if ($a -ne $btn) { Set-Status "Cancelled: the PC won't $verb."; return $true }
            Write-AppLog "When done: $What"
            if ($test) { Set-Status "TEST: would $verb now."; return $true }
            if ($What -eq 'Sleep the PC') {
                Add-Type -AssemblyName System.Windows.Forms
                [void][Windows.Forms.Application]::SetSuspendState([Windows.Forms.PowerState]::Suspend, $false, $false)
            } else {
                Save-Settings
                Start-Process shutdown.exe -ArgumentList '/s', '/t', '0' -WindowStyle Hidden
            }
            return $true
        }
    }
    return $false
}

function Start-Retry {
    if ($script:Copier.Running -or $script:Busy) { return }
    foreach ($i in @($script:Items | Where-Object { $_.Kind -eq 'Failed' })) { $i.Reset() }
    $window.TaskbarItemInfo.ProgressState = 'None'
    Start-Copy
}

# A timer looks at the copier and any background read four times a second.
$script:Timer = New-Object Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:Timer.Add_Tick({
    try {
        Test-Busy
        $cp = $script:Copier
        if ($cp.Running) { Update-Progress }
        if ($cp.Changes -ne $script:LastChanges) {
            $script:LastChanges = $cp.Changes
            if ($script:View.Filter) { $script:View.Refresh() }
            Update-View
            if ($cp.Running) { Save-Unfinished }
        }
        if ($script:WasRunning -and -not $cp.Running) { Complete-Copy }
        if ($cp.Running) {
            $paused = $cp.Paused
            if ($paused -ne $script:ShownPaused) { $script:ShownPaused = $paused; Update-View }
        }
    } catch { Write-AppLog "Timer: $($_.Exception.Message)" }
})

# ---------------------------------------------------------------------------
#  Buttons and keys
# ---------------------------------------------------------------------------
function Select-ListFile {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Open a list of Copy lines'
    $dlg.Filter = 'Copy lists (*.txt;*.bat;*.cmd)|*.txt;*.bat;*.cmd|All files (*.*)|*.*'
    if ($script:Settings.LastFolder -and (Test-Path -LiteralPath $script:Settings.LastFolder)) { $dlg.InitialDirectory = $script:Settings.LastFolder }
    if ($dlg.ShowDialog($window)) { return $dlg.FileName }
    return $null
}

function Open-ListAsk([string]$Path) {
    $add = $false
    $pending = @($script:Items | Where-Object { $_.Kind -eq 'Waiting' -or $_.Kind -eq 'Failed' }).Count
    if ($script:Items.Count -gt 0) {
        $a = Show-Ask "Open $(Split-Path -Leaf $Path)" $(if ($pending) { "The list has $pending file$(if ($pending -ne 1) { 's' }) not copied yet." } else { '' }) @('Replace the list', 'Add to the list', 'Cancel')
        if ($a -eq 'Add to the list') { $add = $true } elseif ($a -ne 'Replace the list') { return }
    }
    Open-List $Path -Add:$add
}

$ui.OpenBtn.Add_Click({ Invoke-Safely { $p = Select-ListFile; if ($p) { Open-ListAsk $p } } })
$ui.AddBtn.Add_Click({ Invoke-Safely {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Pick the files to copy'; $dlg.Multiselect = $true; $dlg.Filter = 'All files (*.*)|*.*'
    if ($dlg.ShowDialog($window)) { Add-Paths $dlg.FileNames }
} })
$ui.RecentBtn.Add_Click({ Invoke-Safely { Show-RecentMenu } })
foreach ($n in 'Do nothing', 'Play a sound', 'Sleep the PC', 'Shut down the PC') { [void]$ui.DoneBox.Items.Add($n) }
$ui.DoneBox.SelectedIndex = 0   # never remembered: Shut down is picked fresh each time
$ui.AddFolderBtn.Add_Click({ Invoke-Safely {
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Pick the folder to copy'
    $dlg.OkButtonLabel = 'Copy this folder'
    if ($script:Settings.PSObject.Properties['LastSource'] -and $script:Settings.LastSource) { $dlg.SelectedPath = $script:Settings.LastSource }
    if ($dlg.ShowDialog($window) -ne 'OK') { return }
    $script:Settings | Add-Member -NotePropertyName LastSource -NotePropertyValue $dlg.SelectedPath -Force
    Add-Paths @($dlg.SelectedPath)
} })
$ui.SaveBtn.Add_Click({ Invoke-Safely { Save-List } })
$ui.CheckBtn.Add_Click({ Invoke-Safely { Start-Check } })
$ui.RemoveBtn.Add_Click({ Invoke-Safely { Remove-Picked } })
$ui.ClearBtn.Add_Click({ Invoke-Safely {
    $pending = @($script:Items | Where-Object { $_.Kind -eq 'Waiting' -or $_.Kind -eq 'Failed' }).Count
    if ($pending) {
        if ((Show-Ask 'Clear the list?' "$pending file$(if ($pending -ne 1) { 's are' } else { ' is' }) not copied yet. Nothing is deleted from your drives." @('Clear', 'Cancel')) -ne 'Clear') { return }
    }
    $script:Items.Clear(); $script:SpaceWarnings = @(); $script:ListPath = ''; $ui.ListName.Text = ''
    $window.TaskbarItemInfo.ProgressState = 'None'
    Set-Status 'The list is empty.'
    Update-View
} })
$ui.StartBtn.Add_Click({ Invoke-Safely { Start-Copy } })
$ui.PauseBtn.Add_Click({ Invoke-Safely { Switch-Pause } })
$ui.StopBtn.Add_Click({ Invoke-Safely { Stop-Copy } })
$ui.RetryBtn.Add_Click({ Invoke-Safely { Start-Retry } })
$ui.HelpBtn.Add_Click({ Invoke-Safely { Show-Help } })
$ui.AboutBtn.Add_Click({ Invoke-Safely { Show-About } })
$ui.SettingsBtn.Add_Click({ Invoke-Safely { Show-Settings } })
$ui.ClashBox.Add_SelectionChanged({ Invoke-Safely {
    $script:Settings.Clash = [int]$ui.ClashBox.SelectedIndex; Save-Settings
    if ($window.IsLoaded -and $script:Items.Count -gt 0) { Start-Check }
} })
$ui.List.Add_SelectionChanged({ Invoke-Safely { Update-Buttons } })
$ui.FindBox.Add_TextChanged({ Invoke-Safely { $ui.FindHint.Visibility = if ($ui.FindBox.Text) { 'Collapsed' } else { 'Visible' }; Update-Filter } })
$ui.FindClear.Add_Click({ Invoke-Safely { $ui.FindBox.Clear(); $ui.FindBox.Focus() | Out-Null } })
foreach ($rb in 'ShowAll', 'ShowWaiting', 'ShowDone', 'ShowSkipped', 'ShowFailed', 'ShowProblem') {
    $ui[$rb].Add_Checked({ Invoke-Safely { $script:ShowKind = [string]$this.Tag; Update-Filter } })
}

function Get-Picked { return @($ui.List.SelectedItems | ForEach-Object { $_ }) }

function Remove-Picked {
    if ($script:Copier.Running -or $script:Busy) { return }
    $p = Get-Picked
    if (-not $p) { return }
    foreach ($i in $p) { [void]$script:Items.Remove($i) }
    Set-Status "Took $($p.Count) line$(if ($p.Count -ne 1) { 's' }) out of the list. Nothing was deleted from your drives."
    Update-View
}

function Save-List {
    if ($script:Items.Count -eq 0) { return }
    $items = @($script:Items)
    $left = @($script:Items | Where-Object { $_.Kind -in 'Waiting', 'Failed', 'Copying', 'Checking' })
    if ($left.Count -gt 0 -and $left.Count -lt $items.Count) {
        $a = Show-Ask 'Save which lines?' "$($left.Count) of the $($items.Count) files aren't copied yet." @('Only the ones not copied', 'The whole list', 'Cancel')
        if ($a -eq 'Only the ones not copied') { $items = $left } elseif ($a -ne 'The whole list') { return }
    }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = 'Save the list'
    $dlg.Filter = 'Text file (*.txt)|*.txt|Batch file (*.bat)|*.bat'
    $dlg.FileName = if ($script:ListPath) { [IO.Path]::GetFileNameWithoutExtension($script:ListPath) + $(if ($items.Count -lt $script:Items.Count) { ' (not copied yet)' } else { '' }) } else { 'Copy list' }
    if ($script:Settings.LastFolder -and (Test-Path -LiteralPath $script:Settings.LastFolder)) { $dlg.InitialDirectory = $script:Settings.LastFolder }
    if (-not $dlg.ShowDialog($window)) { return }
    $text = [FileCopierApp.Engine]::ToLines([FileCopierApp.CopyItem[]]$items)
    # A .bat is run by cmd: tell it the file is UTF-8 so names with accents copy right.
    if ($dlg.FileName -like '*.bat') { $text = "@echo off`r`nchcp 65001 >nul`r`n" + $text }
    [IO.File]::WriteAllText($dlg.FileName, $text, (New-Object Text.UTF8Encoding($false)))
    Set-Status "Saved $($items.Count) line$(if ($items.Count -ne 1) { 's' }) to $($dlg.FileName)."
}

function Open-Folder([string]$Path) {
    if (-not $Path) { return }
    if (Test-Path -LiteralPath $Path) { Start-Process explorer.exe -ArgumentList "/select,`"$Path`""; return }
    $d = Split-Path -Parent $Path
    while ($d -and -not (Test-Path -LiteralPath $d)) { $d = Split-Path -Parent $d }
    if ($d) { Start-Process explorer.exe -ArgumentList "`"$d`"" } else { Set-Status "Can't find the folder for $Path" }
}
$ui.MenuOpenSource.Add_Click({ Invoke-Safely { $p = Get-Picked; if ($p) { Open-Folder $p[0].Source } } })
$ui.MenuOpenDest.Add_Click({ Invoke-Safely { $p = Get-Picked; if ($p) { Open-Folder $p[0].Dest } } })
$ui.MenuCopyLine.Add_Click({ Invoke-Safely {
    $p = Get-Picked
    if ($p) { [Windows.Clipboard]::SetText((($p | ForEach-Object { if ($_.Source) { "Copy `"$($_.Source)`" `"$($_.Dest)`"" } else { $_.Raw } }) -join "`r`n")); Set-Status 'Copied the line to the clipboard.' }
} })
$ui.MenuRemove.Add_Click({ Invoke-Safely { Remove-Picked } })
$ui.List.Add_ContextMenuOpening({ Invoke-Safely {
    $p = Get-Picked
    $ui.MenuOpenSource.IsEnabled = $p.Count -gt 0 -and [bool]$p[0].Source
    $ui.MenuOpenDest.IsEnabled = $p.Count -gt 0 -and [bool]$p[0].Dest
    $ui.MenuCopyLine.IsEnabled = $p.Count -gt 0
    $ui.MenuRemove.IsEnabled = $p.Count -gt 0 -and -not $script:Copier.Running
} })

# Drag and drop: a .txt / .bat / .cmd opens as a list; other files and folders are added to copy.
$window.Add_DragOver({
    param($s, $e) Invoke-Safely {
    $e.Effects = if ($e.Data.GetDataPresent([Windows.DataFormats]::FileDrop) -and -not $script:Copier.Running -and -not $script:Busy) { 'Copy' } else { 'None' }
    $e.Handled = $true
} })
$window.Add_Drop({
    param($s, $e) Invoke-Safely {
    if (-not $e.Data.GetDataPresent([Windows.DataFormats]::FileDrop)) { return }
    $paths = [string[]]$e.Data.GetData([Windows.DataFormats]::FileDrop)
    $lists = @($paths | Where-Object { (Test-Path -LiteralPath $_ -PathType Leaf) -and ([IO.Path]::GetExtension($_) -in '.txt', '.bat', '.cmd') })
    $window.Activate() | Out-Null
    if ($lists.Count -eq 1 -and $paths.Count -eq 1) { Open-ListAsk $lists[0]; return }
    Add-Paths $paths
} })

$window.Add_PreviewKeyDown({
    param($s, $e) Invoke-Safely {
    $ctrl = [Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Control
    $inBox = $e.OriginalSource -is [Windows.Controls.TextBox]
    switch ($e.Key) {
        'F1' { Show-Help; $e.Handled = $true }
        'F5' { if ($ui.StartBtn.IsEnabled) { Start-Copy }; $e.Handled = $true }
        'O' { if ($ctrl -and $ui.OpenBtn.IsEnabled) { $p = Select-ListFile; if ($p) { Open-ListAsk $p }; $e.Handled = $true } }
        'S' { if ($ctrl -and $ui.SaveBtn.IsEnabled) { Save-List; $e.Handled = $true } }
        'F' { if ($ctrl) { $ui.FindBox.Focus() | Out-Null; $ui.FindBox.SelectAll(); $e.Handled = $true } }
        'Space' { if (-not $inBox -and $script:Copier.Running) { Switch-Pause; $e.Handled = $true } }
        'Delete' { if (-not $inBox -and $ui.RemoveBtn.IsEnabled) { Remove-Picked; $e.Handled = $true } }
        'Escape' { if ($inBox -and $ui.FindBox.Text) { $ui.FindBox.Clear(); $e.Handled = $true } }
    }
} })

$window.Add_Closing({
    param($s, $e) Invoke-Safely {
    if ($script:Copier.Running) {
        $a = Show-Ask 'Stop copying and close?' 'The file being copied now is thrown away (the original is never touched). Next time File Copier starts, it offers to carry on from here.' @('Stop and close', 'Keep copying')
        if ($a -ne 'Stop and close') { $e.Cancel = $true; return }
        $script:Copier.Cancel = $true
        [void]$script:Copier.Wait(8000)
        $script:WasRunning = $false
        Save-Unfinished -Force   # keep what's left, to carry on next time
    }
    if ($window.WindowState -eq 'Normal') { $script:Settings.Width = [int]$window.ActualWidth; $script:Settings.Height = [int]$window.ActualHeight }
    Save-Settings
    $script:Timer.Stop()
} })

$window.Add_Loaded({ Invoke-Safely {
    $script:Timer.Start()
    Update-View
    Set-Status 'Open a list of Copy lines (Ctrl+O), use Copy files... or Copy a folder..., or drag files onto the window.'
    if ($env:FILE_COPIER_TEST_SCRIPT -and (Test-Path -LiteralPath $env:FILE_COPIER_TEST_SCRIPT)) { . $env:FILE_COPIER_TEST_SCRIPT }
    if ($script:StartList) { Open-List $script:StartList } else { Resume-Unfinished }
} })

try {
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    Write-AppLog "Error: $($_.Exception.Message)"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
