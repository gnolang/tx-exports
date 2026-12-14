// Package prizebox is a small raffle whose prize is a Sealbox. It shows
// another realm using r/tavern/sealbox through the plain GRC721 calls.
//
//  1. The host approves this realm for their box:
//     sealbox.Approve(<prizebox Address()>, "<box id>")
//  2. The host calls Start(boxID, entryBlocks); the realm pulls the box in.
//  3. Players call Enter(raffleID) until entry closes.
//  4. After entry closes, anyone calls Draw(raffleID): the box goes to the
//     winner unopened, or back to the host if nobody entered.
//
// Fairness: the winner is derived only from the raffle and its final list of
// entrants, fixed when entry closes, so the host cannot pick a favourable
// block and nobody can stall the draw. The last entrants can still predict
// the result before deciding to enter, so this suits demos and small
// giveaways, not large prizes.
package prizebox

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox"
)

const (
	maxEntrants    = 500
	minEntryBlocks = 10
	maxEntryBlocks = 120960 // about a week at 5 s per block
	rafflesShown   = 50
)

type raffle struct {
	id       int
	host     address
	boxID    uint64
	closeAt  int64 // entry is open while height < closeAt
	entrants []address
	entered  avl.Tree // address -> true
	winner   address
	ended    bool
}

var raffles avl.Tree // padded id -> *raffle

// Address returns this realm's address, to approve before Start.
func Address() address { return chain.PackageAddress("gno.land/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/prizebox") }

// Start pulls box boxID from the caller into this realm and opens a raffle
// that takes entries for entryBlocks blocks. The caller must own the box
// and have approved this realm for it.
func Start(cur realm, boxID uint64, entryBlocks int64) int {
	if entryBlocks < minEntryBlocks || entryBlocks > maxEntryBlocks {
		panic("entryBlocks must be between 10 and 120960")
	}
	host := cur.Previous().Address()
	if sealbox.OwnerOf(tok(boxID)) != host {
		panic("you do not own this box")
	}
	sealbox.TransferFrom(cross(cur), host, cur.Address(), tok(boxID))
	r := &raffle{
		id:      raffles.Size() + 1,
		host:    host,
		boxID:   boxID,
		closeAt: runtime.ChainHeight() + entryBlocks,
	}
	raffles.Set(key(r.id), r)
	return r.id
}

// Enter adds the caller to a raffle, once, while entry is open.
func Enter(cur realm, id int) {
	if !cur.Previous().IsUser() {
		panic("only users can enter")
	}
	who := cur.Previous().Address()
	r := mustActive(id)
	if runtime.ChainHeight() >= r.closeAt {
		panic("entry has closed")
	}
	if who == r.host {
		panic("the host cannot enter")
	}
	if r.entered.Has(who.String()) {
		panic("already entered")
	}
	if len(r.entrants) >= maxEntrants {
		panic("raffle is full")
	}
	r.entered.Set(who.String(), true)
	r.entrants = append(r.entrants, who)
}

// Draw settles a raffle after entry closes. Anyone can call it. The box goes
// to the winner, or back to the host if nobody entered.
func Draw(cur realm, id int) address {
	r := mustActive(id)
	if runtime.ChainHeight() < r.closeAt {
		panic("entry is still open")
	}
	r.ended = true
	to := r.host
	if len(r.entrants) > 0 {
		r.winner = r.entrants[pick(r)]
		to = r.winner
	}
	sealbox.TransferFrom(cross(cur), cur.Address(), to, tok(r.boxID))
	return r.winner
}

// Cancel returns the box to the host while nobody has entered. Host only.
func Cancel(cur realm, id int) {
	r := mustActive(id)
	if cur.Previous().Address() != r.host {
		panic("only the host can cancel")
	}
	if len(r.entrants) > 0 {
		panic("cannot cancel after someone has entered")
	}
	r.ended = true
	sealbox.TransferFrom(cross(cur), cur.Address(), r.host, tok(r.boxID))
}

// Winner returns the winner of a drawn raffle.
func Winner(id int) (address, bool) {
	r := get(id)
	if r == nil || r.winner == "" {
		return "", false
	}
	return r.winner, true
}

// pick hashes the raffle and its closed entrant list into an index.
func pick(r *raffle) int {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("%d/%d/%d", r.id, r.boxID, r.closeAt))
	for _, a := range r.entrants {
		b.WriteString("/" + a.String())
	}
	sum := sha256.Sum256([]byte(b.String()))
	n := uint64(0)
	for _, x := range sum[:8] {
		n = n<<8 | uint64(x)
	}
	return int(n % uint64(len(r.entrants)))
}

func get(id int) *raffle {
	v := raffles.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*raffle)
}

func mustActive(id int) *raffle {
	r := get(id)
	if r == nil {
		panic("raffle not found")
	}
	if r.ended {
		panic("raffle has ended")
	}
	return r
}

func tok(boxID uint64) grc721.TokenID { return grc721.TokenID(strconv.FormatUint(boxID, 10)) }

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Prize box raffle\n\n")
	b.WriteString("Each prize is an unopened [Sealbox](/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox). The winner gets the box and opens it themselves.\n\n")
	b.WriteString(ufmt.Sprintf("To host one, approve `%s` for your box, then [start a raffle](/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/prizebox$help&func=Start&boxID=&entryBlocks=720).\n\n", Address()))
	if raffles.Size() == 0 {
		b.WriteString("No raffles yet.\n")
		return b.String()
	}
	height := runtime.ChainHeight()
	b.WriteString("| # | Prize | Inside | Players | Status |\n| ---: | --- | ---: | ---: | --- |\n")
	raffles.ReverseIterateByOffset(0, rafflesShown, func(_ string, v any) bool {
		r := v.(*raffle)
		inside := "opened"
		if amt, ok := sealbox.Contents(r.boxID); ok {
			inside = gnot(amt)
		}
		var status string
		switch {
		case r.winner != "":
			status = ufmt.Sprintf("won by [%s](/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox:owner/%s)", short(r.winner), r.winner)
		case r.ended:
			status = "returned to host"
		case height < r.closeAt:
			status = ufmt.Sprintf("[enter](/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/prizebox$help&func=Enter&id=%d) until block %d", r.id, r.closeAt)
		default:
			status = ufmt.Sprintf("[draw now](/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/prizebox$help&func=Draw&id=%d)", r.id)
		}
		b.WriteString(ufmt.Sprintf("| %d | [box #%d](/r/g1xeju3wvf85zn2zwws7u829dtc7ztl2529q4yd5/sealbox:box/%d) | %s | %d | %s |\n",
			r.id, r.boxID, r.boxID, inside, len(r.entrants), status))
		return false
	})
	return b.String()
}

// gnot formats ugnot as GNOT, for example 2500000 -> "2.5 GNOT".
func gnot(u int64) string {
	whole := strconv.FormatInt(u/1000000, 10)
	frac := u % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}
