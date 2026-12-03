package cov_token_v3

import (
	"strings"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	idox_token "gno.land/r/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/idox_token_v2"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	govDaoPath       = "gno.land/r/gov/dao"
	blocksPerDay     = int64(43200)
	OneCovUnit       = int64(1_000_000) // 1.000000 COV (6 decimals)
	HalfCovUnit      = int64(500_000)   // 0.500000 COV (15-day half-claim)
)

var (
	token   *grc20.Token
	ledger  *grc20.PrivateLedger
	govAddr address

	attestors      *avl.Tree // address string -> bool (GovDAO-approved oracle signers)
	processedBurns *avl.Tree // atomoneTxHash -> int64 (minted ucov)

	// Genesis 1-COV-per-wallet drop (AtomOne Photon burners + GnoSwap GNS/xGNS stakers)
	genesisMerkleRoot    string    // hex-encoded 32-byte SHA-256 Merkle root
	genesisClaimDeadline int64     // block height after which claiming closes
	genesisClaimed       *avl.Tree // address string -> bool
	totalGenesisClaimed  int64

	// 15-day post-airdrop half-claim (>=100 PHOTON burned)
	bonusMerkleRoot    string
	bonusClaimDeadline int64
	bonusClaimed       *avl.Tree
	totalBonusClaimed  int64

	maxMintPerBurn int64
	dailyMintLimit int64
	dailyMinted    int64
	windowStartBk  int64
	paused         bool

	totalAtoneBurned int64
	totalCovMinted   int64
)

func init(cur realm) {
	govAddr = cur.Previous().Address()
	if govAddr == "" {
		govAddr = cur.Address()
	}

	token, ledger = grc20.NewToken("Covenant", "COV", 6, seqid.ID(1), cur)
	grc20reg.Register(cross(cur), token, "")

	attestors = avl.NewTree()
	processedBurns = avl.NewTree()
	genesisClaimed = avl.NewTree()
	bonusClaimed = avl.NewTree()

	// Bootstrap initial attestor; GovDAO manages attestor set in production.
	attestors.Set(govAddr.String(), true)

	maxMintPerBurn = 100_000_000_000   // 100,000 COV max per single burn proof
	dailyMintLimit = 1_000_000_000_000 // 1,000,000 COV rolling 24h guardrail
	windowStartBk = runtime.ChainHeight()
}

func isGovAuthorized(cur realm) bool {
	prev := cur.Previous()
	return prev.PkgPath() == govDaoPath || prev.Address() == govAddr
}

// GovSetAttestor adds or removes an oracle attestor via GovDAO execution.
func GovSetAttestor(cur realm, attestor address, active bool) {
	if !isGovAuthorized(cur) {
		panic("unauthorized: GovDAO execution required")
	}
	if active {
		attestors.Set(attestor.String(), true)
	} else {
		attestors.Remove(attestor.String())
	}
}

// GovSetMintGuardrails updates daily/per-tx $COV mint caps or emergency pause via GovDAO.
func GovSetMintGuardrails(cur realm, maxPerBurn int64, dailyLimit int64, isPaused bool) {
	if !isGovAuthorized(cur) {
		panic("unauthorized: GovDAO execution required")
	}
	maxMintPerBurn = maxPerBurn
	dailyMintLimit = dailyLimit
	paused = isPaused
}

// GovSetGenesisDrop configures the Merkle root and claim deadline (in blocks) for the
// 1 $COV per wallet genesis drop (AtomOne MsgMintPhoton burners + GnoSwap GNS stakers).
func GovSetGenesisDrop(cur realm, merkleRootHex string, claimDurationBlocks int64) {
	if !isGovAuthorized(cur) {
		panic("unauthorized: GovDAO execution required")
	}
	if len(merkleRootHex) != 64 {
		panic("invalid Merkle root: expected 64-char hex SHA-256")
	}
	genesisMerkleRoot = merkleRootHex
	genesisClaimDeadline = runtime.ChainHeight() + claimDurationBlocks
}

