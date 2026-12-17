// Package perks lets anyone reward high-level Wanderhat gnomes.
//
// A perk has a minimum gnome level. Its owner can attach GNOT, so every
// gnome at that level or above can claim a fixed amount once, and can add a
// link (a Discord, a site, a discount page) that the perk opens. Levels come
// straight from the Hearth's LevelOf, which counts stamps that checker realms
// gave for real use of other Gno.land apps, so a level cannot be faked.
//
// Other apps do not need this realm to gate on level: they can call
// wanderhat.LevelOf(addr) themselves. Eligible() here is the same check, for
// sites and bots that read the chain over RPC.
package perks

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const (
	maxLevel      = 3
	maxTitle      = 80
	maxLink       = 200
	maxClaimsPerk = 1000
	maxOpenPerOwn = 5
	minPerGnome   = 10_000 // 0.01 GNOT
	webApp        = "https://wanderhat.vercel.app"
)

type perk struct {
	ID       int
	Owner    string
	Title    string
	Link     string
	MinLevel int
	PerGnome int64 // ugnot per claim; 0 = access-only perk
	Pool     int64 // ugnot left to pay out
	Claims   int
	Closed   bool
}

var (
	perks    = avl.NewTree() // id -> *perk
	claimed  = avl.NewTree() // id/addr -> true
	openBy   = avl.NewTree() // owner -> open perk count
	nextID   = 1
	paidOut  int64

	levelOf func(string) int // test stand-in for the Hearth; nil on chain
)

func level(a string) int {
	if levelOf != nil {
		return levelOf(a)
	}
	return hearth.LevelOf(a)
}

func get(id int) *perk {
	v := perks.Get(strconv.Itoa(id))
	if v == nil {
		return nil
	}
	return v.(*perk)
}

func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount < 0 {
		panic("attach GNOT (ugnot) only")
	}
	return sent[0].Amount
}

func clean(s string, max int, what string) string {
	s = strings.TrimSpace(s)
	if len(s) > max {
		panic(what + " is too long")
	}
	if strings.ContainsAny(s, "\n\r|[]()<>`") {
		panic(what + " has characters that are not allowed")
	}
	return s
}

// CreatePerk opens a perk for gnomes at minLevel or above. Attach GNOT to
// pay each claimer perGnome ugnot while the pool lasts; with perGnome 0 the
// perk is access only (its link, and Eligible for sites and bots).
func CreatePerk(cur realm, title, link string, minLevel int, perGnome int64) int {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("create from your own wallet")
	}
	who := prev.Address().String()
	title = clean(title, maxTitle, "title")
	link = clean(link, maxLink, "link")
	if title == "" {
		panic("give the perk a title")
	}
	if link != "" && !strings.HasPrefix(link, "https://") {
		panic("the link must start with https://")
	}
	if minLevel < 1 || minLevel > maxLevel {
		panic("minimum level must be 1 to 3")
	}
	amt := sentUgnot()
	if perGnome < 0 || (perGnome > 0 && perGnome < minPerGnome) {
		panic("reward per gnome must be 0 (access only) or at least 0.01 GNOT")
	}
	if perGnome > 0 && amt < perGnome {
		panic("attach at least one reward's worth of GNOT")
	}
	if perGnome == 0 && amt > 0 {
		panic("an access-only perk takes no GNOT")
	}
	n := 0
	if v := openBy.Get(who); v != nil {
		n = v.(int)
	}
	if n >= maxOpenPerOwn {
		panic("you already have 5 open perks: close one first")
	}
	p := &perk{ID: nextID, Owner: who, Title: title, Link: link, MinLevel: minLevel, PerGnome: perGnome, Pool: amt}
	perks.Set(strconv.Itoa(p.ID), p)
	openBy.Set(who, n+1)
	nextID++
	chain.Emit("PerkCreated", "id", strconv.Itoa(p.ID), "minLevel", strconv.Itoa(minLevel), "pool", itoa64(amt))
	return p.ID
}

// FundPerk adds the attached GNOT to a perk's pool. Anyone can top it up.
func FundPerk(cur realm, id int) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("fund from your own wallet")
	}
	p := get(id)
	if p == nil || p.Closed {
		panic("no open perk with that number")
	}
	if p.PerGnome == 0 {
		panic("this perk is access only")
	}
	amt := sentUgnot()
	if amt <= 0 {
		panic("attach GNOT to fund the perk")
	}
	p.Pool += amt
	chain.Emit("PerkFunded", "id", strconv.Itoa(id), "amount", itoa64(amt))
}

