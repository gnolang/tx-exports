// Package resolver is the oracle realm of Gaze.
//
// It ports Resolver.sol. The Solidity contract reads arbitrary state through
// staticcall. A Gno realm cannot perform arbitrary external calls, so the same
// condition types are evaluated against values that a registered relayer signs
// and reports. Every report enters a dispute window before it can settle a
// market, which adds the challenge period the Solidity contract does not have.
// A market that receives no report by its close plus an expiry grace settles NO.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package resolver

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"chain"
	"chain/runtime/unsafe"
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/mpt"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// Kind is the condition type of a market.
type Kind int

const (
	// Scalar compares a single reported value against a threshold.
	Scalar Kind = iota
	// Ratio compares two reported values, scaled by 1e18.
	Ratio
	// Boolean treats any nonzero value as true.
	Boolean
	// Range checks that a value falls inside an inclusive interval.
	Range
)

// MinExpiryGrace is the shortest reporting window after the close of a report
// market, in seconds. A market keeps taking a first report for its dispute
// window after the close, and for at least this long, so a market with a zero
// or short dispute window still leaves the relayers an hour to report the value
// at the close before ResolveExpiredFalse may settle it NO.
const MinExpiryGrace int64 = 3600

// Comparison operators.
type Op int

const (
	EQ Op = iota
	GT
	LT
	GTE
	LTE
	NEQ
)

// Report is one signed observation.
type Report struct {
	Value     *uint256.Uint
	ValueB     *uint256.Uint
	Timestamp int64
	Reporter  address
	Settled   bool
	Finalized bool
}

// Market is the oracle side record of a conditional market.
type Market struct {
	MarketId     string
	Kind         Kind
	Op           Op
	Threshold    *uint256.Uint
	Upper        *uint256.Uint
	Dispute      int64
	Reported     bool
	Finalized    bool
	Outcome      bool
	CreatedAt    int64
	Report       *Report
}

var (
	owner       address
	markets     *avl.Tree // marketId -> *Market
	marketIndex *avl.Tree
	marketCount int
	relayers    *avl.Tree // address string -> ed25519 public key string
	requireSig  bool
)

