<#
.SYNOPSIS
    Draws File Copier's icon: two pale sheets with a graphite arrow (a file being copied) and a sparkle on a solid
    graphite rounded tile.

.DESCRIPTION
    Writes assets\File-Copier.ico (16, 20, 24, 32, 40, 48, 64 and 256 pixels, each drawn at its own size so the
    small ones stay sharp) and assets\File-Copier.png (256 pixels). The tile fills the whole square, so the
    taskbar icon is solid and full size.

.EXAMPLE
    .\tools\Make-Icon.ps1

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param([string]$OutDir)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $OutDir) { $OutDir = Join-Path $root 'assets' }
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
Add-Type -AssemblyName System.Drawing

$Burgundy = [Drawing.ColorTranslator]::FromHtml('#3A3F47')   # the graphite tile (name kept from the drawing code)
$Gold = [Drawing.ColorTranslator]::FromHtml('#E4E8EE')       # the pale steel sheets

function New-RoundRect([single]$X, [single]$Y, [single]$W, [single]$H, [single]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function ConvertTo-PointArray([double[][]]$Pairs, [single]$s) {
    return , [Drawing.PointF[]]@($Pairs | ForEach-Object { New-Object Drawing.PointF ([single]($_[0] * $s)), ([single]($_[1] * $s)) })
}

function Add-Sparkle($g, [single]$Cx, [single]$Cy, [single]$R, $Brush) {
    # A four-pointed star, like the sparkles on other Home tool icons.
    $k = $R * 0.28
    $pts = @(@($Cx, ($Cy - $R)), @(($Cx + $k), ($Cy - $k)), @(($Cx + $R), $Cy), @(($Cx + $k), ($Cy + $k)), @($Cx, ($Cy + $R)), @(($Cx - $k), ($Cy + $k)), @(($Cx - $R), $Cy), @(($Cx - $k), ($Cy - $k))) |
        ForEach-Object { New-Object Drawing.PointF ([single]$_[0]), ([single]$_[1]) }
    $g.FillPolygon($Brush, [Drawing.PointF[]]$pts)
}

function Add-Page($g, [single]$X, [single]$Y, [single]$W, [single]$H, $Brush) {
    # A sheet of paper with its top right corner folded over.
    $f = $W * 0.30; $r = $W * 0.08
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $p.AddLine(($X + $r), $Y, ($X + $W - $f), $Y)
    $p.AddLine(($X + $W - $f), $Y, ($X + $W), ($Y + $f))
    $p.AddLine(($X + $W), ($Y + $f), ($X + $W), ($Y + $H - $r))
    $p.AddArc(($X + $W - 2 * $r), ($Y + $H - 2 * $r), (2 * $r), (2 * $r), 0, 90)
    $p.AddArc($X, ($Y + $H - 2 * $r), (2 * $r), (2 * $r), 90, 90)
    $p.AddArc($X, $Y, (2 * $r), (2 * $r), 180, 90)
    $p.CloseFigure()
    $g.FillPath($Brush, $p)
}

function Add-Symbol($g, [single]$s, [int]$Size) {
    # Two gold sheets, the back one paler, with a burgundy arrow on the front one: a file being copied.
    $goldB = New-Object Drawing.SolidBrush $Gold
    $paleB = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(150, $Gold))
    $tileB = New-Object Drawing.SolidBrush $Burgundy
    $w = $s * 0.42; $h = $s * 0.54
    Add-Page $g ($s * 0.17) ($s * 0.14) $w $h $paleB
    $fx = $s * 0.38; $fy = $s * 0.30
    # a burgundy edge round the front sheet so it stands off the back one
    $e = [Math]::Max(1.0, $s * 0.03)
    Add-Page $g ($fx - $e) ($fy - $e) ($w + 2 * $e) ($h + 2 * $e) $tileB
    Add-Page $g $fx $fy $w $h $goldB
    # the arrow
    $cx = $fx + $w * 0.48; $cy = $fy + $h * 0.58; $al = $w * 0.62; $th = [Math]::Max(1.6, $s * 0.07); $hw = $th * 1.9; $hl = $al * 0.42
    $pts = @(
        @(($cx - $al / 2), ($cy - $th / 2)), @(($cx + $al / 2 - $hl), ($cy - $th / 2)), @(($cx + $al / 2 - $hl), ($cy - $hw / 2)),
        @(($cx + $al / 2), $cy), @(($cx + $al / 2 - $hl), ($cy + $hw / 2)), @(($cx + $al / 2 - $hl), ($cy + $th / 2)), @(($cx - $al / 2), ($cy + $th / 2))
    ) | ForEach-Object { New-Object Drawing.PointF ([single]$_[0]), ([single]$_[1]) }
    $g.FillPolygon($tileB, [Drawing.PointF[]]$pts)
    if ($Size -ge 32) { Add-Sparkle $g ($s * 0.82) ($s * 0.17) ($s * 0.08) $goldB }
    $goldB.Dispose(); $paleB.Dispose(); $tileB.Dispose()
}
function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $s = [single]$Size
    # The tile: the whole square, solid burgundy, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($Size -le 24) { $s * 0.16 } else { $s * 0.2 }
    $tile = New-Object Drawing.SolidBrush $Burgundy
    $g.FillPath($tile, (New-RoundRect 0 0 $s $s $r)); $tile.Dispose()
    Add-Symbol $g $s $Size
    $g.Dispose()
    return $bmp
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$images = foreach ($sz in $sizes) {
    $img = New-IconImage $sz
    $ms = New-Object IO.MemoryStream
    if ($sz -le 64) {
        # Small sizes as plain 32-bit DIBs (what the taskbar reads best), the big one as PNG.
        $bw = New-Object IO.BinaryWriter $ms
        $bw.Write([uint32]40); $bw.Write([int32]$sz); $bw.Write([int32]($sz * 2)); $bw.Write([uint16]1); $bw.Write([uint16]32)
        $bw.Write([uint32]0); $bw.Write([uint32]0); $bw.Write([int32]0); $bw.Write([int32]0); $bw.Write([uint32]0); $bw.Write([uint32]0)
        for ($y = $sz - 1; $y -ge 0; $y--) { for ($x = 0; $x -lt $sz; $x++) { $c = $img.GetPixel($x, $y); $bw.Write([byte]$c.B); $bw.Write([byte]$c.G); $bw.Write([byte]$c.R); $bw.Write([byte]$c.A) } }
        $maskRow = [int]([Math]::Ceiling($sz / 32.0) * 4)
        $bw.Write((New-Object byte[] ($maskRow * $sz)))
        $bw.Flush()
    } else {
        $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
        $img.Save((Join-Path $OutDir 'File-Copier.png'), [Drawing.Imaging.ImageFormat]::Png)
    }
    $img.Dispose()
    , $ms.ToArray()
}
$out = New-Object IO.MemoryStream
$w = New-Object IO.BinaryWriter $out
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $sz = $sizes[$i]; $len = $images[$i].Length
    $w.Write([byte]($sz % 256)); $w.Write([byte]($sz % 256)); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$len); $w.Write([uint32]$offset)
    $offset += $len
}
foreach ($b in $images) { $w.Write($b) }
$w.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir 'File-Copier.ico'), $out.ToArray())
Write-Output "File-Copier.ico ($($sizes -join ', ') px) and File-Copier.png in $OutDir"
