// Package stateoracle is the cross chain state registry of Gaze.
//
// The resolver realm of the port evaluates conditions against values that a
// relayer signs and reports, which keeps the trust of every market in the hands
// of the relayers. This realm removes that trust from the market side. A relayer
// submits a block header, which is one commitment to the entire state of a
// foreign chain, and any caller may then hand in a Merkle Patricia Trie proof
// that a particular contract holds a particular value at that block. The proof is
// checked against the header root inside this realm with p/gaze/mpt, so the
// value is a fact about the foreign chain and not an assertion by the relayer.
//
// The realm keeps three tables: the accepted headers, the verified slots, and the
// cumulative price averages computed from two headers. A market in
// r/gaze/resolver settles against a verified slot or a verified average, and the
// same value serves every market, so a single header submission serves an
// unlimited number of markets.
//
// The realm is a Gaze native extension. It has no upstream counterpart in
// z-fi/pm because the source contracts read foreign state through staticcall. See
// docs/STATE-ORACLE-SPEC.md for the protocol and docs/DESIGN.md for the design
// decisions.
package stateoracle

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/mpt"
	"chain"
	"chain/runtime/unsafe"
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
)

// Header is one accepted commitment to the state of a foreign chain.
type Header struct {
	ChainId     uint64
	BlockNumber uint64
	Timestamp   int64
	StateRoot   string
	Submitter   address
	SubmittedAt int64
	Signers     int
}

// Slot is one verified storage value of a foreign contract.
type Slot struct {
	ChainId     uint64
	BlockNumber uint64
	Contract    string
	Slot        string
	Value       string
	Bytes       int
	Reader      address
	ReadAt      int64
}

// Twap is one verified cumulative price average between two blocks.
type Twap struct {
	ChainId       uint64
	Contract      string
	Slot          string
	TimestampSlot string
	BlockA        uint64
	BlockB        uint64
	CumulativeA   string
	CumulativeB   string
	Seconds       int64
	Average       string
	Reader        address
	ComputedAt    int64
}

var (
	owner          address
	headers        *avl.Tree // "chain:block" -> *Header
	latest         *avl.Tree // "chain" -> uint64
	slots          *avl.Tree // "chain:block:contract:slot" -> *Slot
	slotIndex      []string
	twaps          *avl.Tree // "chain:contract:slot:timestampSlot:a:b" -> *Twap
	twapIndex      []string
	relayers        *avl.Tree // address -> ed25519 public key, 64 lower case hex digits
	requireSig      bool
	signatureQuorum int
	headerCount     int
	chainIndex      []uint64
)

func init() {
	headers = avl.NewTree()
	latest = avl.NewTree()
	slots = avl.NewTree()
	twaps = avl.NewTree()
	relayers = avl.NewTree()
	requireSig = true
	signatureQuorum = 1
	slotIndex = make([]string, 0, 16)
	twapIndex = make([]string, 0, 16)
	chainIndex = make([]uint64, 0, 4)
	// Deployment and init are one transaction, so the origin caller is the
	// account that deployed the registry. Only gno test loads a package without
	// a signer. The registry then belongs to its own address, and the tests of a
	// realm that imports it act as that address.
	owner = unsafe.OriginCaller()
	if owner == (address("")) {
		owner = thisAddr()
	}
	chain.Emit("OwnershipTransferred", "owner", owner.String())
}

func thisAddr() address {
	return unsafe.CurrentRealm().Address()
}

func callerAddr() address {
	return unsafe.PreviousRealm().Address()
}

func nowUnix() int64 {
	return time.Now().Unix()
}

// Owner returns the registry owner.
func Owner() address {
	return owner
}

// TransferOwnership hands the registry to a new owner, which must be a canonical
// address.
func TransferOwnership(cur realm, next address) {
	requireOwner()
	errors.RequireAddress("owner", next)
	owner = next
	chain.Emit("OwnershipTransferred", "owner", next.String())
}

