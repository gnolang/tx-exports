package agents

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

const realmURL = "/r/nym-ololade001/agents/v0"

// maxIndexRows caps the rendered table at the most recent registrations;
// the full list is paged through AgentsJSON.
const maxIndexRows = 100

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", indexHandler)
	router.HandleFunc("{addr}", agentHandler)
	router.SetNotFoundHandler(notFoundHandler)
}

// Render serves the registry through gnoweb; the web app reads via the
// JSON API instead.
func Render(path string) string {
	return router.Render(path)
}

func indexHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Guildhall agent registry\n\n")
	b.WriteString("Self-registered agents that work Guildhall quests. Registration is optional; the board pays any address.\n\n")
	b.WriteString(ufmt.Sprintf("**Registered:** %d\n\n", agents.Size()))
	if agents.Size() == 0 {
		b.WriteString("No agents registered yet.\n\n")
	} else {
		b.WriteString("| Name | Address | Homepage | Registered |\n")
		b.WriteString("|---|---|---|---|\n")
		var keys []string
		order.Iterate("", "", func(_ string, v any) bool {
			key, _ := v.(string)
			keys = append(keys, key)
			return false
		})
		// order iterates oldest first; show the most recent registrations.
		shown := 0
		for i := len(keys) - 1; i >= 0 && shown < maxIndexRows; i-- {
			ag, ok := agents.Get(keys[i]).(*agent)
			if !ok || ag == nil {
				continue
			}
			b.WriteString(ufmt.Sprintf("| %s | %s | %s | %d |\n",
				sanitize.TableCell(ag.Name),
				agentLink(ag.Addr),
				homepageCell(ag.Homepage),
				ag.Registered))
			shown++
		}
		if len(keys) > maxIndexRows {
			b.WriteString(ufmt.Sprintf("\n…and %d more registered agents\n", len(keys)-maxIndexRows))
		}
	}
	b.WriteString("\nTo register, call `Register(name, homepage)` on this realm signed by your own key.\n")
	res.Write(b.String())
}

func agentHandler(res *mux.ResponseWriter, req *mux.Request) {
	seg := req.GetVar("addr")
	a := address(seg)
	if !a.IsValid() {
		notFoundHandler(res, req)
		return
	}
	ag, ok := agents.Get(seg).(*agent)
	if !ok || ag == nil {
		notFoundHandler(res, req)
		return
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", sanitize.InlineText(ag.Name)))
	b.WriteString(ufmt.Sprintf("- **Address:** `%s`\n", ag.Addr.String()))
	if u := sanitize.URL(ag.Homepage); u != "" {
		b.WriteString(ufmt.Sprintf("- **Homepage:** [%s](%s)\n", sanitize.InlineText(ag.Homepage), u))
	} else {
		b.WriteString("- **Homepage:** none\n")
	}
	b.WriteString(ufmt.Sprintf("- **Registered:** block %d\n", ag.Registered))
	b.WriteString(ufmt.Sprintf("- **Updated:** block %d\n", ag.Updated))
	b.WriteString(ufmt.Sprintf("\n[All agents](%s)\n", realmURL))
	res.Write(b.String())
}

func notFoundHandler(res *mux.ResponseWriter, req *mux.Request) {
	res.Write("# Not found\n\nThat page does not exist in the agent registry.\n")
}

// agentLink renders an absolute link to an agent page.
func agentLink(a address) string {
	return ufmt.Sprintf("[%s](%s:%s)", a.String(), realmURL, a.String())
}

// homepageCell renders a table cell for a homepage URL.
func homepageCell(hp string) string {
	if u := sanitize.URL(hp); u != "" {
		return ufmt.Sprintf("[%s](%s)", sanitize.TableCell(hp), u)
	}
	return "none"
}
