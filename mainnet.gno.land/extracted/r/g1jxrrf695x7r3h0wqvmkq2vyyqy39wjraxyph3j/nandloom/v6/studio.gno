package nandloom

import (
	"encoding/base64"
	"strconv"
	"strings"

	nl "gno.land/p/g1jxrrf695x7r3h0wqvmkq2vyyqy39wjraxyph3j/nandloom/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
	core "gno.land/r/g1jxrrf695x7r3h0wqvmkq2vyyqy39wjraxyph3j/nandloom/v2"
)

const (
	v3PathPrefix = "/r/g1jxrrf695x7r3h0wqvmkq2vyyqy39wjraxyph3j/nandloom/v6"
	v2RealmPath  = "gno.land/r/g1jxrrf695x7r3h0wqvmkq2vyyqy39wjraxyph3j/nandloom/v2"
	webBenchURL  = "https://nandloom.pages.dev"
)

// Cross-realm delegation so external realms and RPC clients can target v3 directly.
func EvalChip(slug, bits string) string {
	return core.EvalChip(slug, bits)
}

func VerifyExternal(challengeID, netlist string) string {
	return core.VerifyExternal(challengeID, netlist)
}

func GetChipInfo(slug string) (challengeID, title, author string, nands, depth, reuses int, ok bool) {
	return core.GetChipInfo(slug)
}

func SnapshotJSON() string {
	return core.SnapshotJSON()
}

// Render serves the studio gnoweb interface backed live by r/nandloom/v2.
func Render(path string) string {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("chip/{slug}", renderChip)
	r.HandleFunc("challenge/{id}", renderChallenge)
	r.HandleFunc("sandbox", renderSandbox)
	r.HandleFunc("chips", renderChips)
	r.HandleFunc("leaderboard", renderLeaderboard)
	r.HandleFunc("submit", renderSubmit)
	r.SetNotFoundHandler(renderNotFound)
	return r.Render(path)
}

func linkTo(sub string) string {
	if sub == "" {
		return v3PathPrefix
	}
	return v3PathPrefix + ":" + sub
}

func shortAddr(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-5:]
}

func renderNav(active string) string {
	var b strings.Builder
	btn := func(id, sub, label string) {
		variant := "outline"
		if id == active {
			variant = "success"
		}
		b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="%s" variant="%s" /> `, linkTo(sub), label, variant))
	}
	btn("home", "", "Studio")
	btn("sandbox", "sandbox", "Sandbox")
	btn("chips", "chips", "Registry")
	btn("leaderboard", "leaderboard", "Leaderboard")
	btn("submit", "submit", "Submit")
	b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Web Companion" variant="outline" />`, webBenchURL))
	b.WriteString("\n\n")
	return b.String()
}

// recolorSVG maps legacy emerald/amber SVG palette to the Cobalt Silicon Foundry palette.
func recolorSVG(raw string) string {
	repl := []string{
		"#0b1120", "#0d0f12",
		"#111c33", "#15181e",
		"#162036", "#171b24",
		"#1e293b", "#232833",
		"#10b981", "#1d5bff",
		"#064e3b", "#132347",
		"#6ee7b7", "#93c5fd",
		"#f59e0b", "#38bdf8",
		"#292014", "#112233",
		"#fbbf24", "#7dd3fc",
		"#fef3c7", "#e0f2fe",
	}
	out := raw
	for i := 0; i < len(repl); i += 2 {
		out = strings.ReplaceAll(out, repl[i], repl[i+1])
	}
	return out
}

func encodeSVGMarkdown(alt, rawSVG string) string {
	if rawSVG == "" {
		return ""
	}
	b64 := base64.StdEncoding.EncodeToString([]byte(rawSVG))
	return ufmt.Sprintf("![%s](data:image/svg+xml;base64,%s)", alt, b64)
}

func studioSchematic(title string, cc *nl.CompiledCircuit, tr *nl.Trace) string {
	raw := nl.RenderSchematicRawSVG(title, cc, tr)
	return encodeSVGMarkdown(title, recolorSVG(raw))
}

