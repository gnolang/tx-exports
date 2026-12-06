// Package coppermug is The Copper Mug: a small, persistent tavern that lives
// on Gno.land. Every wallet is a patron, every patron has a purse of copper
// coins, and the house game is a round of two-dice "bones".
//
// The whole economy is play money. No GNOT ever changes hands at this table.
package coppermug

import (
	"chain"
	"chain/runtime"
	"hash/adler32"
	"sort"
	"strconv"
	"strings"
	"unicode"
)

const (
	// RealmPath is the on-chain address of this realm. It is also the prefix
	// used by every in-realm link.
	RealmPath = "gno.land/r/g1j2s4dxfg0emfn0jnduh2r7pafmzuqs02c4es2s/coppermug"

	WelcomePurse    = 100 // copper handed to a new patron
	AlePrice        = 12  // copper for one house ale
	GiftPrice       = 15  // copper to slide a mug to someone else
	MaxMerriness    = 3   // mugs that can be stacked
	ShiftCooldown   = 10  // blocks between paid shifts
	ShiftBase       = 15  // minimum shift pay
	ShiftVariance   = 11  // shift pay is ShiftBase + [0, ShiftVariance)
	CharityFloor    = 10  // below this purse a patron may ask for charity
	CharityAmount   = 25  // copper in a charity cup
	CharityCooldown = 100 // blocks between charity cups
	MinWager        = 10
	MaxWager        = 300
	MaxLog          = 40 // tavern log entries kept on chain
	MaxNameRunes    = 20
)

// Patron is one stool at the bar, keyed by the wallet that sat down.
type Patron struct {
	Addr        string
	Name        string
	Purse       int64
	Merriness   int
	Joined      int64
	Rounds      int64
	Wins        int64
	Losses      int64
	Pushes      int64
	Streak      int64
	BestStreak  int64
	BestWin     int64
	TotalWon    int64
	TotalLost   int64
	Drinks      int64
	Gifts       int64
	LastShift   int64
	LastCharity int64
}

// LogEntry is one line in the tavern's public log.
type LogEntry struct {
	Seq    int64
	Height int64
	Actor  string
	Text   string
}

var (
	patrons = map[string]*Patron{} // address -> patron
	names   = map[string]string{}  // lowercase name -> address

	logEntries []LogEntry

	logSeq       int64
	totalRounds  int64
	totalPatrons int64
	housePurse   int64
	biggestPot   int64
	biggestName  string
)

// ---------------------------------------------------------------- entry ----

// EnterTavern seats the caller, or welcomes them back. A new patron receives
// WelcomePurse copper from the house.
func EnterTavern(cur realm, name string) string {
	addr := cur.Previous().Address().String()
	clean := sanitizeName(name)
	key := strings.ToLower(clean)

	if p, ok := patrons[addr]; ok {
		oldKey := strings.ToLower(p.Name)
		if oldKey != key {
			if _, taken := names[key]; taken {
				panic("That name is already carved into another stool.")
			}
			delete(names, oldKey)
			names[key] = addr
			p.Name = clean
			addLog(addr, p.Name+" renames their stool.")
			chain.Emit("PatronRenamed", "addr", addr, "name", clean)
		}
		return "Welcome back, " + p.Name + ". Your purse holds " + comma(p.Purse) + " copper."
	}

	if _, taken := names[key]; taken {
		panic("That name is already carved into another stool. Pick another.")
	}

	p := &Patron{
		Addr:   addr,
		Name:   clean,
		Purse:  WelcomePurse,
		Joined: runtime.ChainHeight(),
	}
	patrons[addr] = p
	names[key] = addr
	totalPatrons++
	addLog(addr, p.Name+" pushes open the door and takes a stool.")
	chain.Emit("PatronSeated", "addr", addr, "name", clean)
	return "Bramble slides " + comma(WelcomePurse) + " copper across the bar. Welcome, " + clean + "."
}

// ---------------------------------------------------------------- drinks ----

// BuyAle buys one house ale. Merriness makes the next bones roll friendlier.
func BuyAle(cur realm) string {
	p := mustPatron(cur)
	if p.Merriness >= MaxMerriness {
		panic("Three mugs is the house limit. Roll some bones first.")
	}
	if p.Purse < AlePrice {
		panic("Not enough copper for an ale. Work a shift or ask for charity.")
	}
	p.Purse -= AlePrice
	p.Merriness++
	p.Drinks++
	addLog(p.Addr, p.Name+" orders a house ale ("+strconv.Itoa(AlePrice)+" copper).")
	chain.Emit("AleBought", "addr", p.Addr, "merriness", strconv.Itoa(p.Merriness))
	return "Bramble pulls a copper mug of house ale. Merriness " + merrinessBar(p.Merriness) + "."
}

