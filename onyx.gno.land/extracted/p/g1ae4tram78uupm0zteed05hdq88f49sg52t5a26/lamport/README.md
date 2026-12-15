# lamport

`gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport`

Dual-root Lamport one-time signatures: 64 one-time keys under two Merkle roots (SHA-256 and Keccak-256). A signature is valid only if BOTH roots reconstruct.

## API

```go
func Verify(msg []byte, leaf uint8, sig, other, pathSha, pathKec, rootSha, rootKec []byte) bool
func Check(msg []byte, leaf uint8, sig, other, pathSha, pathKec, rootSha, rootKec []byte) error // reason on failure
func VerifySlices(msg []byte, leaf uint8, sig, other, pathSha, pathKec [][]byte, rootSha, rootKec []byte) bool
func Digest(msg []byte) []byte   // keccak256(sha256(msg)), the 256 signed bits
func Element(x []byte) []byte    // keccak256(sha256(x)), one public key element
const Leaves = 64; Depth = 6; Bits = 256; HashLen = 32; SigLen = OtherLen = 8192; PathLen = 192
```

Changes vs SPEC.md: arguments are flat byte strings (`sig` and `other` are 256*32 bytes, paths 6*32), which is what a `gnokey maketx call` hex argument decodes to; `VerifySlices` accepts the `[][]byte` shape. No state is kept: the realm stores `rootSha`/`rootKec` and a used-leaf bitmap and MUST refuse leaf reuse (a second signature with the same leaf reveals more preimages and breaks the one-time property).

## Format

- Secret element `sk[j]`, j = 2*i + b for digest bit i with value b (j in 0..511), per leaf.
- Public element `pk[j] = keccak256(sha256(sk[j]))`. Composition means inverting an element needs preimage attacks on both hashes.
- One-time public key = `pk[0] || ... || pk[511]` (16384 bytes).
- Leaf hash: `sha256(0x00 || pk)` in the SHA tree, `keccak256(0x00 || pk)` in the Keccak tree. Node: `H(0x01 || left || right)` with the tree's own hash. Depth 6, position bit 0 of the leaf index = right child.
- Signed digest: `d = keccak256(sha256(msg))`, bits taken MSB first (`bit i = d[i/8] >> (7 - i%8) & 1`).
- Signature for leaf L: `sig[i] = sk[2i + bit_i]` (256*32 bytes), `other[i] = pk[2i + 1 - bit_i]` (the unrevealed element, 256*32 bytes), `pathSha`/`pathKec` = 6 sibling hashes bottom-up for leaf L.
- Verify: recompute `pk` from `Element(sig[i])` placed at 2i+bit_i and `other[i]` at 2i+1-bit_i; hash to both leaf hashes; walk both paths; compare with both roots.
- Transaction payload: 8192 + 8192 + 192 + 192 + 32 + 1 + msg, about 16.8 KB (roots are stored on chain, so they need not be sent).

The reference signer (Go) is in `tools/gen/main.go` (`genLamport`); the same format is re-implemented in `lamport_test.gno`. Key derivation of `sk` is a signer-side choice; the generator uses `sha256("coalmine/lamport/sk" || seed32 || leaf || be16(j))`.

## What is verified / limits

- Verified: both Merkle roots, the leaf position, the signed digest, tampering of any byte of sig/other/paths, wrong root, wrong leaf index, wrong message, malformed lengths (no panics). A Go-reference vector is checked cross-language.
- Not verified: one-time use (realm's job), who may spend (realm's job), that the roots belong to the claimed owner.
- Security model: unforgeability needs second-preimage resistance of the SHA-256/Keccak-256 composition (elements and digest), and both Merkle trees must be broken to substitute a key. Lamport keys are hash-based, so this is the post-quantum part of Coalmine; ECDSA/secp256k1 remains broken-by-quantum, which is the point.
- Gas: about 9M for Verify (net of hex decoding) in `gno test`.
