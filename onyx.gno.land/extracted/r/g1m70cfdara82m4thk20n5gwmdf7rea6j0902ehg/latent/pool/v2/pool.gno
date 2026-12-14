// Package pool (v2) implements Latent Pool — a fixed-denomination shielded ugnot
// pool on Gno.land with:
//   1. Pre-Quantum Private Mode: native crypto/bn254 Groth16 withdrawals over a
//      trustless on-chain SHA-256 Incremental Merkle Tree + permissionless
//      relayer fee binding.
//   2. LAWS-Aligned Quantum Sunset Turnstile: a one-way circuit breaker that
//      freezes BN254 Groth16 withdrawals under a demonstrated quantum threat
//      and unlocks EmergencyExitPQ — 100% hash-only withdrawals verified via
//      SHA-256 Merkle inclusion + dual-hash (SHA-256 + Keccak-256) WOTS+
//      post-quantum signatures committed secretly inside the deposit leaf:
//          secret     = SHA256_253(noteEntropy, pqPKHash)
//          commitment = SHA256_253(nullifier, secret)
//      Both eras share the exact same nullifier set, preventing cross-era
//      double spends and mempool front-running without relying on BN254 or
//      secp256k1 during emergency recovery.
package pool

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/field"
	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/groth16"
	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/imt"
	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/wots"
)

const (
	DefaultTreeDepth    = 8
	DefaultDenomination = int64(1_000_000) // 1 GNOT (1,000,000 ugnot)
	NativeDenom         = "ugnot"
	DefaultGuardian     = address("g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg")
)

// ShieldedPool holds state for a single fixed-denomination privacy pool with
// LAWS-aligned Quantum Sunset circuit breaker support.
type ShieldedPool struct {
	ID              uint64
	Name            string
	Denomination    int64
	Guardian        address
	QuantumSunset   bool
	SunsetReason    string
	Tree            *imt.Tree
	VK              *groth16.VerifyingKey
	Commitments     map[string]bool
	Nullifiers      map[string]bool
	DepositCount    uint64
	WithdrawalCount uint64
	PQExitCount     uint64
}

var (
	nextPoolID uint64 = 1
	pools             = make(map[uint64]*ShieldedPool)
	poolOrder         = make([]uint64, 0)
)

func init() {
	// Pool #1: Production 1 GNOT Shielded Pool (active BN254 Groth16 + PQ-ready notes).
	createPoolInternal("1 GNOT Shielded Pool (PQ-Ready)", DefaultDenomination, DefaultTreeDepth, DefaultVerifyingKey(), DefaultGuardian)
}

func createPoolInternal(name string, denomination int64, depth int, vk *groth16.VerifyingKey, guardian address) uint64 {
	if denomination <= 0 {
		panic("pool: denomination must be positive")
	}
	if vk == nil {
		panic("pool: verifying key cannot be nil")
	}
	if !guardian.IsValid() {
		panic("pool: invalid sunset guardian address")
	}
	expectedIC := 6
	if vk.HasCommitment {
		expectedIC = 7
	}
	if len(vk.IC) != expectedIC {
		panic("pool: verifying key must accept exactly 5 public inputs")
	}
	id := nextPoolID
	nextPoolID++
	pools[id] = &ShieldedPool{
		ID:           id,
		Name:         name,
		Denomination: denomination,
		Guardian:     guardian,
		Tree:         imt.NewSHA256(depth, imt.DefaultRootHistorySize),
		VK:           vk,
		Commitments:  make(map[string]bool),
		Nullifiers:   make(map[string]bool),
	}
	poolOrder = append(poolOrder, id)
	return id
}