// GiftAle buys a mug for another patron, by name. The gift warms both stools.
func GiftAle(cur realm, toName string) string {
	p := mustPatron(cur)
	clean := sanitizeName(toName)
	targetAddr, ok := names[strings.ToLower(clean)]
	if !ok {
		panic("No patron by that name is sitting in the Mug.")
	}
	if targetAddr == p.Addr {
		panic("You cannot gift yourself. Ask Bramble for a top-up instead.")
	}
	target := patrons[targetAddr]
	if target.Merriness >= MaxMerriness {
		panic(target.Name + " already has three mugs on the table.")
	}
	if p.Purse < GiftPrice {
		panic("Not enough copper to buy that round.")
	}
	p.Purse -= GiftPrice
	p.Gifts++
	target.Merriness++
	addLog(p.Addr, p.Name+" slides a cold mug to "+target.Name+" ("+strconv.Itoa(GiftPrice)+" copper).")
	chain.Emit("AleGifted", "from", p.Addr, "to", targetAddr, "name", target.Name)
	return "You slide a mug to " + target.Name + ". They raise it to you."
}

// ---------------------------------------------------------------- work -----

// WorkShift earns copper by serving tables and scrubbing mugs. One shift per
// ShiftCooldown blocks.
func WorkShift(cur realm) string {
	p := mustPatron(cur)
	h := runtime.ChainHeight()
	if p.LastShift > 0 && h-p.LastShift < ShiftCooldown {
		wait := int64(ShiftCooldown) - (h - p.LastShift)
		panic("The floor is still swept. Come back in " + strconv.FormatInt(wait, 10) + " blocks.")
	}
	p.LastShift = h
	seed := p.Addr + ":shift:" + strconv.FormatInt(h, 10)
	pay := int64(ShiftBase) + int64(hash32(seed)%uint32(ShiftVariance))
	p.Purse += pay
	addLog(p.Addr, p.Name+" works a shift behind the bar (+"+comma(pay)+" copper).")
	chain.Emit("ShiftWorked", "addr", p.Addr, "pay", strconv.FormatInt(pay, 10))
	return "You scrub mugs and serve the snug. Bramble pays you " + comma(pay) + " copper."
}

// ClaimCharity is the tavern's safety net: a patron under CharityFloor copper
// can take a cup from the house.
func ClaimCharity(cur realm) string {
	p := mustPatron(cur)
	if p.Purse >= CharityFloor {
		panic("Charity is for empty purses. You still have " + comma(p.Purse) + " copper.")
	}
	h := runtime.ChainHeight()
	if p.LastCharity > 0 && h-p.LastCharity < CharityCooldown {
		wait := int64(CharityCooldown) - (h - p.LastCharity)
		panic("The charity cup is empty. Come back in " + strconv.FormatInt(wait, 10) + " blocks.")
	}
	p.LastCharity = h
	p.Purse += CharityAmount
	addLog(p.Addr, p.Name+" accepts a charity cup (+"+comma(CharityAmount)+" copper).")
	chain.Emit("CharityTaken", "addr", p.Addr)
	return "Bramble quietly fills a cup with " + comma(CharityAmount) + " copper. No questions asked."
}

// ---------------------------------------------------------------- bones ----

// PlayBones is the house game: your two dice against the house's two dice.
// Higher total wins the wager; equal totals push. A merry patron rerolls their
// lower die once per mug.
func PlayBones(cur realm, wager int64) string {
	p := mustPatron(cur)
	if wager < MinWager || wager > MaxWager {
		panic("Wagers run from " + strconv.Itoa(MinWager) + " to " + strconv.Itoa(MaxWager) + " copper.")
	}
	if p.Purse < wager {
		panic("Your purse is short. You hold " + comma(p.Purse) + " copper.")
	}

	h := runtime.ChainHeight()
	seed := p.Addr + ":bones:" + strconv.FormatInt(h, 10) + ":" + strconv.FormatInt(p.Rounds, 10)

	pd1 := roll(seed + ":p1")
	pd2 := roll(seed + ":p2")
	merry := false
	if p.Merriness > 0 {
		p.Merriness--
		merry = true
		if pd1 <= pd2 {
			if r := roll(seed + ":reroll"); r > pd1 {
				pd1 = r
			}
		} else {
			if r := roll(seed + ":reroll"); r > pd2 {
				pd2 = r
			}
		}
	}

	hd1 := roll(seed + ":h1")
	hd2 := roll(seed + ":h2")
	playerTotal := pd1 + pd2
	houseTotal := hd1 + hd2

	p.Rounds++
	totalRounds++
	p.Purse -= wager

	result := ""
	switch {
	case playerTotal > houseTotal:
		p.Purse += wager * 2
		p.Wins++
		p.Streak++
		p.TotalWon += wager
		if p.Streak > p.BestStreak {
			p.BestStreak = p.Streak
		}
		if wager > p.BestWin {
			p.BestWin = wager
		}
		housePurse -= wager
		if wager > biggestPot {
			biggestPot = wager
			biggestName = p.Name
		}
		result = "You win " + comma(wager) + " copper."
	case playerTotal < houseTotal:
		p.Losses++
		p.Streak = 0
		p.TotalLost += wager
		housePurse += wager
		result = "The house takes " + comma(wager) + " copper."
	default:
		p.Purse += wager
		p.Pushes++
		result = "The bones meet: the wager slides back to you."
	}

	note := ""
	if merry {
		note = " (the ale steadied your hand)"
	}
	summary := "You roll " + strconv.Itoa(pd1) + "+" + strconv.Itoa(pd2) + "=" + strconv.Itoa(playerTotal) +
		", the house rolls " + strconv.Itoa(hd1) + "+" + strconv.Itoa(hd2) + "=" + strconv.Itoa(houseTotal) + ". " + result + note
	addLog(p.Addr, p.Name+" wagers "+comma(wager)+": "+summary)
	chain.Emit("BonesRolled",
		"addr", p.Addr,
		"wager", strconv.FormatInt(wager, 10),
		"player", strconv.Itoa(playerTotal),
		"house", strconv.Itoa(houseTotal),
		"result", result,
	)
	return summary
}

