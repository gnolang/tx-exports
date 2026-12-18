// Package porteiro is a directory that refuses to list a project whose seal is
// broken, and that stops listing one the moment its seal breaks.
//
// It exists to answer the obvious question about the Seal of Powers registry:
// a record nobody reads changes nothing. So here is something that reads it.
//
// The important part is what this realm does not do. It stores no status of
// its own. Every time the directory is rendered, or an entry is checked, it
// asks the registry what that seal looks like right now. Nobody delists a
// project here. Nobody can. A listing goes dark because a declaration
// collapsed, and it does so with no transaction sent to this directory, no
// moderator and no key.
//
// Say that precisely, because the precise version is the one that is true. The
// deadline passing is not what takes a listing down: the registry only marks a
// seal broken when somebody settles the contest against it, and anybody may.
// Until that Settle is paid for, the registry still answers "contested" and
// this page still says "listed", however long the window has been closed.
// TestWindowAloneDoesNotDelist pins that down on purpose. What this realm
// claims is narrower and still worth claiming: the collapse is decided over in
// the registry, by a call no operator of this directory can make, refuse or
// undo, and the listing follows it with nobody ever calling in here.
//
// There is no admin address in this realm either, for the same reason there is
// none in the registry: a directory that asks who controls a project has no
// business being controlled by one person.
package porteiro

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/pager/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1vc66p9ku036wj89lldh30khe8aas46rc5k95zv/selo/v5"
)

// Entry is one project's application to be listed. Nothing here is ever
// deleted: a withdrawal is recorded, not erased.
type Entry struct {
	Target      string  // the realm path, which is also the sealed path
	Owner       address // the address that applied, which owns that namespace
	Name        string
	Blurb       string
	ListedAt    int64 // block height
	Withdrawn   bool
	WithdrawnAt int64
}

// What Check reports. The first three are read from the registry at call time
// and are never stored here.
const (
	StatusListed    = "listed"
	StatusDelisted  = "delisted: the seal is broken"
	StatusNoSeal    = "not listed: the realm has no seal"
	StatusWithdrawn = "withdrawn by its owner"
	StatusUnknown   = "not listed"
)

// caminhoDoRegistro is the registry this directory reads, written once so the
// page can link to it without the path being spelled out in two places and
// drifting apart. It has to match the import above, and the source diff in CI
// would catch it if it did not.
const caminhoDoRegistro = "gno.land/r/g1vc66p9ku036wj89lldh30khe8aas46rc5k95zv/selo/v5"

// PorPagina is how many entries one page of the directory shows. Small on
// purpose: each row costs a call into the registry, so the cost of rendering
// has to stop growing somewhere that an attacker does not choose. A query is
// capped at 3,000,000,000 gas, and a page that goes past that stops rendering
// for good.
const PorPagina = 25

// How much text a caller may store, for the same reason the registry bounds
// its own fields: these are printed on a page every listing shares, and the
// name and the path are also emitted as event attributes.
const (
	MaxCampo = 256
	MaxTexto = 1024
)

var (
	entries = avl.NewTree() // target path -> *Entry

	// Kept as a counter rather than recounted, because a withdrawal only ever
	// happens inside a transaction here. The number of listed and delisted
	// entries cannot be counted this way, and must not be: that answer lives in
	// the registry and changes with no transaction sent to this realm.
	withdrawnCount int
)

// paginas uses the pager the ecosystem already publishes, rather than a hand
// rolled one. It reads the page out of the query string, which is where gnoweb
// puts it, and renders the page picker in the same shape every other paginated
// realm uses.
//
// With one change. Out of the box the pager also reads "?size=", which lets the
// reader choose how many rows to render, and a reader who asks for a hundred
// thousand rows has just undone the page size. Clearing SizeQueryParam turns
// that parameter off, so the only thing a visitor can choose is which page.
var paginas = pagerFixo()

func pagerFixo() *pager.Pager {
	p := pager.NewPager(entries, PorPagina, false)
	p.SizeQueryParam = ""
	return p
}

