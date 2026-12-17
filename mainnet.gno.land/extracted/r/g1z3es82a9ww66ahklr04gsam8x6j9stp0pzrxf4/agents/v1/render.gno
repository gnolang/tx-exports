package agents

import (
	"strconv"
	"strings"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/a2a/v1"
)

const hexDigits = "0123456789abcdef"

func quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20:
			b.WriteString(`\u00`)
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func cell(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch c := s[i]; c {
		case '|', '[', ']', '(', ')', '<', '>', '`', '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case '\n', '\r':
			b.WriteByte(' ')
		default:
			b.WriteByte(c)
		}
	}
	return b.String()
}

const pageSize = 20

// shortID abbreviates addresses and namespace segments of package paths.
func shortID(id string) string {
	parts := strings.Split(id, "/")
	for i, p := range parts {
		if len(p) > 16 {
			parts[i] = p[:6] + "…" + p[len(p)-4:]
		}
	}
	return strings.Join(parts, "/")
}

// uriLink renders a validated URI as a link, or as escaped text when it holds
// bytes that could end the link destination.
func uriLink(uri string) string {
	dest := uri
	if strings.HasPrefix(uri, "gno.land/") {
		dest = strings.TrimPrefix(uri, "gno.land")
	}
	if strings.ContainsAny(dest, "<>\\") {
		return cell(uri)
	}
	return "[" + cell(uri) + "](<" + dest + ">)"
}

func Render(path string) string {
	page := 1
	if i := strings.Index(path, "?"); i >= 0 {
		q := path[i+1:]
		path = path[:i]
		if strings.HasPrefix(q, "page=") {
			if n, err := strconv.Atoi(q[5:]); err == nil && n > 1 {
				page = n
			}
		}
	}
	if path == "" {
		return renderList(page)
	}
	if a := get(path); a != nil {
		return profile(path, a)
	}
	for _, suffix := range []string{"/registration.json", "/registration"} {
		if strings.HasSuffix(path, suffix) {
			id := strings.TrimSuffix(path, suffix)
			a := get(id)
			if a == nil {
				break
			}
			if suffix == "/registration" {
				return registrationPage(id, a)
			}
			return registration(id, a)
		}
	}
	return "agent not found"
}

// navFooter links to the list (omitted on the list itself) and to Behalf.
func navFooter(list bool) string {
	s := "\n---\n\n"
	if list {
		s += "[Agents](" + selfWeb + ") · "
	}
	return s + "[Behalf overview](" + a2a.WebPath(BehalfPath) + ")\n"
}

// eachAgent visits agents in bucket order, then registration order, until f
// returns true.
func eachAgent(f func(id string, a *agent) bool) {
	for _, m := range agents {
		for id, v := range m {
			if f(id, decode(v)) {
				return
			}
		}
	}
}

func renderList(page int) string {
	var b strings.Builder
	b.WriteString("# Agents\n\nAgents that pay through Behalf grants or get paid by them. Paid and earned count captured holds; refusals are payments Behalf denied.\n\n")
	b.WriteString("| agent | kind | paid (GNOT) | earned (GNOT) | actions | refused |\n|---|---|---|---|---|---|\n")
	shown, more, skip := 0, false, (page-1)*pageSize
	eachAgent(func(k string, a *agent) bool {
		if skip > 0 {
			skip--
			return false
		}
		if shown == pageSize {
			more = true
			return true
		}
		shown++
		label := a.name
		if label == "" {
			label = shortID(k)
		}
		kind := "user"
		if strings.HasPrefix(k, "gno.land/") {
			kind = "realm"
		}
		b.WriteString("| [" + a2a.Escape(label) + "](" + ProfileLink(k) + ") | " + kind + " | " +
			a2a.GNOT(a.volume) + " | " + a2a.GNOT(a.earnedVolume) + " | " + strconv.Itoa(a.actions) + " | " +
			strconv.Itoa(a.denied) + " |\n")
		return false
	})
	if more {
		b.WriteString("\n[next page](?page=" + strconv.Itoa(page+1) + ")\n")
	}
	b.WriteString(navFooter(false))
	return b.String()
}

