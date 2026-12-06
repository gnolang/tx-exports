package verigno
import (
	"errors"
	"time"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)
var admin address = address("g1w5quqr3rgp7cl3rup0klpzwwsqx534ugfp2d8j")
var relayer address
var (
	marketSeq seqid.ID
	evidSeq   seqid.ID
	markets   avl.Tree
	evidences avl.Tree
)
const maxEvidenceAge = 7 * 24 * time.Hour
func assertAdmin(cur realm) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
}
func assertRelayer(cur realm) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	if cur.Previous().Address() != relayer {
		panic("relayer only")
	}
}
func SetRelayer(cur realm, addr address) error {
	assertAdmin(cur)
	if !addr.IsValid() {
		return errors.New("invalid relayer address")
	}
	relayer = addr
	return nil
}
func Admin() address {
	return admin
}
func Relayer() address {
	return relayer
}
func CreateMarket(cur realm, question string, threshold int64, unit string) (string, error) {
	if question == "" {
		return "", errors.New("empty question")
	}
	if unit == "" {
		return "", errors.New("empty unit")
	}
	id := marketSeq.Next().String()
	m := &Market{
		ID:        id,
		Question:  question,
		Threshold: threshold,
		Unit:      unit,
		Creator:   cur.Previous().Address(),
		CreatedAt: time.Now(),
		Status:    VerdictOpen,
		Verdict:   VerdictOpen,
	}
	markets.Set(id, m)
	return id, nil
}
func SubmitEvidence(cur realm, marketID string, sourceURL string, value int64, observedAtUnix int64) (string, error) {
	assertRelayer(cur)
	if sourceURL == "" {
		return "", errors.New("empty source URL")
	}
	observedAt := time.Unix(observedAtUnix, 0)
	if observedAt.After(time.Now()) {
		return "", errors.New("observed time is in the future")
	}
	m, ok := markets.Get(marketID).(*Market)
	if !ok || m == nil {
		return "", errors.New("unknown market")
	}
	if m.Status != VerdictOpen {
		return "", errors.New("market already resolved")
	}
	id := evidSeq.Next().String()
	ev := &Evidence{
		ID:         id,
		MarketID:   marketID,
		SourceURL:  sourceURL,
		Value:      value,
		ObservedAt: observedAt,
		Relayer:    cur.Previous().Address(),
	}
	evidences.Set(id, ev)
	m.LatestValue = value
	m.LatestSource = sourceURL
	m.LatestAt = observedAt
	m.EvidenceCount++
	return id, nil
}
func Resolve(_ realm, marketID string) (Verdict, error) {
	m, ok := markets.Get(marketID).(*Market)
	if !ok || m == nil {
		return "", errors.New("unknown market")
	}
	if m.Status != VerdictOpen {
		return m.Verdict, nil
	}
	v := resolveVerdict(m, time.Now())
	m.Status = v
	m.Verdict = v
	m.ResolvedAt = time.Now()
	return v, nil
}
func resolveVerdict(m *Market, now time.Time) Verdict {
	if m.EvidenceCount == 0 {
		return VerdictUnclear
	}
	if m.LatestAt.After(now) {
		return VerdictUnclear
	}
	if now.Sub(m.LatestAt) > maxEvidenceAge {
		return VerdictUnclear
	}
	if m.LatestValue >= m.Threshold {
		return VerdictYes
	}
	return VerdictNo
}
func GetMarket(marketID string) *Market {
	m, _ := markets.Get(marketID).(*Market)
	return m
}
func MarketCount() int {
	return markets.Size()
}
func EvidenceCount() int {
	return evidences.Size()
}
func ListMarkets() []*Market {
	out := []*Market{}
	markets.Iterate("", "", func(key string, value any) bool {
		if m, ok := value.(*Market); ok {
			out = append(out, m)
		}
		return false
	})
	return out
}
func MarketEvidence(marketID string) []*Evidence {
	out := []*Evidence{}
	evidences.Iterate("", "", func(key string, value any) bool {
		if ev, ok := value.(*Evidence); ok && ev.MarketID == marketID {
			out = append(out, ev)
		}
		return false
	})
	return out
}