// CreatePool deploys an additional shielded pool with a custom denomination,
// verifying key, and Quantum Sunset guardian.
func CreatePool(cur realm, name string, denomination int64, depth int, vk *groth16.VerifyingKey, guardian address) uint64 {
	if strings.TrimSpace(name) == "" {
		panic("pool: name cannot be empty")
	}
	if vk == nil {
		vk = DefaultVerifyingKey()
	}
	if guardian == "" {
		guardian = cur.Previous().Address()
	}
	id := createPoolInternal(name, denomination, depth, vk, guardian)
	chain.Emit(
		"LatentPoolCreated",
		"pool_id", strconv.FormatUint(id, 10),
		"name", name,
		"denomination", strconv.FormatInt(denomination, 10),
		"guardian", guardian.String(),
	)
	return id
}

// CreateDefaultPool is a convenience entry point callable directly via gnokey
// maketx call (using DefaultVerifyingKey and DefaultTreeDepth).
func CreateDefaultPool(cur realm, name string, denomination int64, guardian address) uint64 {
	return CreatePool(cur, name, denomination, DefaultTreeDepth, DefaultVerifyingKey(), guardian)
}

// HashToField253 deterministically maps arbitrary bytes into BN254 Fr (< 2^253 < R).
func HashToField253(data []byte) [32]byte {
	sum := sha256.Sum256(data)
	sum[0] &= 0x1f
	return sum
}

func int64ToField32(v int64) [32]byte {
	var out [32]byte
	binary.BigEndian.PutUint64(out[24:32], uint64(v))
	return out
}

// DerivePQNoteCommitment deterministically computes the hidden secret, leaf
// commitment, and shared nullifierHash for a post-quantum-ready note:
//
//	secret        = SHA256_253(noteEntropy, pqPKHash)
//	commitment    = SHA256_253(nullifier, secret)
//	nullifierHash = SHA256_253(nullifier, 1)
func DerivePQNoteCommitment(nullifier, noteEntropy, pqPKHash [32]byte) (secret, commitment, nullifierHash [32]byte) {
	secret = imt.HashSHA256Field(noteEntropy, pqPKHash)
	commitment = imt.HashSHA256Field(nullifier, secret)
	var one32 [32]byte
	one32[31] = 1
	nullifierHash = imt.HashSHA256Field(nullifier, one32)
	return secret, commitment, nullifierHash
}

// ExitMessagePQ returns the canonical domain-separated bytes signed by the
// depositor's one-time dual-hash WOTS+ key during Quantum Sunset recovery.
func ExitMessagePQ(poolID uint64, nullifierHashHex string, recipient, relayer address, fee int64) []byte {
	return []byte(
		"latent-pq-exit-v1|" +
			strconv.FormatUint(poolID, 10) + "|" +
			nullifierHashHex + "|" +
			recipient.String() + "|" +
			relayer.String() + "|" +
			strconv.FormatInt(fee, 10),
	)
}

