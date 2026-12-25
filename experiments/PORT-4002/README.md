# PORT-4002: open a match at any turn, and prove one turn in a few KB

Standalone experiment. It changes no file of the package and makes no protocol decision.

**Decision: EXPERIMENT.** The evidence gain is large, but it was measured on a synthetic
game with native rules, not on a real game in WASM or PGlite.

## The unmet job

The README and PRD promise players and developers "replay to any point" and "anyone can
verify". At `5135da8` neither works: `EventStore`, the reconstructor and snapshots are
commented out in `src/root.zig`, and both integration tests are `expect(true)` stubs.
The accepted plan (ADR-0001: events plus a snapshot every 1000) would add replay, but to
settle one disputed turn a third party still needs a whole state or the whole event log.

Target: resume after a crash, jump to any turn of a long match in milliseconds, and hand
anyone a file of a few KB that shows whether one turn followed the rules.

## Three designs, same events, same framing and file code

1. **Today:** replay from genesis (upstream has no store, so this is its documented fold).
2. **Best on the current stack:** ADR-0001 snapshots, at 1000, at 100, and taken whenever
   replay debt reaches 5 ms (our improvement to it).
3. **Candidate:** events stay the source of truth. State is split into 128-byte pages.
   Peers sign a Merkle root of the *derived* state plus the event, in the existing
   `app_data` field, so upstream `hashState` and signatures are unchanged. Checkpoints
   hold only changed pages, taken on the same 5 ms debt rule. A receipt is the pages one
   turn touched plus sibling hashes; the verifier reruns that turn from those alone.

## Results

ReleaseFast, 4 shared vCPUs, one run. Seeks: 200 random turns (fewer for full replay).
Every seek in every lane matched an independent single-pass replay.

| Workload | Lane | turn p50/p99 us | log MB | seek p50/p95 ms |
|---|---|---|---|---|
| 256 KiB, 5k turns, heavy rules | today | 90 / 4388 | 1.26 | 7562 / 9457 |
| | snapshot/1000 | 75 / 4367 | 2.57 | 919 / 1844 |
| | snapshot/100 | 767 / 4330 | 14.37 | 87 / 186 |
| | snapshot, 5 ms debt | 27 / 4866 | 328.70 | 0.11 / 3.9 |
| | **candidate** | 78 / 4069 | **2.43** | 0.13 / 4.1 |
| 256 KiB, 10k turns, light rules | snapshot/1000 | 1.6 / 7.7 | 4.87 | 0.09 / 0.19 |
| | candidate | 19 / 74 | 2.32 | 0.48 / 1.2 |
| 1 MiB, 100k turns, light rules | snapshot/1000 | 1.2 / 6.0 | 125.81 | 0.30 / 0.48 |
| | candidate | 17 / 36 | 23.38 | 1.3 / 2.5 |
| 4 KiB, 1k turns, light rules | snapshot/100 | 1.6 / 17 | 0.24 | 0.006 / 0.012 |
| | candidate | 8.3 / 55 | 0.20 | 0.07 / 0.15 |
| ADVERSE: every turn rewrites all units | snapshot/1000 | 4.4 / 17 | 1.18 | 1.4 / 2.6 |
| | candidate | **574 / 959** | 0.86 | 0.39 / 0.85 |

Evidence for one turn (100 turns each; all honest ones valid, all altered claims refuted):

| Workload | receipt p50 / max | full pre-state | verify p50 / max |
|---|---|---|---|
| 4 KiB | 956 / 1,216 B | 4,096 B | 0.03 / 0.14 ms |
| 256 KiB light | 1,364 / 2,964 B | 262,144 B | 0.07 / 0.63 ms |
| 256 KiB heavy | 2,644 / 2,996 B | 262,144 B | 3.8 / 4.3 ms |
| 1 MiB | 3,156 / 3,476 B | 1,048,576 B | 0.08 / 0.20 ms |
| ADVERSE | 67,752 B | 262,144 B | 1.9 / 2.4 ms |

Hashing cost per turn in upstream `hashState`: 1.1 us for the candidate's 52 bytes,
1,018 us for a 256 KiB state, 4,100 us for 1 MiB. `signHash` adds 110 us in every lane.

## What counts against the candidate

- With light rules, plain snapshots already seek in under 1 ms and turns cost a fifth to a
  fourteenth as much. Seeking alone does not justify the candidate there.
- The same-seek snapshot lane needs 135 times the disk only when rules are heavy.
- When every turn rewrites everything, a turn costs 130 times more and the receipt is
  only 4 times smaller than the state.
- Checking the root on seek adds 2-3 ms at 256 KiB and about 9 ms at 1 MiB.

## Threshold

Run a real game's reducer, in the WASM runtime the project picks, with state >= 64 KiB.
**SWITCH** only if all hold over a real 1,000-turn match:
receipt p95 <= 16 KB and <= 5% of state; added turn latency p99 <= 1 ms;
seek p95 <= 10 ms; and log size <= 1/10 of a snapshot store with the same seek p95.
**STAY** with ADR-0001 if any of: receipt p95 > 25% of state; added p99 > 1 ms; or no
user needs third-party evidence and snapshot/1000 already seeks in <= 100 ms p95.

## Not covered

- PGlite. A SQL engine may touch many pages per query; this is the largest risk.
- Any on-chain verifier, gas, dispute windows or withheld data.
- The WASM verifier checks pages and rules, not signatures; `signed.zig` shows the
  native signature match. A receipt proves nothing until both roots match signatures.
- Upstream signing is marked unaudited. Compressed snapshots were not tried.
- The heavy workload is a synthetic loop (up to about 4 ms per attack), not a real engine.
- "Heavy" and "today" timings use few replay samples (6 for the heavy case).
- The whole log is held in memory; the machine was shared, so expect timing noise.

## Run (Zig 0.17.1)

```
zig build test -Doptimize=ReleaseSafe
zig build bench wasm -Doptimize=ReleaseFast
./zig-out/bin/bench table
mkdir -p out && ./zig-out/bin/bench demo out
node demo.mjs zig-out/bin/verify.wasm out
```
