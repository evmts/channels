# Event Surface Area: P1 Event Sourcing Foundation

**Version:** 1.0
**Date:** 2025-11-08
**Status** — Typed v1 events, projection validation, canonical JSON, ID derivation and DirectFund replay. General event serialization and storage remain planned.

---

## Overview

The design uses events as the source of truth for state transitions. The v1 contracts cover the following properties.

- **Unique ID**: Deterministically derived via `keccak256("ev1|" + event_name + "|" + canonical_json)`
- **Immutable payload**: JSON Schema validated
- **Causal rules**: Preconditions and postconditions enforcing state invariants
- **Version**: Schema versioning for forward compatibility

## Event Catalog

20 events across 4 domains:

| Domain             | Count | Events                                                                 |
| ------------------ | ----- | ---------------------------------------------------------------------- |
| Objective Lifecycle | 5     | created, approved, rejected, cranked, completed                        |
| Channel State       | 5     | created, state-signed, state-received, supported-updated, finalized    |
| Chain Bridge        | 6     | deposit, allocation, challenge-registered/cleared, concluded, withdraw |
| Messaging           | 4     | sent, received, acked, dropped                                         |

## Event Definitions

### 1. Objective Lifecycle Events

#### 1.1 `objective-created`

**Purpose:** Spawns new objective in engine (DirectFund, DirectDefund, VirtualFund, VirtualDefund).

| Field           | Type                           | Description                               |
| --------------- | ------------------------------ | ----------------------------------------- |
| event_version   | u8                             | Schema version (1)                        |
| timestamp_ms    | u64                            | Unix timestamp (milliseconds)             |
| objective_id    | [32]u8                         | Unique objective identifier               |
| objective_type  | enum                           | DirectFund\|DirectDefund\|Virtual...      |
| channel_id      | [32]u8                         | Associated channel                        |
| participants    | [][20]u8                       | Ordered participant addresses (2-255)     |

**Causal Rules:**
- **Pre:** `objective_id` must be globally unique (checked by store).
- **Post:** Objective exists in `unapproved` state; awaiting policymaker decision.

**ID Derivation:** `keccak256("ev1|objective-created|" + canonical_json(payload))`

**Schema:** [schemas/events/objective-created.schema.json](../../schemas/events/objective-created.schema.json)

---

#### 1.2 `objective-approved`

**Purpose:** Policymaker approves objective; transitions to active processing.

| Field         | Type       | Description                    |
| ------------- | ---------- | ------------------------------ |
| event_version | u8         | 1                              |
| timestamp_ms  | u64        |                                |
| objective_id  | [32]u8     | Objective being approved       |
| approver      | ?[20]u8    | Optional approving party addr  |

**Causal Rules:**
- **Pre:** Objective exists in `unapproved` state.
- **Post:** Objective state := `approved`; eligible for cranking.

**Schema:** [schemas/events/objective-approved.schema.json](../../schemas/events/objective-approved.schema.json)

---

#### 1.3 `objective-rejected`

**Purpose:** Policymaker rejects objective; terminal failure state.

| Field         | Type         | Description                      |
| ------------- | ------------ | -------------------------------- |
| event_version | u8           | 1                                |
| timestamp_ms  | u64          |                                  |
| objective_id  | [32]u8       |                                  |
| reason        | []const u8   | Human-readable rejection reason  |
| error_code    | ?[]const u8  | Machine-readable code            |

**Causal Rules:**
- **Pre:** Objective exists (any state).
- **Post:** Objective state := `rejected` (terminal); no further cranking.

**Schema:** [schemas/events/objective-rejected.schema.json](../../schemas/events/objective-rejected.schema.json)

---

#### 1.4 `objective-cranked`

**Purpose:** Objective `Crank()` method executed; side effects generated.

| Field              | Type    | Description                            |
| ------------------ | ------- | -------------------------------------- |
| event_version      | u8      | 1                                      |
| timestamp_ms       | u64     |                                        |
| objective_id       | [32]u8  |                                        |
| side_effects_count | u32     | Number of side effects emitted         |
| waiting            | bool    | True if waiting for external input     |

