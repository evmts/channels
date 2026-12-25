"""The three videos: each is a title and a list of scenes. All figures come from data/."""
import datetime
import json
import math

from kit import ALICE, BG, BOB, HERE, INK, LEFT, MUTED, PANEL, RIGHT, RULE, Scene, mix

FACTS = json.loads((HERE / "data/facts.json").read_text())
CODE = json.loads((HERE / "data/excerpts.json").read_text())
SHORT = FACTS["sha"][:7]
RUN = [[p.strip() for p in line.split("|")] for line in (HERE / "data/run.txt").read_text().splitlines()]
STEPS = [row for row in RUN if row[0].isdigit()]
CHANNEL_ID = RUN[0][1]
BENCH = [(row[0], int(row[2]) / 1000) for row in ([p.strip() for p in line.split("|")]
                                                  for line in (HERE / "data/bench.txt").read_text().splitlines())]
TESTS = (HERE / "data/test-summary.txt").read_text().strip()


def nice(day):
    d = datetime.date.fromisoformat(day)
    return f"{d.day} {d:%b %Y}"


def party(c, x, y, name, color, a=1.0):
    c.dot(x, y, 30, color, a)
    c.text(x, y, name[0], 26, "semi", "#ffffff", a, color, "mm")
    c.text(x, y + 52, name, 20, "semi", INK, a, anchor="mm")


# ---------------------------------------------------------------- State

def state_title(c):
    c.text(LEFT, 120, "Channels: a tested core,", 58, "title")
    c.text(LEFT, 190, "no measured users yet", 58, "title")
    c.text(LEFT, 280, f"github.com/evmts/channels at {SHORT}, read {nice(FACTS['read_on'])}", 22, "mono", MUTED)
    party(c, 340, 450, "Alice", ALICE)
    party(c, 940, 450, "Bob", BOB)
    c.line([(386, 450), (894, 450)], RULE, 3)
    phase = (c.t * 0.55) % 2  # signed updates passing back and forth
    going = phase < 1
    p = phase % 1
    x = 396 + 488 * (p if going else 1 - p)
    c.box(x - 17, 438, x + 17, 462, ALICE if going else BOB, r=5, a=min(1, p * 8, (1 - p) * 8))


def state_purpose(c):
    c.heading("Many updates, two visits to the chain")
    top, bottom = 150, 540
    for x, name, color in ((200, "Alice", ALICE), (620, "Bob", BOB)):
        c.text(x, 118, name, 22, "semi", anchor="mm")
        c.line([(x, top), (x, bottom)], color, 3)
    for y, label, at in ((175, "Open: deposits on chain", 0), (515, "Close: final result on chain", 0)):
        a = c.cue(at, 0.4 if y < 300 else 3.6)
        c.box(180, y - 18, 640, y + 18, INK, r=6, a=a)
        c.text(410, y, label, 18, "semi", "#ffffff", a, INK, "mm")
    for i in range(7):
        y, p = 225 + i * 42, c.cue(0, 1.0 + i * 0.35, 0.4)
        ends = (206, 614) if i % 2 == 0 else (614, 206)
        c.arrow(ends[0], y, ends[1], y, ALICE if i % 2 == 0 else BOB, p=p)
    c.text(740, 176, "Uses named in the README", 24, "semi", a=c.cue(1))
    for i, use in enumerate(("Onchain games", "Farcaster frames", "Live event betting", "Shared editing sessions")):
        a = c.cue(1, 0.3 + i * 0.35)
        c.dot(750, 236 + i * 44, 5, ALICE, a)
        c.text(772, 236 + i * 44, use, 22, a=a, anchor="lm")
    a = c.cue(2)
    c.text(740, 446, "Projects listed as using it today", 24, "semi", a=a)
    c.text(740, 492, "None", 30, "title", a=a)
    c.source(f"README.md at {SHORT}, read {nice(FACTS['read_on'])}")


def state_activity(c):
    c.heading("74 of 76 commits landed in two days")
    rows = [160, 230, 420, 490]
    for i, (y, (day, n)) in enumerate(zip(rows, FACTS["commits_by_day"])):
        a = c.cue(0, 0.2 + 0.5 * i) if i < 2 else c.cue(2, 0.4 * (i - 2))
        c.text(236, y, nice(day), 20, a=a, anchor="rm")
        end = 256 + 860 * n / 69 * a
        c.box(256, y - 18, end, y + 18, ALICE, r=4, a=a)
        c.text(end + 12, y, str(n), 22, "semi", a=a, anchor="lm")
        if i > 1:
            c.text(end + 44, y, ("Upgrade to Zig 0.17.1", "Refresh npm dependencies")[i - 2], 20, color=MUTED, a=a, anchor="lm")
    c.line([(256, 130), (256, 520)], RULE, 2)
    a = c.cue(1)
    c.box(236, 288, 276, 362, BG, a=a)
    for y in (300, 325, 350):
        c.dot(256, y, 3, MUTED, a)
    days = (datetime.date(2026, 12, 8) - datetime.date(2025, 11, 9)).days
    c.text(296, 325, f"{days} days until the next commit on main", 22, "semi", a=a, anchor="lm")
    c.source(f"Commits per author date, git log of main at {SHORT}, read {nice(FACTS['read_on'])}")


