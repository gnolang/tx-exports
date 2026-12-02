package idox_token_v2

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	govDaoPath   = "gno.land/r/gov/dao"
	decimals     = 6
	unit         = int64(1_000_000)
	TotalCap     = int64(7_000_000) * unit // BTC / 3 = 7,000,000 IDOX
	AirdropShare = int64(2_310_000) * unit // 33% for AtomOne + GovDAO voters
	LpShare      = int64(1_750_000) * unit // 25% GnoSwap liquidity & incentives
	BuilderShare = int64(1_890_000) * unit // 27% AI-audited milestone rewards
	TreasuryShare = int64(1_050_000) * unit // 15% Core dev & AtomOne fee relay
	precision    = int64(1_000_000_000_000_000)
)

var (
	token   *grc20.Token
	ledger  *grc20.PrivateLedger
	govAddr address // Bootstrapper or GovDAO executor

	covRealmPath string
	airdropRoot         string
	airdropDeadline     int64
	airdropClaimed      *avl.Tree // address string -> bool
	airdropClaimedTotal int64
	lpSpent             int64
	builderSpent        int64
	treasurySpent       int64

	// O(1) Global Accumulator for 66.667% of minted $COV distributed to $IDOX holders
	covPerTokenStored int64
	userCovPaid       *avl.Tree // address string -> int64
	covAccrued        *avl.Tree // address string -> int64
	totalCovDistributed int64
)

func init(cur realm) {
	govAddr = cur.Previous().Address()
	if govAddr == "" {
		govAddr = cur.Address()
	}

	token, ledger = grc20.NewToken("Idox", "IDOX", decimals, seqid.ID(1), cur)
	grc20reg.Register(cross(cur), token, "")

	userCovPaid = avl.NewTree()
	covAccrued = avl.NewTree()
	airdropClaimed = avl.NewTree()

	// Mint exact 7,000,000 IDOX hard cap at genesis and lock supply forever.
	realmAddr := cur.Address()
	ledger.Mint(realmAddr, AirdropShare+LpShare+BuilderShare+TreasuryShare)
	if token.TotalSupply() != TotalCap {
		panic("genesis supply mismatch")
	}
}

// isGovAuthorized allows either the GovDAO realm execution context or bootstrap govAddr.
func isGovAuthorized(cur realm) bool {
	prev := cur.Previous()
	return prev.PkgPath() == govDaoPath || prev.Address() == govAddr
}

// GovSetCovRealm wires the authorized $COV realm that streams 2/3 of $ATONE burn mints here.
func GovSetCovRealm(cur realm, pkgPath string) {
	if !isGovAuthorized(cur) {
		panic("unauthorized: GovDAO execution required")
	}
	covRealmPath = pkgPath
}

// GovSetAirdropMerkleRoot sets the snapshot root for the 2,310,000 IDOX (33%) voter airdrop.
func GovSetAirdropMerkleRoot(cur realm, root string) {
	if !isGovAuthorized(cur) {
		panic("unauthorized: GovDAO execution required")
	}
	airdropRoot = root
}

// GovTransferGov transfers bootstrap control strictly to GovDAO (disabling solo key).
func GovRenounceBootstrap(cur realm) {
	if !isGovAuthorized(cur) {
		panic("unauthorized: GovDAO execution required")
	}
	govAddr = ""
}

// NotifyCovReward is called by r/edwin/cov_token to credit 66.667% of every $ATONE burn to $IDOX holders.
func NotifyCovReward(cur realm, covAmount int64) {
	if covRealmPath == "" || cur.Previous().PkgPath() != covRealmPath {
		panic("unauthorized: caller is not registered $COV realm")
	}
	if covAmount <= 0 {
		return
	}
	supply := token.TotalSupply()
	if supply > 0 {
		covPerTokenStored += mulDiv(covAmount, precision, supply)
		totalCovDistributed += covAmount
	}
}

func updateReward(addr address) {
	key := addr.String()
	bal := token.BalanceOf(addr)
	paid := getInt64(userCovPaid, key)
	earned := getInt64(covAccrued, key) + mulDiv(bal, covPerTokenStored-paid, precision)
	covAccrued.Set(key, earned)
	userCovPaid.Set(key, covPerTokenStored)
}

