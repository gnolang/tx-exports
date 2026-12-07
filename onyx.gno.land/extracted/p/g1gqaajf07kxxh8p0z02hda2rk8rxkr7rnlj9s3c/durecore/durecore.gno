// Package durecore holds the money-free rules of a dure (rotating savings) circle:
// who may join, which member receives which round, how long a round lasts, and
// how a member's record turns into a trust score.
//
// It imports no realm and moves no coins, so every rule here is testable without
// a chain and reusable by any realm or package that wants the same semantics.
package durecore

import (
	"crypto/bech32"
	"errors"
	"strconv"
	"strings"
)

// Limits a circle must respect. They are exported so a realm, a CLI or a UI
// can all show the same bounds instead of inventing their own.
const (
	MinMembers   = 2
	MaxMembers   = 12
	NameMaxRunes = 48

	MinRoundSecs = 60        // one minute
	MaxRoundSecs = 2678400   // 31 days
	UgnotPerGNOT = 1000000
)

// Errors returned by the validation helpers. Callers may compare against them
// or just show their text.
var (
	ErrTooFewMembers   = errors.New("a circle needs at least 2 members")
	ErrTooManyMembers  = errors.New("a circle holds at most 12 members")
	ErrDuplicateMember = errors.New("the same address is listed twice")
	ErrBadAddress      = errors.New("not a valid g1 address")
	ErrBadName         = errors.New("name must be 1 to 48 characters")
	ErrBadAmount       = errors.New("contribution must be at least 1 ugnot")
	ErrBadRoundLength  = errors.New("round length must be 1 minute to 31 days")
	ErrNotMember       = errors.New("this address is not a member of the circle")
)

// Seat is one member's place in a circle, plus that member's record inside it.
//
// Paid counts rounds the seat paid on time, Missed counts rounds that were
// closed without this member's contribution. Both are what the trust score is
// built from, so they are kept per circle and summed across circles.
type Seat struct {
	Addr   address
	Joined bool
	Paid   int
	Missed int
}

// IsValidAddress reports whether a is a well-formed Gno account address:
// the "g" bech32 prefix carrying a 20 byte payload with a valid checksum.
func IsValidAddress(a address) bool {
	s := strings.TrimSpace(string(a))
	if len(s) < 39 || len(s) > 45 {
		return false
	}
	hrp, payload, err := bech32.DecodeToBase256(s)
	if err != nil {
		return false
	}
	return hrp == "g" && len(payload) == 20
}

// ParseMemberList turns a human typed list of addresses, separated by commas,
// semicolons, spaces or newlines, into a checked member list.
//
// It rejects malformed addresses and duplicates, because a duplicate would
// silently make the same wallet pay twice per round and receive two pots.
func ParseMemberList(raw string) ([]address, error) {
	normalized := strings.ReplaceAll(raw, ",", " ")
	normalized = strings.ReplaceAll(normalized, ";", " ")
	normalized = strings.ReplaceAll(normalized, "\n", " ")
	normalized = strings.ReplaceAll(normalized, "\t", " ")

	var out []address
	for _, field := range strings.Fields(normalized) {
		a := address(field)
		if !IsValidAddress(a) {
			return nil, ErrBadAddress
		}
		for _, seen := range out {
			if seen == a {
				return nil, ErrDuplicateMember
			}
		}
		out = append(out, a)
	}
	if err := CheckMemberCount(len(out)); err != nil {
		return nil, err
	}
	return out, nil
}

// CheckMemberCount enforces the circle size bounds.
func CheckMemberCount(n int) error {
	if n < MinMembers {
		return ErrTooFewMembers
	}
	if n > MaxMembers {
		return ErrTooManyMembers
	}
	return nil
}

// CleanName trims a circle name and checks its length in characters (not bytes,
// so a Korean or Japanese name is measured the way a person reads it).
func CleanName(raw string) (string, error) {
	name := strings.TrimSpace(raw)
	n := 0
	for range name {
		n++
	}
	if n == 0 || n > NameMaxRunes {
		return "", ErrBadName
	}
	return name, nil
}

// CheckAmount enforces a positive contribution. The unit is ugnot.
func CheckAmount(amount int64) error {
	if amount < 1 {
		return ErrBadAmount
	}
	return nil
}