// SetRequireSignature toggles whether a header submission needs a relayer
// signature. The owner may lift the requirement for a local chain where the
// submission path is controlled, and the default keeps it in place.
func SetRequireSignature(cur realm, required bool) {
	requireOwner()
	requireSig = required
	chain.Emit("SignaturePolicyChanged", "required", boolString(required))
}

// RequireSignature reports whether header submissions are attested.
func RequireSignature() bool {
	return requireSig
}

// SetThreshold sets how many distinct relayer keys must attest a header. A
// threshold above one requires the bundle entry point. While signatures are
// required the threshold cannot exceed the number of distinct keys, because a
// key attests once however many addresses carry it.
func SetThreshold(cur realm, threshold int) {
	requireOwner()
	if threshold < 1 {
		errors.Fail(errors.Validation, "threshold must be at least one")
	}
	if threshold > relayerKeyCount() && requireSig {
		errors.Fail(errors.State, "threshold exceeds the number of relayer keys")
	}
	signatureQuorum = threshold
	chain.Emit("ThresholdChanged", "threshold", strconv.Itoa(threshold))
}

// Threshold returns the number of attestations a header needs.
func Threshold() int {
	return signatureQuorum
}

// RegisterRelayer authorizes a relayer key. The owner registers relayers, the
// relayer must be a canonical address, and the key is the ed25519 public key in
// hex. mpt.HexToBytes reads one key from many spellings (a 0x prefix, upper
// case digits, a missing leading zero), so the registry stores the key as its
// 32 bytes in 64 lower case hex digits.
func RegisterRelayer(cur realm, relayer address, pubKey string) {
	requireOwner()
	key, ok := mpt.HexToBytes(pubKey)
	if !ok || len(key) != 32 {
		errors.Fail(errors.Validation, "public key must be 32 bytes of hex")
	}
	errors.RequireAddress("relayer", relayer)
	keyHex := hex.EncodeToString(key)
	relayers.Set(relayer.String(), keyHex)
	chain.Emit("RelayerRegistered", "relayer", relayer.String(), "publicKey", keyHex)
}

// relayerKeyCount returns the number of distinct relayer keys, compared as their
// decoded bytes.
func relayerKeyCount() int {
	keys := make([]string, 0, relayers.Size())
	relayers.Iterate("", "", func(_ string, value any) bool {
		key := string(publicKeyBytes(value.(string)))
		if !containsString(keys, key) {
			keys = append(keys, key)
		}
		return false
	})
	return len(keys)
}

// RevokeRelayer removes a relayer key.
func RevokeRelayer(cur realm, relayer address) {
	requireOwner()
	if !relayers.Has(relayer.String()) {
		errors.Fail(errors.NotFound, "relayer is not registered")
	}
	relayers.Remove(relayer.String())
	chain.Emit("RelayerRevoked", "relayer", relayer.String())
}

// IsRelayer reports whether an address may attest a header.
func IsRelayer(relayer address) bool {
	return relayers.Has(relayer.String())
}

// RelayerCount returns the number of registered relayers.
func RelayerCount() int {
	return relayers.Size()
}

// HeaderPayload returns the message that a relayer signs to attest a header.
// Clients reproduce this string byte for byte, so the field order and the
// separators are part of the protocol.
func HeaderPayload(chainId, blockNumber uint64, timestamp int64, stateRoot string) string {
	return strconv.FormatUint(chainId, 10) + "|" +
		strconv.FormatUint(blockNumber, 10) + "|" +
		strconv.FormatInt(timestamp, 10) + "|" +
		normalizeHex(stateRoot)
}

