package cast

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

var router *mux.Router

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("root/{id}", renderRoot)
}

// Render shows the cast in gnoweb, with wallet action links for every decision.
func Render(path string) string { return router.Render(path) }

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder
	b.WriteString("# Cast\n\n")
	b.WriteString("The characters of Rifloo stories and worlds. A companion realm: it reads Rifloo, keeps its own rules, ")
	b.WriteString("and writes each accepted character's entrance into the story as **its own contributor**, `" + self.String() + "`.\n\n")
	b.WriteString("Open a root's cast at `:root/<id>`, for example [root 1](" + link("root/1") + ").\n\n")
	b.WriteString("## Recently proposed\n\n")
	list := recent(10)
	if len(list) == 0 {
		b.WriteString("_No characters yet._\n")
	}
	for _, c := range list {
		b.WriteString("- **" + sanitize.InlineText(c.Name) + "** in [root " + u64(c.RootID) + "](" + link("root/"+u64(c.RootID)) + ") · " + c.Status + "\n")
	}
	res.Write(b.String())
}

func renderRoot(res *mux.ResponseWriter, req *mux.Request) {
	id, err := parseUint(req.GetVar("id"))
	if err != nil {
		res.Write("# Not found\n")
		return
	}
	if _, ok := readRoot(id); !ok {
		res.Write("# Root not found on Rifloo\n")
		return
	}
	var b strings.Builder
	b.WriteString("# Cast of root " + u64(id) + "\n\n")
	b.WriteString("[Read the story on Rifloo](" + riflooLink("root/"+u64(id)) + ") · ")
	b.WriteString(txlink("Propose a character", "ProposeCharacter", "rootID", u64(id)) + "\n\n")
	for _, status := range []string{StatusAccepted, StatusOpen, StatusDeclined} {
		list := castOf(id, status, 0, 50)
		if len(list) == 0 {
			continue
		}
		b.WriteString("## " + strings.ToUpper(status[:1]) + status[1:] + "\n\n")
		for _, c := range list {
			b.WriteString("### " + sanitize.InlineText(c.Name))
			if c.Role != "" {
				b.WriteString(" · _" + sanitize.InlineText(c.Role) + "_")
			}
			b.WriteString("\n\n" + sanitize.InlineText(c.Bio) + "\n\n")
			b.WriteString("Proposed by `" + c.Proposer.String() + "`")
			switch c.Status {
			case StatusAccepted:
				b.WriteString(" · entered the story in [passage " + u64(c.PassageID) + "](" + riflooLink("p/"+u64(c.PassageID)) + ")")
			case StatusDeclined:
				b.WriteString(" · declined: " + sanitize.InlineText(c.Reason))
			case StatusOpen:
				b.WriteString(" · " + txlink("Accept", "AcceptCharacter", "characterID", u64(c.ID)) +
					" · " + txlink("Decline", "DeclineCharacter", "characterID", u64(c.ID)))
			}
			b.WriteString("\n\n")
		}
	}
	res.Write(b.String())
}

func recent(n int) []*Character {
	list := []*Character{}
	characters.ReverseIterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Character))
		return len(list) >= n
	})
	return list
}

func link(path string) string {
	return "/" + strings.TrimPrefix(pkgPath, "gno.land/") + ":" + path
}

// riflooLink points at the Rifloo realm that lives next to this one (…/rifloo/v1).
func riflooLink(path string) string {
	base := strings.TrimPrefix(pkgPath, "gno.land/")
	base = strings.TrimSuffix(base, "/cast/v1") + "/v1"
	return "/" + base + ":" + path
}

func txlink(label, fn string, args ...string) string {
	q := "/" + strings.TrimPrefix(pkgPath, "gno.land/") + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		q += "&" + args[i] + "=" + args[i+1]
	}
	return "[" + label + "](" + q + ")"
}
