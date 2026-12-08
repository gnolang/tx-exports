// Package season runs a Deloan testnet season: soulbound badges, the
// storm schedule, and each address's free-mint allowance for the mainnet
// Founding Member NFT.
//
// Badges are decided by a public script (scripts/season/verify.py) from
// on-chain events, which anyone can re-run; this realm records the results
// and their reasons. Badges cannot be transferred. When the season ends the
// owner finalizes it: nothing changes afterwards, and MintAllowance becomes
// the allowlist for the mainnet mint.
//
// The NFT carries rights only (a governance vote and early access to new
// markets). It is not a share of any revenue. TESTNET ONLY.
package season

import (
	"strconv"
	"strings"
	"time"

	"chain"

	"gno.land/p/nt/avl/v0"
)

// owner is rewritten to the deployer by the testnet build.
const owner = address("g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58")

// The four badges, in display order.
var badgeOrder = []string{"explorer", "survivor", "liquidator", "bughunter"}

var badgeInfo = map[string][2]string{
	"explorer":   {"Explorer", "Supplied, posted collateral, borrowed and repaid, in every market"},
	"survivor":   {"Storm Survivor", "Held an open loan through a price storm without being liquidated"},
	"liquidator": {"Liquidator", "Completed at least one liquidation"},
	"bughunter":  {"Bug Hunter", "Reported a valid bug"},
}

// Free mints by number of badges held: 1 -> 1, 2 -> 2, 3 -> 3, all four -> 5.
var mintsFor = []int{0, 1, 2, 3, 5}

type award struct {
	Badge  string
	At     int64
	Reason string
}

type holder struct {
	Awards []award
	Last   int64 // time of the latest award; ties on the leaderboard go to whoever got there first
}

type storm struct {
	ID        int
	Start     int64
	End       int64
	Title     string
	Cancelled bool // called off before it started; it still counts for nothing
}

// MinStormNotice is how far ahead a storm must be announced, so players in
// every time zone can get ready (testnet activity is light and scattered).
const MinStormNotice int64 = 72 * 3600

// MaxLeaderboard bounds the leaderboard SeasonJSON returns.
const MaxLeaderboard = 100

var (
	holders = avl.NewTree() // address -> *holder
	// rank orders the holders for the leaderboard (rankKey -> address). Award
	// and Revoke keep it in step, so no read sorts all holders (fifth pass
	// V14: a sort on every read ran out of query gas at about 1,600 holders).
	rank      = avl.NewTree()
	storms    []storm
	finalized bool
	endedAt   int64

	// Planned season window, for the page (Finalize is what ends it).
	startsAt, endsAt int64
	// Badges count only for addresses with a registered gno.land username
	// (r/sys/users); the public badge script reads this flag.
	usernameRequired = true
)

func mustOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("season: owner only")
	}
}

func mustOpen() {
	if finalized {
		panic("season: finalized; nothing can change")
	}
}

func validBadge(b string) {
	if _, ok := badgeInfo[b]; !ok {
		panic("season: unknown badge " + b)
	}
}

// Award gives addr a badge, with the reason recorded publicly.
func Award(cur realm, addr address, badge, reason string) {
	mustOwner(cur)
	mustOpen()
	validBadge(badge)
	if !addr.IsValid() {
		panic("season: invalid address")
	}
	k := addr.String()
	h := get(addr)
	if h == nil {
		h = &holder{}
		holders.Set(k, h)
	} else {
		for _, a := range h.Awards {
			if a.Badge == badge {
				panic("season: already awarded")
			}
		}
		rank.Remove(rankKey(k, h))
	}
	now := time.Now().Unix()
	h.Awards = append(h.Awards, award{Badge: badge, At: now, Reason: reason})
	h.Last = now
	rank.Set(rankKey(k, h), k)
	chain.Emit("BadgeAwarded", "address", addr.String(), "badge", badge, "reason", reason)
}

// Revoke removes a badge awarded in error or obtained by abuse, before the
// season is finalized. The reason is recorded in the event.
func Revoke(cur realm, addr address, badge, reason string) {
	mustOwner(cur)
	mustOpen()
	h := get(addr)
	if h == nil {
		panic("season: no badges")
	}
	var kept []award
	last := int64(0)
	for _, a := range h.Awards {
		if a.Badge == badge {
			continue
		}
		kept = append(kept, a)
		if a.At > last {
			last = a.At
		}
	}
	if len(kept) == len(h.Awards) {
		panic("season: badge not held")
	}
	k := addr.String()
	rank.Remove(rankKey(k, h))
	// Ties go to whoever reached the count first: after a revoke that is the
	// time of the latest badge still held.
	h.Awards, h.Last = kept, last
	if len(kept) == 0 {
		holders.Remove(k)
	} else {
		rank.Set(rankKey(k, h), k)
	}
	chain.Emit("BadgeRevoked", "address", addr.String(), "badge", badge, "reason", reason)
}

