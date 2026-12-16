// Package michihack runs hackathons that fund and judge themselves.
//
// Buying an alien cat is the entry ticket. Ticket money becomes the prize,
// every cat judges a few projects per round, and the contract pays out.
package michihack

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	kit "gno.land/p/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michikit/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	admin  address
	feeBps int64 // the house share, copied into each new hackathon; it starts at zero

	hacks  = avl.NewTree() // padded id -> *hack
	cats   = avl.NewTree() // padded id -> *cat
	owned  = avl.NewTree() // "owner/hack/cat", padded: the cats of a wallet, hackathon by hackathon
	ledger *grc721.PrivateLedger
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	admin = unsafe.OriginCaller()
	_, ledger = grc721.NewToken("Michi Hack", "MICHI", seqid.ID(1), cur)
}

// Enter buys a cat for the edition of a format that is taking entries now,
// opening it if this is the first one. starts is the edition the buyer saw in
// GetCalendar, so nobody pays for tomorrow's because today's just closed.
func Enter(cur realm, kind int, starts int64) int {
	buyer, sent := cur.Previous().Address(), payment(cur.Previous().IsUserCall())
	f := mustFormat(kind)
	now, _, _ := upcoming(kind, time.Now().Unix())
	if now != starts {
		panic("that edition is closed to new entries, look at the calendar again")
	}
	if f.starts != now {
		openEdition(kind, buyer)
	}
	id, extra := sell(mustHack(f.last), buyer, sent)
	if extra > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), buyer, coins(extra))
	}
	return id
}

// BuyCat mints an alien cat, which is the ticket to one hackathon. Send the
// current price plus the judging deposit; anything extra comes back.
func BuyCat(cur realm, hackID int) int {
	buyer, sent := cur.Previous().Address(), payment(cur.Previous().IsUserCall())
	h := mustHack(hackID)
	if h.kings != nil {
		panic("only kings can enter this one")
	}
	id, extra := sell(h, buyer, sent)
	if extra > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), buyer, coins(extra))
	}
	return id
}

// EnterWithKing is the door to the hackathons of champions. It takes a king
// you own, which you keep, and each king opens it once: lending it to a friend
// doesn't get them in too.
func EnterWithKing(cur realm, hackID, kingID int) int {
	buyer, sent := cur.Previous().Address(), payment(cur.Previous().IsUserCall())
	h := mustHack(hackID)
	if h.kings == nil {
		panic("this one is open to everybody, buy a cat")
	}
	king := mustOwnCat(buyer, kingID)
	if king.crown == 0 {
		panic("this cat never won a hackathon")
	}
	if h.kings.Has(pad(kingID)) {
		panic("this king already entered")
	}
	h.kings.Set(pad(kingID), true)
	king.duels++
	id, extra := sell(h, buyer, sent)
	if extra > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), buyer, coins(extra))
	}
	return id
}

// KingUsed tells whether a king already opened the door of a hackathon of
// champions. Look before buying one to get in.
func KingUsed(hackID, kingID int) bool {
	h := mustHack(hackID)
	return h.kings != nil && h.kings.Has(pad(kingID))
}

// sell mints the buyer's cat and returns its id and the change to hand back.
func sell(h *hack, buyer address, sent int64) (int, int64) {
	mustBuilding(h)
	// The last hour of a calendar edition belongs to the next one, as upcoming
	// says: nobody pays for minutes, and the count that sets the next price is final.
	if h.kind != special && time.Now().Unix() > h.buildEnds-lastCall {
		panic("this edition is closed to new entries, look at the calendar again")
	}
	if h.cats.Size() >= maxCats {
		panic("this hackathon is full")
	}
	price := h.priceNow()
	if sent < price+h.deposit {
		panic("send at least " + strconv.FormatInt(price+h.deposit, 10) + denom)
	}

	if hasCatIn(buyer, h.id) { // nobody votes for themselves with a second cat
		panic("one cat per wallet in each hackathon")
	}
	c := &cat{
		id:      cats.Size(),
		hackID:  h.id,
		seat:    h.cats.Size(),
		paid:    price,
		project: -1,
	}
	// A look nobody has, under the sky of the planet where it was born.
	c.dna = uniqueLook(newRng(buyer.String()+"|"+strconv.Itoa(c.id)).next()) + kit.Looks*skyOf(h.kind)
	cats.Set(pad(c.id), c)
	h.cats.Set(pad(c.seat), c.id)
	h.pot += price
	must(ledger.Mint(buyer, tokenID(c.id)))
	owned.Set(ownedKey(buyer, c), true)

	chain.Emit("CatBought", "hack", strconv.Itoa(h.id), "cat", strconv.Itoa(c.id), "owner", buyer.String())
	return c.id, sent - price - h.deposit
}

// Sponsor adds money to the prize. It is refunded if the hackathon is.
func Sponsor(cur realm, hackID int, name string) int {
	sent := payment(cur.Previous().IsUserCall())
	h := mustHack(hackID)
	mustBuilding(h)
	mustText("name", name, 2, 40)
	if sent < 1_000_000 {
		panic("the minimum contribution is 1 GNOT")
	}
	id := h.sponsors.Size()
	h.sponsors.Set(pad(id), &sponsor{name: name, from: cur.Previous().Address(), amount: sent})
	h.pot += sent
	chain.Emit("Sponsored", "hack", strconv.Itoa(h.id), "amount", strconv.FormatInt(sent, 10))
	return id
}

