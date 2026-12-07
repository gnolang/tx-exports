package auction

import (
	"chain/banker"
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealview/v1"
	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// SecsPerBlock is only used to estimate countdowns.
const SecsPerBlock = 4

const pageSize = 10

var (
	selfPath string // /r/<ns>/sealwax/auction
	selfAddr address
)

func init(cur realm) {
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	selfAddr = cur.Address()
}

func height() int64 { return runtime.ChainHeight() }

// Render serves "", "<id>", "<id>/seal?addr=&bid=&salt=" and "claim?addr=".
func Render(path string) string {
	route, rawQuery, _ := strings.Cut(path, "?")
	q, _ := url.ParseQuery(rawQuery)
	parts := strings.Split(strings.Trim(route, "/"), "/")
	switch {
	case route == "":
		return renderHome(q)
	case parts[0] == "claim":
		return renderClaim(q)
	}
	id, err := strconv.Atoi(parts[0])
	if err != nil {
		return "# 404\n\nUnknown page. [All auctions](" + selfPath + ")\n"
	}
	v := auctions.Get(key(id))
	if v == nil {
		return "# 404\n\nAuction " + strconv.Itoa(id) + " does not exist. [All auctions](" + selfPath + ")\n"
	}
	a := v.(*auction)
	if len(parts) == 2 && parts[1] == "seal" {
		return renderSeal(a, q)
	}
	return renderAuction(a)
}

func link(id int) string { return selfPath + ":" + strconv.Itoa(id) }

func renderHome(q url.Values) string {
	var b strings.Builder
	b.WriteString("# 🕯️ Sealed-Bid Auction House\n\n")
	b.WriteString("Every bid is a wax-sealed envelope ([sealwax](/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1) commit–reveal). ")
	b.WriteString("Nobody can see or react to other bids, so the best strategy is simply to bid what the item is worth to you: ")
	b.WriteString("the winner pays the **second-highest** bid (a Vickrey auction).\n\n")
	b.WriteString("<gno-columns>\n### 1 · Seal\nSend a deposit (≥ your bid) and the hash of your bid.\n<gno-columns-sep />\n")
	b.WriteString("### 2 · Reveal\nOpen your bid. Unopened seals burn their deposit.\n<gno-columns-sep />\n")
	b.WriteString("### 3 · Settle & claim\nHighest bid wins, pays the 2nd price. Everyone withdraws the rest.\n</gno-columns>\n\n")

	b.WriteString("## Auctions\n\n")
	total := auctions.Size()
	if total == 0 {
		b.WriteString("_No auctions yet._\n\n")
	} else {
		page, _ := strconv.Atoi(q.Get("page"))
		if page < 1 {
			page = 1
		}
		h := height()
		b.WriteString("| # | Item | Phase | Bids | Reserve | Time left |\n|---|---|---|---|---|---|\n")
		offset := (page - 1) * pageSize
		auctions.ReverseIterateByOffset(offset, pageSize, func(_ string, v any) bool {
			a := v.(*auction)
			b.WriteString("| " + strconv.Itoa(a.id) + " | [" + sanitize.TableCell(a.title) + "](" + link(a.id) + ") | " +
				a.phaseLabel(h) + " | " + strconv.Itoa(a.round.Size()) + " | " + sealview.GNOT(a.reserve) +
				" | " + sealview.Countdown(a.round.BlocksLeft(), SecsPerBlock) + " |\n")
			return false
		})
		b.WriteString("\n")
		if offset+pageSize < total {
			b.WriteString("[Older auctions →](" + selfPath + ":?page=" + strconv.Itoa(page+1) + ")\n\n")
		}
	}
	locked, claimable := Liabilities()
	bal := banker.NewReadonlyBanker().GetCoin(selfAddr, Denom)
	b.WriteString("**Solvency:** realm holds " + sealview.GNOT(bal) + " · locked deposits " + sealview.GNOT(locked) +
		" · claimable " + sealview.GNOT(claimable) + " · burned " + sealview.GNOT(Burned()) + "\n\n")

	b.WriteString("## Claim your refunds & proceeds\n\n")
	b.WriteString("<gno-form path=\"claim\">\n<gno-input name=\"addr\" type=\"text\" placeholder=\"Check an address g1...\" />\n</gno-form>\n\n")
	b.WriteString("<gno-form exec=\"Claim\">\n</gno-form>\n\n")

	b.WriteString("## List an item\n\n")
	b.WriteString("<gno-form exec=\"Create\">\n")
	b.WriteString("<gno-input name=\"title\" type=\"text\" placeholder=\"The last cask of Dragonfire Ale\" />\n")
	b.WriteString("<gno-input name=\"description\" type=\"text\" placeholder=\"Short description\" />\n")
	b.WriteString("<gno-input name=\"reserve\" type=\"number\" placeholder=\"Reserve price in ugnot (1 GNOT = 1000000)\" />\n")
	b.WriteString("<gno-input name=\"minDeposit\" type=\"number\" placeholder=\"Minimum deposit in ugnot (>= reserve)\" />\n")
	b.WriteString("<gno-input name=\"commitBlocks\" type=\"number\" placeholder=\"Bidding phase in blocks (900 = ~1h)\" />\n")
	b.WriteString("<gno-input name=\"revealBlocks\" type=\"number\" placeholder=\"Reveal phase in blocks\" />\n")
	b.WriteString("</gno-form>\n")
	return b.String()
}

func (a *auction) phaseLabel(h int64) string {
	switch a.round.PhaseAt(h) {
	case sealwax.PhaseCommit:
		return "🔒 bidding"
	case sealwax.PhaseReveal:
		return "🔓 revealing"
	}
	if a.settled {
		return "✅ settled"
	}
	return "🏁 awaiting settlement"
}

func renderAuction(a *auction) string {
	h := height()
	phase := a.round.PhaseAt(h)
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(a.title) + "\n\n")
	if a.desc != "" {
		b.WriteString(sanitize.InlineText(a.desc) + "\n\n")
	}
	b.WriteString("Auction #" + strconv.Itoa(a.id) + " · seller " + sealview.UserLink(a.seller) +
		" · reserve **" + sealview.GNOT(a.reserve) + "** · min deposit **" + sealview.GNOT(a.minDeposit) +
		"** · [all auctions](" + selfPath + ")\n\n")
	b.WriteString(sealview.Status(a.round, h, SecsPerBlock) + "\n")

	switch {
	case phase == sealwax.PhaseCommit:
		b.WriteString("## Place a sealed bid\n\n")
		b.WriteString("**Step 1 — seal your bid** (value = your bid in ugnot, e.g. `2500000` for 2.5 GNOT).\n\n")
		b.WriteString(sealview.SealRecipe(a.round.ID(), "2500000"))
		b.WriteString("\nOr use the calculator (demo convenience):\n\n")
		b.WriteString("<gno-form path=\"" + strconv.Itoa(a.id) + "/seal\">\n")
		b.WriteString("<gno-input name=\"addr\" type=\"text\" placeholder=\"Your address g1...\" />\n")
		b.WriteString("<gno-input name=\"bid\" type=\"number\" placeholder=\"Your bid in ugnot\" />\n")
		b.WriteString("<gno-input name=\"salt\" type=\"text\" placeholder=\"Salt: 16+ chars of 0-9 a-z A-Z - _\" />\n")
		b.WriteString("</gno-form>\n\n")
		b.WriteString("**Step 2 — send seal + deposit.** The deposit must be ≥ your bid and ≥ " + sealview.GNOT(a.minDeposit) +
			". Deposits are public: deposit more than you bid to keep your bid secret.\n\n")
		b.WriteString(a.bidCommand("<SEAL>"))
	case phase == sealwax.PhaseReveal:
		b.WriteString("## Open your bid\n\n")
		b.WriteString("Bidding is closed. Publish your bid (ugnot) and salt. Seals not opened in time lose their deposit: it is burned, nobody profits from it.\n\n")
		b.WriteString("<gno-form exec=\"Reveal\">\n")
		b.WriteString("<gno-input name=\"id\" type=\"number\" value=\"" + strconv.Itoa(a.id) + "\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"bid\" type=\"number\" placeholder=\"Your bid in ugnot\" />\n")
		b.WriteString("<gno-input name=\"salt\" type=\"text\" placeholder=\"Your salt\" />\n")
		b.WriteString("</gno-form>\n\n")
	case !a.settled:
		b.WriteString("## Settle\n\nBidding is over. Anyone can settle the auction; afterwards every participant can claim.\n\n")
		b.WriteString("<gno-form exec=\"Settle\">\n<gno-input name=\"id\" type=\"number\" value=\"" + strconv.Itoa(a.id) + "\" readonly=\"true\" />\n</gno-form>\n\n")
	default:
		b.WriteString(a.renderOutcome())
	}

	b.WriteString("## Bids\n\n")
	b.WriteString(a.bidsTable(h))
	b.WriteString("\n<details><summary>Verify it yourself</summary>\n\n")
	b.WriteString("Round ID: `" + a.round.ID() + "`. For every opened bid, `sha256(\"sealwax/v1|<round>|<bidder>|<len(bid)>|<bid>|<salt>\")` ")
	b.WriteString("must equal the seal in the bidder's Bid transaction. The salts are listed below once opened.\n\n")
	for _, e := range a.round.Opened() {
		b.WriteString("- `" + string(e.Who) + "` bid `" + e.Value + "` salt `" + e.Salt + "` → `" + e.Commitment + "`\n")
	}
	b.WriteString("\n</details>\n")
	return b.String()
}

