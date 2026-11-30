// Palimpsest is the on-chain remix registry for Gno.land: an author registers
// a deployed realm as a "work", sets an optional fork fee, and a builder
// registers a fork whose lineage and fee are recorded on-chain.
package lineagefork

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/base64"
	"strconv"
	"strings"

	lineage "gno.land/p/g1gmh3z93ctrrvvmx5p33y6laaqd0fk9mz5ypyt8/lineage/v1"
)

// Work is a realm-declared data type: no /p/ package can forge one.
type Work struct {
	ID     int64
	Path   string
	Owner  string
	Title  string
	Medium string
	Fee    int64
	Files  string
	Height int64
}

// Fork is a realm-declared receipt for one registered derivative.
type Fork struct {
	ID         int64
	WorkID     int64
	ParentPath string
	ChildPath  string
	Forker     string
	Hash       string
	FeePaid    int64
	Height     int64
}

var (
	works     = map[int64]*Work{}
	workIDs   = map[string]int64{}
	forks     = map[int64]*Fork{}
	forkIDs   = map[string]int64{}
	children  = map[int64][]int64{}
	nextWork  int64 = 1
	nextFork  int64 = 1
)

func callerOf(cur realm) string {
	if !cur.IsCurrent() {
		panic("palimpsest: stale realm value")
	}
	return cur.Previous().Address().String()
}

func jq(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	s = strings.ReplaceAll(s, "\n", "\\n")
	s = strings.ReplaceAll(s, "\r", "\\r")
	s = strings.ReplaceAll(s, "\t", "\\t")
	return "\"" + s + "\""
}

// RegisterWork records a deployed realm as a work. Only the address that owns
// the realm's namespace may register it: a realm cannot verify named namespaces.
func RegisterWork(cur realm, workPath, title, medium, filesCSV string) int64 {
	caller := callerOf(cur)
	if !lineage.ValidRealmPath(workPath) {
		panic("palimpsest: work path must be an address-namespaced realm path")
	}
	if lineage.NamespaceOf(workPath) != caller {
		panic("palimpsest: work path is not in your namespace")
	}
	if len(title) == 0 || len(title) > 120 || len(medium) > 120 || len(filesCSV) > 4096 {
		panic("palimpsest: invalid title, medium or file manifest length")
	}
	if _, exists := workIDs[workPath]; exists {
		panic("palimpsest: work already registered")
	}
	id := nextWork
	nextWork++
	works[id] = &Work{
		ID: id, Path: workPath, Owner: caller, Title: title,
		Medium: medium, Fee: 0, Files: filesCSV, Height: runtime.ChainHeight(),
	}
	workIDs[workPath] = id
	children[id] = []int64{}
	chain.Emit("WorkRegistered", "id", strconv.FormatInt(id, 10), "path", workPath, "owner", caller)
	return id
}

// SetTerms lets a work owner set the exact ugnot fee a fork must attach.
// Terms apply to forks registered after the change, never retroactively.
func SetTerms(cur realm, workPath string, fee int64) {
	caller := callerOf(cur)
	if fee < 0 {
		panic("palimpsest: fee cannot be negative")
	}
	id, exists := workIDs[workPath]
	if !exists {
		panic("palimpsest: unknown work")
	}
	w := works[id]
	if w.Owner != caller {
		panic("palimpsest: only the work owner may set terms")
	}
	w.Fee = fee
	chain.Emit("TermsSet", "id", strconv.FormatInt(id, 10), "fee", strconv.FormatInt(fee, 10))
}

// FeeOf is a plain read for tools and other realms; it returns 0 for unknown works.
func FeeOf(workPath string) int64 {
	id, exists := workIDs[workPath]
	if !exists {
		return 0
	}
	return works[id].Fee
}

