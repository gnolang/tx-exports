package vael

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
)

// The Library: Liar's Dice against Hobb the librarian, for Gold.
//
// Stake Gold with a commitment (the sha256 of a secret only you know). Your
// five dice are rolled at once. Then bid, in a later block, that both cups
// together show at least `count` of `face`, revealing your secret: Hobb's five
// are rolled from that secret, the kingdom's running entropy and the bid's
// block time. Neither you nor anyone watching the kingdom can know his cup
// before the bid lands. A true bid pays fair odds less 5% from the bank; a
// false one leaves the wager in the bank.
const (
	EdgeBps   = 500  // 5% of a fair payout, taken from the stake up front
	DiceOutOf = 7776 // 6^5 rolls of five dice
)

// diceOdds[k-1]: of the 7776 rolls of five dice, how many show at least k of
// one face.
var diceOdds = [5]int64{4651, 1526, 276, 26, 1}

// openWagers is the Gold staked at the Library in rounds not yet settled.
var openWagers int64

// Stake sits down at Hobb's table with amount Gold (libraryMin to libraryMax).
// commit is the hex sha256 of your secret. Returns the round id; your dice are
// in the Staked event and in RoundJSON.
func Stake(cur realm, amount int64, commit string) int {
	who := caller(cur)
	if amount < libraryMin || amount > libraryMax {
		panic("stake " + itoa64(libraryMin) + " to " + itoa64(libraryMax) + " Gold")
	}
	if len(commit) != 64 || !isHex(commit) {
		panic("commit is the sha256 of your secret, 64 hex characters")
	}
	w := wager(amount)
	// The bank must be able to pay at least the easiest bid, so a player can always settle.
	if Pays(amount, 1)-w > bank/2 {
		panic("the bank can't cover that stake")
	}
	edge := amount - w
	kept := take(who, edge)
	must(ledger.Transfer(who, self, w))
	bank += kept
	openWagers += w
	r := openRound(who, Library, amount)
	r.Commit = commit
	r.Dice = roll5(stir(who, "cup0", itoa(r.ID)))
	emit("Staked", "round", itoa(r.ID), "player", who.String(), "stake", itoa64(amount), "wager", itoa64(w), "dice", diceStr(r.Dice))
	return r.ID
}

// Bid that both cups show at least count of face (1-6), revealing your
// secret. Must come in a later block than the stake. Returns whether it won.
func Bid(cur realm, id int, count int, face int, secret string) bool {
	who := caller(cur)
	r := roundOf(id)
	if r.Hall != Library {
		panic("that round isn't at the Library")
	}
	if who != r.Who {
		panic("that round isn't yours")
	}
	if !nowBefore(r.At.Add(RoundTime)) {
		panic("too late: the round is closed as lost")
	}
	if face < 1 || face > 6 {
		panic("a face is 1 to 6")
	}
	sum := sha256.Sum256([]byte(secret))
	if hex.EncodeToString(sum[:]) != r.Commit {
		panic("that secret doesn't match your commitment")
	}
	have := countFace(r.Dice, face)
	if count <= have || count-have > 5 {
		panic("bid more than you hold, and at most five more")
	}
	w := wager(r.Amount)
	pays := Pays(r.Amount, count-have)
	if pays-w > bank/2 {
		panic("the bank can't cover that bid")
	}
	if runtime.ChainHeight() <= r.Height {
		panic("bid in a later block than your stake")
	}
	rounds.Remove(roundKey(id))
	openWagers -= w
	his := roll5(stir(who, "cup1", secret+"|"+itoa(id)))
	shown := have + countFace(his, face)
	won := shown >= count
	if won {
		p := playerOf(who)
		p.Wins++
		p.HallsWon |= uint16(1) << Library
		bank -= pays - w
		pay(who, pays)
		tell(nameOf(who) + " called " + itoa(count) + " " + faceName(face) + " at the Library and Hobb's cup showed it: +" + itoa64(pays) + " Gold")
	} else {
		bank += w
		tell(nameOf(who) + " called " + itoa(count) + " " + faceName(face) + " at the Library and lost " + itoa64(r.Amount) + " Gold")
	}
	paid := int64(0)
	if won {
		paid = pays
	}
	emit("LibraryResult", "round", itoa(id), "player", who.String(), "count", itoa(count), "face", itoa(face),
		"mine", diceStr(r.Dice), "his", diceStr(his), "shown", itoa(shown), "won", btoa(won), "paid", itoa64(paid))
	return won
}

// FundLibrary adds Gold to the Library's bank (anyone).
func FundLibrary(cur realm, amount int64) {
	if amount <= 0 {
		panic("add some Gold")
	}
	must(ledger.Transfer(cur.Previous().Address(), self, amount))
	bank += amount
	emit("LibraryFunded", "from", cur.Previous().Address().String(), "amount", itoa64(amount), "bank", itoa64(bank))
}

// Pays is what a true bid pays back in all (stake included) when Hobb must
// show need (1-5) more of the face: fair odds less 5%.
func Pays(stake int64, need int) int64 {
	if need < 1 || need > 5 {
		panic("need is 1 to 5")
	}
	fair := stake * DiceOutOf / diceOdds[need-1]
	return fair - fair*EdgeBps/10_000
}

// wager is what is in play of a stake: the stake less the edge.
func wager(stake int64) int64 { return stake - stake*EdgeBps/10_000 }

// roll5 reads five fair dice from a hash: bytes of 252 and up are skipped so
// every face is equally likely; a hash with too few is hashed again.
func roll5(h [32]byte) [5]int {
	var out [5]int
	n := 0
	for n < 5 {
		for i := 0; i < 32 && n < 5; i++ {
			if h[i] < 252 {
				out[n] = int(h[i]%6) + 1
				n++
			}
		}
		h = sha256.Sum256(h[:])
	}
	return out
}

func countFace(d [5]int, face int) int {
	n := 0
	for _, x := range d {
		if x == face {
			n++
		}
	}
	return n
}

func diceStr(d [5]int) string {
	b := make([]byte, 5)
	for i, x := range d {
		b[i] = byte('0' + x)
	}
	return string(b)
}

func faceName(face int) string {
	return [7]string{"", "ones", "twos", "threes", "fours", "fives", "sixes"}[face]
}

func isHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}