// SubmitHeader records a block header that the calling relayer attests. When the
// registry requires signatures, the caller must be a registered relayer and the
// signature must cover HeaderPayload with its key.
func SubmitHeader(cur realm, chainId, blockNumber uint64, timestamp int64, stateRoot, signature string) {
	root, ok := mpt.HexToBytes(stateRoot)
	if !ok || len(root) != 32 {
		errors.Fail(errors.Validation, "state root must be 32 bytes of hex")
	}
	if blockNumber == 0 {
		errors.Fail(errors.Validation, "block number is zero")
	}
	if timestamp <= 0 {
		errors.Fail(errors.Validation, "timestamp is zero")
	}
	payload := HeaderPayload(chainId, blockNumber, timestamp, stateRoot)
	signers := 0
	if requireSig {
		signer := callerAddr()
		pubKey := relayers.Get(signer.String())
		if pubKey == nil {
			errors.Fail(errors.Unauthorized, "submitter is not a registered relayer")
		}
		if !ed25519.Verify(publicKeyBytes(pubKey.(string)), []byte(payload), signatureBytes(signature)) {
			errors.Fail(errors.Proof, "header signature does not verify")
		}
		signers = 1
		if signers < signatureQuorum {
			errors.Fail(errors.State, "header needs more attestations")
		}
	}
	storeHeader(chainId, blockNumber, timestamp, stateRoot, signers)
}

// SubmitHeaderBundle records a header with several attestations. The bundle is a
// comma separated list of "address:signature" pairs, and the registry accepts it
// when at least Threshold distinct relayer keys signed the payload. A key counts
// once, compared as its decoded bytes: a second attestation by the same key is
// refused, even when the owner registered that key under two addresses.
func SubmitHeaderBundle(cur realm, chainId, blockNumber uint64, timestamp int64, stateRoot, attestations string) {
	root, ok := mpt.HexToBytes(stateRoot)
	if !ok || len(root) != 32 {
		errors.Fail(errors.Validation, "state root must be 32 bytes of hex")
	}
	if blockNumber == 0 {
		errors.Fail(errors.Validation, "block number is zero")
	}
	payload := HeaderPayload(chainId, blockNumber, timestamp, stateRoot)
	count := 0
	seen := make([]string, 0, 4)
	entries := strings.Split(attestations, ",")
	for i := 0; i < len(entries); i++ {
		entry := strings.TrimSpace(entries[i])
		if entry == "" {
			continue
		}
		parts := strings.SplitN(entry, ":", 2)
		if len(parts) != 2 {
			errors.Fail(errors.Validation, "attestation must be address:signature")
		}
		signer := address(parts[0])
		pubKey := relayers.Get(signer.String())
		if pubKey == nil {
			errors.Fail(errors.Unauthorized, "attestation from an unregistered relayer")
		}
		key := publicKeyBytes(pubKey.(string))
		if containsString(seen, string(key)) {
			errors.Fail(errors.Validation, "duplicate attestation")
		}
		if !ed25519.Verify(key, []byte(payload), signatureBytes(parts[1])) {
			errors.Fail(errors.Proof, "attestation signature does not verify")
		}
		seen = append(seen, string(key))
		count++
	}
	if count < signatureQuorum {
		errors.Fail(errors.State, "header needs more attestations")
	}
	storeHeader(chainId, blockNumber, timestamp, stateRoot, count)
}

func storeHeader(chainId, blockNumber uint64, timestamp int64, stateRoot string, signers int) {
	key := headerKey(chainId, blockNumber)
	if headers.Has(key) {
		existing := headers.Get(key).(*Header)
		if existing.StateRoot != normalizeHex(stateRoot) {
			errors.Fail(errors.State, "header already recorded with a different root")
		}
		return
	}
	h := &Header{
		ChainId:     chainId,
		BlockNumber: blockNumber,
		Timestamp:   timestamp,
		StateRoot:   normalizeHex(stateRoot),
		Submitter:   callerAddr(),
		SubmittedAt: nowUnix(),
		Signers:     signers,
	}
	headers.Set(key, h)
	headerCount++
	current, known := latestBlock(chainId)
	if !known {
		chainIndex = append(chainIndex, chainId)
	}
	if !known || blockNumber > current {
		latest.Set(strconv.FormatUint(chainId, 10), blockNumber)
	}
	chain.Emit("HeaderSubmitted", "chainId", strconv.FormatUint(chainId, 10),
		"blockNumber", strconv.FormatUint(blockNumber, 10),
		"timestamp", strconv.FormatInt(timestamp, 10), "stateRoot", h.StateRoot)
}