PHASES = ["Event sourcing", "State, signatures", "DirectFund", "Durable storage", "DirectDefund", "P2P network",
          "Chain service", "Consensus channels", "Virtual fund", "Payments", "WASM derivation", "Hardening"]


def state_phases(c):
    c.heading("Three of twelve planned phases have code")
    notes = {0: ("Event types only", c.cue(1)), 1: ("Built", c.cue(2)), 2: ("Built, with mocks", c.cue(2, 0.4))}
    for i, name in enumerate(PHASES):
        x, y = LEFT + (i % 4) * 292, 120 + (i // 4) * 116
        note, a = notes.get(i, ("No code yet", 0))
        light = {0: "#dceafb"}.get(i, "#c3dcf9")
        fill = mix(PANEL, light, a) if i < 3 else PANEL
        c.box(x, y, x + 276, y + 100, fill)
        c.text(x + 16, y + 16, f"{i + 1}. {name}", 20, "semi", on=fill, color=INK if i < 3 else MUTED)
        c.text(x + 16, y + 56, note, 18, on=fill, a=a if i < 3 else 1, color=INK if i < 3 else MUTED)
    a = c.cue(2, 1.0)
    c.text(LEFT, 494, "47 of 47", 38, "title", a=a)
    c.text(LEFT + 186, 494, "tests passed on Zig 0.17.1", 22, a=a)
    c.text(LEFT + 186, 526, "4 of them are stubs or placeholders", 20, color=MUTED, a=a)
    c.source(f"README.md, src/root.zig:6-11 and src/ at {SHORT}; tests run {nice(FACTS['read_on'])}")


def state_adoption(c):
    c.heading("What adoption data exists")
    rows = [("GitHub stars and forks", "Unavailable", "GitHub API refused in this sandbox", 0),
            ("Active users", "Unavailable", "No figure in the README", 0),
            ("Package downloads", "Unavailable", "package.json is marked private", 1),
            ("Tagged releases", "0", "git ls-remote shows only main", 1),
            ("Monthly players", "Goal: 10K+", "Target in docs/prd.md, not a result", 2)]
    for x, label in ((LEFT, "Measure"), (430, "Value"), (720, "Where that comes from")):
        c.text(x, 122, label, 18, "semi", MUTED)
    c.line([(LEFT, 154), (RIGHT, 154)], INK, 2)
    for i, (name, value, why, at) in enumerate(rows):
        y, a = 194 + i * 76, c.cue(at, 0.3 * (i % 2))
        c.text(LEFT, y, name, 23, "semi", a=a, anchor="lm")
        c.text(430, y, value, 25, "title", MUTED if value == "Unavailable" else INK, a, anchor="lm")
        c.text(720, y, why, 20, color=MUTED, a=a, anchor="lm")
        c.line([(LEFT, y + 38), (RIGHT, y + 38)], RULE, 1, a)
    c.source(f"Repository files at {SHORT} and git ls-remote, read {nice(FACTS['read_on'])}")


def state_peers(c):
    c.heading("Half of the six repositories compared are quiet")
    c.text(400, 116, "Commits since 1 Jan 2025", 18, "semi", MUTED)
    c.text(1040, 116, "Latest commit", 18, "semi", MUTED)
    c.line([(400, 146), (400, 552)], RULE, 2)
    at = {801: 2, 76: 0, 64: 1, 0: 0}
    for i, peer in enumerate(FACTS["peers"]):
        y, n = 180 + i * 68, peer["since_2025"]
        a = c.cue(at[n], 0.15 * i)
        mine = peer["repo"] == "evmts/channels"
        c.text(384, y, peer["repo"], 19, "semi" if mine else "sans", anchor="rm")
        end = 402 + 540 * n / 801 * a
        c.box(402, y - 17, end, y + 17, ALICE if mine else "#8a9099", r=4)
        c.text(end + 12, y, str(n), 22, "semi", a=a, anchor="lm")
        c.text(1040, y, nice(peer["last"]), 20, color=INK if n else MUTED, a=a, anchor="lm")
    c.source(f"git log of each default branch, read {nice(FACTS['read_on'])}. npm figure: registry search API, same day.")


def state_close(c):
    c.heading("What would change this picture")
    items = [("The event store returns to the build", "Commented out in src/root.zig today", 1),
             ("Channel funding signs with real keys", "signState returns fixed bytes today", 1),
             ("Someone outside the project ships on it", "The README lists no such project today", 1)]
    for i, (head, now, at) in enumerate(items):
        y, a, b = 160 + i * 124, c.cue(0, i * 0.4), c.cue(at, i * 1.2)
        c.box(LEFT, y - 6, LEFT + 6, y + 70, ALICE, r=3, a=a)
        c.text(LEFT + 30, y - 4, head, 28, "semi", a=a)
        c.text(LEFT + 30, y + 40, now, 21, color=MUTED, a=b)
    c.source(f"src/root.zig:7-11, src/objectives/directfund.zig:302-312 and README.md at {SHORT}")


STATE = [
    Scene(state_title,
          "Channels is a state channel library written in Zig, from the evmts organisation on GitHub.",
          "This is where it stands on 25 December 2026, from sources anyone can recheck."),
    Scene(state_purpose,
          "A state channel lets known parties open once on chain, then trade signed updates directly.",
          "The README aims it at short, busy sessions like games, live betting and shared editing.",
          "Those are intended uses. The README lists no project running on it today."),
    Scene(state_activity,
          "Main holds 76 commits, and 74 of them landed on 8 and 9 November 2025.",
          "Then nothing for almost 13 months.",
          "December 2026 brought two upkeep commits: a Zig upgrade and an npm refresh."),
    Scene(state_phases,
          "The plan has twelve phases. Code exists for the first three.",
          "Phase 1 has its 20 event types, but the event store is commented out for now.",
          "Phases 2 and 3 cover signed states and channel funding, and the test suite passes."),
    Scene(state_adoption,
          "Adoption data is thin. Stars, forks and user counts stay marked unavailable.",
          "The package is private and nothing is tagged, so there are no downloads to count.",
          "The planning document aims for over 10,000 monthly players. That is a goal."),
    Scene(state_peers,
          "Of six open repositories compared, three have had no commits since the end of 2023.",
          "go-perun still moves slowly, with 64 commits since January 2025.",
          "Nitrolite is the busy one, and npm counts 1,402 downloads of it in the past month.",
          "Commits measure effort and not use, so read this as who is still building."),
    Scene(state_close,
          "Three things would change this picture.",
          "A working event store, real signatures in the funding step, and an outside user.",
          "Until then, treat Channels as an early prototype with a working core."),
]


# ---------------------------------------------------------------- Product

def product_title(c):
    c.text(LEFT, 120, "Fund a two-party channel", 58, "title")
    c.text(LEFT, 190, "and check that it worked", 58, "title")
    c.text(LEFT, 280, f"evmts/channels at {SHORT}, Zig 0.17.1", 22, "mono", MUTED)
    party(c, 300, 450, "Alice", ALICE)
    party(c, 980, 450, "Bob", BOB)
    c.box(540, 400, 740, 500, PANEL, INK, r=10)
    total = 0
    for x0, x1, color, amount, at in ((346, 530, ALICE, 1000, 0.8), (934, 750, BOB, 2000, 1.9)):
        c.arrow(x0, 450, x1, 450, color, p=c.cue(0, at, 0.9))
        c.text((x0 + x1) / 2, 428, str(amount), 20, "semi", a=c.cue(0, at), anchor="mm")
        total += amount if c.cue(0, at, 0.9) > 0.98 else 0
    c.text(640, 432, "Channel", 20, "semi", on=PANEL, anchor="mm")
    c.text(640, 468, str(total), 28, "title", on=PANEL, anchor="mm")


def terminal(c, x, y, right, bottom):
    c.box(x, y, right, bottom, PANEL, r=10)


def product_setup(c):
    c.heading("Start with a passing build")
    terminal(c, LEFT, 130, RIGHT, 400)
    rows = [("$ zig version", True, 0, 0.3), ("0.17.1", False, 0, 1.0),
            ("$ zig build test --summary all", True, 0, 2.0), (TESTS, False, 1, 0.0)]
    for i, (line, typed, at, delay) in enumerate(rows):
        p = c.cue(at, delay, 0.9 if typed else 0.3)
        shown = line[:math.ceil(len(line) * p)] if typed else line
        c.text(LEFT + 28, 168 + i * 56, shown, 23, "monob" if typed else "mono", a=1 if typed else p, on=PANEL, anchor="lm")
    a = c.cue(1, 0.5)
    c.text(LEFT, 440, "What the 47 cover", 22, "semi", a=a)
    c.text(LEFT, 476, "Channel IDs, state hashes, signatures, event types and the funding flow.", 21, color=MUTED, a=a)
    c.text(LEFT, 508, "Four are stubs or placeholders that always pass.", 21, color=MUTED, a=a)
    c.source(f"Captured output, run {nice(FACTS['read_on'])}. The first build downloads the pinned Voltaire dependency.")


def product_input(c):
    c.heading("Input: who is in, and who puts in what")
    fields = [("participants", "alice 0xAA…, bob 0xBB…"), ("channel_nonce", "42"), ("app_definition", "0x00…"),
              ("challenge_duration", "86400 seconds")]
    c.text(LEFT, 128, "FixedPart", 24, "monob")
    for i, (key, value) in enumerate(fields):
        y, a = 190 + i * 54, c.cue(0, 0.3 + i * 0.3)
        hot = c.cue(2) if key == "channel_nonce" else 0
        fill = mix(BG, "#dceafb", hot)
        c.box(LEFT - 10, y - 22, 600, y + 22, fill, r=6, a=hot)
        c.text(LEFT, y, key, 20, "mono", MUTED, a, fill, "lm")
        c.text(LEFT + 246, y, value, 20, "mono", INK, a, fill, "lm")
    c.text(680, 128, "Outcome", 24, "monob", a=c.cue(1))
    for i, (name, amount, color) in enumerate((("Alice", 1000, ALICE), ("Bob", 2000, BOB))):
        y, a = 200 + i * 86, c.cue(1, 0.3 + i * 0.5)
        c.text(680, y, name, 22, "semi", a=a, anchor="lm")
        c.box(760, y - 20, 760 + 360 * amount / 2000 * a, y + 20, color, r=4, a=a)
        c.text(772 + 360 * amount / 2000 * a, y, str(amount), 22, "semi", a=a, anchor="lm")
    a = c.cue(2, 0.3)
    c.text(LEFT, 440, "Resulting channel ID", 22, "semi", a=a)
    c.text(LEFT, 476, CHANNEL_ID, 23, "mono", a=a)
    c.source("experiments/videos/channels/example/fund_channel.zig. Amounts are test units of a dummy asset.")


def product_run(c):
    c.heading("Run it: ten events, one at a time")
    terminal(c, LEFT, 104, RIGHT, 512)
    command = "$ cd experiments/videos/channels/example && zig build run"
    p = c.cue(0, 0.2, 1.4)
    c.text(LEFT + 24, 130, command[:math.ceil(len(command) * p)], 19, "monob", on=PANEL, anchor="lm")
    for x, label in ((88, "#"), (130, "party"), (230, "event"), (480, "waiting for"), (740, "side effect")):
        c.text(x, 164, label, 17, "semi", MUTED, c.cue(0, 1.6), PANEL, "lm")
    # step number -> (caption index, delay)
    when = {1: (1, 0), 2: (1, 0.7), 3: (2, 0), 4: (2, 0.7), 5: (3, 0), 6: (3, 0.8), 7: (4, 0), 8: (4, 0.7), 9: (5, 0), 10: (5, 0.7)}
    current = max((at for at, d in when.values() if c.cue(at) > 0), default=0)
    paid = 0
    for i, (n, who, event, waiting, effect) in enumerate(STEPS):
        at, delay = when[int(n)]
        a, y = c.cue(at, delay, 0.35), 196 + i * 32
        fill = mix(PANEL, "#dceafb", a if at == current else 0)
        c.box(LEFT + 12, y - 15, RIGHT - 12, y + 15, fill, r=4, a=a, on=PANEL)
        c.text(88, y, n, 18, "mono", MUTED, a, fill, "lm")
        c.dot(137, y, 6, ALICE if who == "alice" else BOB, a, fill)
        c.text(150, y, who, 18, "mono", INK, a, fill, "lm")
        c.text(230, y, event, 18, "mono", INK, a, fill, "lm")
        c.text(480, y, waiting, 18, "mono", INK, a, fill, "lm")
        c.text(740, y, effect, 18, "monob", INK, a, fill, "lm")
        if effect.startswith("submit_tx"):
            paid += int(effect.split()[1]) * a
    c.text(LEFT, 552, "Deposited", 20, "semi", anchor="lm")
    c.box(190, 540, 990, 564, PANEL, r=4)
    first = min(paid, 1000)
    c.box(190, 540, 190 + 800 * first / 3000, 564, ALICE, r=4)
    c.box(192 + 800 * first / 3000, 540, 190 + 800 * paid / 3000, 564, BOB, r=4)
    c.text(1010, 552, f"{round(paid)} of 3000", 20, "semi", anchor="lm")
    c.source(f"Captured output, run {nice(FACTS['read_on'])}")


def product_checks(c):
    c.heading("Four signs that it worked")
    final, stray = RUN[-2], RUN[-1]
    rows = [("Both sides finished", f"{final[1]}, {final[2]}", 0, 0.3), ("Same channel on both sides", final[3], 0, 2.6),
            ("All money accounted for", final[4], 1, 0.0), ("Wrong channel is refused", f"{stray[0]}: {stray[1]}", 1, 2.0)]
    for i, (name, got, at, delay) in enumerate(rows):
        y, a = 160 + i * 98, c.cue(at, delay)
        c.box(LEFT, y - 34, RIGHT, y + 34, PANEL, a=a)
        c.line([(92, y), (102, y + 10), (122, y - 12)], "#008a17", 4, a, PANEL)
        c.text(150, y, name, 24, "semi", a=a, on=PANEL, anchor="lm")
        c.text(620, y, got, 21, "mono", a=a, on=PANEL, anchor="lm")
    c.source(f"Last two lines of the captured output, run {nice(FACTS['read_on'])}")


def product_limits(c):
    c.heading("What this run does not prove")
    rows = [("Signature on each state", "32 bytes of AA, 32 of BB, fixed", "directfund.zig:302-312", 0),
            ("Deposit call data", "the text “mock_deposit_call”", "directfund.zig:314-324", 0),
            ("Message delivery", "a loop in the example", "fund_channel.zig", 1),
            ("Deposit detection", "the same loop, no chain", "fund_channel.zig", 1)]
    for x, label in ((LEFT, "Part"), (430, "What stands in for it"), (900, "Where")):
        c.text(x, 122, label, 18, "semi", MUTED)
    c.line([(LEFT, 154), (RIGHT, 154)], INK, 2)
    for i, (name, stand_in, where, at) in enumerate(rows):
        y, a = 200 + i * 84, c.cue(at, 0.4 * (i % 2))
        c.text(LEFT, y, name, 23, "semi", a=a, anchor="lm")
        c.text(430, y, stand_in, 22, a=a, anchor="lm")
        c.text(900, y, where, 18, "mono", MUTED, a, anchor="lm")
        c.line([(LEFT, y + 42), (RIGHT, y + 42)], RULE, 1, a)
    c.source(f"src/objectives/directfund.zig at {SHORT}; the example ships with this video")


PRODUCT = [
    Scene(product_title,
          "This tutorial funds a channel between Alice and Bob, then checks the result.",
          "It all runs on your machine. No wallet, no live chain and no real funds."),
    Scene(product_setup,
          "You need Zig 0.17.1. From the repository root, run the test suite first.",
          "47 of 47 passing means the library and its crypto dependency built correctly."),
    Scene(product_input,
          "The input starts with the fixed part: the parties, a nonce and two settings.",
          "The outcome says what each side puts in. Alice 1000, Bob 2000.",
          "Those fixed fields decide the channel ID. Change the nonce and the ID changes."),
    Scene(product_run,
          "Now run the example. Each line is one event handed to one party.",
          "Both approve, and each sends a signed prefund state, turn 0.",
          "With both signatures in, Alice goes first and is asked to deposit 1000.",
          "Bob sees that deposit arrive, then is asked for 2000.",
          "Once both deposits are seen, each side sends the postfund state, turn 3.",
          "Each receives the other's signature, and nothing is left to wait for."),
    Scene(product_checks,
          "Two signs that it worked: both sides say Complete, and both hold the same channel ID.",
          "Two more: deposits add up to 3000, and an event for another channel is refused."),
    Scene(product_limits,
          "Know the limits. The funding code still uses fixed signatures and a mock deposit call.",
          "The example stands in for the network and the chain, so no payment took place."),
]


# ---------------------------------------------------------------- Engineering

def eng_title(c):
    c.text(LEFT, 120, "What happens when Bob", 58, "title")
    c.text(LEFT, 190, "sees Alice’s deposit", 58, "title")
    c.text(LEFT, 280, f"One event through evmts/channels at {SHORT}", 22, "mono", MUTED)
    party(c, 300, 450, "Alice", ALICE)
    party(c, 980, 450, "Bob", BOB)
    c.box(540, 400, 740, 500, PANEL, INK, r=10)
    c.text(640, 450, "Channel", 22, "semi", on=PANEL, anchor="mm")
    c.arrow(346, 450, 530, 450, ALICE, p=c.cue(0, 0.5, 0.9))
    c.text(438, 428, "1000", 20, "semi", a=c.cue(0, 0.5), anchor="mm")
    c.arrow(750, 450, 934, 450, INK, p=c.cue(0, 1.8, 0.9))
    c.text(842, 428, "deposit_detected", 17, "mono", a=c.cue(0, 1.8), anchor="mm")


def node(c, x, y, w, name, where, a=1.0, dashed=False, h=84):
    fill = BG if dashed else PANEL
    c.box(x, y, x + w, y + h, fill, MUTED if dashed else INK, a=a)
    c.text(x + w / 2, y + h / 2 - 14, name, 19, "monob", INK, a, fill, "mm")
    c.text(x + w / 2, y + h / 2 + 18, where, 16, "mono", MUTED, a, fill, "mm")


def eng_map(c):
    c.heading("The path of one event")
    b, d = c.cue(0, 2.2), c.cue(2)
    node(c, LEFT, 200, 290, "deposit_detected", "types.zig:153")
    c.arrow(354, 242, 446, 242, p=c.cue(0, 0.4, 0.8))
    node(c, 450, 200, 300, "crank", "directfund.zig:106", c.cue(0, 0.9))
    c.arrow(750, 226, 842, 178, p=b)
    c.arrow(750, 258, 842, 306, p=b)
    node(c, 846, 128, 370, "waiting_for: my_turn_to_fund", "types.zig:138", b)
    node(c, 846, 276, 370, "side_effects: submit_tx", "types.zig:137", b)
    c.text(450, 306, "Decides, does no I/O", 18, "semi", a=c.cue(1), color=INK)
    c.arrow(1031, 360, 1031, 446, MUTED, d, d)
    node(c, 846, 450, 370, "engine", "not in the repository yet", d, True)
    c.arrow(846, 492, 754, 492, MUTED, d, d)
    c.text(738, 480, "the example’s loop runs side effects", 18, a=d, anchor="rm")
    c.text(738, 506, "and feeds back the next event", 18, a=d, anchor="rm")
    c.source(f"src/objectives/types.zig and src/objectives/directfund.zig at {SHORT}")


def excerpt(key):
    return CODE[key]["first"], CODE[key]["lines"]


def eng_crank(c):
    c.heading("Inside crank: guard, record, decide")
    first, lines = excerpt("deposit")
    lines = [line[8:] for line in lines]
    on = lambda i, *ns: {n: c.cue(i) * (1 - (c.cue(i + 1) if i < 2 else 0)) for n in ns}
    c.code(LEFT, 112, first, lines, 18, 28, {**on(0, 179, 180, 181), **on(1, 183, 184), **on(2, 187, 188, 189)})
    y = 536
    for i, label in enumerate(("Channel matches", "deposits_detected[0] = true", "Bob is up next")):
        x, a = LEFT + i * 392, c.cue(i, 0.8)
        c.line([(x + 4, y + 10), (x + 11, y + 18), (x + 25, y + 1)], "#008a17", 3, a)
        c.text(x + 38, y + 10, label, 20, "semi", a=a, anchor="lm")
    c.source(f"src/objectives/directfund.zig:178-190 at {SHORT}")


def eng_turn(c):
    c.heading("Whose turn? Deposits go in participant order")
    first, lines = excerpt("turn")
    lines = [line[4:] for line in lines]
    a1, a2 = c.cue(1), c.cue(2)
    c.code(LEFT, 112, first, lines, 18, 28, {259: c.cue(0) * (1 - a1), 260: a1 * (1 - a2), 261: a2})
    for i, (who, seen, color) in enumerate((("Alice", "true", ALICE), ("Bob", "false", BOB))):
        x, near = 200 + i * 300, (c.cue(0, 0.8) * (1 - a2) if i == 0 else a2)
        c.box(x, 436, x + 260, 524, PANEL, mix(PANEL, INK, near), w=3)
        c.dot(x + 32, 480, 9, color, on=PANEL)
        c.text(x + 54, 480, who, 22, "semi", on=PANEL, anchor="lm")
        c.text(x + 236, 480, seen, 22, "mono", on=PANEL, anchor="rm")
        c.text(x + 130, 552, f"i = {i}", 18, "mono", MUTED, anchor="mm")
    c.text(LEFT, 480, "Deposited", 20, "semi", anchor="lm")
    c.text(830, 480, "return true", 26, "monob", a=c.cue(2, 1.0), anchor="lm")
    c.source(f"src/objectives/directfund.zig:256-264 at {SHORT}")


def eng_result(c):
    c.heading("The answer: one transaction to submit")
    first, lines = excerpt("tx")
    lines = [line[4:] for line in lines]
    c.code(LEFT, 112, first, lines, 18, 28, {317: c.cue(0) * (1 - c.cue(1)), 322: c.cue(0, 0.4) * (1 - c.cue(1)), 321: c.cue(1) * (1 - c.cue(2))})
    row, a = STEPS[5], c.cue(2)
    c.text(LEFT, 482, "Captured, event 6", 20, "semi", a=a, anchor="lm")
    c.box(LEFT, 504, RIGHT, 556, "#dceafb", a=a)
    c.dot(LEFT + 24, 530, 7, BOB, a, "#dceafb")
    c.text(LEFT + 44, 530, f"{row[1]}  {row[2]}", 20, "mono", a=a, on="#dceafb", anchor="lm")
    c.text(520, 530, f"waiting for {row[3]}", 20, "mono", a=a, on="#dceafb", anchor="lm")
    c.text(1000, 530, row[4], 20, "monob", a=a, on="#dceafb", anchor="lm")
    c.source(f"src/objectives/directfund.zig:314-324 at {SHORT}; output run {nice(FACTS['read_on'])}")


LEVELS = ["approval", "complete_prefund", "my_turn_to_fund", "complete_funding", "complete_postfund", "nothing"]


def eng_waits(c):
    c.heading("What each party waits for, event by event")
    x0, dx, y0, dy = 330, 84, 150, 68
    for i, level in enumerate(LEVELS):
        y = y0 + i * dy
        c.text(x0 - 24, y, level, 18, "mono", anchor="rm")
        c.line([(x0, y), (x0 + 10 * dx, y)], RULE, 1)
    reach = c.cue(0, 0.3, 3.0) * 10
    a6 = c.cue(1)
    if a6 > 0:
        c.line([(x0 + 6 * dx, y0 - 14), (x0 + 6 * dx, y0 + 5 * dy + 14)], INK, 2, a6 * 0.35)
    for who, color, shift in (("alice", ALICE, -4), ("bob", BOB, 4)):
        level, points = 0, [(x0, y0 + shift)]
        for n in range(1, 11):
            if n > reach:
                break
            row = STEPS[n - 1]
            x = x0 + n * dx + shift
            points.append((x, y0 + level * dy + shift))
            if row[1] == who:
                level = LEVELS.index(row[3])
                points.append((x, y0 + level * dy + shift))
        points.append((x0 + reach * dx + shift, y0 + level * dy + shift))
        c.line(points, color, 4)
        for n in range(1, int(reach) + 1):
            if STEPS[n - 1][1] == who:
                c.dot(x0 + n * dx + shift, y0 + LEVELS.index(STEPS[n - 1][3]) * dy + shift, 6 + 4 * a6 * (n == 6), color)
    for n in range(1, 11):
        c.text(x0 + n * dx, y0 + 5 * dy + 32, str(n), 18, "semi" if n == 6 else "sans", INK if n == 6 else MUTED, anchor="mm")
    c.text(x0 - 24, y0 + 5 * dy + 32, "event", 18, color=MUTED, anchor="rm")
    for x, name, color in ((960, "Alice", ALICE), (1070, "Bob", BOB)):
        c.dot(x, 106, 7, color)
        c.text(x + 16, 106, name, 20, "semi", anchor="lm")
    c.source(f"waitingFor after each crank, from the captured run of {nice(FACTS['read_on'])}")


def eng_id(c):
    c.heading("Both sides compute the same channel ID")
    parts = [("Alice", 20, ALICE), ("Bob", 20, BOB), ("nonce", 8, "#6b7280"), ("app address", 20, "#737a85"), ("time", 4, "#4b5563")]
    x, scale, gap = LEFT, 1152 / 72, 2
    for i, (name, size, color) in enumerate(parts):
        a = c.cue(1, 0.3 * i) if i else c.cue(0, 0.4)
        a = max(a, c.cue(0, 0.4 + 0.25 * i))
        end = x + size * scale
        c.box(x, 170, end - gap, 240, color, r=4, a=a)
        dark = "#ffffff" if color != BOB else INK
        c.text((x + end - gap) / 2, 205, name, 18, "semi", dark, a, color, "mm")
        c.text((x + end - gap) / 2, 264, str(size), 20, "mono", MUTED, a, anchor="mm")
        x = end
    c.text(LEFT, 128, "72 bytes, packed in this order", 22, "semi", a=c.cue(0, 0.4), anchor="lm")
    a = c.cue(1, 1.6)
    c.arrow(640, 296, 640, 374, p=a)
    c.text(664, 334, "Keccak-256", 20, "mono", a=a, anchor="lm")
    c.box(LEFT, 386, RIGHT, 456, PANEL, a=a)
    c.text(640, 421, CHANNEL_ID, 25, "mono", a=a, on=PANEL, anchor="mm")
    c.text(LEFT, 506, "“Order change breaks L1 adjudicator compatibility!”", 22, "semi", a=c.cue(2), anchor="lm")
    c.text(LEFT, 542, "Comment in channel_id.zig, line 24", 19, color=MUTED, a=c.cue(2), anchor="lm")
    c.source(f"src/state/channel_id.zig:18-49 at {SHORT}. ID rechecked with a separate Python Keccak-256.")


def eng_cost(c):
    c.heading("Signing will outweigh the state machine")
    x0, decade = 330, 200  # log axis from 0.1 to 1000 microseconds
    pos = lambda us: x0 + decade * (math.log10(us) + 1)
    for k, label in enumerate(("0.1", "1", "10", "100", "1000 µs")):
        c.line([(x0 + k * decade, 140), (x0 + k * decade, 500)], RULE, 1)
        c.text(x0 + k * decade, 522, label, 18, color=MUTED, anchor="mm")
    c.text(x0, 556, "Median time per call, log scale: each gridline is ten times the last", 18, color=MUTED, anchor="lm")
    for i, (name, us) in enumerate(BENCH):
        y, a = 176 + i * 70, c.cue(0, 0.4 + 0.25 * i) if i < 3 else c.cue(1, 0.3 * (i - 3))
        c.text(x0 - 18, y, name, 20, "mono", a=max(a, 0.35), anchor="rm")
        c.dot(pos(us), y, 9, ALICE, a)
        c.line([(x0, y), (x0 + (pos(us) - x0) * a, y)], ALICE, 4, a)
        c.text(pos(us) + 20, y, f"{us:.2f} µs" if us < 10 else f"{us:.0f} µs", 21, "semi", a=a, anchor="lm")
    c.source(f"301 samples each, ReleaseFast, one shared 2.1 GHz Xeon sandbox, {nice(FACTS['read_on'])}. crank: approval event, mock signature.")


def eng_close(c):
    c.heading("Between this event and a live chain")
    items = [("Real signatures", "signState returns fixed bytes", "directfund.zig:302"),
             ("Real call data", "generateDepositTx returns mock text", "directfund.zig:314"),
             ("An engine", "Nothing in src/ runs side effects outside tests", "types.zig:41")]
    for i, (head, now, where) in enumerate(items):
        y, a, b = 160 + i * 124, c.cue(0, i * 0.4), c.cue(1, i * 1.2)
        c.box(LEFT, y - 6, LEFT + 6, y + 70, BOB, r=3, a=a)
        c.text(LEFT + 30, y - 4, head, 28, "semi", a=a)
        c.text(LEFT + 30, y + 40, now, 21, color=MUTED, a=b)
        c.text(RIGHT, y + 42, where, 19, "mono", MUTED, b, anchor="ra")
    c.source(f"src/objectives/ at {SHORT}, read {nice(FACTS['read_on'])}")


ENGINEERING = [
    Scene(eng_title,
          "Alice has just put 1000 into a channel, and Bob's side sees the deposit.",
          f"We follow that one event through the source at commit {SHORT}."),
    Scene(eng_map,
          "The event goes into crank. Out come the next action and what Bob now waits for.",
          "crank never touches a network or a chain. It only returns side effects.",
          "An engine should carry those out. It is not built yet, so our example stands in."),
    Scene(eng_crank,
          "First a guard. An event for any other channel returns WrongChannel.",
          "Next the depositor's address becomes an index, and that deposit is marked as seen.",
          "Then the real question: has Bob deposited, and is it Bob's turn?"),
    Scene(eng_turn,
          "The loop walks the deposit flags in order. Bob is index 1.",
          "Alice's flag at index 0 is now true, so nobody is blocking Bob.",
          "Bob's own flag is still false, so the function returns true."),
    Scene(eng_result,
          "generateDepositTx looks up Bob's share of the outcome, 2000.",
          "The call data is still a mock string.",
          "crank returns one submit_tx, and Bob now waits on my_turn_to_fund."),
    Scene(eng_waits,
          "Here is the whole captured run: ten events, five for each party.",
          "Event 6 is the one we followed. Bob goes from waiting to being asked to pay."),
    Scene(eng_id,
          "Both sides agree on the channel ID without asking each other.",
          "Five fields are packed into 72 bytes, then hashed with Keccak-256.",
          "The order is fixed, because the contract on chain must build the same bytes."),
    Scene(eng_cost,
          "We timed five functions. crank takes 0.16 microseconds with its mock signature.",
          "A real secp256k1 signature takes about 140, so it will dominate once wired in."),
    Scene(eng_close,
          "Three gaps remain before this event could reach a real chain.",
          "Real signatures, real contract call data, and an engine to run the side effects."),
]

VIDEOS = {
    "state": ("Channels: a tested core, no measured users yet", STATE),
    "product": ("Fund a two-party channel and check that it worked", PRODUCT),
    "engineering": ("What happens when Bob sees Alice's deposit", ENGINEERING),
}
