package portbook

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render exposes the interactive Markdown UI in gnoweb with clickable Adena txlinks.
func Render(path string) string {
	path = strings.Trim(path, "/")

	switch {
	case path == "":
		return renderHome()
	case path == "ports":
		return renderAllPorts()
	case path == "requests":
		return renderAllRequests()
	case strings.HasPrefix(path, "port/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "port/"), 10, 64)
		if err != nil {
			return "# Invalid Port ID\n\n[← Back to PortBook](:)\n"
		}
		return renderPortDetail(id)
	case strings.HasPrefix(path, "request/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "request/"), 10, 64)
		if err != nil {
			return "# Invalid Request ID\n\n[← Back to PortBook](:)\n"
		}
		return renderRequestDetail(id)
	default:
		return "# Smelt PortBook — 404\n\nUnknown route `" + path + "`.\n\n[← Back to PortBook](:)\n"
	}
}

func renderHome() string {
	var b strings.Builder

	b.WriteString("# Smelt PortBook\n\n")
	b.WriteString("**On-Chain Solidity → Native Gno Migration Registry & Community Port Board.**\n\n")
	b.WriteString("Powered by **[Smelt](https://smeltcli.xyz)** (`smelt analyze` · `smelt convert` · `smelt verify` · `smelt deploy`) — *independent community tool for Gno.land.*\n\n")

	// KPI summary
	b.WriteString("| Registered Ports | Open Requests | Community Votes | Unique Contributors |\n")
	b.WriteString("| :---: | :---: | :---: | :---: |\n")
	b.WriteString(ufmt.Sprintf("| **%d** | **%d** | **%d** | **%d** |\n\n",
		nextPortID, openReqCount, totalVotes, contributors.Size()))

	// Quick actions via txlink (Adena 1-click)
	regURL := txlink.NewLink("RegisterPort").
		AddArgs("name", "", "category", "Utility", "sourceURL", "", "solHash", "", "realmPath", "gno.land/r/", "mode", "idiomatic", "cleanFuncs", "1", "totalFuncs", "1", "warns", "0", "holes", "0", "summary", "").
		URL()
	reqURL := txlink.NewLink("RequestPort").
		AddArgs("contractName", "", "category", "DeFi", "sourceURL", "", "notes", "").
		URL()

	b.WriteString(ufmt.Sprintf("**Actions:** [+ Register a Port](%s) · [+ Request a Solidity Contract](%s) · [All Ports](:ports) · [All Requests](:requests)\n\n",
		regURL, reqURL))

	b.WriteString("---\n\n")
	b.WriteString("## Live Transpiled Contracts\n\n")
	b.WriteString(renderPortsTable(10))

	b.WriteString("\n---\n\n")
	b.WriteString("## Community Port Requests\n\n")
	b.WriteString("Vote on which Ethereum/Solidity protocol should be ported to native Gno next:\n\n")
	b.WriteString(renderRequestsTable(10))

	b.WriteString("\n---\n\n")
	b.WriteString("### Built with Smelt\n")
	b.WriteString("- Shared on-chain runtime: [`gno.land/p/nym-smelt001/solrt`](/p/nym-smelt001/solrt)\n")
	b.WriteString("- CLI & Docs: [smeltcli.xyz](https://smeltcli.xyz) · [github.com/aber-dev-crypto/smelt](https://github.com/aber-dev-crypto/smelt)\n")

	return b.String()
}

func renderAllPorts() string {
	var b strings.Builder
	b.WriteString("# Smelt PortBook — All Registered Ports\n\n")
	b.WriteString("[← Home](:) · [Requests Board](:requests)\n\n")
	b.WriteString(renderPortsTable(0))
	return b.String()
}

func renderAllRequests() string {
	var b strings.Builder
	b.WriteString("# Smelt PortBook — Community Port Requests\n\n")
	b.WriteString("[← Home](:) · [Registered Ports](:ports)\n\n")
	b.WriteString(renderRequestsTable(0))
	return b.String()
}

func renderPortsTable(limit int) string {
	if portsByID.Size() == 0 {
		return "_No ports registered yet. Be the first to publish a Solidity → Gno migration!_\n"
	}

	var b strings.Builder
	b.WriteString("| # | Contract | Category | Mode | Deterministic | Live Deployment | Upvotes |\n")
	b.WriteString("| :---: | :--- | :--- | :---: | :---: | :--- | :---: |\n")

	count := 0
	portsByID.ReverseIterate("", "", func(_ string, v interface{}) bool {
		if limit > 0 && count >= limit {
			return true
		}
		p := v.(*PortEntry)
		relRealm := strings.TrimPrefix(p.RealmPath, "gno.land")
		upURL := txlink.NewLink("UpvotePort").AddArgs("portID", strconv.FormatUint(p.ID, 10)).URL()
		b.WriteString(ufmt.Sprintf(
			"| [#%d](:port/%d) | **%s** | %s | `%s` | %d%% (%d/%d) | [`%s`](%s) | %d [▲](%s) |\n",
			p.ID, p.ID, escapeCell(p.Name), escapeCell(p.Category), p.Mode,
			p.DeterministicPct(), p.CleanFuncs, p.TotalFuncs,
			p.RealmPath, relRealm, p.Upvotes, upURL,
		))
		count++
		return false
	})

	return b.String()
}

func renderRequestsTable(limit int) string {
	if requestsByID.Size() == 0 {
		return "_No open requests yet. Submit a Solidity contract you want ported to Gno!_\n"
	}

	var b strings.Builder
	b.WriteString("| # | Solidity Contract | Category | Status | Votes | Action |\n")
	b.WriteString("| :---: | :--- | :--- | :---: | :---: | :---: |\n")

	count := 0
	requestsByID.ReverseIterate("", "", func(_ string, v interface{}) bool {
		if limit > 0 && count >= limit {
			return true
		}
		r := v.(*PortRequest)
		status := "Open"
		action := ufmt.Sprintf("[▲ Vote](%s)", txlink.NewLink("VoteRequest").AddArgs("requestID", strconv.FormatUint(r.ID, 10)).URL())
		if r.FulfilledPortID != 0 {
			status = ufmt.Sprintf("Ported → [#%d](:port/%d)", r.FulfilledPortID, r.FulfilledPortID)
			action = "✓"
		}
		b.WriteString(ufmt.Sprintf(
			"| [#%d](:request/%d) | **%s** | %s | %s | **%d** | %s |\n",
			r.ID, r.ID, escapeCell(r.ContractName), escapeCell(r.Category), status, r.Votes, action,
		))
		count++
		return false
	})

	return b.String()
}

func renderPortDetail(id uint64) string {
	p := GetPort(id)
	if p == nil {
		return "# Port Not Found\n\n[← Back to PortBook](:)\n"
	}

	relRealm := strings.TrimPrefix(p.RealmPath, "gno.land")
	upURL := txlink.NewLink("UpvotePort").AddArgs("portID", strconv.FormatUint(p.ID, 10)).URL()

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Port #%d — %s\n\n", p.ID, p.Name))
	b.WriteString("[← Home](:) · [All Ports](:ports)\n\n")

	if p.Summary != "" {
		b.WriteString("> " + p.Summary + "\n\n")
	}

	b.WriteString("| Field | Value |\n| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| **Live Deployment** | [`%s`](%s) |\n", p.RealmPath, relRealm))
	b.WriteString(ufmt.Sprintf("| **Category** | %s |\n", escapeCell(p.Category)))
	b.WriteString(ufmt.Sprintf("| **Transpile Mode** | `%s` |\n", p.Mode))
	b.WriteString(ufmt.Sprintf("| **Deterministic Score** | **%d%%** (%d/%d clean functions) |\n", p.DeterministicPct(), p.CleanFuncs, p.TotalFuncs))
	b.WriteString(ufmt.Sprintf("| **Analyzer Diagnostics** | %d warns · %d holes |\n", p.Warns, p.Holes))
	if p.SolHash != "" {
		b.WriteString(ufmt.Sprintf("| **Solidity SHA-256** | `%s` |\n", p.SolHash))
	}
	if p.SourceURL != "" {
		b.WriteString(ufmt.Sprintf("| **Solidity Source** | [%s](%s) |\n", p.SourceURL, p.SourceURL))
	}
	b.WriteString(ufmt.Sprintf("| **Author** | `%s` |\n", string(p.Author)))
	b.WriteString(ufmt.Sprintf("| **Block Height** | #%d |\n", p.CreatedAt))
	b.WriteString(ufmt.Sprintf("| **Upvotes** | **%d** ([▲ Upvote this Port](%s)) |\n", p.Upvotes, upURL))

	return b.String()
}

func renderRequestDetail(id uint64) string {
	r := GetRequest(id)
	if r == nil {
		return "# Request Not Found\n\n[← Back to PortBook](:)\n"
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Request #%d — %s\n\n", r.ID, r.ContractName))
	b.WriteString("[← Home](:) · [All Requests](:requests)\n\n")

	if r.Notes != "" {
		b.WriteString("> " + r.Notes + "\n\n")
	}

	b.WriteString("| Field | Value |\n| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| **Category** | %s |\n", escapeCell(r.Category)))
	if r.SourceURL != "" {
		b.WriteString(ufmt.Sprintf("| **Reference Source** | [%s](%s) |\n", r.SourceURL, r.SourceURL))
	}
	b.WriteString(ufmt.Sprintf("| **Requester** | `%s` |\n", string(r.Requester)))
	b.WriteString(ufmt.Sprintf("| **Block Height** | #%d |\n", r.CreatedAt))
	b.WriteString(ufmt.Sprintf("| **Votes** | **%d** |\n", r.Votes))

	if r.FulfilledPortID != 0 {
		b.WriteString(ufmt.Sprintf("| **Status** | Fulfilled by [Port #%d](:port/%d) |\n", r.FulfilledPortID, r.FulfilledPortID))
	} else {
		voteURL := txlink.NewLink("VoteRequest").AddArgs("requestID", strconv.FormatUint(r.ID, 10)).URL()
		fulfillURL := txlink.NewLink("FulfillRequest").AddArgs("requestID", strconv.FormatUint(r.ID, 10), "portID", "").URL()
		b.WriteString(ufmt.Sprintf("| **Status** | Open — [▲ Vote](%s) · [Mark Fulfilled](%s) |\n", voteURL, fulfillURL))
	}

	return b.String()
}

func escapeCell(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}