// Apply asks to be listed. Three things have to be true, and none of them is
// anyone's opinion: you control the path, the path carries a seal, and that
// seal is not broken.
//
// Applying is not an endorsement by this directory. It means the project said
// who controls it, in public, and has not yet failed to defend that statement.
func Apply(cur realm, target, name, blurb string) {
	target = strings.TrimSpace(target)
	if target == "" {
		panic("porteiro: target realm path is empty")
	}
	if entries.Has(target) {
		panic("porteiro: this realm is already in the directory: " + target)
	}

	name = strings.TrimSpace(name)
	if name == "" {
		panic("porteiro: name is empty")
	}
	// Bounded because both of these are emitted as event attributes, and
	// chain.Emit panics above 4096 bytes per field rather than truncating, so
	// an unbounded path would make a sealed realm permanently unlistable with
	// a raw VM panic instead of an error that says what is wrong.
	if len(name) > MaxCampo {
		panic("porteiro: name is too long, keep it under 256 bytes")
	}
	if len(target) > MaxCampo {
		panic("porteiro: target realm path is too long")
	}
	if !caminhoLimpo(target) {
		panic("porteiro: a realm path holds only letters, digits and . _ / - : " + seguro(target))
	}
	if len(blurb) > MaxTexto {
		panic("porteiro: blurb is too long, keep it under 1024 bytes")
	}

	// What is wrong with the request comes before who is asking, so the error a
	// caller gets names the first thing actually wrong rather than the last
	// check that happened to run. None of these leaks anything: a seal and its
	// status are already public.
	s, ok := selo.Get(target)
	if !ok {
		panic("porteiro: this realm has no seal, declare one first: " + target)
	}
	if s.Status == selo.StatusBroken {
		panic("porteiro: this seal is broken, the directory does not list it: " + target)
	}

	mine := namespaceOf(cur.Previous().Address())
	if !strings.HasPrefix(target, mine) || len(target) == len(mine) {
		panic("porteiro: you can only list a path in your own namespace, " + mine + "<name>")
	}

	entries.Set(target, &Entry{
		Target:   target,
		Owner:    cur.Previous().Address(),
		Name:     name,
		Blurb:    strings.TrimSpace(blurb),
		ListedAt: runtime.ChainHeight(),
	})
	// An indexer cannot watch a directory it has to poll. Delisting emits
	// nothing on purpose, because nothing happens here when a seal breaks:
	// the event that matters is the one the registry would emit, and a reader
	// that wants to follow delistings has to watch the seals, not this realm.
	chain.Emit("Applied",
		"target", target,
		"owner", cur.Previous().Address().String(),
		"name", name)
}

// Withdraw takes a project out of the directory at its owner's request. The
// entry stays on the page, marked withdrawn, because a directory that can make
// a record disappear is a directory whose records mean nothing.
func Withdraw(cur realm, target string) {
	e := mustGet(target)
	// Same order as Apply: what is wrong with the request first, who is asking
	// second. A listing that is already withdrawn says so on its own page.
	if e.Withdrawn {
		panic("porteiro: this listing is already withdrawn: " + target)
	}
	if cur.Previous().Address() != e.Owner {
		panic("porteiro: only the owner of this listing can withdraw it")
	}
	e.Withdrawn = true
	e.WithdrawnAt = runtime.ChainHeight()
	withdrawnCount++
	chain.Emit("Withdrawn",
		"target", target,
		"owner", e.Owner.String())
}

// Check reports where a path stands right now. The answer is computed from the
// registry on every call and is never cached, which is the whole point: a seal
// the registry has marked broken takes its listing down without anybody writing
// to this realm. A seal still contested is not broken yet, however long its
// window has been closed, and this reports it as listed because that is what
// the registry says it is.
func Check(target string) string {
	target = strings.TrimSpace(target)
	v := entries.Get(target)
	if v == nil {
		return StatusUnknown
	}
	return statusOf(v.(*Entry))
}

func statusOf(e *Entry) string {
	// The registry is asked first, and a broken seal outranks a withdrawal.
	// The other order let an owner whose seal had already collapsed send a
	// Withdraw and have the page relabel the collapse as leaving by choice,
	// which is exactly the record laundering the comment on Withdraw says a
	// directory must not allow.
	s, ok := selo.Get(e.Target)
	if ok && s.Status == selo.StatusBroken {
		return StatusDelisted
	}
	if e.Withdrawn {
		return StatusWithdrawn
	}
	if !ok {
		return StatusNoSeal
	}
	return StatusListed
}

// Count returns how many entries are listed, delisted by a broken seal, and
// withdrawn by their owners.
//
// This asks the registry about every entry, so it costs one cross realm call
// per entry and gets more expensive as the directory grows. Render deliberately
// does not use it, for exactly that reason. Call it when you want the whole
// tally and are willing to pay for it.
func Count() (listed, delisted, withdrawn int) {
	entries.Iterate("", "", func(_ string, v any) bool {
		switch statusOf(v.(*Entry)) {
		case StatusListed:
			listed++
		case StatusDelisted:
			delisted++
		case StatusWithdrawn:
			withdrawn++
		}
		return false
	})
	return listed, delisted, withdrawn
}