// ---------------------------------------------------------------- helpers --

func mustPatron(cur realm) *Patron {
	addr := cur.Previous().Address().String()
	p, ok := patrons[addr]
	if !ok {
		panic("You have not taken a stool yet. Call EnterTavern first.")
	}
	return p
}

func sanitizeName(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		panic("Every patron needs a name.")
	}
	runes := []rune(s)
	if len(runes) > MaxNameRunes {
		panic("Names are capped at " + strconv.Itoa(MaxNameRunes) + " characters.")
	}
	out := make([]rune, 0, len(runes))
	lastSpace := false
	for _, r := range runes {
		ok := unicode.IsLetter(r) || unicode.IsDigit(r) || r == ' ' || r == '\'' || r == '-'
		if !ok {
			panic("Names may only use letters, digits, spaces, apostrophes and dashes.")
		}
		if r == ' ' {
			if lastSpace {
				continue
			}
			lastSpace = true
		} else {
			lastSpace = false
		}
		out = append(out, r)
	}
	name := strings.TrimSpace(string(out))
	if name == "" {
		panic("Every patron needs a name.")
	}
	return name
}

func addLog(actor, text string) {
	logSeq++
	logEntries = append(logEntries, LogEntry{
		Seq:    logSeq,
		Height: runtime.ChainHeight(),
		Actor:  actor,
		Text:   text,
	})
	if len(logEntries) > MaxLog {
		logEntries = logEntries[len(logEntries)-MaxLog:]
	}
}

func hash32(s string) uint32 {
	h := adler32.New()
	h.Write([]byte(s))
	return h.Sum32()
}

func roll(seed string) int {
	x := uint64(hash32(seed))
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	return int(x%6) + 1
}

func comma(n int64) string {
	neg := n < 0
	if neg {
		n = -n
	}
	s := strconv.FormatInt(n, 10)
	out := make([]byte, 0, len(s)+len(s)/3)
	for i := 0; i < len(s); i++ {
		if i > 0 && (len(s)-i)%3 == 0 {
			out = append(out, ',')
		}
		out = append(out, s[i])
	}
	if neg {
		return "-" + string(out)
	}
	return string(out)
}

func merrinessBar(m int) string {
	if m < 0 {
		m = 0
	}
	if m > MaxMerriness {
		m = MaxMerriness
	}
	return strings.Repeat("🍺", m) + strings.Repeat("·", MaxMerriness-m)
}

func titleOf(p *Patron) string {
	switch {
	case p.Wins >= 25:
		return "Tavern Legend"
	case p.Wins >= 10:
		return "Bone Sharp"
	case p.Wins >= 3:
		return "Mug Regular"
	default:
		return "Fresh Boot"
	}
}

func badgesOf(p *Patron) string {
	out := ""
	if p.Wins >= 1 {
		out += "🥇 First Blood  "
	}
	if p.BestStreak >= 3 {
		out += "🔥 Hot Hand  "
	}
	if p.BestWin >= 200 {
		out += "💰 High Roller  "
	}
	if p.Gifts >= 5 {
		out += "🎁 Good Company  "
	}
	if p.Drinks >= 10 {
		out += "🍺 Regular  "
	}
	if out == "" {
		return "_No badges yet. The night is young._"
	}
	return strings.TrimSpace(out)
}

// byPurse sorts the leaderboard: richest first, then most wins, then name.
type byPurse []*Patron

func (a byPurse) Len() int { return len(a) }
func (a byPurse) Less(i, j int) bool {
	if a[i].Purse != a[j].Purse {
		return a[i].Purse > a[j].Purse
	}
	if a[i].Wins != a[j].Wins {
		return a[i].Wins > a[j].Wins
	}
	return a[i].Name < a[j].Name
}
func (a byPurse) Swap(i, j int) { a[i], a[j] = a[j], a[i] }

func topPatrons(n int) []*Patron {
	list := make([]*Patron, 0, len(patrons))
	for _, p := range patrons {
		list = append(list, p)
	}
	sort.Sort(byPurse(list))
	if len(list) > n {
		list = list[:n]
	}
	return list
}
