package clockwork_v2

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"

	cw "gno.land/p/g1sg7vrq6fcf7uk0fzl9hw5hn9fwdujy88x8fx20/clockwork"
)

// bigDiagramWidth is the display width of the diagram on its own page; gnoweb
// shrinks it to the content column.
const bigDiagramWidth = 1200

// listLimit caps every list on a page.
const listLimit = 20

const footer = "\n---\n\nBuilt on [Gno.land](https://gno.land). " +
	"Code licensed under the [GNO Network General Public License v6](https://github.com/gnolang/gno/blob/master/LICENSE.md) " +
	"with its Strong Attribution terms.\n"

// Every page link is an absolute gnoweb path: gnoweb on onyx renders relative
// links such as "(:i/1)" as invalid, so a tester could not click them.
// demoWorkflow is the workflow seeded by init, used by the "Try it" block.
const demoWorkflow = "0000001"

const (
	walletURL = "https://chromewebstore.google.com/detail/adena/oefglhbffgfkcpboeackfgdagmlnihnh"
	faucetURL = "https://faucet.gno.land"
	scanURL   = "https://gnoscan.io"
	chainID   = "onyx-1"
)

var (
	router *mux.Router
	base   string // "/r/<addr>/clockwork_v2", the gnoweb path of this realm
)

// home, workflowPath and instancePath return absolute gnoweb links.
func home() string                 { return base }
func workflowPath(id string) string { return base + ":w/" + id }
func instancePath(id string) string { return base + ":i/" + id }

func init() {
	// txlink already knows this realm's gnoweb path; reuse it rather than
	// hard-coding the deploy address.
	base, _, _ = strings.Cut(txlink.NewLink("Render").URL(), "$")
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("w/{id}", renderWorkflow)
	router.HandleFunc("i/{id}", renderInstance)
	router.HandleFunc("i/{id}/svg", renderInstanceDiagram)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# Not found\n\n[Back to the list](" + home() + ")\n" + footer)
	})
}

// Render serves "" (registry), "w/<id>" (workflow), "i/<id>" (instance) and
// "i/<id>/svg" (the instance diagram on its own).
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	res.Write("# Clockwork\n\n")
	res.Write("Workflows as data: declare a state machine once, then run many instances of it on chain. " +
		"Every move is a compare-and-set on the instance version, so two people acting on the same view " +
		"cannot both win; the loser flags the instance for review by its owner.\n\n")

	res.Write("## Try it (2 minutes)\n\n" +
		"You need a computer with Chrome and free test coins; nothing here costs real money.\n\n" +
		"1. Install the [Adena wallet](" + walletURL + "), turn on **Testnet Mode**, choose **Onyx**, " +
		"then get free test coins from the [faucet](" + faucetURL + ").\n" +
		"2. [**Start a handshake**](" + txlink.NewLink("StartInstance").
		AddArgs("workflowID", demoWorkflow, "participantsCSV", "").URL() + "): click **Execute**, " +
		"then **Approve** in Adena.\n" +
		"3. After Approve, reload this page: your instance is the top line of **Started just now** below, " +
		"with your address. Click it.\n" +
		"4. On your instance, click **accept**, then **Execute** and **Approve**. " +
		"Reload: the state is **Accepted**.\n\n")

	res.Write(ufmt.Sprintf("## Started just now (%d)\n\n", instances.Size()))
	instances.ReverseIterateByOffset(0, listLimit, func(id string, v any) bool {
		res.Write(instanceLine(v.(*instanceRec)))
		return false
	})

	res.Write(ufmt.Sprintf("\n## Workflows (%d)\n\n", workflows.Size()))
	workflows.ReverseIterateByOffset(0, listLimit, func(id string, v any) bool {
		wf := v.(*workflowRec)
		res.Write(ufmt.Sprintf("- [%s](%s): %d states, %d transitions\n",
			sanitize.LinkTitle(wf.def.Name), workflowPath(id), len(wf.def.States), len(wf.def.Transitions)))
		return false
	})

	res.Write("\n## Declare your own\n\n")
	res.Write("[Create a workflow](" + txlink.NewLink("CreateWorkflow").
		AddArgs("name", "Review", "statesSpec", "draft, review, published*",
			"transitionsSpec", "submit: draft > review; publish: review > published @owner").URL() + ")" +
		": states are `id`, `id*` (terminal) or `id=Label`; transitions are `name: from > to @role` " +
		"with role owner, participant (default) or any.\n")
	res.Write(footer)
}