**Causal Rules:**
- **Pre:** Objective in `approved` state.
- **Post:** Side effects recorded (messages, chain txs); `waiting` flag updated.

**Schema:** [schemas/events/objective-cranked.schema.json](../../schemas/events/objective-cranked.schema.json)

---

#### 1.5 `objective-completed`

**Purpose:** Objective reached terminal success state.

| Field                | Type       | Description                  |
| -------------------- | ---------- | ---------------------------- |
| event_version        | u8         | 1                            |
| timestamp_ms         | u64        |                              |
| objective_id         | [32]u8     |                              |
| success              | bool       | True if completed successfully |
| final_channel_state  | ?[32]u8    | Hash of final channel state  |

**Causal Rules:**
- **Pre:** Objective in `approved` state; goal achieved.
- **Post:** Objective state := `completed` (terminal); removed from active set.

**Schema:** [schemas/events/objective-completed.schema.json](../../schemas/events/objective-completed.schema.json)

---

### 2. Channel State Events

#### 2.1 `channel-created`

**Purpose:** Fixed part materialized; channel ID derived.

| Field              | Type       | Description                              |
| ------------------ | ---------- | ---------------------------------------- |
| event_version      | u8         | 1                                        |
| timestamp_ms       | u64        |                                          |
| channel_id         | [32]u8     | Derived via keccak256(FixedPart)         |
| participants       | [][20]u8   | Ordered addresses (2-255)                |
| channel_nonce      | u64        | Nonce for uniqueness                     |
| app_definition     | [20]u8     | Application contract address             |
| challenge_duration | u32        | Challenge window (seconds, ≥1)           |

**Causal Rules:**
- **Pre:** `channel_id = keccak256(encode(participants, nonce, app_definition, challenge_duration))`.
- **Pre:** `challenge_duration ≥ 1`.
- **Post:** Channel fixed part persisted; ready for state updates.

**Schema:** [schemas/events/channel-created.schema.json](../../schemas/events/channel-created.schema.json)

---

#### 2.2 `state-signed`

**Purpose:** Local party signed state update.

| Field           | Type       | Description                             |
| --------------- | ---------- | --------------------------------------- |
| event_version   | u8         | 1                                       |
| timestamp_ms    | u64        |                                         |
| channel_id      | [32]u8     |                                         |
| turn_num        | u64        | Sequential turn number                  |
| state_hash      | [32]u8     | Keccak256 hash of full state            |
| signer          | [20]u8     | Address that signed                     |
| signature       | [65]u8     | ECDSA signature (r, s, v)               |
| is_final        | bool       | True if final state                     |
| app_data_hash   | ?[32]u8    | Hash of application data                |

**Causal Rules:**
- **Pre:** Channel exists.
- The first signed turn is zero. Subsequent turns increment by one, except DirectFund moves from prefund zero to postfund `2 * n - 1`.
- **Pre:** `signer ∈ participants`.
- The package verifies the signature over the supplied 32-byte state digest directly.
- **Post:** `latest_signed_turn := turn_num`.

**Schema:** [schemas/events/state-signed.schema.json](../../schemas/events/state-signed.schema.json)

---

#### 2.3 `state-received`

**Purpose:** Remote party's signed state received and validated.

| Field         | Type          | Description                    |
| ------------- | ------------- | ------------------------------ |
| event_version | u8            | 1                              |
| timestamp_ms  | u64           |                                |
| channel_id    | [32]u8        |                                |
| turn_num      | u64           |                                |
| state_hash    | [32]u8        |                                |
| signer        | [20]u8        |                                |
| signature     | [65]u8        |                                |
| is_final      | bool          |                                |
| peer_id       | ?[]const u8   | Network ID of sender           |

**Causal Rules:**
- **Pre:** Channel exists.
- **Pre:** `signature` valid.
- **Pre:** `signer ∈ participants`.
- **Post:** State stored; may trigger `state-supported-updated` if sufficient signatures collected.

**Schema:** [schemas/events/state-received.schema.json](../../schemas/events/state-received.schema.json)

---

#### 2.4 `state-supported-updated`

**Purpose:** Latest supported turn advanced (sufficient signatures collected).