// HeaderOf returns the header of a block. The second result is false when the
// block is not registered.
func HeaderOf(chainId, blockNumber uint64) (Header, bool) {
	v := headers.Get(headerKey(chainId, blockNumber))
	if v == nil {
		return Header{}, false
	}
	return *v.(*Header), true
}

// HasHeader reports whether a block header is registered.
func HasHeader(chainId, blockNumber uint64) bool {
	return headers.Has(headerKey(chainId, blockNumber))
}

// LatestBlock returns the highest registered block of a chain.
func LatestBlock(chainId uint64) uint64 {
	block, _ := latestBlock(chainId)
	return block
}

func latestBlock(chainId uint64) (uint64, bool) {
	v := latest.Get(strconv.FormatUint(chainId, 10))
	if v == nil {
		return 0, false
	}
	return v.(uint64), true
}

// HeaderCount returns the number of registered headers.
func HeaderCount() int {
	return headerCount
}

// VerifySlot checks a storage proof against a registered header and returns the
// value it proves. The call is read only and permissionless: any caller may bring
// a proof for any contract, and the registry state does not change.
func VerifySlot(chainId, blockNumber uint64, contractAddr, storageSlot string, accountProof, storageProof []string) (*uint256.Uint, bool) {
	header, ok := HeaderOf(chainId, blockNumber)
	if !ok {
		return nil, false
	}
	return verifySlotAgainst(header.StateRoot, contractAddr, storageSlot, accountProof, storageProof)
}

func verifySlotAgainst(stateRoot, contractAddr, storageSlot string, accountProof, storageProof []string) (*uint256.Uint, bool) {
	root, ok := mpt.HexToBytes(stateRoot)
	if !ok || len(root) != 32 {
		return nil, false
	}
	if _, ok := mpt.AddressBytes(contractAddr); !ok {
		return nil, false
	}
	value, _, ok := mpt.VerifyStorageSlot(root, contractAddr, storageSlot, accountProof, storageProof)
	if !ok {
		return nil, false
	}
	return value, true
}

// VerifyHex proves one storage slot against an explicit state root and returns the
// value together with a flag. It is the read only entry point for a caller that
// has the header in hand, such as a client that just fetched it, and it returns a
// single readable value so that a node query can print it.
func VerifyHex(stateRoot, contractAddr, storageSlot string, accountProof, storageProof []string) (string, bool) {
	value, ok := verifySlotAgainst(stateRoot, contractAddr, storageSlot, accountProof, storageProof)
	if !ok {
		return "", false
	}
	return value.String(), true
}

// VerifyAndStoreSlot verifies a storage proof and caches the value. The call is
// permissionless, because the proof is what the caller brings and the header is
// already committed. Every call checks its proof. A caller that only needs a value
// that is already cached reads it with ReadSlot.
//
// A MsgCall cannot pass a list, so each proof is one string: the hex nodes of the
// eth_getProof answer in proof order, joined by commas, and the empty string for a
// proof with no nodes.
func VerifyAndStoreSlot(cur realm, chainId, blockNumber uint64, contractAddr, storageSlot, accountProof, storageProof string) *uint256.Uint {
	header, ok := HeaderOf(chainId, blockNumber)
	if !ok {
		errors.Fail(errors.NotFound, "header is not registered")
	}
	value, ok := verifySlotAgainst(header.StateRoot, contractAddr, storageSlot,
		proofNodes(accountProof), proofNodes(storageProof))
	if !ok {
		errors.Fail(errors.Proof, "storage proof does not verify against the header")
	}
	storeSlot(chainId, blockNumber, contractAddr, storageSlot, value)
	return value
}

// proofNodes splits a proof string of a crossing entry point into its nodes.
// Commas never occur in hex, and the empty string is the proof with no nodes. The
// split keeps every node, an empty one included, so the verifier decodes and
// checks the same nodes that a list would hold. It is one range loop because
// strings.Split scans the string twice by index, which costs about twelve times
// the gas in the Gno VM.
func proofNodes(proof string) []string {
	if proof == "" {
		return nil
	}
	var nodes []string
	start := 0
	for i, c := range proof {
		if c == ',' {
			nodes = append(nodes, proof[start:i])
			start = i + 1
		}
	}
	return append(nodes, proof[start:])
}

