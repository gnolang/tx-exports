package pedigree

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// prefix is this realm's path without the domain, for links inside rendered
// pages. Keep it equal to the module path in gnomod.toml (tools/deploy.sh rewrites both).
const prefix = "/r/g19n2fg86lspwe67efy0g668s8kv2cgnz73cafx3/pedigree"

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("p/{id}", renderProduct)
	router.HandleFunc("o/{addr}", renderOwner)
	router.HandleFunc("w/{addr}", renderWorkshop)
}

// Render serves gnoweb pages:
//   ""          home: what this is, how to check a product, latest activity
//   "p/{id}"    one product's history (link this from the QR sticker)
//   "o/{addr}"  products owned by an address
//   "w/{addr}"  a workshop's profile and the products it may write to
func Render(path string) string {
	return router.Render(path)
}

var kindIcon = map[string]string{
	KindRegistered: "🆕", KindService: "🔧", KindRepair: "🛠️", KindInspection: "🔍",
	KindPartSwap: "🔩", KindTransfer: "🤝", KindStolen: "🚨", KindRecovered: "✅", KindNote: "📝",
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Pedigree\n\n")
	b.WriteString("**A public logbook for things that change hands.** Before you buy a used e-bike, watch or tool, read what happened to it: services, repairs, part swaps, owners, and whether it was reported stolen.\n\n")
	b.WriteString(ufmt.Sprintf("%d products · %d log entries · %d workshops with a profile\n\n", products.Size(), totalLogs, workshops.Size()))
	b.WriteString("## Check a product\n\nOpen `" + prefix + ":p/<id>` with the id printed on its sticker, e.g. [" + prefix + ":p/demo-ebike-0001](" + prefix + ":p/demo-ebike-0001).\n\n## How it works\n\n")
	b.WriteString("1. The owner calls `Register(id, category, title)`: the id is a short code on a sticker or QR tag, **never the raw serial number**, because everything here is public.\n")
	b.WriteString("2. The owner approves the workshops they trust with `ApproveWorkshop(id, address)`. Only the owner and approved workshops can add `service`, `repair`, `inspection`, `part-swap` or `note` lines.\n")
	b.WriteString("3. Selling? `Transfer(id, buyer)` moves ownership and clears workshop approvals, so the new owner chooses whom to trust.\n")
	b.WriteString("4. Stolen? `ReportStolen(id, text)` puts a warning on every page and blocks transfers until `Recovered(id)`.\n\n")
	b.WriteString("Entries cannot be edited or deleted. Each one records its author, the block height and the time.\n\n")
	b.WriteString("## Latest products\n\n")
	n := 0
	products.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Product)
		b.WriteString(productLine(req, p))
		n++
		return n >= 10
	})
	if n == 0 {
		b.WriteString("_Nothing registered yet._\n")
	}
	res.Write(b.String())
}

func renderProduct(res *mux.ResponseWriter, req *mux.Request) {
	id := req.GetVar("id")
	v := products.Get(id)
	ok := v != nil
	if !ok {
		res.Write("# Unknown product\n\nNo product is registered under this id. If a seller gave you this link, ask them to register it before you pay.\n")
		return
	}
	p := v.(*Product)
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(p.Title) + "\n\n")
	if p.Stolen {
		b.WriteString("> [!CAUTION]\n> **Reported stolen.** Do not buy this item. If it is offered to you, contact the police.\n\n")
	}
	b.WriteString(ufmt.Sprintf("| | |\n|---|---|\n| Tag id | `%s` |\n| Category | %s |\n| Owner | %s |\n| Approved workshops | %d |\n| Log entries | %d |\n| Registered | %s |\n\n",
		p.ID, sanitize.TableCell(p.Category), addrLink(req, "o", p.Owner), p.Servicers.Size(), len(p.Entries), p.Created.UTC().Format("2006-01-02")))
	b.WriteString(buyerChecks(p))
	b.WriteString("## History (newest first)\n\n")
	shown := 0
	for i := len(p.Entries) - 1; i >= 0 && shown < renderEntries; i-- {
		e := p.Entries[i]
		b.WriteString(ufmt.Sprintf("- %s **%s** · %s · block %d · by %s\n  %s\n",
			kindIcon[e.Kind], e.Kind, e.Time.UTC().Format("2006-01-02"), e.Height, authorLabel(p, e), sanitize.InlineText(e.Text)))
		shown++
	}
	if len(p.Entries) > renderEntries {
		b.WriteString(ufmt.Sprintf("\n_%d older entries not shown._\n", len(p.Entries)-renderEntries))
	}
	res.Write(b.String())
}

