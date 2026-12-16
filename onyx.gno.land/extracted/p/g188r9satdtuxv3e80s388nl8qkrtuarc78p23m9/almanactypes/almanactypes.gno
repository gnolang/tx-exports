// Package almanactypes is the shared pure-types package for Almanac.
//
// It holds the immutable series and reading types, Submit status constants,
// the zero-padded 19-digit key encoding for the single top-level AVL tree of
// r/almanac, exact decimal formatting, and the scalar re-validation helpers
// that cross-realm consumers (r/riverround) apply to Almanac scalars before
// acting on them.
//
// This package is pure: it imports no stateful /r/ package and holds no
// chain state. The realm (r/almanac) owns the persistent tree, the native
// funds and Render.
package almanactypes

// Submit/SubmitVolunteer status codes returned by r/almanac.
// 0 is deliberately never returned: it marks "no status" (e.g. a getter
// that found nothing), so a status scalar of 0 can never be confused with
// a real result.
const (
	StatusNone      = 0
	StatusInserted  = 1
	StatusDuplicate = 2
	StatusUnfunded  = 3
)

// DenomUgnot is the single denomination Almanac understands.
const DenomUgnot = "ugnot"

const (
	// RegistrationMinDeposit is the minimum attached ugnot for Register.
	// All attached ugnot above this floor is credited to the series.
	RegistrationMinDeposit int64 = 5_000_000

	// ReimbursementStipend is the fixed private payment r/almanac makes to
	// the keeper who inserted a canonical original, paid from the realm's
	// own funds only when they are available. It is not an oracle fee.
	ReimbursementStipend int64 = 100_000

	// SettlementFee is the fixed fee a market realm sends with SettleRead
	// in the same transaction.
	SettlementFee int64 = 20_000

	// MaxCorrections bounds the number of distinct corrections per first
	// print. A fourth distinct correction is rejected.
	MaxCorrections = 3

	// JournalPageSize bounds the Render journal page: at most 20 index keys
	// and at most 20 reading records are read per series page.
	JournalPageSize = 20

	// MaxSlugBytes bounds the series slug (minimum is 3).
	MaxSlugBytes = 40

	// MaxLabelBytes bounds title and source name.
	MaxLabelBytes = 80

	// MaxURLBytes bounds the source URL.
	MaxURLBytes = 192

	// MaxSourceRefBytes bounds the source reference.
	MaxSourceRefBytes = 128

	// SourceSHALen is the exact length of a SourceSHA: 64 lowercase hex
	// characters.
	SourceSHALen = 64

	// MaxUnitBytes bounds the unit label. The handoff does not cap the
	// unit; Almanac caps it here to keep the series row small (storage
	// discipline). Interpretation, flagged in the build report.
	MaxUnitBytes = 32
)

// SeriesSpec is the immutable metadata of a series. The ID is the slug; it
// names the source, unit, decimal precision, admissible range, sampling
// period and maximum age. Registering a new series ID is the only way to
// change the source or interpretation.
type SeriesSpec struct {
	ID, Title, SourceName, SourceURL, Unit            string
	Decimal, RangeMin, RangeMax, PeriodSec, MaxAgeSec int64
}

// Series is the stored state of one series: its immutable spec plus
// operational counters. Stored by value at key M/<series> in the realm's
// top-level tree; there are no nested persistent trees.
//
// Deposit mirrors the initial funding, Paid mirrors all allocated inflows
// (including Deposit, Credits and settlement fees) and Claimed mirrors
// keeper payments. The authoritative spendable amount is the banker balance
// net of other series' reserves, computed by the realm.
type Series struct {
	Spec                                     SeriesSpec
	Creator                                  address
	Deposit, Paid, Claimed, Next, LatestTime int64
}

// Reading is one immutable journal record: an original first print or a
// correction. Stored by value at key J/<id19>. Rows are never mutated or
// deleted.
//
// Corrects is the reading ID of the first print this record corrects; it is
// 0 for originals. The chain preserves accepted values, submission times
// and source references; it does not authenticate unsigned upstream data.
type Reading struct {
	ID        int64
	SeriesID  string
	Time      int64
	Value     int64
	SourceRef string
	SourceSHA string
	PostedAt  int64
	Anchor    int64
	Corrects  int64
}
