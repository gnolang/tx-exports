package ethclient

import (
	"crypto/keccak256"
	"errors"
)

// RLP and Merkle-Patricia proofs (eth_getProof account and storage proofs).
// Ported from Spectre-on-AtomOne (atomone-hub/atomone modules/spectre/trie.go
// and membership.go, Apache-2.0).

const (
	maxProofNodes     = 64
	maxProofNodeBytes = 32 * 1024
)

var errProof = errors.New("ethclient: invalid trie proof")

// rlpItem is one decoded RLP item: a string (payload) or a list (payload =
// concatenated items), with raw its full encoding.
type rlpItem struct {
	list    bool
	payload []byte
	raw     []byte
}

// rlpNext decodes the item at the start of b and returns it and the rest.
// Non-canonical lengths are rejected.
func rlpNext(b []byte) (rlpItem, []byte, error) {
	var it rlpItem
	if len(b) == 0 {
		return it, nil, errProof
	}
	c := int(b[0])
	var hdr, n int
	switch {
	case c < 0x80:
		hdr, n = 0, 1
	case c <= 0xb7:
		hdr, n = 1, c-0x80
	case c < 0xc0:
		hdr, n = 1+c-0xb7, 0
	case c <= 0xf7:
		hdr, n, it.list = 1, c-0xc0, true
	default:
		hdr, n, it.list = 1+c-0xf7, 0, true
	}
	if (c >= 0xb8 && c < 0xc0) || c >= 0xf8 {
		if len(b) < hdr || b[1] == 0 || hdr-1 > 4 {
			return it, nil, errProof
		}
		for _, x := range b[1:hdr] {
			n = n<<8 | int(x)
		}
		if n <= 55 {
			return it, nil, errProof
		}
	}
	if n > len(b)-hdr {
		return it, nil, errProof
	}
	if c == 0x81 && b[1] < 0x80 {
		return it, nil, errProof
	}
	it.payload, it.raw = b[hdr:hdr+n], b[:hdr+n]
	return it, b[hdr+n:], nil
}

// rlpList decodes b as exactly one RLP list and returns its items.
func rlpList(b []byte) ([]rlpItem, error) {
	it, rest, err := rlpNext(b)
	if err != nil || !it.list || len(rest) != 0 {
		return nil, errProof
	}
	var items []rlpItem
	p := it.payload
	for len(p) > 0 {
		var x rlpItem
		if x, p, err = rlpNext(p); err != nil {
			return nil, err
		}
		items = append(items, x)
	}
	return items, nil
}

func checkProofBounds(proofs ...[][]byte) error {
	for _, nodes := range proofs {
		if len(nodes) > maxProofNodes {
			return errors.New("ethclient: too many proof nodes")
		}
		for _, n := range nodes {
			if len(n) > maxProofNodeBytes {
				return errors.New("ethclient: proof node too large")
			}
		}
	}
	return nil
}

// trieGet walks the trie from root along keccak256(key) and returns the value
// stored there, or nil if the proof shows the key is absent. Every hashed
// node must be in proof.
func trieGet(root [32]byte, key []byte, proof [][]byte) ([]byte, error) {
	nodes := map[string][]byte{}
	for _, n := range proof {
		if len(n) == 0 {
			return nil, errProof
		}
		h := keccak256.Sum256(n)
		nodes[string(h[:])] = n
	}
	node, ok := nodes[string(root[:])]
	if !ok {
		return nil, errors.New("ethclient: proof is missing the root node")
	}
	kh := keccak256.Sum256(key)
	nibbles := make([]byte, 64)
	for i, b := range kh {
		nibbles[2*i], nibbles[2*i+1] = b>>4, b&0x0f
	}
	idx := 0
	for {
		items, err := rlpList(node)
		if err != nil {
			return nil, err
		}
		switch len(items) {
		case 2:
			if items[0].list {
				return nil, errProof
			}
			path, leaf, err := hexPrefixDecode(items[0].payload)
			if err != nil {
				return nil, err
			}
			if len(path) > len(nibbles)-idx {
				return nil, nil
			}
			for i, n := range path {
				if nibbles[idx+i] != n {
					return nil, nil
				}
			}
			idx += len(path)
			if leaf {
				if idx != len(nibbles) {
					return nil, nil
				}
				if items[1].list {
					return nil, errProof
				}
				return items[1].payload, nil
			}
			if idx == len(nibbles) {
				return nil, nil
			}
			if node, err = resolveChild(nodes, items[1]); err != nil {
				return nil, err
			}
		case 17:
			if idx == len(nibbles) {
				// Keys are 32-byte hashes: values never sit in branch nodes.
				return nil, errProof
			}
			child := items[nibbles[idx]]
			if !child.list && len(child.payload) == 0 {
				return nil, nil
			}
			idx++
			if node, err = resolveChild(nodes, child); err != nil {
				return nil, err
			}
		default:
			return nil, errProof
		}
	}
}

