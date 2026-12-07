package clockwork_escrow

import (
	"strconv"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"

	cw "gno.land/p/g1sg7vrq6fcf7uk0fzl9hw5hn9fwdujy88x8fx20/clockwork"
)

const listLimit = 20

const notice = "**Testnet GNOT only. Not a financial product.**\n\n"

const footer = "\n---\n\nBuilt on [Gno.land](https://gno.land) with " +
	"[clockwork](/p/g1sg7vrq6fcf7uk0fzl9hw5hn9fwdujy88x8fx20/clockwork). " +
	"Code licensed under the [GNO Network General Public License v6](https://github.com/gnolang/gno/blob/master/LICENSE.md) " +
	"with its Strong Attribution terms.\n"

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("d/{id}", renderDeal)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# Not found\n\n[Back to the deals](:)\n" + footer)
	})
}

// Render serves "" (the deal list) and "d/<id>" (one deal with its diagram).
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	res.Write("# Clockwork escrow\n\n" + notice)
	res.Write("An example realm that imports the clockwork workflow engine. " +
		"The deal lifecycle below is one workflow declaration; the engine supplies the state machine, " +
		"version checks, the review flow and the diagram.\n\n")
	res.Write(cw.RenderSVG(escrow, cw.Instance{}) + "\n\n")
	res.Write("[Open a deal as seller](" + txlink.NewLink("Open").
		AddArgs("buyer", "", "amount", "1000000").URL() + "): name the buyer's address and the price in ugnot.\n\n")

	res.Write(ufmt.Sprintf("## Deals (%d)\n\n", deals.Size()))
	deals.ReverseIterateByOffset(0, listLimit, func(id string, v any) bool {
		d := v.(*deal)
		flag := ""
		if d.inst.NeedsReview {
			flag = " (needs review)"
		}
		res.Write(ufmt.Sprintf("- [Deal %s](:d/%s): %d ugnot, **%s**, v%d%s\n",
			id, id, d.amount, sanitize.InlineText(d.inst.State), int(d.inst.Version), flag))
		return false
	})
	res.Write(footer)
}

func renderDeal(res *mux.ResponseWriter, req *mux.Request) {
	id := req.GetVar("id")
	d, ok := deals.Get(id).(*deal)
	if !ok {
		res.Write("# Unknown deal " + sanitize.InlineText(id) + "\n\n[Back to the deals](:)\n" + footer)
		return
	}
	amount := strconv.FormatInt(d.amount, 10)
	res.Write("# Deal " + d.inst.ID + "\n\n" + notice + "[Back to the deals](:)\n\n")
	res.Write(cw.RenderSVG(escrow, d.inst) + "\n\n")
	res.Write("Seller: " + d.inst.Owner.String() + "\n\nBuyer: " + d.buyer.String() +
		"\n\nAmount: **" + amount + " ugnot**\n\n")
	if d.inst.State == "open" && !d.inst.NeedsReview {
		res.Write("[Deposit as buyer](" + txlink.NewLink("Transition").
			AddArgs("instanceID", d.inst.ID, "name", "deposit", "expectedVersion", strconv.Itoa(int(d.inst.Version))).
			SetSend(amount+denom).URL() + "): sends exactly " + amount + " ugnot with the call.\n\n")
	}
	res.Write(cw.RenderInstance(escrow, d.inst, ""))
	res.Write(footer)
}