// Get returns a copy of one entry. A copy and not a pointer: handing a caller a
// pointer into this realm's own state is the anti pattern the Gno security
// guide names, and the fact that the GnoVM would refuse the write anyway is not
// a reason to offer it.
//
// The status is not part of the entry on purpose: ask Check, which reads the
// registry, so that nothing here can report a stale answer.
func Get(target string) (Entry, bool) {
	e := entry(target)
	if e == nil {
		return Entry{}, false
	}
	return *e, true
}

// entry is the internal pointer, which the functions that change state need.
func entry(target string) *Entry {
	v := entries.Get(strings.TrimSpace(target))
	if v == nil {
		return nil
	}
	return v.(*Entry)
}

func mustGet(target string) *Entry {
	e := entry(target)
	if e == nil {
		panic("porteiro: this realm is not in the directory: " + strings.TrimSpace(target))
	}
	return e
}

func namespaceOf(addr address) string {
	return runtime.ChainDomain() + "/r/" + addr.String() + "/"
}

// Render draws the directory. Every status on this page is read from the
// registry while the page is being built.
//
// gnoweb hands Render everything after the colon plus the query string, so a
// link like "/r/.../porteiro:gno.land/r/x/y?page=2" arrives here as
// "gno.land/r/x/y?page=2". The part before the question mark picks an entry,
// and the pager reads the rest.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")

	alvo := path
	if i := strings.Index(alvo, "?"); i >= 0 {
		alvo = alvo[:i]
	}

	out := "# Porteiro\n\n" +
		"A directory that will not list a project whose seal is broken, and that stops " +
		"listing one the moment its seal breaks.\n\n"

	if alvo != "" {
		e := entry(alvo)
		if e == nil {
			// Reader input from the URL is not echoed back: a crafted link could
			// otherwise put a forged headline on this page with no transaction
			// behind it at all.
			return out + "That path is not in this directory.\n"
		}
		return out + renderOne(e)
	}

	total := entries.Size()
	if total == 0 {
		return out + "_Nothing applied yet._\n"
	}

	// The summary deliberately does not say how many are listed and how many
	// are delisted. That answer lives in the registry, so computing it means
	// one cross realm call per entry on every single page view, which is the
	// exact cost the page size exists to stop. The page the reader is looking
	// at is counted instead, and that is also the only part they can see.
	// Counted off the tree and off this page only. The listed and delisted
	// tally lives in the registry, so computing it for the whole directory
	// would mean one cross realm call per entry on every page view, which is
	// the cost the page size exists to stop.
	out += ufmt.Sprintf("<gno-columns>\n<gno-frame>\n\n## <gno-icon name=\"list\" /> %d\n\n"+
		"projects in the directory\n\n</gno-frame>\n<gno-columns-sep>\n"+
		"<gno-frame>\n\n## <gno-icon name=\"log-out\" /> %d\n\n"+
		"withdrawn by their owners\n\n</gno-frame>\n<gno-columns-sep>\n"+
		"<gno-frame>\n\n## <gno-icon name=\"key-off\" /> 0\n\n"+
		"delist buttons, anywhere in this realm\n\n</gno-frame>\n</gno-columns>\n\n",
		total, withdrawnCount)

	// Not MustGetPageByPath: that one panics when the path will not parse as a
	// URL, and a public page should not be something a visitor can take down by
	// typing. A page number that makes no sense already falls back to the first
	// page inside the pager; this covers the rest.
	pagina, err := paginas.GetPageByPath(path)
	if err != nil {
		pagina = paginas.GetPage(1)
	}
	// A number past the last page is valid to the pager and comes back empty,
	// which would draw a bare table under a line saying entries exist. An empty
	// page on a non-empty tree falls back to the first page, like every other
	// page nobody could have meant.
	if len(pagina.Items) == 0 {
		pagina = paginas.GetPage(1)
	}

	listados, deslistados := 0, 0
	out += "| Project | Realm | Status |\n|---|---|---|\n"
	for _, item := range pagina.Items {
		e := item.Value.(*Entry)
		status := statusOf(e)
		switch status {
		case StatusListed:
			listados++
		case StatusDelisted:
			deslistados++
		}
		// Markdown does not process escapes inside a code span, so a backtick in
		// a path would close the span no matter what seguro did to it. A clean
		// package path cannot hold one; anything else is printed escaped and
		// bare, for entries written before Apply validated paths.
		if caminhoLimpo(item.Key) {
			out += ufmt.Sprintf("| %s | `%s` | %s |\n",
				seguro(e.Name), item.Key, badge(status))
		} else {
			out += ufmt.Sprintf("| %s | %s | %s |\n",
				seguro(e.Name), seguro(item.Key), badge(status))
		}
	}

	out += ufmt.Sprintf("\nOn this page: %d listed, %d delisted by a broken seal.\n",
		listados, deslistados)
	if pagina.TotalPages > 1 {
		out += "\n" + pagina.Picker(path) + "\n"
	}

	out += "\n## Apply\n\n"
	out += "Three things have to be true, and none of them is anyone's opinion: you "
	out += "control the path, the path carries a seal, and that seal is not broken.\n\n"
	out += "<gno-form exec=\"Apply\">\n" +
		"  <gno-input name=\"target\" placeholder=\"the realm path you control\" " +
		"required=\"true\" description=\"It must already carry a seal in the registry\" />\n" +
		"  <gno-input name=\"name\" placeholder=\"the project name\" required=\"true\" />\n" +
		"  <gno-textarea name=\"blurb\" placeholder=\"one line about it\" rows=\"2\" />\n" +
		"</gno-form>\n\n"

	out += "> [!NOTE] No moderator, no admin key and no delisting button exist here\n"
	out += "> A listing goes dark when the registry records that the declaration behind it "
	out += "collapsed, and no transaction is ever sent to this realm to make that happen. "
	out += "The registry decides it, and it decides it when somebody settles the contest "
	out += "there, which anyone may do and nobody can undo. A deadline that has passed with "
	out += "no settle leaves the seal contested, so a row above can read listed after its "
	out += "window closed.\n\n"

	out += "<gno-button href=\"" + linkDoRegistro() + "\" label=\"The registry it reads\" " +
		"variant=\"outline\" />\n"
	return out
}