// PendingCov returns unclaimed $COV earned by an $IDOX holder.
func PendingCov(addr address) int64 {
	key := addr.String()
	bal := token.BalanceOf(addr)
	paid := getInt64(userCovPaid, key)
	return getInt64(covAccrued, key) + mulDiv(bal, covPerTokenStored-paid, precision)
}

// ConsumeClaimableCov resets a holder's accrued $COV balance when claimed via r/edwin/cov_token.
func ConsumeClaimableCov(cur realm, holder address) int64 {
	if covRealmPath == "" || cur.Previous().PkgPath() != covRealmPath {
		panic("unauthorized: caller is not registered $COV realm")
	}
	updateReward(holder)
	key := holder.String()
	amount := getInt64(covAccrued, key)
	covAccrued.Set(key, int64(0))
	return amount
}

// Standard GRC20 Methods (with O(1) reward checkpointing on balance changes)
func TotalSupply() int64                        { return token.TotalSupply() }
func BalanceOf(owner address) int64             { return token.BalanceOf(owner) }
func Allowance(owner, spender address) int64    { return token.Allowance(owner, spender) }

func Transfer(cur realm, to address, amount int64) {
	from := cur.Previous().Address()
	updateReward(from)
	updateReward(to)
	if err := ledger.Transfer(from, to, amount); err != nil {
		panic(err)
	}
}

func Approve(cur realm, spender address, amount int64) {
	owner := cur.Previous().Address()
	if err := ledger.Approve(owner, spender, amount); err != nil {
		panic(err)
	}
}

func TransferFrom(cur realm, from, to address, amount int64) {
	spender := cur.Previous().Address()
	updateReward(from)
	updateReward(to)
	if err := ledger.TransferFrom(spender, from, to, amount); err != nil {
		panic(err)
	}
}

func Render(path string) string {
	out := "# $IDOX Token & Covenant Accumulator\n\n"
	out += ufmt.Sprintf("- **Fixed Max Supply:** %d IDOX (`7,000,000` hard cap — BTC / 3)\n", TotalCap/unit)
	out += ufmt.Sprintf("- **Genesis Airdrop Pool (33%%):** %d / %d IDOX claimed (Deadline block: %d)\n", airdropClaimedTotal/unit, AirdropShare/unit, airdropDeadline)
	out += ufmt.Sprintf("- **Distributed Buckets:** LP %d/%d · Builder %d/%d · Treasury %d/%d IDOX\n", lpSpent/unit, LpShare/unit, builderSpent/unit, BuilderShare/unit, treasurySpent/unit, TreasuryShare/unit)
	out += ufmt.Sprintf("- **Registered $COV Realm:** `%s`\n", covRealmPath)
	out += ufmt.Sprintf("- **Total $COV Streamed to $IDOX Holders (66.667%% share):** %d ucov\n", totalCovDistributed)
	out += ufmt.Sprintf("- **Governance Authority:** `%s` (GovDAO)\n", govDaoPath)
	return out
}

func getInt64(t *avl.Tree, key string) int64 {
	if raw := t.Get(key); raw != nil {
		return raw.(int64)
	}
	return 0
}

func mul64(x, y uint64) (hi, lo uint64) {
	const m = 1<<32 - 1
	x0, x1 := x&m, x>>32
	y0, y1 := y&m, y>>32
	w0 := x0 * y0
	t := x1*y0 + w0>>32
	w1 := (t & m) + x0*y1
	return x1*y1 + t>>32 + w1>>32, x * y
}

func mulDiv(a, b, c int64) int64 {
	if a == 0 || b == 0 {
		return 0
	}
	hi, lo := mul64(uint64(a), uint64(b))
	uc, rem := uint64(c), hi
	var q uint64
	for i := 0; i < 64; i++ {
		carry := rem >> 63
		rem = (rem << 1) | (lo >> 63)
		lo <<= 1
		q <<= 1
		if carry != 0 || rem >= uc {
			rem -= uc
			q |= 1
		}
	}
	return int64(q)
}

