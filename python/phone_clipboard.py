"""Phone Clipboard receiver, Python edition.

Does the same job as src/Program.cs and reads the same settings file, and adds one thing the
compiled program does not have: several photos sent together arrive as a set of files.

Why it exists: some antivirus products remove small unsigned programs they have never seen.
This file runs under pythonw.exe instead. It needs Python 3.9+ and Pillow (pip install pillow).
It uses more memory than the compiled program (tens of MB instead of about 1 MB).

Run:  pythonw python\\phone_clipboard.py            (setup.ps1 -Python does this for you)
      python  python\\phone_clipboard.py --port N --keep-minutes M --grace-seconds S   (overrides, for testing)
"""
import ctypes
import hmac
import io
import os
import re
import sys
import time
from ctypes import wintypes as wt
from http.server import BaseHTTPRequestHandler, HTTPServer

MAX_BODY = 40 * 1024 * 1024        # largest upload or download, bytes
MAX_PIXELS = 120 * 1000 * 1000     # refuse images that decode larger than this
MAX_LOG = 256 * 1024
SET_GAP_SECONDS = 5                # a photo that starts arriving this soon after the last one joins its set
HOLD_SECONDS = 8                   # the last single photo stays in memory this long in case another follows
IMAGE_EXTS = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif",
              ".webp": "image/webp", ".heic": "image/heic", ".bmp": "image/bmp"}

DIR = os.path.join(os.path.expanduser("~"), ".phone-clipboard")
LOG_PATH = os.path.join(DIR, "log.txt")
PHOTO_DIR = os.path.join(DIR, "photos")

cfg = {"port": 47801, "token": None, "allow": set(), "keep_minutes": 15.0, "grace_seconds": 60.0}


def log(line):
    """Times, callers, sizes and kinds only. Never clipboard contents."""
    try:
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S") + " " + line + "\n")
    except OSError:
        pass