// ScheduleStorm announces a price storm (unix seconds), at least
// MinStormNotice ahead.
func ScheduleStorm(cur realm, start, durationSeconds int64, title string) int {
	mustOwner(cur)
	mustOpen()
	if durationSeconds <= 0 || start <= 0 {
		panic("season: bad storm window")
	}
	if start < time.Now().Unix()+MinStormNotice {
		panic("season: storms must be announced at least 72 hours ahead")
	}
	id := len(storms) + 1
	storms = append(storms, storm{ID: id, Start: start, End: start + durationSeconds, Title: title})
	chain.Emit("StormScheduled", "id", strconv.Itoa(id), "start", strconv.FormatInt(start, 10), "title", title)
	return id
}

// CancelStorm calls off an announced storm before it starts. It stays listed,
// marked cancelled, so the record of what was announced is kept; the badge
// script ignores it.
func CancelStorm(cur realm, id int) {
	mustOwner(cur)
	mustOpen()
	if id < 1 || id > len(storms) {
		panic("season: no such storm")
	}
	if storms[id-1].Cancelled {
		panic("season: storm already cancelled")
	}
	if time.Now().Unix() >= storms[id-1].Start {
		panic("season: the storm has started; only a storm that has not can be cancelled")
	}
	storms[id-1].Cancelled = true
	chain.Emit("StormCancelled", "id", strconv.Itoa(id))
}

// SetSchedule publishes the season's planned start and end (unix seconds).
func SetSchedule(cur realm, start, end int64) {
	mustOwner(cur)
	mustOpen()
	if start <= 0 || end <= start {
		panic("season: bad schedule")
	}
	startsAt, endsAt = start, end
	chain.Emit("ScheduleSet", "start", strconv.FormatInt(start, 10), "end", strconv.FormatInt(end, 10))
}

// SetUsernameRule turns the registered-username requirement on or off.
func SetUsernameRule(cur realm, required bool) {
	mustOwner(cur)
	mustOpen()
	usernameRequired = required
	chain.Emit("UsernameRule", "required", strconv.FormatBool(required))
}

// Finalize ends the season for good: badges and allowances are frozen.
func Finalize(cur realm) {
	mustOwner(cur)
	mustOpen()
	finalized = true
	endedAt = time.Now().Unix()
	chain.Emit("SeasonFinalized", "holders", strconv.Itoa(holders.Size()))
}

// ---- views ----

func get(addr address) *holder {
	v := holders.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*holder)
}

// BadgesOf returns the badges an address holds, comma-separated, in display order.
func BadgesOf(addr address) string {
	h := get(addr)
	if h == nil {
		return ""
	}
	var out []string
	for _, b := range badgeOrder {
		for _, a := range h.Awards {
			if a.Badge == b {
				out = append(out, b)
			}
		}
	}
	return strings.Join(out, ",")
}

// MintAllowance is the number of free Founding Member mints addr has earned.
func MintAllowance(addr address) int {
	h := get(addr)
	if h == nil {
		return 0
	}
	return mintsFor[len(h.Awards)]
}

func IsFinalized() bool { return finalized }

type ranked struct {
	addr  string
	count int
	last  int64
}

// rankKey orders the leaderboard: most badges first, then whoever reached
// that count first, then by address.
func rankKey(addr string, h *holder) string {
	last := strconv.FormatInt(h.Last, 10)
	return strconv.Itoa(9-len(h.Awards)) + ":" + strings.Repeat("0", 20-len(last)) + last + ":" + addr
}

// leaders returns the first n holders in leaderboard order.
func leaders(n int) []ranked {
	var rs []ranked
	if n <= 0 {
		return rs
	}
	rank.Iterate("", "", func(_ string, v any) bool {
		a := v.(string)
		h := holders.Get(a).(*holder)
		rs = append(rs, ranked{a, len(h.Awards), h.Last})
		return len(rs) >= n
	})
	return rs
}

// SeasonJSON describes the season for the app: badges, mint table, storms,
// totals and the top of the leaderboard (at most MaxLeaderboard entries).
func SeasonJSON(top int) string {
	if top > MaxLeaderboard {
		top = MaxLeaderboard
	}
	var b strings.Builder
	b.WriteString(`{"finalized":` + strconv.FormatBool(finalized) + `,"endedAt":` + strconv.FormatInt(endedAt, 10))
	b.WriteString(`,"now":` + strconv.FormatInt(time.Now().Unix(), 10))
	b.WriteString(`,"startsAt":` + strconv.FormatInt(startsAt, 10) + `,"endsAt":` + strconv.FormatInt(endsAt, 10))
	b.WriteString(`,"usernameRequired":` + strconv.FormatBool(usernameRequired) +
		`,"minStormNotice":` + strconv.FormatInt(MinStormNotice, 10))
	b.WriteString(`,"badges":[`)
	for i, k := range badgeOrder {
		if i > 0 {
			b.WriteString(",")
		}
		info := badgeInfo[k]
		b.WriteString(`{"id":` + q(k) + `,"name":` + q(info[0]) + `,"how":` + q(info[1]) + `}`)
	}
	b.WriteString(`],"mints":[0,1,2,3,5],"storms":[`)
	for i, s := range storms {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":` + strconv.Itoa(s.ID) + `,"start":` + strconv.FormatInt(s.Start, 10) +
			`,"end":` + strconv.FormatInt(s.End, 10) + `,"title":` + q(s.Title) +
			`,"cancelled":` + strconv.FormatBool(s.Cancelled) + `}`)
	}
	b.WriteString(`],"holders":` + strconv.Itoa(holders.Size()) + `,"leaderboard":[`)
	for i, r := range leaders(top) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"address":` + q(r.addr) + `,"badges":` + q(BadgesOf(address(r.addr))) +
			`,"mints":` + strconv.Itoa(mintsFor[r.count]) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

// HolderJSON is one address's badges, reasons and allowance.
func HolderJSON(addr address) string {
	h := get(addr)
	var b strings.Builder
	b.WriteString(`{"address":` + q(addr.String()) + `,"mints":` + strconv.Itoa(MintAllowance(addr)) + `,"awards":[`)
	if h != nil {
		for i, a := range h.Awards {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"badge":` + q(a.Badge) + `,"at":` + strconv.FormatInt(a.At, 10) + `,"reason":` + q(a.Reason) + `}`)
		}
	}
	b.WriteString(`]}`)
	return b.String()
}