// ClaimGenesisCov lets any qualifying AtomOne Photon burner or GnoSwap GNS staker
// claim their 1 $COV (1,000,000 ucov) allocation using a sorted-pair SHA-256 Merkle proof.
// Leaf format: sha256(addr.String() + ":" + strconv(amountUcov))
func ClaimGenesisCov(cur realm, amountUcov int64, proofCSV string) {
	var proofHex []string
	if strings.TrimSpace(proofCSV) != "" {
		proofHex = strings.Split(proofCSV, ",")
	}
	if paused {
		panic("guardrail blocked: $COV claims are paused")
	}
	if genesisMerkleRoot == "" {
		panic("genesis drop not configured")
	}
	if runtime.ChainHeight() > genesisClaimDeadline {
		panic("genesis claim window has closed")
	}
	if amountUcov != OneCovUnit && amountUcov != 2*OneCovUnit {
		panic("invalid genesis allocation: must be 1 COV (or 2 COV if dual-eligible)")
	}

	claimer := cur.Previous().Address()
	key := claimer.String()
	if genesisClaimed.Has(key) {
		panic("genesis $COV already claimed for this wallet")
	}

	leaf := sha256.Sum256([]byte(ufmt.Sprintf("%s:%d", key, amountUcov)))
	computed := leaf[:]

	for _, siblingHex := range proofHex {
		sibling, err := hex.DecodeString(siblingHex)
		if err != nil || len(sibling) != 32 {
			panic("invalid Merkle proof element")
		}
		var combined []byte
		if bytesLess(computed, sibling) {
			combined = append(append(combined, computed...), sibling...)
		} else {
			combined = append(append(combined, sibling...), computed...)
		}
		sum := sha256.Sum256(combined)
		computed = sum[:]
	}

	if hex.EncodeToString(computed) != genesisMerkleRoot {
		panic("invalid Merkle proof for caller address")
	}

	genesisClaimed.Set(key, true)
	totalGenesisClaimed += amountUcov
	totalCovMinted += amountUcov
	ledger.Mint(claimer, amountUcov)
}