func init() {
	markets = avl.NewTree()
	marketIndex = avl.NewTree()
	relayers = avl.NewTree()
	// Deployment and init are one transaction, so the origin caller is the
	// account that deployed the realm.
	owner = unsafe.OriginCaller()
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

func indexKey(i int) string {
	out := strconv.Itoa(i)
	for len(out) < 10 {
		out = "0" + out
	}
	return out
}

// Owner returns the account that administers the relayers and the signature
// requirement.
func Owner() address {
	return owner
}

// TransferOwnership hands the administration of the relayers to a new owner,
// which must be a canonical address.
func TransferOwnership(cur realm, next address) {
	requireOwner()
	errors.RequireAddress("owner", next)
	owner = next
	chain.Emit("OwnershipTransferred", "owner", next.String())
}

func requireOwner() {
	if callerAddr() != owner {
		errors.Fail(errors.Unauthorized, "caller is not the owner")
	}
}

// SetRequireSignature toggles the signature requirement for reports. Only the
// owner may change it.
func SetRequireSignature(cur realm, required bool) {
	requireOwner()
	requireSig = required
}

// RegisterRelayer authorizes a relayer key, or replaces the key of a registered
// relayer. Only the owner registers relayers, and a relayer must be a canonical
// address. The key is the ed25519 public key in hex. mpt.HexToBytes reads one
// key from many spellings (a 0x prefix, upper case digits, a missing leading
// zero), so the resolver stores the key as its 32 bytes in 64 lower case hex
// digits, as the state oracle does, and refuses a string that is not 32 bytes
// of hex.
func RegisterRelayer(cur realm, relayer address, pubKey string) {
	requireOwner()
	errors.RequireAddress("relayer", relayer)
	key, ok := mpt.HexToBytes(pubKey)
	if !ok || len(key) != 32 {
		errors.Fail(errors.Validation, "public key must be 32 bytes of hex")
	}
	relayers.Set(relayer.String(), hex.EncodeToString(key))
}

// RevokeRelayer removes a relayer, which can then no longer report. Only the
// owner revokes relayers.
func RevokeRelayer(cur realm, relayer address) {
	requireOwner()
	if !relayers.Has(relayer.String()) {
		errors.Fail(errors.NotFound, "relayer is not registered")
	}
	relayers.Remove(relayer.String())
}

// IsRelayer reports whether an address may report.
func IsRelayer(relayer address) bool {
	return relayers.Has(relayer.String())
}

// CreateMarket opens a conditional market and the matching collateral market
// for its caller, who is the creator of the market (pamm.CreateMarketFor). The
// other constructors of this realm call it in their own frame, so their caller
// is the creator.
func CreateMarket(
	cur realm, description string, kind Kind, op Op, threshold, upper string,
	close int64, dispute int64, canClose bool,
) (string, string) {
	return createMarket(cur, description, kind, op, math.ParseDecimal(threshold), math.ParseDecimal(upper),
		close, dispute, canClose)
}

func createMarket(
	cur realm, description string, kind Kind, op Op, threshold, upper *uint256.Uint,
	close int64, dispute int64, canClose bool,
) (string, string) {
	if close <= nowUnix() {
		errors.Fail(errors.Validation, "invalid close time")
	}
	validateCondition(kind, op, threshold, upper)
	if dispute < 0 {
		errors.Fail(errors.Timing, "invalid dispute window")
	}
	marketId, noId := pamm.CreateMarketFor(cross(cur), cur.Previous().Address(), description, thisAddr(),
		pamm.CollateralUgnot, close, canClose)
	m := &Market{
		MarketId:  marketId,
		Kind:      kind,
		Op:        op,
		Threshold: threshold.Clone(),
		Upper:     upper.Clone(),
		Dispute:   dispute,
		CreatedAt: nowUnix(),
	}
	markets.Set(marketId, m)
	marketIndex.Set(indexKey(marketCount), marketId)
	marketCount++
	return marketId, noId
}

// GetMarket returns a copy of the oracle record of a market. The copy shares no
// pointer with the stored record, so a caller in another realm cannot write the
// condition or the report through it.
func GetMarket(marketId string) Market {
	m := *getMarket(marketId)
	m.Threshold = m.Threshold.Clone()
	m.Upper = m.Upper.Clone()
	if m.Report != nil {
		report := *m.Report
		report.Value = report.Value.Clone()
		report.ValueB = report.ValueB.Clone()
		m.Report = &report
	}
	return m
}

// getMarket returns the stored oracle record of a market.
func getMarket(marketId string) *Market {
	v := markets.Get(marketId)
	if v == nil {
		errors.Fail(errors.NotFound, "unknown market")
	}
	return v.(*Market)
}

// SubmitReport records an observation for a market. When signatures are required the
// caller must present a signature from a registered relayer over the report
// payload. A market takes its first report until its reporting window ends, at
// its close plus its expiry grace, which is when ResolveExpiredFalse may settle
// it instead. A report that replaces an earlier one is accepted until the
// market settles, and its dispute window starts again.
func SubmitReport(cur realm, marketId, first, second, signature string) {
	m := getMarket(marketId)
	if m.Finalized {
		errors.Fail(errors.State, "market already settled")
	}
	if hasProofBinding(marketId) {
		errors.Fail(errors.State, "market settles from a state proof")
	}
	if !m.Reported && reportWindowEnded(m, pamm.CloseOf(marketId), nowUnix()) {
		errors.Fail(errors.Timing, "the reporting window has ended")
	}
	value, valueB := math.ParseDecimal(first), math.ParseDecimal(second)
	relayer := callerAddr()
	if requireSig {
		if signature == "" {
			errors.Fail(errors.State, "signature required")
		}
		pub := relayers.Get(relayer.String())
		if pub == nil {
			errors.Fail(errors.Unauthorized, "reporter is not registered")
		}
		payload := marketId + "|" + value.String() + "|" + valueB.String()
		if !ed25519.Verify(hexToBytes(pub.(string)), []byte(payload), hexToBytes(signature)) {
			errors.Fail(errors.Validation, "invalid signature")
		}
	} else if !IsRelayer(relayer) {
		errors.Fail(errors.Unauthorized, "reporter is not registered")
	}
	m.Report = &Report{
		Value:     value.Clone(),
		ValueB:    valueB.Clone(),
		Timestamp: nowUnix(),
		Reporter:  relayer,
	}
	m.Reported = true
}

func validateCondition(kind Kind, op Op, threshold, upper *uint256.Uint) {
	if kind < Scalar || kind > Range {
		errors.Fail(errors.Validation, "unknown condition kind")
	}
	if op < EQ || op > NEQ {
		errors.Fail(errors.Validation, "unknown comparison operator")
	}
	if kind == Range && threshold.Gt(upper) {
		errors.Fail(errors.Validation, "range lower bound exceeds upper bound")
	}
	if kind == Boolean && threshold.Gt(uint256.One()) {
		errors.Fail(errors.Validation, "boolean threshold must be zero or one")
	}
}

// expiryGrace returns how long after its close a report market keeps taking a
// first report: its dispute window, and at least MinExpiryGrace.
func expiryGrace(m *Market) int64 {
	if m.Dispute > MinExpiryGrace {
		return m.Dispute
	}
	return MinExpiryGrace
}

// reportWindowEnded reports whether the expiry grace of a market has passed since
// its close. It compares the time since the close with the grace instead of
// adding the grace to the close, which would overflow for a close or a dispute
// window near the largest int64.
func reportWindowEnded(m *Market, close, now int64) bool {
	return now >= close && now-close >= expiryGrace(m)
}

// Early close is an opt-in for a positive observation. A negative report
// remains provisional until the deadline, even after its dispute period.
func reportReady(m *Market, info pamm.MarketView, outcome bool, now int64) bool {
	return !m.Finalized && !info.Resolved && m.Report != nil &&
		now-m.Report.Timestamp >= m.Dispute && (now >= info.Close || (info.CanClose && outcome))
}

// Finalize settles the report after the dispute window and resolves the market.
func Finalize(cur realm, marketId string) bool {
	m := getMarket(marketId)
	if m.Finalized {
		errors.Fail(errors.State, "market already settled")
	}
	if !m.Reported {
		errors.Fail(errors.State, "no report to settle")
	}
	info := pamm.MarketInfo(marketId)
	now := nowUnix()
	outcome := evaluate(m)
	if !reportReady(m, info, outcome, now) {
		errors.Fail(errors.Timing, "report is not ready to settle")
	}
	if now < info.Close {
		pamm.CloseMarket(cross(cur), marketId)
	}
	pamm.Resolve(cross(cur), marketId, outcome)
	m.Finalized = true
	m.Outcome = outcome
	return outcome
}

// evaluate applies the condition of a market to its report.
func evaluate(m *Market) bool {
	switch m.Kind {
	case Boolean:
		value := uint256.Zero()
		if !m.Report.Value.IsZero() {
			value = uint256.One()
		}
		return compare(m.Op, value, m.Threshold)
	case Ratio:
		if m.Report.ValueB.IsZero() {
			return compare(m.Op, maxUint(), m.Threshold)
		}
		scaled := math.MulDiv(m.Report.Value, math.Q(), m.Report.ValueB)
		return compare(m.Op, scaled, m.Threshold)
	case Range:
		return m.Report.Value.Gte(m.Threshold) && m.Report.Value.Lte(m.Upper)
	default:
		return compare(m.Op, m.Report.Value, m.Threshold)
	}
}

func compare(op Op, a, b *uint256.Uint) bool {
	switch op {
	case EQ:
		return a.Eq(b)
	case GT:
		return a.Gt(b)
	case LT:
		return a.Lt(b)
	case GTE:
		return a.Gte(b)
	case LTE:
		return a.Lte(b)
	case NEQ:
		return !a.Eq(b)
	}
	return false
}

func maxUint() *uint256.Uint {
	return new(uint256.Uint).SetAllOne()
}

// IsResolved reports whether the market is finalized, so that other realms and
// clients can query the outcome without reading the market realm.
func IsResolved(marketId string) bool {
	v := markets.Get(marketId)
	if v == nil {
		return false
	}
	return v.(*Market).Finalized
}

// OutcomeOf returns the finalized outcome.
func OutcomeOf(marketId string) bool {
	return getMarket(marketId).Outcome
}

// MarketCount returns the number of oracle markets.
func MarketCount() int {
	return marketCount
}

// MarketAt returns the market id at an index.
func MarketAt(i int) (string, bool) {
	v := marketIndex.Get(indexKey(i))
	if v == nil {
		return "", false
	}
	return v.(string), true
}

// ReportOf returns the report of a market.
func ReportOf(marketId string) (bool, int64, *uint256.Uint) {
	m := getMarket(marketId)
	if m.Report == nil {
		return false, 0, uint256.Zero()
	}
	return true, m.Report.Timestamp, m.Report.Value.Clone()
}

// Render shows the oracle registry.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Gaze resolver\n\n")
	b.WriteString("markets: " + strconv.Itoa(marketCount) + "\n")
	b.WriteString("relayers: " + strconv.Itoa(relayers.Size()) + "\n")
	b.WriteString("signatures required: " + boolString(requireSig) + "\n")
	if path == "" {
		for i := 0; i < marketCount; i++ {
			id, _ := MarketAt(i)
			m := getMarket(id)
			b.WriteString("\n## " + id + "\n")
			b.WriteString("- kind: " + strconv.Itoa(int(m.Kind)) + "\n")
			b.WriteString("- threshold: " + m.Threshold.String() + "\n")
			b.WriteString("- reported: " + boolString(m.Reported) + "\n")
			b.WriteString("- finalized: " + boolString(m.Finalized) + "\n")
			if m.Finalized {
				b.WriteString("- outcome: " + boolString(m.Outcome) + "\n")
			}
		}
		b.WriteString(renderStorage())
		b.WriteString(renderPayout())
		return b.String()
	}
	m := getMarket(path)
	b.WriteString("\nmarket " + path + "\n")
	b.WriteString("- kind: " + strconv.Itoa(int(m.Kind)) + "\n")
	b.WriteString("- op: " + strconv.Itoa(int(m.Op)) + "\n")
	b.WriteString("- threshold: " + m.Threshold.String() + "\n")
	b.WriteString("- upper: " + m.Upper.String() + "\n")
	b.WriteString("- dispute window: " + strconv.FormatInt(m.Dispute, 10) + "\n")
	if !hasProofBinding(path) {
		b.WriteString("- expiry grace: " + strconv.FormatInt(expiryGrace(m), 10) + "\n")
	}
	b.WriteString("- reported: " + boolString(m.Reported) + "\n")
	b.WriteString("- finalized: " + boolString(m.Finalized) + "\n")
	return b.String()
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func hexToBytes(s string) []byte {
	out := make([]byte, len(s)/2)
	for i := 0; i < len(out); i++ {
		out[i] = byte(hexVal(s[2*i])<<4 | hexVal(s[2*i+1]))
	}
	return out
}

func hexVal(c byte) byte {
	switch {
	case c >= '0' && c <= '9':
		return c - '0'
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10
	}
	errors.Fail(errors.Validation, "invalid hex")
	return 0
}
