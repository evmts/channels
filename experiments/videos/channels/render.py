"""Render the videos: python3 render.py [state|product|engineering ...] [--out DIR] [--stills]"""
import argparse
import pathlib

from PIL import Image

import kit
from scenes import VIDEOS

parser = argparse.ArgumentParser()
parser.add_argument("names", nargs="*", help="videos to render; default is all three")
parser.add_argument("--out", type=pathlib.Path, default=kit.HERE / "out")
parser.add_argument("--stills", action="store_true", help="write a contact sheet of every caption instead of the MP4")
args = parser.parse_args()
args.out.mkdir(parents=True, exist_ok=True)

for name in args.names or VIDEOS:
    title, scenes = VIDEOS[name]
    if args.stills:
        shots = [kit.frame(s, s.starts[i] + s.lengths[i] - 0.3)[0].resize((960, 540)) for s in scenes for i in range(len(s.captions))]
        sheet = Image.new("RGB", (1930, 550 * -(-len(shots) // 2)), "#888888")
        for i, shot in enumerate(shots):
            sheet.paste(shot, (i % 2 * 970, i // 2 * 550))
        sheet.save(args.out / f"{name}-stills.png")
    else:
        kit.write_vtt(scenes, kit.HERE / "captions" / f"{name}.vtt")
        kit.render(scenes, args.out / f"{name}.mp4", title)
    print(name, f"{sum(s.length for s in scenes):.2f}s")
