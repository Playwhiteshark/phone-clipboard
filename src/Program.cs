// Phone Clipboard receiver.
// A tiny local HTTP endpoint that lets the iPhone (through an iOS Shortcut) set or read this
// PC's clipboard: text and images. It listens on 127.0.0.1 only; Tailscale Serve is the only
// way in from another device. Written for the .NET Framework compiler that ships with Windows
// (C# 5), so it builds with no downloads.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Net;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows.Forms;

internal static class Program
{
    const int MaxBody = 40 * 1024 * 1024;       // largest upload or download, bytes
    const long MaxPixels = 120L * 1000 * 1000;  // refuse images that decode larger than this
    const int MaxLog = 256 * 1024;

    static string dir;
    static string logPath;
    static string token;
    static int port = 47800;
    static readonly HashSet<string> allow = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    static Control ui; // lives on the STA thread; clipboard work is marshalled to it

    sealed class Clip
    {
        public string Kind;   // "text", "image" or "empty"
        public byte[] Bytes;
        public string Mime;
        public string Note;
    }

    [STAThread]
    static int Main()
    {
        dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".phone-clipboard");
        Directory.CreateDirectory(dir);
        logPath = Path.Combine(dir, "log.txt");

        bool first;
        using (new Mutex(true, "Local\\PhoneClipboardReceiver", out first))
        {
            if (!first) return 0;
            try
            {
                TrimLog();
                LoadConfig();
            }
            catch (Exception e)
            {
                Log("config error: " + e.Message);
                return 2;
            }

            HttpListener listener = new HttpListener();
            listener.Prefixes.Add("http://127.0.0.1:" + port + "/");
            try
            {
                listener.Start();
            }
            catch (Exception e)
            {
                Log("cannot listen on 127.0.0.1:" + port + ": " + e.Message);
                return 3;
            }
            try
            {
                listener.TimeoutManager.HeaderWait = TimeSpan.FromSeconds(15);
                listener.TimeoutManager.EntityBody = TimeSpan.FromSeconds(60);
                listener.TimeoutManager.IdleConnection = TimeSpan.FromSeconds(30);
            }
            catch (Exception) { }

            ui = new Control();
            ui.CreateControl();
            IntPtr unused = ui.Handle;

            Thread t = new Thread(delegate() { Serve(listener); });
            t.IsBackground = true;
            t.Name = "http";
            t.Start();

            Log("started on 127.0.0.1:" + port + (allow.Count > 0 ? ", tailnet callers limited to " + string.Join(", ", new List<string>(allow).ToArray()) : ", any tailnet caller with the token"));
            TrimMemory();
            Application.Run();
        }
        return 0;
    }

    // ---------- configuration ----------

    static void LoadConfig()
    {
        string path = Path.Combine(dir, "config.txt");
        if (!File.Exists(path))
        {
            byte[] raw = new byte[32];
            using (RandomNumberGenerator rng = RandomNumberGenerator.Create()) rng.GetBytes(raw);
            string fresh = Convert.ToBase64String(raw).Replace('+', '-').Replace('/', '_').TrimEnd('=');
            File.WriteAllText(path,
                "# Phone Clipboard receiver settings. Restart the receiver after editing.\r\n" +
                "port=47800\r\n" +
                "# The phone sends this as: Authorization: Bearer <token>\r\n" +
                "token=" + fresh + "\r\n" +
                "# Tailscale addresses allowed to call, comma separated. Empty = any device on the tailnet with the token.\r\n" +
                "allow=\r\n", new UTF8Encoding(false));
        }
        foreach (string lineRaw in File.ReadAllLines(path))
        {
            string line = lineRaw.Trim();
            if (line.Length == 0 || line[0] == '#') continue;
            int eq = line.IndexOf('=');
            if (eq < 1) continue;
            string key = line.Substring(0, eq).Trim().ToLowerInvariant();
            string val = line.Substring(eq + 1).Trim();
            if (key == "port") port = int.Parse(val);
            else if (key == "token") token = val;
            else if (key == "allow")
            {
                foreach (string a in val.Split(','))
                    if (a.Trim().Length > 0) allow.Add(a.Trim());
            }
        }
        if (token == null || token.Length < 24) throw new InvalidOperationException("token missing or shorter than 24 characters");
        if (port < 1024 || port > 65535) throw new InvalidOperationException("port must be 1024-65535");
    }

    // ---------- HTTP ----------

    static void Serve(HttpListener listener)
    {
        while (true)
        {
            HttpListenerContext ctx;
            try { ctx = listener.GetContext(); }
            catch (Exception e) { Log("listener stopped: " + e.Message); Application.Exit(); return; }

            // Nothing a request does may end the process.
            try
            {
                string summary = "";
                int status = 500;
                string what = "?";
                try
                {
                    what = ctx.Request.HttpMethod + " " + ctx.Request.Url.AbsolutePath + " from " + Caller(ctx.Request);
                    status = Handle(ctx, out summary);
                }
                catch (Exception e)
                {
                    summary = "error: " + e.GetType().Name + ": " + e.Message;
                    try { Reply(ctx.Response, 500, "receiver error: " + e.Message); } catch (Exception) { }
                }
                try { ctx.Response.Close(); } catch (Exception) { try { ctx.Response.Abort(); } catch (Exception) { } }
                Log(what + " -> " + status + " " + summary);
            }
            catch (Exception e)
            {
                Log("request loop error: " + e.Message);
            }
            TrimMemory();
        }
    }

    static string Caller(HttpListenerRequest req)
    {
        string xff = req.Headers["X-Forwarded-For"];
        if (string.IsNullOrEmpty(xff)) return "local";
        return xff.Split(',')[0].Trim();
    }

    static int Handle(HttpListenerContext ctx, out string summary)
    {
        HttpListenerRequest req = ctx.Request;
        HttpListenerResponse res = ctx.Response;
        res.Headers["Cache-Control"] = "no-store";
        res.Headers["X-Content-Type-Options"] = "nosniff";
        summary = "";

        if (!req.IsLocal) { summary = "not loopback"; return Reply(res, 403, "forbidden"); }

        // Tailscale Serve adds X-Forwarded-For with the caller's tailnet address.
        string caller = Caller(req);
        if (caller != "local" && allow.Count > 0 && !allow.Contains(caller))
        {
            summary = "caller not allowed";
            return Reply(res, 403, "this device is not allowed");
        }

        // "Bearer <token>"; the space is optional because some keyboards drop it when the value is typed.
        string auth = (req.Headers["Authorization"] ?? "").Trim();
        if (auth.StartsWith("Bearer", StringComparison.OrdinalIgnoreCase)) auth = auth.Substring(6).Trim();
        if (!FixedEquals(auth, token))
        {
            Thread.Sleep(300);
            summary = "bad token";
            return Reply(res, 401, "unauthorized");
        }

        string path = req.Url.AbsolutePath.TrimEnd('/').ToLowerInvariant();
        string method = req.HttpMethod.ToUpperInvariant();

        if (path == "/health")
        {
            if (method != "GET") return Reply(res, 405, "use GET");
            return Reply(res, 200, "ok");
        }
        if (path != "/clip") return Reply(res, 404, "not found");

        if (method == "GET")
        {
            Clip clip = OnUi(delegate() { return ReadClipboard(); });
            res.Headers["X-Clip-Kind"] = clip.Kind;
            summary = clip.Kind + " " + (clip.Bytes == null ? 0 : clip.Bytes.Length) + "b" + (clip.Note == null ? "" : " (" + clip.Note + ")");
            if (clip.Kind == "empty")
            {
                res.StatusCode = 204;
                return 204;
            }
            res.StatusCode = 200;
            res.ContentType = clip.Mime;
            res.ContentLength64 = clip.Bytes.Length;
            res.OutputStream.Write(clip.Bytes, 0, clip.Bytes.Length);
            return 200;
        }

        if (method == "POST" || method == "PUT")
        {
            if (req.ContentLength64 > MaxBody) { summary = "too large"; return Reply(res, 413, "too large (limit 40 MB)"); }
            byte[] body = ReadBody(req.InputStream);
            if (body == null) { summary = "too large"; return Reply(res, 413, "too large (limit 40 MB)"); }
            if (body.Length == 0) { summary = "empty body"; return Reply(res, 400, "nothing was sent"); }

            string ctype = (req.ContentType ?? "").ToLowerInvariant();
            if (LooksLikeImage(body, ctype))
            {
                string done;
                try { done = OnUi(delegate() { return WriteImage(body); }); }
                catch (Exception e)
                {
                    summary = "unreadable image: " + e.GetType().Name;
                    return Reply(res, 415, "could not read that image; send it as JPEG or PNG");
                }
                summary = "image " + body.Length + "b -> " + done;
                return Reply(res, 200, "image on the laptop clipboard (" + done + ")");
            }

            string text;
            try { text = new UTF8Encoding(false, true).GetString(body); }
            catch (Exception) { summary = "not text or image"; return Reply(res, 415, "only text and images are accepted"); }
            if (text.Length > 0 && text[0] == '\uFEFF') text = text.Substring(1);
            if (text.IndexOf('\0') >= 0) { summary = "binary"; return Reply(res, 415, "only text and images are accepted"); }
            if (text.Length == 0) { summary = "empty text"; return Reply(res, 400, "nothing was sent"); }
            // Text copied from Notes, Mail or Safari reaches Shortcuts as rich text (RTF). Paste the
            // words, and keep the formatting available for apps that want it.
            string rtf = null;
            if (text.TrimStart().StartsWith("{\\rtf", StringComparison.Ordinal))
            {
                string source = text;
                string plain = OnUi(delegate()
                {
                    try { using (RichTextBox box = new RichTextBox()) { box.Rtf = source; return box.Text; } }
                    catch (Exception) { return null; }
                });
                if (plain != null)
                {
                    rtf = text;
                    text = plain.TrimEnd('\r', '\n', ' ');
                    if (text.Length == 0) { summary = "empty rich text"; return Reply(res, 400, "nothing was sent"); }
                }
            }
            text = text.Replace("\r\n", "\n").Replace("\r", "\n").Replace("\n", "\r\n");
            string final = text;
            string finalRtf = rtf;
            OnUi(delegate()
            {
                DataObject data = new DataObject();
                data.SetData(DataFormats.UnicodeText, final);
                if (finalRtf != null) data.SetData(DataFormats.Rtf, finalRtf);
                Clipboard.SetDataObject(data, true, 20, 100);
                return "";
            });
            summary = (rtf != null ? "rich text " : "text ") + text.Length + " chars";
            return Reply(res, 200, "text on the laptop clipboard (" + text.Length + " characters)");
        }

        return Reply(res, 405, "use GET or POST");
    }

    static byte[] ReadBody(Stream input)
    {
        using (MemoryStream ms = new MemoryStream())
        {
            byte[] buf = new byte[81920];
            int n;
            while ((n = input.Read(buf, 0, buf.Length)) > 0)
            {
                if (ms.Length + n > MaxBody) return null;
                ms.Write(buf, 0, n);
            }
            return ms.ToArray();
        }
    }

    static int Reply(HttpListenerResponse res, int status, string text)
    {
        byte[] b = Encoding.UTF8.GetBytes(text);
        res.StatusCode = status;
        res.ContentType = "text/plain; charset=utf-8";
        res.ContentLength64 = b.Length;
        res.OutputStream.Write(b, 0, b.Length);
        return status;
    }

    static bool FixedEquals(string a, string b)
    {
        byte[] x = Encoding.UTF8.GetBytes(a);
        byte[] y = Encoding.UTF8.GetBytes(b);
        int diff = x.Length ^ y.Length;
        for (int i = 0; i < y.Length; i++) diff |= y[i] ^ (i < x.Length ? x[i] : (byte)0);
        return diff == 0;
    }

    delegate T Work<T>();

    static T OnUi<T>(Work<T> work)
    {
        return (T)ui.Invoke(work);
    }

    // ---------- clipboard: read ----------

    static Clip ReadClipboard()
    {
        IDataObject data = null;
        for (int i = 0; i < 20 && data == null; i++)
        {
            try { data = Clipboard.GetDataObject(); }
            catch (ExternalException) { Thread.Sleep(100); }
        }
        Clip clip = new Clip();
        clip.Kind = "empty";
        if (data == null) { clip.Note = "clipboard busy"; return clip; }

        // Text wins when both are present (Excel and Word offer a picture of copied text too).
        if (data.GetDataPresent(DataFormats.UnicodeText))
        {
            string s = data.GetData(DataFormats.UnicodeText) as string;
            if (!string.IsNullOrEmpty(s))
            {
                clip.Kind = "text";
                clip.Mime = "text/plain; charset=utf-8";
                clip.Bytes = Encoding.UTF8.GetBytes(s.Replace("\r\n", "\n"));
                if (clip.Bytes.Length > MaxBody) { clip.Kind = "empty"; clip.Bytes = null; clip.Note = "text over limit"; }
                return clip;
            }
        }

        // One copied image file (Explorer: Ctrl+C on a picture).
        if (data.GetDataPresent(DataFormats.FileDrop))
        {
            string[] files = data.GetData(DataFormats.FileDrop) as string[];
            if (files != null && files.Length == 1)
            {
                string mime = ImageMimeFor(files[0]);
                FileInfo fi = new FileInfo(files[0]);
                if (mime != null && fi.Exists && fi.Length > 0 && fi.Length <= MaxBody)
                {
                    clip.Kind = "image";
                    clip.Mime = mime;
                    clip.Bytes = File.ReadAllBytes(fi.FullName);
                    clip.Note = "file";
                    return clip;
                }
            }
            clip.Note = "files on the clipboard are not sent, except one image";
        }

        // A PNG placed by the copying app keeps transparency.
        if (data.GetDataPresent("PNG"))
        {
            Stream png = data.GetData("PNG") as Stream;
            if (png != null && png.Length > 0 && png.Length <= MaxBody)
            {
                byte[] b = new byte[png.Length];
                png.Position = 0;
                int off = 0, n;
                while (off < b.Length && (n = png.Read(b, off, b.Length - off)) > 0) off += n;
                clip.Kind = "image"; clip.Mime = "image/png"; clip.Bytes = b; clip.Note = "png";
                return clip;
            }
        }

        if (data.GetDataPresent(DataFormats.Bitmap))
        {
            using (Image img = data.GetData(DataFormats.Bitmap) as Image)
            {
                if (img != null)
                {
                    using (MemoryStream ms = new MemoryStream())
                    {
                        img.Save(ms, ImageFormat.Png);
                        if (ms.Length <= MaxBody)
                        {
                            clip.Kind = "image"; clip.Mime = "image/png"; clip.Bytes = ms.ToArray();
                            clip.Note = img.Width + "x" + img.Height;
                            return clip;
                        }
                        clip.Note = "image over limit";
                    }
                }
            }
        }
        return clip;
    }

    static string ImageMimeFor(string file)
    {
        string ext = Path.GetExtension(file).ToLowerInvariant();
        if (ext == ".png") return "image/png";
        if (ext == ".jpg" || ext == ".jpeg") return "image/jpeg";
        if (ext == ".gif") return "image/gif";
        if (ext == ".webp") return "image/webp";
        if (ext == ".heic") return "image/heic";
        if (ext == ".bmp") return "image/bmp";
        return null;
    }

    // ---------- clipboard: write image ----------

    static bool LooksLikeImage(byte[] b, string ctype)
    {
        if (ctype.StartsWith("image/")) return true;
        if (b.Length < 12) return false;
        if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return true;                    // PNG
        if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true;                                    // JPEG
        if (b[0] == 'G' && b[1] == 'I' && b[2] == 'F' && b[3] == '8') return true;                        // GIF
        if (b[0] == 'I' && b[1] == 'I' && b[2] == 0x2A && b[3] == 0) return true;                         // TIFF
        if (b[0] == 'M' && b[1] == 'M' && b[2] == 0 && b[3] == 0x2A) return true;                         // TIFF
        if (b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F' && b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P') return true; // WebP
        if (b.Length >= 14 && b[0] == 'B' && b[1] == 'M' && BitConverter.ToUInt32(b, 2) == (uint)b.Length && b[6] == 0 && b[7] == 0 && b[8] == 0 && b[9] == 0) return true; // BMP (strict, so text starting "BM" stays text)
        if (b[0] == 0 && b[1] == 0 && b[4] == 'f' && b[5] == 't' && b[6] == 'y' && b[7] == 'p') return true; // HEIC/AVIF
        return false;
    }

    static string WriteImage(byte[] body)
    {
        Bitmap bmp = null;
        try
        {
            try { bmp = DecodeGdi(body); }
            catch (Exception) { bmp = null; }
            if (bmp == null) bmp = DecodeWic(body); // HEIC, WebP and anything else Windows has a codec for

            DataObject data = new DataObject();
            data.SetData(DataFormats.Bitmap, true, bmp);
            MemoryStream png = new MemoryStream();
            bmp.Save(png, ImageFormat.Png);
            png.Position = 0;
            data.SetData("PNG", false, png);
            Clipboard.SetDataObject(data, true, 20, 100);
            return bmp.Width + "x" + bmp.Height;
        }
        finally
        {
            if (bmp != null) bmp.Dispose();
        }
    }

    static Bitmap DecodeGdi(byte[] body)
    {
        using (MemoryStream ms = new MemoryStream(body))
        using (Image img = Image.FromStream(ms, false, true))
        {
            if ((long)img.Width * img.Height > MaxPixels) throw new InvalidOperationException("image is too large");
            RotateFlipType turn = RotateFlipType.RotateNoneFlipNone;
            if (Array.IndexOf(img.PropertyIdList, 0x0112) >= 0) // EXIF orientation: iPhone photos rely on it
            {
                switch (BitConverter.ToUInt16(img.GetPropertyItem(0x0112).Value, 0))
                {
                    case 2: turn = RotateFlipType.RotateNoneFlipX; break;
                    case 3: turn = RotateFlipType.Rotate180FlipNone; break;
                    case 4: turn = RotateFlipType.Rotate180FlipX; break;
                    case 5: turn = RotateFlipType.Rotate90FlipX; break;
                    case 6: turn = RotateFlipType.Rotate90FlipNone; break;
                    case 7: turn = RotateFlipType.Rotate270FlipX; break;
                    case 8: turn = RotateFlipType.Rotate270FlipNone; break;
                }
            }
            Bitmap bmp = new Bitmap(img.Width, img.Height, PixelFormat.Format32bppArgb);
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.DrawImage(img, new Rectangle(0, 0, img.Width, img.Height));
            }
            if (turn != RotateFlipType.RotateNoneFlipNone) bmp.RotateFlip(turn);
            return bmp;
        }
    }

    // Kept in its own method so the WPF imaging libraries load only if this path is ever used.
    [MethodImpl(MethodImplOptions.NoInlining)]
    static Bitmap DecodeWic(byte[] body)
    {
        using (MemoryStream src = new MemoryStream(body))
        {
            System.Windows.Media.Imaging.BitmapDecoder dec = System.Windows.Media.Imaging.BitmapDecoder.Create(
                src, System.Windows.Media.Imaging.BitmapCreateOptions.PreservePixelFormat, System.Windows.Media.Imaging.BitmapCacheOption.OnLoad);
            System.Windows.Media.Imaging.BitmapFrame frame = dec.Frames[0];
            if ((long)frame.PixelWidth * frame.PixelHeight > MaxPixels) throw new InvalidOperationException("image is too large");
            System.Windows.Media.Imaging.PngBitmapEncoder enc = new System.Windows.Media.Imaging.PngBitmapEncoder();
            enc.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(frame));
            using (MemoryStream mid = new MemoryStream())
            {
                enc.Save(mid);
                mid.Position = 0;
                using (Image img = Image.FromStream(mid))
                {
                    Bitmap bmp = new Bitmap(img.Width, img.Height, PixelFormat.Format32bppArgb);
                    using (Graphics g = Graphics.FromImage(bmp)) g.DrawImage(img, new Rectangle(0, 0, img.Width, img.Height));
                    return bmp;
                }
            }
        }
    }

    // ---------- housekeeping ----------

    static readonly object logLock = new object();

    // The log records sizes and kinds only, never clipboard contents.
    static void Log(string line)
    {
        try
        {
            lock (logLock)
                File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + line + "\r\n");
        }
        catch (Exception) { }
    }

    static void TrimLog()
    {
        FileInfo fi = new FileInfo(logPath);
        if (!fi.Exists || fi.Length <= MaxLog) return;
        string all = File.ReadAllText(logPath);
        File.WriteAllText(logPath, all.Substring(all.Length - MaxLog / 2));
    }

    [DllImport("kernel32.dll")]
    static extern bool SetProcessWorkingSetSize(IntPtr process, IntPtr min, IntPtr max);

    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();

    static void TrimMemory()
    {
        try
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
            GC.Collect();
            SetProcessWorkingSetSize(GetCurrentProcess(), (IntPtr)(-1), (IntPtr)(-1));
        }
        catch (Exception) { }
    }
}
