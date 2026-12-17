// Package social holds reviews, market boards, collector reports and alerts.
// Every write is unlocked by a receipt or a sold pack's secret code. That reduces
// fake participation; it cannot eliminate it.
package social

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/legitscore/v1"
	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/core/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

const (
	fanout = 8 // small tree nodes keep the first write to each tree cheap
	maxText       = 280
	pageSize      = 20
	receiptWindow = 30 * 86400 // seconds a receipt gives board access
	postInterval  = 3600       // seconds between posts per address
	base          = "/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/social/v1"
	coreBase      = "/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/core/v1"
	registryBase  = "/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

type review struct {
	rating int
	text   string
	kind   string // "pack" or "receipt": never which pack or receipt
	height int64
}

type rating struct{ sum, count int }

type post struct {
	author address
	text   string
	height int64
}

type report struct {
	collector address
	text      string
	height    int64
}

type alert struct {
	batch, text string
	by          address
	height      int64
}

var (
	seq      int
	used     = bptree.NewBPTreeN(fanout) // spent unlock keys (hashes and receipt ids)
	reviews  = bptree.NewBPTreeN(fanout) // subject|pad(seq) -> review
	ratings  = bptree.NewBPTreeN(fanout) // subject -> rating
	posts    = bptree.NewBPTreeN(fanout) // zone|pad(seq) -> post
	lastPost = bptree.NewBPTreeN(fanout) // author -> unix seconds
	reports  = bptree.NewBPTreeN(fanout) // zone|pad(seq) -> report
	alerts   = bptree.NewBPTreeN(fanout) // pad(seq) -> alert
)

func fail(code string) { panic("legit: " + code) }

func next() string {
	seq++
	s := strconv.Itoa(seq)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func checkText(s string) {
	if len(s) == 0 || len(s) > maxText {
		fail("BAD_TEXT")
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			fail("BAD_TEXT")
		}
	}
}

func spend(key string) {
	if used.Has(key) {
		fail("ALREADY_USED")
	}
	used.Set(key, true)
}

func getRating(subject address) rating {
	if v := ratings.Get(string(subject)); v != nil {
		return v.(rating)
	}
	return rating{}
}

func addReview(reviewer, subject address, stars int, text, kind string) {
	if core.SelfDealing(reviewer, subject) {
		fail("SELF_DEALING")
	}
	reviews.Set(string(subject)+"|"+next(), review{rating: stars, text: text, kind: kind, height: runtime.ChainHeight()})
	r := getRating(subject)
	r.sum += stars
	r.count++
	ratings.Set(string(subject), r)
	chain.Emit("Reviewed", "subject", string(subject), "rating", strconv.Itoa(stars))
}

func checkReview(stars int, text string) {
	if stars < 1 || stars > 5 {
		fail("BAD_RATING")
	}
	checkText(text)
}

// ReviewPack reviews the outlet that sold a pack, unlocked once by the pack's secret
// code. Public output never names the pack; the transaction itself does contain it.
// @auth anyone holding a sold pack's secret code
func ReviewPack(cur realm, batchID string, index int, code string, stars int, text string) {
	checkReview(stars, text)
	h := core.SoldCodeHash(batchID, index)
	if h == "" {
		fail("NOT_SOLD")
	}
	if codeproof.HashCode(code) != h {
		fail("BAD_CODE")
	}
	spend("P" + codeproof.HashCode(batchID+"|"+strconv.Itoa(index)))
	addReview(cur.Previous().Address(), core.SoldBy(batchID, index), stars, text, "pack")
}

// ReviewReceipt reviews the issuer of an on-chain receipt. Once per payment: a
// correction shares the original's review.
// @auth the receipt's on-chain payer
func ReviewReceipt(cur realm, receiptID string, stars int, text string) {
	checkReview(stars, text)
	r, ok := core.GetReceipt(receiptID)
	if !ok {
		fail("UNKNOWN_RECEIPT")
	}
	by := cur.Previous().Address()
	if r.PayerAddr == "" || r.PayerAddr != by {
		fail("NOT_ALLOWED")
	}
	if r.Status != core.StatusValid && r.Status != core.StatusDisputed {
		fail("NOT_VALID")
	}
	root := r.ID
	switch r.Kind {
	case core.KindInvoice, core.KindLevy:
	case core.KindCorrection:
		root = r.Links
	default:
		fail("NOT_REVIEWABLE")
	}
	spend("R" + root)
	addReview(by, r.Issuer, stars, text, "receipt")
}

// openAttested checks an attested receipt's secret code and spends it. Revealing the
// code makes it public, so each receipt unlocks one action only: a review or a report.
func openAttested(receiptID, code string) core.Receipt {
	r, ok := core.GetReceipt(receiptID)
	if !ok {
		fail("UNKNOWN_RECEIPT")
	}
	if r.Settlement != core.SettleAttested || r.CodeHash == "" || r.Status == core.StatusRevoked {
		fail("NOT_VALID")
	}
	if codeproof.HashCode(code) != r.CodeHash {
		fail("BAD_CODE")
	}
	root := r.ID
	if r.Kind == core.KindCorrection {
		root = r.Links
	}
	spend("R" + root)
	return r
}

// ReviewAttested reviews the issuer of a cash receipt, unlocked by the receipt code.
// @auth anyone holding the cash-receipt code
func ReviewAttested(cur realm, receiptID, code string, stars int, text string) {
	checkReview(stars, text)
	r := openAttested(receiptID, code)
	addReview(cur.Previous().Address(), r.Issuer, stars, text, "receipt")
}

// Post writes to a market board. The caller needs a receipt from that zone in the last
// 30 days, and can post once an hour.
// @auth anyone who paid on-chain in the zone recently
func Post(cur realm, zone, text string) {
	checkText(text)
	by := cur.Previous().Address()
	now := time.Now().Unix()
	id, at := core.LastReceipt(by, zone)
	if id == "" || now-at > receiptWindow {
		fail("NO_RECEIPT")
	}
	if v := lastPost.Get(string(by)); v != nil && now-v.(int64) < postInterval {
		fail("RATE_LIMIT")
	}
	lastPost.Set(string(by), now)
	posts.Set(zone+"|"+next(), post{author: by, text: text, height: runtime.ChainHeight()})
	chain.Emit("Posted", "zone", zone, "author", string(by))
}

// ReportCollector reports a registered collector from any address, unlocked by a
// cash-receipt code from the same zone. Reports are pseudonymous, not anonymous.
// @auth anyone holding a cash-receipt code from the zone
func ReportCollector(cur realm, zone string, collectorAddr address, receiptID, code, text string) {
	checkText(text)
	if zone == "" || registry.ZoneOf(collectorAddr) != zone {
		fail("BAD_COLLECTOR")
	}
	r := openAttested(receiptID, code)
	if r.Zone != zone {
		fail("WRONG_ZONE")
	}
	reports.Set(zone+"|"+next(), report{collector: collectorAddr, text: text, height: runtime.ChainHeight()})
	chain.Emit("CollectorReported", "zone", zone, "collector", string(collectorAddr))
}

// Alert publishes a batch notice. Recalls and clones also alert automatically.
// @auth the batch's maker, a regulator, or the admin
func Alert(cur realm, batchID, text string) {
	checkText(text)
	b, ok := core.BatchInfo(batchID)
	if !ok {
		fail("UNKNOWN_BATCH")
	}
	by := cur.Previous().Address()
	if !(by == b.Maker && registry.IsActiveIssuer(by)) && !registry.IsIssuer(by, registry.KindRegulator) && by != registry.Admin() {
		fail("NOT_ALLOWED")
	}
	alerts.Set(next(), alert{batch: batchID, text: text, by: by, height: runtime.ChainHeight()})
	chain.Emit("AlertPosted", "batch", batchID, "by", string(by))
}

// ---------- reads ----------

// Score is the full Legit score, including reviews.
// @public
func Score(subject address) int {
	sold, clones, paid, refunds, onTime, late, disputes, self := core.Stats(subject)
	r := getRating(subject)
	return legitscore.Score(sold, clones, paid, refunds, onTime, late, r.sum, r.count, disputes, self)
}

// Summary returns "score=NN|reviews=N|average=N.N".
// @public
func Summary(subject address) string {
	r := getRating(subject)
	avg := "0.0"
	if r.count > 0 {
		t := r.sum * 10 / r.count
		avg = strconv.Itoa(t/10) + "." + strconv.Itoa(t%10)
	}
	return ufmt.Sprintf("score=%d|reviews=%d|average=%s", Score(subject), r.count, avg)
}

// Render routes: "", seller/<addr>, zone/<zone>, alerts.
func Render(path string) string {
	switch {
	case path == "":
		return "# Legit social\n\nReviews, market boards and alerts, unlocked by verifiable receipts.\n\n" +
			"- [Alerts](" + base + ":alerts)\n- Market board: [oshodi](" + base + ":zone/oshodi)\n- Seller pages: `seller/<address>`\n\n" +
			"_Receipt gating reduces fake participation. It cannot eliminate it._\n"
	case path == "alerts":
		return renderAlerts()
	case strings.HasPrefix(path, "seller/"):
		return renderSeller(address(path[len("seller/"):]))
	case strings.HasPrefix(path, "zone/"):
		return renderZone(path[len("zone/"):])
	}
	return "404"
}

func renderSeller(a address) string {
	name := registry.NameOf(a)
	if name == "" {
		return "404"
	}
	out := "# " + sanitize.InlineText(name) + "\n\n"
	if !registry.IsActiveActor(a) {
		out += "**Revoked.** Past receipts were issued while active.\n\n"
	}
	out += "- " + sanitize.InlineText(strings.ReplaceAll(Summary(a), "|", ", ")) + "\n- risk flags: " + core.RiskFlags(a) + "\n- " + strings.ReplaceAll(core.OutletStats(a), "|", ", ") + "\n\n## Recent reviews\n\n"
	n := 0
	reviews.ReverseIterate(string(a)+"|", string(a)+"}", func(k string, v any) bool {
		r := v.(review)
		out += ufmt.Sprintf("- **%d/5** %s _(verified %s)_\n", r.rating, sanitize.InlineText(r.text), r.kind)
		n++
		return n >= pageSize
	})
	if n == 0 {
		out += "None yet.\n"
	}
	return out + "\n_The score informs decisions. Records can be gamed._\n"
}

func renderZone(zone string) string {
	for i := 0; i < len(zone); i++ {
		c := zone[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
			return "404"
		}
	}
	if zone == "" || len(zone) > 32 {
		return "404"
	}
	out := "# Market board: " + zone + "\n\n[Approved levies](" + coreBase + ":levies/" + zone + ") · " +
		"[Authorised collectors](" + registryBase + ":zone/" + zone + ")\n\n## Posts\n\n"
	n := 0
	posts.ReverseIterate(zone+"|", zone+"}", func(k string, v any) bool {
		p := v.(post)
		out += "- " + sanitize.InlineText(p.text) + " _(receipt holder `" + string(p.author)[:10] + "…`)_\n"
		n++
		return n >= pageSize
	})
	if n == 0 {
		out += "None yet.\n"
	}
	out += "\n## Collector reports\n\n_Pseudonymous claims by cash-receipt holders. Not verified findings._\n\n"
	n = 0
	reports.ReverseIterate(zone+"|", zone+"}", func(k string, v any) bool {
		r := v.(report)
		out += "- **" + sanitize.InlineText(registry.NameOf(r.collector)) + "**: " + sanitize.InlineText(r.text) + "\n"
		n++
		return n >= pageSize
	})
	if n == 0 {
		out += "None yet.\n"
	}
	return out
}

func renderAlerts() string {
	out := "# Alerts\n\n## Automatic: recalls and clones\n\n"
	auto := core.Alerts(0)
	if auto == "" {
		out += "None yet.\n"
	}
	for _, line := range strings.Split(auto, "\n") {
		p := strings.Split(line, "|")
		if len(p) == 4 {
			out += "- **" + p[0] + "** [" + p[1] + "](" + coreBase + ":batch/" + p[1] + ") " + sanitize.InlineText(p[2]) + "\n"
		}
	}
	out += "\n## Notices\n\n"
	if alerts.Size() == 0 {
		return out + "None yet.\n"
	}
	alerts.ReverseIterateByOffset(0, pageSize, func(k string, v any) bool {
		a := v.(alert)
		who := registry.NameOf(a.by)
		if who == "" {
			who = "Legit admin"
		}
		out += "- **" + a.batch + "**: " + sanitize.InlineText(a.text) + " _(" + sanitize.InlineText(who) + ")_\n"
		return false
	})
	return out
}