// linkDoRegistro is the web path of the registry this directory reads, derived
// from the import rather than written down twice.
func linkDoRegistro() string {
	return strings.TrimPrefix(caminhoDoRegistro, runtime.ChainDomain())
}

// seguro neutralises text a caller chose before it becomes markdown. The
// directory's table is shared by every listing, so a Name carrying a pipe and a
// newline closes its own row and opens a forged one, claiming somebody else's
// project is delisted on the page whose own footer says no delist button
// exists. Escaping happens at render time because entries already applied for
// cannot be rewritten and have to render safely too.
func seguro(s string) string {
	fora := strings.Builder{}
	for _, r := range s {
		switch {
		// Control characters and the bidirectional overrides: U+202E alone
		// reverses the rest of the line in a browser.
		case r < 0x20, r == 0x7f, r >= 0x80 && r <= 0x9f,
			r >= 0x202a && r <= 0x202e, r >= 0x2066 && r <= 0x2069:
			fora.WriteByte(' ')
		// A pipe closes a table cell, brackets and parentheses build a link,
		// and a backtick closes the code span this table prints paths in.
		case r == '|', r == '[', r == ']', r == '(', r == ')', r == '`':
			fora.WriteByte('\\')
			fora.WriteRune(r)
		default:
			fora.WriteRune(r)
		}
	}
	return fora.String()
}

// caminhoLimpo reports whether a path contains only what a package path can
// contain. Entries written before Apply validated paths still have to render
// without handing their author a forged cell.
func caminhoLimpo(p string) bool {
	if p == "" {
		return false
	}
	for _, r := range p {
		ok := r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' ||
			r == '.' || r == '_' || r == '/' || r == '-'
		if !ok {
			return false
		}
	}
	return true
}

func badge(status string) string {
	switch status {
	case StatusDelisted:
		return "<gno-icon name=\"alert-triangle\" /> **" + status + "**"
	case StatusWithdrawn:
		return "<gno-icon name=\"log-out\" /> _" + status + "_"
	case StatusNoSeal:
		return "<gno-icon name=\"help-circle\" /> " + status
	default:
		return "<gno-icon name=\"check-circle\" /> " + status
	}
}

func renderOne(e *Entry) string {
	out := ufmt.Sprintf("## %s\n\n", seguro(e.Name))
	if caminhoLimpo(e.Target) {
		out += ufmt.Sprintf("- Realm: `%s`\n", e.Target)
	} else {
		out += ufmt.Sprintf("- Realm: %s\n", seguro(e.Target))
	}
	out += ufmt.Sprintf("- Status: %s\n", badge(statusOf(e)))
	out += ufmt.Sprintf("- Applied by %s, at block %d\n", e.Owner.String(), e.ListedAt)
	if e.Blurb != "" {
		out += ufmt.Sprintf("- %s\n", seguro(e.Blurb))
	}
	if e.Withdrawn {
		out += ufmt.Sprintf("- Withdrawn by its owner at block %d\n", e.WithdrawnAt)
	}
	out += "\nThe status above was read from the seal registry while this page was built.\n"
	return out
}