func studioWaveform(title string, cc *nl.CompiledCircuit, spec nl.ChallengeSpec, maxSamples int) string {
	raw := nl.RenderWaveformRawSVG(title, cc, spec, maxSamples)
	return encodeSVGMarkdown(title, recolorSVG(raw))
}

// renderHeroPlateSVG renders a bespoke Precision Silicon Foundry hero plate in pure Gno SVG.
func renderHeroPlateSVG(chipCount, reuseCount, bestAdderNANDs, bestAdderDepth int) string {
	recStr := "60 NANDs"
	if bestAdderNANDs > 0 {
		recStr = ufmt.Sprintf("%d NANDs / depth %d", bestAdderNANDs, bestAdderDepth)
	}
	raw := ufmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 248" width="960" height="248">
<defs>
  <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
    <stop offset="0%%" stop-color="#0d0f12"/>
    <stop offset="100%%" stop-color="#151922"/>
  </linearGradient>
  <linearGradient id="die" x1="0" y1="0" x2="1" y2="1">
    <stop offset="0%%" stop-color="#1a2438"/>
    <stop offset="100%%" stop-color="#0f1522"/>
  </linearGradient>
</defs>
<rect width="960" height="248" rx="16" fill="url(#bg)"/>
<rect x="0.5" y="0.5" width="959" height="247" rx="15.5" fill="none" stroke="#242a36"/>
<g transform="translate(610,28)">
  <rect x="0" y="0" width="310" height="192" rx="12" fill="url(#die)" stroke="#2d3b59" stroke-width="1.5"/>
  <rect x="20" y="20" width="270" height="152" rx="6" fill="#0d111a" stroke="#1d5bff" stroke-opacity="0.45"/>
  <g stroke="#e2b857" stroke-width="2" stroke-linecap="round">
    <line x1="40" y1="0" x2="40" y2="12"/><line x1="70" y1="0" x2="70" y2="12"/><line x1="100" y1="0" x2="100" y2="12"/>
    <line x1="130" y1="0" x2="130" y2="12"/><line x1="160" y1="0" x2="160" y2="12"/><line x1="190" y1="0" x2="190" y2="12"/>
    <line x1="220" y1="0" x2="220" y2="12"/><line x1="250" y1="0" x2="250" y2="12"/>
    <line x1="40" y1="180" x2="40" y2="192"/><line x1="70" y1="180" x2="70" y2="192"/><line x1="100" y1="180" x2="100" y2="192"/>
    <line x1="130" y1="180" x2="130" y2="192"/><line x1="160" y1="180" x2="160" y2="192"/><line x1="190" y1="180" x2="190" y2="192"/>
    <line x1="220" y1="180" x2="220" y2="192"/><line x1="250" y1="180" x2="250" y2="192"/>
  </g>
  <g fill="none" stroke="#1d5bff" stroke-width="1.8" stroke-opacity="0.9">
    <path d="M 38 56 H 104 V 88 H 180"/>
    <path d="M 38 96 H 136 V 126 H 264"/>
    <path d="M 38 136 H 96 V 104 H 222"/>
  </g>
  <g fill="none" stroke="#38bdf8" stroke-width="1.4" stroke-opacity="0.85">
    <path d="M 180 56 H 264 V 88"/>
    <path d="M 122 56 V 144 H 264"/>
  </g>
  <rect x="96" y="46" width="52" height="30" rx="4" fill="#132347" stroke="#38bdf8"/>
  <rect x="172" y="76" width="56" height="32" rx="4" fill="#132347" stroke="#1d5bff"/>
  <rect x="112" y="114" width="52" height="30" rx="4" fill="#161b26" stroke="#475569"/>
  <circle cx="104" cy="88" r="3" fill="#38bdf8"/>
  <circle cx="180" cy="88" r="3" fill="#1d5bff"/>
  <circle cx="222" cy="104" r="3" fill="#38bdf8"/>
</g>
<rect x="40" y="38" width="12" height="12" rx="3" fill="#1d5bff"/>
<text x="62" y="49" fill="#f7f8fa" font-family="ui-sans-serif,system-ui,sans-serif" font-size="16" font-weight="700" letter-spacing="-0.3">Nandloom</text>
<text x="40" y="106" fill="#ffffff" font-family="ui-sans-serif,system-ui,sans-serif" font-size="38" font-weight="700" letter-spacing="-1.2">Build silicon from one gate.</text>
<text x="40" y="140" fill="#9aa3b2" font-family="ui-sans-serif,system-ui,sans-serif" font-size="15">Universal NAND logic compiled, verified, and rendered live inside GnoVM.</text>
<line x1="40" y1="176" x2="565" y2="176" stroke="#242a36"/>
<text x="40" y="206" fill="#ffffff" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="13" font-weight="600">%d chips</text>
<text x="136" y="206" fill="#60a5fa" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="13" font-weight="600">4-bit record: %s</text>
<text x="456" y="206" fill="#9aa3b2" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="13">%d reuses</text>
</svg>`, chipCount, recStr, reuseCount)
	return encodeSVGMarkdown("Nandloom — Build silicon from one gate", raw)
}

// Minimal deterministic parser for core.SnapshotJSON()
type snapChallenge struct {
	ID, Title, Difficulty, BestSlug, BestAuthor string
	ParNANDs, ParDepth, BestNANDs, BestDepth    int
	Inputs, Outputs                             int
}

type snapChip struct {
	Slug, ChallengeID, Title, Notes, Author, Netlist string
	BlockHeight, NANDs, Depth, Modules, Reuses       int
	Imports                                          []string
	AST                                              *nl.Circuit
	Compiled                                         *nl.CompiledCircuit
}

type snapBuilder struct {
	Address                        string
	Chips, Records, Reuses, Solved int
}

type liveState struct {
	TotalChips   int
	TotalReuses  int
	Challenges   []snapChallenge
	ChallengeMap map[string]snapChallenge
	Specs        map[string]nl.ChallengeSpec
	Chips        []*snapChip
	ChipMap      map[string]*snapChip
	Builders     []snapBuilder
}

func loadLiveState(compileSlug string) *liveState {
	st := &liveState{
		ChallengeMap: make(map[string]snapChallenge),
		Specs:        make(map[string]nl.ChallengeSpec),
		ChipMap:      make(map[string]*snapChip),
	}
	specs := nl.DefaultChallenges()
	for i := 0; i < len(specs); i++ {
		st.Specs[specs[i].ID] = specs[i]
	}

	raw := core.SnapshotJSON()
	st.TotalChips = jsonIntField(raw, `"total_chips":`)
	st.TotalReuses = jsonIntField(raw, `"total_reuses":`)

	chArr := extractArray(raw, `"challenges":[`)
	for _, obj := range splitObjects(chArr) {
		id := jsonStrField(obj, `"id":`)
		sp := st.Specs[id]
		sc := snapChallenge{
			ID:         id,
			Title:      jsonStrField(obj, `"title":`),
			Difficulty: jsonStrField(obj, `"difficulty":`),
			ParNANDs:   jsonIntField(obj, `"par_nands":`),
			ParDepth:   jsonIntField(obj, `"par_depth":`),
			BestSlug:   jsonStrField(obj, `"best_slug":`),
			BestNANDs:  jsonIntField(obj, `"best_nands":`),
			BestDepth:  jsonIntField(obj, `"best_depth":`),
			BestAuthor: jsonStrField(obj, `"best_author":`),
			Inputs:     len(sp.Inputs),
			Outputs:    len(sp.Outputs),
		}
		st.Challenges = append(st.Challenges, sc)
		st.ChallengeMap[id] = sc
	}

	chipArr := extractArray(raw, `"chips":[`)
	var rawChips []*snapChip
	for _, obj := range splitObjects(chipArr) {
		c := &snapChip{
			Slug:        jsonStrField(obj, `"slug":`),
			ChallengeID: jsonStrField(obj, `"challenge_id":`),
			Title:       jsonStrField(obj, `"title":`),
			Notes:       jsonStrField(obj, `"notes":`),
			Author:      jsonStrField(obj, `"author":`),
			Netlist:     jsonStrField(obj, `"netlist":`),
			BlockHeight: jsonIntField(obj, `"block_height":`),
			NANDs:       jsonIntField(obj, `"nands":`),
			Depth:       jsonIntField(obj, `"depth":`),
			Modules:     jsonIntField(obj, `"modules":`),
			Reuses:      jsonIntField(obj, `"reuses":`),
		}
		rawChips = append(rawChips, c)
	}

	// Parse ASTs for all chips (fast), then compile only targetSlug if specified.
	for _, c := range rawChips {
		if ast, err := nl.Parse(c.Netlist); err == nil {
			c.AST = ast
		}
		st.ChipMap[c.Slug] = c
		st.Chips = append(st.Chips, c)
	}
	resolve := func(slug string) (*nl.Circuit, bool) {
		if c, ok := st.ChipMap[slug]; ok && c.AST != nil {
			return c.AST, true
		}
		return nil, false
	}
	if compileSlug != "" {
		if c, ok := st.ChipMap[compileSlug]; ok && c.AST != nil {
			if cc, err := nl.Compile(c.AST, resolve); err == nil {
				c.Compiled = cc
				c.Imports = cc.ImportedChips
			}
		}
	}

	bArr := extractArray(raw, `"builders":[`)
	for _, obj := range splitObjects(bArr) {
		st.Builders = append(st.Builders, snapBuilder{
			Address: jsonStrField(obj, `"address":`),
			Chips:   jsonIntField(obj, `"chips":`),
			Records: jsonIntField(obj, `"records":`),
			Reuses:  jsonIntField(obj, `"reuses":`),
			Solved:  jsonIntField(obj, `"solved":`),
		})
	}
	return st
}

func defaultDemoBits(spec nl.ChallengeSpec) string {
	switch spec.ID {
	case "adder4":
		return "111100001"
	case "full_adder":
		return "111"
	case "half_adder":
		return "11"
	case "mux2":
		return "101"
	default:
		if len(spec.Vectors) > 0 {
			return nl.FormatBits(spec.Vectors[len(spec.Vectors)-1].In)
		}
		return strings.Repeat("1", len(spec.Inputs))
	}
}

func flipBit(bits string, idx int) string {
	buf := []byte(bits)
	if idx >= 0 && idx < len(buf) {
		if buf[idx] == '1' {
			buf[idx] = '0'
		} else {
			buf[idx] = '1'
		}
	}
	return string(buf)
}

func cleanTierLabel(raw string) string {
	if idx := strings.Index(raw, "·"); idx >= 0 {
		return strings.TrimSpace(raw[idx+len("·"):])
	}
	return raw
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	st := loadLiveState("")
	adderCh := st.ChallengeMap["adder4"]
	if adderCh.BestSlug != "" {
		if entry, ok := st.ChipMap[adderCh.BestSlug]; ok && entry.AST != nil {
			resolve := func(slug string) (*nl.Circuit, bool) {
				if c, ok := st.ChipMap[slug]; ok && c.AST != nil {
					return c.AST, true
				}
				return nil, false
			}
			if cc, err := nl.Compile(entry.AST, resolve); err == nil {
				entry.Compiled = cc
			}
		}
	}

	var b strings.Builder
	b.WriteString(renderHeroPlateSVG(st.TotalChips, st.TotalReuses, adderCh.BestNANDs, adderCh.BestDepth) + "\n\n")
	b.WriteString(renderNav("home"))

	if adderCh.BestSlug != "" {
		if entry, ok := st.ChipMap[adderCh.BestSlug]; ok && entry.Compiled != nil {
			spec := st.Specs["adder4"]
			demoBits := defaultDemoBits(spec)
			if tr, err := nl.EvalBits(entry.Compiled, demoBits); err == nil {
				b.WriteString("## Live 4-Bit Ripple Carry Adder Specimen\n\n")
				b.WriteString(ufmt.Sprintf("Active record `%s` (%d NANDs, depth %d) evaluated on `15 + 0 + 1 = 16` inside GnoVM.\n\n",
					entry.Slug, entry.NANDs, entry.Depth))
				b.WriteString(studioSchematic(entry.Slug+" "+entry.Title, entry.Compiled, tr) + "\n\n")
				b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Toggle Input Pins" variant="success" /> `, linkTo("chip/"+entry.Slug+"?in="+demoBits)))
				b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Open Challenge" variant="outline" />`, linkTo("challenge/adder4")))
				b.WriteString("\n\n")
			}
		}
	}

	b.WriteString("## Challenge Ladder\n\n")
	b.WriteString("Sub-chip imports flatten recursively to primitive NAND gates before scoring, keeping area and depth honest.\n\n")
	b.WriteString("| Tier | Challenge | Pins | Par | Record | Holder | Open |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	for _, ch := range st.Challenges {
		rec := "-"
		holder := "-"
		if ch.BestSlug != "" {
			rec = ufmt.Sprintf("[%s](%s) (**%d** / %d)", ch.BestSlug, linkTo("chip/"+ch.BestSlug), ch.BestNANDs, ch.BestDepth)
			holder = "`" + shortAddr(ch.BestAuthor) + "`"
		}
		b.WriteString(ufmt.Sprintf("| %s | **%s** | %d in / %d out | %d / %d | %s | %s | [Challenge](%s) / [Sandbox](%s) |\n",
			sanitize.TableCell(cleanTierLabel(ch.Difficulty)),
			sanitize.TableCell(ch.Title),
			ch.Inputs, ch.Outputs,
			ch.ParNANDs, ch.ParDepth,
			rec, holder,
			linkTo("challenge/"+ch.ID),
			linkTo("sandbox?challenge="+ch.ID)))
	}

	b.WriteString("\n## Architecture\n\n")
	b.WriteString("<gno-columns>\n")
	b.WriteString("**Zero-wallet simulation**\n\n")
	b.WriteString("Every pin button and sandbox form runs directly inside GnoVM `Render(path)` without a wallet or gas.\n")
	b.WriteString("|||\n")
	b.WriteString("**Cross-realm silicon**\n\n")
	b.WriteString("This presentation realm (`v3`) reads live state from `r/nandloom/v2` and compiles via pure `p/nandloom/v0`.\n")
	b.WriteString("</gno-columns>\n")

	res.Write(b.String())
}

