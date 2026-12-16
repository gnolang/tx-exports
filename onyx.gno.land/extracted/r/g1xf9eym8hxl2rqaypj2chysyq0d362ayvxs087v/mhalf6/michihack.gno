// Package michihack runs hackathons that fund and judge themselves.
//
// Buying an alien cat is the entry ticket. Ticket money becomes the prize,
// every cat judges a few projects per round, and the contract pays out.
package mhalf6

import (
	"chain"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	admin  address
	feeBps int64 = maxFeeBps // the house share, copied into each new hackathon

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
func Enter(cur realm, kind int, starts int64) int { panic("stub") }

// BuyCat mints an alien cat, which is the ticket to one hackathon. Send the
// current price plus the judging deposit; anything extra comes back.
func BuyCat(cur realm, hackID int) int { panic("stub") }

// EnterWithKing is the door to the hackathons of champions. It takes a king
// you own, which you keep, and each king opens it once: lending it to a friend
// doesn't get them in too.
func EnterWithKing(cur realm, hackID, kingID int) int { panic("stub") }

// KingUsed tells whether a king already opened the door of a hackathon of
// champions. Look before buying one to get in.
func KingUsed(hackID, kingID int) bool { panic("stub") }

// sell mints the buyer's cat and returns its id and the change to hand back.
func sell(h *hack, buyer address, sent int64) (int, int64) { panic("stub") }

// Sponsor adds money to the prize. It is refunded if the hackathon is.
func Sponsor(cur realm, hackID int, name string) int { panic("stub") }

// Submit enters a project with a cat, or edits the one already entered. The
// project is a YouTube video, given by its id, and may add a GitHub repository
// as "owner/name". No other link is accepted, so nothing here can lead a judge
// to a malicious site.
// From then on the cat can't be transferred until the hackathon ends.
func Submit(cur realm, catID int, title, about, video, code string) int { panic("stub") }

// --- helpers ---

func (h *hack) priceNow() int64 { return h.price + h.step*int64(h.cats.Size()) }

func (h *hack) project(id int) *project { panic("stub") }

func mustHack(id int) *hack { panic("stub") }

func mustCat(id int) *cat { panic("stub") }

func mustOwnCat(who address, id int) *cat { panic("stub") }

func mustBuilding(h *hack) { panic("stub") }

// The helpers below take user, which every exported function reads from its
// caller: cur.Previous().IsUserCall(), true when a wallet called it directly.

// mustUser makes sure a vote or a project comes straight from a wallet. Other
// realms can hold cats, but not rent out their votes.
func mustUser(user bool) { panic("stub") }

// noCoins refuses coins sent by mistake: they would stay here forever.
func noCoins(user bool) { panic("stub") }

// payment returns the ugnot received. A direct call is what makes OriginSend
// trustworthy: through a script or another realm the coins might never have
// reached us.
func payment(user bool) int64 { panic("stub") }

func coins(amount int64) chain.Coins { return chain.Coins{chain.NewCoin(denom, amount)} }

func must(err error) { panic("stub") }

func mustRange(what string, v, min, max int64) { panic("stub") }

func mustText(what, s string, min, max int) { panic("stub") }

// hasUnseen finds characters that take no room on the screen, with which one
// title could pass for another.
func hasUnseen(s string) bool { panic("stub") }

// mustAddr refuses what the chain would read as an address but compares as
// another one: the same letters in capitals. A cat or the house handed to such
// an address could never be used again.
func mustAddr(a address) { panic("stub") }

func newTree() *avl.Tree { return avl.NewTree() }

func pad(n int) string { panic("stub") }
