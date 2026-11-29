Add-Type -AssemblyName System.Drawing

$source = 'C:\Users\scien\AppData\Local\Temp\codex-clipboard-c205c1b0-9649-4a03-b38a-1361152e67cd.png'
$nativity = 'C:\Users\scien\AppData\Local\Temp\codex-clipboard-1ca467c1-e2c2-444d-b222-1032d35a819d.png'
$photos = @(
    'C:\Users\scien\AppData\Local\Temp\codex-clipboard-88b1192a-dd71-4e41-80e9-d4f27731e15a.png',
    'C:\Users\scien\AppData\Local\Temp\codex-clipboard-b749358c-cbb0-4c99-a389-9bba51593096.png',
    'C:\Users\scien\AppData\Local\Temp\codex-clipboard-fcf8ac33-5664-45cd-90fe-d8d810a547f7.png'
)
$output = Join-Path (Get-Location) 'hope-marie-christmas-flyer-replaced-photos.png'

$code = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

public static class HopeMarieFlyerEditor {
    private static RectangleF CenterCrop(Image image, float width, float height) {
        float imageAspect = (float)image.Width / image.Height;
        float targetAspect = width / height;
        if (imageAspect > targetAspect) {
            float cropWidth = image.Height * targetAspect;
            return new RectangleF((image.Width - cropWidth) / 2f, 0, cropWidth, image.Height);
        }
        float cropHeight = image.Width / targetAspect;
        return new RectangleF(0, (image.Height - cropHeight) / 2f, image.Width, cropHeight);
    }

    private static void DrawPhoto(Graphics graphics, string file, PointF[] quad) {
        using (Image image = Image.FromFile(file))
        using (GraphicsPath clip = new GraphicsPath()) {
            clip.AddPolygon(new PointF[] { quad[0], quad[1], quad[3], quad[2] });
            GraphicsState state = graphics.Save();
            graphics.SetClip(clip, CombineMode.Intersect);
            float w = (float)Math.Sqrt(Math.Pow(quad[1].X - quad[0].X, 2) + Math.Pow(quad[1].Y - quad[0].Y, 2));
            float h = (float)Math.Sqrt(Math.Pow(quad[2].X - quad[0].X, 2) + Math.Pow(quad[2].Y - quad[0].Y, 2));
            PointF[] destination = new PointF[] { quad[0], quad[1], quad[2] };
            graphics.DrawImage(image, destination, CenterCrop(image, w, h), GraphicsUnit.Pixel);
            graphics.Restore(state);
        }
    }

    private static void DrawAlignedPhoto(Graphics graphics, string file, int x, int y, int width, int height) {
        using (Image image = Image.FromFile(file)) {
            Rectangle outer = new Rectangle(x, y, width, height);
            using (SolidBrush shadow = new SolidBrush(Color.FromArgb(110, 18, 3, 40)))
                graphics.FillRectangle(shadow, new Rectangle(x + 5, y + 6, width, height));
            using (SolidBrush mat = new SolidBrush(Color.FromArgb(255, 255, 249, 236)))
                graphics.FillRectangle(mat, outer);
            Rectangle inner = new Rectangle(x + 7, y + 7, width - 14, height - 14);
            graphics.DrawImage(image, inner, CenterCrop(image, inner.Width, inner.Height), GraphicsUnit.Pixel);
            using (Pen border = new Pen(Color.FromArgb(237, 192, 75), 4f))
                graphics.DrawRectangle(border, outer);
        }
    }

    private static Bitmap MakeSoftNativity(Image image, int width, int height) {
        Bitmap result = new Bitmap(width, height, PixelFormat.Format32bppArgb);
        using (Graphics g = Graphics.FromImage(result)) {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.DrawImage(image, new Rectangle(0, 0, width, height), new Rectangle(84, 70, 1128, 1227), GraphicsUnit.Pixel);
        }
        for (int y = 0; y < height; y++) {
            float vertical = Math.Min(1f, Math.Min(y / 10f, (height - 1 - y) / 28f));
            float transition = Math.Max(0f, Math.Min(1f, (y - 270f) / 90f));
            float leftBoundary = 160f * (1f - transition);
            for (int x = 0; x < width; x++) {
                float horizontal = Math.Max(0f, Math.Min(1f, (x - leftBoundary) / 40f));
                Color c = result.GetPixel(x, y);
                int alpha = (int)(c.A * Math.Max(0f, Math.Min(1f, horizontal * vertical)));
                result.SetPixel(x, y, Color.FromArgb(alpha, c.R, c.G, c.B));
            }
        }
        return result;
    }

    public static void Compose(string baseFile, string nativityFile, string[] photos, string outputFile) {
        using (Image baseImage = Image.FromFile(baseFile))
        using (Image nativityImage = Image.FromFile(nativityFile))
        using (Bitmap canvas = new Bitmap(baseImage.Width, baseImage.Height, PixelFormat.Format32bppArgb))
        using (Graphics graphics = Graphics.FromImage(canvas)) {
            graphics.SmoothingMode = SmoothingMode.HighQuality;
            graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
            graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
            graphics.DrawImage(baseImage, 0, 0, baseImage.Width, baseImage.Height);

            // Replace the right-side nativity artwork while preserving the overlaid headline and theme.
            using (Bitmap scene = MakeSoftNativity(nativityImage, 374, 428))
                graphics.DrawImageUnscaled(scene, 650, 320);

            // A single plum gallery band hides the old tilted collage and gives all three new photos equal frames.
            using (LinearGradientBrush gallery = new LinearGradientBrush(
                new Rectangle(0, 735, baseImage.Width, 435),
                Color.FromArgb(91, 12, 103), Color.FromArgb(35, 5, 72), LinearGradientMode.Horizontal))
                graphics.FillRectangle(gallery, 0, 735, baseImage.Width, 435);
            using (Pen rule = new Pen(Color.FromArgb(237, 192, 75), 3f)) {
                graphics.DrawLine(rule, 20, 737, baseImage.Width - 20, 737);
                graphics.DrawLine(rule, 20, 1168, baseImage.Width - 20, 1168);
            }
            int cardWidth = 314;
            int cardHeight = 392;
            int cardY = 755;
            DrawAlignedPhoto(graphics, photos[2], 20, cardY, cardWidth, cardHeight);
            DrawAlignedPhoto(graphics, photos[1], 355, cardY, cardWidth, cardHeight);
            DrawAlignedPhoto(graphics, photos[0], 690, cardY, cardWidth, cardHeight);

            canvas.Save(outputFile, ImageFormat.Png);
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
[HopeMarieFlyerEditor]::Compose($source, $nativity, $photos, $output)
Get-Item -LiteralPath $output | Select-Object FullName, Length
