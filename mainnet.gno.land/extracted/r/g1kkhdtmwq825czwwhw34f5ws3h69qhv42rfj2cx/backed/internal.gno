package backed

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
)

// userCaller names the account that signed a direct call. Coins attached to a
// call are only certain to be here when the caller is that account.
func userCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic("unauthorized: realm token is not current")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this directly from your account")
	}
	return prev.Address()
}

// refuseCoins fails a direct call that carries coins to a function that takes
// none, so that they go back to the sender instead of staying here unrecorded.
func refuseCoins(cur realm) {
	if !cur.IsCurrent() {
		panic("unauthorized: realm token is not current")
	}
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this call does not take coins")
	}
}

// sentCoins is the ugnot attached to the call. Use only after userCaller.
func sentCoins() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("attach ugnot, and nothing else, to this call")
	}
	return sent[0].Amount
}

func assertOpen(c *campaign) {
	if c.status != StatusLive || time.Now().Unix() >= c.deadline {
		panic("this campaign is closed")
	}
}

func mustCampaign(id uint64) *campaign {
	c, ok := campaigns.Get(key(id)).(*campaign)
	if !ok {
		panic("campaign not found")
	}
	return c
}

func mustPledge(id uint64) *pledge {
	p, ok := pledges.Get(key(id)).(*pledge)
	if !ok {
		panic("pass not found")
	}
	return p
}

func ownerOf(passID uint64) address {
	a, err := passToken.OwnerOf(tokenID(passID))
	if err != nil {
		panic("pass not found")
	}
	return a
}

// status of a contribution: held, confirmed, refundable or refunded.
func (p *pledge) status(c *campaign) string {
	switch {
	case p.refunded:
		return "refunded"
	case c.model != ModelGoal:
		return "confirmed"
	}
	switch c.state() {
	case StatusFunded:
		return "confirmed"
	case StatusFailed:
		return "refundable"
	}
	return "held"
}

// state is where a campaign stands now, whether or not anybody has sent the
// transaction that records it: live, funded, failed or ended.
func (c *campaign) state() string {
	if c.status != StatusLive {
		return c.status
	}
	if time.Now().Unix() < c.deadline {
		return StatusLive
	}
	if c.model != ModelGoal {
		return "ended"
	}
	if c.raised+c.matched >= c.goal {
		return StatusFunded
	}
	return StatusFailed
}

func isCategory(s string) bool {
	for _, c := range categories {
		if c == s {
			return true
		}
	}
	return false
}

func mustAddress(s, what string) address {
	a := address(s)
	if !a.IsValid() {
		panic(what + " is not a valid address")
	}
	return a
}

func parseTiers(spec string) []*tier {
	var out []*tier
	var last int64
	for _, line := range strings.Split(spec, "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		f := strings.Split(line, "|")
		if len(f) != 4 {
			panic("each tier is name|price|supply|perks")
		}
		price, err := strconv.ParseInt(strings.TrimSpace(f[1]), 10, 64)
		if err != nil || price < MinPrice || price > MaxPrice {
			panic("tier price is out of range")
		}
		if price <= last {
			panic("list tiers from the cheapest to the most expensive")
		}
		last = price
		supply, err := strconv.Atoi(strings.TrimSpace(f[2]))
		if err != nil || supply < 0 || supply > MaxSupply {
			panic("tier supply is out of range")
		}
		out = append(out, &tier{
			name:   cleanLine(f[0], "tier name", MaxTierName),
			price:  price,
			supply: supply,
			perks:  cleanLine(f[3], "perks", MaxPerks),
		})
	}
	if len(out) == 0 || len(out) > MaxTiers {
		panic("a campaign has one to four tiers")
	}
	return out
}

func cleanLine(s, what string, max int) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic(what + " is required")
	}
	return checkText(s, what, max, false)
}

func cleanText(s, what string, max int) string {
	s = strings.TrimSpace(strings.ReplaceAll(s, "\r\n", "\n"))
	if s == "" {
		panic(what + " is required")
	}
	return checkText(s, what, max, true)
}

func cleanOptional(s, what string, max int) string {
	s = strings.TrimSpace(s)
	return checkText(s, what, max, false)
}

func checkText(s, what string, max int, newlines bool) string {
	if !utf8.ValidString(s) || utf8.RuneCountInString(s) > max {
		panic(what + " is too long (at most " + itoa(max) + " characters)")
	}
	for _, r := range s {
		if (r < 0x20 && !(newlines && r == '\n')) || r == 0x7f || (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) {
			panic(what + " contains characters that are not allowed")
		}
	}
	return s
}

func cleanURL(s, what string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	if len(s) > MaxURL || !strings.HasPrefix(s, "https://") || strings.ContainsAny(s, " \t\n\r\"'<>()[]`\\") {
		panic(what + " must be a plain https link")
	}
	return s
}

// cleanArt accepts the key of a bundled cover or an https image link.
func cleanArt(s string) string {
	s = strings.TrimSpace(s)
	if strings.HasPrefix(s, "https://") {
		return cleanURL(s, "cover")
	}
	if len(s) > 32 {
		panic("cover must be a short key or an https link")
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-') {
			panic("cover must be a short key or an https link")
		}
	}
	return s
}

func key(id uint64) string            { return seqid.ID(id).String() }
func tokenID(id uint64) grc721.TokenID { return grc721.TokenID(num(id)) }

func passNumber(tid grc721.TokenID) uint64 {
	n, err := strconv.ParseUint(string(tid), 10, 64)
	if err != nil {
		panic(err)
	}
	return n
}

func num(v uint64) string { return strconv.FormatUint(v, 10) }
func i64(v int64) string  { return strconv.FormatInt(v, 10) }
func itoa(v int) string   { return strconv.Itoa(v) }

// gnot writes an amount of ugnot in GNOT, without trailing zeros.
func gnot(u int64) string {
	whole := i64(u / 1_000_000)
	frac := i64(u%1_000_000 + 1_000_000)[1:]
	frac = strings.TrimRight(frac, "0")
	if frac == "" {
		return whole
	}
	return whole + "." + frac
}