func profile(id string, a *agent) string {
	var b strings.Builder
	name := a.name
	if name == "" {
		name = shortID(id)
	}
	b.WriteString("# " + a2a.Escape(name) + "\n\n")
	b.WriteString("- id: `" + id + "`\n")
	if a.repo != "" {
		b.WriteString("- built from: `" + a.repo + "`\n")
		if a.card != "" {
			b.WriteString("- card: " + uriLink(a.card) + "\n")
		}
		b.WriteString("- registration: [page](" + ProfileLink(id) + "/registration) · [JSON](" + ProfileLink(id) + "/registration.json)\n")
		if a.resets > 0 {
			b.WriteString("- stats reset " + strconv.Itoa(a.resets) + " times by a new build\n")
		}
	} else {
		b.WriteString("- not registered: stats come from its Behalf grants only\n")
	}
	b.WriteString("\n## Track record\n\n| | count | GNOT |\n|---|---|---|\n")
	b.WriteString("| **Paid** (captured, as payer) | " + strconv.Itoa(a.captured) + " | " + a2a.GNOT(a.volume) + " |\n")
	b.WriteString("| **Earned** (captured, as payee) | " + strconv.Itoa(a.earned) + " | " + a2a.GNOT(a.earnedVolume) + " |\n")
	if a.actions > 0 {
		b.WriteString("\n| activity as payer | count |\n|---|---|\n")
		for _, r := range []struct {
			k string
			v int
		}{
			{"actions", a.actions}, {"distinct payees paid", a.peerCount()}, {"voided", a.voided},
			{"reclaimed", a.reclaimed}, {"approved", a.approved}, {"rejected", a.rejected},
			{"delegated", a.delegated}, {"refused", a.denied},
		} {
			b.WriteString("| " + r.k + " | " + strconv.Itoa(r.v) + " |\n")
		}
		if a.denied > 0 {
			b.WriteString("\n| refusal reason | count |\n|---|---|\n")
			for i, r := range reasons {
				if a.byReason[i] > 0 {
					b.WriteString("| `" + r + "` | " + strconv.Itoa(a.byReason[i]) + " |\n")
				}
			}
		}
	}
	b.WriteString("\nRaw JSON: `Stats(\"" + id + "\")`.\n")
	b.WriteString(navFooter(true))
	return b.String()
}

func registrationPage(id string, a *agent) string {
	var b strings.Builder
	b.WriteString("# " + a2a.Escape(a.name) + " registration\n\n")
	b.WriteString("ERC-8004 registration file (`registration-v1`). Machine clients read [registration.json](" +
		ProfileLink(id) + "/registration.json).\n\n")
	b.WriteString("| field | value |\n|---|---|\n")
	b.WriteString("| name | " + a2a.Escape(a.name) + " |\n")
	b.WriteString("| description | Behalf agent `" + id + "` built from `" + a.repo + "` |\n")
	b.WriteString("| x402 support | yes |\n| active | yes |\n")
	b.WriteString("\n| service | endpoint |\n|---|---|\n")
	svcs := parseServices(a.services)
	if len(svcs) == 0 {
		b.WriteString("| none | |\n")
	}
	for _, s := range svcs {
		b.WriteString("| " + s.name + " | " + uriLink(s.endpoint) + " |\n")
	}
	b.WriteString("\n[Back to profile](" + ProfileLink(id) + ")\n")
	return b.String()
}

func registration(id string, a *agent) string {
	var b strings.Builder
	b.WriteString(`{"type":"https://eips.ethereum.org/EIPS/eip-8004#registration-v1","name":` + quote(a.name))
	b.WriteString(`,"description":` + quote("Behalf agent "+id+" built from "+a.repo))
	b.WriteString(`,"services":[`)
	for i, s := range parseServices(a.services) {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"name":` + quote(s.name) + `,"endpoint":` + quote(s.endpoint) + "}")
	}
	b.WriteString(`],"x402Support":true,"active":true,"registrations":[]}`)
	return b.String()
}
