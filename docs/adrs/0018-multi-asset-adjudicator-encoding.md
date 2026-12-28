# ADR-0018: Multi-Asset States in Adjudicator Encoding

<adr-metadata>
**Status:** Proposed | **Date:** 2026-12-25 | **Related:** ADR-0004, ADR-0005, ADR-0006 | **Phase:** 2
</adr-metadata>

## Context

- `types.Outcome` holds one asset. ETH+ERC20 channel (in-game trade, swap) not expressible.
- ADR-0005/0006 hash with `abi.encodePacked`. The Nitro adjudicator uses `abi.encode` and signs behind the `\x19Ethereum Signed Message:\n32` prefix. IDs, hashes, signatures differ, so states signed here are not accepted there.
- go-nitro and go-perun both sign multi-asset states in the encoding their contracts use.

## Options

1. **Change `Outcome` + `hashState`:** one scheme, but breaks API, existing hashes and golden tests.
2. **Additive module:** second scheme beside the first, no break.

## Decision

**Choose:** Option 2, `src/state/multi_asset.zig`.

- `MultiAssetState`: channel ID, hash, sign, recover, all-signed check, fund-preservation check.
- `fromState` views an existing single-asset `State` in the new encoding.
- Allocation types: `simple` only. go-nitro numbers guarantees 1, `ExitFormat.sol` 0.2.0 numbers them 2; choose when Phase 8 needs them.

## Consequences

- ✅ Matches go-nitro fixture byte-for-byte (id, hash, signature); no existing hash changes.
- ⚠️ Two ID/hash schemes coexist. Pick one per channel; never mix.
- ⚠️ DirectFund still funds single-asset `Outcome`s. Multi-asset deposits are follow-up work.

## Related

- [NitroUtils.sol](https://github.com/statechannels/go-nitro/blob/64c4ee9a17f38939b393c647fb771313e7749043/packages/nitro-protocol/contracts/libraries/NitroUtils.sol)
- [go-nitro outcomes](https://github.com/statechannels/go-nitro/blob/64c4ee9a17f38939b393c647fb771313e7749043/docs/protocol-tutorial/0030-outcomes.md)
- [go-perun Allocation](https://github.com/hyperledger-labs/go-perun/blob/3b2f56e20b05f718727c0906da31510a7444d681/channel/allocation.go)
- **Code:** `src/state/multi_asset.zig` | **Tests:** `src/state/multi_asset.test.zig`
