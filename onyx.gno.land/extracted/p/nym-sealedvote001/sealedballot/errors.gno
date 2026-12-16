package sealedballot

import "errors"

var (
	// ErrInvalidDomain indicates an empty, untrimmed, or oversized realm domain.
	ErrInvalidDomain = errors.New("sealedballot: invalid domain")
	// ErrInvalidVoter indicates an invalid blockchain address.
	ErrInvalidVoter = errors.New("sealedballot: invalid voter address")
	// ErrInvalidPollID indicates an empty or oversized poll identifier.
	ErrInvalidPollID = errors.New("sealedballot: invalid poll ID")
	// ErrPollIDOverflow indicates the monotonic poll ID sequence has been exhausted.
	ErrPollIDOverflow = errors.New("sealedballot: poll ID sequence overflow")
	// ErrPollNotFound indicates that no poll exists for the given ID.
	ErrPollNotFound = errors.New("sealedballot: poll not found")
	// ErrInvalidPollConfig indicates invalid poll metadata, options, or block-height bounds.
	ErrInvalidPollConfig = errors.New("sealedballot: invalid poll configuration")
	// ErrInvalidHeight indicates a negative block height.
	ErrInvalidHeight = errors.New("sealedballot: invalid block height")
	// ErrInvalidCommitHash indicates a commitment that is not 64 lowercase hex characters.
	ErrInvalidCommitHash = errors.New("sealedballot: invalid commitment hash")
	// ErrInvalidChoice indicates a vote option index out of range.
	ErrInvalidChoice = errors.New("sealedballot: invalid choice")
	// ErrEmptySalt indicates an empty or whitespace-only reveal salt.
	ErrEmptySalt = errors.New("sealedballot: empty salt")
	// ErrInvalidSalt indicates a salt outside [MinSaltLen, MaxSaltLen] byte bounds.
	ErrInvalidSalt = errors.New("sealedballot: invalid salt length")
	// ErrInputTooLong indicates an input exceeded uint32 length-prefix capacity.
	ErrInputTooLong = errors.New("sealedballot: input exceeds maximum encoding length")
	// ErrWrongPhase indicates an operation attempted outside its allowed block-height window.
	ErrWrongPhase = errors.New("sealedballot: operation not allowed in current phase")
	// ErrAlreadyCommitted indicates the voter has already submitted a commitment for the poll.
	ErrAlreadyCommitted = errors.New("sealedballot: voter already committed")
	// ErrNoCommitment indicates the voter attempted to reveal without a stored commitment.
	ErrNoCommitment = errors.New("sealedballot: no commitment found for voter")
	// ErrAlreadyRevealed indicates the voter has already revealed their vote for the poll.
	ErrAlreadyRevealed = errors.New("sealedballot: voter already revealed")
	// ErrCommitmentMismatch indicates the revealed choice and salt do not match the stored commitment.
	ErrCommitmentMismatch = errors.New("sealedballot: commitment mismatch")
	// ErrAlreadyFinalized indicates the poll has already been finalized.
	ErrAlreadyFinalized = errors.New("sealedballot: poll already finalized")
)
