"""Check facts, layout, captions and (if rendered) the MP4s: python3 checks.py [--out DIR]"""
import argparse
import json
import pathlib
import re
import subprocess

from PIL import Image, ImageChops, ImageStat

import kit
from scenes import BENCH, CHANNEL_ID, CODE, FACTS, RUN, STEPS, TESTS, VIDEOS

REPO = kit.HERE.parents[2]
MASK = (1 << 64) - 1


def keccak256(data):
    """Independent of the repository's implementation; checks the channel ID shown on screen."""
    rotl = lambda v, n: ((v << n % 64) | (v >> (64 - n % 64))) & MASK
    data = bytearray(data) + b"\x01"
    data += bytes(-len(data) % 136)
    data[-1] |= 0x80
    s = [[0] * 5 for _ in range(5)]
    for block in range(0, len(data), 136):
        for i in range(17):
            s[i % 5][i // 5] ^= int.from_bytes(data[block + 8 * i:block + 8 * i + 8], "little")
        lfsr = 1
        for _ in range(24):
            c = [s[x][0] ^ s[x][1] ^ s[x][2] ^ s[x][3] ^ s[x][4] for x in range(5)]
            d = [c[x - 1] ^ rotl(c[(x + 1) % 5], 1) for x in range(5)]
            s = [[s[x][y] ^ d[x] for y in range(5)] for x in range(5)]
            x, y, now = 1, 0, s[1][0]
            for t in range(24):
                x, y = y, (2 * x + 3 * y) % 5
                now, s[x][y] = s[x][y], rotl(now, (t + 1) * (t + 2) // 2)
            for y in range(5):
                row = [s[x][y] for x in range(5)]
                for x in range(5):
                    s[x][y] = row[x] ^ (~row[(x + 1) % 5] & row[(x + 2) % 5] & MASK)
            for j in range(7):
                if lfsr & 1:
                    s[0][0] ^= 1 << ((1 << j) - 1)
                lfsr = (lfsr << 1) ^ (0x171 if lfsr & 0x80 else 0)
    return b"".join(s[i][0].to_bytes(8, "little") for i in range(4))


def packed_id(nonce):
    return keccak256(b"\xaa" * 20 + b"\xbb" * 20 + nonce.to_bytes(8, "big") + bytes(20) + (86400).to_bytes(4, "big")).hex()


def check_facts():
    assert keccak256(b"").hex().startswith("c5d2460186f7233c")
    assert packed_id(42) == CHANNEL_ID and packed_id(43) != CHANNEL_ID
    assert sum(n for _, n in FACTS["commits_by_day"]) == FACTS["commits_total"] == 76
    assert len(STEPS) == 10 and RUN[-2][1:] == ["alice Complete", "bob Complete", "same id true", "deposited 3000"]
    assert RUN[-1] == ["stray event", "WrongChannel"] and "47/47 tests passed" in TESTS
    assert [round(us, 2) for _, us in BENCH[:1]] == [0.16] and round(BENCH[3][1]) == 140
    source = REPO / "src"
    if not (source / "root.zig").exists():
        return print("facts ok (source comparison skipped: not inside the repository)")
    for key in ("deposit", "turn", "tx"):
        item = CODE[key]
        actual = (REPO / item["file"]).read_text().splitlines()[item["first"] - 1:][:len(item["lines"])]
        assert actual == item["lines"], f"{item['file']} no longer matches the excerpt from {CODE['sha'][:7]}"
    tests = re.findall(r"^test .*", "\n".join(p.read_text() for p in sorted(source.rglob("*.zig"))), re.M)
    assert len(tests) == FACTS["tests"]["total"], len(tests)
    assert sum("STUB" in t or "PLACEHOLDER" in t for t in tests) == FACTS["tests"]["stub_or_placeholder"]
    print("facts and source excerpts ok")


def check_layout(name, scenes):
    for number, scene in enumerate(scenes):
        t = 0.0
        while t < scene.length:
            _, content, caption, _ = kit.frame(scene, t)
            assert len(caption) <= 2
            for boxes, bounds in ((content, (40, 20, 1240, 624)), (caption, (40, kit.CAPTION_TOP, 1240, kit.H))):
                for i, (text, *a) in enumerate(boxes):
                    where = f"{name} scene {number + 1} at {t:.2f}s: {text!r}"
                    assert a[0] >= bounds[0] and a[1] >= bounds[1] and a[2] <= bounds[2] and a[3] <= bounds[3], f"outside: {where}"
                    for other, *b in boxes[i + 1:]:
                        assert a[2] <= b[0] or b[2] <= a[0] or a[3] <= b[1] or b[3] <= a[1], f"overlap: {where} / {other!r}"
            t += 0.5


def check_captions(name, scenes):
    cues, end = kit.cues(scenes), 0.0
    for start, stop, text in cues:
        assert abs(start - end) < 1e-6 and len(text) / (stop - start) <= 18
        end = stop
    assert 45 <= end <= 90, f"{name} runs {end:.1f}s"
    expected = [f"{kit.stamp(a)} --> {kit.stamp(b)}\n{text}" for a, b, text in cues]
    blocks = (kit.HERE / "captions" / f"{name}.vtt").read_text().strip().split("\n\n")
    assert blocks[0] == "WEBVTT" and [b.split("\n", 1)[1] for b in blocks[1:]] == expected, "VTT is stale: render again"
    return cues, end


def check_movie(path, scenes, cues, end):
    probe = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", path]))
    [stream] = probe["streams"]  # exactly one stream, so no audio
    assert (stream["codec_type"], stream["width"], stream["height"], stream["r_frame_rate"]) == ("video", 1280, 720, "24/1")
    assert int(stream["nb_frames"]) == round(end * kit.FPS) and abs(float(probe["format"]["duration"]) - end) < 0.05
    subprocess.run(["ffmpeg", "-v", "error", "-threads", "1", "-i", path, "-f", "null", "-"], check=True)
    where = [(s, i) for s in scenes for i in range(len(s.captions))]
    for (start, stop, text), (scene, i) in zip(cues, where):
        middle = (stop - start) / 2
        raw = subprocess.check_output(["ffmpeg", "-v", "error", "-threads", "1", "-ss", f"{start + middle:.3f}", "-i", path,
                                       "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
        shown = Image.frombytes("RGB", (kit.W, kit.H), raw)
        wanted = kit.frame(scene, scene.starts[i] + middle)[0]
        band = (0, kit.CAPTION_TOP, kit.W, kit.H)
        difference = max(ImageStat.Stat(ImageChops.difference(shown.crop(band), wanted.crop(band))).mean)
        assert difference < 4, f"{path}: burned caption differs: {text!r} ({difference:.1f})"
    return pathlib.Path(path).stat().st_size


parser = argparse.ArgumentParser()
parser.add_argument("--out", type=pathlib.Path, default=kit.HERE / "out")
args = parser.parse_args()
check_facts()
for name, (_, scenes) in VIDEOS.items():
    check_layout(name, scenes)
    cues, end = check_captions(name, scenes)
    movie = args.out / f"{name}.mp4"
    result = f"mp4 ok, {check_movie(str(movie), scenes, cues, end):,} bytes" if movie.exists() else "mp4 not rendered"
    print(f"{name}: {end:.2f}s, {len(cues)} captions, layout ok, {result}")
