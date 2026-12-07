package thaw

import (
	"crypto/merkle"
	"encoding/hex"
	"errors"
)

// ShardCount is how many shards the sorted sheet is split into. The root is a
// Tendermint simple Merkle tree over the shard roots; each shard root is the same
// kind of tree over that shard's raw rows.
const ShardCount = 4096

// Proof carries a row and the two Merkle paths that tie it to the root: row to its
// shard root, then shard root to the root. Both are checked by the chain's native
// crypto/merkle.VerifySimpleProof.
type Proof struct {
	Row        string
	LeafIndex  int
	LeafTotal  int
	LeafAunts  []byte // concatenated 32-byte sibling hashes, bottom first
	ShardRoot  []byte
	ShardIndex int
	ShardAunts []byte
}

var (
	ErrBadProof = errors.New("thaw: proof does not match the root")
	ErrBadHex   = errors.New("thaw: proof field is not valid hex")
)

// DecodeProof builds a Proof from the hex strings a transaction carries.
func DecodeProof(row string, leafIndex, leafTotal int, leafAunts, shardRoot string, shardIndex int, shardAunts string) (Proof, error) {
	la, err1 := hex.DecodeString(leafAunts)
	sr, err2 := hex.DecodeString(shardRoot)
	sa, err3 := hex.DecodeString(shardAunts)
	if err1 != nil || err2 != nil || err3 != nil {
		return Proof{}, ErrBadHex
	}
	return Proof{Row: row, LeafIndex: leafIndex, LeafTotal: leafTotal, LeafAunts: la, ShardRoot: sr, ShardIndex: shardIndex, ShardAunts: sa}, nil
}

// Verify checks p against root and returns the parsed row. The shard total is fixed
// to ShardCount, so a proof cannot pick its own tree shape at the top level.
func Verify(root []byte, p Proof) (Row, error) {
	if len(root) != 32 || len(p.ShardRoot) != 32 || p.LeafTotal <= 0 || p.LeafIndex < 0 || p.LeafIndex >= p.LeafTotal {
		return Row{}, ErrBadProof
	}
	if p.ShardIndex < 0 || p.ShardIndex >= ShardCount {
		return Row{}, ErrBadProof
	}
	if !merkle.VerifySimpleProof(p.ShardRoot, []byte(p.Row), p.LeafIndex, p.LeafTotal, p.LeafAunts) {
		return Row{}, ErrBadProof
	}
	if !merkle.VerifySimpleProof(root, p.ShardRoot, p.ShardIndex, ShardCount, p.ShardAunts) {
		return Row{}, ErrBadProof
	}
	return ParseRow(p.Row)
}
