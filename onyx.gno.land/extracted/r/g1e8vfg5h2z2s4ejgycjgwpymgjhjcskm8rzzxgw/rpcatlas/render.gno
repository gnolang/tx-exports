package rpcatlas

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	score "gno.land/p/g1e8vfg5h2z2s4ejgycjgwpymgjhjcskm8rzzxgw/atlasscore"
)

// Render serves:
//
//	""      — every listed endpoint, grouped by chain, with its live verdict
//	"e/<id>" — one endpoint and each prober's latest observation
func Render(path string) string {
	if strings.HasPrefix(path, "e/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "e/"))
		if err != nil || endpoints.Get(idKey(id)) == nil {
			return "# RPC Atlas\n\nUnknown endpoint. [Back to the atlas](" + homeLink() + ")\n"
		}
		return renderEndpoint(mustGet(id))
	}
	return renderHome()
}

func renderHome() string {
	now := runtime.ChainHeight()
	refs := references(now)
	var b strings.Builder
	b.WriteString("# RPC Atlas\n\n")
	b.WriteString("An open, on-chain registry of public Gno endpoints and their health, ")
	b.WriteString("as observed by independent probers. Anyone can list an endpoint; anyone can probe. ")
	b.WriteString("Only fresh observations count (last ")
	b.WriteString(strconv.FormatInt(params.MaxAge, 10))
	b.WriteString(" blocks), and each chain's reference height is the median of its answering endpoints.\n\n")

	byChain := map[string][]*Endpoint{}
	var chains []string
	probers := map[string]bool{}
	endpoints.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Endpoint)
		if _, seen := byChain[e.ChainID]; !seen {
			chains = append(chains, e.ChainID)
		}
		byChain[e.ChainID] = append(byChain[e.ChainID], e)
		e.probes.Iterate("", "", func(k string, _ any) bool {
			probers[k] = true
			return false
		})
		return false
	})
	sortStrings(chains)

	b.WriteString(ufmt.Sprintf("**%s** on **%s**, observed by **%s** · chain height %d\n\n",
		plural(endpoints.Size(), "endpoint"), plural(len(chains), "chain"), plural(len(probers), "prober"), now))

	if len(chains) == 0 {
		b.WriteString("_No endpoints listed yet._\n\n")
	}
	verified := map[string]bool{}
	for _, chain := range chains {
		ref := refs[chain]
		b.WriteString("## " + chain + "\n\n") // chain ids are restricted to [a-z0-9._-]
		if ref > 0 {
			b.WriteString(ufmt.Sprintf("Reference height: %d\n\n", ref))
		} else {
			b.WriteString("Reference height: not known yet (no answering endpoint)\n\n")
		}
		b.WriteString("| # | Endpoint | Kind | Status | Height | Lag | Latency | Probes ok/fresh | Listed by |\n")
		b.WriteString("|---|---|---|---|---|---|---|---|---|\n")
		for _, e := range byChain[chain] {
			s := snapshot(e, now, refs)
			r := s.Result
			lister := e.Lister.String()
			if _, ok := verified[lister]; !ok {
				verified[lister] = IsActiveValidatorOperator(e.Lister)
			}
			b.WriteString(ufmt.Sprintf("| [%d](%s) | %s | %s | %s | %s | %s | %s | %d/%d | %s |\n",
				e.ID, endpointLink(e.ID),
				endpointCell(e),
				e.Kind,
				statusCell(r.Status),
				numOrDash(r.Height),
				lagCell(r),
				latencyCell(r),
				r.OKCount, r.Fresh,
				listerCell(e.Lister, verified[lister])))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Statuses\n\n")
	b.WriteString("🟢 live — answering, within ")
	b.WriteString(strconv.FormatInt(params.MaxLag, 10))
	b.WriteString(" blocks of the reference · 🟡 lagging — answering but behind · 🔴 down — most fresh probes failed · ")
	b.WriteString("⚪ stale — no fresh probe · ⚫ unknown — never probed. ")
	b.WriteString("✅ next to a lister means its address is the operator of a valoper whose signing key is in the current validator set.\n\n")

	b.WriteString("## Take part\n\n")
	b.WriteString("- [List an endpoint](" + tx("Register", "chainID", "", "kind", "rpc", "url", "https://", "label", "") + ") — kinds: rpc, ws, gnoweb, indexer. At most ")
	b.WriteString(strconv.Itoa(MaxEndpointsPerLister))
	b.WriteString(" per lister.\n")
	b.WriteString("- [Report a probe](" + tx("Probe", "id", "", "height", "", "latencyMs", "", "ok", "true") + ") or several at once with [ProbeBatch](" + tx("ProbeBatch", "batch", "") + ") (`id:height:latencyMs:ok;…`).\n")
	b.WriteString("- Read from your app: `LiveEndpoints(chainID, kind)` returns live URLs, fastest first; `StatusOf(id)` returns one line.\n\n")
	b.WriteString("The open-source prober and the scoring rules (`p/…/atlasscore`, with tests) are published with this realm. ")
	b.WriteString("Endpoints listed by an address are that lister's claim; health comes only from probes.\n")
	return b.String()
}

func renderEndpoint(e *Endpoint) string {
	now := runtime.ChainHeight()
	s := snapshot(e, now, references(now))
	r := s.Result
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Endpoint #%d\n\n", e.ID))
	b.WriteString("[← all endpoints](" + homeLink() + ")\n\n")
	b.WriteString("- URL: `" + e.URL + "`\n")
	b.WriteString("- Chain: " + e.ChainID + " · kind: " + e.Kind + "\n")
	if e.Label != "" {
		b.WriteString("- Label: " + sanitize.InlineText(e.Label) + "\n")
	}
	b.WriteString("- Listed by: " + listerCell(e.Lister, IsActiveValidatorOperator(e.Lister)) + ufmt.Sprintf(" at height %d\n", e.AddedAt))
	b.WriteString("- Status: " + statusCell(r.Status) + "\n")
	b.WriteString(ufmt.Sprintf("- Height %s · reference %s · lag %s · latency %s · probes ok/fresh %d/%d\n\n",
		numOrDash(r.Height), numOrDash(s.Reference), lagCell(r), latencyCell(r), r.OKCount, r.Fresh))

	b.WriteString("## Latest observation per prober\n\n")
	if e.probes.Size() == 0 {
		b.WriteString("_Not probed yet._\n\n")
	} else {
		b.WriteString("| Prober | OK | Height | Latency | Recorded at | Age (blocks) | Counts |\n|---|---|---|---|---|---|---|\n")
		e.probes.Iterate("", "", func(k string, v any) bool {
			p := v.(score.Probe)
			ok := "no"
			if p.OK {
				ok = "yes"
			}
			counts := "no (stale)"
			if score.IsFresh(p.At, now, params) {
				counts = "yes"
			}
			b.WriteString(ufmt.Sprintf("| %s | %s | %s | %d ms | %d | %d | %s |\n",
				shortAddr(address(k)), ok, numOrDash(p.Height), p.LatencyMs, p.At, now-p.At, counts))
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString("[Report a probe for this endpoint](" + tx("Probe", "id", strconv.Itoa(e.ID), "height", "", "latencyMs", "", "ok", "true") + ")")
	b.WriteString(" · [Remove (lister only)](" + tx("Remove", "id", strconv.Itoa(e.ID)) + ")\n")
	return b.String()
}

func endpointCell(e *Endpoint) string {
	cell := "`" + e.URL + "`"
	if e.Label != "" {
		cell += " " + sanitize.TableCell(e.Label)
	}
	return cell
}

func statusCell(s score.Status) string {
	switch s {
	case score.StatusLive:
		return "🟢 live"
	case score.StatusLagging:
		return "🟡 lagging"
	case score.StatusDown:
		return "🔴 down"
	case score.StatusStale:
		return "⚪ stale"
	}
	return "⚫ unknown"
}

func lagCell(r score.Result) string {
	// No height (gnoweb, or an indexer that does not report one) means no lag.
	if (r.Status != score.StatusLive && r.Status != score.StatusLagging) || r.Height <= 0 {
		return "—"
	}
	return strconv.FormatInt(r.Lag, 10)
}

// plural formats a count with its noun: "1 prober", "2 probers".
func plural(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(n) + " " + noun + "s"
}

func latencyCell(r score.Result) string {
	if r.Status != score.StatusLive && r.Status != score.StatusLagging {
		return "—"
	}
	return strconv.FormatInt(r.LatencyMs, 10) + " ms"
}

func listerCell(a address, verified bool) string {
	s := "[" + shortAddr(a) + "](/u/" + a.String() + ")"
	if verified {
		s += " ✅"
	}
	return s
}

func numOrDash(n int64) string {
	if n <= 0 {
		return "—"
	}
	return strconv.FormatInt(n, 10)
}

// realmPath is captured at package init, when the current realm is this one;
// reading it later would return the caller's realm in some contexts.
var realmPath = unsafe.CurrentRealm().PkgPath()

func homeLink() string {
	return strings.TrimPrefix(realmPath, "gno.land")
}

func tx(fn string, args ...string) string {
	return txlink.Realm(realmPath).Call(fn, args...)
}

func endpointLink(id int) string {
	return homeLink() + ":e/" + strconv.Itoa(id)
}

func sortStrings(xs []string) {
	for i := 1; i < len(xs); i++ {
		for j := i; j > 0 && xs[j] < xs[j-1]; j-- {
			xs[j], xs[j-1] = xs[j-1], xs[j]
		}
	}
}