| Field               | Type    | Description                              |
| ------------------- | ------- | ---------------------------------------- |
| event_version       | u8      | 1                                        |
| timestamp_ms        | u64     |                                          |
| channel_id          | [32]u8  |                                          |
| supported_turn      | u64     | New supported turn number                |
| state_hash          | [32]u8  | Hash of newly supported state            |
| num_signatures      | u32     | Number of signatures collected (≥1)      |
| prev_supported_turn | u64     | Previous supported turn                  |

**Causal Rules:**
- **Pre:** Channel exists.
- **Pre:** `supported_turn > prev_supported_turn`.
- **Pre:** `num_signatures ≥ threshold` (typically `floor(n/2) + 1` or all n for finalization).
- **Post:** `channel.supported_turn := supported_turn`.

**Schema:** [schemas/events/state-supported-updated.schema.json](../../schemas/events/state-supported-updated.schema.json)

---

#### 2.5 `channel-finalized`

**Purpose:** Off-chain final agreement reached (all parties signed `isFinal=true`).

| Field             | Type    | Description                   |
| ----------------- | ------- | ----------------------------- |
| event_version     | u8      | 1                             |
| timestamp_ms      | u64     |                               |
| channel_id        | [32]u8  |                               |
| final_turn        | u64     | Turn number of final state    |
| final_state_hash  | [32]u8  | Hash of final state           |

**Causal Rules:**
- **Pre:** Channel exists.
- **Pre:** All participants signed state with `isFinal=true` at `final_turn`.
- **Post:** Channel can be concluded off-chain or on-chain without challenge.

**Schema:** [schemas/events/channel-finalized.schema.json](../../schemas/events/channel-finalized.schema.json)

---

### 3. Chain Bridge Events

#### 3.1 `deposit-detected`

**Purpose:** On-chain deposit event observed by chain service.

| Field            | Type         | Description                                 |
| ---------------- | ------------ | ------------------------------------------- |
| event_version    | u8           | 1                                           |
| timestamp_ms     | u64          |                                             |
| channel_id       | [32]u8       |                                             |
| block_num        | u64          | Block number containing deposit             |
| tx_index         | u32          | Transaction index within block              |
| tx_hash          | ?[32]u8      | Transaction hash                            |
| asset            | [20]u8       | Asset contract (0x0 for ETH)                |
| amount_deposited | []const u8   | Amount deposited (decimal string, wei)      |
| now_held         | []const u8   | Total held after deposit (decimal string)   |

**Causal Rules:**
- **Pre:** Chain event observed at `block_num`.
- **Pre:** Channel exists.
- **Post:** Channel holdings updated; may trigger objective progression.

**Schema:** [schemas/events/deposit-detected.schema.json](../../schemas/events/deposit-detected.schema.json)

---

#### 3.2 `allocation-updated`

**Purpose:** Asset allocation changed on-chain.

| Field         | Type        | Description                       |
| ------------- | ----------- | --------------------------------- |
| event_version | u8          | 1                                 |
| timestamp_ms  | u64         |                                   |
| channel_id    | [32]u8      |                                   |
| block_num     | u64         |                                   |
| tx_index      | u32         |                                   |
| tx_hash       | ?[32]u8     |                                   |
| asset         | [20]u8      |                                   |
| new_amount    | []const u8  | New allocated amount (decimal)    |

**Causal Rules:**
- **Pre:** Channel exists.
- **Post:** Allocation projection updated.

**Schema:** [schemas/events/allocation-updated.schema.json](../../schemas/events/allocation-updated.schema.json)

---

#### 3.3 `challenge-registered`

**Purpose:** Challenge registered on-chain via ForceMove.

| Field                 | Type       | Description                                    |
| --------------------- | ---------- | ---------------------------------------------- |
| event_version         | u8         | 1                                              |
| timestamp_ms          | u64        |                                                |
| channel_id            | [32]u8     |                                                |
| block_num             | u64        |                                                |
| tx_index              | u32        |                                                |
| tx_hash               | ?[32]u8    |                                                |
| turn_num_record       | u64        | Turn number of challenged state                |
| finalization_time     | u64        | Unix timestamp when challenge expires          |
| challenger            | [20]u8     | Address that registered challenge              |
| is_final              | bool       | True if challenged state is final              |
| candidate_state_hash  | ?[32]u8    | Hash of candidate state                        |

