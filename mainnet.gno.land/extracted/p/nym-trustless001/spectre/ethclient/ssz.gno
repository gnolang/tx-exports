package ethclient

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"
)

// SSZ hash_tree_root of the few beacon types the client needs, and Merkle
// branch checks by generalized index. Ported from Spectre-on-AtomOne
// (atomone-hub/atomone modules/spectre/ssz.go and merkle.go, Apache-2.0).

// Generalized indices (AtomOne's merkle.go; Electra to Fulu also TMP's
// EthereumZkUpdateVerifier). The beacon state ones follow the attested slot's
// fork, the body ones the finalized slot's.
const (
	finalizedRootGindex     = 169 // BeaconState.finalized_checkpoint.root, Electra to Fulu
	nextSyncCommitteeGindex = 87  // BeaconState.next_sync_committee, Electra to Fulu
	executionPayloadGindex  = 25  // BeaconBlockBody.execution_payload, Capella to Fulu

	finalizedRootGindexGloas     = 735  // consensus-specs gloas/light-client/sync-protocol.md
	nextSyncCommitteeGindexGloas = 2946 // idem
	// The execution block hash a Gloas-format light client header proves: the
	// payload's block_hash in a Deneb-to-Fulu body (its 9-node branch arrives
	// left-padded with 2 zero nodes), the payload bid's parent_block_hash in a
	// Gloas body.
	executionBlockHashGindexDeneb = 812
	executionBlockHashGindexGloas = 2856
)

var domainSyncCommittee = [4]byte{0x07, 0, 0, 0}

func sha256Pair(a, b [32]byte) [32]byte {
	var buf [64]byte
	copy(buf[:32], a[:])
	copy(buf[32:], b[:])
	return sha256.Sum256(buf[:])
}

// merkleize hashes leaves padded with zero chunks to the next power of two.
func merkleize(leaves [][32]byte) [32]byte {
	n := 1
	for n < len(leaves) {
		n <<= 1
	}
	level := make([][32]byte, n)
	copy(level, leaves)
	for len(level) > 1 {
		next := make([][32]byte, len(level)/2)
		for i := range next {
			next[i] = sha256Pair(level[2*i], level[2*i+1])
		}
		level = next
	}
	return level[0]
}

func u64Chunk(v uint64) [32]byte {
	var c [32]byte
	binary.LittleEndian.PutUint64(c[:8], v)
	return c
}

func padChunk(b []byte) [32]byte {
	var c [32]byte
	copy(c[:], b)
	return c
}

func packChunks(b []byte) [][32]byte {
	out := make([][32]byte, (len(b)+31)/32)
	for i := range out {
		copy(out[i][:], b[i*32:])
	}
	return out
}

// HashBeaconHeader is hash_tree_root(BeaconBlockHeader).
func HashBeaconHeader(h BeaconBlockHeader) [32]byte {
	return merkleize([][32]byte{u64Chunk(h.Slot), u64Chunk(h.ProposerIndex), h.ParentRoot, h.StateRoot, h.BodyRoot})
}

// HashExecution is hash_tree_root(ExecutionPayloadHeader), Deneb to Fulu.
func HashExecution(e ExecutionPayloadHeader) [32]byte {
	var extra [32]byte
	if len(e.ExtraData) > 0 {
		extra = padChunk(e.ExtraData)
	}
	var lenChunk [32]byte
	binary.LittleEndian.PutUint64(lenChunk[:8], uint64(len(e.ExtraData)))
	var baseFeeLE [32]byte
	for i := 0; i < 32; i++ {
		baseFeeLE[i] = e.BaseFeePerGas[31-i]
	}
	return merkleize([][32]byte{
		e.ParentHash,
		padChunk(e.FeeRecipient),
		e.StateRoot,
		e.ReceiptsRoot,
		merkleize(packChunks(e.LogsBloom)),
		e.PrevRandao,
		u64Chunk(e.BlockNumber),
		u64Chunk(e.GasLimit),
		u64Chunk(e.GasUsed),
		u64Chunk(e.Timestamp),
		sha256Pair(extra, lenChunk), // ByteList[32]: one chunk, length mixed in
		baseFeeLE,
		e.BlockHash,
		e.TransactionsRoot,
		e.WithdrawalsRoot,
		u64Chunk(e.BlobGasUsed),
		u64Chunk(e.ExcessBlobGas),
	})
}

func pubkeyRoot(pk []byte) [32]byte {
	var buf [64]byte
	copy(buf[:], pk)
	return sha256.Sum256(buf[:])
}

// CommitteeRootAndKeysHash returns the sync committee's SSZ root
// hash(htr(pubkeys), htr(aggregate)) and the committeekeys circuit's
// KeysHash = SHA-256(pubkeys ‖ aggregate), as TMP's committeeRootAndKeysHash.
// Key lengths are checked by the decoder.
func CommitteeRootAndKeysHash(pubkeys [][]byte, aggregate []byte) ([32]byte, [32]byte) {
	leaves := make([][32]byte, len(pubkeys))
	var all []byte
	for i, pk := range pubkeys {
		leaves[i] = pubkeyRoot(pk)
		all = append(all, pk...)
	}
	all = append(all, aggregate...)
	return sha256Pair(merkleize(leaves), pubkeyRoot(aggregate)), sha256.Sum256(all)
}

// SigningRoot is hash_tree_root(SigningData{objectRoot, domain}) with the sync
// committee domain of version: 0x07000000 ‖ hash_tree_root(ForkData{version,
// genesisValidatorsRoot})[0:28].
func SigningRoot(objectRoot [32]byte, version [4]byte, genesisValidatorsRoot [32]byte) [32]byte {
	forkData := sha256Pair(padChunk(version[:]), genesisValidatorsRoot)
	var domain [32]byte
	copy(domain[:4], domainSyncCommittee[:])
	copy(domain[4:], forkData[:28])
	return sha256Pair(objectRoot, domain)
}

// verifyBranch checks is_valid_merkle_branch for leaf at gindex under root.
// The branch must have exactly the gindex depth.
func verifyBranch(leaf [32]byte, branch [][32]byte, gindex uint64, root [32]byte) error {
	depth := 0
	for g := gindex; g > 1; g >>= 1 {
		depth++
	}
	if len(branch) != depth {
		return errors.New("ethclient: branch has the wrong depth")
	}
	v := leaf
	for i := 0; i < depth; i++ {
		if (gindex>>uint(i))&1 == 1 {
			v = sha256Pair(branch[i], v)
		} else {
			v = sha256Pair(v, branch[i])
		}
	}
	if v != root {
		return errors.New("ethclient: invalid merkle branch")
	}
	return nil
}