func renderChip(res *mux.ResponseWriter, req *mux.Request) {
	slug := req.GetVar("slug")
	st := loadLiveState(slug)
	entry, ok := st.ChipMap[slug]
	if !ok || entry.Compiled == nil {
		renderNotFound(res, req)
		return
	}
	spec := st.Specs[entry.ChallengeID]
	ch := st.ChallengeMap[entry.ChallengeID]

	bits := strings.TrimSpace(req.Query.Get("in"))
	if bits == "" {
		bits = defaultDemoBits(spec)
	}
	tr, err := nl.EvalBits(entry.Compiled, bits)
	if err != nil {
		bits = defaultDemoBits(spec)
		tr, _ = nl.EvalBits(entry.Compiled, bits)
	}

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s (`%s`)\n\n", sanitize.InlineText(entry.Title), entry.Slug))
	b.WriteString(renderNav("chips"))

	status := "Verified chip"
	if ch.BestSlug == entry.Slug {
		status = "Active challenge record"
	}
	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Status | **%s** |\n", status))
	b.WriteString(ufmt.Sprintf("| Challenge | [%s](%s) |\n", sanitize.TableCell(spec.Title), linkTo("challenge/"+spec.ID)))
	b.WriteString(ufmt.Sprintf("| Area / Depth | **%d NANDs** / depth **%d** |\n", entry.NANDs, entry.Depth))
	b.WriteString(ufmt.Sprintf("| Reused by | %d chips |\n", entry.Reuses))
	b.WriteString(ufmt.Sprintf("| Author | `%s` (block %d) |\n\n", shortAddr(entry.Author), entry.BlockHeight))

	if entry.Notes != "" {
		b.WriteString(sanitize.InlineText(entry.Notes) + "\n\n")
	}

	view := strings.TrimSpace(req.Query.Get("view"))
	schVar := "success"
	wavVar := "outline"
	if view == "waveform" {
		schVar = "outline"
		wavVar = "success"
	}
	b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Schematic" variant="%s" /> `, linkTo("chip/"+entry.Slug+"?in="+bits), schVar))
	b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Oscilloscope Waveform" variant="%s" />`, linkTo("chip/"+entry.Slug+"?in="+bits+"&view=waveform"), wavVar))
	b.WriteString("\n\n")

	if view == "waveform" {
		b.WriteString("## Oscilloscope Waveform\n\n")
		b.WriteString(studioWaveform(entry.Slug+" timing trace", entry.Compiled, spec, 6) + "\n\n")
	} else {
		b.WriteString("## Live Schematic\n\n")
		b.WriteString(studioSchematic(entry.Slug+" "+entry.Title, entry.Compiled, tr) + "\n\n")
	}

	b.WriteString("### Toggle Input Pins\n\n")
	for i := 0; i < len(entry.AST.Inputs); i++ {
		pin := entry.AST.Inputs[i]
		curBit := "0"
		variant := "outline"
		if tr != nil && tr.InputVals[i] {
			curBit = "1"
			variant = "success"
		}
		flipped := flipBit(bits, i)
		b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="%s=%s" variant="%s" /> `,
			linkTo("chip/"+entry.Slug+"?in="+flipped), pin, curBit, variant))
	}
	b.WriteString("\n\n")
	if tr != nil {
		b.WriteString(ufmt.Sprintf("Input `%s` produces output `%s`.\n\n", nl.FormatBits(tr.InputVals), nl.FormatBits(tr.OutputVals)))
	}

	b.WriteString("## Netlist Source\n\n```text\n" + entry.Netlist + "\n```\n\n")
	b.WriteString("## Pure-Gno Export\n\n```go\n" + nl.ExportGno(entry.Slug, entry.Compiled) + "```\n")
	res.Write(b.String())
}

func renderChallenge(res *mux.ResponseWriter, req *mux.Request) {
	st := loadLiveState("")
	id := req.GetVar("id")
	spec, ok := st.Specs[id]
	if !ok {
		renderNotFound(res, req)
		return
	}
	ch := st.ChallengeMap[id]

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", sanitize.InlineText(spec.Title)))
	b.WriteString(renderNav("home"))
	b.WriteString(sanitize.InlineText(spec.Summary) + "\n\n")
	b.WriteString(ufmt.Sprintf("Inputs: `%s` | Outputs: `%s` | Target par: **%d NANDs**, depth **%d** | Vectors: %d\n\n",
		strings.Join(spec.Inputs, ", "), strings.Join(spec.Outputs, ", "), spec.ParNANDs, spec.ParDepth, len(spec.Vectors)))
	b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Open in Sandbox" variant="success" /> `, linkTo("sandbox?challenge="+spec.ID)))
	if ch.BestSlug != "" {
		b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="Inspect Record (%s)" variant="outline" />`, linkTo("chip/"+ch.BestSlug), ch.BestSlug))
	}
	b.WriteString("\n\n## Verified Submissions\n\n")
	b.WriteString("| Chip | NANDs | Depth | Reuses | Author |\n|---|---|---|---|---|\n")
	for _, c := range st.Chips {
		if c.ChallengeID != id {
			continue
		}
		b.WriteString(ufmt.Sprintf("| [%s](%s) | **%d** | %d | %d | `%s` |\n",
			c.Slug, linkTo("chip/"+c.Slug), c.NANDs, c.Depth, c.Reuses, shortAddr(c.Author)))
	}
	b.WriteString("\n## Starter Netlist\n\n```text\n" + spec.StarterNetlist + "\n```\n")
	res.Write(b.String())
}

func renderSandbox(res *mux.ResponseWriter, req *mux.Request) {
	st := loadLiveState("")
	chID := strings.TrimSpace(req.Query.Get("challenge"))
	if _, ok := st.Specs[chID]; !ok {
		chID = "half_adder"
	}
	spec := st.Specs[chID]
	netlist := strings.TrimSpace(req.Query.Get("netlist"))
	if netlist == "" {
		netlist = spec.StarterNetlist
	}
	bits := strings.TrimSpace(req.Query.Get("in"))
	if bits == "" {
		bits = defaultDemoBits(spec)
	}

	var b strings.Builder
	b.WriteString("# Zero-Wallet Sandbox\n\n")
	b.WriteString(renderNav("sandbox"))
	b.WriteString("Test any NAND netlist against live Gno.land mainnet chips inside GnoVM before broadcasting a transaction.\n\n")

	for _, c := range st.Challenges {
		variant := "outline"
		if c.ID == chID {
			variant = "success"
		}
		b.WriteString(ufmt.Sprintf(`<gno-button href="%s" label="%s" variant="%s" /> `, linkTo("sandbox?challenge="+c.ID), c.ID, variant))
	}
	b.WriteString("\n\n")

	b.WriteString("<gno-form path=\"sandbox\">\n")
	b.WriteString(ufmt.Sprintf("  <gno-input name=\"challenge\" placeholder=\"Challenge ID\" value=\"%s\" />\n", sanitize.InlineText(chID)))
	b.WriteString(ufmt.Sprintf("  <gno-input name=\"in\" placeholder=\"Input bits\" value=\"%s\" />\n", sanitize.InlineText(bits)))
	b.WriteString(ufmt.Sprintf("  <gno-textarea name=\"netlist\" placeholder=\"Netlist\" rows=\"8\" value=\"%s\" />\n", sanitize.InlineText(netlist)))
	b.WriteString("</gno-form>\n\n")

	resolve := func(slug string) (*nl.Circuit, bool) {
		if c, ok := st.ChipMap[slug]; ok && c.AST != nil {
			return c.AST, true
		}
		return nil, false
	}
	ast, err := nl.Parse(netlist)
	if err != nil {
		b.WriteString("**Parse error:** `" + sanitize.InlineText(err.Error()) + "`\n")
		res.Write(b.String())
		return
	}
	cc, err := nl.Compile(ast, resolve)
	if err != nil {
		b.WriteString("**Compile error:** `" + sanitize.InlineText(err.Error()) + "`\n")
		res.Write(b.String())
		return
	}
	vr := nl.Verify(cc, spec)
	if vr.Passed {
		b.WriteString(ufmt.Sprintf("**PASS:** %d/%d vectors verified (**%d NANDs**, depth **%d**).\n\n",
			vr.PassedVectors, vr.TotalVectors, cc.NANDCount, cc.MaxDepth))
	} else {
		b.WriteString("**FAIL:** `" + sanitize.InlineText(vr.ErrorMessage) + "`\n\n")
	}
	if tr, evalErr := nl.EvalBits(cc, bits); evalErr == nil {
		b.WriteString(studioSchematic("Sandbox preview ("+chID+")", cc, tr) + "\n")
	}
	res.Write(b.String())
}

func renderChips(res *mux.ResponseWriter, _ *mux.Request) {
	st := loadLiveState("")
	var b strings.Builder
	b.WriteString("# Immutable Chip Registry\n\n")
	b.WriteString(renderNav("chips"))
	b.WriteString(ufmt.Sprintf("Showing %d verified chips stored on `r/nandloom/v2`.\n\n", len(st.Chips)))
	b.WriteString("| Slug | Challenge | NANDs | Depth | Imports | Reuses | Author |\n|---|---|---|---|---|---|---|\n")
	for _, c := range st.Chips {
		imp := "primitive"
		if len(c.Imports) > 0 {
			imp = "`" + strings.Join(c.Imports, ", ") + "`"
		}
		b.WriteString(ufmt.Sprintf("| [%s](%s) | %s | **%d** | %d | %s | %d | `%s` |\n",
			c.Slug, linkTo("chip/"+c.Slug), c.ChallengeID, c.NANDs, c.Depth, imp, c.Reuses, shortAddr(c.Author)))
	}
	res.Write(b.String())
}

func renderLeaderboard(res *mux.ResponseWriter, _ *mux.Request) {
	st := loadLiveState("")
	var b strings.Builder
	b.WriteString("# Builder Leaderboard\n\n")
	b.WriteString(renderNav("leaderboard"))
	b.WriteString("| Rank | Builder | Records | Chips | Reuses | Solved |\n|---|---|---|---|---|---|\n")
	for i, bp := range st.Builders {
		b.WriteString(ufmt.Sprintf("| #%d | `%s` | **%d** | %d | %d | %d / 8 |\n",
			i+1, shortAddr(bp.Address), bp.Records, bp.Chips, bp.Reuses, bp.Solved))
	}
	res.Write(b.String())
}

func renderSubmit(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder
	b.WriteString("# Submit a Verified Chip\n\n")
	b.WriteString(renderNav("submit"))
	b.WriteString("Submit new chips directly to the canonical state realm `" + v2RealmPath + "` via `gnokey` or the [Web Companion](" + webBenchURL + "#workbench).\n\n")
	b.WriteString("```bash\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + v2RealmPath + "\" -func SubmitChip \\\n")
	b.WriteString("  -args \"half_adder\" -args \"my_ha5\" -args \"5-NAND Half Adder\" \\\n")
	b.WriteString("  -args \"Shared nand(a,b)\" -args \"in a, b\\nout sum, carry\\nw1 = nand(a, b)\\nw2 = nand(a, w1)\\nw3 = nand(b, w1)\\nsum = nand(w2, w3)\\ncarry = nand(w1, w1)\" \\\n")
	b.WriteString("  -max-deposit \"10000000ugnot\" -gas-fee \"500000ugnot\" -gas-wanted \"150000000\" \\\n")
	b.WriteString("  -broadcast -chainid \"gnoland-1\" -remote \"https://rpc.gno.land:443\" <your-key>\n")
	b.WriteString("```\n")
	res.Write(b.String())
}

