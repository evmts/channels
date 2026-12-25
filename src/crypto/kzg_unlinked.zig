//! Replaces Voltaire's `c_kzg` module when channels is built without KZG (see `kzg` in build.zig).
//!
//! Holds no cryptography. Signing, recovery, Keccak256 and ABI encoding do not go through
//! `c_kzg`; Voltaire's EIP-4844 and BLS12-381 code does, and using it here is a compile error.
const message = "KZG and BLS12-381 are not linked into channels; build with -Dkzg=true";

pub const blst = @compileError(message);
pub const embedded_trusted_setup = @compileError(message);
