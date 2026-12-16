// Package posttip is a creator tipping jar on Gno.land.
//
// Anyone can tip a creator in GNOT with a public message. A tip can
// reference the exact post that earned it, so support is tied to real
// work, not just a wallet. Every creator page shows their tips and a
// leaderboard of their top supporters. Tips go straight to the creator:
// this realm never holds the money.
package posttip

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	// Denom is the only coin this jar accepts.
	Denom = "ugnot"

	maxMessageLen = 280
	maxLinkLen    = 200
	maxNameLen    = 40
	maxBioLen     = 160
)

// Tip is one public tip from a supporter to a creator.
type Tip struct {
	ID       int64
	From     address
	Creator  address
	Amount   int64 // ugnot
	Message  string
	PostLink string
	Height   int64
}

// Profile is a creator's public name and bio.
type Profile struct {
	Name string
	Bio  string
}

var (
	tips     []Tip
	profiles = map[address]Profile{}
)

// SetProfile lets a creator set the public name and bio shown on
// their jar page. Only the creator can change their own profile.
func SetProfile(cur realm, name string, bio string) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	name = clean(name, maxNameLen)
	bio = clean(bio, maxBioLen)
	if name == "" {
		panic("name must not be empty")
	}
	profiles[cur.Previous().Address()] = Profile{Name: name, Bio: bio}
}

// SendTip tips a creator the ugnot attached to this call, with a
// public message and an optional link to the post being tipped.
// The full amount is forwarded to the creator in the same call.
// Returns the tip id.
func SendTip(cur realm, creator address, message string, postLink string) int64 {
	// Reject non-EOA callers: unsafe.OriginSend() describes coins that
	// actually landed at this realm only for a pure user call.
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if creator == address("") {
		panic("creator address must not be empty")
	}
	if creator == cur.Address() {
		panic("cannot tip the jar itself")
	}
	message = clean(message, maxMessageLen)
	postLink = clean(postLink, maxLinkLen)
	if postLink != "" && !strings.HasPrefix(postLink, "https://") && !strings.HasPrefix(postLink, "http://") {
		panic("post link must start with http:// or https://")
	}

	amount := unsafe.OriginSend().AmountOf(Denom)
	if amount <= 0 {
		panic("attach ugnot to the call to tip")
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if banker_.GetCoin(cur.Address(), Denom) < amount {
		panic("sent coins did not reach the jar")
	}
	banker_.SendCoins(cur.Address(), creator, chain.NewCoins(chain.NewCoin(Denom, amount)))

	id := int64(len(tips)) + 1
	tips = append(tips, Tip{
		ID:       id,
		From:     cur.Previous().Address(),
		Creator:  creator,
		Amount:   amount,
		Message:  message,
		PostLink: postLink,
		Height:   runtime.ChainHeight(),
	})
	return id
}

// TipCount returns how many tips the jar has recorded.
func TipCount() int64 { return int64(len(tips)) }

// TotalTipped returns the total ugnot tipped through the jar.
func TotalTipped() int64 {
	var total int64
	for _, t := range tips {
		total += t.Amount
	}
	return total
}

// CreatorTotal returns the total ugnot a creator has received.
func CreatorTotal(creator address) int64 {
	var total int64
	for _, t := range tips {
		if t.Creator == creator {
			total += t.Amount
		}
	}
	return total
}

// ProfileOf returns a creator's profile name and bio.
func ProfileOf(creator address) (string, string) {
	p := profiles[creator]
	return p.Name, p.Bio
}

type supporter struct {
	Addr  address
	Total int64
	Count int64
}

// topSupporters ranks a creator's supporters by total tipped.
func topSupporters(creator address) []supporter {
	byAddr := map[address]*supporter{}
	var order []address
	for _, t := range tips {
		if t.Creator != creator {
			continue
		}
		s, ok := byAddr[t.From]
		if !ok {
			s = &supporter{Addr: t.From}
			byAddr[t.From] = s
			order = append(order, t.From)
		}
		s.Total += t.Amount
		s.Count++
	}
	out := make([]supporter, 0, len(order))
	for _, a := range order {
		out = append(out, *byAddr[a])
	}
	sortSupporters(out)
	return out
}

// topCreators ranks creators by total received.
func topCreators() []supporter {
	byAddr := map[address]*supporter{}
	var order []address
	for _, t := range tips {
		s, ok := byAddr[t.Creator]
		if !ok {
			s = &supporter{Addr: t.Creator}
			byAddr[t.Creator] = s
			order = append(order, t.Creator)
		}
		s.Total += t.Amount
		s.Count++
	}
	out := make([]supporter, 0, len(order))
	for _, a := range order {
		out = append(out, *byAddr[a])
	}
	sortSupporters(out)
	return out
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	replacer := strings.NewReplacer(
		"\n", " ", "\r", " ", "|", "/", "<", "(", ">", ")",
		"[", "(", "]", ")", "`", "'",
	)
	s = replacer.Replace(s)
	if len(s) > max {
		s = s[:max]
	}
	return strings.TrimSpace(s)
}

// gnot formats ugnot as a short GNOT string, for example 1.5 GNOT.
func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac+1000000, 10)[1:]
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func displayName(addr address) string {
	if p, ok := profiles[addr]; ok && p.Name != "" {
		return p.Name
	}
	return addr.String()
}

