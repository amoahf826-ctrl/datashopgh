Add-Type -AssemblyName System.Drawing

$source = 'C:\Users\scien\AppData\Local\Temp\codex-clipboard-ae69d687-fa1b-4322-8d6e-cc07785b8792.png'
$output = Join-Path (Get-Location) 'hope-marie-nine-lessons-flyer.png'

$code = @'
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

public static class RedCarolFlyerEditor {
    private static void RestoreBackground(Graphics g, Image source, Rectangle region, int sampleTop, int sampleBottom) {
        Bitmap original = (Bitmap)source;
        using (Bitmap patch = new Bitmap(region.Width, region.Height, PixelFormat.Format32bppArgb)) {
            for (int x = 0; x < region.Width; x++) {
                Color top = original.GetPixel(region.X + x, sampleTop);
                Color bottom = original.GetPixel(region.X + x, sampleBottom);
                for (int y = 0; y < region.Height; y++) {
                    float t = (float)(y + 1) / (region.Height + 1);
                    int r = (int)(top.R + (bottom.R - top.R) * t);
                    int green = (int)(top.G + (bottom.G - top.G) * t);
                    int b = (int)(top.B + (bottom.B - top.B) * t);
                    patch.SetPixel(x, y, Color.FromArgb(255, r, green, b));
                }
            }
            g.DrawImageUnscaled(patch, region.X, region.Y);
        }
    }

    private static void Centered(Graphics g, string text, Font font, Brush brush, RectangleF rect) {
        using (StringFormat f = new StringFormat()) {
            f.Alignment = StringAlignment.Center;
            f.LineAlignment = StringAlignment.Center;
            g.DrawString(text, font, brush, rect, f);
        }
    }

    public static void Compose(string input, string output) {
        using (Image source = Image.FromFile(input))
        using (Bitmap canvas = new Bitmap(source.Width, source.Height, PixelFormat.Format32bppArgb))
        using (Graphics g = Graphics.FromImage(canvas)) {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(source, 0, 0, source.Width, source.Height);

            // Rebuild the date strip to correct the weekday and year while retaining its red and green style.
            Rectangle dateStrip = new Rectangle(218, 686, 541, 104);
            using (LinearGradientBrush green = new LinearGradientBrush(dateStrip, Color.FromArgb(0, 83, 5), Color.FromArgb(0, 176, 51), LinearGradientMode.Horizontal))
                g.FillRectangle(green, dateStrip);
            Rectangle timeBlock = new Rectangle(556, 713, 179, 58);
            using (SolidBrush red = new SolidBrush(Color.FromArgb(220, 13, 24)))
                g.FillRectangle(red, timeBlock);

            using (Font dateFont = new Font("Arial", 27f, FontStyle.Bold, GraphicsUnit.Pixel))
            using (Font timeFont = new Font("Arial", 37f, FontStyle.Bold, GraphicsUnit.Pixel))
            using (SolidBrush white = new SolidBrush(Color.White)) {
                g.DrawString("FRIDAY 11TH", dateFont, white, new RectangleF(254, 695, 282, 38));
                g.DrawString("DECEMBER 2026", dateFont, white, new RectangleF(254, 736, 290, 38));
                Centered(g, "8:30AM", timeFont, white, new RectangleF(556, 713, 179, 58));
            }

            using (Font themeFont = new Font("Georgia", 18f, FontStyle.Bold | FontStyle.Italic, GraphicsUnit.Pixel))
            using (SolidBrush theme = new SolidBrush(Color.FromArgb(166, 18, 28)))
                Centered(g, "Theme: Celebrating the Birth of Jesus Christ (Luke 2:10–11)", themeFont, theme, new RectangleF(55, 790, source.Width - 110, 25));

            // Reconstruct the pale backdrop behind the old invitation text without leaving a patch.
            RestoreBackground(g, source, new Rectangle(195, 889, 550, 40), 887, 933);
            using (Font invitationFont = new Font("Georgia", 25f, FontStyle.Bold | FontStyle.Italic, GraphicsUnit.Pixel))
            using (SolidBrush invitation = new SolidBrush(Color.FromArgb(183, 31, 37)))
                Centered(g, "We humbly invite all our cherished parents", invitationFont, invitation, new RectangleF(130, 889, 676, 39));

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
[RedCarolFlyerEditor]::Compose($source, $output)
Get-Item -LiteralPath $output | Select-Object FullName, Length
