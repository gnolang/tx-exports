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
	"time"

	kit "gno.land/p/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michikit/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	admin  address
	feeBps int64 // applied to new hackathons; starts at zero

	hacks  = avl.NewTree() // padded id -> *hack
	cats   = avl.NewTree() // padded id -> *cat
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
	sent := payment(cur)
	f := mustFormat(kind)
	now, _, _ := upcoming(kind, time.Now().Unix())
	if now != starts {
		panic("that edition is closed to new entries, look at the calendar again")
	}
	if f.starts != now {
		openEdition(cur, kind)
	}
	return sell(cur, mustHack(f.last), sent)
}

// BuyCat mints an alien cat, which is the ticket to one hackathon. Send the
// current price plus the judging deposit; anything extra comes back.
func BuyCat(cur realm, hackID int) int {
	sent := payment(cur)
	h := mustHack(hackID)
	if h.kings != nil {
		panic("only kings can enter this one")
	}
	return sell(cur, h, sent)
}

// EnterWithKing is the door to the hackathons of champions. It takes a king
// you own, which you keep, and each king opens it once: lending it to a friend
// doesn't get them in too.
func EnterWithKing(cur realm, hackID, kingID int) int {
	sent := payment(cur)
	h := mustHack(hackID)
	if h.kings == nil {
		panic("this one is open to everybody, buy a cat")
	}
	king := mustOwnCat(cur, kingID)
	if king.crown == 0 {
		panic("this cat never won a hackathon")
	}
	if h.kings.Has(pad(kingID)) {
		panic("this king already entered")
	}
	h.kings.Set(pad(kingID), true)
	king.duels++
	return sell(cur, h, sent)
}

// KingUsed tells whether a king already opened the door of a hackathon of
// champions. Look before buying one to get in.
func KingUsed(hackID, kingID int) bool {
	h := mustHack(hackID)
	return h.kings != nil && h.kings.Has(pad(kingID))
}

func sell(cur realm, h *hack, sent int64) int {
	mustBuilding(h)
	if h.cats.Size() >= maxCats {
		panic("this hackathon is full")
	}
	price := h.priceNow()
	if sent < price+h.deposit {
		panic("send at least " + strconv.FormatInt(price+h.deposit, 10) + denom)
	}

	buyer := cur.Previous().Address()
	if h.owners.Has(buyer.String()) { // nobody votes for themselves with a second cat
		panic("one cat per wallet in each hackathon")
	}
	c := &cat{
		id:      cats.Size(),
		hackID:  h.id,
		seat:    h.cats.Size(),
		paid:    price,
		project: -1,
	}
	c.dna = uniqueLook(newRng(buyer.String() + "|" + strconv.Itoa(c.id)).next())
	cats.Set(pad(c.id), c)
	h.cats.Set(pad(c.seat), c.id)
	h.owners.Set(buyer.String(), true)
	h.pot += price
	must(ledger.Mint(buyer, tokenID(c.id)))

	if extra := sent - price - h.deposit; extra > 0 {
		send(cur, buyer, extra)
	}
	chain.Emit("CatBought", "hack", strconv.Itoa(h.id), "cat", strconv.Itoa(c.id), "owner", buyer.String())
	return c.id
}

// Sponsor adds money to the prize. It is refunded if the hackathon is.
func Sponsor(cur realm, hackID int, name string) int {
	sent := payment(cur)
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
	mustUser(cur)
	c := mustOwnCat(cur, catID)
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

func mustOwnCat(cur realm, id int) *cat {
	c := mustCat(id)
	if ownerOf(id) != cur.Previous().Address() {
		panic("this cat belongs to someone else")
	}
	return c
}

func mustBuilding(h *hack) {
	if h.status != building || time.Now().Unix() >= h.buildEnds {
		panic("this hackathon is closed to new entries")
	}
}

// mustUser makes sure a vote or a project comes straight from a wallet. Other
// realms can hold cats, but not rent out their votes.
func mustUser(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from a wallet")
	}
	noCoins(cur)
}

// noCoins refuses coins sent by mistake: they would stay here forever.
func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this doesn't take coins")
	}
}

// payment returns the ugnot received. IsUserCall is what makes OriginSend
// trustworthy: through a script or another realm the coins might never have
// reached us.
func payment(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("payments must come directly from a wallet")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != denom || coins[0].Amount <= 0 {
		panic("send only " + denom)
	}
	return coins[0].Amount
}

func send(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
}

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
	if !kit.CleanText(s, min, max) {
		panic(what + " must have between " + strconv.Itoa(min) + " and " + strconv.Itoa(max) +
			" plain characters, without spaces at the ends")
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
