// Package terms defines Deposit Terms: a machine-readable promise a realm makes
// about who can free (and therefore get refunded for) the bytes users pay for.
//
// Terms are versioned. Every record written through p/reclaim/owned remembers the
// version it was written under, so a realm can never change the rules for data
// that already exists.
package terms

import (
	"errors"
	"strconv"
	"strings"
	"time"
)

// Moderation modes.
const (
	ModerationNone  = "none"                // nobody but the owner touches records
	ModerationHide  = "hide"                // moderators can hide; bytes stay, owner can release any time
	ModerationEvict = "evict-owner-release" // hide + notify owner + owner-only release window
)

// Expiry modes.
const (
	ExpiryNone     = "none"      // records never expire
	ExpiryFixed    = "fixed"     // every record expires DefaultTTL after it is written
	ExpiryOwnerSet = "owner-set" // the owner may set an expiry on their own record
)

// MaxNotesLen bounds the free-text notes.
const MaxNotesLen = 1000

// Terms is the promise a realm makes to the people who pay its storage deposits.
type Terms struct {
	Version         int
	OwnerCanRelease bool          // must be true for a "Fair" grade
	ModerationMode  string        // none | hide | evict-owner-release
	EvictionWindow  time.Duration // owner-only release window after an eviction
	Expiry          string        // none | fixed | owner-set
	DefaultTTL      time.Duration // used when Expiry == fixed
	GracePeriod     time.Duration // after expiry, only the owner may release for this long
	SweepAllowed    bool          // after expiry+grace, anyone may sweep and keep the refund as a cleanup reward
	AdminCanDelete  bool          // must be false for "Fair"
	Notes           string        // plain-language extra info; sanitize before rendering
}

// Fair returns the recommended default: only owners free bytes, moderators can hide.
func Fair() Terms {
	return Terms{
		Version:         1,
		OwnerCanRelease: true,
		ModerationMode:  ModerationHide,
		Expiry:          ExpiryNone,
	}
}

var (
	ErrVersion    = errors.New("terms: version must be >= 1")
	ErrModeration = errors.New("terms: unknown moderation mode")
	ErrExpiry     = errors.New("terms: unknown expiry mode")
	ErrTTL        = errors.New("terms: fixed expiry needs DefaultTTL > 0")
	ErrSweep      = errors.New("terms: sweeping needs an expiry or an eviction window")
	ErrNegative   = errors.New("terms: durations must not be negative")
	ErrNotes      = errors.New("terms: notes too long")
	ErrWindow     = errors.New("terms: evict-owner-release needs EvictionWindow > 0")
)

// Validate checks that the terms are internally consistent.
func (t Terms) Validate() error {
	if t.Version < 1 {
		return ErrVersion
	}
	switch t.ModerationMode {
	case ModerationNone, ModerationHide, ModerationEvict:
	default:
		return ErrModeration
	}
	switch t.Expiry {
	case ExpiryNone, ExpiryFixed, ExpiryOwnerSet:
	default:
		return ErrExpiry
	}
	if t.EvictionWindow < 0 || t.DefaultTTL < 0 || t.GracePeriod < 0 {
		return ErrNegative
	}
	if t.Expiry == ExpiryFixed && t.DefaultTTL == 0 {
		return ErrTTL
	}
	if t.ModerationMode == ModerationEvict && t.EvictionWindow == 0 {
		return ErrWindow
	}
	if t.SweepAllowed && t.Expiry == ExpiryNone && t.ModerationMode != ModerationEvict {
		return ErrSweep
	}
	if len(t.Notes) > MaxNotesLen {
		return ErrNotes
	}
	return nil
}

// IsFair reports whether the terms meet the minimum bar for a "Fair" grade.
func (t Terms) IsFair() bool {
	return t.OwnerCanRelease && !t.AdminCanDelete
}

