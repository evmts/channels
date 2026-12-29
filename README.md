# Channels

**Event-sourced state channels in Zig** - Instant, verifiable, ephemeral applications inheriting Ethereum security without blockchain cost/latency.

## Planning

We always plan before implementing. Our plans should be concise and really easy to read and audit quickly. Concise, use bullets, don't use complete sentences if not necessary, and be ruthlessly straight forward.

Our plans should never include time estimates.

## What This Is

State channel infrastructure for high-throughput applications (games, collaborative sessions, interactive media). Not for DeFi or permanent storage.

**Target performance:** <100ms finality, zero marginal cost for off-chain updates, provable fairness via transparent state derivation.

## Use Cases

Event-sourced state channels excel for **bounded-duration, high-frequency interactions** between known parties.

### Full Onchain Games (FOCG)

- **Tactical RPGs/Strategy** - D&D-style combat, turn-based tactics, autobattlers (30-60 min matches, 100+ moves)
- **Real-time competitive** - Fighting games, racing, card battlers (<100ms latency, provably fair RNG)
- **Collaborative puzzle** - Escape rooms, co-op resource management (rich state, synchronous play)
- **High-skill competitions** - Chess/Go tournaments, poker (reputation on chain, verifiable match history)

### Frames (Farcaster Integration)

- **Quick-play games** - RPS, tic-tac-toe, word battles (30 sec - 5 min, single signature UX)
- **Social betting** - Prediction markets, "bet on this take" mini-markets (instant settlement, viral sharing)
- **Collaborative creation** - Shared drawing, music jams (full edit history, provable co-ownership)

### Token Mints (Novel Mechanisms)

- **Play-to-mint** - Complete game → mint NFT with embedded score/stats (gameplay = provenance)
- **Battle royale mints** - 100 players compete, placement determines trait rarity
- **Trait evolution** - NFT holders "train" tokens via channels (Pokemon-style stat gains, anti-cheat via WASM)
- **Collaborative worlds** - 1000 players build shared state, mint based on contribution metrics

### Autonomous Worlds / MUD Integration

- **Raid parties** - Persistent MUD world + ephemeral dungeon runs (30-60 min, loot written on close)
- **PvP arenas** - Ranked ladder on-chain, matches in channels (100+ matches/hour vs 10-20 pure on-chain)
- **Crafting sessions** - Complex crafting logic off-chain, verified items on-chain

### Prediction Markets & Betting

- **Live event betting** - Sports quarters, esports rounds (15-30 min windows, instant payout)
- **Micro-markets** - Sub-minute granularity, frequent updates (hub as market maker)

### Collaborative Work Sessions

- **Pair programming** - Shared editor, attributed edits, contributor stats on-chain
- **Design reviews** - Milestone-based payments triggered by channel events
- **Writing rooms** - Co-authoring with provable contribution → royalty split

**Why these work:** Known participants, bounded duration (mins-hours), high frequency (10-1000+ updates), instant finality, verifiable outcomes, privacy valuable.

**Anti-patterns:** DeFi (need composability), permanent storage, transactions with strangers, async/slow updates.

## Core Innovation: Event Sourcing

**Message logs as source of truth** (not snapshots).

Traditional channels store opaque state snapshots. This system stores ordered message logs, derives state deterministically via WASM execution. Anyone can replay message log to verify correctness - no crypto proofs needed.

**Benefits:**

- Complete audit trail (time-travel debugging)
- Transparent state derivation (verifiable by anyone)
- Compact on-chain representation (logs smaller than full state)
- Rich querying via embedded PostgreSQL

## Technology Stack

- **Language:** Zig 0.17.1 (no GC, explicit control, small WASM output)
- **Storage:** RocksDB (append-optimized LSM) + PostgreSQL (PGlite WASM for derived state)
- **Network:** TCP → libp2p (production)
- **Blockchain:** Ethereum/L2 (op-stack compatible contracts)
- **WASM:** wasmer runtime (deterministic, sandboxed execution)
- **Serialization:** JSON → MessagePack (events), ABI-packed (state)

## Development Approach

**Prompt-driven, phased implementation:**

- 12 phases over 12-18 months
- Each phase independently valuable/testable
- Doc→Test→Code methodology (ADRs → specs → tests → implementation)
- Prompts versioned in `.claude/commands/` - discover issues → update prompts → regenerate code → rebase

**Current library scope** includes typed v1 events and validation, packed state encoding,
signatures and DirectFund. Storage, general JSON serialization and the runtime
event loop remain planned. See [event contracts](docs/architecture/event-types.md)
for the available replay and ID APIs.

**Phases:**

1. Event sourcing foundation
2. Core state & signatures
3. DirectFund protocol
4. Durable persistence (RocksDB)
5. DirectDefund protocol
6. P2P networking
7. Chain service (Ethereum)
8. Consensus channels
9. Virtual fund/defund
10. Payment channels
11. WASM state derivation
12. Production hardening

## Implementation Approach

Built for **op-stack** L2s with WASM state derivation support. Follows state channel best practices: Objective/Crank pattern, WaitingFor enumeration, multi-layered architecture. Novel: event sourcing, Zig performance, tagged unions, binary serialization.

## Documentation Map

**New to the project?** Start here:

1. This README (you are here) - Overview and quick start
2. [docs/prd.md](docs/prd.md) - Product vision and complete requirements
3. [docs/LEARNING_PATHS.md](docs/LEARNING_PATHS.md) - Guided reading for different roles
4. [docs/context.md](docs/context.md) - Prior art (Nitro, Perun, Arbitrum, event sourcing patterns)