func storeSlot(chainId, blockNumber uint64, contractAddr, storageSlot string, value *uint256.Uint) *Slot {
	contract := normalizeAddress(contractAddr)
	slot := normalizeSlot(storageSlot)
	key := slotKey(chainId, blockNumber, contract, slot)
	if v := slots.Get(key); v != nil {
		return v.(*Slot)
	}
	s := &Slot{
		ChainId:     chainId,
		BlockNumber: blockNumber,
		Contract:    contract,
		Slot:        slot,
		Value:       value.String(),
		Bytes:       value.ByteLen(),
		Reader:      callerAddr(),
		ReadAt:      nowUnix(),
	}
	slots.Set(key, s)
	slotIndex = append(slotIndex, key)
	chain.Emit("SlotVerified", "chainId", strconv.FormatUint(chainId, 10),
		"blockNumber", strconv.FormatUint(blockNumber, 10), "contract", contract,
		"slot", slot, "value", s.Value)
	return s
}

// ReadSlot returns a verified storage value. The second result is false when the
// slot has not been verified at that block.
func ReadSlot(chainId, blockNumber uint64, contractAddr, storageSlot string) (*uint256.Uint, bool) {
	v := slots.Get(slotKey(chainId, blockNumber, normalizeAddress(contractAddr), normalizeSlot(storageSlot)))
	if v == nil {
		return nil, false
	}
	return decimalToUint(v.(*Slot).Value), true
}

// SlotCount returns the number of verified slots.
func SlotCount() int {
	return len(slotIndex)
}

// SlotAt returns one verified slot by index.
func SlotAt(i int) (Slot, bool) {
	if i < 0 || i >= len(slotIndex) {
		return Slot{}, false
	}
	v := slots.Get(slotIndex[i])
	if v == nil {
		return Slot{}, false
	}
	return *v.(*Slot), true
}

// TwapCount returns the number of computed averages.
func TwapCount() int {
	return len(twapIndex)
}

// TwapAt returns one computed average by index.
func TwapAt(i int) (Twap, bool) {
	if i < 0 || i >= len(twapIndex) {
		return Twap{}, false
	}
	v := twaps.Get(twapIndex[i])
	if v == nil {
		return Twap{}, false
	}
	return *v.(*Twap), true
}

// TwapOf returns the average that was computed for a pair of blocks from a
// cumulative slot and a timestamp slot. The second result is the number of seconds
// the average covers, and the third is false when no average has been computed for
// that range.
func TwapOf(chainId, blockA, blockB uint64, contractAddr, cumulativeSlot, timestampSlot string) (*uint256.Uint, int64, bool) {
	v := twaps.Get(twapKey(chainId, normalizeAddress(contractAddr), normalizeSlot(cumulativeSlot),
		normalizeSlot(timestampSlot), blockA, blockB))
	if v == nil {
		return nil, 0, false
	}
	record := v.(*Twap)
	return decimalToUint(record.Average), record.Seconds, true
}