// Summary is a one-line plain-English description.
func (t Terms) Summary() string {
	if !t.OwnerCanRelease {
		return "You cannot delete your own data here, so your deposit may stay locked."
	}
	if t.AdminCanDelete {
		return "You can delete your data, but admins can too, and they would receive your deposit."
	}
	if t.SweepAllowed {
		return "Your data, your deposit, until it expires. After the grace period, anyone can clean it up and keep the refund."
	}
	return "Your data, your deposit. Only you can delete your data and get your GNOT back."
}

// Card renders the terms as a short markdown card for gnoweb.
func (t Terms) Card() string {
	var b strings.Builder
	b.WriteString("**Deposit Terms v" + strconv.Itoa(t.Version) + "**")
	if t.IsFair() {
		b.WriteString(" · Fair ✓")
	}
	b.WriteString("\n\n")
	b.WriteString(t.Summary() + "\n\n")
	b.WriteString("- " + yesNo(t.OwnerCanRelease, "You can delete your own data and get your GNOT back.", "You cannot delete your own data.") + "\n")
	switch t.ModerationMode {
	case ModerationNone:
		b.WriteString("- Nobody can moderate your data.\n")
	case ModerationHide:
		b.WriteString("- Moderators can hide spam but can't take your deposit.\n")
	case ModerationEvict:
		b.WriteString("- Moderators can evict a record. You then have " + Human(t.EvictionWindow) + " to delete it yourself and get your GNOT back.\n")
	}
	switch t.Expiry {
	case ExpiryFixed:
		b.WriteString("- Records expire " + Human(t.DefaultTTL) + " after you write them.\n")
	case ExpiryOwnerSet:
		b.WriteString("- You may set an expiry date on your own records.\n")
	}
	if t.Expiry != ExpiryNone && t.GracePeriod > 0 {
		b.WriteString("- After expiry, you have " + Human(t.GracePeriod) + " during which only you can delete it.\n")
	}
	if t.SweepAllowed {
		b.WriteString("- After that, anyone may clean up the record and receive its deposit as a reward.\n")
	}
	if t.AdminCanDelete {
		b.WriteString("- ⚠ Admins can delete your data and would receive your deposit.\n")
	}
	return b.String()
}

// Encode returns a stable JSON encoding (used by the registry, indexer and SDK).
func (t Terms) Encode() string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"version":` + strconv.Itoa(t.Version))
	b.WriteString(`,"owner_can_release":` + strconv.FormatBool(t.OwnerCanRelease))
	b.WriteString(`,"moderation_mode":` + strconv.Quote(t.ModerationMode))
	b.WriteString(`,"eviction_window_s":` + strconv.FormatInt(int64(t.EvictionWindow/time.Second), 10))
	b.WriteString(`,"expiry":` + strconv.Quote(t.Expiry))
	b.WriteString(`,"default_ttl_s":` + strconv.FormatInt(int64(t.DefaultTTL/time.Second), 10))
	b.WriteString(`,"grace_period_s":` + strconv.FormatInt(int64(t.GracePeriod/time.Second), 10))
	b.WriteString(`,"sweep_allowed":` + strconv.FormatBool(t.SweepAllowed))
	b.WriteString(`,"admin_can_delete":` + strconv.FormatBool(t.AdminCanDelete))
	b.WriteString(`,"notes":` + strconv.Quote(t.Notes))
	b.WriteString("}")
	return b.String()
}

// Human formats a duration in plain words ("24 hours", "7 days").
func Human(d time.Duration) string {
	switch {
	case d <= 0:
		return "no time"
	case d >= 72*time.Hour && d%(24*time.Hour) == 0:
		return plural(int64(d/(24*time.Hour)), "day")
	case d%time.Hour == 0:
		return plural(int64(d/time.Hour), "hour")
	case d%time.Minute == 0:
		return plural(int64(d/time.Minute), "minute")
	}
	return plural(int64(d/time.Second), "second")
}

func plural(n int64, unit string) string {
	s := strconv.FormatInt(n, 10) + " " + unit
	if n != 1 {
		s += "s"
	}
	return s
}

func yesNo(c bool, yes, no string) string {
	if c {
		return yes
	}
	return no
}
