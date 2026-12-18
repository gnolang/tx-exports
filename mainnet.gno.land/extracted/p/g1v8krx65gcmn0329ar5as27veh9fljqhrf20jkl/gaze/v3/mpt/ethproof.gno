package mpt

import (
	"encoding/hex"

	"gno.land/p/onbloc/uint256/v0"
)

// This file turns the generic trie walk into the two questions that the state
// oracle asks of a foreign chain: does an account hold this storage root, and
// what value does one storage slot hold. Both questions arrive as the JSON that
// the eth_getProof method of an Ethereum node returns, which is a list of hex
// encoded proof nodes and, for the storage side, a hex encoded account address
// and slot word.

// AccountProof is the decoded form of one eth_getProof account result.
type AccountProof struct {
	StorageRoot []byte
	Nonce       *uint256.Uint
	Balance     *uint256.Uint
	CodeHash    []byte
}

// HexToBytes decodes a hex string with or without the 0x prefix.
func HexToBytes(s string) ([]byte, bool) {
	if len(s) >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') {
		s = s[2:]
	}
	if len(s)%2 != 0 {
		// Ethereum renders a byte string as whole bytes, so an odd length is a
		// client error rather than a short value.
		s = "0" + s
	}
	out, err := hex.DecodeString(s)
	if err != nil {
		return nil, false
	}
	return out, true
}

// BytesToHex returns the 0x prefixed hex form of a byte string.
func BytesToHex(b []byte) string {
	return "0x" + hex.EncodeToString(b)
}

// AddressBytes decodes a 20 byte account address.
func AddressBytes(s string) ([]byte, bool) {
	b, ok := HexToBytes(s)
	if !ok || len(b) != 20 {
		return nil, false
	}
	return b, true
}

// WordBytes decodes a 32 byte storage slot or hash, left padding a shorter value.
func WordBytes(s string) ([]byte, bool) {
	b, ok := HexToBytes(s)
	if !ok || len(b) > 32 {
		return nil, false
	}
	if len(b) == 32 {
		return b, true
	}
	out := make([]byte, 32)
	for i := 0; i < len(b); i++ {
		out[32-len(b)+i] = b[i]
	}
	return out, true
}

// DecodeProof decodes a list of hex encoded proof nodes.
func DecodeProof(nodes []string) ([][]byte, bool) {
	out := make([][]byte, 0, len(nodes))
	for i := 0; i < len(nodes); i++ {
		b, ok := HexToBytes(nodes[i])
		if !ok {
			return nil, false
		}
		out = append(out, b)
	}
	return out, true
}

// VerifyAccountProof checks that an account is present in the state trie of the
// given root and returns the storage root, nonce, balance, and code hash that
// the account holds.
//
// The proof is the accountProof list of eth_getProof. The last result reports
// that the proof is consistent with the root and that the account exists; a
// proof of absence is a well formed proof of a different fact, and callers that
// need to tell the two apart use AccountExists.
func VerifyAccountProof(stateRoot []byte, accountAddr string, accountProof []string) (
	storageRoot []byte, nonce *uint256.Uint, balance *uint256.Uint, codeHash []byte, ok bool) {
	addr, good := AddressBytes(accountAddr)
	if !good {
		return nil, nil, nil, nil, false
	}
	nodes, good := DecodeProof(accountProof)
	if !good {
		return nil, nil, nil, nil, false
	}
	key := Keccak(addr)
	value, present, valid := VerifyProof(stateRoot, key, nodes)
	if !valid || !present {
		return nil, nil, nil, nil, false
	}
	it, good := Decode(value)
	if !good || !it.IsList || len(it.Items) != 4 {
		return nil, nil, nil, nil, false
	}
	if it.Items[0].IsList || it.Items[1].IsList || it.Items[2].IsList || it.Items[3].IsList {
		return nil, nil, nil, nil, false
	}
	if len(it.Items[2].Bytes) != 32 || len(it.Items[3].Bytes) != 32 {
		return nil, nil, nil, nil, false
	}
	return it.Items[2].Bytes,
		new(uint256.Uint).SetBytes(it.Items[0].Bytes),
		new(uint256.Uint).SetBytes(it.Items[1].Bytes),
		it.Items[3].Bytes, true
}

// AccountExists checks, without the account fields, whether a proof shows that
// the account is present in the trie. The result is true only for a valid proof
// of a present account, so a malformed proof and a proof of absence both return
// false. ProveAbsent reports the opposite fact.
func AccountExists(stateRoot []byte, accountAddr string, accountProof []string) bool {
	addr, good := AddressBytes(accountAddr)
	if !good {
		return false
	}
	nodes, good := DecodeProof(accountProof)
	if !good {
		return false
	}
	_, present, valid := VerifyProof(stateRoot, Keccak(addr), nodes)
	return valid && present
}

// ProveAbsent reports that a proof shows the account is not in the trie.
func ProveAbsent(stateRoot []byte, accountAddr string, accountProof []string) bool {
	addr, good := AddressBytes(accountAddr)
	if !good {
		return false
	}
	nodes, good := DecodeProof(accountProof)
	if !good {
		return false
	}
	_, present, valid := VerifyProof(stateRoot, Keccak(addr), nodes)
	return valid && !present
}

// VerifyStorageSlot returns the value that one storage slot of an account holds
// at the given state root. The account proof supplies the storage root and the
// storage proof walks from that root to the slot.
//
// The value is the RLP encoded integer that the trie stores, decoded here as a
// big endian unsigned number, which is the value that eth_getProof reports and
// that eth_getStorageAt returns. The raw bytes are returned alongside it for
// callers that read packed words such as the reserves of a Uniswap pair.
func VerifyStorageSlot(stateRoot []byte, accountAddr, storageKey string, accountProof, storageProof []string) (
	value *uint256.Uint, raw []byte, ok bool) {
	storageRoot, _, _, _, found := VerifyAccountProof(stateRoot, accountAddr, accountProof)
	if !found {
		return nil, nil, false
	}
	return VerifyStorageSlotIn(storageRoot, storageKey, storageProof)
}

// VerifyStorageSlotIn walks a storage proof from a known storage root. It lets a
// caller verify one account proof and then read several slots of the same
// account at the same block.
func VerifyStorageSlotIn(storageRoot []byte, storageKey string, storageProof []string) (
	value *uint256.Uint, raw []byte, ok bool) {
	key, good := WordBytes(storageKey)
	if !good {
		return nil, nil, false
	}
	nodes, good := DecodeProof(storageProof)
	if !good {
		return nil, nil, false
	}
	stored, present, valid := VerifyProof(storageRoot, Keccak(key), nodes)
	if !valid {
		return nil, nil, false
	}
	if !present {
		// A slot that was never written is zero, and the proof of its absence is
		// the proof of that value.
		return uint256.Zero(), nil, true
	}
	it, good := Decode(stored)
	if !good || it.IsList {
		return nil, nil, false
	}
	return new(uint256.Uint).SetBytes(it.Bytes), it.Bytes, true
}
