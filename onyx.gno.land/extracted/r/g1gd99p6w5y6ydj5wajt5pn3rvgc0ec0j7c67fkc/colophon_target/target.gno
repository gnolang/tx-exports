// Package colophon_target is an independent governed protocol realm whose live
// parameters can ONLY be mutated by the authorized Colophon governor realm via
// Interrealm v2 cross(cur) dispatch verified by cur.Previous().PkgPath().
//
// Implements gno.land/p/.../conviction.GovernedTarget so Colophon (and any
// ecosystem realm adopting p/conviction) can verify live parameter state before
// merging a living specification diff and mutate it atomically at ExecutePR.
package colophon_target

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/conviction"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	targetPkgPath       = "gno.land/r/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/colophon_target"
	defaultGovernorPath = "gno.land/r/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/colophon"
	maxReceiptsRetained = 64
)

// GovernedParam represents one live protocol parameter controlled by an
// on-chain Living Specification ratified through Colophon.
type GovernedParam struct {
	Key               string
	Value             string
	Description       string
	MinVal            int64
	MaxVal            int64
	IsIntBounds       bool
	LastUpdatedHeight int64
	LastCharterID     int64
	LastSpecID        int64
	LastPRID          int64
	LastSpecVersion   int64
}

// ExecutionReceipt is an immutable cross-realm provenance audit entry written
// atomically at the exact block height a specification Patch PR executes.
type ExecutionReceipt struct {
	ReceiptID       int64
	BlockHeight     int64
	GovernorPkgPath string
	CharterID       int64
	SpecID          int64
	PRID            int64
	SpecVersion     int64
	ParamKey        string
	OldVal          string
	NewVal          string
}

var (
	authorizedGovernor = defaultGovernorPath
	params             = avl.NewTree() // paramKey -> *GovernedParam
	paramOrder         []string
	receipts           []ExecutionReceipt
	nextReceiptID      int64 = 1
	targetAdapter            = &adapter{}
)

func init() {
	seedParam("SandboxFeeBps", "250", "Sandbox settlement fee (basis points, 0..2500)", 0, 2500, true)
	seedParam("FeeBps", "250", "Protocol settlement fee rate (basis points, 0..2500)", 0, 2500, true)
	seedParam("MaxSlippageBps", "100", "Maximum clearing slippage tolerance (basis points, 5..1000)", 5, 1000, true)
	seedParam("ReserveRatioBps", "2000", "Minimum treasury reserve ratio floor (basis points, 500..8000)", 500, 8000, true)
	seedParam("EpochRewardBps", "400", "Contributor epoch patronage distribution cap (basis points, 0..2000)", 0, 2000, true)
}

func seedParam(key, val, desc string, minV, maxV int64, bounded bool) {
	p := &GovernedParam{
		Key:               key,
		Value:             val,
		Description:       desc,
		MinVal:            minV,
		MaxVal:            maxV,
		IsIntBounds:       bounded,
		LastUpdatedHeight: runtime.ChainHeight(),
	}
	params.Set(key, p)
	paramOrder = append(paramOrder, key)
}

// adapter bridges top-level realm state to the conviction.GovernedTarget
// cross-realm interface while keeping the receiver owned by this code realm.
type adapter struct{}

func (a *adapter) TargetPkgPath() string {
	return TargetPkgPath()
}

func (a *adapter) GetGovernedParam(paramKey string) (string, bool) {
	return GetGovernedParam(paramKey)
}

func (a *adapter) ApplyGovernedParam(
	cur realm,
	charterID, specID, prID, specVersion int64,
	paramKey, expectedOldVal, newVal string,
) {
	applyGovernedParamInternal(cur, charterID, specID, prID, specVersion, paramKey, expectedOldVal, newVal)
}

// Adapter returns the conviction.GovernedTarget capability for this realm.
func Adapter() conviction.GovernedTarget {
	return targetAdapter
}

// TargetPkgPath returns the canonical package path of this governed realm.
func TargetPkgPath() string {
	return targetPkgPath
}