// CheckRoundLength enforces the round duration bounds, in seconds.
func CheckRoundLength(secs int64) error {
	if secs < MinRoundSecs || secs > MaxRoundSecs {
		return ErrBadRoundLength
	}
	return nil
}

// NewSeats builds the seat list of a new circle, keeping the order the
// organizer gave, because that order is the payout order.
func NewSeats(addrs []address) []*Seat {
	seats := make([]*Seat, len(addrs))
	for i, a := range addrs {
		seats[i] = &Seat{Addr: a}
	}
	return seats
}

// FindSeat returns the seat of addr, or nil when addr is not a member.
func FindSeat(seats []*Seat, addr address) *Seat {
	for _, s := range seats {
		if s.Addr == addr {
			return s
		}
	}
	return nil
}

// Has reports whether addr is in the list.
func Has(list []address, addr address) bool {
	for _, a := range list {
		if a == addr {
			return true
		}
	}
	return false
}

// RecipientIndex returns the seat index that receives the pot in a 1-based
// round. Round 1 pays seat 0, round 2 pays seat 1, and after the last seat the
// order would start over (a circle never runs more rounds than seats).
func RecipientIndex(round, members int) int {
	if members <= 0 || round < 1 {
		return -1
	}
	return (round - 1) % members
}

// PotFor is the amount one round pays out: what each paying member put in.
func PotFor(amount int64, payers int) int64 {
	if amount < 0 || payers < 0 {
		return 0
	}
	return amount * int64(payers)
}

// TrustScore turns a payment record into 0..1000, where 1000 means every round
// was paid on time. It returns 0 when there is no history at all, and callers
// must show that as "new" rather than "risky".
func TrustScore(paid, missed int) int {
	total := paid + missed
	if total <= 0 {
		return 0
	}
	score := (paid*1000 + total/2) / total
	if score > 1000 {
		score = 1000
	}
	if score < 0 {
		score = 0
	}
	return score
}

// TrustLabel names a score for display. total is paid+missed, so a member with
// no history is "new" instead of "risky".
func TrustLabel(score, total int) string {
	if total <= 0 {
		return "new"
	}
	if score >= 950 {
		return "reliable"
	}
	if score >= 700 {
		return "watch"
	}
	return "risky"
}

// FormatGnot renders a ugnot amount as GNOT with the smallest number of
// decimals that keeps it exact: 2500000 -> "2.5 GNOT".
func FormatGnot(ugnot int64) string {
	if ugnot == 0 {
		return "0 GNOT"
	}
	neg := ugnot < 0
	abs := ugnot
	if neg {
		abs = -abs
	}
	out := strconv.FormatInt(abs/UgnotPerGNOT, 10)
	frac := abs % UgnotPerGNOT
	if frac > 0 {
		digits := strconv.FormatInt(frac, 10)
		for len(digits) < 6 {
			digits = "0" + digits
		}
		digits = strings.TrimRight(digits, "0")
		out = out + "." + digits
	}
	if neg {
		out = "-" + out
	}
	return out + " GNOT"
}

// ShortAddr keeps an address readable in a table: g1gqaajf…lj9s3c.
func ShortAddr(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// HumanDuration renders a second count as the largest two units, e.g.
// "2d 3h", "4h 05m", "12m 30s", "38s".
func HumanDuration(secs int64) string {
	if secs < 0 {
		secs = 0
	}
	days := secs / 86400
	hours := (secs % 86400) / 3600
	mins := (secs % 3600) / 60
	sec := secs % 60

	if days > 0 {
		return strconv.FormatInt(days, 10) + "d " + strconv.FormatInt(hours, 10) + "h"
	}
	if hours > 0 {
		return strconv.FormatInt(hours, 10) + "h " + pad2(mins) + "m"
	}
	if mins > 0 {
		return strconv.FormatInt(mins, 10) + "m " + pad2(sec) + "s"
	}
	return strconv.FormatInt(sec, 10) + "s"
}

// Countdown says how long is left until deadline (unix seconds), or how long
// ago it passed.
func Countdown(deadline, now int64) string {
	if deadline <= 0 {
		return "—"
	}
	if deadline > now {
		return HumanDuration(deadline-now) + " left"
	}
	return HumanDuration(now-deadline) + " overdue"
}

func pad2(n int64) string {
	if n < 10 {
		return "0" + strconv.FormatInt(n, 10)
	}
	return strconv.FormatInt(n, 10)
}
