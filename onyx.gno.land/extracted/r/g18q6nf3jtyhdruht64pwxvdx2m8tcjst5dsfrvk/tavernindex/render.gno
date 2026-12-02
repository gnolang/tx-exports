package tavernindex

import (
	"bytes"
	"strconv"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// BaseURL is the realm's own path. Update it at deploy time to the
// deployed address path (r/<g1-address>/tavernindex).
const BaseURL = "/r/g18q6nf3jtyhdruht64pwxvdx2m8tcjst5dsfrvk/tavernindex"

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", homeHandler)
	router.HandleFunc("category/{slug}", categoryHandler)
	router.HandleFunc("project/{id}", projectHandler)
}

func Render(path string) string {
	return router.Render(path)
}

func homeHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer

	b.WriteString("# Tavern Index\n\n")
	b.WriteString("An on-chain index of Gno.land projects. One name, one entry: " +
		"project names are unique here, so what you find is what exists.\n\n")
	b.WriteString(ufmt.Sprintf("[Register your project](%s$help&func=RegisterProject)\n\n", BaseURL))
	b.WriteString(ufmt.Sprintf("%d projects indexed so far.\n\n", len(projects)))

	b.WriteString("## Categories\n\n")
	for _, c := range categories {
		b.WriteString(ufmt.Sprintf("- [%s](%s:category/%s) (%d)\n",
			c.Label, BaseURL, c.Slug, CategoryCount(c.Slug)))
	}

	b.WriteString("\n## Latest additions\n\n")
	latest := LatestProjects(10)
	if len(latest) == 0 {
		b.WriteString("Nothing registered yet. Be the first.\n")
	}
	for _, p := range latest {
		label, _ := categoryLabel(p.Category)
		b.WriteString(ufmt.Sprintf("- [%s](%s:project/%d) - %s (%s, %d recommendations)\n",
			p.Name, BaseURL, p.ID, p.Description, label, p.Recommends))
	}

	res.Write(b.String())
}

func categoryHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	slug := req.GetVar("slug")
	label, ok := categoryLabel(slug)
	if !ok {
		b.WriteString("# Unknown category\n\n[Back to the index](" + BaseURL + ")\n")
		res.Write(b.String())
		return
	}

	b.WriteString(ufmt.Sprintf("# %s\n\n", label))
	list := ProjectsInCategory(slug)
	if len(list) == 0 {
		b.WriteString("No projects in this category yet.\n\n")
	}
	for _, p := range list {
		b.WriteString(ufmt.Sprintf("- [%s](%s:project/%d) - %s (%d recommendations)\n",
			p.Name, BaseURL, p.ID, p.Description, p.Recommends))
	}
	b.WriteString("\n[Back to the index](" + BaseURL + ")\n")

	res.Write(b.String())
}

func projectHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	id, err := strconv.Atoi(req.GetVar("id"))
	if err != nil || id < 0 || id >= len(projects) {
		b.WriteString("# No such project\n\n[Back to the index](" + BaseURL + ")\n")
		res.Write(b.String())
		return
	}
	p := projects[id]
	label, _ := categoryLabel(p.Category)

	b.WriteString(ufmt.Sprintf("# %s\n\n", p.Name))
	b.WriteString(ufmt.Sprintf("%s\n\n", p.Description))
	b.WriteString(ufmt.Sprintf("- Category: [%s](%s:category/%s)\n", label, BaseURL, p.Category))
	b.WriteString(ufmt.Sprintf("- Link: %s\n", p.Link))
	b.WriteString(ufmt.Sprintf("- Registered by: %s\n", p.Author.String()))
	b.WriteString(ufmt.Sprintf("- Recommendations: %d\n\n", p.Recommends))
	b.WriteString(ufmt.Sprintf("[Recommend this project](%s$help&func=Recommend&id=%d)\n\n", BaseURL, p.ID))
	b.WriteString("[Back to the index](" + BaseURL + ")\n")

	res.Write(b.String())
}