func bytesLess(a, b []byte) bool {
	for i := 0; i < len(a) && i < len(b); i++ {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return len(a) < len(b)
}

// RecordAtoneBurn verifies a relayed AtomOne MsgMintPhoton burn and mints $COV:
// - 66.667% (2/3) streamed pro-rata to all $IDOX holders
// - 33.333% (1/3) minted directly to the $ATONE burner's derived Gno address
func RecordAtoneBurn(cur realm, atomoneTxHash string, burnerGnoAddr address, atoneBurnedUatone int64, covToMint int64) {
	if paused {
		panic("guardrail blocked: $COV minting is paused")
	}
	caller := cur.Previous().Address().String()
	raw := attestors.Get(caller)
	if raw == nil || !raw.(bool) {
		panic("unauthorized: caller is not an active GovDAO-approved oracle attestor")
	}
	if atomoneTxHash == "" || processedBurns.Has(atomoneTxHash) {
		panic("invalid or already-processed AtomOne burn tx hash")
	}
	if covToMint <= 0 || covToMint > maxMintPerBurn {
		panic("guardrail blocked: covToMint exceeds MaxMintPerBurn")
	}

	now := runtime.ChainHeight()
	if now-windowStartBk >= blocksPerDay {
		windowStartBk = now
		dailyMinted = 0
	}
	if dailyMinted+covToMint > dailyMintLimit {
		panic("guardrail blocked: exceeds DailyMintLimit")
	}

	// Exact 2/3 to $IDOX holders, 1/3 to $ATONE burn initiator.
	idoxHolderShare := (covToMint * 2) / 3
	initiatorShare := covToMint - idoxHolderShare

	processedBurns.Set(atomoneTxHash, covToMint)
	dailyMinted += covToMint
	totalAtoneBurned += atoneBurnedUatone
	totalCovMinted += covToMint

	// 1. Mint 33.333% directly to the wallet that initiated the $ATONE burn.
	if initiatorShare > 0 {
		ledger.Mint(burnerGnoAddr, initiatorShare)
	}

	// 2. Mint 66.667% to the $COV realm escrow and credit $IDOX holders O(1).
	if idoxHolderShare > 0 {
		ledger.Mint(cur.Address(), idoxHolderShare)
		idox_token.NotifyCovReward(cross(cur), idoxHolderShare)
	}
}

// ClaimIdoxHolderCov lets any $IDOX holder withdraw their accumulated 66.667% share of $COV.
func ClaimIdoxHolderCov(cur realm) int64 {
	holder := cur.Previous().Address()
	claimable := idox_token.ConsumeClaimableCov(cross(cur), holder)
	if claimable <= 0 {
		panic("no claimable $COV rewards")
	}
	if err := ledger.Transfer(cur.Address(), holder, claimable); err != nil {
		panic(err)
	}
	return claimable
}

// Standard GRC20 Methods
func TotalSupply() int64                     { return token.TotalSupply() }
func BalanceOf(owner address) int64          { return token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return token.Allowance(owner, spender) }

func Transfer(cur realm, to address, amount int64) {
	if err := ledger.Transfer(cur.Previous().Address(), to, amount); err != nil {
		panic(err)
	}
}

func Approve(cur realm, spender address, amount int64) {
	if err := ledger.Approve(cur.Previous().Address(), spender, amount); err != nil {
		panic(err)
	}
}

func TransferFrom(cur realm, from, to address, amount int64) {
	if err := ledger.TransferFrom(cur.Previous().Address(), from, to, amount); err != nil {
		panic(err)
	}
}

func Render(path string) string {
	out := "# $COV (Covenant) Burn-to-Mint & Genesis Drop Engine\n\n"
	out += "Minted from verified AtomOne `$ATONE` → `$PHOTON` burns plus a **1 $COV** genesis drop to every historical Photon burner and `$GNS` staker.\n\n"
	out += "| Metric | Value |\n"
	out += "| :--- | :--- |\n"
	out += ufmt.Sprintf("| **Total $COV Minted** | %d ucov |\n", totalCovMinted)
	out += ufmt.Sprintf("| **Genesis 1-COV Drop Claimed** | %d ucov (Deadline block: %d) |\n", totalGenesisClaimed, genesisClaimDeadline)
	out += ufmt.Sprintf("| **15-Day Half-Claim Bonus** | %d ucov (Deadline block: %d) |\n", totalBonusClaimed, bonusClaimDeadline)
	out += ufmt.Sprintf("| **Total $ATONE Burned** | %d uatone |\n", totalAtoneBurned)
	out += "| **Ongoing Burn Split** | **66.667% (2/3)** to `$IDOX` Holders · **33.333% (1/3)** to Burn Initiator |\n"
	out += ufmt.Sprintf("| **Daily Mint Guardrail** | %d / %d ucov |\n", dailyMinted, dailyMintLimit)
	out += ufmt.Sprintf("| **Governance Control** | `%s` (GovDAO) |\n", govDaoPath)
	return out
}

// GovSetBonusDrop sets the Merkle root and claim window for the 15-day >=100 PHOTON half-claim.
func GovSetBonusDrop(cur realm, merkleRootHex string, claimDurationBlocks int64) {
	if !isGovAuthorized(cur) {
		panic("unauthorized: GovDAO execution required")
	}
	if len(merkleRootHex) != 64 {
		panic("invalid Merkle root: expected 64-char hex SHA-256")
	}
	bonusMerkleRoot = merkleRootHex
	bonusClaimDeadline = runtime.ChainHeight() + claimDurationBlocks
}

// ClaimBonusCov lets wallets that minted >=100 PHOTON in the 15-day post-drop window
// claim their half-claim bonus (0.5 COV flat, or 50% of 1/3/5 COV tiers up to 2.5 COV).
func ClaimBonusCov(cur realm, amountUcov int64, proofCSV string) {
	if paused {
		panic("guardrail blocked: $COV claims are paused")
	}
	if bonusMerkleRoot == "" {
		panic("15-day bonus drop not configured")
	}
	if runtime.ChainHeight() > bonusClaimDeadline {
		panic("15-day bonus claim window has closed")
	}
	if amountUcov < HalfCovUnit || amountUcov > 5*HalfCovUnit {
		panic("invalid bonus allocation: must be between 0.5 and 2.5 COV")
	}

	claimer := cur.Previous().Address()
	key := claimer.String()
	if bonusClaimed.Has(key) {
		panic("15-day bonus $COV already claimed for this wallet")
	}

	var proofHex []string
	if strings.TrimSpace(proofCSV) != "" {
		proofHex = strings.Split(proofCSV, ",")
	}

	leaf := sha256.Sum256([]byte(ufmt.Sprintf("%s:%d", key, amountUcov)))
	computed := leaf[:]
	for _, siblingHex := range proofHex {
		sibling, err := hex.DecodeString(siblingHex)
		if err != nil || len(sibling) != 32 {
			panic("invalid Merkle proof element")
		}
		var combined []byte
		if bytesLess(computed, sibling) {
			combined = append(append(combined, computed...), sibling...)
		} else {
			combined = append(append(combined, sibling...), computed...)
		}
		sum := sha256.Sum256(combined)
		computed = sum[:]
	}

	if hex.EncodeToString(computed) != bonusMerkleRoot {
		panic("invalid bonus Merkle proof for caller address")
	}

	bonusClaimed.Set(key, true)
	totalBonusClaimed += amountUcov
	totalCovMinted += amountUcov
	ledger.Mint(claimer, amountUcov)
}