**Causal Rules:**
- **Pre:** Channel exists.
- **Pre:** `turn_num_record ≥ supported_turn` (or challenge invalid).
- **Post:** Challenge timer started; finalization at `finalization_time` unless cleared.

**Schema:** [schemas/events/challenge-registered.schema.json](../../schemas/events/challenge-registered.schema.json)

---

#### 3.4 `challenge-cleared`

**Purpose:** Challenge cleared by submitting newer state.

| Field               | Type       | Description                                      |
| ------------------- | ---------- | ------------------------------------------------ |
| event_version       | u8         | 1                                                |
| timestamp_ms        | u64        |                                                  |
| channel_id          | [32]u8     |                                                  |
| block_num           | u64        |                                                  |
| tx_index            | u32        |                                                  |
| tx_hash             | ?[32]u8    |                                                  |
| new_turn_num_record | u64        | Turn number of clearing state (> challenged)     |

**Causal Rules:**
- **Pre:** Channel exists; challenge active.
- **Pre:** `new_turn_num_record > turn_num_record` (from challenge).
- **Post:** Challenge cleared; timer reset.

**Schema:** [schemas/events/challenge-cleared.schema.json](../../schemas/events/challenge-cleared.schema.json)

---

#### 3.5 `channel-concluded`

**Purpose:** Channel concluded on-chain (via finalization or cooperative close).

| Field              | Type       | Description                        |
| ------------------ | ---------- | ---------------------------------- |
| event_version      | u8         | 1                                  |
| timestamp_ms       | u64        |                                    |
| channel_id         | [32]u8     |                                    |
| block_num          | u64        |                                    |
| tx_index           | u32        |                                    |
| tx_hash            | ?[32]u8    |                                    |
| finalized_at_turn  | ?u64       | Final turn recorded on-chain       |

**Causal Rules:**
- **Pre:** Channel exists.
- **Post:** Channel concluded on-chain; withdrawals now possible.

**Schema:** [schemas/events/channel-concluded.schema.json](../../schemas/events/channel-concluded.schema.json)

---

#### 3.6 `withdraw-completed`

**Purpose:** Funds withdrawn to L1 after channel conclusion.

| Field         | Type        | Description                      |
| ------------- | ----------- | -------------------------------- |
| event_version | u8          | 1                                |
| timestamp_ms  | u64         |                                  |
| channel_id    | [32]u8      |                                  |
| block_num     | u64         |                                  |
| tx_index      | u32         |                                  |
| tx_hash       | ?[32]u8     |                                  |
| recipient     | [20]u8      | Address receiving funds          |
| asset         | [20]u8      |                                  |
| amount        | []const u8  | Amount withdrawn (decimal)       |

**Causal Rules:**
- **Pre:** Channel concluded on-chain.
- **Post:** Funds transferred to `recipient`; withdrawal objective completed.

**Schema:** [schemas/events/withdraw-completed.schema.json](../../schemas/events/withdraw-completed.schema.json)

---

### 4. Messaging Events

#### 4.1 `message-sent`

**Purpose:** Message dispatched to peer via message service.

| Field              | Type          | Description                            |
| ------------------ | ------------- | -------------------------------------- |
| event_version      | u8            | 1                                      |
| timestamp_ms       | u64           |                                        |
| message_id         | [32]u8        | Unique message identifier              |
| peer_id            | []const u8    | Network ID of recipient                |
| objective_id       | [32]u8        | Associated objective                   |
| payload_type       | ?[]const u8   | Type (ObjectivePayload, Proposal, etc) |
| payload_size_bytes | u32           | Serialized size                        |

**Causal Rules:**
- **Post:** Message queued for delivery; acknowledgement awaited.

**Schema:** [schemas/events/message-sent.schema.json](../../schemas/events/message-sent.schema.json)

---

#### 4.2 `message-received`

**Purpose:** Valid message received from peer and decoded.

