package susucircle

import "errors"

// Denom is the only coin a circle accepts. Keeping one denomination means
// every member's contribution is directly comparable and the pot is a
// single number.
const Denom = "ugnot"

const (
	// MinMembers is the smallest useful circle. With two people a circle is
	// just a loan between friends.
	MinMembers = 3

	// MaxMembers keeps a full rotation short enough for people to commit to,
	// and keeps every render and payout loop small and bounded.
	MaxMembers = 12

	// MinContribution (0.001 GNOT) stops dust circles that only clutter the
	// listing.
	MinContribution int64 = 1_000

	// MaxContribution (1,000,000 GNOT) is far above any real use, but caps
	// the arithmetic: MaxContribution*MaxMembers fits easily in an int64.
	MaxContribution int64 = 1_000_000_000_000
)

var (
	ErrTooFewMembers      = errors.New("susucircle: a circle needs at least 3 members")
	ErrTooManyMembers     = errors.New("susucircle: a circle can have at most 12 members")
	ErrContributionTooLow = errors.New("susucircle: contribution is below the 1000ugnot minimum")
	ErrContributionTooBig = errors.New("susucircle: contribution is above the maximum")
)

// ValidateTerms checks the two numbers a circle is founded on.
func ValidateTerms(size int, contribution int64) error {
	switch {
	case size < MinMembers:
		return ErrTooFewMembers
	case size > MaxMembers:
		return ErrTooManyMembers
	case contribution < MinContribution:
		return ErrContributionTooLow
	case contribution > MaxContribution:
		return ErrContributionTooBig
	}
	return nil
}

// PotSize is what one member collects when a round is complete: every
// member's contribution, including the recipient's own.
//
// It panics on terms that ValidateTerms would reject, so a bad circle can
// never reach the payout code with an overflowed or negative pot.
func PotSize(size int, contribution int64) int64 {
	if err := ValidateTerms(size, contribution); err != nil {
		panic(err)
	}
	return contribution * int64(size)
}