func renderWorkflow(res *mux.ResponseWriter, req *mux.Request) {
	id := req.GetVar("id")
	v := workflows.Get(id)
	if v == nil {
		res.Write("# Unknown workflow " + sanitize.InlineText(id) + "\n\n[Back to the list](" + home() + ")\n" + footer)
		return
	}
	wf := v.(*workflowRec)
	res.Write("# Workflow " + sanitize.InlineText(id) + "\n\n[Back to the list](" + home() + ")\n\n")
	res.Write(cw.RenderSVG(wf.def, cw.Instance{}) + "\n\n")
	res.Write(cw.RenderWorkflow(wf.def))
	res.Write("\nDeclared by " + sanitize.InlineText(wf.creator.String()) + "\n\n")
	res.Write("[Start an instance](" + txlink.NewLink("StartInstance").
		AddArgs("workflowID", id, "participantsCSV", "").URL() + ")\n\n")

	res.Write(ufmt.Sprintf("### Instances (%d)\n\n", wf.instances.Size()))
	wf.instances.ReverseIterateByOffset(0, listLimit, func(instID string, _ any) bool {
		if rec, ok := instances.Get(instID).(*instanceRec); ok {
			res.Write(instanceLine(rec))
		}
		return false
	})
	res.Write(footer)
}

func renderInstance(res *mux.ResponseWriter, req *mux.Request) {
	id := req.GetVar("id")
	v := instances.Get(id)
	if v == nil {
		res.Write("# Unknown instance " + sanitize.InlineText(id) + "\n\n[Back to the list](" + home() + ")\n" + footer)
		return
	}
	rec := v.(*instanceRec)
	wfv := workflows.Get(rec.inst.Workflow)
	if wfv == nil {
		res.Write("# Instance " + sanitize.InlineText(id) + "\n\nIts workflow is missing.\n" + footer)
		return
	}
	wf := wfv.(*workflowRec)
	res.Write("# Clockwork instance\n\n[Back to the list](" + home() + ") | [Workflow](" + workflowPath(wf.def.ID) + ")" +
		" | [Diagram only](" + instancePath(rec.inst.ID) + "/svg)\n\n")
	res.Write(cw.RenderSVG(wf.def, rec.inst) + "\n\n")
	res.Write(cw.RenderInstance(wf.def, rec.inst, ""))
	res.Write(proofLinks(rec.inst))
	res.Write("\n[Back to the list](" + home() + ")\n")
	res.Write(footer)
}

func renderInstanceDiagram(res *mux.ResponseWriter, req *mux.Request) {
	id := req.GetVar("id")
	rec, ok := instances.Get(id).(*instanceRec)
	if !ok {
		res.Write("# Unknown instance " + sanitize.InlineText(id) + "\n\n[Back to the list](" + home() + ")\n" + footer)
		return
	}
	wf, ok := workflows.Get(rec.inst.Workflow).(*workflowRec)
	if !ok {
		res.Write("# Instance " + sanitize.InlineText(id) + "\n\nIts workflow is missing.\n" + footer)
		return
	}
	res.Write("# " + sanitize.InlineText(wf.def.Name) + ", instance " + rec.inst.ID + "\n\n" +
		"[Back to the instance](" + instancePath(rec.inst.ID) + ") | [Workflow](" + workflowPath(wf.def.ID) + ")\n\n")
	res.Write(cw.RenderSVGWidth(wf.def, rec.inst, bigDiagramWidth) + "\n\n")
	state := "**" + sanitize.InlineText(rec.inst.State) + "**, version " + strconv.Itoa(int(rec.inst.Version))
	if rec.inst.NeedsReview {
		state += ", needs review by its owner"
	}
	res.Write("Now in " + state + ".\n\n" +
		"How to read it: columns follow the steps from the initial state; " +
		"the ringed box is the current state (a dashed ring means it needs review), " +
		"the copper arrow is the last transition taken, and a double border marks a final state.\n")
	res.Write(footer)
}

func instanceLine(rec *instanceRec) string {
	flag := ""
	if rec.inst.NeedsReview {
		flag = " (needs review)"
	}
	name := rec.inst.Workflow
	if v := workflows.Get(rec.inst.Workflow); v != nil {
		name = v.(*workflowRec).def.Name
	}
	started := ""
	if len(rec.inst.Log) > 0 {
		started = ", block " + strconv.FormatInt(rec.inst.Log[0].Height, 10)
	}
	return "- [" + rec.inst.ID + "](" + instancePath(rec.inst.ID) + "): " + sanitize.InlineText(name) +
		", state **" + sanitize.InlineText(rec.inst.State) + "**, v" +
		strconv.Itoa(int(rec.inst.Version)) + flag +
		", started by " + shortAddr(rec.inst.Owner) + started + "\n"
}

// shortAddr shortens a bech32 address to its first 6 and last 4 characters,
// as on the instance log.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// proofLinks lists one GnoScan block link per log row, so a tester can open
// the block that holds each of their transactions without copying anything.
func proofLinks(in cw.Instance) string {
	if len(in.Log) == 0 {
		return ""
	}
	out := "\n### On GnoScan\n\n"
	for _, e := range in.Log {
		out += ufmt.Sprintf("- v%d: [block %d](%s/block/%d?chainId=%s), by %s\n",
			int(e.Version), e.Height, scanURL, e.Height, chainID, shortAddr(e.Caller))
	}
	return out + "\nSend back the address of this page: it names your address and the blocks of your moves.\n"
}