| Field              | Type          | Description                 |
| ------------------ | ------------- | --------------------------- |
| event_version      | u8            | 1                           |
| timestamp_ms       | u64           |                             |
| message_id         | [32]u8        |                             |
| peer_id            | []const u8    | Network ID of sender        |
| objective_id       | [32]u8        |                             |
| payload_type       | ?[]const u8   |                             |
| payload_size_bytes | u32           |                             |

**Causal Rules:**
- **Post:** Message decoded; ready for objective update.

**Schema:** [schemas/events/message-received.schema.json](../../schemas/events/message-received.schema.json)

---

#### 4.3 `message-acked`

**Purpose:** Delivery acknowledgement received from peer.

| Field         | Type        | Description                              |
| ------------- | ----------- | ---------------------------------------- |
| event_version | u8          | 1                                        |
| timestamp_ms  | u64         |                                          |
| message_id    | [32]u8      | Original message being acknowledged      |
| peer_id       | []const u8  | Peer that acknowledged                   |
| roundtrip_ms  | u32         | Time between send and ack (milliseconds) |

**Causal Rules:**
- **Pre:** Original `message-sent` event exists.
- **Post:** Delivery confirmed; can clear from retry queue.

**Schema:** [schemas/events/message-acked.schema.json](../../schemas/events/message-acked.schema.json)

---

#### 4.4 `message-dropped`

**Purpose:** Message rejected due to decode/verify failure.

| Field              | Type        | Description                                              |
| ------------------ | ----------- | -------------------------------------------------------- |
| event_version      | u8          | 1                                                        |
| timestamp_ms       | u64         |                                                          |
| message_id         | ?[32]u8     | Message ID if parseable                                  |
| peer_id            | []const u8  | Peer that sent invalid message                           |
| reason             | []const u8  | Human-readable failure reason                            |
| error_code         | ErrorCode   | decode_failed\|signature_invalid\|channel_unknown\|etc   |
| payload_size_bytes | u32         | Raw payload size if available                            |

**Causal Rules:**
- **Post:** Message rejected; reason logged for debugging.

**Schema:** [schemas/events/message-dropped.schema.json](../../schemas/events/message-dropped.schema.json)

---

## Event ID Derivation

### Canonical JSON

Deterministic serialization rules:

1. **Sorted keys**: Lexicographic order (UTF-8)
2. **No whitespace**: Compact representation
3. **Integers**: Decimal strings (e.g., `123`, not `1.23e2`)
4. **Strings**: Escape `\"`, `\\`, `\b`, `\f`, `\n`, `\r` and `\t`. Write any other character
   below U+0020 as `\u00xx` in lower-case hex. Write everything else, including
   U+007F and non-ASCII text, as raw UTF-8. `JSON.stringify` does the same.
5. **No trailing commas**

### ID Formula

```
canonical_bytes = utf8_encode(canonical_json(payload))
bytestring = b"ev1|" ++ event_name ++ b"|" ++ canonical_bytes
event_id = keccak256(bytestring)
```

**Example:**

```json
// Payload (arbitrary key order)
{"turn_num": 5, "channel_id": "0x1234", "event_version": 1}

// Canonical form (sorted keys)
{"channel_id":"0x1234","event_version":1,"turn_num":5}

// Bytestring
ev1|state-signed|{"channel_id":"0x1234","event_version":1,"turn_num":5}

// event_id
keccak256(above) → 0x7422c885ccee40618dd25eab8d052a57a23ece0fb24691ec94d11a8efdb69f88
```

### Golden Test Vectors

The four JSON fixtures under `testdata/events/` contain these fields.
- `event_name`
- `payload` (original JSON)
- `canonical_json` (sorted, no whitespace)
- `expected_id` (stored expected digest)

`src/integration.test.zig` compares the public ID function with the four
expected digests. `python3 schemas/events_test.py` checks the stored
canonical strings against sorted, compact JSON and compares the 20 schema
contracts with the Zig declarations. This check covers the schema keywords
used by the fixtures.

## Implementation

### Validation and optional fields

