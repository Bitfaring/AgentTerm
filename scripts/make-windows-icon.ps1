# Makes client/windows/assets/app.ico from the iPhone app's icon, with round corners.
Add-Type -AssemblyName System.Drawing
$root = Split-Path $PSScriptRoot
$source = [System.Drawing.Image]::FromFile("$root/client/apple/iOS/AgentTerm/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
$sizes = 16, 20, 24, 32, 40, 48, 64, 128, 256
$pictures = foreach ($size in $sizes) {
    $bitmap = New-Object System.Drawing.Bitmap $size, $size
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = 'AntiAlias'
    $scaled = New-Object System.Drawing.Bitmap $source, $size, $size
    $brush = New-Object System.Drawing.TextureBrush $scaled
    $corner = [Math]::Max(4, $size * 0.44)
    $edge = $size - $corner
    $shape = New-Object System.Drawing.Drawing2D.GraphicsPath
    $shape.AddArc(0, 0, $corner, $corner, 180, 90)
    $shape.AddArc($edge, 0, $corner, $corner, 270, 90)
    $shape.AddArc($edge, $edge, $corner, $corner, 0, 90)
    $shape.AddArc(0, $edge, $corner, $corner, 90, 90)
    $shape.CloseFigure()
    $graphics.FillPath($brush, $shape)
    $stream = New-Object System.IO.MemoryStream
    $bitmap.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
    , $stream.ToArray()
}
$file = New-Object System.IO.MemoryStream
$writer = New-Object System.IO.BinaryWriter $file
$writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    # 256 is written as 0.
    $side = [byte]($sizes[$i] -band 0xFF)
    $writer.Write($side); $writer.Write($side); $writer.Write([uint16]0)
    $writer.Write([uint16]1); $writer.Write([uint16]32)
    $writer.Write([uint32]$pictures[$i].Length); $writer.Write([uint32]$offset)
    $offset += $pictures[$i].Length
}
foreach ($picture in $pictures) { $writer.Write([byte[]]$picture) }
[System.IO.File]::WriteAllBytes("$root/client/windows/assets/app.ico", $file.ToArray())
