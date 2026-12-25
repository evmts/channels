"""Drawing and timing helpers. Frames are drawn at 2x and reduced, then piped to ffmpeg."""
import functools
import math
import pathlib
import subprocess

from PIL import Image, ImageDraw, ImageFont

W, H, FPS, SS = 1280, 720, 24, 2
HERE = pathlib.Path(__file__).parent
BG, PANEL, INK, MUTED, RULE = "#ffffff", "#f3f4f6", "#191919", "#666666", "#d5d8dd"
ALICE, BOB = "#257de0", "#f47230"  # validated categorical pair; ALICE doubles as the accent
CODE_HI = "#dceafb"
LEFT, RIGHT, CONTENT_BOTTOM = 64, 1216, 618
CAPTION_TOP = 634
CHARS_PER_SECOND, MIN_CUE = 17.6, 2.6

FONT_DIRS = ["/usr/share/fonts/opentype/inter", "/usr/share/fonts/truetype/jetbrains-mono", "/usr/share/fonts/truetype/dejavu"]
FACES = {
    "sans": ["Inter-Regular.otf", "DejaVuSans.ttf"],
    "semi": ["Inter-SemiBold.otf", "DejaVuSans-Bold.ttf"],
    "title": ["InterDisplay-Bold.otf", "DejaVuSans-Bold.ttf"],
    "mono": ["JetBrainsMono-Regular.ttf", "DejaVuSansMono.ttf"],
    "monob": ["JetBrainsMono-Bold.ttf", "DejaVuSansMono-Bold.ttf"],
}


@functools.lru_cache(None)
def font(face, size):
    for name in FACES[face]:
        for folder in FONT_DIRS:
            path = pathlib.Path(folder, name)
            if path.exists():
                kw = {} if "mono" not in face else {"layout_engine": ImageFont.Layout.BASIC}
                return ImageFont.truetype(str(path), size * SS, **kw)
    raise SystemExit(f"no font for {face}: install Inter and JetBrains Mono, or DejaVu")


def rgb(value):
    return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5))


def mix(a, b, p):
    a, b = rgb(a), rgb(b)
    return "#%02x%02x%02x" % tuple(round(x + (y - x) * p) for x, y in zip(a, b))


def ease(p):
    p = min(1.0, max(0.0, p))
    return 1 - (1 - p) ** 3


def width(text, face, size):
    return font(face, size).getlength(text) / SS


def wrap(text, face, size, limit):
    lines = [""]
    for word in text.split():
        trial = f"{lines[-1]} {word}".strip()
        if width(trial, face, size) > limit and lines[-1]:
            lines.append(word)
        else:
            lines[-1] = trial
    return lines


class Scene:
    """A drawing function plus its captions. Caption length sets the scene length."""

    def __init__(self, draw, *captions):
        captions = [c.replace("'", "’") for c in captions]
        self.draw, self.captions = draw, captions
        self.lengths = [math.ceil(max(MIN_CUE, len(c) / CHARS_PER_SECOND) * FPS) / FPS for c in captions]
        self.starts = [sum(self.lengths[:i]) for i in range(len(captions))]
        self.length = sum(self.lengths)


