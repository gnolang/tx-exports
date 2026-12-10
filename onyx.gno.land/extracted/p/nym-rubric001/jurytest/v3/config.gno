package jurytest

// VoteAbstain is the vote a juror reveals to decline to judge a case. It is
// accepted only when Config.AllowAbstain is set.
const VoteAbstain = 255

// MaxAmount bounds every single amount (in the smallest coin unit, e.g.
// ugnot) so that sums can never overflow int64.
const MaxAmount int64 = 1_000_000_000_000_000 // 1e15 = 1e9 GNOT

// Bounds enforced by Config.Validate.
const (
	maxRoundsLimit  = 5
	maxOptionsLimit = 24
	maxJurorsLimit  = 10_000
	maxActivation   = 100_000
	maxRoundSize    = 255
	minSaltLen      = 16
	maxSaltLen      = 128
)

// Config holds the rules of a Court. It is fixed when the Court is created.
// All amounts are in the smallest coin unit (ugnot); all durations are in
// blocks.
type Config struct {
	// InitialJurors is the size of the first round. Odd, at least 1.
	// Each appeal round has 2n+1 jurors, where n is the previous size.
	InitialJurors int
	// MaxRounds is the number of rounds a case may have (1 = no appeals).
	MaxRounds int

	CommitBlocks int64 // length of the commit phase
	RevealBlocks int64 // length of the reveal phase, after the commit phase
	AppealBlocks int64 // how long a tallied round can be appealed
	// DrawBlocks is how long an appeal round may wait for enough jurors.
	// After it, the appeal is abandoned, the fee refunded and the case
	// finalized on the previous round.
	DrawBlocks int64

	MinStake   int64 // minimum stake to join (and to keep, unless withdrawing all)
	LockAmount int64 // stake locked per seat while a case is open
	// PenaltyBps is the share of LockAmount (in basis points, 10000 = 100%)
	// lost by a juror who votes against the final ruling or does not reveal.
	PenaltyBps int64
	// AppealFeePerJuror times the next round's size is the appeal fee.
	AppealFeePerJuror int64

	MaxOptions int // highest allowed number of choices per case (at least 2)
	MaxJurors  int // cap on registered jurors, which bounds the cost of a draw

	// ActivationBlocks delays everything a juror can change that affects who
	// is drawn. Added stake (including a new juror's) starts counting in
	// draws that many blocks later, and a withdrawal must be requested that
	// many blocks before it can be taken. The entropy pool a draw reads is
	// likewise at least that old (and at most twice that). 0 turns the
	// delay off: changes count in the next block and withdrawals are
	// immediate.
	ActivationBlocks int64

	// AllowAbstain lets a juror commit and reveal VoteAbstain: the seat is
	// not counted, and is neither rewarded nor penalized. Realms that allow
	// it should limit who may reveal it, or any juror can sit out a hard
	// case for free.
	AllowAbstain bool
}

// DefaultConfig returns settings sized for a public testnet: 3 jurors, up
// to 2 appeals (3, 7, 15 jurors), 720 blocks per phase (about 45 minutes
// at Onyx's ~3.7-second blocks), 1 GNOT minimum stake with 0.5 GNOT locked
// per seat, a 20% penalty on the locked amount, at most 200 jurors so that a
// draw (which reads the whole pool) stays cheap, a 165-block (about 10
// minute) activation delay and no abstaining.
func DefaultConfig() Config {
	return Config{
		InitialJurors:     3,
		MaxRounds:         3,
		CommitBlocks:      720,
		RevealBlocks:      720,
		AppealBlocks:      720,
		DrawBlocks:        720,
		MinStake:          1_000_000,
		LockAmount:        500_000,
		PenaltyBps:        2_000,
		AppealFeePerJuror: 100_000,
		MaxOptions:        24,
		MaxJurors:         200,
		ActivationBlocks:  165,
	}
}

// RoundSize returns the number of jurors in round r (0-based): n, 2n+1, ...
func (cfg Config) RoundSize(r int) int {
	size := cfg.InitialJurors
	for i := 0; i < r; i++ {
		size = 2*size + 1
	}
	return size
}

// roundSizeFrom is RoundSize for a case whose first round has n jurors.
func roundSizeFrom(n, r int) int {
	size := n
	for i := 0; i < r; i++ {
		size = 2*size + 1
	}
	return size
}

// Penalty returns the amount a juror loses for one incoherent or missed seat.
func (cfg Config) Penalty() int64 {
	return cfg.LockAmount * cfg.PenaltyBps / 10_000
}

// Validate reports whether the config is usable.
func (cfg Config) Validate() error {
	switch {
	case cfg.InitialJurors < 1 || cfg.InitialJurors%2 == 0:
		return ErrInvalidConfig
	case cfg.MaxRounds < 1 || cfg.MaxRounds > maxRoundsLimit:
		return ErrInvalidConfig
	case cfg.RoundSize(cfg.MaxRounds-1) > maxRoundSize:
		return ErrInvalidConfig
	case cfg.CommitBlocks < 1 || cfg.RevealBlocks < 1 || cfg.AppealBlocks < 1 || cfg.DrawBlocks < 1:
		return ErrInvalidConfig
	case cfg.LockAmount < 1 || cfg.MinStake < cfg.LockAmount || cfg.MinStake > MaxAmount:
		return ErrInvalidConfig
	case cfg.PenaltyBps < 0 || cfg.PenaltyBps > 10_000:
		return ErrInvalidConfig
	case cfg.AppealFeePerJuror < 0 || cfg.AppealFeePerJuror > MaxAmount/maxRoundSize:
		return ErrInvalidConfig
	case cfg.MaxOptions < 2 || cfg.MaxOptions > maxOptionsLimit:
		return ErrInvalidConfig
	case cfg.MaxJurors < cfg.InitialJurors || cfg.MaxJurors > maxJurorsLimit:
		return ErrInvalidConfig
	case cfg.ActivationBlocks < 0 || cfg.ActivationBlocks > maxActivation:
		return ErrInvalidConfig
	}
	return nil
}