// Submit enters a project with a cat, or edits the one already entered. The
// project is a YouTube video, given by its id, and may add a GitHub repository
// as "owner/name". No other link is accepted, so nothing here can lead a judge
// to a malicious site.
// From then on the cat can't be transferred until the hackathon ends.
func Submit(cur realm, catID int, title, about, video, code string) int {
	mustUser(cur.Previous().IsUserCall())
	c := mustOwnCat(cur.Previous().Address(), catID)
	h := mustHack(c.hackID)
	mustBuilding(h)
	mustText("title", title, 3, 60)
	mustText("about", about, 20, 600)
	if !kit.IsVideo(video) {
		panic("video must be the 11 characters that identify a YouTube video")
	}
	if code != "" && !kit.IsRepo(code) {
		panic("code must be a GitHub repository, written as owner/name")
	}

	var p *project
	if c.project >= 0 {
		p = h.project(c.project)
	} else {
		if h.projects.Size() >= maxProjects {
			panic("this hackathon has no room for more projects")
		}
		p = &project{id: h.projects.Size(), catID: c.id}
		c.project = p.id
		h.projects.Set(pad(p.id), p)
	}
	if p.video != video {
		if h.videos.Has(video) {
			panic("this video is already in this hackathon")
		}
		if p.video != "" {
			h.videos.Remove(p.video)
		}
		h.videos.Set(video, true)
	}
	p.title, p.about, p.video, p.code = title, about, video, code
	h.sent++
	p.order = h.sent // a tie nobody could break goes to the final version that came in first
	chain.Emit("Submitted", "hack", strconv.Itoa(h.id), "project", strconv.Itoa(p.id))
	return p.id
}

// --- helpers ---

func (h *hack) priceNow() int64 { return h.price + h.step*int64(h.cats.Size()) }

func (h *hack) project(id int) *project {
	v := h.projects.Get(pad(id))
	if v == nil {
		panic("project not found")
	}
	return v.(*project)
}

func mustHack(id int) *hack {
	v := hacks.Get(pad(id))
	if v == nil {
		panic("hackathon not found")
	}
	return v.(*hack)
}

func mustCat(id int) *cat {
	v := cats.Get(pad(id))
	if v == nil {
		panic("cat not found")
	}
	return v.(*cat)
}

func mustOwnCat(who address, id int) *cat {
	c := mustCat(id)
	if ownerOf(id) != who {
		panic("this cat belongs to someone else")
	}
	return c
}

func mustBuilding(h *hack) {
	if h.status != building || time.Now().Unix() >= h.buildEnds {
		panic("this hackathon is closed to new entries")
	}
}

// The helpers below take user, which every exported function reads from its
// caller: cur.Previous().IsUserCall(), true when a wallet called it directly.

// mustUser makes sure a vote or a project comes straight from a wallet. Other
// realms can hold cats, but not rent out their votes.
func mustUser(user bool) {
	if !user {
		panic("call this directly from a wallet")
	}
	noCoins(user)
}

// noCoins refuses coins sent by mistake: they would stay here forever.
func noCoins(user bool) {
	if user && len(unsafe.OriginSend()) > 0 {
		panic("this doesn't take coins")
	}
}

// payment returns the ugnot received. A direct call is what makes OriginSend
// trustworthy: through a script or another realm the coins might never have
// reached us.
func payment(user bool) int64 {
	if !user {
		panic("payments must come directly from a wallet")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != denom || coins[0].Amount <= 0 {
		panic("send only " + denom)
	}
	return coins[0].Amount
}

func coins(amount int64) chain.Coins { return chain.Coins{chain.NewCoin(denom, amount)} }

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func mustRange(what string, v, min, max int64) {
	if v < min || v > max {
		panic(what + " must be between " + strconv.FormatInt(min, 10) + " and " + strconv.FormatInt(max, 10))
	}
}

func mustText(what, s string, min, max int) {
	if !kit.CleanText(s, min, max) || hasUnseen(s) {
		panic(what + " must have between " + strconv.Itoa(min) + " and " + strconv.Itoa(max) +
			" plain characters, without spaces at the ends")
	}
}

// hasUnseen finds characters that take no room on the screen, with which one
// title could pass for another.
func hasUnseen(s string) bool {
	for _, r := range s {
		if r == 0xad || r == 0x61c || (r >= 0x200b && r <= 0x200f) || r == 0x2028 || r == 0x2029 ||
			(r >= 0x2060 && r <= 0x2064) || r == 0xfeff {
			return true
		}
	}
	return false
}

// mustAddr refuses what the chain would read as an address but compares as
// another one: the same letters in capitals. A cat or the house handed to such
// an address could never be used again.
func mustAddr(a address) {
	if !a.IsValid() || strings.ToLower(a.String()) != a.String() {
		panic("invalid address")
	}
}

func newTree() *avl.Tree { return avl.NewTree() }

func pad(n int) string {
	s := strconv.Itoa(n)
	if len(s) >= 7 {
		return s
	}
	return "0000000"[len(s):] + s
}