func renderNotFound(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder
	b.WriteString("# Route Not Found\n\n")
	b.WriteString(renderNav("home"))
	b.WriteString("Return to the [Nandloom Studio](" + linkTo("") + ").\n")
	res.Write(b.String())
}

// Minimal JSON field extractors for deterministic SnapshotJSON output.
func extractArray(src, key string) string {
	idx := strings.Index(src, key)
	if idx < 0 {
		return ""
	}
	start := idx + len(key)
	depth := 1
	inStr := false
	esc := false
	for i := start; i < len(src); i++ {
		ch := src[i]
		if esc {
			esc = false
			continue
		}
		if ch == '\\' && inStr {
			esc = true
			continue
		}
		if ch == '"' {
			inStr = !inStr
			continue
		}
		if inStr {
			continue
		}
		if ch == '[' {
			depth++
		} else if ch == ']' {
			depth--
			if depth == 0 {
				return src[start:i]
			}
		}
	}
	return ""
}

func splitObjects(arr string) []string {
	var out []string
	depth := 0
	start := -1
	inStr := false
	esc := false
	for i := 0; i < len(arr); i++ {
		ch := arr[i]
		if esc {
			esc = false
			continue
		}
		if ch == '\\' && inStr {
			esc = true
			continue
		}
		if ch == '"' {
			inStr = !inStr
			continue
		}
		if inStr {
			continue
		}
		if ch == '{' {
			if depth == 0 {
				start = i
			}
			depth++
		} else if ch == '}' {
			depth--
			if depth == 0 && start >= 0 {
				out = append(out, arr[start:i+1])
				start = -1
			}
		}
	}
	return out
}

