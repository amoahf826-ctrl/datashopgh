Add-Type -AssemblyName System.Drawing

$source = 'C:\Users\scien\AppData\Local\Temp\codex-clipboard-e0a4df3c-f1bd-49c9-b729-31934a7077a8.png'
$output = Join-Path (Get-Location) 'hope-marie-flyer-location-card.png'

$code = @'
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

public static class AttachedFlyerLocationEditor {
    private static GraphicsPath RoundedRectangle(Rectangle rect, float radius) {
        GraphicsPath path = new GraphicsPath();
        float d = radius * 2f;
        path.AddArc(rect.X, rect.Y, d, d, 180, 90);
        path.AddArc(rect.Right - d, rect.Y, d, d, 270, 90);
        path.AddArc(rect.Right - d, rect.Bottom - d, d, d, 0, 90);
        path.AddArc(rect.X, rect.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    public static void Compose(string input, string output) {
        using (Image source = Image.FromFile(input))
        using (Bitmap canvas = new Bitmap(source.Width, source.Height + 70, PixelFormat.Format32bppArgb))
        using (Graphics g = Graphics.FromImage(canvas)) {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(source, new Rectangle(0, 0, source.Width, 1305), new Rectangle(0, 0, source.Width, 1305), GraphicsUnit.Pixel);
            g.DrawImage(source, new Rectangle(0, 1375, source.Width, source.Height - 1305), new Rectangle(0, 1305, source.Width, source.Height - 1305), GraphicsUnit.Pixel);
            using (LinearGradientBrush gap = new LinearGradientBrush(
                new Rectangle(0, 1305, source.Width, 70), Color.FromArgb(75, 10, 94), Color.FromArgb(48, 7, 72), LinearGradientMode.Horizontal))
                g.FillRectangle(gap, 0, 1305, source.Width, 70);

            Rectangle location = new Rectangle(86, 1310, source.Width - 172, 59);
            using (GraphicsPath outline = RoundedRectangle(location, 23f))
            using (SolidBrush fill = new SolidBrush(Color.FromArgb(255, 255, 250, 241)))
            using (Pen gold = new Pen(Color.FromArgb(239, 190, 58), 3.5f)) {
                g.FillPath(fill, outline);
                g.DrawPath(gold, outline);
            }

            using (Font heading = new Font("Arial", 18f, FontStyle.Bold, GraphicsUnit.Pixel))
            using (Font place = new Font("Arial", 23f, FontStyle.Bold, GraphicsUnit.Pixel))
            using (SolidBrush purple = new SolidBrush(Color.FromArgb(73, 11, 97)))
            using (StringFormat centered = new StringFormat()) {
                centered.Alignment = StringAlignment.Center;
                centered.LineAlignment = StringAlignment.Center;
                g.DrawString("SCHOOL PREMISES", heading, purple, new RectangleF(106, 1310, source.Width - 212, 24), centered);
                g.DrawString("SANTA MARIA - AUNTIE AKU", place, purple, new RectangleF(106, 1332, source.Width - 212, 33), centered);
            }

            canvas.Save(output, ImageFormat.Png);
        }
    }
}
'@

$drawingRuntime = Split-Path -Parent ([System.Drawing.Image].Assembly.Location)
$drawingReferences = @(
    [System.Drawing.Image].Assembly.Location,
    [System.Drawing.PointF].Assembly.Location,
    (Join-Path $drawingRuntime 'System.Private.Windows.Core.dll'),
    (Join-Path $drawingRuntime 'System.Private.Windows.GdiPlus.dll')
)
Add-Type -TypeDefinition $code -ReferencedAssemblies $drawingReferences
[AttachedFlyerLocationEditor]::Compose($source, $output)
Get-Item -LiteralPath $output | Select-Object FullName, Length