def trim_log():
    try:
        if os.path.getsize(LOG_PATH) > MAX_LOG:
            with open(LOG_PATH, "rb") as f:
                tail = f.read()[-MAX_LOG // 2:]
            with open(LOG_PATH, "wb") as f:
                f.write(tail)
    except OSError:
        pass


def load_config():
    path = os.path.join(DIR, "config.txt")
    with open(path, encoding="utf-8-sig") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = (s.strip() for s in line.split("=", 1))
            key = key.lower()
            if key == "port":
                cfg["port"] = int(val)
            elif key == "token":
                cfg["token"] = val
            elif key == "allow":
                cfg["allow"] = {a.strip().lower() for a in val.split(",") if a.strip()}
            elif key == "photos_keep_minutes":
                cfg["keep_minutes"] = float(val)
            elif key == "photos_grace_seconds":
                cfg["grace_seconds"] = float(val)
    if not cfg["token"] or len(cfg["token"]) < 24:
        raise ValueError("token missing or shorter than 24 characters")
    if not 1024 <= cfg["port"] <= 65535:
        raise ValueError("port must be 1024-65535")
    if not 0 < cfg["keep_minutes"] <= 1440:
        raise ValueError("photos_keep_minutes must be above 0 and at most 1440")
    if not 0 <= cfg["grace_seconds"] <= 3600:
        raise ValueError("photos_grace_seconds must be 0-3600")


# ---------- Windows clipboard ----------

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
shell32 = ctypes.WinDLL("shell32", use_last_error=True)
user32.OpenClipboard.argtypes = [wt.HWND]
user32.OpenClipboard.restype = wt.BOOL
user32.SetClipboardData.argtypes = [wt.UINT, wt.HANDLE]
user32.SetClipboardData.restype = wt.HANDLE
user32.GetClipboardData.argtypes = [wt.UINT]
user32.GetClipboardData.restype = wt.HANDLE
user32.IsClipboardFormatAvailable.argtypes = [wt.UINT]
user32.RegisterClipboardFormatW.argtypes = [wt.LPCWSTR]
user32.RegisterClipboardFormatW.restype = wt.UINT
kernel32.GlobalAlloc.argtypes = [wt.UINT, ctypes.c_size_t]
kernel32.GlobalAlloc.restype = wt.HGLOBAL
kernel32.GlobalLock.argtypes = [wt.HGLOBAL]
kernel32.GlobalLock.restype = ctypes.c_void_p
kernel32.GlobalUnlock.argtypes = [wt.HGLOBAL]
kernel32.GlobalSize.argtypes = [wt.HGLOBAL]
kernel32.GlobalSize.restype = ctypes.c_size_t
kernel32.GlobalFree.argtypes = [wt.HGLOBAL]
shell32.DragQueryFileW.argtypes = [wt.HANDLE, wt.UINT, wt.LPWSTR, wt.UINT]
shell32.DragQueryFileW.restype = wt.UINT

CF_UNICODETEXT, CF_DIB, CF_HDROP = 13, 8, 15
CF_PNG = user32.RegisterClipboardFormatW("PNG")
CF_RTF = user32.RegisterClipboardFormatW("Rich Text Format")


class ClipboardOpen:
    """The clipboard can be held by another program for a moment, so opening retries."""

    def __enter__(self):
        for _ in range(20):
            if user32.OpenClipboard(None):
                return self
            time.sleep(0.1)
        raise OSError("clipboard busy")

    def __exit__(self, *exc):
        user32.CloseClipboard()


def clip_set(formats):
    """formats: {clipboard format: bytes}. Replaces whatever the clipboard holds."""
    with ClipboardOpen():
        user32.EmptyClipboard()
        for fmt, data in formats.items():
            handle = kernel32.GlobalAlloc(0x0002, len(data))  # GMEM_MOVEABLE
            if not handle:
                raise MemoryError("GlobalAlloc failed")
            ptr = kernel32.GlobalLock(handle)
            ctypes.memmove(ptr, data, len(data))
            kernel32.GlobalUnlock(handle)
            if not user32.SetClipboardData(fmt, handle):
                kernel32.GlobalFree(handle)
                raise OSError("SetClipboardData failed")


def clip_clear():
    with ClipboardOpen():
        user32.EmptyClipboard()


def _get_bytes(fmt):
    handle = user32.GetClipboardData(fmt)
    if not handle:
        return None
    ptr = kernel32.GlobalLock(handle)
    if not ptr:
        return None
    try:
        return ctypes.string_at(ptr, kernel32.GlobalSize(handle))
    finally:
        kernel32.GlobalUnlock(handle)


def _get_files():
    handle = user32.GetClipboardData(CF_HDROP)
    if not handle:
        return []
    count = shell32.DragQueryFileW(handle, 0xFFFFFFFF, None, 0)
    out = []
    for i in range(count):
        size = shell32.DragQueryFileW(handle, i, None, 0) + 1
        buf = ctypes.create_unicode_buffer(size)
        shell32.DragQueryFileW(handle, i, buf, size)
        out.append(buf.value)
    return out


def clip_files():
    with ClipboardOpen():
        return _get_files() if user32.IsClipboardFormatAvailable(CF_HDROP) else []


def hdrop_bytes(paths):
    files = ("\0".join(paths) + "\0\0").encode("utf-16-le")
    header = (20).to_bytes(4, "little") + bytes(8) + (0).to_bytes(4, "little") + (1).to_bytes(4, "little")
    return header + files  # DROPFILES: pFiles=20, pt, fNC, fWide=1


def clip_read():
    """Returns (kind, bytes, mime, note). kind is 'text', 'image' or 'empty'."""
    note = None
    dib = None
    with ClipboardOpen():
        # Text wins when both are present (Excel and Word offer a picture of copied text too).
        if user32.IsClipboardFormatAvailable(CF_UNICODETEXT):
            raw = _get_bytes(CF_UNICODETEXT) or b""
            text = raw.decode("utf-16-le", "replace").split("\0", 1)[0]
            if text:
                data = text.replace("\r\n", "\n").encode("utf-8")
                if len(data) > MAX_BODY:
                    return "empty", None, None, "text over limit"
                return "text", data, "text/plain; charset=utf-8", None
        # One copied image file (Explorer: Ctrl+C on a picture).
        if user32.IsClipboardFormatAvailable(CF_HDROP):
            files = _get_files()
            if len(files) == 1:
                mime = IMAGE_EXTS.get(os.path.splitext(files[0])[1].lower())
                try:
                    size = os.path.getsize(files[0])
                except OSError:
                    size = 0
                if mime and 0 < size <= MAX_BODY:
                    with open(files[0], "rb") as f:
                        return "image", f.read(), mime, "file"
            note = "files on the clipboard are not sent, except one image"
        # A PNG placed by the copying app keeps transparency.
        if user32.IsClipboardFormatAvailable(CF_PNG):
            png = _get_bytes(CF_PNG)
            if png and len(png) <= MAX_BODY:
                return "image", png, "image/png", "png"
        if user32.IsClipboardFormatAvailable(CF_DIB):
            dib = _get_bytes(CF_DIB)
    if dib:
        from PIL import Image
        header_size = int.from_bytes(dib[0:4], "little")
        bits = int.from_bytes(dib[14:16], "little")
        compression = int.from_bytes(dib[16:20], "little")
        colours = int.from_bytes(dib[32:36], "little") or (1 << bits if bits <= 8 else 0)
        offset = 14 + header_size + colours * 4 + (12 if compression == 3 and header_size == 40 else 0)
        bmp = b"BM" + (14 + len(dib)).to_bytes(4, "little") + bytes(4) + offset.to_bytes(4, "little") + dib
        img = Image.open(io.BytesIO(bmp))
        out = io.BytesIO()
        img.save(out, "PNG")
        if out.tell() <= MAX_BODY:
            return "image", out.getvalue(), "image/png", "%dx%d" % img.size
        note = "image over limit"
    return "empty", None, None, note


# ---------- text ----------

_RTF = re.compile(r"\\([a-z]{1,32})(-?\d{1,10})?[ ]?|\\'([0-9a-f]{2})|\\([^a-z])|([{}])|[\r\n]+|(.)", re.I | re.S)
_RTF_SKIP = frozenset("""fonttbl colortbl stylesheet info pict object header footer headerl headerr footerl
    footerr footnote ftnsep ftnsepc ftncn annotation atnid atnauthor comment datafield fldinst generator
    listtable listoverridetable revtbl rsidtbl themedata colorschememapping latentstyles datastore
    expandedcolortbl nonshppict shpinst xmlnstbl""".split())
_RTF_CHARS = {"par": "\n", "sect": "\n\n", "page": "\n\n", "line": "\n", "tab": "\t", "emdash": "\u2014",
              "endash": "\u2013", "emspace": "\u2003", "enspace": "\u2002", "qmspace": "\u2005",
              "bullet": "\u2022", "lquote": "\u2018", "rquote": "\u2019", "ldblquote": "\u201c",
              "rdblquote": "\u201d"}


def rtf_to_text(rtf):
    """Text copied from Notes, Mail or Safari reaches Shortcuts as RTF. This returns its words."""
    stack, out = [], []
    ignorable, ucskip, curskip = False, 1, 0
    for word, arg, hexa, char, brace, plain in _RTF.findall(rtf):
        if brace:
            curskip = 0
            if brace == "{":
                stack.append((ucskip, ignorable))
            elif stack:
                ucskip, ignorable = stack.pop()
        elif char:
            curskip = 0
            if char == "*":
                ignorable = True
            elif not ignorable:
                if char == "~":
                    out.append("\xa0")
                elif char in "{}\\":
                    out.append(char)
                elif char in "\r\n":
                    out.append("\n")  # a backslash at the end of a line is a line break
        elif word:
            curskip = 0
            if word in _RTF_SKIP:
                ignorable = True
            elif ignorable:
                pass
            elif word in _RTF_CHARS:
                out.append(_RTF_CHARS[word])
            elif word == "uc":
                ucskip = int(arg or 1)
            elif word == "u":
                code = int(arg or 0)
                out.append(chr(code + 0x10000 if code < 0 else code))
                curskip = ucskip
        elif hexa:
            if curskip > 0:
                curskip -= 1
            elif not ignorable:
                out.append(bytes([int(hexa, 16)]).decode("cp1252", "replace"))
        elif plain:
            if curskip > 0:
                curskip -= 1
            elif not ignorable:
                out.append(plain)
    return "".join(out).encode("utf-16", "surrogatepass").decode("utf-16", "replace")


def write_text(body):
    try:
        text = body.decode("utf-8")
    except UnicodeDecodeError:
        return 415, "only text and images are accepted", "not text or image"
    text = text.lstrip("\ufeff")
    if "\0" in text:
        return 415, "only text and images are accepted", "binary"
    if not text:
        return 400, "nothing was sent", "empty text"
    rtf = None
    if text.lstrip().startswith("{\\rtf"):
        try:
            plain = rtf_to_text(text).rstrip("\r\n ")
        except Exception:
            plain = None
        if plain is not None:
            rtf, text = text, plain
            if not text:
                return 400, "nothing was sent", "empty rich text"
    text = text.replace("\r\n", "\n").replace("\r", "\n").replace("\n", "\r\n")
    drop_photos(False)  # text replaces any photos
    formats = {CF_UNICODETEXT: (text + "\0").encode("utf-16-le")}
    if rtf is not None:
        formats[CF_RTF] = rtf.encode("utf-8") + b"\0"
    clip_set(formats)
    return (200, "text on the laptop clipboard (%d characters)" % len(text),
            ("rich text " if rtf else "text ") + "%d chars" % len(text))


# ---------- images and photo sets ----------

state = {"held": None, "held_until": 0.0, "files": [], "stamp": "", "expires": 0.0, "delete_at": None,
         "last_image_done": 0.0, "last_image_caller": None}


def looks_like_image(b, ctype):
    if ctype.startswith("image/"):
        return True
    if len(b) < 12:
        return False
    return (b[:4] == b"\x89PNG" or b[:3] == b"\xff\xd8\xff" or b[:4] == b"GIF8"
            or b[:4] in (b"II\x2a\x00", b"MM\x00\x2a") or (b[:4] == b"RIFF" and b[8:12] == b"WEBP")
            or (len(b) >= 14 and b[:2] == b"BM" and int.from_bytes(b[2:6], "little") == len(b) and b[6:10] == bytes(4))
            or (b[:2] == bytes(2) and b[4:8] == b"ftyp"))


def ext_for(b):
    if b[:2] == b"\x89P":
        return ".png"
    if b[:2] == b"\xff\xd8":
        return ".jpg"
    if b[:3] == b"GIF":
        return ".gif"
    if b[:2] in (b"II", b"MM"):
        return ".tif"
    if b[:4] == b"RIFF":
        return ".webp"
    if b[:2] == b"BM":
        return ".bmp"
    if b[4:8] == b"ftyp":
        return ".heic"
    return ".img"


def save_photo(data):
    path = os.path.join(PHOTO_DIR, "iPhone photo %s %d%s" % (state["stamp"], len(state["files"]) + 1, ext_for(data)))
    with open(path, "wb") as f:
        f.write(data)
    state["files"].append(path)


def empty_photo_dir():
    try:
        names = os.listdir(PHOTO_DIR)
    except OSError:
        return
    for name in names:
        try:
            os.remove(os.path.join(PHOTO_DIR, name))
        except OSError:
            pass  # still open in another program; tried again at the next sweep and at start


def set_on_clipboard():
    """True while the files on the clipboard are still our set."""
    try:
        return state["files"][0] in clip_files()
    except OSError:
        return True  # clipboard busy: look again next time


def drop_photos(clear_clipboard):
    """Saved photos never pile up. They go when any of these happens:
       - the next thing arrives from the phone
       - the clipboard has held something else for photos_grace_seconds
       - photos_keep_minutes pass; the clipboard is cleared too if it still holds them
       - the receiver starts"""
    state["held"] = None
    if not state["files"]:
        return
    if clear_clipboard and set_on_clipboard():
        try:
            clip_clear()
        except OSError:
            pass
    log("photo set removed from disk (%d files)" % len(state["files"]))
    state["files"] = []
    state["delete_at"] = None
    empty_photo_dir()


def sweep():
    now = time.time()
    if state["held"] is not None and now >= state["held_until"]:
        state["held"] = None
    if state["files"]:
        if state["delete_at"] is None and not set_on_clipboard():
            state["delete_at"] = now + cfg["grace_seconds"]
            log("clipboard replaced; photo set goes in %g s" % cfg["grace_seconds"])
        if state["delete_at"] is not None and now >= state["delete_at"]:
            drop_photos(False)
        elif now >= state["expires"]:
            drop_photos(True)


def pending():
    return state["held"] is not None or bool(state["files"])


def write_image(body, follows):
    from PIL import Image, ImageOps
    Image.MAX_IMAGE_PIXELS = MAX_PIXELS
    img = Image.open(io.BytesIO(body))
    if img.width * img.height > MAX_PIXELS:
        raise ValueError("image is too large")
    img = ImageOps.exif_transpose(img)  # iPhone photos rely on EXIF orientation
    png = io.BytesIO()
    img.save(png, "PNG")
    bmp = io.BytesIO()
    img.convert("RGB").save(bmp, "BMP")
    formats = {CF_DIB: bmp.getvalue()[14:], CF_PNG: png.getvalue()}  # picture-only apps paste the latest photo

    join = follows and (state["held"] is not None or state["files"])
    if join and state["files"] and not set_on_clipboard():
        join = False  # something else was copied in between
    if join:
        try:
            os.makedirs(PHOTO_DIR, exist_ok=True)
            if not state["files"]:
                state["stamp"] = time.strftime("%Y%m%d-%H%M%S")
                save_photo(state["held"])
            save_photo(body)
        except OSError as e:
            log("could not save the photo set: " + type(e).__name__)
            join = False
    if join:
        formats[CF_HDROP] = hdrop_bytes(state["files"])  # Explorer and chat apps paste all the photos
    else:
        drop_photos(False)
    state["held"] = None
    clip_set(formats)

    size = "%dx%d" % img.size
    if join:
        state["expires"] = time.time() + cfg["keep_minutes"] * 60
        state["delete_at"] = None
        size += ", photo %d of a set" % len(state["files"])
    else:
        state["held"] = body
        state["held_until"] = time.time() + HOLD_SECONDS
    return size


# ---------- HTTP ----------

class Handler(BaseHTTPRequestHandler):
    server_version = "PhoneClipboard"
    sys_version = ""
    timeout = 60

    def log_message(self, *args):
        pass

    def caller(self):
        xff = self.headers.get("X-Forwarded-For")
        return xff.split(",")[0].strip() if xff else "local"

    def reply(self, status, text, kind=None):
        data = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if kind:
            self.send_header("X-Clip-Kind", kind)
        self.end_headers()
        if data:
            self.wfile.write(data)
        return status

    def handle_any(self):
        arrived = time.time()
        what = "%s %s from %s" % (self.command, self.path.split("?")[0], self.caller())
        status, summary = 500, ""
        try:
            status, summary = self.route(arrived)
        except Exception as e:  # nothing a request does may end the process
            summary = "error: " + type(e).__name__
            try:
                self.reply(500, "receiver error")
            except Exception:
                pass
        log("%s -> %d %s" % (what, status, summary))

    do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = do_PATCH = handle_any

    def route(self, arrived):
        if self.client_address[0] != "127.0.0.1":
            return self.reply(403, "forbidden"), "not loopback"
        # Tailscale Serve adds X-Forwarded-For with the caller's tailnet address.
        caller = self.caller()
        if caller != "local" and cfg["allow"] and caller.lower() not in cfg["allow"]:
            return self.reply(403, "this device is not allowed"), "caller not allowed"
        # "Bearer <token>"; the space is optional because some keyboards drop it when the value is typed.
        auth = (self.headers.get("Authorization") or "").strip()
        if auth[:6].lower() == "bearer":
            auth = auth[6:].strip()
        if not hmac.compare_digest(auth.encode("utf-8"), cfg["token"].encode("utf-8")):
            time.sleep(0.3)
            return self.reply(401, "unauthorized"), "bad token"

        path = self.path.split("?")[0].rstrip("/").lower()
        method = self.command.upper()
        if path == "/health":
            if method != "GET":
                return self.reply(405, "use GET"), ""
            return self.reply(200, "ok"), ""
        if path != "/clip":
            return self.reply(404, "not found"), ""

        if method == "GET":
            kind, data, mime, note = clip_read()
            summary = "%s %db%s" % (kind, len(data or b""), " (%s)" % note if note else "")
            self.send_response(204 if kind == "empty" else 200)
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Clip-Kind", kind)
            if kind != "empty":
                self.send_header("Content-Type", mime)
            self.send_header("Content-Length", str(len(data or b"")))
            self.end_headers()
            if data:
                self.wfile.write(data)
            return (204 if kind == "empty" else 200), summary

        if method in ("POST", "PUT"):
            try:
                length = int(self.headers.get("Content-Length", ""))
            except ValueError:
                return self.reply(411, "Content-Length is required"), "no length"
            if length > MAX_BODY:
                self.close_connection = True
                return self.reply(413, "too large (limit 40 MB)"), "too large"
            body = self.rfile.read(length) if length > 0 else b""
            if not body:
                return self.reply(400, "nothing was sent"), "empty body"
            ctype = (self.headers.get("Content-Type") or "").lower()
            if looks_like_image(body, ctype):
                # The phone sends several copied photos one straight after another.
                follows = (caller == state["last_image_caller"]
                           and arrived - state["last_image_done"] < SET_GAP_SECONDS)
                try:
                    done = write_image(body, follows)
                except Exception as e:
                    return (self.reply(415, "could not read that image; send it as JPEG or PNG"),
                            "unreadable image: " + type(e).__name__)
                status = self.reply(200, "image on the laptop clipboard (%s)" % done)
                state["last_image_done"] = time.time()
                state["last_image_caller"] = caller
                return status, "image %db -> %s" % (len(body), done)
            status, text, summary = write_text(body)
            return self.reply(status, text), summary

        return self.reply(405, "use GET or POST"), ""


def main():
    os.makedirs(DIR, exist_ok=True)
    trim_log()
    try:
        load_config()
    except Exception as e:
        log("config error: " + str(e))
        return 2
    for flag, key, kind in (("--port", "port", int), ("--keep-minutes", "keep_minutes", float), ("--grace-seconds", "grace_seconds", float)):
        if flag in sys.argv:  # overrides for testing
            cfg[key] = kind(sys.argv[sys.argv.index(flag) + 1])
    empty_photo_dir()  # nothing from an earlier run survives a restart
    try:
        server = HTTPServer(("127.0.0.1", cfg["port"]), Handler)
    except OSError as e:
        log("cannot listen on 127.0.0.1:%d: %s" % (cfg["port"], e))
        return 3
    log("started (python) on 127.0.0.1:%d%s" % (cfg["port"], ", tailnet callers limited to " + ", ".join(sorted(cfg["allow"]))
                                                 if cfg["allow"] else ", any tailnet caller with the token"))
    while True:
        # Wake every few seconds only while a photo is held or a set is on disk; otherwise sleep until a request.
        server.timeout = 5 if pending() else None
        server.handle_request()
        try:
            sweep()
            if not pending():
                empty_photo_dir()
        except Exception as e:
            log("sweep error: " + type(e).__name__)


if __name__ == "__main__":
    sys.exit(main())
