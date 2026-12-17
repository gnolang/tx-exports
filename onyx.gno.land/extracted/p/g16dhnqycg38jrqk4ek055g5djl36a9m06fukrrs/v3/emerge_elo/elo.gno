// Package emerge_elo provides deterministic integer ELO/MMR calculations,
// rank tier classification, and match/profile validation for arena shooter games.
package emerge_elo

import (
	"errors"
	"strings"
)

const (
	InitialRating     = 1000
	MinRating         = 100
	MinCallsignLen    = 2
	MaxCallsignLen    = 16
	MaxKillsPerMatch  = 250
	MaxDeathsPerMatch = 250
	MaxScorePerMatch  = 100000
)

var (
	ErrBadCallsign = errors.New("emerge_elo: callsign must be 2-16 ASCII letters, digits, '_', '-', or spaces")
	ErrBadMap      = errors.New("emerge_elo: unknown map id")
	ErrBadMode     = errors.New("emerge_elo: unknown game mode")
	ErrBadStats    = errors.New("emerge_elo: out-of-range match stats")
	ErrBadWeapon   = errors.New("emerge_elo: invalid weapon loadout")
	ErrBadColor    = errors.New("emerge_elo: color must be #RRGGBB hex")
	ErrBadClanTag  = errors.New("emerge_elo: clan tag must be 2-5 uppercase ASCII letters or digits")
	ErrBadClanName = errors.New("emerge_elo: clan name must be 2-24 ASCII letters, digits, '_', '-', or spaces")
)

// Standard FIDE/ELO expected score table in permille (0..1000) for diff >= 0 in 100-point steps.
var eloSteps = [9]int{500, 640, 760, 849, 909, 947, 969, 982, 990}

// ExpectedScorePermille returns player A's expected score against player B in permille (0..1000).
// Guaranteed symmetric: ExpectedScorePermille(a, b) + ExpectedScorePermille(b, a) == 1000.
func ExpectedScorePermille(ratingA, ratingB int) int {
	diff := ratingA - ratingB
	if diff < 0 {
		return 1000 - posExpectedPermille(-diff)
	}
	return posExpectedPermille(diff)
}

func posExpectedPermille(diff int) int {
	if diff <= 0 {
		return 500
	}
	if diff >= 800 {
		return eloSteps[8]
	}
	idx := diff / 100
	rem := diff % 100
	low := eloSteps[idx]
	high := eloSteps[idx+1]
	return low + ((high-low)*rem)/100
}

// KFactor returns the ELO K-factor based on career matches played.
func KFactor(matchesPlayed int) int {
	if matchesPlayed < 10 {
		return 40
	}
	if matchesPlayed < 30 {
		return 28
	}
	return 20
}

// NextRating computes the updated ELO rating and delta after a match.
func NextRating(rating, oppRating, matchesPlayed int, won, draw bool, kills, deaths, bestStreak int) (int, int) {
	if rating < MinRating {
		rating = InitialRating
	}
	if oppRating < MinRating {
		oppRating = InitialRating
	}
	actual := 0
	if won {
		actual = 1000
	} else if draw {
		actual = 500
	}
	exp := ExpectedScorePermille(rating, oppRating)
	k := KFactor(matchesPlayed)
	num := k * (actual - exp)
	var baseDelta int
	if num >= 0 {
		baseDelta = (num + 500) / 1000
	} else {
		baseDelta = (num - 500) / 1000
	}

	perfBonus := 0
	if kills >= 20 && kills >= deaths*2 {
		perfBonus += 4
	} else if kills >= 10 && kills > deaths {
		perfBonus += 2
	}
	if bestStreak >= 5 {
		perfBonus += 2
	}

	next := rating + baseDelta + perfBonus
	if next < MinRating {
		next = MinRating
	}
	return next, next - rating
}

// RankTier maps an ELO rating to a named competitive tier.
func RankTier(rating int) string {
	switch {
	case rating >= 1500:
		return "APEX"
	case rating >= 1300:
		return "DIAMOND"
	case rating >= 1150:
		return "GOLD"
	case rating >= 1000:
		return "SILVER"
	default:
		return "BRONZE"
	}
}

func IsValidMap(mapID string) bool {
	switch mapID {
	case "garden", "desk", "maple", "sunstone", "saltworks", "drill", "sandpit":
		return true
	default:
		return false
	}
}

func IsValidMode(mode string) bool {
	switch mode {
	case "zones", "ffa", "tdm", "ctf", "plant", "br":
		return true
	default:
		return false
	}
}

func IsValidPrimary(w string) bool {
	switch w {
	case "rifle", "smg", "shotgun", "sniper":
		return true
	default:
		return false
	}
}

func IsValidSecondary(w string) bool {
	switch w {
	case "pistol", "hcannon":
		return true
	default:
		return false
	}
}

func IsValidHexColor(c string) bool {
	if len(c) != 7 || c[0] != '#' {
		return false
	}
	for i := 1; i < 7; i++ {
		ch := c[i]
		isHex := (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F')
		if !isHex {
			return false
		}
	}
	return true
}

func ValidateCallsign(name string) error {
	trimmed := strings.TrimSpace(name)
	if trimmed != name || len(name) < MinCallsignLen || len(name) > MaxCallsignLen {
		return ErrBadCallsign
	}
	for i := 0; i < len(name); i++ {
		ch := name[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-' || ch == ' '
		if !ok {
			return ErrBadCallsign
		}
	}
	return nil
}

func ValidateLoadout(primary, secondary string) error {
	if !IsValidPrimary(primary) || !IsValidSecondary(secondary) {
		return ErrBadWeapon
	}
	return nil
}

func ValidateMatchStats(mapID, mode string, kills, deaths, bestStreak, score int) error {
	if !IsValidMap(mapID) {
		return ErrBadMap
	}
	if !IsValidMode(mode) {
		return ErrBadMode
	}
	if kills < 0 || kills > MaxKillsPerMatch {
		return ErrBadStats
	}
	if deaths < 0 || deaths > MaxDeathsPerMatch {
		return ErrBadStats
	}
	if bestStreak < 0 || bestStreak > kills {
		return ErrBadStats
	}
	if score < 0 || score > MaxScorePerMatch {
		return ErrBadStats
	}
	return nil
}

func ValidateClanTag(tag string) error {
	if len(tag) < 2 || len(tag) > 5 {
		return ErrBadClanTag
	}
	for i := 0; i < len(tag); i++ {
		ch := tag[i]
		ok := (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')
		if !ok {
			return ErrBadClanTag
		}
	}
	return nil
}

func ValidateClanName(name string) error {
	trimmed := strings.TrimSpace(name)
	if trimmed != name || len(name) < 2 || len(name) > 24 {
		return ErrBadClanName
	}
	for i := 0; i < len(name); i++ {
		ch := name[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-' || ch == ' '
		if !ok {
			return ErrBadClanName
		}
	}
	return nil
}
