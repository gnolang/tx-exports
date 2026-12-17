// Package vault is a shielded vault with variable amounts, holding GNOT
// (or, deployed with `speakeasy deploy -token`, a GRC20 token).
//
// Every operation is a Transact: it spends up to two notes (proving
// ownership without revealing which) and creates two new ones, while value
// flows in (deposit, extAmount > 0), out (withdrawal, extAmount < 0) or not
// at all (private transfer). New notes join a queue; anyone moves queued
// notes into the tree with an Insert proof. Each output carries an
// encrypted copy of the note for its recipient, stored in an append-only
// log that wallets scan. The realm hashes nothing itself: every tree update
// and spend is checked with a Groth16 proof, and it builds every public
// input from its own state and arguments.
package speakeasy

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"
)

const (
	rootHistory  = 64      // recent roots a transaction may prove against
	treeCapacity = 1 << 20 // mirrors merkle.Depth = 20
	batchSize    = 32      // mirrors circuits.Batch
	maxPending   = 512     // bounds the insertion queue
	cipherSize   = 160     // mirrors shielded.CipherSize: 5 field elements
	maxAmount    = int64(1) << 62
	// drainCommitment is the commitment of the public zero note (amount,
	// blinding and label zero, owned by the public drain address):
	// shielded.DrainNote in the client.
	drainCommitment = "1344a2ceedd26bae05c5c0703b07e7a5c53749dabf98edc2d4feca80b8627c97"
)

var (
	root      string
	roots     [rootHistory]string
	rootsHead int
	nextIndex uint64
	pending   string // queued output commitments, 32 bytes each
	// accounted is what is owed to notes, in base units. Coins above it arrived
	// without a deposit and go to the next depositor.
	accounted int64
	txCount   int64
	// recent is a fixed ring of the last recentSize transactions, so apps can
	// show vault activity without an indexer. It holds only what the chain
	// already shows (kind, block, time, and the public amount of deposits
	// and withdrawals), and its slots are reused, so it never grows.
	recent     [recentSize]string
	recentHead int
)

// recentSize is how many recent transactions Recent returns.
const recentSize = 32

// record notes a transaction: "d" deposit, "w" withdrawal, "t" private
// transfer (amount hidden, recorded as 0).
func record(kind string, amount int64) {
	recent[recentHead] = kind + "," + strconv.FormatInt(runtime.ChainHeight(), 10) + "," +
		strconv.FormatInt(time.Now().Unix(), 10) + "," + strconv.FormatInt(amount, 10)
	recentHead = (recentHead + 1) % recentSize
}

// Recent returns the latest transactions, newest first, as
// "kind,height,unix,amount" separated by semicolons.
func Recent() string {
	out := ""
	for i := 1; i <= recentSize; i++ {
		e := recent[(recentHead-i+recentSize)%recentSize]
		if e == "" {
			break
		}
		if out != "" {
			out += ";"
		}
		out += e
	}
	return out
}

func init() {
	pushRoot(emptyRoot)
	initTables()
}

func pushRoot(r string) {
	roots[rootsHead] = r
	rootsHead = (rootsHead + 1) % rootHistory
	root = r
}

func isKnownRoot(r string) bool {
	if r == "" {
		return false
	}
	for _, k := range roots {
		if k == r {
			return true
		}
	}
	return false
}

// Transact spends up to two notes and creates two. Anyone may submit it
// (a relayer, for withdrawals and transfers); the proof binds every value
// that matters: amounts, recipient, relayer, fee and encrypted outputs.
// depositNonce is the depositor's fresh nonce (deposits only, else zero):
// the deposit's label is labelOf(caller, nonce), so nobody can claim or
// front-run another depositor's label;
// assocRoot the association set a withdrawal proves against while a
// provider is active (else zero).
func Transact(cur realm, proof, proofRoot, assocRoot, nullifier0, nullifier1, output0, output1, depositNonce []byte,
	extAmount, fee int64, recipient, relayer string, enc0, enc1 []byte) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	transact(cur, proof, proofRoot, assocRoot, nullifier0, nullifier1, output0, output1, depositNonce, extAmount, fee, recipient, relayer, enc0, enc1, nil, false)
}

