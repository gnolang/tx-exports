// Package day100 celebrates gno.land mainnet turning 100 days old on
// December 21, 2026.
//
// Anyone can claim one free Day 100 badge, straight from their wallet.
// A claim records the block, the time and the gno.land day it happened,
// and can carry one vote for the app (realm) that made the claimer's
// first 100 days. Claims appear on a public wall and votes on a
// leaderboard, both rendered by this realm on gno.land.
//
// Other realms can check the badge with HasBadge or BadgeOf, for example
// to welcome early users. The register behind it is the reusable
// package gno.land/p/.../milestone.
//
// The Day 100 web app reads this realm together with public chain data
// to build each address's story card. See the README for details.
package day100

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"regexp"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"

	"gno.land/p/nym-finney001/milestone"
)

// Launch is the start of gno.land mainnet's first day, in UTC.
// Day 0 is September 12, 2026, so Day 100 is December 21, 2026.
var Launch = time.Date(2026, time.September, 12, 0, 0, 0, 0, time.UTC)

const (
	// maxPathLen caps the length of a voted realm path.
	maxPathLen = 128
	day        = 24 * time.Hour
)

var (
	ErrPaused      = errors.New("day100: claims are paused")
	ErrNonUserCall = errors.New("day100: claim directly from your wallet")
	ErrBadFavorite = errors.New("day100: favorite must be a realm path, like gno.land/r/name/app")
	ErrSelfVote    = errors.New("day100: vote for another app, not Day 100 itself")
	ErrBadSiteURL  = errors.New("day100: site URL must be a plain https:// link")
)

// AppVotes is one row of the leaderboard.
type AppVotes struct {
	Path  string
	Votes int
}

var (
	badges  = milestone.New()
	votes   avl.Tree // realm path -> int
	owner   = ownable.NewWithAddress(address("g1z98djfjxyccp6hnlhehuprqq4xwtjkrlwqnkz0"))
	paused  bool
	siteURL string // the Day 100 web app, linked from the realm page

	selfPath    string // this realm's package path, set in init
	chainDomain = runtime.ChainDomain()
	onMainnet   = runtime.ChainID() == "gnoland-1"

	realmPathRe = regexp.MustCompile(`^gno\.land/r/[a-z0-9][a-z0-9_\-]*(/[a-z0-9_][a-z0-9_\-]*)+$`)
	siteURLRe   = regexp.MustCompile(`^https://[a-zA-Z0-9.\-]+(/[a-zA-Z0-9._~\-/]*)?$`)
)

func init() {
	selfPath = unsafe.CurrentRealm().PkgPath()
}

// Claim gives the caller a Day 100 badge. It must be called directly
// from a wallet, and each address can claim once.
//
// favorite is optional. Pass the path of the app that made your first
// 100 days (for example "gno.land/r/gnoswap/pool", or a gno.land link
// to it) to add one vote for it on the leaderboard. Pass "" to skip.
func Claim(cur realm, favorite string) {
	if paused {
		panic(ErrPaused)
	}
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic(ErrNonUserCall)
	}
	fav, err := cleanFavorite(favorite)
	if err != nil {
		panic(err)
	}

	now := time.Now()
	c, err := badges.Add(caller.Address(), runtime.ChainHeight(), now, fav)
	if err != nil {
		panic(err)
	}
	if fav != "" {
		votes.Set(fav, VotesFor(fav)+1)
	}

	chain.Emit("Claim",
		"serial", strconv.Itoa(c.Serial),
		"address", c.Addr.String(),
		"day", strconv.Itoa(DayOf(now)),
		"favorite", fav,
	)
}

// HasBadge reports whether addr has claimed the Day 100 badge.
func HasBadge(addr address) bool {
	return badges.Has(addr)
}

// BadgeOf returns the serial number of addr's badge and the gno.land day
// it was claimed on. ok is false if addr has no badge.
func BadgeOf(addr address) (serial int, claimDay int, ok bool) {
	c, found := badges.Get(addr)
	if !found {
		return 0, 0, false
	}
	return c.Serial, DayOf(c.Time), true
}

// TotalBadges returns how many badges have been claimed.
func TotalBadges() int {
	return badges.Size()
}

// VotesFor returns the number of votes for a realm path.
func VotesFor(path string) int {
	v := votes.Get(path)
	if v == nil {
		return 0
	}
	return v.(int)
}

// TopApps returns up to n apps with the most votes, best first.
// Apps with the same number of votes are listed alphabetically.
func TopApps(n int) []AppVotes {
	top := []AppVotes{}
	if n <= 0 {
		return top
	}
	votes.Iterate("", "", func(path string, v any) bool {
		row := AppVotes{Path: path, Votes: v.(int)}
		i := len(top)
		for i > 0 && top[i-1].Votes < row.Votes {
			i--
		}
		if i < n {
			top = append(top, AppVotes{})
			copy(top[i+1:], top[i:])
			top[i] = row
			if len(top) > n {
				top = top[:n]
			}
		}
		return false
	})
	return top
}

// DayOf returns the gno.land day of t, counting whole UTC calendar days
// since launch: 0 on September 12, 2026 and 100 on December 21, 2026.
// Times before launch give negative days.
func DayOf(t time.Time) int {
	return int(t.UTC().Truncate(day).Sub(Launch) / day)
}

// Today returns the current gno.land day.
func Today() int {
	return DayOf(time.Now())
}

// Owner returns the address that can pause claims and set the site link.
func Owner() address {
	return owner.Owner()
}

// SetPaused stops (true) or resumes (false) new claims. Owner only.
// Existing badges and votes are never changed.
func SetPaused(cur realm, p bool) {
	owner.AssertOwnedBy(cur.Previous().Address())
	paused = p
	chain.Emit("Paused", "paused", strconv.FormatBool(p))
}

// SetSiteURL sets the link to the Day 100 web app shown on the realm
// page. Pass "" to remove it. Owner only.
func SetSiteURL(cur realm, url string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	if url != "" && (len(url) > 200 || !siteURLRe.MatchString(url)) {
		panic(ErrBadSiteURL)
	}
	siteURL = url
	chain.Emit("SiteURL", "url", url)
}

// cleanFavorite turns a pasted realm path or gno.land link into a
// canonical realm path ("gno.land/r/..."), or rejects it.
func cleanFavorite(s string) (string, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return "", nil
	}
	s = strings.TrimPrefix(s, "https://")
	s = strings.TrimPrefix(s, "http://")
	if strings.HasPrefix(s, "/r/") {
		s = chainDomain + s
	}
	// Drop gnoweb extras: ":render/path", "$help", "?query", "#anchor".
	if i := strings.IndexAny(s, ":$?#"); i >= 0 {
		s = s[:i]
	}
	s = strings.TrimSuffix(s, "/")
	if len(s) > maxPathLen || !realmPathRe.MatchString(s) {
		return "", ErrBadFavorite
	}
	if s == selfPath {
		return "", ErrSelfVote
	}
	return s, nil
}