// RegisterFork records a child realm as a derivative of a registered work and
// forwards the exact attached fee to the work's author. The registry keeps
// nothing: overpayment is rejected rather than silently locked.
func RegisterFork(cur realm, parentPath, childPath, sourceHash string) int64 {
	if !cur.IsCurrent() {
		panic("palimpsest: stale realm value")
	}
	forker := cur.Previous().Address().String()
	if !cur.Previous().IsUserCall() {
		panic("palimpsest: fork must be a direct user call")
	}
	if !lineage.ValidRealmPath(childPath) {
		panic("palimpsest: child path must be an address-namespaced realm path")
	}
	if lineage.NamespaceOf(childPath) != forker {
		panic("palimpsest: child path is not in your namespace")
	}
	if !lineage.ValidHash(sourceHash) {
		panic("palimpsest: source hash must be 64 lowercase hex characters")
	}
	workID, exists := workIDs[parentPath]
	if !exists {
		panic("palimpsest: unknown parent work")
	}
	for _, fid := range children[workID] {
		if forks[fid].ChildPath == childPath {
			panic("palimpsest: child already registered")
		}
	}
	work := works[workID]
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent != work.Fee {
		panic("palimpsest: attached fee does not match work terms")
	}
	if sent > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), address(work.Owner), chain.Coins{{"ugnot", sent}})
		chain.Emit("FeeForwarded", "id", strconv.FormatInt(workID, 10),
			"to", work.Owner, "amount", strconv.FormatInt(sent, 10))
	}
	id := nextFork
	nextFork++
	forks[id] = &Fork{
		ID: id, WorkID: workID, ParentPath: parentPath, ChildPath: childPath,
		Forker: forker, Hash: sourceHash, FeePaid: sent, Height: runtime.ChainHeight(),
	}
	children[workID] = append(children[workID], id)
	forkIDs[childPath] = id
	chain.Emit("ForkRegistered", "id", strconv.FormatInt(id, 10),
		"parent", parentPath, "child", childPath, "hash", sourceHash,
		"fee", strconv.FormatInt(sent, 10))
	return id
}

// ForkOf is a plain read returning a value copy (never an aliased pointer).
// Unknown ids return the zero value.
func ForkOf(id int64) Fork {
	f, ok := forks[id]
	if !ok {
		return Fork{}
	}
	return Fork{
		ID: f.ID, WorkID: f.WorkID, ParentPath: f.ParentPath,
		ChildPath: f.ChildPath, Forker: f.Forker, Hash: f.Hash,
		FeePaid: f.FeePaid, Height: f.Height,
	}
}

func n2s(n int64) string { return strconv.FormatInt(n, 10) }

func workObject(w *Work) string {
	return "{\"id\":" + n2s(w.ID) + ",\"path\":" + jq(w.Path) +
		",\"owner\":" + jq(w.Owner) + ",\"title\":" + jq(w.Title) +
		",\"medium\":" + jq(w.Medium) + ",\"fee\":" + n2s(w.Fee) +
		",\"files\":" + jq(w.Files) + ",\"height\":" + n2s(w.Height) + "}"
}

func forkObject(f *Fork) string {
	return "{\"id\":" + n2s(f.ID) + ",\"work_id\":" + n2s(f.WorkID) +
		",\"parent\":" + jq(f.ParentPath) + ",\"child\":" + jq(f.ChildPath) +
		",\"forker\":" + jq(f.Forker) + ",\"hash\":" + jq(f.Hash) +
		",\"fee\":" + n2s(f.FeePaid) + ",\"height\":" + n2s(f.Height) + "}"
}

// WorkJSON returns one work as JSON, or "" when the id is unknown.
func WorkJSON(workID int64) string {
	w, ok := works[workID]
	if !ok {
		return ""
	}
	return workObject(w)
}

// ForkJSON returns one fork receipt as JSON, or "" when the id is unknown.
func ForkJSON(forkID int64) string {
	f, ok := forks[forkID]
	if !ok {
		return ""
	}
	return forkObject(f)
}

// CatalogJSON returns a JSON array of work summaries with live fork counts.
func CatalogJSON() string {
	out := ""
	for i := int64(1); i < nextWork; i++ {
		w, ok := works[i]
		if !ok {
			continue
		}
		if out != "" {
			out += ","
		}
		out += "{\"id\":" + n2s(w.ID) + ",\"path\":" + jq(w.Path) +
			",\"title\":" + jq(w.Title) + ",\"owner\":" + jq(w.Owner) +
			",\"fee\":" + n2s(w.Fee) + ",\"forks\":" + n2s(int64(len(children[i]))) + "}"
	}
	return "[" + out + "]"
}

