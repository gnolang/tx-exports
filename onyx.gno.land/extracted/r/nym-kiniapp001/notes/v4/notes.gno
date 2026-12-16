// Package notes lets readers add context to Kini articles. A note is shown only
// when people who disagree elsewhere both find it useful, an idea borrowed from
// Community Notes. A crowd that always agrees cannot push a note through alone.
//
// This is a simple version of that idea. To write or rate, a wallet needs a
// registered gno.land name and a deposit that stays locked for 30 days after its
// last note or rating. Names are free today, so the deposit is what makes a crowd of fake
// readers expensive. Somebody who can lock enough coins can still stage a
// disagreement: a shown note is context, not proof.
package notes

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nym-kiniapp001/kini/v4"
	"gno.land/r/sys/users"
)

const (
	maxText    = 280
	minHelpful = 3  // ratings a note needs before it can be shown
	maxCompare = 50 // earlier ratings and raters looked at per rating
	pageSize   = 50

	denom         = "ugnot"
	Deposit int64 = 500000 // of a rater
	wait          = 30 * 24 * time.Hour
)

type note struct {
	id, article int
	author      address
	text        string
	helpful     []address
	against     int
	bridged     bool // two people who disagreed elsewhere found it useful
}

var (
	notes     avl.Tree // id -> *note
	byArticle avl.Tree // article id -> []int
	ratings   avl.Tree // "<address>:<note id>" -> bool
	ratedBy   avl.Tree // address -> []int, newest last
	raters    avl.Tree // address -> time.Time of the last note or rating, or of joining
)

// hasName is a variable so that the tests need not register names.
var hasName = func(a address) bool { return users.ResolveAddress(a) != nil }

// Write adds a note to an article, one per person, and returns its number.
func Write(cur realm, article int, text string) int {
	if kini.Title(article) == "" {
		panic("no such article")
	}
	if !oneLine(text) {
		panic("a note must be one line of 1 to " + itoa(maxText) + " bytes")
	}
	author := cur.Previous().Address()
	if !raters.Has(author.String()) { // or free wallets could bury the other notes
		panic("call Join with a deposit first")
	}
	ids := idsOf(article)
	for _, id := range ids {
		if get(id).author == author {
			panic("you already wrote a note on this article")
		}
	}
	n := &note{id: notes.Size() + 1, article: article, author: author, text: text}
	notes.Set(key(n.id), n)
	raters.Set(author.String(), time.Now())
	byArticle.Set(key(article), append(ids, n.id))
	chain.Emit("NoteWritten", "article", itoa(article), "note", itoa(n.id))
	return n.id
}

// Join lets the caller write and rate notes. Send the deposit with the call.
func Join(cur realm) {
	runtime.AssertOriginCall() // elsewhere the coins sent may belong to somebody else
	join(cur, unsafe.OriginSend())
}

func join(cur realm, sent chain.Coins) {
	rater := cur.Previous().Address()
	if !hasName(rater) {
		panic("register a name at gno.land/r/sys/namereg/v0 before you join")
	}
	if raters.Has(rater.String()) {
		panic("you joined already")
	}
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != Deposit {
		panic("send a deposit of " + strconv.FormatInt(Deposit, 10) + " ugnot")
	}
	raters.Set(rater.String(), time.Now())
}

// Leave returns the deposit, 30 days after the caller last wrote or rated a note.
func Leave(cur realm) {
	if cur.Previous().IsUser() && len(unsafe.OriginSend()) > 0 {
		panic("this call takes no coins") // nothing could pay them back
	}
	rater := cur.Previous().Address()
	last, ok := raters.Get(rater.String()).(time.Time)
	if !ok {
		panic("you have no deposit here")
	}
	if time.Since(last) < wait {
		panic("wait until 30 days after your last note or rating")
	}
	raters.Remove(rater.String()) // before paying, so nothing is paid twice
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), rater, chain.Coins{{denom, Deposit}})
}