// TransactFor is a withdrawal that only the calling realm (an adapter) can
// collect: the recipient must be the caller, and call, the adapter's
// instructions, must be what the owner's proof committed to (its hash is
// part of the external data). The adapter receives the withdrawal and must
// do exactly what call says, in the same transaction: for example swap the
// funds and deposit the result back as a new note for the owner. A relayer
// can submit it but cannot change the adapter, the call or the amounts.
func TransactFor(cur realm, proof, proofRoot, assocRoot, nullifier0, nullifier1, output0, output1, depositNonce []byte,
	extAmount, fee int64, recipient, relayer string, enc0, enc1, call []byte) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if extAmount >= 0 {
		panic("TransactFor is for withdrawals to an adapter")
	}
	if len(call) == 0 {
		panic("TransactFor needs call data")
	}
	if address(recipient) != cur.Previous().Address() {
		panic("only the adapter named as recipient may collect this withdrawal")
	}
	transact(cur, proof, proofRoot, assocRoot, nullifier0, nullifier1, output0, output1, depositNonce, extAmount, fee, recipient, relayer, enc0, enc1, call, false)
}

// Ragequit lets the original depositor take value from their own deposit
// back out publicly, to the address they deposited from, whether or not the
// association-set provider approves that deposit (Privacy Pools'
// "ragequit"). They give up privacy for it, never the funds.
//
// The caller proves two things, with the existing circuits:
//   - labelProof, an Insert proof that labelRoot is the root of a tree
//     holding only label (inserted at slot 0 of the empty tree, by this
//     caller), and
//   - proof, a withdrawal whose association root is labelRoot: every note
//     it spends carries this deposit's label (label mode guarantees every
//     note with value carries its deposit's label).
//
// The realm checks the caller made the deposit labelled label and pays
// only the caller: no relayer, no fee to one. The protocol fee applies as
// on any withdrawal. Only vaults with a provider (label mode) have it.
func Ragequit(cur realm, label, labelRoot, labelProof, proof, proofRoot, nullifier0, nullifier1, output0, output1 []byte,
	extAmount int64, enc0, enc1 []byte) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if ASP == "" {
		panic("this vault has no association-set provider: withdraw normally")
	}
	if extAmount >= 0 {
		panic("ragequit is a withdrawal")
	}
	if !isFieldElement(label) || isZero(label) {
		panic("label must be a non-zero canonical 32-byte field element")
	}
	caller := cur.Previous().Address()
	dep := labelSet.Get(string(label))
	if dep == nil {
		panic("no deposit has this label")
	}
	if d, _ := dep.(string); d != string(caller) {
		panic("only the original depositor can ragequit this deposit")
	}
	if !isFieldElement(labelRoot) || isZero(labelRoot) {
		panic("label root must be a non-zero canonical 32-byte field element")
	}
	inputs := make([][]byte, 0, 4+batchSize)
	inputs = append(inputs, []byte(emptyRoot), labelRoot, u64Field(0), label)
	for i := 1; i < batchSize; i++ {
		inputs = append(inputs, make([]byte, 32))
	}
	inputs = append(inputs, addressField(caller))
	if !verify(insertKey(), labelProof, inputs) {
		panic("invalid label tree proof")
	}
	transact(cur, proof, proofRoot, labelRoot, nullifier0, nullifier1, output0, output1, make([]byte, 32),
		extAmount, 0, string(caller), "", enc0, enc1, nil, true)
	chain.Emit("Ragequit", "label", hex.EncodeToString(label), "depositor", string(caller))
}

