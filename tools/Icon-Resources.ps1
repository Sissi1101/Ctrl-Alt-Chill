function New-AppIconStream([string]$ThemeXaml, [int[]]$Sizes) {
    $theme = [System.Windows.Markup.XamlReader]::Parse($ThemeXaml)
    $mark = $theme['AppIcon']
    if (-not $mark) { throw 'AppIcon was not found in the theme.' }

    $frames = @(foreach ($size in $Sizes) {
        $visual = [System.Windows.Media.DrawingVisual]::new()
        $drawing = $visual.RenderOpen()
        try {
            $drawing.DrawImage($mark, [System.Windows.Rect]::new(0, 0, $size, $size))
        } finally { $drawing.Close() }

        $bitmap = [System.Windows.Media.Imaging.RenderTargetBitmap]::new(
            $size, $size, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $bitmap.Render($visual)
        $encoder = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
        $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
        $png = [IO.MemoryStream]::new()
        try {
            $encoder.Save($png)
            @{ Size = $size; Bytes = $png.ToArray() }
        } finally { $png.Dispose() }
    })

    $icon = [IO.MemoryStream]::new()
    try {
        $writer = [IO.BinaryWriter]::new($icon, [Text.Encoding]::UTF8, $true)
        try {
            $writer.Write([uint16]0)
            $writer.Write([uint16]1)
            $writer.Write([uint16]$frames.Count)
            $offset = 6 + $frames.Count * 16
            foreach ($frame in $frames) {
                # An ICO directory entry represents 256 pixels as zero.
                $dimension = [byte]($frame.Size % 256)
                $writer.Write($dimension)
                $writer.Write($dimension)
                $writer.Write([uint16]0)
                $writer.Write([uint16]1)
                $writer.Write([uint16]32)
                $writer.Write([uint32]$frame.Bytes.Length)
                $writer.Write([uint32]$offset)
                $offset += $frame.Bytes.Length
            }
            foreach ($frame in $frames) { $writer.Write([byte[]]$frame.Bytes) }
        } finally { $writer.Dispose() }
        $icon.Position = 0
        return $icon
    } catch {
        $icon.Dispose()
        throw
    }
}
