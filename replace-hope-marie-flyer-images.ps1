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
    private static GraphicsPath RoundedRectangle(Rectangle rectangle, float radius) {
        GraphicsPath path = new GraphicsPath();
        float diameter = radius * 2f;
        path.AddArc(rectangle.X, rectangle.Y, diameter, diameter, 180, 90);
        path.AddArc(rectangle.Right - diameter, rectangle.Y, diameter, diameter, 270, 90);
        path.AddArc(rectangle.Right - diameter, rectangle.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(rectangle.X, rectangle.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }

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

    private static void DrawRotatedPhoto(Graphics graphics, string file, float centerX, float centerY, float angle, int width, int height) {
        using (Image image = Image.FromFile(file)) {
            GraphicsState state = graphics.Save();
            graphics.TranslateTransform(centerX, centerY);
            graphics.RotateTransform(angle);
            Rectangle outer = new Rectangle(-width / 2, -height / 2, width, height);
            using (SolidBrush shadow = new SolidBrush(Color.FromArgb(125, 18, 3, 40)))
                graphics.FillRectangle(shadow, new Rectangle(outer.X + 5, outer.Y + 7, outer.Width, outer.Height));
            using (SolidBrush mat = new SolidBrush(Color.FromArgb(255, 255, 249, 236)))
                graphics.FillRectangle(mat, outer);
            Rectangle inner = new Rectangle(outer.X + 7, outer.Y + 7, outer.Width - 14, outer.Height - 14);
            graphics.DrawImage(image, inner, CenterCrop(image, inner.Width, inner.Height), GraphicsUnit.Pixel);
            using (Pen border = new Pen(Color.FromArgb(239, 190, 58), 4f))
                graphics.DrawRectangle(border, outer);
            graphics.Restore(state);
        }
    }

    private static void DrawSantaHat(Graphics graphics, float x, float y, float scale) {
        GraphicsState state = graphics.Save();
        graphics.TranslateTransform(x, y);
        graphics.ScaleTransform(scale, scale);
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using (GraphicsPath cap = new GraphicsPath()) {
            cap.AddBezier(15, 111, 30, 76, 96, 20, 145, 5);
            cap.AddBezier(145, 5, 135, 35, 146, 54, 173, 63);
            cap.AddBezier(173, 63, 126, 79, 72, 111, 36, 137);
            cap.AddBezier(36, 137, 31, 124, 24, 116, 15, 111);
            cap.CloseFigure();
            using (LinearGradientBrush red = new LinearGradientBrush(new Rectangle(12, 5, 165, 135), Color.FromArgb(255, 72, 67), Color.FromArgb(178, 8, 29), LinearGradientMode.Vertical))
                graphics.FillPath(red, cap);
            using (Pen seam = new Pen(Color.FromArgb(150, 255, 170, 150), 2f))
                graphics.DrawBezier(seam, 34, 107, 78, 69, 118, 36, 150, 23);
        }
        using (GraphicsPath brim = new GraphicsPath()) {
            brim.AddBezier(10, 108, 50, 98, 119, 66, 170, 61);
            brim.AddBezier(170, 61, 187, 64, 189, 78, 174, 88);
            brim.AddBezier(174, 88, 121, 99, 72, 133, 37, 150);
            brim.AddBezier(37, 150, 17, 149, 8, 132, 10, 108);
            brim.CloseFigure();
            using (LinearGradientBrush fur = new LinearGradientBrush(new Rectangle(8, 60, 184, 92), Color.White, Color.FromArgb(215, 220, 230), LinearGradientMode.Vertical))
                graphics.FillPath(fur, brim);
            using (Pen furEdge = new Pen(Color.FromArgb(245, 255, 255, 255), 3f))
                graphics.DrawPath(furEdge, brim);
        }
        using (SolidBrush pom = new SolidBrush(Color.FromArgb(245, 255, 255, 250)))
        using (Pen pomEdge = new Pen(Color.FromArgb(185, 210, 216, 225), 2f)) {
            graphics.FillEllipse(pom, 132, -4, 40, 40);
            graphics.DrawEllipse(pomEdge, 132, -4, 40, 40);
        }
        using (SolidBrush stitch = new SolidBrush(Color.FromArgb(190, 255, 218, 203))) {
            graphics.FillEllipse(stitch, 56, 77, 5, 5);
            graphics.FillEllipse(stitch, 80, 58, 4, 4);
            graphics.FillEllipse(stitch, 104, 41, 5, 5);
        }
        graphics.Restore(state);
    }

    private static Bitmap MakeSoftNativity(Image image, int width, int height) {
        Bitmap result = new Bitmap(width, height, PixelFormat.Format32bppArgb);
        using (Graphics g = Graphics.FromImage(result)) {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.DrawImage(image, new Rectangle(0, 0, width, height), new Rectangle(84, 70, 1128, 1227), GraphicsUnit.Pixel);
        }
        for (int y = 0; y < height; y++) {
            float vertical = Math.Min(1f, Math.Min(y / 15f, (height - 1 - y) / 25f));
            float pageY = y + 320f;
            float transition = Math.Max(0f, Math.Min(1f, (pageY - 550f) / 70f));
            float leftBoundary = 120f * (1f - transition);
            for (int x = 0; x < width; x++) {
                float horizontal = Math.Max(0f, Math.Min(1f, (x - leftBoundary) / 18f));
                Color c = result.GetPixel(x, y);
                int alpha = (int)(c.A * Math.Max(0f, Math.Min(1f, horizontal * vertical)));
                result.SetPixel(x, y, Color.FromArgb(alpha, c.R, c.G, c.B));
            }
        }
        return result;
    }

    private static void DrawFestivalTitle(Graphics graphics, Image nativity) {
        using (SolidBrush titleField = new SolidBrush(Color.FromArgb(255, 255, 252, 248)))
            graphics.FillRectangle(titleField, 0, 225, 1024, 510);

        using (Pen divider = new Pen(Color.FromArgb(235, 190, 61), 3f))
            graphics.DrawLine(divider, 710, 242, 710, 718);

        Rectangle frame = new Rectangle(723, 234, 293, 493);
        using (SolidBrush shadow = new SolidBrush(Color.FromArgb(105, 30, 8, 53)))
            graphics.FillRectangle(shadow, new Rectangle(frame.X + 5, frame.Y + 6, frame.Width, frame.Height));
        using (SolidBrush mat = new SolidBrush(Color.FromArgb(255, 255, 249, 236)))
            graphics.FillRectangle(mat, frame);
        Rectangle imageArea = new Rectangle(frame.X + 7, frame.Y + 7, frame.Width - 14, frame.Height - 14);
        graphics.DrawImage(nativity, imageArea, new Rectangle(414, 0, 798, 1297), GraphicsUnit.Pixel);
        using (Pen frameLine = new Pen(Color.FromArgb(239, 190, 58), 4f))
            graphics.DrawRectangle(frameLine, frame);

        DrawSantaHat(graphics, 7, 238, 0.76f);

        using (Font presentsFont = new Font("Segoe Script", 29f, FontStyle.Regular, GraphicsUnit.Pixel))
        using (SolidBrush purple = new SolidBrush(Color.FromArgb(75, 12, 94)))
        using (StringFormat centered = new StringFormat()) {
            centered.Alignment = StringAlignment.Center;
            centered.LineAlignment = StringAlignment.Center;
            graphics.DrawString("Presents", presentsFont, purple, new RectangleF(150, 231, 540, 43), centered);
        }

        PointF[] bannerPoints = new PointF[] {
            new PointF(177, 276), new PointF(623, 276), new PointF(623, 316), new PointF(652, 333),
            new PointF(623, 350), new PointF(177, 350), new PointF(148, 333), new PointF(177, 316)
        };
        using (GraphicsPath banner = new GraphicsPath()) {
            banner.AddPolygon(bannerPoints);
            using (LinearGradientBrush red = new LinearGradientBrush(new Rectangle(148, 276, 504, 74), Color.FromArgb(215, 17, 28), Color.FromArgb(177, 7, 22), LinearGradientMode.Vertical))
                graphics.FillPath(red, banner);
            using (Pen goldEdge = new Pen(Color.FromArgb(237, 187, 54), 2f))
                graphics.DrawPath(goldEdge, banner);
        }
        using (Font festivalFont = new Font("Georgia", 39f, FontStyle.Bold, GraphicsUnit.Pixel))
        using (SolidBrush white = new SolidBrush(Color.White))
        using (StringFormat centered = new StringFormat()) {
            centered.Alignment = StringAlignment.Center;
            centered.LineAlignment = StringAlignment.Center;
            graphics.DrawString("Festival of", festivalFont, white, new RectangleF(176, 277, 447, 71), centered);
        }

        using (Font lessonsFont = new Font("Georgia", 42f, FontStyle.Bold, GraphicsUnit.Pixel))
        using (SolidBrush ink = new SolidBrush(Color.FromArgb(31, 22, 34)))
        using (StringFormat centered = new StringFormat()) {
            centered.Alignment = StringAlignment.Center;
            centered.LineAlignment = StringAlignment.Center;
            graphics.DrawString("Nine Lessons &", lessonsFont, ink, new RectangleF(165, 351, 490, 53), centered);
        }
        using (Font carolsFont = new Font("Georgia", 79f, FontStyle.Bold, GraphicsUnit.Pixel))
        using (SolidBrush red = new SolidBrush(Color.FromArgb(205, 12, 27)))
        using (StringFormat centered = new StringFormat()) {
            centered.Alignment = StringAlignment.Center;
            centered.LineAlignment = StringAlignment.Center;
            graphics.DrawString("CAROLS", carolsFont, red, new RectangleF(165, 397, 490, 92), centered);
        }

        Rectangle themeBadge = new Rectangle(318, 503, 184, 47);
        using (GraphicsPath badge = RoundedRectangle(themeBadge, 18f))
        using (SolidBrush purpleBadge = new SolidBrush(Color.FromArgb(78, 12, 102)))
        using (Pen goldEdge = new Pen(Color.FromArgb(239, 190, 58), 3f)) {
            graphics.FillPath(purpleBadge, badge);
            graphics.DrawPath(goldEdge, badge);
        }
        using (Font themeFont = new Font("Arial", 24f, FontStyle.Bold, GraphicsUnit.Pixel))
        using (SolidBrush white = new SolidBrush(Color.White))
        using (StringFormat centered = new StringFormat()) {
            centered.Alignment = StringAlignment.Center;
            centered.LineAlignment = StringAlignment.Center;
            graphics.DrawString("Theme:", themeFont, white, new RectangleF(318, 503, 184, 47), centered);
        }

        using (Font themeLead = new Font("Georgia", 29f, FontStyle.Bold | FontStyle.Italic, GraphicsUnit.Pixel))
        using (Font themeMain = new Font("Georgia", 52f, FontStyle.Bold | FontStyle.Italic, GraphicsUnit.Pixel))
        using (Font scripture = new Font("Georgia", 27f, FontStyle.Bold | FontStyle.Italic, GraphicsUnit.Pixel))
        using (SolidBrush purpleText = new SolidBrush(Color.FromArgb(71, 12, 91)))
        using (StringFormat centered = new StringFormat()) {
            centered.Alignment = StringAlignment.Center;
            centered.LineAlignment = StringAlignment.Center;
            graphics.DrawString("Celebrating the Birth of", themeLead, purpleText, new RectangleF(12, 557, 690, 43), centered);
            graphics.DrawString("Jesus Christ", themeMain, purpleText, new RectangleF(12, 594, 690, 68), centered);
            graphics.DrawString("(Luke 2:10–11)", scripture, purpleText, new RectangleF(12, 657, 690, 52), centered);
        }
    }

    public static void Compose(string baseFile, string nativityFile, string[] photos, string outputFile) {
        using (Image baseImage = Image.FromFile(baseFile))
        using (Image nativityImage = Image.FromFile(nativityFile))
        using (Bitmap canvas = new Bitmap(baseImage.Width, baseImage.Height + 70, PixelFormat.Format32bppArgb))
        using (Graphics graphics = Graphics.FromImage(canvas)) {
            graphics.SmoothingMode = SmoothingMode.HighQuality;
            graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
            graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
            graphics.Clear(Color.FromArgb(48, 8, 71));
            graphics.DrawImage(baseImage, new Rectangle(0, 0, baseImage.Width, 1305), new Rectangle(0, 0, baseImage.Width, 1305), GraphicsUnit.Pixel);
            graphics.DrawImage(baseImage,
                new Rectangle(0, 1375, baseImage.Width, baseImage.Height - 1305),
                new Rectangle(0, 1305, baseImage.Width, baseImage.Height - 1305),
                GraphicsUnit.Pixel);
            DrawFestivalTitle(graphics, nativityImage);

            // A single plum gallery band hides the old tilted collage and gives all three new photos equal frames.
            using (LinearGradientBrush gallery = new LinearGradientBrush(
                new Rectangle(0, 735, baseImage.Width, 435),
                Color.FromArgb(91, 12, 103), Color.FromArgb(35, 5, 72), LinearGradientMode.Horizontal))
                graphics.FillRectangle(gallery, 0, 735, baseImage.Width, 435);
            using (Pen rule = new Pen(Color.FromArgb(237, 192, 75), 3f)) {
                graphics.DrawLine(rule, 20, 737, baseImage.Width - 20, 737);
                graphics.DrawLine(rule, 20, 1168, baseImage.Width - 20, 1168);
            }
            DrawRotatedPhoto(graphics, photos[2], 182, 940, -5f, 292, 360);
            DrawAlignedPhoto(graphics, photos[1], 355, 754, 314, 392);
            DrawRotatedPhoto(graphics, photos[0], 842, 940, 5f, 292, 360);

            using (Font cityFont = new Font("Arial", 23f, FontStyle.Bold, GraphicsUnit.Pixel))
            using (Font locationFont = new Font("Arial", 27f, FontStyle.Bold, GraphicsUnit.Pixel))
            using (SolidBrush goldText = new SolidBrush(Color.FromArgb(239, 190, 58)))
            using (SolidBrush whiteText = new SolidBrush(Color.FromArgb(255, 255, 250, 244)))
            using (StringFormat centered = new StringFormat()) {
                centered.Alignment = StringAlignment.Center;
                centered.LineAlignment = StringAlignment.Center;
                graphics.DrawString("SCHOOL PREMISES", cityFont, goldText, new RectangleF(20, 1305, baseImage.Width - 40, 32), centered);
                graphics.DrawString("SANTA MARIA - AUNTIE AKU", locationFont, whiteText, new RectangleF(20, 1336, baseImage.Width - 40, 35), centered);
            }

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