func jsonStrField(obj, key string) string {
	idx := strings.Index(obj, key)
	if idx < 0 {
		return ""
	}
	i := idx + len(key)
	for i < len(obj) && obj[i] != '"' {
		i++
	}
	if i >= len(obj) {
		return ""
	}
	i++ // skip opening quote
	var b strings.Builder
	for i < len(obj) {
		ch := obj[i]
		if ch == '"' {
			break
		}
		if ch == '\\' && i+1 < len(obj) {
			i++
			switch obj[i] {
			case 'n':
				b.WriteByte('\n')
			case 'r':
				b.WriteByte('\r')
			case 't':
				b.WriteByte('\t')
			case '"':
				b.WriteByte('"')
			case '\\':
				b.WriteByte('\\')
			default:
				b.WriteByte(obj[i])
			}
		} else {
			b.WriteByte(ch)
		}
		i++
	}
	return b.String()
}

func jsonIntField(obj, key string) int {
	idx := strings.Index(obj, key)
	if idx < 0 {
		return 0
	}
	i := idx + len(key)
	start := i
	for i < len(obj) && (obj[i] == '-' || (obj[i] >= '0' && obj[i] <= '9')) {
		i++
	}
	if i <= start {
		return 0
	}
	v, _ := strconv.Atoi(obj[start:i])
	return v
}
