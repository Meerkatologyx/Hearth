# Regenerates the Hearth app icon (1024x1024, opaque).
# Run from the repo root on Windows:  powershell -File tools/generate-icon.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName System.Drawing

$size = 1024
$bmp = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$rect = New-Object System.Drawing.Rectangle 0, 0, $size, $size

# Deep background gradient
$bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, ([System.Drawing.Color]::FromArgb(18, 22, 58)), ([System.Drawing.Color]::FromArgb(14, 92, 110)), 60.0
$g.FillRectangle($bg, $rect)

function Add-Glow([int]$x, [int]$y, [int]$d, $color, [int]$alpha) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $p.AddEllipse($x, $y, $d, $d)
    $b = New-Object System.Drawing.Drawing2D.PathGradientBrush $p
    $b.CenterColor = [System.Drawing.Color]::FromArgb($alpha, $color)
    $b.SurroundColors = @([System.Drawing.Color]::FromArgb(0, $color))
    $g.FillPath($b, $p)
}
Add-Glow -120 -80 760 ([System.Drawing.Color]::FromArgb(140, 70, 230)) 200
Add-Glow 420 380 820 ([System.Drawing.Color]::FromArgb(20, 200, 190)) 190
Add-Glow 300 420 420 ([System.Drawing.Color]::FromArgb(255, 170, 60)) 150

# Glass house: roof + body as one rounded path
$path = New-Object System.Drawing.Drawing2D.GraphicsPath
$path.StartFigure()
$path.AddLine(512, 210, 800, 455)
$path.AddLine(800, 455, 800, 780)
$path.AddArc(720, 760, 80, 80, 0, 90)
$path.AddLine(760, 840, 264, 840)
$path.AddArc(224, 760, 80, 80, 90, 90)
$path.AddLine(224, 780, 224, 455)
$path.CloseFigure()

# Shadow
$m = New-Object System.Drawing.Drawing2D.Matrix
$m.Translate(0, 26)
$shadow = $path.Clone()
$shadow.Transform($m)
$g.FillPath((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(70, 0, 0, 20))), $shadow)

# Frosted fill
$glassBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush (New-Object System.Drawing.Rectangle 200, 200, 640, 660), ([System.Drawing.Color]::FromArgb(120, 255, 255, 255)), ([System.Drawing.Color]::FromArgb(40, 255, 255, 255)), 90.0
$g.FillPath($glassBrush, $path)

# Rim light
$rim = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(200, 255, 255, 255)), 10
$rim.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
$g.DrawPath($rim, $path)

# Warm glowing doorway
$g.SetClip($path)
Add-Glow 352 520 320 ([System.Drawing.Color]::FromArgb(255, 190, 90)) 255
$g.ResetClip()
$door = New-Object System.Drawing.Drawing2D.GraphicsPath
$door.AddArc(442, 600, 140, 140, 180, 180)
$door.AddLine(582, 670, 582, 840)
$door.AddLine(582, 840, 442, 840)
$door.CloseFigure()
$doorBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush (New-Object System.Drawing.Rectangle 442, 600, 140, 240), ([System.Drawing.Color]::FromArgb(255, 255, 214, 130)), ([System.Drawing.Color]::FromArgb(255, 255, 140, 60)), 90.0
$g.FillPath($doorBrush, $door)

# Specular highlight on the roof
$hl = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(150, 255, 255, 255)), 18
$hl.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
$hl.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
$g.DrawLine($hl, 300, 470, 470, 330)

$g.Dispose()
$iconPath = Join-Path $root 'Hearth/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png'
$bmp.Save($iconPath, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Host "Wrote $iconPath"