// ownLabel: Ragequit has already checked assocRoot (the caller's own
// one-label tree), so the provider's roots do not apply.
func transact(cur realm, proof, proofRoot, assocRoot, nullifier0, nullifier1, output0, output1, depositNonce []byte,
	extAmount, fee int64, recipient, relayer string, enc0, enc1, call []byte, ownLabel bool) {

	// Bounds the circuit relies on: the realm computes PublicAmount, so a
	// prover can never pick it.
	if extAmount <= -maxAmount || extAmount >= maxAmount || fee < 0 || fee >= maxAmount {
		panic("amount out of range")
	}
	if extAmount > 0 && fee != 0 {
		panic("deposits carry no relayer fee")
	}
	if extAmount < 0 && !address(recipient).IsValid() {
		panic("withdrawal needs a valid recipient")
	}
	if fee > 0 && !address(relayer).IsValid() {
		panic("fee needs a valid relayer")
	}
	if len(enc0) != cipherSize || len(enc1) != cipherSize {
		panic("encrypted outputs must be " + strconv.Itoa(cipherSize) + " bytes")
	}
	for _, b := range [][]byte{proofRoot, assocRoot, nullifier0, nullifier1, output0, output1} {
		if !isFieldElement(b) {
			panic("roots, nullifiers and outputs must be canonical 32-byte field elements")
		}
	}
	if len(depositNonce) != 32 {
		panic("deposit nonce must be 32 bytes")
	}
	// A zero leaf is Insert padding; the circuit makes one unprovable, but
	// refuse it here too.
	if isZero(output0) || isZero(output1) {
		panic("outputs must be non-zero")
	}
	depositLabel := make([]byte, 32)
	// Deposits carry a fresh, never-used label; nothing else carries one.
	if extAmount > 0 {
		checkDepositOpen()
		checkLimits(depositedFrom(cur.Previous().Address()), accounted, extAmount)
		if isZero(depositNonce) {
			panic("a deposit needs a nonce")
		}
		depositLabel = labelOf(cur.Previous().Address(), depositNonce)
		if labelUsed(depositLabel) {
			panic("deposit label already used")
		}
	} else if !isZero(depositNonce) {
		panic("only deposits carry a nonce")
	}
	// Value leaving the vault (a withdrawal, or a fee to a relayer, which
	// is just as much an exit) must prove its deposit is approved while a
	// provider is active.
	if !ownLabel {
		checkAssoc(assocRoot, extAmount < 0 || fee > 0)
	}
	if !isKnownRoot(string(proofRoot)) {
		panic("unknown or expired root")
	}
	if string(nullifier0) == string(nullifier1) {
		panic("duplicate nullifier")
	}
	if isSpent(nullifier0) || isSpent(nullifier1) {
		panic("note already spent")
	}
	// The Insert circuit range-checks all batchSize slots, so the last
	// batchSize-1 leaves can never be inserted: stop queueing before them.
	// Once full, the vault drains: withdrawals still work if both outputs
	// are the public zero note, which proves no value is left behind, and
	// those outputs are not stored, so the queue limit does not apply.
	draining := nextIndex+uint64(len(pending)/32)+2 > treeCapacity-(batchSize-1)
	if draining && (extAmount >= 0 || hex.EncodeToString(output0) != drainCommitment || hex.EncodeToString(output1) != drainCommitment) {
		panic("vault is full: only withdrawals of whole notes are accepted (both outputs the zero drain note)")
	}
	if !draining && len(pending)/32+2 > maxPending {
		panic("insertion queue is full; retry after the next Insert")
	}

	self := cur.Address()
	// Paying the vault itself would strand the value as unaccounted surplus.
	if (extAmount < 0 && address(recipient) == self) || (fee > 0 && address(relayer) == self) {
		panic("recipient and relayer cannot be the vault")
	}
	// Value in: the asset file decides what authorizes it (coins sent with
	// the call for GNOT; an allowance or a transfer in the same transaction
	// for a GRC20 token). It also reads the coin envelope, which must be
	// empty unless this is a GNOT deposit.
	in := int64(0)
	if extAmount > 0 {
		in = extAmount
	}
	receiveAsset(cur, accounted, in)

	inputs := [][]byte{
		proofRoot,
		publicAmount(extAmount - fee),
		extDataHash(string(self), recipient, relayer, extAmount, fee, enc0, enc1, call),
		nullifier0, nullifier1, output0, output1,
		depositLabel, labelMode(), assocRoot,
	}
	// The outputs' encryptions are public inputs: the circuit proves each
	// is the encryption of its note to the key the owner key commits to,
	// so a viewing key sees every note (verify checks each is canonical).
	for _, enc := range [][]byte{enc0, enc1} {
		for i := 0; i < cipherSize; i += 32 {
			inputs = append(inputs, enc[i:i+32])
		}
	}
	if !verify(transactKey(), proof, inputs) {
		panic("invalid transact proof")
	}

	markSpent(nullifier0)
	markSpent(nullifier1)
	appendNullifier(nullifier0)
	appendNullifier(nullifier1)
	if !draining {
		pending += string(output0) + string(output1)
		appendOutput(output0, enc0)
		appendOutput(output1, enc1)
	}
	if extAmount > 0 {
		recordDeposit(depositLabel, cur.Previous().Address(), extAmount)
		noteDeposit(cur.Previous().Address(), extAmount)
	}
	accounted += extAmount - fee
	txCount++
	switch {
	case extAmount > 0:
		record("d", extAmount)
	case extAmount < 0:
		record("w", -extAmount)
	default:
		record("t", 0)
	}

	if extAmount < 0 {
		// The protocol fee (if any) comes out of what leaves; the recipient
		// gets the rest.
		pfee := protocolFee(-extAmount)
		if out := -extAmount - pfee; out > 0 {
			sendAsset(cur, address(recipient), out)
		}
		if pfee > 0 {
			sendAsset(cur, address(Treasury), pfee)
		}
	}
	if fee > 0 {
		// The relayer fee leaves the vault too, so it pays the protocol fee
		// like a withdrawal does (else a private transfer with a large fee
		// to one's own address would be a fee-free exit). Relayers quote
		// fees grossed up to cover it.
		rfee := protocolFee(fee)
		if out := fee - rfee; out > 0 {
			sendAsset(cur, address(relayer), out)
		}
		if rfee > 0 {
			sendAsset(cur, address(Treasury), rfee)
		}
	}
	chain.Emit("Transact",
		"nullifier0", hex.EncodeToString(nullifier0),
		"nullifier1", hex.EncodeToString(nullifier1),
		"output0", hex.EncodeToString(output0),
		"output1", hex.EncodeToString(output1),
	)
}

