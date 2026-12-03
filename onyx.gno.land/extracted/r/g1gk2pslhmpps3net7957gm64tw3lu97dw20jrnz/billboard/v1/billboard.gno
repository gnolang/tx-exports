// Package billboard is the Tavern Billboard: one line of text and a link,
// shown above the tavern for a day, sold by sealed-bid Vickrey auction.
//
// It is the second consumer of gno.land/p/.../sealedauction: the same
// commit-reveal rules that sell NFTs in the auction house sell ad space
// here, with no NFT at all. Only the escrow and the "item" change.
//
// The schedule runs itself: anyone may open the next slot once the
// previous one is settled, and anyone may settle (a keeper bot does both).
//
//	OpenSlot()                  -> slot id, sealed bidding opens
//	Commit(slot, hash)          -send <standard deposit>ugnot
//	Reveal(slot, bid, salt)
//	Settle(slot)                anyone, after reveal
//	SetMessage(slot, text, url) winner only, while their slot is showing
//	Claim(slot)                 every bidder pulls their refund
package billboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/sealedauction/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	Denom       = "ugnot"
	Reserve     = 1_000_000 // 1 GNOT
	MaxBidders  = 50
	MaxTextLen  = 120
	MaxLinkLen  = 200
	CommitFor   = 60 * time.Minute
	RevealFor   = 30 * time.Minute
	DisplayFor  = 24 * time.Hour
	Beneficiary = address("g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz") // the Hushbid project
)

type Slot struct {
	Auction  *sealedauction.Auction
	Opened   time.Time
	Settled  time.Time // zero until settled
	Text     string
	Link     string
	Messaged bool
}

var (
	selfPath string
	slots    avl.Tree // padded id -> *Slot
	count    int
)

func init(cur realm) {
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// OpenSlot starts sealed bidding for the next billboard slot. Anyone can
// call it, but only when no other slot is still in bidding or reveal.
func OpenSlot(cur realm) string {
	if s := latest(); s != nil && !s.Auction.Settled() {
		panic("slot " + s.Auction.ID + " is still running")
	}
	now := time.Now()
	count++
	id := strconv.Itoa(count)
	a, err := sealedauction.New(id, Beneficiary, Reserve, now.Add(CommitFor), now.Add(CommitFor+RevealFor), true, MaxBidders)
	checkErr(err)
	a.StandardDeposits = true
	slots.Set(key(id), &Slot{Auction: a, Opened: now})
	chain.Emit("SlotOpened", "slot", id)
	return id
}

// Commit places a sealed bid; attach a standard deposit with -send.
func Commit(cur realm, slot string, hash string) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can commit")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("send the deposit in " + Denom + " only")
	}
	checkErr(mustSlot(slot).Auction.Commit(time.Now(), cur.Previous().Address(), hash, sent[0].Amount))
}

func Reveal(cur realm, slot string, bid int64, salt string) {
	checkErr(mustSlot(slot).Auction.Reveal(time.Now(), cur.Previous().Address(), bid, salt))
}

// Settle closes a slot. The winner's 24 hours start now.
func Settle(cur realm, slot string) {
	s := mustSlot(slot)
	r, err := s.Auction.Settle(time.Now())
	checkErr(err)
	s.Settled = time.Now()
	pay(cur, Beneficiary, r.SellerProceeds)
	chain.Emit("SlotSettled", "slot", slot, "winner", r.Winner.String(), "price", strconv.FormatInt(r.Price, 10))
}

// SetMessage lets the winner write (or fix) their line while it shows.
// text is plain text; link must be an https URL.
func SetMessage(cur realm, slot string, text, link string) {
	s := mustSlot(slot)
	r := s.Auction.Result()
	if !s.Auction.Settled() || !r.HasWinner || cur.Previous().Address() != r.Winner {
		panic("only the winner of a settled slot can set its message")
	}
	if time.Now().After(s.Settled.Add(DisplayFor)) {
		panic("this slot is no longer showing")
	}
	s.Text = cleanText(text)
	s.Link = cleanLink(link)
	s.Messaged = true
}

