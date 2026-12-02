package evidence

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

// emptyRFC6962Root is SHA256("") per RFC 6962 §2.1.
const emptyRFC6962Root = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

func hashLeaf(raw32 []byte) [32]byte {
	var buf [33]byte
	buf[0] = 0x00
	copy(buf[1:], raw32)
	return sha256.Sum256(buf[:])
}

func hashNode(left, right [32]byte) [32]byte {
	var buf [65]byte
	buf[0] = 0x01
	copy(buf[1:33], left[:])
	copy(buf[33:65], right[:])
	return sha256.Sum256(buf[:])
}

func largestPowerOfTwoLessThan(n int) int {
	k := 1
	for (k << 1) < n {
		k <<= 1
	}
	return k
}

func mthRecursive(leaves [][32]byte) [32]byte {
	n := len(leaves)
	if n == 1 {
		return leaves[0]
	}
	k := largestPowerOfTwoLessThan(n)
	left := mthRecursive(leaves[:k])
	right := mthRecursive(leaves[k:])
	return hashNode(left, right)
}

// CommitmentRoot computes the exact RFC 6962 §2.1 Merkle Tree Hash (MTH) over an ordered
// list of 64-hex evidence seals. Unlike tail-duplicating trees, RFC 6962 splits each range
// at the largest power of two strictly less than n, preventing length-ambiguity collisions.
func CommitmentRoot(seals []string) (string, error) {
	if len(seals) == 0 {
		return emptyRFC6962Root, nil
	}
	leaves := make([][32]byte, len(seals))
	for i, s := range seals {
		if !IsValidHex64(s) {
			return "", ErrInvalidSealFormat
		}
		raw, err := hex.DecodeString(s)
		if err != nil || len(raw) != 32 {
			return "", ErrInvalidSealFormat
		}
		leaves[i] = hashLeaf(raw)
	}
	root := mthRecursive(leaves)
	return hex.EncodeToString(root[:]), nil
}

// MerkleFrontier maintains the compact O(log N) frontier of completed power-of-two subtrees
// for an append-only RFC 6962 §2.1 Merkle tree.
//   - Append runs in O(log N) worst-case (O(1) amortized) SHA-256 operations.
//   - Root runs in O(log N) SHA-256 operations and matches CommitmentRoot byte-for-byte.
//   - Memory footprint is strictly O(log N) (at most 64 peak entries for up to 2^64 leaves).
type MerkleFrontier struct {
	count uint64
	peaks [][32]byte // Ordered largest completed subtree -> smallest completed subtree
}

// NewMerkleFrontier returns an empty incremental RFC 6962 Merkle frontier.
func NewMerkleFrontier() *MerkleFrontier {
	return &MerkleFrontier{}
}

// Count returns the exact number of leaves committed in the frontier.
func (f *MerkleFrontier) Count() uint64 {
	return f.count
}

// Append validates a 64-hex seal and folds it into the frontier in O(log N) time.
func (f *MerkleFrontier) Append(sealHex string) (string, error) {
	if !IsValidHex64(sealHex) {
		return "", ErrInvalidSealFormat
	}
	raw, err := hex.DecodeString(sealHex)
	if err != nil || len(raw) != 32 {
		return "", ErrInvalidSealFormat
	}

	// Binary carry merge: every trailing 1-bit in f.count represents a completed subtree
	// of identical height that merges with the incoming node.
	node := hashLeaf(raw)
	n := f.count
	for (n & 1) == 1 {
		last := len(f.peaks) - 1
		node = hashNode(f.peaks[last], node)
		f.peaks = f.peaks[:last]
		n >>= 1
	}
	f.peaks = append(f.peaks, node)
	f.count++
	return f.Root(), nil
}

// Root computes the exact RFC 6962 §2.1 root by folding frontier peaks right-to-left.
func (f *MerkleFrontier) Root() string {
	if f.count == 0 || len(f.peaks) == 0 {
		return emptyRFC6962Root
	}
	acc := f.peaks[len(f.peaks)-1]
	for i := len(f.peaks) - 2; i >= 0; i-- {
		acc = hashNode(f.peaks[i], acc)
	}
	return hex.EncodeToString(acc[:])
}

// VersionedCommitment returns "rfc6962-v1:<leaf_count>:<root_hex>", binding algorithm version,
// exact tree size, and Merkle root for unambiguous external verification.
func (f *MerkleFrontier) VersionedCommitment() string {
	return MerkleCommitmentVersion + ":" + strconv.FormatUint(f.count, 10) + ":" + f.Root()
}
