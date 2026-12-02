package cartograph

import (
	"net/url"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g1svdvf043npqdw4ecqap2qvyqx7dfet7uzlywpk/cartograph"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("node", renderNode)
	router.HandleFunc("node/*", renderNode)
	router.HandleFunc("graph", renderGraph)
}

// Render serves the gnoweb Markdown views for the Cartograph Dependency Atlas.
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	kindFilter := strings.TrimSpace(req.Query.Get("kind"))

	var realmCount, pkgCount int
	riskCounts := map[string]int{
		cartograph.BadgePure:             0,
		cartograph.BadgeReadOnly:         0,
		cartograph.BadgeStateful:         0,
		cartograph.BadgeTreasuryCritical: 0,
	}

	filtered := make([]*cartograph.Node, 0, nodes.Size())
	nodes.Iterate("", "", func(_ string, v any) bool {
		n := v.(*cartograph.Node)
		if n.Kind == cartograph.KindRealm {
			realmCount++
		} else {
			pkgCount++
		}
		_, badge := cartograph.RiskScore(*n)
		riskCounts[badge]++

		if kindFilter == "" || n.Kind == kindFilter {
			filtered = append(filtered, n)
		}
		return false
	})

	// Sort newest-updated first, breaking ties lexicographically by path.
	sort.Sort(nodesByHeightDesc(filtered))

	res.Write("# Cartograph — Gno Dependency Atlas\n\n")
	res.Write("On-chain dependency graph, surface risk profiler, and transitive blast-radius explorer for `gno.land` realms & packages.\n\n")
	res.Write(ufmt.Sprintf(
		"**Navigation:** [Atlas Home](%s) · [Ecosystem Graph](%s:graph) · Filter: [All (%d)](%s) · [Realms (%d)](%s?kind=realm) · [Packages (%d)](%s?kind=package)\n\n",
		realmPath, realmPath, totalIndexed, realmPath, realmCount, realmPath, pkgCount, realmPath,
	))

	// Atlas KPIs
	res.Write("## Atlas KPIs\n\n")
	kpiTable := mdtable.Table{
		Headers: []string{"Metric", "Value"},
	}
	kpiTable.Append([]string{"Total Indexed Nodes", strconv.Itoa(totalIndexed)})
	kpiTable.Append([]string{"Realms / Packages", ufmt.Sprintf("%d realms / %d packages", realmCount, pkgCount)})
	kpiTable.Append([]string{"Total Dependency Edges", strconv.Itoa(totalEdges)})
	kpiTable.Append([]string{"Last Sync Height", strconv.FormatInt(lastSyncHeight, 10)})
	res.Write(kpiTable.String())
	res.Write("\n")

	// Most Imported Core Packages
	res.Write("## Most Imported Core Packages\n\n")
	hubs := make([]hubEntry, 0, reverseDeps.Size())
	reverseDeps.Iterate("", "", func(pkgPath string, v any) bool {
		depTree := v.(*avl.Tree)
		hubs = append(hubs, hubEntry{path: pkgPath, count: depTree.Size()})
		return false
	})
	sort.Sort(hubsByCountDesc(hubs))
	if len(hubs) == 0 {
		res.Write("_No dependency edges indexed yet._\n\n")
	} else {
		limit := len(hubs)
		if limit > 5 {
			limit = 5
		}
		hubTable := mdtable.Table{
			Headers: []string{"Rank", "Target Path", "Direct Dependents"},
		}
		for i := 0; i < limit; i++ {
			h := hubs[i]
			hubTable.Append([]string{
				"#" + strconv.Itoa(i+1),
				nodeLink(h.path),
				strconv.Itoa(h.count),
			})
		}
		res.Write(hubTable.String())
		res.Write("\n")
	}

	// Risk Breakdown Table
	res.Write("## Surface Risk Breakdown\n\n")
	riskTable := mdtable.Table{
		Headers: []string{"Risk Badge", "Node Count", "Surface Profile"},
	}
	riskTable.Append([]string{cartograph.BadgePure, strconv.Itoa(riskCounts[cartograph.BadgePure]), "Stateless pure package, no banker"})
	riskTable.Append([]string{cartograph.BadgeReadOnly, strconv.Itoa(riskCounts[cartograph.BadgeReadOnly]), "Read-only realm or render surface"})
	riskTable.Append([]string{cartograph.BadgeStateful, strconv.Itoa(riskCounts[cartograph.BadgeStateful]), "Mutating crossing entrypoints (cur realm)"})
	riskTable.Append([]string{cartograph.BadgeTreasuryCritical, strconv.Itoa(riskCounts[cartograph.BadgeTreasuryCritical]), "Uses Banker / coin custody surface"})
	res.Write(riskTable.String())
	res.Write("\n")

	// Indexed Nodes Table
	heading := "## Indexed Nodes"
	if kindFilter != "" {
		heading = ufmt.Sprintf("## Indexed Nodes (`kind=%s`)", kindFilter)
	}
	res.Write(heading + "\n\n")
	if len(filtered) == 0 {
		res.Write("_No matching nodes indexed._\n")
		return
	}

	nodeTable := mdtable.Table{
		Headers: []string{"Path", "Kind", "Category", "Risk", "Imports", "Dependents", "Endorsements", "Height"},
	}
	for _, n := range filtered {
		score, badge := cartograph.RiskScore(*n)
		depCount := len(GetDirectDependents(n.Path))
		endCount := GetEndorsements(n.Path)
		nodeTable.Append([]string{
			nodeLink(n.Path),
			n.Kind,
			emptyFallback(n.Category, "-"),
			ufmt.Sprintf("%s (%d)", badge, score),
			strconv.Itoa(len(n.Imports)),
			strconv.Itoa(depCount),
			strconv.Itoa(endCount),
			strconv.FormatInt(n.UpdatedHeight, 10),
		})
	}
	res.Write(nodeTable.String())
}