// AllowlistCSV is the frozen allowlist for the mainnet mint: address,mints.
// It refuses until the season is finalized, so nobody snapshots a moving list.
func AllowlistCSV() string {
	if !finalized {
		panic("season: not finalized yet")
	}
	var b strings.Builder
	holders.Iterate("", "", func(k string, v any) bool {
		b.WriteString(k + "," + strconv.Itoa(mintsFor[len(v.(*holder).Awards)]) + "\n")
		return false
	})
	return b.String()
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Deloan testnet season\n\n")
	if finalized {
		b.WriteString("**Finished.** Badges and mint allowances are final.\n\n")
	}
	b.WriteString("Earn badges by using Deloan on testnet. Each badge counts toward free mints of the ")
	b.WriteString("Founding Member NFT on mainnet: 1 badge = 1 mint, 2 = 2, 3 = 3, all four = 5. ")
	b.WriteString("The NFT carries rights (a governance vote and early access to new markets), not income.\n\n")
	if startsAt > 0 {
		b.WriteString("Season: " + time.Unix(startsAt, 0).UTC().Format("2006-01-02") + " to " +
			time.Unix(endsAt, 0).UTC().Format("2006-01-02") + " (UTC).\n\n")
	}
	if usernameRequired {
		b.WriteString("Badges count only for addresses with a registered gno.land username ")
		b.WriteString("(free, at [r/sys/namereg/v0](/r/sys/namereg/v0)). Storms are announced at least 72 hours ahead.\n\n")
	}
	b.WriteString("| Badge | How to earn it |\n|---|---|\n")
	for _, k := range badgeOrder {
		b.WriteString("| " + badgeInfo[k][0] + " | " + badgeInfo[k][1] + " |\n")
	}
	if len(storms) > 0 {
		b.WriteString("\n## Storms\n\n")
		for _, s := range storms {
			line := "- " + time.Unix(s.Start, 0).UTC().Format("2006-01-02 15:04 UTC") + ": " + md(s.Title)
			if s.Cancelled {
				line += " (cancelled)"
			}
			b.WriteString(line + "\n")
		}
	}
	b.WriteString("\n## Leaderboard\n\n")
	rs := leaders(50)
	if len(rs) == 0 {
		b.WriteString("No badges yet.\n")
	}
	for i, r := range rs {
		b.WriteString(strconv.Itoa(i+1) + ". `" + r.addr + "`: " + strings.ReplaceAll(BadgesOf(address(r.addr)), ",", ", ") +
			" (" + strconv.Itoa(mintsFor[r.count]) + " mints)\n")
	}
	return b.String()
}

// q quotes a string for JSON and keeps the result printable ASCII: every
// other character becomes a \u escape (a surrogate pair above U+FFFF, and
// U+FFFD for invalid UTF-8). vm/qeval re-quotes a returned string Go-style,
// so DEL or another non-printable character in an owner-written title or
// reason would reach the app as a \x escape that JSON.parse rejects (fifth
// pass V19).
func q(s string) string {
	var out strings.Builder
	out.WriteString(`"`)
	for _, r := range s {
		switch {
		case r == '"':
			out.WriteString(`\"`)
		case r == '\\':
			out.WriteString(`\\`)
		case r >= 0x20 && r < 0x7f:
			out.WriteRune(r)
		case r > 0xffff:
			r -= 0x10000
			writeU4(&out, 0xd800+(r>>10))
			writeU4(&out, 0xdc00+(r&0x3ff))
		default:
			writeU4(&out, r)
		}
	}
	out.WriteString(`"`)
	return out.String()
}

func writeU4(out *strings.Builder, r rune) {
	const hex = "0123456789abcdef"
	out.WriteString(`\u`)
	for shift := 12; shift >= 0; shift -= 4 {
		out.WriteString(string(hex[(r>>uint(shift))&0xf]))
	}
}

// md keeps owner-written titles from breaking the page's Markdown.
func md(s string) string {
	return strings.NewReplacer("[", "(", "]", ")", "<", "", ">", "", "`", "'").Replace(s)
}