// ChildrenJSON returns a JSON array of fork receipts for a work.
func ChildrenJSON(workID int64) string {
	out := ""
	if _, ok := works[workID]; !ok {
		return "[]"
	}
	for _, fid := range children[workID] {
		if out != "" {
			out += ","
		}
		out += forkObject(forks[fid])
	}
	return "[" + out + "]"
}

// LineageJSON returns the registered lineage of a child realm as JSON.
func LineageJSON(childPath string) string {
	id, ok := forkIDs[childPath]
	if !ok {
		return ""
	}
	f := forks[id]
	return "{\"fork\":" + forkObject(f) + ",\"work\":" + workObject(works[f.WorkID]) + "}"
}

// FilesOf returns the author-supplied file manifest, or "" when unregistered.
func FilesOf(workPath string) string {
	id, ok := workIDs[workPath]
	if !ok {
		return ""
	}
	return works[id].Files
}

const selfPath = "gno.land/r/g1gmh3z93ctrrvvmx5p33y6laaqd0fk9mz5ypyt8/palimpsest/v1"
const linkBase = "/r/g1gmh3z93ctrrvvmx5p33y6laaqd0fk9mz5ypyt8/palimpsest/v1"

func pageLink(target string, label string) string {
	return "[" + label + "](" + linkBase + ":" + target + ")"
}

func xe(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "\"", "&quot;")
	s = strings.ReplaceAll(s, "'", "&apos;")
	return s
}

func lineageSVG(w *Work, kids []*Fork) string {
	rows := 1 + len(kids)
	if rows > 12 {
		rows = 12
	}
	height := 30 + rows*46
	svg := "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"560\" height=\"" + n2s(int64(height)) + "\" viewBox=\"0 0 560 " + n2s(int64(height)) + "\">" +
		"<rect width=\"560\" height=\"" + n2s(int64(height)) + "\" fill=\"" + lineage.Paper + "\"/>"
	svg += "<rect x=\"12\" y=\"10\" width=\"536\" height=\"38\" fill=\"none\" stroke=\"" + lineage.Oxblood + "\"/>" +
		"<text x=\"26\" y=\"35\" fill=\"" + lineage.Ink + "\" font-family=\"Georgia,serif\" font-size=\"17\">" +
		xe("№"+n2s(w.ID)+"  "+lineage.Short(w.Title)) + "</text>"
	for i := 0; i < rows-1 && i < len(kids); i++ {
		y := 58 + i*46
		svg += "<line x1=\"40\" y1=\"" + n2s(int64(y-10)) + "\" x2=\"40\" y2=\"" + n2s(int64(y+16)) + "\" stroke=\"" + lineage.Rule + "\"/>" +
			"<rect x=\"60\" y=\"" + n2s(int64(y)) + "\" width=\"488\" height=\"34\" fill=\"none\" stroke=\"" + lineage.Rule + "\"/>" +
			"<text x=\"74\" y=\"" + n2s(int64(y+22)) + "\" fill=\"" + lineage.Ink + "\" font-family=\"monospace\" font-size=\"12\">" +
			xe("↳ fork №"+n2s(kids[i].ID)+"  "+lineage.Short(kids[i].ChildPath)) + "</text>"
	}
	return svg + "</svg>"
}

func svgImage(svg string) string {
	return "![lineage](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func renderCatalog() string {
	out := "# Palimpsest — the remix register\n\n" +
		"Fork a live realm in one command. The original author stays credited — and gets paid.\n\n" +
		"## Accession register\n\n"
	count := 0
	for i := int64(1); i < nextWork; i++ {
		w, ok := works[i]
		if !ok {
			continue
		}
		count++
		out += "**№ " + n2s(w.ID) + " — " + pageLink("w/"+n2s(w.ID), w.Title) + "**\n\n" +
			lineage.Short(w.Owner) + " · " + n2s(int64(len(children[i]))) + " fork(s) · " +
			n2s(w.Fee) + " ugnot fee\n\n"
	}
	if count == 0 {
		return out + "_No works registered yet._\n\nRegister the first:\n\n" +
			"```sh\npalifork register-work --parent <deployed-realm-path> --title 'Title'\n```\n"
	}
	return out + "Registry: `" + lineage.Short(selfPath) + "`\n"
}

