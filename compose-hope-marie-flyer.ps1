Add-Type -AssemblyName System.Drawing

$root = (Get-Location).Path
$source = Join-Path $root 'hope-marie-christmas-flyer-source.jpg'
$photoPaths = @(
    (Join-Path $root 'flyer-assets\carol-service-1.jpeg'),
    (Join-Path $root 'flyer-assets\carol-service-2.jpeg'),
    (Join-Path $root 'flyer-assets\carol-service-3.jpeg')
)
$output = Join-Path $root 'hope-marie-christmas-flyer-with-photos.png'

$base = [System.Drawing.Image]::FromFile($source)
$width = $base.Width
$extensionHeight = 400
$height = $base.Height + $extensionHeight
$bitmap = [System.Drawing.Bitmap]::new($width, $height)
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
$graphics.DrawImage($base, 0, 0, $width, $base.Height)

$navy = [System.Drawing.Color]::FromArgb(5, 22, 83)
$gold = [System.Drawing.Color]::FromArgb(231, 184, 60)
$white = [System.Drawing.Color]::FromArgb(255, 250, 238)
$panel = [System.Drawing.SolidBrush]::new($navy)
$graphics.FillRectangle($panel, 0, $base.Height, $width, $extensionHeight)
$goldPen = [System.Drawing.Pen]::new($gold, 4)
$graphics.DrawLine($goldPen, 42, $base.Height + 4, $width - 42, $base.Height + 4)

$headingFont = [System.Drawing.Font]::new('Arial', 21, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
$inviteFont = [System.Drawing.Font]::new('Georgia', 29, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
$centerFormat = [System.Drawing.StringFormat]::new()
$centerFormat.Alignment = [System.Drawing.StringAlignment]::Center
$centerFormat.LineAlignment = [System.Drawing.StringAlignment]::Center
$whiteBrush = [System.Drawing.SolidBrush]::new($white)
$graphics.DrawString('MEMORIES FROM OUR CAROL SERVICE', $headingFont, $whiteBrush, [System.Drawing.RectangleF]::new(35, $base.Height + 19, $width - 70, 35), $centerFormat)

function New-RoundedPath([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $p = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

$cardWidth = 350
$cardHeight = 218
$gap = 34
$left = [int](($width - 3 * $cardWidth - 2 * $gap) / 2)
$cardY = $base.Height + 62
for ($i = 0; $i -lt 3; $i++) {
    $photo = [System.Drawing.Image]::FromFile($photoPaths[$i])
    $x = $left + $i * ($cardWidth + $gap)
    $path = New-RoundedPath $x $cardY $cardWidth $cardHeight 18
    $graphics.SetClip($path)
    $sourceAspect = $photo.Width / [double]$photo.Height
    $destAspect = $cardWidth / [double]$cardHeight
    if ($sourceAspect -lt $destAspect) {
        $cropHeight = [int]($photo.Width / $destAspect)
        $cropY = [int](($photo.Height - $cropHeight) / 2)
        $srcRect = [System.Drawing.Rectangle]::new(0, $cropY, $photo.Width, $cropHeight)
    } else {
        $cropWidth = [int]($photo.Height * $destAspect)
        $cropX = [int](($photo.Width - $cropWidth) / 2)
        $srcRect = [System.Drawing.Rectangle]::new($cropX, 0, $cropWidth, $photo.Height)
    }
    $graphics.DrawImage($photo, [System.Drawing.Rectangle]::new($x, $cardY, $cardWidth, $cardHeight), $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
    $graphics.ResetClip()
    $border = [System.Drawing.Pen]::new($gold, 3)
    $graphics.DrawPath($border, $path)
    $border.Dispose()
    $path.Dispose()
    $photo.Dispose()
}

$inviteY = $base.Height + 300
$graphics.DrawString('We humbly invite all our cherished parents', $inviteFont, $whiteBrush, [System.Drawing.RectangleF]::new(24, $inviteY, $width - 48, 62), $centerFormat)
$bitmap.Save($output, [System.Drawing.Imaging.ImageFormat]::Png)

$panel.Dispose()
$goldPen.Dispose()
$headingFont.Dispose()
$inviteFont.Dispose()
$centerFormat.Dispose()
$whiteBrush.Dispose()
$graphics.Dispose()
$bitmap.Dispose()
$base.Dispose()

Get-Item -LiteralPath $output | Select-Object FullName, Length