func Claim(cur realm, slot string) {
	bidder := cur.Previous().Address()
	amount, err := mustSlot(slot).Auction.Claim(bidder)
	checkErr(err)
	pay(cur, bidder, amount)
}

// HashFor helps scripts and tests. Do not query a public node with a
// real bid: the web Bidding Desk hashes locally.
func HashFor(slot string, bid int64, salt string, bidder address) string {
	return sealedauction.CommitHash(slot, bid, salt, bidder)
}

// Current returns the message on display, if any.
func Current() (text, link string, winner address, until time.Time, ok bool) {
	now := time.Now()
	found := false
	slots.ReverseIterate("", "", func(_ string, v any) bool {
		s := v.(*Slot)
		if s.Messaged && now.Before(s.Settled.Add(DisplayFor)) {
			text, link, winner, until, found = s.Text, s.Link, s.Auction.Result().Winner, s.Settled.Add(DisplayFor), true
			return true
		}
		return false
	})
	return text, link, winner, until, found
}

// Render routes: "" board, "api/state" JSON for clients and the keeper.
func Render(path string) string {
	if path == "api/state" {
		return stateJSON()
	}
	var sb strings.Builder
	sb.WriteString("# 📜 The Tavern Billboard\n\n")
	if text, link, winner, until, ok := Current(); ok {
		sb.WriteString("> [!NOTE] Now showing\n> **" + escapeMD(text) + "**")
		if link != "" {
			sb.WriteString(" · [" + escapeMD(shortLink(link)) + "](" + link + ")")
		}
		sb.WriteString(ufmt.Sprintf("\n>\n> _paid by %s · until %s UTC_\n\n", short(winner), until.UTC().Format("Jan 2 15:04")))
	} else {
		sb.WriteString("_The board is empty. Win a slot and your line goes here for 24 hours._\n\n")
	}
	sb.WriteString("One line, one link, 24 hours, sold by sealed-bid Vickrey auction: the winner pays the second-highest bid. ")
	sb.WriteString("Built on the same `sealedauction` package as the [Hushbid auction house](https://hoangthongnguyen06.github.io/hushbid/).\n\n")

	s := latest()
	if s == nil {
		sb.WriteString(`<gno-button href="` + selfPath + `$help&func=OpenSlot" label="Open the first slot" />` + "\n")
		return sb.String()
	}
	a := s.Auction
	now := time.Now()
	sb.WriteString(ufmt.Sprintf("## Slot #%s · %s\n\n", a.ID, a.Phase(now).String()))
	switch a.Phase(now) {
	case sealedauction.PhaseCommit:
		sb.WriteString(ufmt.Sprintf("Sealed bidding closes %s UTC. Reserve 1 GNOT, standard deposits.\n\n", a.CommitEnd.UTC().Format("15:04")))
		sb.WriteString(`<gno-button href="https://hoangthongnguyen06.github.io/hushbid/?billboard=1" label="Bid on the Bidding Desk" />` + "\n\n")
	case sealedauction.PhaseReveal:
		sb.WriteString(ufmt.Sprintf("Reveal closes %s UTC.\n\n", a.RevealEnd.UTC().Format("15:04")))
	case sealedauction.PhaseSettleable:
		sb.WriteString(`<gno-button href="` + selfPath + `$help&func=Settle&slot=` + a.ID + `" label="Settle" />` + "\n\n")
	case sealedauction.PhaseSettled:
		if r := a.Result(); r.HasWinner {
			sb.WriteString(ufmt.Sprintf("Won by %s for %s.\n\n", short(r.Winner), gnot(r.Price)))
		} else {
			sb.WriteString("No bids reached the reserve.\n\n")
		}
		sb.WriteString(`<gno-button href="` + selfPath + `$help&func=OpenSlot" label="Open the next slot" />` + "\n\n")
	}
	sb.WriteString(ufmt.Sprintf("%d sealed bid(s) so far.\n", a.BidCount()))
	return sb.String()
}