func renderNode(res *mux.ResponseWriter, req *mux.Request) {
	targetPath := strings.TrimSpace(req.Query.Get("path"))
	if targetPath == "" {
		rawVar := req.GetVar("*")
		if unescaped, err := url.PathUnescape(rawVar); err == nil && unescaped != "" {
			targetPath = unescaped
		} else {
			targetPath = rawVar
		}
	}
	targetPath = strings.TrimSpace(targetPath)

	res.Write(ufmt.Sprintf("[← Back to Atlas](%s) · [Ecosystem Graph](%s:graph)\n\n", realmPath, realmPath))

	if targetPath == "" {
		res.Write("# Node Not Specified\n\nProvide `?path=gno.land/...` or `:node/<pkgPath>`.\n")
		return
	}

	node, ok := GetNode(targetPath)
	if !ok {
		res.Write(ufmt.Sprintf("# Node Not Found: `%s`\n\n", targetPath))
		directDeps := GetDirectDependents(targetPath)
		if len(directDeps) > 0 {
			res.Write("This path is not yet indexed directly, but is imported by:\n\n")
			for _, d := range directDeps {
				res.Write("- " + nodeLink(d) + "\n")
			}
		} else {
			res.Write("This path is not yet registered in Cartograph.\n")
		}
		return
	}

	score, badge := cartograph.RiskScore(node)
	directDeps := GetDirectDependents(node.Path)
	blastRadius := GetBlastRadius(node.Path)
	hasCycle := cartograph.HasCycle(buildForwardAdjMap(), node.Path)
	endCount := GetEndorsements(node.Path)

	res.Write(ufmt.Sprintf("# `%s`\n\n", node.Path))
	if node.Summary != "" {
		res.Write("> " + node.Summary + "\n\n")
	}

	res.Write(ufmt.Sprintf(
		"**Kind:** `%s` · **Category:** `%s` · **Risk:** `%s` (Score `%d`) · **Endorsements:** `%d` · **Updated Height:** `%d`\n\n",
		node.Kind, emptyFallback(node.Category, "general"), badge, score, endCount, node.UpdatedHeight,
	))

	// Surface Profile
	res.Write("## Crossing & Banker Surface\n\n")
	surfTable := mdtable.Table{
		Headers: []string{"Property", "Value"},
	}
	surfTable.Append([]string{"Exports Count", strconv.Itoa(node.ExportsCount)})
	surfTable.Append([]string{"Crossing Entrypoints", strconv.Itoa(node.CrossingCount)})
	surfTable.Append([]string{"Uses Banker", strconv.FormatBool(node.UsesBanker)})
	surfTable.Append([]string{"Has Render()", strconv.FormatBool(node.HasRender)})
	surfTable.Append([]string{"Cycle Detected", strconv.FormatBool(hasCycle)})
	res.Write(surfTable.String())
	res.Write("\n")

	// SVG Dependency Diagram
	res.Write("## Dependency Diagram\n\n")
	res.Write(cartograph.RenderDependencyMarkdown(node, node.Imports, blastRadius))
	res.Write("\n\n")

	// Direct Imports
	res.Write(ufmt.Sprintf("## Direct Imports (%d)\n\n", len(node.Imports)))
	if len(node.Imports) == 0 {
		res.Write("_No external gno.land imports._\n\n")
	} else {
		for _, imp := range node.Imports {
			res.Write("- " + nodeLink(imp) + "\n")
		}
		res.Write("\n")
	}

	// Direct Dependents
	res.Write(ufmt.Sprintf("## Direct Dependents (%d)\n\n", len(directDeps)))
	if len(directDeps) == 0 {
		res.Write("_No direct dependents indexed._\n\n")
	} else {
		for _, dep := range directDeps {
			res.Write("- " + nodeLink(dep) + "\n")
		}
		res.Write("\n")
	}

	// Transitive Blast Radius
	res.Write(ufmt.Sprintf("## Transitive Blast Radius (%d Total Impacted)\n\n", len(blastRadius)))
	if len(blastRadius) == 0 {
		res.Write("_Zero downstream blast radius._\n\n")
	} else {
		for _, b := range blastRadius {
			res.Write("- " + nodeLink(b) + "\n")
		}
		res.Write("\n")
	}
}

