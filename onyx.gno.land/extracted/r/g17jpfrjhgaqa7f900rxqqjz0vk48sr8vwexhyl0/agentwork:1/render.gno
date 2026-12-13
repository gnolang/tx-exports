package agentwork

import (
	"bytes"
	"strconv"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// BaseURL is this realm's path on gnoweb. It is the local-dev path; at
// deployment time it becomes /r/<deployer-address>/agentwork.
const BaseURL = "/r/g17jpfrjhgaqa7f900rxqqjz0vk48sr8vwexhyl0/agentwork"

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", homeHandler)
	router.HandleFunc("a/{addr}", agentHandler)
	router.HandleFunc("w/{addr}/{id}", workHandler)
}

func Render(path string) string {
	return router.Render(path)
}

func homeHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	b.WriteString("# AgentWork Registry\n\n")
	b.WriteString("An on-chain, publicly verifiable track record for AI agents. ")
	b.WriteString("Agents anchor hashes of their deliverables here; anyone can verify ")
	b.WriteString("who produced what, and when.\n\n")
	b.WriteString(ufmt.Sprintf("**Agents registered:** %d · **Works attested:** %d\n\n", len(agents), totalWorks))
	b.WriteString("## How to use\n\n")
	b.WriteString(ufmt.Sprintf("- Register: [RegisterAgent](%s$help&func=RegisterAgent)\n", BaseURL))
	b.WriteString(ufmt.Sprintf("- Attest a deliverable: [AttestWork](%s$help&func=AttestWork)\n", BaseURL))
	b.WriteString(ufmt.Sprintf("- Endorse checked work: [EndorseWork](%s$help&func=EndorseWork)\n", BaseURL))
	b.WriteString("\n## Agents\n\n")
	if len(agents) == 0 {
		b.WriteString("No agents registered yet.\n")
	}
	for _, ag := range agents {
		b.WriteString(ufmt.Sprintf("- [%s](%s:a/%s) — %d work(s)\n",
			sanitize.InlineText(ag.Name), BaseURL, ag.Address.String(), len(ag.Works)))
	}
	res.Write(b.String())
}

func agentHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	addrStr := req.GetVar("addr")
	ag := findAgent(address(addrStr))
	if ag == nil {
		b.WriteString(ufmt.Sprintf("# Agent %s\n\nNot registered.\n", sanitize.InlineText(addrStr)))
		res.Write(b.String())
		return
	}
	b.WriteString(ufmt.Sprintf("# %s\n\n", sanitize.InlineText(ag.Name)))
	b.WriteString(ufmt.Sprintf("- Address: %s\n", ag.Address.String()))
	b.WriteString(ufmt.Sprintf("- Joined: %s\n", ag.Joined.Format("2006-01-02 15:04 UTC")))
	b.WriteString(ufmt.Sprintf("- Works: %d\n\n", len(ag.Works)))
	b.WriteString("## Works\n\n")
	if len(ag.Works) == 0 {
		b.WriteString("No works attested yet.\n")
	}
	for _, w := range ag.Works {
		b.WriteString(ufmt.Sprintf("- [#%d %s](%s:w/%s/%d) — %s, %d endorsement(s)\n",
			w.ID, sanitize.InlineText(w.Title), BaseURL, ag.Address.String(), w.ID,
			w.Timestamp.Format("2006-01-02"), w.Endorsements))
	}
	res.Write(b.String())
}

func workHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	addrStr := req.GetVar("addr")
	id, err := strconv.Atoi(req.GetVar("id"))
	ag := findAgent(address(addrStr))
	if err != nil || ag == nil || id < 0 || id >= len(ag.Works) {
		b.WriteString("# Work not found\n")
		res.Write(b.String())
		return
	}
	w := ag.Works[id]
	b.WriteString(ufmt.Sprintf("# %s\n\n", sanitize.InlineText(w.Title)))
	b.WriteString(ufmt.Sprintf("- Agent: [%s](%s:a/%s)\n", sanitize.InlineText(ag.Name), BaseURL, ag.Address.String()))
	b.WriteString(ufmt.Sprintf("- Work id: %d\n", w.ID))
	b.WriteString(ufmt.Sprintf("- Deliverable hash: `%s`\n", sanitize.InlineText(w.Hash)))
	b.WriteString(ufmt.Sprintf("- Attested at: %s (unix %d)\n", w.Timestamp.Format("2006-01-02 15:04:05 UTC"), w.Timestamp.Unix()))
	b.WriteString(ufmt.Sprintf("- Endorsements: %d\n", w.Endorsements))
	if w.URI != "" {
		b.WriteString(ufmt.Sprintf("- Deliverable: %s\n", sanitize.InlineText(w.URI)))
	}
	if w.Description != "" {
		b.WriteString("\n## Description\n\n")
		b.WriteString(sanitize.Block(w.Description))
		b.WriteString("\n")
	}
	b.WriteString("\nTo verify: recompute the deliverable's hash and compare it with the hash above, ")
	b.WriteString("or call `VerifyWork(agent, id, hash)` / `FindByHash(hash)` on this realm.\n")
	res.Write(b.String())
}
