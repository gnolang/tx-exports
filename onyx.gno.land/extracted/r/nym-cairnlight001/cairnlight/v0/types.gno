package cairnlight

// Card statuses. A card starts as a draft; the verdict of its attestations moves
// it to proven or disputed.
const (
	StatusDraft    = "draft"
	StatusProven   = "proven"
	StatusStale    = "stale"
	StatusDisputed = "disputed"
)

// Limits. Everything a caller sends is capped, because storage on this chain is
// paid for by the byte and a realm that accepts anything accepts abuse.
const (
	maxTitle            = 120
	maxExplanation      = 2000
	maxBody             = 2000
	maxFile             = 4096 // each of broken, fixed and test
	maxErrText          = 512  // raw error text accepted by Ask; normalizing it costs gas per byte
	maxTags             = 8
	maxTagLen           = 32
	maxFingerprints     = 8
	maxFingerprintLen   = 160
	maxVersionLen       = 16
	maxLinksPerQuestion = 20
	maxListLimit        = 100
)

// Card is one error-to-fix card: the broken code, the fixed code and a test that
// passes only on the fixed code.
type Card struct {
	ID           uint64
	Author       address
	Title        string
	Explanation  string
	Broken       string
	Fixed        string
	Test         string
	Fingerprints []string // errfp keys this card answers, e.g. gno:typecheck:1ba61c8e/crossing
	Tags         []string
	GnoVersion   string // the Gno release the card was written against, e.g. v1.8.0
	ContentHash  string // sha256 over Broken, Fixed and Test, so what was posted can be checked later
	Status       string
	Height       int64 // block height when it was posted

	// Set by the proof protocol (attest.gno).
	VerdictVersion string // the Gno release the last verdict (proven or disputed) was reached on
	Up             int    // votes
	Down           int

	// The error the broken code prints, normalized, set once by the author with
	// AttachError. It is not part of ContentHash, so attestations do not cover it.
	ErrNorm string
	ErrHash string
}

// Question is an error somebody wants a fix for.
type Question struct {
	ID          uint64
	Author      address
	Title       string
	Body        string
	Normalized  string // the first error line, normalized by errfp on-chain
	NormHash    string // errfp.Hash of Normalized: the same mistake gives the same hash anywhere
	Fingerprint string // errfp class key supplied by the caller, or ""
	Tags        []string
	CardIDs     []uint64 // cards linked as answers
	Accepted    uint64   // the card the asker accepted, 0 if none
	Height      int64
}

// Attestation is one verifier's report that it ran a card on a Gno release.
// The stake is the GNOT (in ugnot) sent with it; it is held until the card
// reaches a verdict and is then either paid back or lost.
type Attestation struct {
	ID          uint64
	CardID      uint64
	Verifier    address
	ContentHash string
	GnoVersion  string
	Reproduces  bool // the broken code produced the error
	Passes      bool // the fixed code passed the test
	GasUsed     int64
	Stake       int64
	Outcome     string // pending, confirmed, slashed or retracted
	Height      int64
}

const (
	OutcomePending   = "pending"
	OutcomeConfirmed = "confirmed"
	OutcomeSlashed   = "slashed"
	OutcomeRetracted = "retracted"
)

// Protocol parameters.
const (
	requiredAttestations = 2           // matching attestations from different verifiers that decide a card
	minStake             = 1_000_000   // ugnot, 1 GNOT
	rateWindow           = 100         // blocks
	maxGasReported       = 3_000_000_000
)