`channels.event_store.events.Event.validate` and the concrete validators
use a borrowed `ValidationCtx` describing the projection immediately before
the event. Supply objective statuses, channel participants, the latest signed
and supported turns, support on the specific state, the required threshold,
active challenges, conclusion status and preceding sent messages as needed.
Provide an allocator for channel creation and an observation callback for
chain deposits. Unavailable prerequisites return `error.ValidationUnavailable`.
A null collection is unavailable. An empty collection is a known empty history.
Validation does not apply events or update the projection.

Every wire record includes `event_version` equal to 1. Omit absent optional
fields. They default to null in Zig. The schemas require all other fields and
bound integer properties to their Zig widths. Amount strings must contain
only decimal digits and fit an unsigned 256-bit integer. Wire addresses,
hashes, signatures and metadata use 0x-prefixed hex.

### DirectFund replay

`channels.event_store.directfund.restore(channel, creation, history, services, allocator)`
accepts typed channel and objective creation records and an ordered slice
of protocol events for one objective. Record complete transitions, including
local signatures and deposit attempts, before taking a replay boundary.
The result owns its state. Replay uses only the verification callback and
never dispatches messages or transactions.

- Include `my_index` and `funding_outcome` together on objective creation.
  The outcome contains the asset and each ordered simple allocation with
  destination, decimal amount and metadata. Channel creation supplies the
  fixed part. Together these determine both phase states exactly.
- Record approval or rejection, local `state_signed` and peer `state_received`
  events. Turn zero selects the empty prefund outcome. Turn `2 * n - 1`
  selects the agreed funded outcome. Replay verifies the derived digest and
  signer on the selected state.
- Include `depositor` and cumulative `depositor_total` together on deposits.
  The chain delta remains `amount_deposited`. Channel-wide `now_held` alone
  cannot determine which participant funded.
- Record the emitted `deposit_attempt` on `objective_cranked` for each submission
  including retries. Full confirmation clears pending status. Completion may
  be recorded with `objective_completed`. Exclude unrelated messaging and
  channel maintenance events from the replay slice.

These fields are optional v1 extensions. Replay rejects missing funding
terms, attribution and incomplete action histories. It restores objective
state and pending submission status. It cannot recover transport delivery,
transaction bytes or a general channel projection.

### ID derivation

`channels.event_store.id.deriveEventId(allocator, event_name, canonical_json)`
accepts the hyphenated wire name and already canonical JSON bytes. It uses
the v1 formula above. `channels.event_store.id.canonicalizeJson(allocator, value)`
produces those bytes from a parsed `std.json.Value`: it sorts object keys at
every level, removes whitespace and keeps array order. It returns
`error.NonIntegerNumber` for fractions, exponents and `-0`, which v1 does not
allow, and `error.NestingTooDeep` beyond 64 levels of arrays and objects.
`channels.event_store.has_json_codec` is false. The package has
no general `Event.toJson` or `Event.fromJson` API in this revision.

---

## Versioning & Migration

### Schema Evolution

- `event_version` field in every event (currently `1`)
- Add fields: Optional fields backward-compatible
- Remove fields: Create new version, maintain deserializers for old versions
- Change semantics: Increment version, update validation logic

### Forward Compatibility

- Store events as raw JSON + event_id
- Deserialize with version-aware parsers
- Replay always uses versioned deserializers

### Migration Path

When updating schema:

1. Define new schema in `schemas/events/event-name-v2.schema.json`
2. Add Zig struct variant with `event_version: u8 = 2`
3. Update `Event` union
4. Write migration test: v1 → v2 conversion
5. Update golden vectors

---

## References

- **JSON Schema Spec:** https://json-schema.org/draft/2020-12/schema
- **Keccak256:** Ethereum's hash function (SHA-3 variant)
- **Nitro Protocol:** https://docs.statechannels.org/ (state channel specification)
- **ForceMove Protocol:** https://github.com/statechannels/nitro-protocol
- **PRD:** [docs/prd.md](../prd.md)

---

## Change Log

| Version | Date       | Changes                            |
| ------- | ---------- | ---------------------------------- |
| 1.0     | 2025-11-08 | Initial P1 event surface (20 events) |