func (a *auction) bidCommand(seal string) string {
	return "```sh\ngnokey maketx call -pkgpath \"gno.land" + selfPath + "\" -func Bid \\\n" +
		"  -args " + strconv.Itoa(a.id) + " -args " + seal + " \\\n" +
		"  -send " + strconv.FormatInt(a.minDeposit, 10) + Denom + " \\\n" +
		"  -gas-fee 50000ugnot -gas-wanted 30000000 -broadcast \\\n" +
		"  -chainid " + runtime.ChainID() + " -remote <RPC> <your-key>\n```\n\n" +
		"_Increase `-send` to deposit more than the minimum._\n\n"
}

func (a *auction) renderOutcome() string {
	var b strings.Builder
	b.WriteString("## Outcome\n\n")
	if a.winner == "" {
		b.WriteString("> [!INFO] No winner\n> No opened bid reached the reserve. All opened deposits are refundable.\n\n")
	} else {
		b.WriteString("> [!SUCCESS] Sold to " + sealview.UserLink(a.winner) + "\n")
		b.WriteString("> Highest bid " + sealview.GNOT(a.winningBid) + " · pays **" + sealview.GNOT(a.price) +
			"** (second-highest bid or reserve)\n\n")
	}
	if a.forfeited > 0 {
		b.WriteString("Deposits of unopened seals burned: " + sealview.GNOT(a.forfeited) + " (locked forever, so nobody profits from a seal that is never opened).\n\n")
	}
	b.WriteString("Withdraw with **Claim** on the [auction house page](" + selfPath + ").\n\n")
	return b.String()
}