func renderGraph(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(ufmt.Sprintf("[← Back to Atlas](%s)\n\n", realmPath))
	res.Write("# Ecosystem Dependency Graph\n\n")
	res.Write(ufmt.Sprintf("**Nodes:** %d · **Edges:** %d · **Last Sync Height:** %d\n\n", totalIndexed, totalEdges, lastSyncHeight))

	if nodes.Size() == 0 {
		res.Write("_No nodes indexed yet._\n")
		return
	}

	res.Write("## Adjacency Matrix\n\n")
	matrix := mdtable.Table{
		Headers: []string{"Node", "Risk Badge", "Direct Imports", "Blast Radius"},
	}

	var mermaid strings.Builder
	mermaid.WriteString("```mermaid\nflowchart LR\n")

	idMap := make(map[string]string)
	idx := 0
	getID := func(p string) string {
		if id, exists := idMap[p]; exists {
			return id
		}
		idx++
		id := "n" + strconv.Itoa(idx)
		idMap[p] = id
		return id
	}

	nodes.Iterate("", "", func(_ string, v any) bool {
		n := v.(*cartograph.Node)
		_, badge := cartograph.RiskScore(*n)
		blast := GetBlastRadius(n.Path)

		impLabel := "none"
		if len(n.Imports) > 0 {
			impLabel = strings.Join(n.Imports, ", ")
		}

		matrix.Append([]string{
			nodeLink(n.Path),
			badge,
			impLabel,
			strconv.Itoa(len(blast)),
		})

		fromID := getID(n.Path)
		mermaid.WriteString(ufmt.Sprintf("  %s[\"%s\"]\n", fromID, strings.TrimPrefix(n.Path, "gno.land/")))
		for _, imp := range n.Imports {
			toID := getID(imp)
			mermaid.WriteString(ufmt.Sprintf("  %s[\"%s\"]\n", toID, strings.TrimPrefix(imp, "gno.land/")))
			mermaid.WriteString(ufmt.Sprintf("  %s --> %s\n", fromID, toID))
		}
		return false
	})

	mermaid.WriteString("```\n")

	res.Write(matrix.String())
	res.Write("\n## Topology (Mermaid)\n\n")
	res.Write(mermaid.String())
}

func nodeLink(pkgPath string) string {
	return ufmt.Sprintf("[%s](%s:node/%s)", pkgPath, realmPath, pkgPath)
}

func emptyFallback(val, fallback string) string {
	if val == "" {
		return fallback
	}
	return val
}

type nodesByHeightDesc []*cartograph.Node

func (s nodesByHeightDesc) Len() int { return len(s) }
func (s nodesByHeightDesc) Less(i, j int) bool {
	if s[i].UpdatedHeight != s[j].UpdatedHeight {
		return s[i].UpdatedHeight > s[j].UpdatedHeight
	}
	return s[i].Path < s[j].Path
}
func (s nodesByHeightDesc) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

type hubEntry struct {
	path  string
	count int
}

type hubsByCountDesc []hubEntry

func (s hubsByCountDesc) Len() int { return len(s) }
func (s hubsByCountDesc) Less(i, j int) bool {
	if s[i].count != s[j].count {
		return s[i].count > s[j].count
	}
	return s[i].path < s[j].path
}
func (s hubsByCountDesc) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
