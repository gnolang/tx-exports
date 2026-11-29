package backstage

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

var webPath string // e.g. "/r/nym-scottof001/backstage/v0"

func init() {
	webPath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// ontabWeb is the gnoweb path of the OnTab realm this demo builds on.
const ontabWeb = "/r/nym-scottof001/ontab/v0"

func Render(path string) string {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("{slug}", renderClub)
	return r.Render(path)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString("# Backstage\n\n")
	sb.WriteString("**Creator memberships powered by [OnTab](" + ontabWeb + ").** Subscribe to a creator's OnTab plan and you can post on their wall. Walls are public to read; posting is members only.\n\n")
	sb.WriteString("## Clubs (" + strconv.Itoa(len(order)) + ")\n\n")
	if len(order) == 0 {
		sb.WriteString("No clubs yet.\n")
	}
	for _, v := range ListClubs(0, 50) {
		sb.WriteString("- [" + sanitize.InlineText(v.Title) + "](" + webPath + ":" + v.Slug + "): " +
			count(v.Members, "active member") + ", " + count(v.Posts, "post") + "\n")
	}
	res.Write(sb.String())
}

func renderClub(res *mux.ResponseWriter, req *mux.Request) {
	c := get(req.GetVar("slug"))
	if c == nil {
		res.Write("# Club not found\n\n[All clubs](" + webPath + ")\n")
		return
	}
	v := c.view()
	planLink := ontabWeb + ":plan/" + strconv.FormatUint(c.planID, 10)

	var sb strings.Builder
	sb.WriteString("# " + sanitize.InlineText(c.title) + "\n\n")
	if c.bio != "" {
		sb.WriteString(sanitize.Block(c.bio) + "\n\n")
	}
	sb.WriteString("Membership: [" + sanitize.InlineText(v.PlanName) + "](" + planLink + ") on OnTab · " +
		count(v.Members, "active member") + " · creator " + c.creator.String() + "\n\n")

	sb.WriteString("## Wall\n\n")
	if len(c.posts) == 0 {
		sb.WriteString("Nothing posted yet.\n\n")
	}
	for i, p := range c.posts {
		if i == 20 {
			break
		}
		who := p.author.String()
		if p.byCreator {
			who = "**creator**"
		}
		sb.WriteString("> " + sanitize.InlineText(p.body) + "\n>\n> " + who + "\n\n")
	}

	sb.WriteString("## Post (members only)\n\n")
	sb.WriteString("<gno-form exec=\"Post\">\n")
	sb.WriteString("<gno-input name=\"slug\" value=\"" + c.slug + "\" readonly=\"true\" placeholder=\"Club\" />\n")
	sb.WriteString("<gno-textarea name=\"body\" rows=\"3\" placeholder=\"Say hi to the club (max 280 characters)\" />\n")
	sb.WriteString("</gno-form>\n\n")
	sb.WriteString("[All clubs](" + webPath + ")\n")
	res.Write(sb.String())
}

// count formats n with a singular or plural noun, e.g. "1 post", "3 posts".
func count(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(n) + " " + noun + "s"
}