// publicAmount encodes v as a field element: v for v >= 0, r - |v| below.
func publicAmount(v int64) []byte {
	if v >= 0 {
		return u64Field(uint64(v))
	}
	sub := u64Field(uint64(-v))
	out := make([]byte, 32)
	borrow := 0
	for i := 31; i >= 0; i-- {
		d := int(fieldModulus[i]) - int(sub[i]) - borrow
		if d < 0 {
			d += 256
			borrow = 1
		} else {
			borrow = 0
		}
		out[i] = byte(d)
	}
	return out
}

// extDataHash mirrors shielded.ExtData.Hash.
// extDataHash binds a transaction's external data, and the deployment it is
// for: this vault's address and the chain id come first, so a proof made
// for one vault (or chain) is invalid in any other, even one with the same
// keys and an equal root.
func extDataHash(vault, recipient, relayer string, extAmount, fee int64, enc0, enc1, call []byte) []byte {
	chainID := runtime.ChainID()
	buf := make([]byte, 0, len(extDomain)+len(vault)+len(chainID)+len(recipient)+len(relayer)+90+len(enc0)+len(enc1))
	buf = append(buf, extDomain...)
	buf = append(buf, vault...)
	buf = append(buf, 0)
	buf = append(buf, chainID...)
	buf = append(buf, 0)
	buf = append(buf, recipient...)
	buf = append(buf, 0)
	buf = append(buf, relayer...)
	buf = append(buf, 0)
	buf = append(buf, be64(uint64(extAmount))...)
	buf = append(buf, be64(uint64(fee))...)
	buf = append(buf, enc0...)
	buf = append(buf, enc1...)
	if len(call) > 0 {
		c := sha256.Sum256(call)
		buf = append(buf, c[:]...)
	}
	d := sha256.Sum256(buf)
	d[0] = 0
	return d[:]
}

// addressField matches note.AddressField in the prover: SHA-256 of the
// bech32 string with the first byte cleared, so it is always below r.
func addressField(a address) []byte {
	d := sha256.Sum256([]byte(string(a)))
	d[0] = 0
	return d[:]
}

const extDomain = "speakeasy-vault-v3\x00"

func be64(v uint64) []byte {
	out := make([]byte, 8)
	for i := 7; i >= 0; i-- {
		out[i] = byte(v)
		v >>= 8
	}
	return out
}