// Render shows the jar. Paths:
//
//	""                  home: totals, top creators, latest tips
//	"creator/<address>" one creator: profile, supporter leaderboard, tips
//	"tips"              every tip, newest first
func Render(path string) string {
	if strings.HasPrefix(path, "creator/") {
		return renderCreator(address(strings.TrimPrefix(path, "creator/")))
	}
	if path == "tips" {
		return renderTips(tips)
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# PostTip Jar\n\n")
	b.WriteString("Tip a creator for a specific post. The tip, your message, and the post link stay public on chain, and every creator gets a supporter leaderboard.\n\n")
	b.WriteString("- Tips sent: **" + strconv.FormatInt(TipCount(), 10) + "**\n")
	b.WriteString("- Total tipped: **" + gnot(TotalTipped()) + "**\n\n")

	creators := topCreators()
	if len(creators) > 0 {
		b.WriteString("## Top creators\n\n")
		b.WriteString("| Creator | Received | Tips |\n|---|---|---|\n")
		for _, c := range creators {
			b.WriteString("| [" + displayName(c.Addr) + "](creator/" + c.Addr.String() + ") | " + gnot(c.Total) + " | " + strconv.FormatInt(c.Count, 10) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Latest tips\n\n")
	if len(tips) == 0 {
		b.WriteString("No tips yet. Be the first supporter.\n")
	} else {
		b.WriteString(tipTable(recent(tips, 10)))
	}
	b.WriteString("\n## How to tip\n\n")
	b.WriteString("Call `SendTip(creator, message, postLink)` and attach ugnot to the call. Creators call `SetProfile(name, bio)` to name their jar.\n")
	return b.String()
}

func renderCreator(creator address) string {
	var b strings.Builder
	b.WriteString("# " + displayName(creator) + "\n\n")
	if p, ok := profiles[creator]; ok && p.Bio != "" {
		b.WriteString(p.Bio + "\n\n")
	}
	b.WriteString("- Creator: `" + creator.String() + "`\n")
	b.WriteString("- Received: **" + gnot(CreatorTotal(creator)) + "**\n\n")

	supporters := topSupporters(creator)
	b.WriteString("## Top supporters\n\n")
	if len(supporters) == 0 {
		b.WriteString("No supporters yet.\n\n")
	} else {
		b.WriteString("| Rank | Supporter | Tipped | Tips |\n|---|---|---|---|\n")
		for i, s := range supporters {
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + displayName(s.Addr) + " | " + gnot(s.Total) + " | " + strconv.FormatInt(s.Count, 10) + " |\n")
		}
		b.WriteString("\n")
	}

	var mine []Tip
	for _, t := range tips {
		if t.Creator == creator {
			mine = append(mine, t)
		}
	}
	b.WriteString("## Tips\n\n")
	if len(mine) == 0 {
		b.WriteString("No tips yet.\n")
	} else {
		b.WriteString(tipTable(recent(mine, len(mine))))
	}
	return b.String()
}

func renderTips(all []Tip) string {
	var b strings.Builder
	b.WriteString("# All tips\n\n")
	if len(all) == 0 {
		b.WriteString("No tips yet.\n")
		return b.String()
	}
	b.WriteString(tipTable(recent(all, len(all))))
	return b.String()
}

func recent(all []Tip, n int) []Tip {
	if n > len(all) {
		n = len(all)
	}
	out := make([]Tip, 0, n)
	for i := len(all) - 1; i >= len(all)-n; i-- {
		out = append(out, all[i])
	}
	return out
}

func tipTable(list []Tip) string {
	var b strings.Builder
	b.WriteString("| Amount | From | Creator | Message | Post |\n|---|---|---|---|---|\n")
	for _, t := range list {
		post := "-"
		if t.PostLink != "" {
			post = "[view post](" + t.PostLink + ")"
		}
		msg := t.Message
		if msg == "" {
			msg = "-"
		}
		b.WriteString("| " + gnot(t.Amount) + " | " + displayName(t.From) + " | [" + displayName(t.Creator) + "](creator/" + t.Creator.String() + ") | " + msg + " | " + post + " |\n")
	}
	return b.String()
}

// sortSupporters ranks by total descending, address ascending on ties.
func sortSupporters(list []supporter) {
	for i := 0; i < len(list); i++ {
		for j := i + 1; j < len(list); j++ {
			a, b := list[i], list[j]
			if b.Total > a.Total || (b.Total == a.Total && b.Addr < a.Addr) {
				list[i], list[j] = b, a
			}
		}
	}
}