// buyerChecks turns the log into plain answers a second-hand buyer cares about.
func buyerChecks(p *Product) string {
	var services, repairs, transfers, workshopLines int
	for _, e := range p.Entries {
		switch e.Kind {
		case KindService, KindInspection:
			services++
		case KindRepair, KindPartSwap:
			repairs++
		case KindTransfer:
			transfers++
		}
		if e.Role == RoleWorkshop {
			workshopLines++
		}
	}
	var b strings.Builder
	b.WriteString("## Before you buy\n\n")
	if p.Stolen {
		b.WriteString("- 🚨 Flagged stolen by its owner\n")
	} else {
		b.WriteString("- ✅ Not flagged stolen\n")
	}
	b.WriteString(ufmt.Sprintf("- %d service or inspection entries, %d repairs or part swaps\n", services, repairs))
	b.WriteString(ufmt.Sprintf("- %d previous ownership transfers\n", transfers))
	if workshopLines == 0 {
		b.WriteString("- ⚠️ Every entry was written by an owner: no workshop has signed anything yet\n")
	} else {
		b.WriteString(ufmt.Sprintf("- %d entries written by workshops, not by an owner\n", workshopLines))
	}
	b.WriteString("- Ask the seller to call `Transfer` to your address while you are there: if they cannot, they are not the registered owner\n\n")
	return b.String()
}

func renderOwner(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("addr")
	var b strings.Builder
	b.WriteString("# Products owned by " + sanitize.InlineCode(addr) + "\n\n")
	v := byOwner.Get(addr)
	ok := v != nil
	if !ok || v.(*avl.Tree).Size() == 0 {
		b.WriteString("_None._\n")
		res.Write(b.String())
		return
	}
	v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
		pv := products.Get(id)
		b.WriteString(productLine(req, pv.(*Product)))
		return false
	})
	res.Write(b.String())
}

func renderWorkshop(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("addr")
	var b strings.Builder
	if v := workshops.Get(addr); v != nil {
		w := v.(*Workshop)
		b.WriteString("# " + sanitize.InlineText(w.Name) + "\n\n")
		if w.URL != "" {
			b.WriteString("Website: " + sanitize.InlineText(w.URL) + " (self-declared)\n\n")
		}
	} else {
		b.WriteString("# Workshop " + sanitize.InlineCode(addr) + "\n\n_No profile published._\n\n")
	}
	b.WriteString("Products this address may currently write to:\n\n")
	n := 0
	products.Iterate("", "", func(_ string, pv any) bool {
		p := pv.(*Product)
		if p.Servicers.Has(addr) {
			b.WriteString(productLine(req, p))
			n++
		}
		return n >= 100
	})
	if n == 0 {
		b.WriteString("_None._\n")
	}
	res.Write(b.String())
}

func productLine(req *mux.Request, p *Product) string {
	flag := ""
	if p.Stolen {
		flag = " 🚨 **stolen**"
	}
	return ufmt.Sprintf("- [%s](%s:p/%s) · %s · %d entries%s\n", sanitize.InlineText(p.Title), prefix, p.ID, sanitize.InlineText(p.Category), len(p.Entries), flag)
}

func addrLink(req *mux.Request, kind string, a address) string {
	return ufmt.Sprintf("[%s](%s:%s/%s)", short(a), prefix, kind, a.String())
}

func authorLabel(p *Product, e Entry) string {
	a := e.Author
	if e.Role == RoleWorkshop {
		if v := workshops.Get(a.String()); v != nil {
			return "workshop [" + sanitize.InlineText(v.(*Workshop).Name) + "](" + prefix + ":w/" + a.String() + ")"
		}
		return "workshop " + short(a)
	}
	if a == p.Owner {
		return "owner " + short(a)
	}
	return "previous owner " + short(a)
}