// resolveChild resolves a child reference: a 32-byte hash of a proof node, or
// an inline node (a list, whose raw encoding is the node).
func resolveChild(nodes map[string][]byte, ref rlpItem) ([]byte, error) {
	if ref.list {
		return ref.raw, nil
	}
	if len(ref.payload) != 32 {
		return nil, errProof
	}
	n, ok := nodes[string(ref.payload)]
	if !ok {
		return nil, errors.New("ethclient: proof is missing a node")
	}
	return n, nil
}

// hexPrefixDecode decodes a compact (hex-prefix) path. A canonical node path
// has at least one nibble.
func hexPrefixDecode(hp []byte) ([]byte, bool, error) {
	if len(hp) == 0 {
		return nil, false, errProof
	}
	flag := hp[0] >> 4
	if flag > 3 {
		return nil, false, errProof
	}
	var path []byte
	if flag&1 == 1 {
		path = append(path, hp[0]&0x0f)
	} else if hp[0]&0x0f != 0 {
		return nil, false, errProof
	}
	for _, b := range hp[1:] {
		path = append(path, b>>4, b&0x0f)
	}
	if len(path) == 0 {
		return nil, false, errProof
	}
	return path, flag&2 != 0, nil
}

// accountStorageRoot returns the storage root of the account at address,
// proven under stateRoot.
func accountStorageRoot(stateRoot [32]byte, account []byte, proof [][]byte) ([32]byte, error) {
	var sr [32]byte
	v, err := trieGet(stateRoot, account, proof)
	if err != nil {
		return sr, err
	}
	if v == nil {
		return sr, errors.New("ethclient: account is absent from the state trie")
	}
	acct, err := rlpList(v)
	if err != nil || len(acct) != 4 || acct[2].list || len(acct[2].payload) != 32 {
		return sr, errors.New("ethclient: invalid account encoding")
	}
	copy(sr[:], acct[2].payload)
	return sr, nil
}

// rlpUint is the canonical RLP encoding of a 32-byte big-endian integer.
func rlpUint(be [32]byte) []byte {
	i := 0
	for i < 32 && be[i] == 0 {
		i++
	}
	m := be[i:]
	if len(m) == 1 && m[0] < 0x80 {
		return []byte{m[0]}
	}
	return append([]byte{0x80 + byte(len(m))}, m...)
}

// CommitmentStorageKey is the storage key of path in Spectre's ICS26Router
// commitments mapping: keccak256(keccak256(path) ‖ slot).
func CommitmentStorageKey(path []byte, slot [32]byte) [32]byte {
	ph := keccak256.Sum256(path)
	return keccak256.Sum256(append(ph[:], slot[:]...))
}

// Gloas light client headers prove only the execution block hash, so the
// state root and timestamp come from the RLP execution block header, trusted
// because it hashes to that block hash (AtomOne's execution.go, Apache-2.0).
const (
	maxExecutionHeaderRLPBytes    = 2048
	executionHeaderStateRootIndex = 3 // same position in every fork since genesis
	executionHeaderTimestampIndex = 11
)

// executionFromRLP checks that raw is the RLP execution header with hash
// blockHash and returns its state root and timestamp.
func executionFromRLP(raw []byte, blockHash [32]byte) ([32]byte, uint64, error) {
	var root [32]byte
	if len(raw) > maxExecutionHeaderRLPBytes {
		return root, 0, errors.New("ethclient: execution header rlp too long")
	}
	if keccak256.Sum256(raw) != blockHash {
		return root, 0, errors.New("ethclient: execution header rlp does not hash to the proven block hash")
	}
	items, err := rlpList(raw)
	if err != nil || len(items) <= executionHeaderTimestampIndex {
		return root, 0, errors.New("ethclient: malformed execution header rlp")
	}
	for _, it := range items[:executionHeaderTimestampIndex+1] {
		if it.list {
			return root, 0, errors.New("ethclient: malformed execution header rlp")
		}
	}
	if len(items[executionHeaderStateRootIndex].payload) != 32 {
		return root, 0, errors.New("ethclient: execution header state root has the wrong length")
	}
	copy(root[:], items[executionHeaderStateRootIndex].payload)
	ts := items[executionHeaderTimestampIndex].payload
	if len(ts) > 8 || (len(ts) > 0 && ts[0] == 0) {
		return root, 0, errors.New("ethclient: non-canonical execution header timestamp")
	}
	var t uint64
	for _, b := range ts {
		t = t<<8 | uint64(b)
	}
	return root, t, nil
}