// Insert appends the oldest queued outputs (up to batchSize) to the tree.
// Anyone may call it; slots past the queue's end are zero in the proof.
func Insert(cur realm, newRoot, proof []byte) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	n := len(pending) / 32
	if n == 0 {
		panic("nothing to insert")
	}
	if n > batchSize {
		n = batchSize
	}
	if !isFieldElement(newRoot) {
		panic("root must be a canonical 32-byte field element")
	}
	inputs := make([][]byte, 0, 4+batchSize)
	inputs = append(inputs, []byte(root), newRoot, u64Field(nextIndex))
	for i := 0; i < batchSize; i++ {
		if i < n {
			inputs = append(inputs, []byte(pending[i*32:i*32+32]))
		} else {
			inputs = append(inputs, make([]byte, 32))
		}
	}
	// The proof names its submitter, so nobody can copy it from the
	// mempool and submit it (and take the inserter's reward) first.
	inputs = append(inputs, addressField(cur.Previous().Address()))
	if !verify(insertKey(), proof, inputs) {
		panic("invalid insert proof (the tree may have moved; resync and retry)")
	}
	for i := 0; i < n; i++ {
		appendCommitment(nextIndex, []byte(pending[i*32:i*32+32]))
		nextIndex++
	}
	pending = pending[n*32:]
	pushRoot(string(newRoot))
	chain.Emit("Insert",
		"start", strconv.FormatUint(nextIndex-uint64(n), 10),
		"count", strconv.Itoa(n),
		"root", hex.EncodeToString(newRoot),
	)
}

// ---------- queries ----------

const maxPage = 512

// Commitments returns up to count tree leaves from start, comma-separated hex.
func Commitments(start, count int) string {
	if start < 0 || count <= 0 || uint64(start) >= nextIndex {
		return ""
	}
	if count > maxPage {
		count = maxPage
	}
	out := make([]byte, 0, count*65)
	for i := start; i < start+count && uint64(i) < nextIndex; i++ {
		c := chunkData(uint64(i) / chunkSize)
		off := (i % chunkSize) * 32
		if i > start {
			out = append(out, ',')
		}
		n := len(out)
		out = append(out, make([]byte, 64)...)
		hex.Encode(out[n:], []byte(c[off:off+32]))
	}
	return string(out)
}

// Pending returns queued output commitments, comma-separated hex.
func Pending() string {
	out := make([]byte, 0, len(pending)/32*65)
	for off := 0; off+32 <= len(pending); off += 32 {
		if off > 0 {
			out = append(out, ',')
		}
		n := len(out)
		out = append(out, make([]byte, 64)...)
		hex.Encode(out[n:], []byte(pending[off:off+32]))
	}
	return string(out)
}

// VKDigest returns the SHA-256 (hex) of a compiled verifying key
// ("insert" or "transact").
func VKDigest(circuit string) string {
	var k verifyingKey
	switch circuit {
	case "insert":
		k = insertKey()
	case "transact":
		k = transactKey()
	default:
		return ""
	}
	sum := sha256.Sum256([]byte(k.alphaBeta + k.gamma + k.delta + k.ic))
	return hex.EncodeToString(sum[:])
}

func Root() string      { return hex.EncodeToString([]byte(root)) }
func NextIndex() uint64 { return nextIndex }

// Balance returns what is held for notes, in base units (the vault's total, public).
func Balance() int64 { return accounted }

func IsKnownRoot(rootHex string) bool {
	bz, err := hex.DecodeString(rootHex)
	return err == nil && isKnownRoot(string(bz))
}

func IsSpent(nullifierHex string) bool {
	bz, err := hex.DecodeString(nullifierHex)
	return err == nil && len(bz) == 32 && isSpent(bz)
}

// IsFull reports whether the vault has stopped queueing notes and only
// accepts whole-note withdrawals.
func IsFull() bool {
	return nextIndex+uint64(len(pending)/32)+2 > treeCapacity-(batchSize-1)
}

func Render(_ string) string {
	return warningBlock() + "# Speakeasy vault\n\n" +
		"Private payments in " + AssetSymbol() + ": deposit any amount, pay a speakeasy1 address with sender, recipient and amount hidden, and withdraw to any address.\n\n" +
		statusLink() +
		"| | |\n|---|---|\n" +
		"| Notes in tree | " + strconv.FormatUint(nextIndex, 10) + " |\n" +
		"| Awaiting insertion | " + strconv.Itoa(len(pending)/32) + " |\n" +
		"| Transactions | " + strconv.FormatInt(txCount, 10) + " |\n" +
		"| Held for notes | " + fmtAmount(accounted) + " |\n" +
		"| Current root | `" + Root() + "` |\n\n" +
		features() +
		about() +
		links()
}
