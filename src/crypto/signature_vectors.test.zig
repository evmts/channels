//! Interop vectors: signatures must be interchangeable with Ethereum wallets and `ecrecover`.
//!
//! Expected values come from ethers.js 6.13.4, not from this codebase:
//!   digest = ethers.id(message)
//!   { r, s, v } = new ethers.SigningKey(private_key).sign(digest)
//!   signer = ethers.computeAddress(private_key)
//! Keys are the publicly documented Hardhat/Anvil development accounts #0 and #1.
const std = @import("std");
const testing = std.testing;
const sig_mod = @import("signature.zig");
const types = @import("../state/types.zig");

const Vector = struct {
    private_key: types.Bytes32,
    signer: types.Address,
    digest: types.Bytes32,
    /// r || s || v, the 65-byte layout used on the wire and by Solidity tooling.
    signature: [65]u8,
};

fn hex(comptime text: []const u8) [text.len / 2]u8 {
    @setEvalBranchQuota(20_000);
    var out: [text.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, text) catch unreachable;
    return out;
}

// Both recovery ids are represented: a recovery-id bug only shows up for one of them.
const vectors = [_]Vector{
    .{ // v = 28
        .private_key = hex("ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"),
        .signer = hex("f39fd6e51aad88f6f4ce6ab8827279cfffb92266"),
        .digest = hex("0a19566e270efe01dbeafe734aefbc35c82b5c09bf5d8d3f4943277f6e674652"),
        .signature = hex("95b311b86b4d021952f3b84d2b5f01e17f8c252771f87491ff1ead570204ec87" ++
            "019e918428c5cac8bd4f9ace374bf74378be3182d10ab4a4f11cbfbf9ea74112" ++ "1c"),
    },
    .{ // v = 27, same signer; s has a leading zero byte
        .private_key = hex("ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"),
        .signer = hex("f39fd6e51aad88f6f4ce6ab8827279cfffb92266"),
        .digest = hex("2a684bc74989ffe041408fc7eb416261cd432c77d0e6a3445a31d395c028865d"),
        .signature = hex("dc047873b9f8749dde2bfbffecaa58d71109a1e4e607af3230ceb08989556cd4" ++
            "008e4d1ff8299548acebd6dd85117130331668b55ef98e01728dd91bd7ad702c" ++ "1b"),
    },
    .{ // v = 27, second signer over the first digest
        .private_key = hex("59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"),
        .signer = hex("70997970c51812dc3a010c7d01b50e0d17dc79c8"),
        .digest = hex("0a19566e270efe01dbeafe734aefbc35c82b5c09bf5d8d3f4943277f6e674652"),
        .signature = hex("cd20e6f1d301a1311c5e841bbe4bb9f2064d376053a6343d2cc6d4a4f0b6cc13" ++
            "0ea968c6c843b87bc8d02669182c66f1e84a1c489207d5014b13aac56f797615" ++ "1b"),
    },
};

test "signHash - produces the same bytes as ethers.js" {
    for (vectors) |v| {
        const sig = try sig_mod.signHash(v.digest, v.private_key);
        // Fields as well as bytes: `ecrecover` takes v, r and s as separate arguments.
        try testing.expectEqualSlices(u8, v.signature[0..32], &sig.r);
        try testing.expectEqualSlices(u8, v.signature[32..64], &sig.s);
        try testing.expectEqual(v.signature[64], sig.v);
        try testing.expectEqualSlices(u8, &v.signature, &sig.toBytes());
    }
}

test "recoverAddress - recovers the signer of ethers.js signatures" {
    for (vectors) |v| {
        const sig = types.Signature.fromBytes(v.signature);
        try testing.expectEqualSlices(u8, &v.signer, &(try sig_mod.recoverAddress(v.digest, sig)));
        try testing.expect(try sig_mod.verifySignature(v.digest, sig, v.signer));
    }
}

test "verifySignature - rejects a genuine signature over a different digest" {
    // Same signer in both vectors, so only the digest binding can reject these.
    const sig = types.Signature.fromBytes(vectors[0].signature);
    const accepted = sig_mod.verifySignature(vectors[1].digest, sig, vectors[0].signer) catch false;
    try testing.expect(!accepted);
}
