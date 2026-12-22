# 生成桌面 App 图标：纯色渐变 + 气泡 + 信号弧，不依赖任何外部素材。
# 用法（在 Windows 上）：powershell -ExecutionPolicy Bypass -File tools/make_icon.ps1
Add-Type -AssemblyName System.Drawing

$proj = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$outDir = Join-Path $proj 'devices\iphone5s-ios12\app'
$mirrorDir = Join-Path $proj 'devices\iphone7p-ios15\app'
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }

$S = 1024
$bmp = New-Object System.Drawing.Bitmap $S, $S
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias

$teal = [System.Drawing.Color]::FromArgb(255, 10, 96, 104)
$cyan = [System.Drawing.Color]::FromArgb(255, 52, 200, 216)
$white = [System.Drawing.Color]::FromArgb(255, 255, 255, 255)

$grad = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
    [System.Drawing.Point]::new(0, 0), [System.Drawing.Point]::new($S, $S), $teal, $cyan)
$g.FillRectangle($grad, 0, 0, $S, $S)

function New-RoundedPath([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $rect = [System.Drawing.RectangleF]::new($x, $y, $d, $d)
    $half = [System.Drawing.RectangleF]::new($x + $w - $d, $y, $d, $d)
    $bottom = [System.Drawing.RectangleF]::new($x + $w - $d, $y + $h - $d, $d, $d)
    $left = [System.Drawing.RectangleF]::new($x, $y + $h - $d, $d, $d)
    $p.AddArc($rect, 180.0, 90.0)
    $p.AddArc($half, 270.0, 90.0)
    $p.AddArc($bottom, 0.0, 90.0)
    $p.AddArc($left, 90.0, 90.0)
    $p.CloseFigure()
    return $p
}

# 气泡
$bubbleBrush = New-Object System.Drawing.SolidBrush $white
$bubble = New-RoundedPath 150 240 724 460 130
$g.FillPath($bubbleBrush, $bubble)
$tail = @([System.Drawing.PointF]::new(300, 660),
          [System.Drawing.PointF]::new(300, 830),
          [System.Drawing.PointF]::new(500, 690))
$g.FillPolygon($bubbleBrush, $tail)

# 气泡里的三个点
$dotBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 10, 96, 104))
for ($i = 0; $i -lt 3; $i++) {
    $cx = 330 + $i * 182
    $g.FillEllipse($dotBrush, $cx - 46, 424, 92, 92)
}

# 右上角的信号弧
$pen = [System.Drawing.Pen]::new($white, 58.0)
$pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
$pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
$rects = [System.Drawing.RectangleF[]]@(
    [System.Drawing.RectangleF]::new(560.0, 40.0, 400.0, 400.0),
    [System.Drawing.RectangleF]::new(640.0, 120.0, 240.0, 240.0))
foreach ($r in $rects) {
    $g.DrawArc($pen, $r, 100.0, 70.0)
}
$g.FillEllipse($bubbleBrush, 780.0, 200.0, 60.0, 60.0)

$specs = @(
    @{ size = 120;  path = (Join-Path $outDir 'Icon@2x.png') },
    @{ size = 60;   path = (Join-Path $outDir 'Icon.png') }
)
foreach ($spec in $specs) {
    $sz = $spec.size
    $small = New-Object System.Drawing.Bitmap $sz, $sz
    $sg = [System.Drawing.Graphics]::FromImage($small)
    $sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $sg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $sg.DrawImage($bmp, 0, 0, $sz, $sz)
    $sg.Dispose()
    $small.Save($spec.path, [System.Drawing.Imaging.ImageFormat]::Png)
    $small.Dispose()
    Write-Host ("已生成 {0} ({1}x{1})" -f (Split-Path -Leaf $spec.path), $sz)
}

# 两台设备的 App 用同一套图标，生成完同步给 7p 那份
if (Test-Path $mirrorDir) {
    Copy-Item (Join-Path $outDir 'Icon.png') (Join-Path $mirrorDir 'Icon.png') -Force
    Copy-Item (Join-Path $outDir 'Icon@2x.png') (Join-Path $mirrorDir 'Icon@2x.png') -Force
    Write-Host "已同步图标到 $mirrorDir"
}

$pen.Dispose(); $dotBrush.Dispose(); $bubbleBrush.Dispose(); $grad.Dispose(); $g.Dispose(); $bmp.Dispose()