**Implementing a phase?** Read these:

- [.claude/commands/README.md](.claude/commands/README.md) - Phase roadmap and dependency graph
- [Phase specifications](.claude/commands/) - Choose the file starting with your phase number, such as [Phase 1, event sourcing](.claude/commands/1_phase_1_event_sourcing.md).
- [docs/phase-template.md](docs/phase-template.md) - What each phase section means
- [docs/adrs/README.md](docs/adrs/README.md) - ADRs your phase creates/depends on
- [CLAUDE.md](CLAUDE.md) - Coding conventions and workflow

**Understanding architecture?** See:

- [docs/architecture/](docs/architecture/) - Design documents and component specs
- [docs/adrs/](docs/adrs/) - Architectural decisions with rationale
- [docs/prd.md](docs/prd.md) §5 - System architecture overview

**Writing tests?** Read:

- [CLAUDE.md](CLAUDE.md) - TDD approach and Zig conventions
- [docs/fuzz-tests.md](docs/fuzz-tests.md) - Zig fuzz testing guide (Linux/Docker)

**Working with AI?** Check:

- [CLAUDE.md](CLAUDE.md) - AI assistant instructions and prompt-driven methodology
- [.claude/commands/0_plan_phases.md](.claude/commands/0_plan_phases.md) - Planning approach
- [docs/phase-template.md](docs/phase-template.md) & [docs/adr-template.md](docs/adr-template.md) - Templates

## DirectFund API and upgrade notes

- Construct `channels.objectives.directfund.DirectFundObjective` with `init` and set
  `obj.services` before approval. Supply retryable signing and deposit-building
  callbacks. Verification defaults to the existing state hash and signature
  verifier. Missing services return `error.UnsupportedOperation`. For tests
  only, use `obj.services = channels.objectives.mocks.services`.
- Use 2–255 distinct participants and one simple allocation per participant
  in order. Each destination is the 20-byte address followed by 12 zero bytes.
  A zero allocation requires no deposit. Postfund uses turn `2 * n - 1`.
- Pass cumulative confirmed contributions per depositor in `deposit_detected.amount`.
  Aggregate chain deltas before calling the objective. Repeated or stale totals
  do nothing. Excess totals and wrong assets return errors. `confirmed` replaces
  the old boolean flags. A pending submission waits for full confirmation or an
  explicit `deposit_failed` with the channel ID and current transaction attempt.
- `crank` borrows the event, updates the receiver on success and returns owned
  effects. Dispatch them once, then call `result.deinit(allocator)`. Retry the
  same event after an error. The generic objective union exposes DirectFund only.
- `state.fixedPart(allocator)` and `state.variablePart(allocator)` return independent
  copies. Deinitialize each copy. Free only the outer slice from mock
  `getMessagesTo` before the next message append, reset or teardown.
- For v1 wire compatibility see [ADR-0005](docs/adrs/0005-state-encoding.md).
  Check producers against the tightened required fields and integer bounds.
  Historical events without DirectFund terms or attribution cannot restore
  an objective. Recover those fields from the original records before replay.

## Getting Started

Install Zig 0.17.1, then run the channel tests from the repository root.

```bash
zig build test
```

For a worked example, follow the [two-party funding test](src/objectives/integration.test.zig). It shows the messages exchanged to fund a channel. The next example extends the exchange to three parties.

To build the library and check the event schemas, run

```bash
zig build
python3 schemas/events_test.py
```

The Zig tests include two- and three-party simulated exchanges and typed
DirectFund replay. Unavailable external compatibility and general channel
reconstruction cases report skips. The Python check compares all 20 v1
schemas with Zig field declarations and checks the canonical fixture strings.

Fuzz test (Linux/Docker only - see [fuzz testing guide](docs/fuzz-tests.md)):

```bash
zig build test --fuzz
```

---

_This project uses Bun (fast all-in-one JavaScript runtime) and Zig for systems programming._

## Benchmark event amounts

From the repository root with Zig 0.17.1, run

```sh
zig test src/event_store/amount.test.zig
zig run -O ReleaseFast src/event_store/bench-amount.zig
```

This isolates the decimal parser used during event validation and DirectFund replay.
It checks each input against its known value and the prior two-pass parser, then
checks each batch sum. The cases cover 19-digit wei amounts and wider uint256
balances. Each case reports nine alternating pairs and median nanoseconds per
32,768 parses after two warmup pairs. Input formatting and compilation are excluded.
Compare the samples on the same host. A wrong amount exits with an error.

## Tested behavior

Use the JSON number `1` for `event_version`. The schema checks reject `true`, `false`, the string `"1"`, `0`, `2` and `null`.

The [event schema checks](schemas/events_test.py) compare all 20 version-one payload schemas with their Zig declarations, including optional fields. They also validate fixture payloads and compare their canonical JSON with the recorded strings. One case checks how Python escapes quotes, control characters and non-ASCII text. The Zig tests expect the same bytes from `canonicalizeJson`. Event IDs hash the event name and these bytes, so the same name and bytes give the same ID. These checks cover the wire format. Running the event store requires Zig.

Run the linked tests from the repository root.

```sh
python3 schemas/events_test.py
```

If you change a linked test, update this page in the same change. [How Smithers checks the links](https://github.com/smithersai/action/blob/2c1ef951d3fdb397325333f7c3a26429e5a315af/docs/impact.md)
