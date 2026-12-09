// Package score is Tapster's deterministic buyer-side token scoring
// (spec 9.2, 24.9.2 — default table, Q5 [ĐỀ XUẤT]).
//
// Same input ⇒ same score. No LLM decides a score; an LLM may only explain it.
//
//   - Any critical finding ⇒ HONEYPOT, score 0, never verified.
//   - Otherwise 100 points across five groups: owner 25, liquidity 25,
//     tax 20, holders 15, code 15.
//   - ≥ 80 ⇒ ✓ Tapster Verified (Q3 default), 70–79 ⇒ "Đạt cơ bản" (basic),
//     < 70 ⇒ no positive label.
package score

import "strconv"

const RuleVersion = "score-v0.1"

// Labels.
const (
	LabelHoneypot = "HONEYPOT"
	LabelVerified = "VERIFIED"
	LabelBasic    = "BASIC"
	LabelNone     = "UNRATED"

	VerifiedMin = 80 // TODO(decision Q3): default 80
	BasicMin    = 70
)

// Input is the set of facts a scanner extracts from source + chain state.
// Percentages are in bps (1% = 100).
type Input struct {
	// --- critical facts (spec 9.2) ---
	BuyTaxBps            int
	SellTaxBps           int
	CanSell              bool // a simulated sell succeeds
	SellWhitelistOnly    bool
	OwnerUnboundedTax    bool // owner can raise tax without a cap
	HasBlacklistOrFreeze bool
	OwnerCanEditBalances bool // set balance, clawback, burn from others
	OwnerUnlimitedMint   bool
	HasLPWithdraw        bool

	// --- owner (25) ---
	MintRenounced    bool // or only the curve mints and stops at graduation
	NoDangerousAdmin bool // no tax/param/owner changes outside fixed rules
	CreatorPublic    bool // creator known and tax history readable

	// --- liquidity (25) ---
	LPLocked         bool
	HasLiquidity     bool
	GraduatedOrCurve bool // on GnoSwap, or liquidity held by the Tapster curve

	// --- tax & trading (20) ---
	TaxLockedOrRuled bool // locked forever, or only changes under taxpolicy rules
	NoTransferTax    bool

	// --- holders (15) ---
	Top10Bps   int // share of the top 10 holders, excluding pool/realm/locked
	CreatorBps int

	// --- code & transparency (15) ---
	SourceMatchesBlock bool // source readable on-chain and matches a verified template
	MetadataOnChain    bool
	NoScamPattern      bool // no known scam pattern; code hash history tracked
}

// Finding is one rule outcome.
type Finding struct {
	Code     string
	Critical bool
	Points   int // points granted (0 when failed)
	Max      int
	Message  string
}

// Result is the full evaluation.
type Result struct {
	Score       int
	Label       string
	Findings    []Finding
	RuleVersion string
}

func crit(code, msg string) Finding { return Finding{Code: code, Critical: true, Message: msg} }

// Evaluate scores an Input.
func Evaluate(in Input) Result {
	var crits []Finding
	if in.BuyTaxBps >= 5000 || in.SellTaxBps >= 5000 {
		crits = append(crits, crit("TAX_GE_50", "buy or sell tax is 50% or more"))
	}
	if !in.CanSell || in.SellWhitelistOnly {
		crits = append(crits, crit("CANNOT_SELL", "selling is impossible or whitelist-only"))
	}
	if in.OwnerUnboundedTax {
		crits = append(crits, crit("UNBOUNDED_TAX", "owner can raise the tax without a limit"))
	}
	if in.HasBlacklistOrFreeze {
		crits = append(crits, crit("BLACKLIST", "owner can blacklist or freeze wallets"))
	}
	if in.OwnerCanEditBalances {
		crits = append(crits, crit("EDIT_BALANCES", "owner can change balances or take/burn tokens from other wallets"))
	}
	if in.OwnerUnlimitedMint {
		crits = append(crits, crit("UNLIMITED_MINT", "owner can mint without limit"))
	}
	if in.HasLPWithdraw {
		crits = append(crits, crit("LP_WITHDRAW", "liquidity can be withdrawn from the pool"))
	}
	if len(crits) > 0 {
		return Result{Score: 0, Label: LabelHoneypot, Findings: crits, RuleVersion: RuleVersion}
	}

	var fs []Finding
	add := func(code string, ok bool, pts int, msg string) {
		f := Finding{Code: code, Max: pts, Message: msg}
		if ok {
			f.Points = pts
		}
		fs = append(fs, f)
	}
	// owner 25
	add("MINT_RENOUNCED", in.MintRenounced, 10, "mint authority renounced or curve-only")
	add("NO_ADMIN", in.NoDangerousAdmin, 10, "no dangerous admin powers")
	add("CREATOR_PUBLIC", in.CreatorPublic, 5, "creator public, tax history readable")
	// liquidity 25
	add("LP_LOCKED", in.LPLocked, 15, "LP locked (no withdraw function)")
	add("HAS_LIQUIDITY", in.HasLiquidity, 5, "real liquidity on-chain")
	add("GRADUATED_OR_CURVE", in.GraduatedOrCurve, 5, "on GnoSwap or held by the Tapster curve")
	// tax 20
	add("TAX_LE_5", in.BuyTaxBps <= 500 && in.SellTaxBps <= 500, 10, "buy/sell tax ≤ 5%")
	add("TAX_RULED", in.TaxLockedOrRuled, 5, "tax locked or changes only under fixed rules")
	add("SELL_OK", in.CanSell && in.NoTransferTax, 5, "sell works, no transfer tax")
	// holders 15
	add("TOP10_LE_50", in.Top10Bps <= 5000, 8, "top 10 holders ≤ 50%")
	add("CREATOR_LE_10", in.CreatorBps <= 1000, 7, "creator holds ≤ 10%")
	// code 15
	add("SOURCE_MATCH", in.SourceMatchesBlock, 8, "on-chain source matches a verified template")
	add("METADATA", in.MetadataOnChain, 4, "metadata/social links on-chain")
	add("NO_SCAM_PATTERN", in.NoScamPattern, 3, "no known scam pattern, code hash tracked")

	total := 0
	for _, f := range fs {
		total += f.Points
	}
	return Result{Score: total, Label: LabelFor(total, false), Findings: fs, RuleVersion: RuleVersion}
}

// LabelFor maps a score to its label.
func LabelFor(score int, critical bool) string {
	switch {
	case critical:
		return LabelHoneypot
	case score >= VerifiedMin:
		return LabelVerified
	case score >= BasicMin:
		return LabelBasic
	default:
		return LabelNone
	}
}

// Summary is a one-line human summary, e.g. "VERIFIED 92/100".
func (r Result) Summary() string {
	return r.Label + " " + strconv.Itoa(r.Score) + "/100"
}