// AuthorizedGovernor returns the exact governor realm PkgPath permitted to
// invoke ApplyGovernedParam via cross(cur).
func AuthorizedGovernor() string {
	return authorizedGovernor
}

// GetGovernedParam returns the current live value of paramKey.
func GetGovernedParam(paramKey string) (string, bool) {
	v := params.Get(paramKey)
	if v == nil {
		return "", false
	}
	return v.(*GovernedParam).Value, true
}

// ApplyGovernedParam atomically mutates a live governed parameter when called
// cross-realm via cross(cur) by the authorized Colophon governor realm.
//
// Enforces:
//  1. Interrealm v2 caller identity: cur.Previous().IsCode() && cur.Previous().PkgPath() == authorizedGovernor.
//  2. Compare-And-Swap (CAS) guard: current live value MUST equal expectedOldVal.
//  3. Parameter safety bounds (e.g., bps integer bounds).
//  4. Immutable ExecutionReceipt provenance recording + on-chain event emission.
func ApplyGovernedParam(
	cur realm,
	charterID, specID, prID, specVersion int64,
	paramKey, expectedOldVal, newVal string,
) {
	applyGovernedParamInternal(cur, charterID, specID, prID, specVersion, paramKey, expectedOldVal, newVal)
}

func applyGovernedParamInternal(
	cur realm,
	charterID, specID, prID, specVersion int64,
	paramKey, expectedOldVal, newVal string,
) {
	prev := cur.Previous()
	if !prev.IsCode() || prev.PkgPath() != authorizedGovernor {
		panic(ufmt.Sprintf("colophon_target: unauthorized caller %q (expected governor %q)", prev.PkgPath(), authorizedGovernor))
	}

	raw := params.Get(paramKey)
	if raw == nil {
		panic(ufmt.Sprintf("colophon_target: unknown parameter %q", paramKey))
	}
	p := raw.(*GovernedParam)
	ownerCharter, ownerSpec := int64(1), int64(2)
	switch paramKey {
	case "ReserveRatioBps", "EpochRewardBps":
		ownerSpec = 1
	case "SandboxFeeBps":
		ownerCharter, ownerSpec = 2, 3
	}
	if charterID != ownerCharter || specID != ownerSpec {
		panic("colophon_target: wrong authoritative charter or spec")
	}

	if p.Value != expectedOldVal {
		panic(ufmt.Sprintf("colophon_target: CAS mismatch for %q (live=%q, expected=%q)", paramKey, p.Value, expectedOldVal))
	}
	if newVal == "" || newVal == expectedOldVal {
		panic("colophon_target: invalid or unchanged new parameter value")
	}
	if p.IsIntBounds {
		parsed, err := strconv.ParseInt(newVal, 10, 64)
		if err != nil {
			panic(ufmt.Sprintf("colophon_target: parameter %q requires integer value, got %q", paramKey, newVal))
		}
		if parsed < p.MinVal || parsed > p.MaxVal {
			panic(ufmt.Sprintf("colophon_target: parameter %q=%d outside safe bounds [%d, %d]", paramKey, parsed, p.MinVal, p.MaxVal))
		}
	}

	nowH := runtime.ChainHeight()
	oldVal := p.Value
	p.Value = newVal
	p.LastUpdatedHeight = nowH
	p.LastCharterID = charterID
	p.LastSpecID = specID
	p.LastPRID = prID
	p.LastSpecVersion = specVersion

	rec := ExecutionReceipt{
		ReceiptID:       nextReceiptID,
		BlockHeight:     nowH,
		GovernorPkgPath: prev.PkgPath(),
		CharterID:       charterID,
		SpecID:          specID,
		PRID:            prID,
		SpecVersion:     specVersion,
		ParamKey:        paramKey,
		OldVal:          oldVal,
		NewVal:          newVal,
	}
	nextReceiptID++
	if len(receipts) >= maxReceiptsRetained {
		receipts = append(receipts[1:], rec)
	} else {
		receipts = append(receipts, rec)
	}

	chain.Emit("GovernedParamUpdated",
		"param", paramKey,
		"oldVal", oldVal,
		"newVal", newVal,
		"charterID", strconv.FormatInt(charterID, 10),
		"specID", strconv.FormatInt(specID, 10),
		"prID", strconv.FormatInt(prID, 10),
		"specVersion", strconv.FormatInt(specVersion, 10),
		"governor", prev.PkgPath(),
	)
}