class Canvas:
    def __init__(self, scene, t):
        self.scene, self.t = scene, t
        self.image = Image.new("RGB", (W * SS, H * SS), BG)
        self.d = ImageDraw.Draw(self.image)
        self.boxes = []  # (text, x0, y0, x1, y1) for the layout check

    def cue(self, index, delay=0.0, span=0.6):
        """Eased 0..1 progress starting when caption `index` starts."""
        return ease((self.t - self.scene.starts[index] - delay) / span)

    def text(self, x, y, text, size=22, face="sans", color=INK, a=1.0, on=BG, anchor="la"):
        if a <= 0.02 or not text:
            return
        f = font(face, size)
        self.d.text((x * SS, y * SS), text, font=f, fill=mix(on, color, a), anchor=anchor)
        box = [v / SS for v in self.d.textbbox((x * SS, y * SS), text, font=f, anchor=anchor)]
        self.boxes.append((text, *box))

    def box(self, x0, y0, x1, y1, fill=None, outline=None, r=8, w=2, a=1.0, on=BG):
        if a <= 0.02 or x1 <= x0 or y1 <= y0:
            return
        self.d.rounded_rectangle([x0 * SS, y0 * SS, x1 * SS, y1 * SS], radius=min(r, (x1 - x0) / 2, (y1 - y0) / 2) * SS,
                                 fill=fill and mix(on, fill, a), outline=outline and mix(on, outline, a), width=w * SS)

    def line(self, points, color=INK, w=2, a=1.0, on=BG):
        if a > 0.02:
            self.d.line([(x * SS, y * SS) for x, y in points], fill=mix(on, color, a), width=round(w * SS), joint="curve")

    def dot(self, x, y, r, color, a=1.0, on=BG):
        if a > 0.02:
            self.d.ellipse([(x - r) * SS, (y - r) * SS, (x + r) * SS, (y + r) * SS], fill=mix(on, color, a))

    def arrow(self, x0, y0, x1, y1, color=INK, a=1.0, p=1.0, w=2):
        """Straight arrow drawn up to fraction p of its length."""
        x, y = x0 + (x1 - x0) * p, y0 + (y1 - y0) * p
        if a <= 0.02 or p <= 0.02:
            return
        angle, head = math.atan2(y1 - y0, x1 - x0), 11
        self.line([(x0, y0), (x - math.cos(angle) * 6, y - math.sin(angle) * 6)], color, w, a)
        self.d.polygon([(x * SS, y * SS)] + [((x - head * math.cos(angle + s)) * SS, (y - head * math.sin(angle + s)) * SS)
                                             for s in (0.45, -0.45)], fill=mix(BG, color, a))

    def heading(self, text):
        self.text(LEFT, 40, text, 36, "title")

    def source(self, text):
        self.text(LEFT, 592, text, 16, "sans", MUTED)

    def code(self, x, y, first, lines, size=18, step=28, active=(), right=RIGHT, a=1.0):
        """Numbered source lines on a panel; `active` maps line number -> highlight strength."""
        active = dict(active)
        self.box(x, y, right, y + step * len(lines) + 24, PANEL, r=10, a=a)
        for i, line in enumerate(lines):
            n, top = first + i, y + 12 + i * step
            if active.get(n, 0) > 0.02:
                self.box(x + 6, top, right - 6, top + step, CODE_HI, r=4, a=active[n], on=PANEL)
            comment = line.strip().startswith("//")
            under = mix(PANEL, CODE_HI, active.get(n, 0))
            self.text(x + 58, top + step / 2, str(n), size - 2, "mono", MUTED, a, under, "rm")
            self.text(x + 78, top + step / 2, line, size, "mono", MUTED if comment else INK, a, under, "lm")


def frame(scene, t, last_of_video=False):
    c = Canvas(scene, t)
    scene.draw(c)
    # Short dissolve through white between scenes; captions stay solid.
    fade = 1.0 if last_of_video else min(1.0, (scene.length - t) / 0.25)
    if fade < 1:
        c.image = Image.blend(Image.new("RGB", c.image.size, BG), c.image, max(0, fade))
        c.d = ImageDraw.Draw(c.image)
    content = list(c.boxes)
    index = max(i for i, s in enumerate(scene.starts) if t >= s - 1e-6)
    c.d.rectangle([0, CAPTION_TOP * SS, W * SS, H * SS], fill=INK)
    lines = wrap(scene.captions[index], "semi", 25, 1100)
    middle = (CAPTION_TOP + H) / 2
    for i, line in enumerate(lines):
        c.text(W / 2, middle + (i - (len(lines) - 1) / 2) * 34, line, 25, "semi", "#ffffff", on=INK, anchor="mm")
    return c.image.reduce(SS), content, c.boxes[len(content):], index


def cues(scenes):
    out, base = [], 0.0
    for scene in scenes:
        for text, start, length in zip(scene.captions, scene.starts, scene.lengths):
            out.append((base + start, base + start + length, text))
        base += scene.length
    return out


def stamp(s):
    ms = round(s * 1000)
    return f"{ms // 3600000:02}:{ms // 60000 % 60:02}:{ms // 1000 % 60:02}.{ms % 1000:03}"


def write_vtt(scenes, path):
    blocks = [f"{i}\n{stamp(a)} --> {stamp(b)}\n{text}" for i, (a, b, text) in enumerate(cues(scenes), 1)]
    path.write_text("WEBVTT\n\n" + "\n\n".join(blocks) + "\n", encoding="utf-8")


def render(scenes, path, title):
    command = ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
               "-an", "-c:v", "libx264", "-threads", "1", "-x264-params", "threads=1", "-preset", "medium", "-crf", "18",
               "-pix_fmt", "yuv420p", "-metadata", f"title={title}", "-movflags", "+faststart", str(path)]
    process = subprocess.Popen(command, stdin=subprocess.PIPE)
    for scene in scenes:
        for n in range(round(scene.length * FPS)):
            process.stdin.write(frame(scene, n / FPS, scene is scenes[-1])[0].tobytes())
    process.stdin.close()
    if process.wait():
        raise SystemExit("ffmpeg failed")
