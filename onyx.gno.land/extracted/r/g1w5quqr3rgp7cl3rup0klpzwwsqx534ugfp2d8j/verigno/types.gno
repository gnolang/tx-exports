package verigno
import "time"
type Verdict string
const (
	VerdictOpen    Verdict = "OPEN"
	VerdictYes     Verdict = "YES"
	VerdictNo      Verdict = "NO"
	VerdictUnclear Verdict = "UNCLEAR"
)
type Market struct {
	ID            string
	Question      string
	Threshold     int64
	Unit          string
	Creator       address
	CreatedAt     time.Time
	Status        Verdict
	Verdict       Verdict
	ResolvedAt    time.Time
	LatestValue   int64
	LatestSource  string
	LatestAt      time.Time
	EvidenceCount int
}
type Evidence struct {
	ID         string
	MarketID   string
	SourceURL  string
	Value      int64
	ObservedAt time.Time
	Relayer    address
}