func stateJSON() string {
	now := time.Now()
	var sb strings.Builder
	sb.WriteString(`{"now":` + strconv.FormatInt(now.Unix(), 10))
	if text, link, winner, until, ok := Current(); ok {
		sb.WriteString(`,"showing":{"text":` + strconv.Quote(text) + `,"link":` + strconv.Quote(link))
		sb.WriteString(`,"winner":` + strconv.Quote(winner.String()) + `,"until":` + strconv.FormatInt(until.Unix(), 10) + `}`)
	}
	if s := latest(); s != nil {
		a := s.Auction
		ph := a.Phase(now)
		sb.WriteString(`,"slot":{"id":` + strconv.Quote(a.ID) + `,"phase":` + strconv.Quote(phaseKey(ph)))
		sb.WriteString(`,"reserve":` + strconv.FormatInt(a.Reserve, 10) + `,"standard":true,"vickrey":true`)
		sb.WriteString(`,"commitEnd":` + strconv.FormatInt(a.CommitEnd.Unix(), 10) + `,"revealEnd":` + strconv.FormatInt(a.RevealEnd.Unix(), 10))
		sb.WriteString(`,"bids":` + strconv.Itoa(a.BidCount()))
		if r := a.Result(); ph == sealedauction.PhaseSettled && r.HasWinner {
			sb.WriteString(`,"winner":` + strconv.Quote(r.Winner.String()) + `,"price":` + strconv.FormatInt(r.Price, 10) + `,"messaged":` + strconv.FormatBool(s.Messaged))
		}
		sb.WriteString(`}`)
	}
	sb.WriteString(`}`)
	return sb.String()
}

func phaseKey(p sealedauction.Phase) string {
	switch p {
	case sealedauction.PhaseCommit:
		return "commit"
	case sealedauction.PhaseReveal:
		return "reveal"
	case sealedauction.PhaseSettleable:
		return "settle"
	case sealedauction.PhaseSettled:
		return "settled"
	}
	return "cancelled"
}

func latest() *Slot {
	if count == 0 {
		return nil
	}
	return mustSlot(strconv.Itoa(count))
}

func GetSlot(id string) *Slot {
	v := slots.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Slot)
}

func mustSlot(id string) *Slot {
	s := GetSlot(id)
	if s == nil {
		panic("unknown slot " + id)
	}
	return s
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

// cleanText keeps one line of printable text.
func cleanText(s string) string {
	var b strings.Builder
	for _, r := range strings.TrimSpace(s) {
		if r < 0x20 || r == 0x7f {
			continue
		}
		b.WriteRune(r)
	}
	out := b.String()
	if out == "" {
		panic("message is empty")
	}
	if len(out) > MaxTextLen {
		panic(ufmt.Sprintf("message is longer than %d bytes", MaxTextLen))
	}
	return out
}

// cleanLink accepts "" or a plain https URL.
func cleanLink(s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	if !strings.HasPrefix(s, "https://") || len(s) > MaxLinkLen {
		panic("link must be an https:// URL up to 200 bytes")
	}
	for _, r := range s {
		if r <= 0x20 || r == 0x7f || strings.ContainsRune(`<>"'()[]{}\|^`+"`", r) {
			panic("link contains a character that is not allowed")
		}
	}
	return s
}

// escapeMD neutralises markdown so a message renders as plain text.
func escapeMD(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", r) {
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

func shortLink(l string) string {
	l = strings.TrimPrefix(l, "https://")
	if len(l) > 40 {
		l = l[:39] + "…"
	}
	return l
}

func short(a address) string {
	s := a.String()
	if len(s) < 13 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func gnot(u int64) string {
	whole := strconv.FormatInt(u/1_000_000, 10)
	frac := u % 1_000_000
	if frac == 0 {
		return whole + " GNOT"
	}
	return whole + "." + strings.TrimRight(strconv.FormatInt(frac+1_000_000, 10)[1:], "0") + " GNOT"
}

func key(id string) string {
	for len(id) < 8 {
		id = "0" + id
	}
	return id
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
