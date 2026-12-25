# Channels in three short videos

Silent, captioned 1280x720 videos at 24 fps. Captions are burned into the picture and also written to `captions/*.vtt`.

| Video | Length | Subject |
|---|---|---|
| `state` | 88.8 s | Project activity, what is built, adoption data, comparable projects |
| `product` | 70.3 s | Fund a two-party channel and check that it worked |
| `engineering` | 89.7 s | One `deposit_detected` event traced through the source |

## Render and check

```sh
cd experiments/videos/channels
python3 render.py            # all three into out/; or name one, e.g. render.py state
python3 checks.py            # facts, layout, captions, MP4s
python3 render.py --stills   # contact sheet with one frame per caption
```

Needs Python 3.10+, Pillow, ffmpeg with libx264, and the Inter and JetBrains Mono fonts (DejaVu is the fallback, and may
change the layout; `checks.py` reports overlaps). Rendered here with Pillow 13.0.0 and ffmpeg 6.1. Each encode uses one thread.

`scenes.py` holds the scenes and captions, `kit.py` the drawing and timing. A caption's length sets how long it stays up.

## The example

```sh
cd experiments/videos/channels/example
zig build run                                        # data/run.txt
zig build run -Doptimize=ReleaseFast -- bench        # data/bench.txt
```

Needs Zig 0.17.1. It drives the repository's `DirectFundObjective` for Alice and Bob. The repository has no engine yet, so
the example's loop turns side effects into the next events. Signatures inside DirectFund and the deposit call data are mocks,
and there is no chain. `bench` columns are name, 10th percentile, median and 90th percentile, in nanoseconds per call.

## Sources

All read on 2026-12-25. Repository files are at `5135da8f73c1d7d03385bed87fd1f09ff96d6149` (committed 2026-12-18).

| Claim | Source |
|---|---|
| Commits per day, 76 in total | `git log --format=%ad --date=short` on main (author dates) |
| Phase list, intended uses, no listed users | `README.md` |
| Event store commented out | `src/root.zig:6-11` |
| 47 of 47 tests pass, 4 are stubs or placeholders | `zig build test --summary all`, run 2026-12-25; test names in `src/` |
| Private package | `package.json` |
| No tags or pull request refs | `git ls-remote https://github.com/evmts/channels.git` |
| Goal of 10K+ monthly players | `docs/prd.md`, Success Metrics |
| Commits since 2025-01-01 and latest commit, per project | `git rev-list --count --since=2025-01-01T00:00:00Z HEAD` (committer dates) on each default branch; repositories and HEADs in `data/facts.json` |
| 1,402 downloads of `@erc7824/nitrolite` in a month | <https://registry.npmjs.org/-/v1/search?text=nitrolite>, `downloads.monthly`, 2026-12-25T06:03:44Z |
| Code excerpts | `src/objectives/directfund.zig` lines 178-190, 256-264, 314-324, copied to `data/excerpts.json` |
| Channel ID | `data/run.txt`, recomputed in `checks.py` with a separate Keccak-256 |
| Timings | `data/bench.txt`: 301 samples each on one shared 2.1 GHz Xeon sandbox. Indicative only |

Unavailable: GitHub stars, forks and pull request pages (the sandbox refused the GitHub API and web pages), and any count of
users or deployments. The six compared repositories were chosen by hand, and commit counts show activity, not adoption.

## Updating

If main moves, `checks.py` fails when an excerpt no longer matches the source. Refresh `data/`, then the line numbers and
captions in `scenes.py`, then render again.