// ClaimPerk takes a perk's reward (if it has one) for the caller's gnome.
// Each gnome claims each perk once; the perk's owner cannot claim their own.
func ClaimPerk(cur realm, id int) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("claim from your own wallet")
	}
	who := prev.Address().String()
	p := get(id)
	if p == nil || p.Closed {
		panic("no open perk with that number")
	}
	if who == p.Owner {
		panic("you made this perk, so you cannot claim it")
	}
	if l := level(who); l < p.MinLevel {
		panic("your gnome is level " + strconv.Itoa(l) + "; this perk needs level " + strconv.Itoa(p.MinLevel))
	}
	key := strconv.Itoa(id) + "/" + who
	if claimed.Has(key) {
		panic("you already claimed this perk")
	}
	if p.Claims >= maxClaimsPerk {
		panic("this perk is full")
	}
	if p.PerGnome > 0 && p.Pool < p.PerGnome {
		panic("this perk's GNOT has run out")
	}
	// Effects before the payment.
	claimed.Set(key, true)
	p.Claims++
	if p.PerGnome > 0 {
		p.Pool -= p.PerGnome
		paidOut += p.PerGnome
		banker.NewBanker(banker.BankerTypeRealmSend, cur).
			SendCoins(cur.Address(), prev.Address(), chain.Coins{chain.NewCoin("ugnot", p.PerGnome)})
	}
	chain.Emit("PerkClaimed", "id", strconv.Itoa(id), "user", who, "amount", itoa64(p.PerGnome))
}

// ClosePerk ends a perk and returns what is left in its pool to its owner.
func ClosePerk(cur realm, id int) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("close from your own wallet")
	}
	p := get(id)
	if p == nil || p.Closed || p.Owner != prev.Address().String() {
		panic("only the perk's owner can close it")
	}
	left := p.Pool
	p.Pool = 0
	p.Closed = true
	if v := openBy.Get(p.Owner); v != nil && v.(int) > 0 {
		openBy.Set(p.Owner, v.(int)-1)
	}
	if left > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).
			SendCoins(cur.Address(), prev.Address(), chain.Coins{chain.NewCoin("ugnot", left)})
	}
	chain.Emit("PerkClosed", "id", strconv.Itoa(id), "returned", itoa64(left))
}

// Eligible says whether addr's gnome is at minLevel or above.
func Eligible(addr string, minLevel int) bool { return level(addr) >= minLevel }

// CanClaim says whether addr can claim perk id right now.
func CanClaim(addr string, id int) bool {
	p := get(id)
	return p != nil && !p.Closed && addr != p.Owner && level(addr) >= p.MinLevel &&
		!claimed.Has(strconv.Itoa(id)+"/"+addr) && p.Claims < maxClaimsPerk &&
		(p.PerGnome == 0 || p.Pool >= p.PerGnome)
}

// HasClaimed says whether addr has claimed perk id.
func HasClaimed(addr string, id int) bool { return claimed.Has(strconv.Itoa(id) + "/" + addr) }

func perkJSON(p *perk) string {
	return `{"id":` + strconv.Itoa(p.ID) + `,"owner":` + strconv.Quote(p.Owner) + `,"title":` + strconv.Quote(p.Title) +
		`,"link":` + strconv.Quote(p.Link) + `,"minLevel":` + strconv.Itoa(p.MinLevel) + `,"perGnome":` + itoa64(p.PerGnome) +
		`,"pool":` + itoa64(p.Pool) + `,"claims":` + strconv.Itoa(p.Claims) + `,"closed":` + strconv.FormatBool(p.Closed) + `}`
}

// PerkJSON returns one perk, or "null".
func PerkJSON(id int) string {
	p := get(id)
	if p == nil {
		return "null"
	}
	return perkJSON(p)
}

// PerksJSON returns every perk, newest first (at most 100).
func PerksJSON() string {
	var parts []string
	for i := nextID - 1; i >= 1 && len(parts) < 100; i-- {
		if p := get(i); p != nil {
			parts = append(parts, perkJSON(p))
		}
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }

func gnot(u int64) string {
	s := strconv.FormatInt(u/1_000_000, 10)
	if r := u % 1_000_000; r != 0 {
		f := strings.TrimRight(strconv.FormatInt(1_000_000+r, 10)[1:], "0")
		s += "." + f
	}
	return s + " GNOT"
}

// Render lists the perks for gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Wanderhat gnome perks\n\n")
	b.WriteString("Rewards for high-level [Wanderhat](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1) gnomes. ")
	b.WriteString("A gnome's level comes from stamps earned by really using other Gno.land apps, so it cannot be faked. ")
	b.WriteString("Anyone can make a perk and put GNOT in it. [Claim on the website](" + webApp + "/perks)\n\n")
	b.WriteString("**" + strconv.Itoa(nextID-1) + "** perks · **" + gnot(paidOut) + "** paid to gnomes\n\n")
	if nextID > 1 {
		b.WriteString("| # | Perk | Level | Reward | Left | Claimed |\n|---|---|---|---|---|---|\n")
		for i := nextID - 1; i >= 1 && i > nextID-31; i-- {
			p := get(i)
			reward := "access"
			if p.PerGnome > 0 {
				reward = gnot(p.PerGnome)
			}
			left := gnot(p.Pool)
			if p.Closed {
				left = "closed"
			}
			b.WriteString("| " + strconv.Itoa(p.ID) + " | " + p.Title + " | " + strconv.Itoa(p.MinLevel) + "+ | " + reward + " | " + left + " | " + strconv.Itoa(p.Claims) + " |\n")
		}
	}
	return b.String()
}