func renderWork(workID int64) string {
	w, ok := works[workID]
	if !ok {
		return "# Work not found\n\nNo work has accession № " + n2s(workID) + ". " + pageLink("", "Back to catalog") + "\n"
	}
	kids := []*Fork{}
	for _, fid := range children[workID] {
		kids = append(kids, forks[fid])
	}
	out := "# Work № " + n2s(w.ID) + " — " + xe(w.Title) + "\n\n" +
		"**Maker** `" + w.Owner + "`\n\n" +
		"**Medium** " + xe(w.Medium) + "\n\n" +
		"**Registered** block " + n2s(w.Height) + "\n\n" +
		"**Fork fee** " + n2s(w.Fee) + " ugnot\n\n" +
		"**Source** `" + w.Path + "`\n\n" +
		"**Manifest** " + xe(w.Files) + "\n\n" +
		"## Exhibition history\n\n"
	if len(kids) == 0 {
		out += "_No forks registered yet._\n\n"
	} else {
		for _, f := range kids {
			out += "- " + pageLink("f/"+n2s(f.ID), "Fork №"+n2s(f.ID)) +
				" — `" + lineage.Short(f.ChildPath) + "` by `" + lineage.Short(f.Forker) +
				"` · " + n2s(f.FeePaid) + " ugnot\n"
		}
		out += "\n"
	}
	out += "## Lineage\n\n" + svgImage(lineageSVG(w, kids)) + "\n\n" +
		"## Fork this work\n\n```sh\npalifork fork --parent " + w.Path + " --as <your-realm-path>\n```\n\n" +
		"Lineage is self-attested on-chain; similarity is checked off-chain by the verifier.\n\n" +
		pageLink("", "Back to catalog") + "\n"
	return out
}

func renderFork(forkID int64) string {
	f, ok := forks[forkID]
	if !ok {
		return "# Fork not found\n\nNo receipt № " + n2s(forkID) + ". " + pageLink("", "Back to catalog") + "\n"
	}
	badge := lineage.AttributionBadgeSVG("Fork №"+n2s(f.ID), f.ParentPath, f.Forker, n2s(f.ID))
	return "# Fork receipt № " + n2s(f.ID) + "\n\n" +
		"**Parent** `" + f.ParentPath + "`\n\n" +
		"**Derivative** `" + f.ChildPath + "`\n\n" +
		"**Forker** `" + f.Forker + "`\n\n" +
		"**Source hash** `" + f.Hash + "`\n\n" +
		"**Fee forwarded** " + n2s(f.FeePaid) + " ugnot\n\n" +
		"**Recorded at** block " + n2s(f.Height) + "\n\n" +
		"![attribution](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(badge)) + ")\n\n" +
		"## Verify independently\n\n```sh\npython3 scripts/verify.py --child " + f.ChildPath +
		" --registry " + selfPath + "\n```\n\n" +
		"Lineage is self-attested on-chain; similarity is checked off-chain by the verifier.\n\n" +
		pageLink("w/"+n2s(f.WorkID), "Back to work №"+n2s(f.WorkID)) + "\n"
}

// Render is the entire user interface, served by gnoweb.
func Render(path string) string {
	if path == "" {
		return renderCatalog()
	}
	parts := strings.Split(path, "/")
	if len(parts) != 2 {
		return "# Not found\n\nUse `w/<id>` or `f/<id>`. " + pageLink("", "Back to catalog") + "\n"
	}
	id, err := strconv.Atoi(parts[1])
	if err != nil || id <= 0 {
		return "# Not found\n\nInvalid accession number. " + pageLink("", "Back to catalog") + "\n"
	}
	if parts[0] == "w" {
		return renderWork(int64(id))
	}
	if parts[0] == "f" {
		return renderFork(int64(id))
	}
	return "# Not found\n\nUse `w/<id>` or `f/<id>`. " + pageLink("", "Back to catalog") + "\n"
}