// Deposit locks exact pool.Denomination ugnot and inserts commitmentHex into the pool IMT.
func Deposit(cur realm, poolID uint64, commitmentHex string) uint32 {
	if !cur.Previous().IsUserCall() {
		panic("pool: Deposit must be a direct user call")
	}

	p := mustPool(poolID)
	if p.QuantumSunset {
		panic("pool: deposits frozen under Quantum Sunset")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != NativeDenom || sent[0].Amount != p.Denomination {
		panic("pool: must send exact denomination " + strconv.FormatInt(p.Denomination, 10) + NativeDenom)
	}

	commit := mustParseFieldHex(commitmentHex, "commitment")
	normHex := hex.EncodeToString(commit[:])
	if p.Commitments[normHex] {
		panic("pool: commitment already deposited")
	}

	idx, newRoot := p.Tree.Insert(commit)
	p.Commitments[normHex] = true
	p.DepositCount++

	chain.Emit(
		"LatentPoolDeposit",
		"pool_id", strconv.FormatUint(poolID, 10),
		"leaf_index", strconv.FormatUint(uint64(idx), 10),
		"commitment", normHex,
		"root", hex.EncodeToString(newRoot[:]),
	)
	return idx
}

// Withdraw verifies a BN254 Groth16 withdrawal proof, marks the nullifier spent,
// and pays (Denomination - fee) to recipient and fee to relayer.
// Automatically frozen when QuantumSunset is activated to prevent Shor forgery.
func Withdraw(
	cur realm,
	poolID uint64,
	rootHex string,
	nullifierHex string,
	recipient address,
	relayer address,
	fee int64,
	proofHex string,
) {
	p := mustPool(poolID)
	if p.QuantumSunset {
		panic("pool: Groth16 withdrawals frozen under Quantum Sunset; use EmergencyExitPQ")
	}
	validatePayoutParams(p, recipient, relayer, fee)

	root := mustParseFieldHex(rootHex, "root")
	if !p.Tree.IsKnownRoot(root) {
		panic("pool: unknown Merkle root")
	}

	nullifier := mustParseFieldHex(nullifierHex, "nullifier")
	nulKey := hex.EncodeToString(nullifier[:])
	if p.Nullifiers[nulKey] {
		panic("pool: nullifier already spent")
	}

	proof := mustParseProofHex(proofHex)

	recipientField := HashToField253([]byte(recipient.String()))
	var relayerField [32]byte
	if relayer != "" {
		relayerField = HashToField253([]byte(relayer.String()))
	}
	feeField := int64ToField32(fee)

	pubInputs := [][32]byte{root, nullifier, recipientField, relayerField, feeField}
	if !groth16.Verify(p.VK, proof, pubInputs) {
		panic("pool: invalid Groth16 withdrawal proof")
	}

	// Checks-Effects-Interactions: mark spent before moving coins.
	p.Nullifiers[nulKey] = true
	p.WithdrawalCount++
	payoutShieldedNote(cur, p, recipient, relayer, fee)

	chain.Emit(
		"LatentPoolWithdraw",
		"pool_id", strconv.FormatUint(poolID, 10),
		"nullifier", nulKey,
		"recipient", recipient.String(),
		"relayer", relayer.String(),
		"fee", strconv.FormatInt(fee, 10),
	)
}

// ActivateQuantumSunset triggers the one-way LAWS circuit breaker on poolID.
// Once active, Deposits and BN254 Groth16 Withdrawals are permanently halted
// and only 100% hash-based EmergencyExitPQ recoveries are permitted.
func ActivateQuantumSunset(cur realm, poolID uint64, reason string) {
	p := mustPool(poolID)
	caller := cur.Previous().Address()
	if caller != p.Guardian {
		panic("pool: only sunset guardian can activate Quantum Sunset")
	}
	if p.QuantumSunset {
		panic("pool: Quantum Sunset already active")
	}
	reason = strings.TrimSpace(reason)
	if reason == "" {
		reason = "BN254 quantum circuit breaker activated"
	}

	p.QuantumSunset = true
	p.SunsetReason = reason
	frozenRoot := p.Tree.Root()

	chain.Emit(
		"LatentQuantumSunsetActivated",
		"pool_id", strconv.FormatUint(poolID, 10),
		"guardian", caller.String(),
		"frozen_root", hex.EncodeToString(frozenRoot[:]),
		"reason", reason,
	)
}

// EmergencyExitPQ allows a depositor to recover their unspent note during
// Quantum Sunset using ZERO elliptic curves and ZERO pairings:
//   - Pure SHA-256 note commitment & Merkle inclusion proof against the frozen root
//   - Pure dual-hash (SHA-256 + Keccak-256) WOTS+ signature over (poolID, nullifierHash, recipient, relayer, fee)
//   - Shared cross-era nullifier map blocking double spends from pre-sunset Groth16 withdrawals
func EmergencyExitPQ(
	cur realm,
	poolID uint64,
	nullifierHex string,
	noteEntropyHex string,
	pqPubSeedHex string,
	pqPKHashHex string,
	merklePathHex string,
	leafIndex uint32,
	recipient address,
	relayer address,
	fee int64,
	wotsSigHex string,
) {
	p := mustPool(poolID)
	if !p.QuantumSunset {
		panic("pool: EmergencyExitPQ is only enabled after Quantum Sunset")
	}
	validatePayoutParams(p, recipient, relayer, fee)

	nullifier := mustParseFieldHex(nullifierHex, "nullifier")
	noteEntropy := mustParse32Hex(noteEntropyHex, "noteEntropy")
	pqPubSeed := mustParse32Hex(pqPubSeedHex, "pqPubSeed")
	pqPKHash := mustParse32Hex(pqPKHashHex, "pqPKHash")

	_, commitment, nullifierHash := DerivePQNoteCommitment(nullifier, noteEntropy, pqPKHash)
	nulKey := hex.EncodeToString(nullifierHash[:])
	if p.Nullifiers[nulKey] {
		panic("pool: nullifier already spent")
	}

	// 1. Verify leafIndex bounds and pure SHA-256 Merkle inclusion against the frozen pool root.
	if leafIndex >= p.Tree.Size() {
		panic("pool: leafIndex out of bounds")
	}
	siblings := mustParseMerklePathHex(merklePathHex, p.Tree.Depth())
	computedRoot := computeMerkleRootSHA256(commitment, siblings, leafIndex)
	if computedRoot != p.Tree.Root() {
		panic("pool: invalid SHA-256 Merkle inclusion proof")
	}

	// 2. Verify pure dual-hash WOTS+ signature binding recipient, relayer, and fee.
	sigBytes, err := hex.DecodeString(strings.TrimPrefix(wotsSigHex, "0x"))
	if err != nil || len(sigBytes) != wots.SigSize {
		panic("pool: invalid WOTS+ signature encoding or length")
	}
	exitMsg := ExitMessagePQ(poolID, nulKey, recipient, relayer, fee)
	if !wots.Verify(pqPKHash, pqPubSeed, exitMsg, sigBytes) {
		panic("pool: invalid post-quantum WOTS+ exit signature")
	}

	// 3. Checks-Effects-Interactions: mark nullifier spent before moving coins.
	p.Nullifiers[nulKey] = true
	p.PQExitCount++
	payoutShieldedNote(cur, p, recipient, relayer, fee)

	chain.Emit(
		"LatentPoolPQExit",
		"pool_id", strconv.FormatUint(poolID, 10),
		"nullifier", nulKey,
		"leaf_index", strconv.FormatUint(uint64(leafIndex), 10),
		"recipient", recipient.String(),
		"relayer", relayer.String(),
		"fee", strconv.FormatInt(fee, 10),
	)
}

func validatePayoutParams(p *ShieldedPool, recipient, relayer address, fee int64) {
	if !recipient.IsValid() {
		panic("pool: invalid recipient address")
	}
	if fee < 0 || fee > p.Denomination {
		panic("pool: fee out of bounds")
	}
	if fee > 0 && !relayer.IsValid() {
		panic("pool: invalid relayer address for non-zero fee")
	}
	if relayer != "" && !relayer.IsValid() {
		panic("pool: invalid relayer address")
	}
}

func payoutShieldedNote(cur realm, p *ShieldedPool, recipient, relayer address, fee int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	payout := p.Denomination - fee
	if payout > 0 {
		b.SendCoins(realmAddr, recipient, chain.NewCoins(chain.NewCoin(NativeDenom, payout)))
	}
	if fee > 0 {
		b.SendCoins(realmAddr, relayer, chain.NewCoins(chain.NewCoin(NativeDenom, fee)))
	}
}

func computeMerkleRootSHA256(leaf [32]byte, siblings [][32]byte, leafIndex uint32) [32]byte {
	cur := leaf
	idx := leafIndex
	for level := 0; level < len(siblings); level++ {
		if idx&1 == 0 {
			cur = imt.HashSHA256Field(cur, siblings[level])
		} else {
			cur = imt.HashSHA256Field(siblings[level], cur)
		}
		idx >>= 1
	}
	return cur
}

// GetPoolRoot returns the latest hex-encoded Merkle root for poolID.
func GetPoolRoot(poolID uint64) string {
	p := mustPool(poolID)
	r := p.Tree.Root()
	return hex.EncodeToString(r[:])
}

// IsQuantumSunset reports whether poolID has triggered its LAWS quantum circuit breaker.
func IsQuantumSunset(poolID uint64) bool {
	return mustPool(poolID).QuantumSunset
}

// IsNullifierSpent reports whether nullifierHex has already been spent in poolID
// (either via pre-sunset Groth16 Withdraw or post-sunset EmergencyExitPQ).
func IsNullifierSpent(poolID uint64, nullifierHex string) bool {
	p := mustPool(poolID)
	n := mustParseFieldHex(nullifierHex, "nullifier")
	return p.Nullifiers[hex.EncodeToString(n[:])]
}

// Render exposes a native gnoweb Markdown dashboard of shielded pools and Quantum Sunset status.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Latent Pool v2 — Shielded `ugnot` Pools with LAWS Quantum Sunset Turnstile\n\n")
	sb.WriteString("Non-custodial zero-knowledge asset pools verified natively via `crypto/bn254` Groth16 proofs, ")
	sb.WriteString("paired with an additive **LAWS-aligned Quantum Sunset** circuit breaker and pure dual-hash (`SHA-256 + Keccak-256`) **WOTS+** emergency recovery.\n\n")

	sb.WriteString("| Pool ID | Name | Mode | Denomination | Deposits | Groth16 Exits | PQ WOTS+ Exits | Latest Merkle Root |\n")
	sb.WriteString("|---:|---|---|---:|---:|---:|---:|---|\n")
	for _, pid := range poolOrder {
		p := pools[pid]
		r := p.Tree.Root()
		rHex := hex.EncodeToString(r[:])
		mode := "ACTIVE (BN254 Groth16)"
		if p.QuantumSunset {
			mode = "QUANTUM SUNSET (WOTS+ Only)"
		}
		sb.WriteString("| " + strconv.FormatUint(p.ID, 10) +
			" | " + p.Name +
			" | " + mode +
			" | " + strconv.FormatInt(p.Denomination, 10) + " " + NativeDenom +
			" | " + strconv.FormatUint(p.DepositCount, 10) +
			" | " + strconv.FormatUint(p.WithdrawalCount, 10) +
			" | " + strconv.FormatUint(p.PQExitCount, 10) +
			" | `" + rHex[:16] + "...` |\n")
	}
	return sb.String()
}

