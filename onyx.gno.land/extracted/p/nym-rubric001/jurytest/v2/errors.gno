package jurytest

import "errors"

// Errors returned by Court methods. A method that returns an error has
// changed nothing, so the caller can panic on it (reverting the
// transaction) or branch on it.
var (
	ErrInvalidConfig     = errors.New("jury: invalid config")
	ErrInvalidAddress    = errors.New("jury: invalid address")
	ErrInvalidAmount     = errors.New("jury: invalid amount")
	ErrInvalidEntropy    = errors.New("jury: entropy must be 64 hex characters (a sha256)")
	ErrInvalidOptions    = errors.New("jury: invalid number of options")
	ErrInvalidCommitment = errors.New("jury: commitment must be 64 hex characters (a sha256)")
	ErrInvalidVote       = errors.New("jury: vote out of range")
	ErrInvalidSalt       = errors.New("jury: salt must be 16 to 128 bytes")
	ErrAlreadyJuror      = errors.New("jury: already registered")
	ErrUnknownJuror      = errors.New("jury: not registered")
	ErrPoolFull          = errors.New("jury: juror pool is full")
	ErrBelowMinStake     = errors.New("jury: stake below minimum")
	ErrStakeLocked       = errors.New("jury: amount exceeds free (unlocked) stake")
	ErrUnknownCase       = errors.New("jury: unknown case")
	ErrWrongPhase        = errors.New("jury: action not allowed in this phase")
	ErrTooEarly          = errors.New("jury: too early, wait for a later block")
	ErrNotEnoughJurors   = errors.New("jury: not enough eligible jurors")
	ErrNotSeated         = errors.New("jury: not a juror in the current round")
	ErrAlreadyCommitted  = errors.New("jury: already committed")
	ErrNotCommitted      = errors.New("jury: no commitment to reveal")
	ErrAlreadyRevealed   = errors.New("jury: already revealed")
	ErrHashMismatch      = errors.New("jury: vote and salt do not match the commitment")
	ErrNoMoreAppeals     = errors.New("jury: maximum number of rounds reached")
	ErrAlreadyAppealed   = errors.New("jury: round already appealed")
	ErrWrongFee          = errors.New("jury: appeal fee must be paid exactly")
	ErrNothingToAdvance  = errors.New("jury: nothing to advance yet")
	ErrInsufficientFunds = errors.New("jury: treasury too small")
	ErrInvalidSecret     = errors.New("jury: draw secret must not be empty")
	ErrNoWithdrawRequest = errors.New("jury: no withdrawal requested")
	ErrWithdrawPending   = errors.New("jury: a withdrawal is already requested")
	ErrTooManyExcluded   = errors.New("jury: too many excluded addresses")
	ErrInvalidCase       = errors.New("jury: invalid case settings")
	ErrExpertsRequired   = errors.New("jury: this case needs an allowed-jurors list")
	ErrTooManyAllowed    = errors.New("jury: allowed-jurors list too long")
)
