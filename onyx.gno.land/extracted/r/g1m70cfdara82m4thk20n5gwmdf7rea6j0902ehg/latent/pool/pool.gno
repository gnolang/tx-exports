// Package pool implements Latent Pool — a fixed-denomination shielded ugnot
// pool on Gno.land verified natively via BN254 Groth16 proofs.
//
// Depositors lock exact denominations of ugnot along with a cryptographic
// commitment into an Incremental Merkle Tree. Withdrawals prove membership and
// bind recipient, relayer, and relayer fee inside the ZK proof, enabling
// privacy-preserving payouts to fresh addresses without leaking fund origin.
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
)

const (
	DefaultTreeDepth    = 8
	DefaultDenomination = int64(1_000_000) // 1 GNOT (1,000,000 ugnot)
	NativeDenom         = "ugnot"
)

// ShieldedPool holds state for a single fixed-denomination privacy pool.
type ShieldedPool struct {
	ID              uint64
	Name            string
	Denomination    int64
	Tree            *imt.Tree
	VK              *groth16.VerifyingKey
	Commitments     map[string]bool
	Nullifiers      map[string]bool
	DepositCount    uint64
	WithdrawalCount uint64
}

var (
	nextPoolID uint64 = 1
	pools             = make(map[uint64]*ShieldedPool)
	poolOrder         = make([]uint64, 0)
)

func init() {
	// Pre-create Pool #1 (1 GNOT denomination) on deployment.
	createPoolInternal("1 GNOT Shielded Pool", DefaultDenomination, DefaultTreeDepth, DefaultVerifyingKey())
}

func createPoolInternal(name string, denomination int64, depth int, vk *groth16.VerifyingKey) uint64 {
	if denomination <= 0 {
		panic("pool: denomination must be positive")
	}
	if vk == nil {
		panic("pool: verifying key cannot be nil")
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
		Tree:         imt.NewSHA256(depth, imt.DefaultRootHistorySize),
		VK:           vk,
		Commitments:  make(map[string]bool),
		Nullifiers:   make(map[string]bool),
	}
	poolOrder = append(poolOrder, id)
	return id
}

// CreatePool deploys an additional shielded pool with a custom denomination and VK.
func CreatePool(cur realm, name string, denomination int64, depth int, vk *groth16.VerifyingKey) uint64 {
	if strings.TrimSpace(name) == "" {
		panic("pool: name cannot be empty")
	}
	id := createPoolInternal(name, denomination, depth, vk)
	chain.Emit(
		"LatentPoolCreated",
		"pool_id", strconv.FormatUint(id, 10),
		"name", name,
		"denomination", strconv.FormatInt(denomination, 10),
	)
	return id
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

// Deposit locks exact pool.Denomination ugnot and inserts commitmentHex into the pool IMT.
func Deposit(cur realm, poolID uint64, commitmentHex string) uint32 {
	// Gno v1.8 security invariant: OriginSend is only safe for direct EOA calls.
	if !cur.Previous().IsUserCall() {
		panic("pool: Deposit must be a direct user call")
	}

	p := mustPool(poolID)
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
	if !recipient.IsValid() {
		panic("pool: invalid recipient address")
	}
	if fee < 0 || fee > p.Denomination {
		panic("pool: fee out of bounds")
	}
	if fee > 0 && !relayer.IsValid() {
		panic("pool: invalid relayer address for non-zero fee")
	}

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

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	payout := p.Denomination - fee
	if payout > 0 {
		b.SendCoins(realmAddr, recipient, chain.NewCoins(chain.NewCoin(NativeDenom, payout)))
	}
	if fee > 0 {
		b.SendCoins(realmAddr, relayer, chain.NewCoins(chain.NewCoin(NativeDenom, fee)))
	}

	chain.Emit(
		"LatentPoolWithdraw",
		"pool_id", strconv.FormatUint(poolID, 10),
		"nullifier", nulKey,
		"recipient", recipient.String(),
		"relayer", relayer.String(),
		"fee", strconv.FormatInt(fee, 10),
	)
}

// GetPoolRoot returns the latest hex-encoded Merkle root for poolID.
func GetPoolRoot(poolID uint64) string {
	p := mustPool(poolID)
	r := p.Tree.Root()
	return hex.EncodeToString(r[:])
}

// IsNullifierSpent reports whether nullifierHex has already been spent in poolID.
func IsNullifierSpent(poolID uint64, nullifierHex string) bool {
	p := mustPool(poolID)
	n := mustParseFieldHex(nullifierHex, "nullifier")
	return p.Nullifiers[hex.EncodeToString(n[:])]
}

// Render exposes a native gnoweb Markdown dashboard of shielded pools.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# Latent Pool — Shielded `ugnot` Privacy Pools\n\n")
	sb.WriteString("Non-custodial zero-knowledge asset pools verified natively via `crypto/bn254` Groth16 proofs with permissionless Relayer fee binding.\n\n")

	sb.WriteString("| Pool ID | Name | Denomination | Anonymity Set (Deposits) | Withdrawals | Latest Merkle Root |\n")
	sb.WriteString("|---:|---|---:|---:|---:|---|\n")
	for _, pid := range poolOrder {
		p := pools[pid]
		r := p.Tree.Root()
		rHex := hex.EncodeToString(r[:])
		sb.WriteString("| " + strconv.FormatUint(p.ID, 10) +
			" | " + p.Name +
			" | " + strconv.FormatInt(p.Denomination, 10) + " " + NativeDenom +
			" | " + strconv.FormatUint(p.DepositCount, 10) +
			" | " + strconv.FormatUint(p.WithdrawalCount, 10) +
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

func mustParseFieldHex(h string, label string) [32]byte {
	b, err := hex.DecodeString(strings.TrimPrefix(h, "0x"))
	if err != nil || len(b) != 32 || !field.IsCanonicalBytes(b) {
		panic("pool: invalid canonical BN254 field hex for " + label)
	}
	var out [32]byte
	copy(out[:], b)
	return out
}

func mustParseProofHex(h string) groth16.Proof {
	b, err := hex.DecodeString(strings.TrimPrefix(h, "0x"))
	if err != nil {
		panic("pool: invalid proof hex")
	}
	p, ok := groth16.ParseProof(b)
	if !ok {
		panic("pool: proof must be 256 bytes (A|B|C)")
	}
	return p
}