// Rate says whether a note is useful. A rating is final.
func Rate(cur realm, id int, helpful bool) {
	n := get(id)
	if n == nil {
		panic("no such note")
	}
	rater := cur.Previous().Address()
	if rater == n.author {
		panic("you cannot rate your own note")
	}
	if !raters.Has(rater.String()) {
		panic("call Join with a deposit first")
	}
	if ratings.Has(ratingKey(rater, id)) {
		panic("you already rated this note")
	}
	mine, _ := ratedBy.Get(rater.String()).([]int)
	if helpful {
		for i := len(n.helpful) - 1; i >= 0 && i >= len(n.helpful)-maxCompare && !n.bridged; i-- {
			n.bridged = disagreed(rater, n.helpful[i], mine)
		}
		n.helpful = append(n.helpful, rater)
	} else {
		n.against++
	}
	raters.Set(rater.String(), time.Now())
	ratings.Set(ratingKey(rater, id), helpful)
	mine = append(mine, id)
	if len(mine) > maxCompare {
		mine = append([]int{}, mine[len(mine)-maxCompare:]...)
	}
	ratedBy.Set(rater.String(), mine)
	chain.Emit("NoteRated", "note", itoa(id), "shown", strconv.FormatBool(n.shown()))
}

// Shown reports whether a note has earned its place under the article.
func Shown(id int) bool {
	n := get(id)
	return n != nil && n.shown()
}

func (n *note) shown() bool {
	return n.bridged && len(n.helpful) >= minHelpful && len(n.helpful) > n.against
}

// disagreed reports whether a and b rated any of these notes differently.
func disagreed(a, b address, ids []int) bool {
	for _, id := range ids {
		theirs, ok := ratings.Get(ratingKey(b, id)).(bool)
		if ok && theirs != ratings.Get(ratingKey(a, id)).(bool) {
			return true
		}
	}
	return false
}

// Render lists the notes of the article whose number is in path.
func Render(path string) string {
	article, _ := strconv.Atoi(path)
	title := ""
	if article > 0 {
		title = kini.Title(article)
	}
	if title == "" {
		return "# Reader notes\n\nAdd context to a [Kini article](/r/nym-kiniapp001/kini/v4). Open this page with the number of the article, for example [:1](/r/nym-kiniapp001/notes/v4:1).\n\n" +
			"A note is shown once at least " + itoa(minHelpful) + " people find it useful, among them two who disagreed about another note. To write or rate, you need a [registered name](/r/sys/namereg/v0) and a deposit of 0.5 GNOT, which you get back 30 days after your last note or rating.\n\n" +
			"<gno-button href=\"/r/nym-kiniapp001/notes/v4$help&func=Join&.send=" + strconv.FormatInt(Deposit, 10) + "ugnot\" label=\"Join\" />\n" +
			"<gno-button href=\"/r/nym-kiniapp001/notes/v4$help&func=Leave\" label=\"Take your deposit back\" variant=\"outline\" />\n"
	}
	shown, waiting := "", ""
	ids := idsOf(article)
	// ponytail: newest 50 only; page this if an article ever gets more.
	for i := len(ids) - 1; i >= 0 && i >= len(ids)-pageSize; i-- {
		n := get(ids[i])
		rate := "/r/nym-kiniapp001/notes/v4$help&func=Rate&id=" + itoa(n.id) + "&helpful="
		line := "- " + sanitize.InlineText(n.text) + " (" + itoa(len(n.helpful)) + " useful, " + itoa(n.against) + " not) [useful](" + rate + "true) [not useful](" + rate + "false)\n"
		if n.shown() {
			shown += line
		} else {
			waiting += line
		}
	}
	out := "# Notes on: " + sanitize.InlineText(title) + "\n\n[Read the article](/r/nym-kiniapp001/kini/v4:a/" + itoa(article) + ")\n\n"
	if shown != "" {
		out += "## Shown\n\n" + shown + "\n"
	}
	if waiting != "" {
		out += "## Waiting for ratings\n\n" + waiting + "\n"
	}
	return out + "## Add a note\n\n<gno-form exec=\"Write\">\n<gno-input name=\"article\" value=\"" + itoa(article) + "\" readonly=\"true\" />\n" +
		"<gno-input name=\"text\" placeholder=\"What should readers know?\" />\n</gno-form>\n"
}

func get(id int) *note {
	n, _ := notes.Get(key(id)).(*note)
	return n
}

func idsOf(article int) []int {
	ids, _ := byArticle.Get(key(article)).([]int)
	return ids
}

func oneLine(s string) bool {
	if len(s) > maxText || strings.TrimSpace(s) == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < ' ' || s[i] == 0x7f {
			return false
		}
	}
	return true
}

func ratingKey(a address, id int) string { return a.String() + ":" + key(id) }

func key(id int) string { return seqid.ID(id).String() }

func itoa(n int) string { return strconv.Itoa(n) }