func mustPool(id uint64) *ShieldedPool {
	p, ok := pools[id]
	if !ok {
		panic("pool: pool not found")
	}
	return p
}

func mustParse32Hex(h string, label string) [32]byte {
	b, err := hex.DecodeString(strings.TrimPrefix(h, "0x"))
	if err != nil || len(b) != 32 {
		panic("pool: invalid 32-byte hex for " + label)
	}
	var out [32]byte
	copy(out[:], b)
	return out
}

func mustParseFieldHex(h string, label string) [32]byte {
	b, err := hex.DecodeString(strings.TrimPrefix(h, "0x"))
	if err != nil || len(b) != 32 || !field.IsCanonicalBytes(b) {
		panic("pool: invalid canonical BN254 field hex for " + label)
	}
	var out [32]byte
	copy(out[:], b)
	return out
}

func mustParseMerklePathHex(h string, depth int) [][32]byte {
	b, err := hex.DecodeString(strings.TrimPrefix(h, "0x"))
	if err != nil || len(b) != depth*32 {
		panic("pool: invalid Merkle path hex length")
	}
	out := make([][32]byte, depth)
	for i := 0; i < depth; i++ {
		copy(out[i][:], b[i*32:(i+1)*32])
	}
	return out
}

func mustParseProofHex(h string) groth16.Proof {
	b, err := hex.DecodeString(strings.TrimPrefix(h, "0x"))
	if err != nil {
		panic("pool: invalid proof hex")
	}
	p, ok := groth16.ParseProof(b)
	if !ok {
		panic("pool: proof must be 256 bytes (snarkjs) or 384 bytes (gnark BSB22)")
	}
	return p
}