// ReceiptCount returns the total number of retained execution receipts.
func ReceiptCount() int {
	return len(receipts)
}

// GetTargetStateJSON exports complete live parameter state and cross-realm
// provenance receipts as deterministic JSON for vm/qeval web studio consumers.
func GetTargetStateJSON() string {
	var b strings.Builder
	b.WriteString(`{"pkgPath":`)
	writeJSONStr(&b, targetPkgPath)
	b.WriteString(`,"authorizedGovernor":`)
	writeJSONStr(&b, authorizedGovernor)
	b.WriteString(`,"chainHeight":`)
	b.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"params":[`)
	for i, k := range paramOrder {
		if i > 0 {
			b.WriteByte(',')
		}
		p := params.Get(k).(*GovernedParam)
		b.WriteString(`{"key":`)
		writeJSONStr(&b, p.Key)
		b.WriteString(`,"value":`)
		writeJSONStr(&b, p.Value)
		b.WriteString(`,"description":`)
		writeJSONStr(&b, p.Description)
		b.WriteString(`,"minVal":`)
		b.WriteString(strconv.FormatInt(p.MinVal, 10))
		b.WriteString(`,"maxVal":`)
		b.WriteString(strconv.FormatInt(p.MaxVal, 10))
		b.WriteString(`,"lastUpdatedHeight":`)
		b.WriteString(strconv.FormatInt(p.LastUpdatedHeight, 10))
		b.WriteString(`,"lastCharterId":`)
		b.WriteString(strconv.FormatInt(p.LastCharterID, 10))
		b.WriteString(`,"lastSpecId":`)
		b.WriteString(strconv.FormatInt(p.LastSpecID, 10))
		b.WriteString(`,"lastPrId":`)
		b.WriteString(strconv.FormatInt(p.LastPRID, 10))
		b.WriteString(`,"lastSpecVersion":`)
		b.WriteString(strconv.FormatInt(p.LastSpecVersion, 10))
		b.WriteByte('}')
	}
	b.WriteString(`],"receipts":[`)
	for i := len(receipts) - 1; i >= 0; i-- {
		if i < len(receipts)-1 {
			b.WriteByte(',')
		}
		r := receipts[i]
		b.WriteString(`{"receiptId":`)
		b.WriteString(strconv.FormatInt(r.ReceiptID, 10))
		b.WriteString(`,"blockHeight":`)
		b.WriteString(strconv.FormatInt(r.BlockHeight, 10))
		b.WriteString(`,"governorPkgPath":`)
		writeJSONStr(&b, r.GovernorPkgPath)
		b.WriteString(`,"charterId":`)
		b.WriteString(strconv.FormatInt(r.CharterID, 10))
		b.WriteString(`,"specId":`)
		b.WriteString(strconv.FormatInt(r.SpecID, 10))
		b.WriteString(`,"prId":`)
		b.WriteString(strconv.FormatInt(r.PRID, 10))
		b.WriteString(`,"specVersion":`)
		b.WriteString(strconv.FormatInt(r.SpecVersion, 10))
		b.WriteString(`,"paramKey":`)
		writeJSONStr(&b, r.ParamKey)
		b.WriteString(`,"oldVal":`)
		writeJSONStr(&b, r.OldVal)
		b.WriteString(`,"newVal":`)
		writeJSONStr(&b, r.NewVal)
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

func writeJSONStr(b *strings.Builder, s string) {
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				b.WriteByte(hex[c>>4])
				b.WriteByte(hex[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
}
