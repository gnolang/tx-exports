// Package potlogic contains the pure, deterministic rules of RoundPot
// rotating savings circles (ROSCAs): parameter validation, rotation
// order, pot arithmetic and display formatting.
//
// It has no chain dependencies and no state, so every rule can be unit
// tested off-chain and reused by any front-end, agent or realm that
// wants to reason about a circle before transacting with it.
package potlogic

import (
	"errors"
	"strconv"
	"strings"
)

// Circle lifecycle statuses. Stored as strings so that rendered pages
// and machine-readable getters are self-describing.
const (
	StatusOpen      = "OPEN"      // collecting members, no money held
	StatusActive    = "ACTIVE"    // full: rounds are being played
	StatusCompleted = "COMPLETED" // every member received the pot once
	StatusCancelled = "CANCELLED" // cancelled by the creator while OPEN
)

// Circle parameter bounds. A circle is a commitment device between a
// small group of people who know each other, so the bounds favour
// small, legible groups over whale-sized pools.
const (
	MinMembers = 2
	MaxMembers = 12

	MinDepositUgnot int64 = 1_000_000         // 1 GNOT per member per round
	MaxDepositUgnot int64 = 100_000_000_000   // 100,000 GNOT (testnet sanity cap)
	MicroPerGNOT    int64 = 1_000_000         // ugnot per GNOT

	MaxNameLen = 48
)

// ValidateName checks a circle name. Names appear in pipe-delimited
// machine-readable output, so the delimiter and line breaks are banned.
func ValidateName(name string) error {
	if len(name) == 0 {
		return errors.New("circle name must not be empty")
	}
	if len(name) > MaxNameLen {
		return errors.New("circle name is too long (max 48 characters)")
	}
	if strings.ContainsAny(name, "|\n\r") {
		return errors.New("circle name must not contain '|' or line breaks")
	}
	return nil
}

// ValidateCircleParams checks the full parameter set for creating a
// circle: a valid name, a per-round deposit inside the allowed band,
// and a member count inside the allowed band.
func ValidateCircleParams(name string, depositUgnot int64, maxMembers int) error {
	if err := ValidateName(name); err != nil {
		return err
	}
	if depositUgnot < MinDepositUgnot {
		return errors.New("deposit is below the minimum of 1 GNOT per round")
	}
	if depositUgnot > MaxDepositUgnot {
		return errors.New("deposit exceeds the maximum allowed per round")
	}
	if maxMembers < MinMembers {
		return errors.New("a circle needs at least 2 members")
	}
	if maxMembers > MaxMembers {
		return errors.New("a circle can have at most 12 members")
	}
	return nil
}

// ValidateContribution checks a payment against the circle's fixed
// per-round deposit. Contributions must match the deposit exactly:
// overpaying would strand the excess in the realm, underpaying would
// short-change the round's recipient.
func ValidateContribution(paidUgnot, depositUgnot int64) error {
	if paidUgnot != depositUgnot {
		return errors.New("contribution must equal the circle deposit exactly")
	}
	return nil
}

// PotSize returns the amount paid to a round's recipient: every member
// contributes the deposit once, so the pot is deposit * memberCount.
func PotSize(depositUgnot int64, memberCount int) int64 {
	return depositUgnot * int64(memberCount)
}

// RecipientForRound returns the join-order index of the member who
// receives the pot in the given 1-based round, or -1 when the round is
// out of range. Rotation is strictly by join order: in round r, the
// r-th member to join receives the pot.
func RecipientForRound(round, memberCount int) int {
	if round < 1 || round > memberCount {
		return -1
	}
	return round - 1
}

// IsFinalRound reports whether the given 1-based round is the last
// one: a circle runs exactly memberCount rounds, one per member.
func IsFinalRound(round, memberCount int) bool {
	return round == memberCount && memberCount > 0
}

// FormatGNOT renders a ugnot amount as a human-friendly GNOT string,
// trimming trailing zeros in the fractional part: 1500000 -> "1.5 GNOT".
func FormatGNOT(ugnot int64) string {
	if ugnot < 0 {
		return "-" + FormatGNOT(-ugnot)
	}
	whole := ugnot / MicroPerGNOT
	frac := ugnot % MicroPerGNOT
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	// Zero-pad the fraction to 6 digits, then trim trailing zeros.
	fracStr := strconv.FormatInt(frac+MicroPerGNOT, 10)[1:]
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