func GovSetAirdropWindow(cur realm, rootHex string, claimDurationBlocks int64) {
	if !isGovAuthorized(cur) { panic("unauthorized: GovDAO execution required") }
	if len(rootHex) != 64 { panic("invalid Merkle root: expected 64-char hex SHA-256") }
	airdropRoot = rootHex
	airdropDeadline = runtime.ChainHeight() + claimDurationBlocks
}

func bytesLess(a, b []byte) bool {
	for i := 0; i < len(a) && i < len(b); i++ {
		if a[i] != b[i] { return a[i] < b[i] }
	}
	return len(a) < len(b)
}

func verifyMerkle(key string, amount int64, proofCSV, root string) bool {
	leaf := sha256.Sum256([]byte(ufmt.Sprintf("%s:%d", key, amount)))
	computed := leaf[:]
	if strings.TrimSpace(proofCSV) != "" {
		for _, sibHex := range strings.Split(proofCSV, ",") {
			sib, err := hex.DecodeString(sibHex)
			if err != nil || len(sib) != 32 { panic("invalid Merkle proof element") }
			var combined []byte
			if bytesLess(computed, sib) {
				combined = append(append(combined, computed...), sib...)
			} else {
				combined = append(append(combined, sib...), computed...)
			}
			sum := sha256.Sum256(combined)
			computed = sum[:]
		}
	}
	return hex.EncodeToString(computed) == root
}

func ClaimAirdrop(cur realm, amountUidox int64, proofCSV string) {
	if airdropRoot == "" { panic("airdrop not configured") }
	if airdropDeadline > 0 && runtime.ChainHeight() > airdropDeadline { panic("airdrop claim window has closed") }
	if amountUidox <= 0 || airdropClaimedTotal+amountUidox > AirdropShare { panic("invalid amount or exceeds 33% airdrop pool") }
	claimer := cur.Previous().Address()
	key := claimer.String()
	if airdropClaimed.Has(key) { panic("airdrop already claimed for this wallet") }
	if !verifyMerkle(key, amountUidox, proofCSV, airdropRoot) { panic("invalid Merkle proof for caller address") }
	airdropClaimed.Set(key, true)
	airdropClaimedTotal += amountUidox
	realmAddr := cur.Address()
	updateReward(realmAddr)
	updateReward(claimer)
	if err := ledger.Transfer(realmAddr, claimer, amountUidox); err != nil { panic(err) }
}

func GovClawbackUnclaimedAirdrop(cur realm, to address) {
	if !isGovAuthorized(cur) { panic("unauthorized: GovDAO execution required") }
	if airdropDeadline == 0 || runtime.ChainHeight() <= airdropDeadline { panic("airdrop claim window still active") }
	remaining := AirdropShare - airdropClaimedTotal
	if remaining <= 0 { panic("no unclaimed airdrop balance") }
	airdropClaimedTotal = AirdropShare
	realmAddr := cur.Address()
	updateReward(realmAddr)
	updateReward(to)
	if err := ledger.Transfer(realmAddr, to, remaining); err != nil { panic(err) }
}

func GovDistribute(cur realm, bucket string, to address, amountUidox int64) {
	if !isGovAuthorized(cur) { panic("unauthorized: GovDAO execution required") }
	if amountUidox <= 0 { panic("amount must be positive") }
	switch bucket {
	case "lp":
		if lpSpent+amountUidox > LpShare { panic("exceeds LP allocation cap") }
		lpSpent += amountUidox
	case "builder":
		if builderSpent+amountUidox > BuilderShare { panic("exceeds Builder allocation cap") }
		builderSpent += amountUidox
	case "treasury":
		if treasurySpent+amountUidox > TreasuryShare { panic("exceeds Treasury allocation cap") }
		treasurySpent += amountUidox
	default:
		panic("invalid bucket: use lp, builder, or treasury")
	}
	realmAddr := cur.Address()
	updateReward(realmAddr)
	updateReward(to)
	if err := ledger.Transfer(realmAddr, to, amountUidox); err != nil { panic(err) }
}