func (a *auction) bidsTable(h int64) string {
	entries := a.round.Entries()
	if len(entries) == 0 {
		return "_No bids yet._\n"
	}
	closed := a.round.PhaseAt(h) == sealwax.PhaseClosed
	var b strings.Builder
	b.WriteString("| # | Bidder | Deposit | Status | Bid | Outcome |\n|---|---|---|---|---|---|\n")
	for _, e := range entries {
		dep := a.depositOf(e.Who)
		status, bid, outcome := "🔒 sealed", "_hidden_", ""
		if e.Revealed {
			status = "✅ opened"
			n, _ := strconv.ParseInt(e.Value, 10, 64)
			bid = sealview.GNOT(n)
		} else if closed {
			status = "❌ never opened"
			bid = "—"
		}
		if a.settled {
			switch {
			case !e.Revealed:
				outcome = "🔥 burned " + sealview.GNOT(dep)
			case e.Who == a.winner:
				outcome = "🏆 wins, refund " + sealview.GNOT(dep-a.price)
			default:
				outcome = "refund " + sealview.GNOT(dep)
			}
		}
		b.WriteString("| " + strconv.Itoa(e.Seq) + " | " + sealview.UserLink(e.Who) + " | " + sealview.GNOT(dep) +
			" | " + status + " | " + bid + " | " + outcome + " |\n")
	}
	return b.String()
}

func renderSeal(a *auction, q url.Values) string {
	var b strings.Builder
	b.WriteString("# Seal calculator · auction #" + strconv.Itoa(a.id) + "\n\n[← back to the auction](" + link(a.id) + ")\n\n")
	bid, err := strconv.ParseInt(strings.TrimSpace(q.Get("bid")), 10, 64)
	if err != nil || bid < 1 || bid > MaxAmount {
		b.WriteString("Enter a positive bid in ugnot (1 GNOT = 1000000 ugnot).\n")
		return b.String()
	}
	value := strconv.FormatInt(bid, 10)
	who := address(strings.TrimSpace(q.Get("addr")))
	salt := strings.TrimSpace(q.Get("salt"))
	b.WriteString("You are sealing a bid of **" + sealview.GNOT(bid) + "**.\n\n")
	b.WriteString(sealview.SealHelper(a.round.ID(), who, value, salt))
	if who.IsValid() && sealwax.ValidSalt(salt) {
		dep := a.minDeposit
		if bid > dep {
			dep = bid
		}
		b.WriteString("\n**Now send it** with a deposit of at least " + sealview.GNOT(dep) + ":\n\n")
		cmd := a.bidCommand(sealwax.Commitment(a.round.ID(), who, value, salt))
		cmd = strings.Replace(cmd, "-send "+strconv.FormatInt(a.minDeposit, 10)+Denom, "-send "+strconv.FormatInt(dep, 10)+Denom, 1)
		b.WriteString(cmd)
	}
	b.WriteString("\n---\n\n" + sealview.SealRecipe(a.round.ID(), value))
	return b.String()
}

func renderClaim(q url.Values) string {
	who := address(strings.TrimSpace(q.Get("addr")))
	var b strings.Builder
	b.WriteString("# Claimable balance\n\n[← auction house](" + selfPath + ")\n\n")
	if !who.IsValid() {
		b.WriteString("Enter a valid address.\n")
		return b.String()
	}
	b.WriteString("`" + string(who) + "` can claim **" + sealview.GNOT(ClaimableOf(who)) + "**.\n\n")
	b.WriteString("<gno-form exec=\"Claim\">\n</gno-form>\n")
	return b.String()
}
