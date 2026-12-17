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
// collapsed, and it does so with no transaction, no moderator and no key.
//
// There is no admin address in this realm either, for the same reason there is
// none in the registry: a directory that asks who controls a project has no
// business being controlled by one person.
package porteiro

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1vc66p9ku036wj89lldh30khe8aas46rc5k95zv/selo"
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

// PorPagina is how many entries one page of the directory shows. Small on
// purpose: each row costs a call into the registry, so the cost of rendering
// has to stop growing somewhere that an attacker does not choose.
const PorPagina = 25

var entries = avl.NewTree() // target path -> *Entry

// linkPagina builds a link back into this realm's own page. The path is read
// from the realm itself so the links keep working wherever it is deployed.
func linkPagina(n int) string {
	return ufmt.Sprintf("%s:page=%d", strings.TrimPrefix(selfPath, runtime.ChainDomain()), n)
}

// selfPath is where this realm was deployed, learned from the first write that
// crosses into it. Render has no realm parameter to read it from, and taking it
// off the call stack would mean the unsafe package, which this realm does not
// import.
var selfPath string

func rememberSelf(cur realm) {
	if selfPath == "" {
		selfPath = cur.PkgPath()
	}
}

// Apply asks to be listed. Three things have to be true, and none of them is
// anyone's opinion: you control the path, the path carries a seal, and that
// seal is not broken.
//
// Applying is not an endorsement by this directory. It means the project said
// who controls it, in public, and has not yet failed to defend that statement.
func Apply(cur realm, target, name, blurb string) {
	rememberSelf(cur)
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
	chain.Emit("Withdrawn",
		"target", target,
		"owner", e.Owner.String())
}

// Check reports where a path stands right now. The answer is computed from the
// registry on every call and is never cached, which is the whole point: a seal
// that breaks takes its listing down without anybody doing anything.
func Check(target string) string {
	target = strings.TrimSpace(target)
	v := entries.Get(target)
	if v == nil {
		return StatusUnknown
	}
	return statusOf(v.(*Entry))
}

func statusOf(e *Entry) string {
	if e.Withdrawn {
		return StatusWithdrawn
	}
	s, ok := selo.Get(e.Target)
	if !ok {
		return StatusNoSeal
	}
	if s.Status == selo.StatusBroken {
		return StatusDelisted
	}
	return StatusListed
}

// Count returns how many entries are listed, delisted by a broken seal, and
// withdrawn by their owners.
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

// Get returns one entry. The status is not part of it on purpose: ask Check,
// which reads the registry, so that nothing here can report a stale answer.
func Get(target string) (*Entry, bool) {
	v := entries.Get(strings.TrimSpace(target))
	if v == nil {
		return nil, false
	}
	return v.(*Entry), true
}

func mustGet(target string) *Entry {
	e, ok := Get(target)
	if !ok {
		panic("porteiro: this realm is not in the directory: " + strings.TrimSpace(target))
	}
	return e
}

func namespaceOf(addr address) string {
	return runtime.ChainDomain() + "/r/" + addr.String() + "/"
}

// Render draws the directory. Every status on this page is read from the
// registry while the page is being built.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")

	// "page=3" asks for the third page of the directory. Anything else is read
	// as a realm path and gets that entry's own page.
	pagina := 1
	if strings.HasPrefix(path, "page=") {
		if n, err := strconv.Atoi(path[len("page="):]); err == nil && n > 0 {
			pagina = n
		}
		path = ""
	}

	out := "# Porteiro\n\n" +
		"A directory that will not list a project whose seal is broken, and that stops " +
		"listing one the moment its seal breaks.\n\n"

	if path != "" {
		e, ok := Get(path)
		if !ok {
			return out + "`" + path + "` is not in this directory.\n"
		}
		return out + renderOne(e)
	}

	listed, delisted, withdrawn := Count()
	total := listed + delisted + withdrawn
	out += ufmt.Sprintf("%d listed, %d delisted by a broken seal, %d withdrawn.\n\n",
		listed, delisted, withdrawn)
	if total == 0 {
		return out + "_Nothing applied yet._\n"
	}

	// The page is paginated and the reason is not tidiness. Every row costs a
	// cross realm call into the registry, so an unpaginated directory gets more
	// expensive to render with every entry, and a directory whose page is the
	// whole product cannot have a page that stops rendering. Worse, anyone can
	// grow this list by paying for it, which would be a cheap way to take the
	// page down. A fixed page size is what stops that.
	primeira := (pagina - 1) * PorPagina
	ultima := primeira + PorPagina
	i := 0

	out += "| Project | Realm | Status |\n|---|---|---|\n"
	entries.Iterate("", "", func(k string, v any) bool {
		if i >= ultima {
			return true // stop: Iterate takes a true as "that is enough"
		}
		if i >= primeira {
			e := v.(*Entry)
			out += ufmt.Sprintf("| %s | `%s` | %s |\n", e.Name, k, badge(statusOf(e)))
		}
		i++
		return false
	})

	paginas := (total + PorPagina - 1) / PorPagina
	if paginas > 1 && selfPath != "" {
		out += ufmt.Sprintf("\nPage %d of %d, %d per page.", pagina, paginas, PorPagina)
		if pagina > 1 {
			out += ufmt.Sprintf(" [Previous](%s)", linkPagina(pagina-1))
		}
		if pagina < paginas {
			out += ufmt.Sprintf(" [Next](%s)", linkPagina(pagina+1))
		}
		out += "\n"
	}

	out += "\nNo moderator, no admin key and no delisting button exist here. "
	out += "A listing goes dark when the declaration behind it collapses, and the "
	out += "registry decides that, not this realm.\n"
	return out
}

func badge(status string) string {
	switch status {
	case StatusDelisted:
		return "**" + status + "**"
	case StatusWithdrawn:
		return "_" + status + "_"
	default:
		return status
	}
}

func renderOne(e *Entry) string {
	out := ufmt.Sprintf("## %s\n\n", e.Name)
	out += ufmt.Sprintf("- Realm: `%s`\n", e.Target)
	out += ufmt.Sprintf("- Status: %s\n", badge(statusOf(e)))
	out += ufmt.Sprintf("- Applied by %s, at block %d\n", e.Owner.String(), e.ListedAt)
	if e.Blurb != "" {
		out += ufmt.Sprintf("- %s\n", e.Blurb)
	}
	if e.Withdrawn {
		out += ufmt.Sprintf("- Withdrawn by its owner at block %d\n", e.WithdrawnAt)
	}
	out += "\nThe status above was read from the seal registry while this page was built.\n"
	return out
}