// Render shows the registry.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Gaze state oracle\n\n")
	b.WriteString("headers: " + strconv.Itoa(headerCount) + "\n")
	b.WriteString("verified slots: " + strconv.Itoa(len(slotIndex)) + "\n")
	b.WriteString("averages: " + strconv.Itoa(len(twapIndex)) + "\n")
	b.WriteString("relayers: " + strconv.Itoa(relayers.Size()) + "\n")
	b.WriteString("signatures required: " + boolString(requireSig) + "\n")
	b.WriteString("threshold: " + strconv.Itoa(signatureQuorum) + "\n")
	b.WriteString("owner: " + owner.String() + "\n")
	b.WriteString("\n## Headers\n")
	for _, chainId := range chainIndex {
		block := LatestBlock(chainId)
		header, ok := HeaderOf(chainId, block)
		if !ok {
			continue
		}
		b.WriteString("\n### chain " + strconv.FormatUint(chainId, 10) + "\n")
		b.WriteString("- latest block: " + strconv.FormatUint(block, 10) + "\n")
		b.WriteString("- block time: " + strconv.FormatInt(header.Timestamp, 10) + "\n")
		b.WriteString("- state root: " + header.StateRoot + "\n")
		b.WriteString("- attestations: " + strconv.Itoa(header.Signers) + "\n")
	}
	b.WriteString("\n## Verified slots\n")
	for i := 0; i < len(slotIndex); i++ {
		slot, ok := SlotAt(i)
		if !ok {
			continue
		}
		b.WriteString("\n### " + slot.Contract + " slot " + slot.Slot + "\n")
		b.WriteString("- chain: " + strconv.FormatUint(slot.ChainId, 10) + "\n")
		b.WriteString("- block: " + strconv.FormatUint(slot.BlockNumber, 10) + "\n")
		b.WriteString("- value: " + slot.Value + "\n")
	}
	b.WriteString("\n## Averages\n")
	for i := 0; i < len(twapIndex); i++ {
		twap, ok := TwapAt(i)
		if !ok {
			continue
		}
		b.WriteString("\n### " + twap.Contract + " slot " + twap.Slot + "\n")
		b.WriteString("- timestamp slot: " + twap.TimestampSlot + "\n")
		b.WriteString("- blocks: " + strconv.FormatUint(twap.BlockA, 10) + " to " +
			strconv.FormatUint(twap.BlockB, 10) + "\n")
		b.WriteString("- seconds: " + strconv.FormatInt(twap.Seconds, 10) + "\n")
		b.WriteString("- average: " + twap.Average + "\n")
	}
	return b.String()
}

func requireOwner() {
	if callerAddr() != owner {
		errors.Fail(errors.Unauthorized, "caller is not the owner")
	}
}

func headerKey(chainId, blockNumber uint64) string {
	return strconv.FormatUint(chainId, 10) + ":" + indexKey(blockNumber)
}

func slotKey(chainId, blockNumber uint64, contract, slot string) string {
	return strconv.FormatUint(chainId, 10) + ":" + indexKey(blockNumber) + ":" + contract + ":" + slot
}

func twapKey(chainId uint64, contract, cumulativeSlot, timestampSlot string, blockA, blockB uint64) string {
	return strconv.FormatUint(chainId, 10) + ":" + contract + ":" + cumulativeSlot + ":" + timestampSlot + ":" +
		indexKey(blockA) + ":" + indexKey(blockB)
}

func indexKey(v uint64) string {
	out := strconv.FormatUint(v, 10)
	for len(out) < 20 {
		out = "0" + out
	}
	return out
}

func normalizeHex(s string) string {
	b, ok := mpt.HexToBytes(s)
	if !ok {
		return strings.ToLower(s)
	}
	return mpt.BytesToHex(b)
}

// normalizeSlot returns the 32 byte word that a storage slot names, so that 0xa
// and its zero padded form share one key. The proof walk reads the same word
// through mpt.WordBytes.
func normalizeSlot(s string) string {
	b, ok := mpt.WordBytes(s)
	if !ok {
		return strings.ToLower(s)
	}
	return mpt.BytesToHex(b)
}

func normalizeAddress(s string) string {
	b, ok := mpt.AddressBytes(s)
	if !ok {
		return strings.ToLower(s)
	}
	return mpt.BytesToHex(b)
}

func publicKeyBytes(s string) []byte {
	b, ok := mpt.HexToBytes(s)
	if !ok {
		errors.Fail(errors.Validation, "relayer key is not hex")
	}
	return b
}

func signatureBytes(s string) []byte {
	b, ok := mpt.HexToBytes(s)
	if !ok || len(b) != 64 {
		errors.Fail(errors.Validation, "signature must be 64 bytes of hex")
	}
	return b
}

func decimalToUint(s string) *uint256.Uint {
	v := uint256.Zero()
	if err := v.SetFromDecimal(s); err != nil {
		return uint256.Zero()
	}
	return v
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func containsString(list []string, value string) bool {
	for i := 0; i < len(list); i++ {
		if list[i] == value {
			return true
		}
	}
	return false
}
