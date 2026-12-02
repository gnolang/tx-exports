package evidence

import "errors"

const (
	// EnvelopeVersion is the current canonical serialization version.
	EnvelopeVersion = 1

	// MerkleCommitmentVersion identifies the RFC 6962 §2.1 leaf-counted commitment format.
	MerkleCommitmentVersion = "rfc6962-v1"

	// BpsScale represents 100.00% in integer basis points.
	BpsScale int64 = 10000

	// MinTGEProbBps and MaxTGEProbBps bound protocol TGE probabilities (5.00% - 98.00%).
	MinTGEProbBps int64 = 500
	MaxTGEProbBps int64 = 9800

	// MaxBaseFDVUSD caps protocol base FDV at $1T USD to prevent int64 overflow.
	MaxBaseFDVUSD int64 = 1000000000000

	// MaxSources caps the number of cited sources per envelope.
	MaxSources = 8

	// Verdicts supported by the canonical evidence protocol.
	VerdictConfirmed = "confirmed"
	VerdictRefuted   = "refuted"
	VerdictUncertain = "uncertain"

	// MaxConfirmedShiftBps and MaxRefutedShiftBps bound single-evidence TGE shifts.
	// At 85% confidence and 100% signal weight, a confirmed claim shifts TGE by +500 bps
	// (matching the AegisWeb Veda benchmark: 85.00% -> 90.00%).
	MaxConfirmedShiftBps int64 = 589 // floor(589 * 8500 / 10000) == 500 bps (+5.00%)
	MaxRefutedShiftBps   int64 = 706 // floor(706 * 8500 / 10000) == 600 bps (-6.00%)
)

// Standard validation errors returned by package functions.
var (
	ErrInvalidVersion      = errors.New("evidence: unsupported envelope version")
	ErrInvalidSlug         = errors.New("evidence: slug must be 1-48 lowercase [a-z0-9-] chars")
	ErrEmptyClaim          = errors.New("evidence: claim cannot be empty")
	ErrClaimTooLong        = errors.New("evidence: claim exceeds 512 bytes")
	ErrUnnormalizedText    = errors.New("evidence: text must not have leading or trailing whitespace")
	ErrInvalidUTF8         = errors.New("evidence: invalid UTF-8 byte sequence")
	ErrInvalidVerdict      = errors.New("evidence: verdict must be confirmed, refuted, or uncertain")
	ErrInvalidConfidence   = errors.New("evidence: confidence bps must be in [0, 10000]")
	ErrInvalidSources      = errors.New("evidence: 1 to 8 valid http(s) sources required")
	ErrInvalidIssuedAt     = errors.New("evidence: issuedAt must be strict RFC-3339 UTC YYYY-MM-DDTHH:MM:SSZ")
	ErrInvalidFactor       = errors.New("evidence: factor bps must be in [0, 10000]")
	ErrInvalidTGEProb      = errors.New("evidence: TGE probability bps must be in [500, 9800]")
	ErrInvalidBaseFDV      = errors.New("evidence: base FDV USD must be in [1, 1000000000000]")
	ErrInvalidSealFormat   = errors.New("evidence: expected 64 lowercase hex characters")
	ErrInvalidSourcesInput = errors.New("evidence: invalid encoded sources specification")
)

// Source represents one verifiable public citation backing a claim.
type Source struct {
	Title string
	URL   string
}

// Envelope is the canonical public evidence payload exchanged across agents and realms.
type Envelope struct {
	Version       int
	CaseSlug      string
	ProtocolSlug  string
	Claim         string
	Verdict       string
	ConfidenceBps int64
	Sources       []Source
	IssuedAt      string
}

// ValuationFactors holds the 8 normalized protocol scoring factors in basis points [0, 10000].
// Weights sum strictly to 10000 bps (100.00%):
//   TVL 20% + Revenue 18% + Growth 14% + Users 12% +
//   Retention 10% + AuditSecurity 10% + Tokenomics 8% + Ecosystem 8% = 100%.
type ValuationFactors struct {
	TVLBps           int64
	RevenueBps       int64
	GrowthBps        int64
	UsersBps         int64
	RetentionBps     int64
	AuditSecurityBps int64
	TokenomicsBps    int64
	EcosystemBps     int64
}

// ValuationResult captures the deterministic integer output of the 8-factor engine.
type ValuationResult struct {
	CompositeBps    int64 // Weighted average score in [0, 10000]
	MultiplierBps   int64 // Fundamental multiplier in [7500, 12500] (0.75x - 1.25x)
	FullLaunchFDV   int64 // Fundamental FDV at 100% TGE probability (USD)
	TGEProbBps      int64 // Effective TGE probability in [500, 9800]
	ImpliedFDVUSD   int64 // Implied FDV = FullLaunchFDV * TGEProbBps / 10000 (USD)
	DeltaTGEProbBps int64 // Signed shift applied relative to baseline
	DeltaFDVUSD     int64 // Signed FDV change in USD relative to baseline
}
