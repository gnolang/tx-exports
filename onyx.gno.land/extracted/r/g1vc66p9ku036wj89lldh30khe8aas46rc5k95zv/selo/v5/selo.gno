// Package selo implements the Seal of Powers.
//
// Who can drain this realm? The seal answers, and records forever who answered
// wrong.
//
// Every realm declares, on chain, who controls it: who holds admin powers, who
// can move funds out, whether the code can still change. Anyone can contest a
// declaration by pointing at the published source that contradicts it. The
// declarer has a window to rebut. Silence settles the contest against them, and
// the seal is marked broken, permanently.
//
// There is no judge and no admin key in this realm. Nobody can delete a seal,
// clear a broken one, or decide a contest by hand: the chain height does it.
// A registry that asks who can rug you has no business holding that power
// itself.
package selo

import (
	"chain/runtime"
	"strings"
	"time"

	"gno.land/p/nt/avl/pager/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Seal status.
const (
	StatusDeclared  = "declared"  // a live declaration, no open contest
	StatusContested = "contested" // a contest is open, waiting on the declarer
	StatusBroken    = "broken"    // a contest settled against the declaration
)

// RebuttalWindow is how long the declarer has to answer a contest. One day, so
// an honest declarer who went to sleep does not lose the seal, and a declarer
// who vanished does.
//
// It is measured in block time, not in blocks. A block count would be a
// different amount of time on every chain: the Onyx testnet produces a block
// about every 3.4 seconds, so the 43200 blocks this realm used to wait came out
// at 40 hours, not the day the comment promised. Block time comes from the same
// consensus the rest of the state does, so it is just as hard to forge and it
// means the same thing everywhere.
const RebuttalWindow = 24 * time.Hour

// How much text a caller may store. Not tidiness: every one of these fields is
// printed on a page that other people's seals share, and nothing is ever
// deleted, so an unbounded field is a way to buy a page that stops rendering.
// A query is capped at 3,000,000,000 gas, and a page that goes past that stops
// answering for good, on a path that cannot be republished.
const (
	MaxCampo = 256  // Target, Admin, CanWithdraw
	MaxTexto = 2048 // Evidence, Rebuttal
)

// PorPagina is how many seals one page of the registry shows, and
// MaxContestsShown is how many accusations one seal's page prints. Bounding the
// fields is not enough on its own: a page with no row limit grows with the
// number of rows anybody is willing to pay for, and the gas ceiling above turns
// that into a page that stops rendering for good.
//
// The cost of drawing a page therefore has to stop growing somewhere the reader
// did not choose and an attacker cannot move.
const (
	PorPagina        = 25
	MaxContestsShown = 20
)

// Seal is one realm's public declaration of who controls it.
type Seal struct {
	Target      string  // realm path the declaration is about
	Declarer    address // who signed the declaration
	Admin       string  // who holds admin powers, as declared
	CanWithdraw string  // who can move funds out, as declared
	Upgradable  bool    // whether the declarer claims the code can still change
	Status      string
	DeclaredAt  int64 // block height, kept as provenance

	// AnsweredThrough is the block time of the declarer's latest rebuttal.
	// Every contest opened at or before that moment counts as answered. One
	// rebuttal therefore answers every accusation standing at the time it is
	// written, which is what keeps a crowd of challengers from being able to
	// out-spend a single honest declarer.
	AnsweredThrough int64

	// Rebuttals holds the text of every answer the declarer has written, in
	// the order they were written, and is only ever appended to. An accusation
	// stores the index of the answer that covers it, not a copy of the text.
	//
	// That indirection is the arithmetic the anti-flood promise on OpenContest
	// depends on. Rebut used to copy the whole answer onto every standing
	// accusation, so twenty challengers with one line of evidence each made the
	// honest declarer store his answer twenty times: one transaction, but
	// twenty storage deposits. Measured, a one kilobyte answer cost 1,009 bytes
	// against one accusation and 20,180 against twenty. Stored once, the same
	// answer costs the same whether one person is accusing or a hundred, which
	// is what the realm claims in writing.
	Rebuttals []string

	// AnsweredBelow is the index below which every contest already has a final
	// outcome. Rebut and Settle close every standing accusation when they run,
	// so they advance this to len(Contests), and the scans in firstUnanswered,
	// OpenContest, Rebut and Settle all start here instead of at zero. It is an
	// optimisation with a security face: without it, the gas of the honest
	// declarer's next transaction grew with the length of the history, which is
	// a number the attackers choose.
	AnsweredBelow int

	Contests []Contest // every contest ever opened, kept forever
}

// Contest is a claim that a declaration is false. Nothing here is ever deleted:
// a rebutted contest stays visible, and so does the rebuttal.
type Contest struct {
	Challenger    address
	Evidence      string // the function or line in the published source that contradicts the declaration
	OpenedAtBlock int64  // block height, kept as provenance
	OpenedAt      int64  // block time the contest was opened, unix seconds
	Deadline      int64  // block time the rebuttal window closes, unix seconds
	// RebuttalIdx points into Seal.Rebuttals, and is -1 while this accusation
	// is unanswered. It is -1 and not 0 because 0 is a perfectly good index:
	// a zero value that happened to mean "the first answer" would quietly hand
	// every brand new accusation somebody else's rebuttal.
	RebuttalIdx int

	Outcome string // "open", "rebutted" or "sustained"
}

// RebuttalText is the declarer's answer to this contest, empty while
// unanswered. Every reader goes through here rather than reaching into
// Seal.Rebuttals, so where the text lives is one decision in one place.
//
// An index that points nowhere reads as unanswered instead of panicking. The
// realm never writes one, and that is the point: this page lives on an
// immutable path, so a bug that could only ever crash it has to be written in a
// way that cannot.
func (c Contest) RebuttalText(s *Seal) string {
	if c.RebuttalIdx < 0 || c.RebuttalIdx >= len(s.Rebuttals) {
		return ""
	}
	return s.Rebuttals[c.RebuttalIdx]
}

// rebuttalBytes is how many bytes of answer text this seal stores. The
// anti-flood promise on OpenContest is arithmetic, so it is measured instead of
// asserted: TestRebuttalCostDoesNotScaleWithChallengers reads this number for
// one challenger and for twenty and refuses to let them differ.
func (s *Seal) rebuttalBytes() int {
	n := 0
	for i := range s.Rebuttals {
		n += len(s.Rebuttals[i])
	}
	return n
}

// Contest outcomes.
const (
	OutcomeOpen      = "open"
	OutcomeRebutted  = "rebutted"
	OutcomeSustained = "sustained"
)

var (
	seals = avl.NewTree() // target path -> *Seal

	// selfPath is where this realm was actually deployed, learned from the
	// first write that crosses into it. Render has no realm parameter to read
	// it from, and reading it off the call stack would mean the unsafe
	// package, which this realm does not import.
	selfPath string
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
	p := pager.NewPager(seals, PorPagina, false)
	p.SizeQueryParam = ""
	return p
}

// Register publishes a declaration for a realm path.
//
// You may only seal a path inside your own namespace, meaning a path that
// begins with the chain domain, "/r/", and your own address. That restriction
// is not bureaucracy, it is the difference between a registry and a weapon:
// without it anyone could seal a path they do not control, stay silent through
// a contest they opened themselves, and leave a project they dislike marked
// broken forever, with the real owner unable to ever declare anything, because
// a seal is never overwritten. A registry that punishes false declarations must
// not be usable to publish a false declaration about somebody else.
//
// The cost is scope, and it is stated plainly: realms living under a named
// namespace cannot be sealed here yet, because this realm has no way to prove
// who controls one.
//
// A seal is never silently overwritten: the whole point is that a declaration
// carries a permanent consequence, so a second one would let a declarer escape
// the first.
func Register(cur realm, target, admin, canWithdraw string, upgradable bool) {
	rememberSelf(cur)
	target = strings.TrimSpace(target)
	if target == "" {
		panic("selo: target realm path is empty")
	}

	// Taken before the namespace check on purpose: a path that already carries
	// a seal is refused to everyone, its owner included, so who is asking only
	// starts to matter once the path is still free.
	if seals.Has(target) {
		panic("selo: this realm already has a seal: " + target)
	}

	// Size is checked before the namespace is, for the same reason the duplicate
	// check comes first: what is wrong with the request is named before who is
	// asking, so the caller is told the first thing actually wrong rather than
	// the last check that happened to run. Neither leaks anything.
	admin = strings.TrimSpace(admin)
	canWithdraw = strings.TrimSpace(canWithdraw)
	if len(target) > MaxCampo {
		panic("selo: target realm path is too long")
	}
	if !caminhoLimpo(target) {
		panic("selo: a realm path holds only letters, digits and . _ / - : " + seguro(target))
	}
	if len(admin) > MaxCampo || len(canWithdraw) > MaxCampo {
		panic("selo: a declared field is too long, keep it under 256 bytes")
	}

	mine := namespaceOf(cur.Previous().Address())
	if !strings.HasPrefix(target, mine) || len(target) == len(mine) {
		panic("selo: you can only seal a path in your own namespace, " + mine + "<name>")
	}

	seals.Set(target, &Seal{
		Target:      target,
		Declarer:    cur.Previous().Address(),
		Admin:       strings.TrimSpace(admin),
		CanWithdraw: strings.TrimSpace(canWithdraw),
		Upgradable:  upgradable,
		Status:      StatusDeclared,
		DeclaredAt:  runtime.ChainHeight(),
	})
}

// OpenContest opens a contest against a seal. Anyone can do it, including the
// declarer, and the evidence must say where the published source contradicts
// the declaration.
//
// Contests do not exclude each other. An earlier design allowed only one open
// contest at a time, meaning to stop a flood of accusations from burying an
// honest declaration. It did the opposite: a declarer could contest their own
// seal with a worthless accusation, answer it one second before the deadline,
// open another, and keep the only slot occupied forever, so no real challenger
// could ever get in. Exclusivity in a registry with no gatekeeper is a lock
// whoever moves first gets to hold.
//
// What stops a flood instead is arithmetic. Every contest costs its challenger
// a storage deposit, and every accusation standing when the declarer writes a
// rebuttal is answered by that single rebuttal. Ten challengers pay ten
// deposits; the declarer pays one transaction. The side acting in bad faith is
// the side that pays more, which is the only durable way to price abuse when
// nobody is allowed to be in charge.
//
// One open contest per challenger, so a single address cannot do the flooding
// on its own.
func OpenContest(cur realm, target, evidence string) {
	s := mustGet(target)
	evidence = strings.TrimSpace(evidence)
	if evidence == "" {
		panic("selo: evidence is empty, say which function contradicts the declaration")
	}
	if len(evidence) > MaxTexto {
		panic("selo: evidence is too long, point at the source instead of pasting it")
	}
	if s.Status == StatusBroken {
		panic("selo: this seal is already broken: " + target)
	}

	challenger := cur.Previous().Address()
	for i := s.AnsweredBelow; i < len(s.Contests); i++ {
		if s.Contests[i].Challenger == challenger && s.unanswered(i) {
			panic("selo: you already have an open contest on this seal: " + target)
		}
	}

	now := time.Now()
	s.Contests = append(s.Contests, Contest{
		Challenger:    challenger,
		Evidence:      evidence,
		OpenedAtBlock: runtime.ChainHeight(),
		OpenedAt:      now.Unix(),
		Deadline:      now.Add(RebuttalWindow).Unix(),
		RebuttalIdx:   -1,
		Outcome:       OutcomeOpen,
	})
	s.Status = StatusContested
}

// unanswered reports whether contest i is still standing: not already answered
// or settled, and not older than the declarer's latest rebuttal.
//
// The comparison is >= and not >, which is not a detail. Block time is the same
// for every transaction in a block, so a contest opened in the same block as a
// rebuttal shares its timestamp. With a strict >, that contest counted as
// answered by a rebuttal written before it existed, while its own outcome
// stayed open: it could then never be rebutted and never be settled, and the
// seal sat in "contested" forever. A review caught it; TestContestInSameBlock
// keeps it caught.
func (s *Seal) unanswered(i int) bool {
	c := s.Contests[i]
	return c.Outcome == OutcomeOpen && c.OpenedAt >= s.AnsweredThrough
}

// firstUnanswered returns the index of the oldest contest still standing, or
// -1. The oldest one owns the deadline, because it is the one the declarer has
// had the longest to answer.
//
// The scan starts at AnsweredBelow rather than zero. Both Rebut and Settle
// close every standing accusation when they run, so everything below that mark
// has a final outcome and rereading it is pure gas. Without the mark, every
// OpenContest, Rebut and Settle walked the whole history, which handed an
// attacker a dial: pile up cheap answered accusations and the honest declarer's
// next transaction pays to walk past all of them. The deposit argument held
// anyway, but there is no reason to make the honest side pay even that.
func (s *Seal) firstUnanswered() int {
	for i := s.AnsweredBelow; i < len(s.Contests); i++ {
		if s.unanswered(i) {
			return i
		}
	}
	return -1
}

// Rebut answers every contest standing against the seal. Only the declarer can
// answer, and only before the oldest standing contest runs out of time. The
// answer is recorded once and every accusation it covers points at it, forever.
//
// One call answers all of them on purpose. The declarer owes the registry an
// answer, not an answer per accuser, or the cost of being honest would scale
// with the number of people willing to be dishonest.
func Rebut(cur realm, target, answer string) {
	s := mustGet(target)
	// A broken seal is broken, and this check is the only thing that makes that
	// true. Accusations do not share a deadline: one opened twelve hours after
	// another still has twelve hours left when the first one expires. Without
	// this line a declarer could let the first accusation break the seal, then
	// answer the second one while its window was still open, and Rebut would
	// set the status back to declared. The seal this realm exists to make
	// permanent would be undone by its own API.
	if s.Status == StatusBroken {
		panic("selo: this seal is broken, nothing can undo that: " + target)
	}
	first := s.firstUnanswered()
	if first < 0 {
		panic("selo: no open contest on this seal: " + target)
	}
	// Same order as Register: what is wrong with the answer is named before who
	// is asking.
	answer = strings.TrimSpace(answer)
	if answer == "" {
		panic("selo: rebuttal is empty")
	}
	if len(answer) > MaxTexto {
		panic("selo: rebuttal is too long, keep it under 2048 bytes")
	}
	if cur.Previous().Address() != s.Declarer {
		panic("selo: only the declarer can rebut")
	}

	now := time.Now().Unix()
	deadline := s.Contests[first].Deadline
	if now > deadline {
		panic("selo: the rebuttal window has closed, this contest can only be settled")
	}

	// The answer is written once and every standing accusation is pointed at
	// it. Writing a copy per accusation is what made the cost of being honest
	// grow with the number of accusers, which is the one thing the comment
	// above promises cannot happen. There is always at least one standing
	// accusation here, because firstUnanswered refused the call otherwise, so
	// this never appends an answer nothing refers to.
	s.Rebuttals = append(s.Rebuttals, answer)
	idx := len(s.Rebuttals) - 1
	for i := s.AnsweredBelow; i < len(s.Contests); i++ {
		if s.unanswered(i) {
			s.Contests[i].RebuttalIdx = idx
			s.Contests[i].Outcome = OutcomeRebutted
		}
	}
	s.AnsweredThrough = now
	// Everything up to here now has a final outcome: the standing ones were
	// just rebutted and the rest were closed before this call.
	s.AnsweredBelow = len(s.Contests)
	s.Status = StatusDeclared
}

// Settle closes a contest the declarer let run out and breaks the seal. Anyone
// can call it, nobody can stop it, and no later call can undo it.
func Settle(cur realm, target string) {
	s := mustGet(target)
	first := s.firstUnanswered()
	if first < 0 {
		panic("selo: no open contest on this seal: " + target)
	}
	deadline := s.Contests[first].Deadline
	if time.Now().Unix() <= deadline {
		panic("selo: the rebuttal window is still open, wait for the deadline")
	}

	// Every unanswered accusation is sustained, including one whose own window
	// has not closed yet. It used to be only the expired ones, which left a
	// settled seal carrying an accusation marked "open", and a page that
	// offered the declarer a deadline to answer it. That deadline was not real:
	// Rebut refuses a broken seal, permanently, so an accusation left open on a
	// broken seal is a promise the realm cannot keep, and it also stranded the
	// challenger's deposit until somebody paid for a second Settle.
	for i := s.AnsweredBelow; i < len(s.Contests); i++ {
		if s.unanswered(i) {
			s.Contests[i].Outcome = OutcomeSustained
		}
	}
	s.AnsweredBelow = len(s.Contests)
	s.Status = StatusBroken
}

// namespaceOf is the path prefix an address is allowed to seal under.
func namespaceOf(addr address) string {
	return runtime.ChainDomain() + "/r/" + addr.String() + "/"
}

func mustGet(target string) *Seal {
	s, ok := Get(strings.TrimSpace(target))
	if !ok {
		panic("selo: no seal for this realm: " + target)
	}
	return s
}

// Get returns a seal by target path.
func Get(target string) (*Seal, bool) {
	v := seals.Get(target)
	if v == nil {
		return nil, false
	}
	return v.(*Seal), true
}

// Count returns how many seals exist, how many have an open contest and how
// many are broken.
func Count() (total, contested, broken int) {
	seals.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Seal)
		total++
		switch s.Status {
		case StatusContested:
			contested++
		case StatusBroken:
			broken++
		}
		return false
	})
	return total, contested, broken
}

// Render draws the registry as the realm's own page. On Gno.land the page a
// reader opens is the contract itself, so this is the whole front end: no
// server, no build step, nothing between the reader and the state.
//
//	""               the registry
//	"<realm path>"   one seal, with every contest ever opened against it
//
// gnoweb hands Render everything after the colon plus the query string, so a
// link like "/r/.../selo:gno.land/r/x/y?page=2" arrives here as
// "gno.land/r/x/y?page=2". The part before the question mark picks a seal, and
// the pager reads the rest.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")

	alvo := path
	if i := strings.Index(alvo, "?"); i >= 0 {
		alvo = alvo[:i]
	}

	if alvo != "" {
		s, ok := Get(alvo)
		if !ok {
			// The path asked for is not echoed back. It is reader input arriving
			// through a URL, no transaction and no account behind it, and echoing
			// it raw lets anyone craft a link whose "not found" page carries a
			// forged headline about somebody else's realm.
			return header() + "No seal registered for that path.\n"
		}
		return renderOne(s)
	}

	out := header()
	total := seals.Size()
	if total == 0 {
		return out + "_No seal registered yet._\n"
	}

	// The summary deliberately no longer says how many seals in the whole
	// registry are contested and how many are broken. Count() answers that by
	// walking every seal there is, which is one more unbounded loop on the path
	// a reader opens, and anybody can lengthen it by registering seals in their
	// own namespace. The size of the tree is one read; the rest of the tally is
	// taken from the page the reader is actually looking at.
	// Three cards instead of one sentence. The figures are the ones the page can
	// afford: the size of the tree is a single read, and the rest is counted off
	// the page the reader is looking at, which is also the only part they see.
	out += ufmt.Sprintf("<gno-columns>\n<gno-frame>\n\n## <gno-icon name=\"shield\" /> %d\n\n"+
		"sealed realms\n\n</gno-frame>\n<gno-columns-sep>\n"+
		"<gno-frame>\n\n## <gno-icon name=\"clock\" /> %d h\n\n"+
		"to answer, or the seal breaks\n\n</gno-frame>\n<gno-columns-sep>\n"+
		"<gno-frame>\n\n## <gno-icon name=\"key-off\" /> 0\n\n"+
		"admin keys, pause switches, upgrade hooks\n\n</gno-frame>\n</gno-columns>\n\n",
		total, int64(RebuttalWindow/time.Hour))

	// Not MustGetPageByPath: that one panics when the path will not parse as a
	// URL, and a public page should not be something a visitor can take down by
	// typing. A page number that makes no sense already falls back to the first
	// page inside the pager; this covers the rest.
	pagina, err := paginas.GetPageByPath(path)
	if err != nil {
		pagina = paginas.GetPage(1)
	}
	// A number past the last page is valid to the pager and comes back empty,
	// which would draw a bare table under a line saying seals exist. An empty
	// page on a non-empty tree falls back to the first page, like every other
	// page nobody could have meant.
	if len(pagina.Items) == 0 {
		pagina = paginas.GetPage(1)
	}

	contestados, quebrados := 0, 0
	out += "| Realm | Admin | Can withdraw | Upgradable | Status |\n|---|---|---|---|---|\n"
	here := selfLink()
	for _, item := range pagina.Items {
		s := item.Value.(*Seal)
		switch s.Status {
		case StatusContested:
			contestados++
		case StatusBroken:
			quebrados++
		}
		// The visible half of the cell is escaped; the href cannot be, because
		// escaping inside a URL changes where it points. A path that is not a
		// clean package path gets no link at all: seals written before Register
		// validated paths still have to render without handing their author a
		// forged row.
		if caminhoLimpo(item.Key) {
			out += ufmt.Sprintf("| [%s](%s) | %s | %s | %t | %s |\n",
				item.Key, here+":"+item.Key, seguro(s.Admin), seguro(s.CanWithdraw),
				s.Upgradable, badgeIcone(s.Status))
		} else {
			out += ufmt.Sprintf("| %s | %s | %s | %t | %s |\n",
				seguro(item.Key), seguro(s.Admin), seguro(s.CanWithdraw),
				s.Upgradable, badgeIcone(s.Status))
		}
	}

	out += ufmt.Sprintf("\nOn this page: %d contested, %d broken.\n", contestados, quebrados)
	if pagina.TotalPages > 1 {
		out += "\n" + pagina.Picker(path) + "\n"
	}

	out += "\n## Declare your own realm\n\n"
	out += "You can only seal a path inside your own namespace, which is the whole reason "
	out += "nobody can be marked broken here by a stranger. Say who holds admin powers, who "
	out += "can move funds out, and whether the code can still change. Then defend it.\n\n"
	out += "<gno-form exec=\"Register\">\n" +
		"  <gno-input name=\"target\" placeholder=\"gno.land/r/&lt;your address&gt;/yourrealm\" " +
		"required=\"true\" description=\"The realm path you control\" />\n" +
		"  <gno-input name=\"admin\" placeholder=\"who holds admin powers, or nobody\" " +
		"required=\"true\" />\n" +
		"  <gno-input name=\"canWithdraw\" placeholder=\"who can move funds out, or nobody\" " +
		"required=\"true\" />\n" +
		"  <gno-input name=\"upgradable\" placeholder=\"true or false\" required=\"true\" " +
		"description=\"Can the code still change? A published path cannot.\" />\n" +
		"</gno-form>\n\n"

	out += "> [!NOTE] There is no judge here, and no admin key\n"
	out += ufmt.Sprintf("> A contest is decided by the clock the chain itself keeps, after a "+
		"rebuttal window of %d hours. Nobody can delete a seal, clear a broken one, or decide "+
		"a contest by hand, including whoever published this realm.\n\n",
		int64(RebuttalWindow/time.Hour))

	out += "<gno-button href=\"" + here + "$source\" label=\"Read the source\" " +
		"variant=\"outline\" />\n"
	return out
}

// emUTC prints a block timestamp the way a reader can check it against a clock.
func emUTC(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func rememberSelf(cur realm) {
	if selfPath == "" {
		selfPath = cur.PkgPath()
	}
}

// selfLink is the web path of this realm, derived from where it was actually
// deployed, so the page links to itself correctly on any chain and under any
// namespace instead of hardcoding one deploy path.
func selfLink() string {
	if selfPath == "" {
		return "/r/selo"
	}
	return strings.TrimPrefix(selfPath, runtime.ChainDomain())
}

func header() string {
	return "# Seal of Powers\n\n" +
		"Who can drain this realm? The seal answers, and records forever who answered wrong.\n\n"
}

// badgeIcone is the status as the reader sees it on a row: an icon carries the
// meaning faster than a word, and gnoweb renders these inline, inheriting the
// text colour and size.
func badgeIcone(status string) string {
	switch status {
	case StatusBroken:
		return "<gno-icon name=\"alert-triangle\" /> **broken**"
	case StatusContested:
		return "<gno-icon name=\"clock\" /> _contested_"
	default:
		return "<gno-icon name=\"check-circle\" /> declared"
	}
}

// seguro neutralises text a caller chose before it becomes markdown. Every
// field on these pages is written by somebody, and the index table is shared:
// an Admin field carrying a pipe and a newline closes its own row and opens a
// new one, so a stranger could print a row claiming somebody else's realm is
// broken, on the page whose own footer says that cannot happen. The state was
// never touched, which is exactly what makes it convincing.
//
// Escaping happens here, at the edge, rather than at write time, because the
// seals already published cannot be rewritten and they have to render safely
// too. Writes are also bounded, in Register and OpenContest, but that only
// protects what is stored from today onward.
func seguro(s string) string {
	fora := strings.Builder{}
	for _, r := range s {
		switch {
		// Control characters, and the bidirectional overrides and isolates.
		// U+202E alone reverses the rest of the line in a browser, so a reader
		// sees an address that is not the one stored.
		case r < 0x20, r == 0x7f, r >= 0x80 && r <= 0x9f,
			r >= 0x202a && r <= 0x202e, r >= 0x2066 && r <= 0x2069:
			fora.WriteByte(' ')
		// A pipe closes a table cell, and brackets and parentheses build a
		// link. A forged link in an Admin field is the highest value phishing
		// surface this realm has: the one place a reader goes to find out who
		// to trust. A backtick closes a code span, which is how the directory
		// prints a path.
		case r == '|', r == '[', r == ']', r == '(', r == ')', r == '`':
			fora.WriteByte('\\')
			fora.WriteRune(r)
		default:
			fora.WriteRune(r)
		}
	}
	return fora.String()
}

// caminhoLimpo reports whether a realm path contains only what a package path
// can contain. Seals already published were written before Register checked,
// so the page has to be able to refuse a link rather than trust the stored
// value: a path carrying a pipe and a newline forges a whole table row through
// the href, which is the half of the cell that escaping cannot reach.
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
	case StatusBroken:
		return "**broken**"
	case StatusContested:
		return "_contested_"
	default:
		return status
	}
}

func renderOne(s *Seal) string {
	out := ufmt.Sprintf("# Seal: %s\n\n", seguro(s.Target))
	out += ufmt.Sprintf("- Status: %s\n", badge(s.Status))
	out += ufmt.Sprintf("- Declared by: %s, at block %d\n", s.Declarer.String(), s.DeclaredAt)
	out += ufmt.Sprintf("- Admin: %s\n", seguro(s.Admin))
	out += ufmt.Sprintf("- Can withdraw: %s\n", seguro(s.CanWithdraw))
	out += ufmt.Sprintf("- Declarer claims the code is upgradable: %t\n", s.Upgradable)

	if len(s.Contests) == 0 {
		return out + "\n_No contest has ever been opened against this declaration._\n"
	}

	// A broken seal never offers a deadline, whatever the contests say: Rebut
	// refuses it for good, so printing a window would be inviting the reader to
	// wait for something that cannot happen.
	if s.Status != StatusBroken {
		if first := s.firstUnanswered(); first >= 0 {
			out += ufmt.Sprintf("\nThe declarer has until %s to answer. One rebuttal answers every "+
				"accusation standing at the moment it is written.\n", emUTC(s.Contests[first].Deadline))
		}
	}

	out += ufmt.Sprintf("\n## Contests (%d, kept forever)\n\n", len(s.Contests))

	// Only the newest accusations are printed, and the count above is still the
	// real one. This is the cheaper of the two lists to attack: one target, as
	// many accusations as the attacker is willing to pay for, each carrying the
	// largest evidence the realm accepts. Twenty seven of them already drew a
	// 60,373 byte page costing 1.37 billion gas, against a query ceiling of 3
	// billion, and a page that goes past the ceiling stops rendering for good
	// on a path nobody can republish.
	//
	// The newest end is the one kept because a rebuttal answers every
	// accusation older than itself, so whatever is still standing is at the
	// back of the list. The older ones are on chain either way, and a reader
	// who wants them can read the state directly.
	inicio := 0
	if escondidas := len(s.Contests) - MaxContestsShown; escondidas > 0 {
		inicio = escondidas
		out += ufmt.Sprintf("_The %d older accusations are not shown, so that no number "+
			"of them can stop this page from rendering. They are still on chain, and the "+
			"count above includes them._\n\n", escondidas)
	}
	for i := inicio; i < len(s.Contests); i++ {
		c := s.Contests[i]
		out += ufmt.Sprintf("### %d. %s\n\n", i+1, c.Outcome)
		out += ufmt.Sprintf("- Challenger: %s\n", c.Challenger.String())
		out += ufmt.Sprintf("- Evidence: %s\n", seguro(c.Evidence))
		out += ufmt.Sprintf("- Opened at block %d, %s\n", c.OpenedAtBlock, emUTC(c.OpenedAt))
		out += ufmt.Sprintf("- Rebuttal window closes %s\n", emUTC(c.Deadline))
		if texto := c.RebuttalText(s); texto != "" {
			out += ufmt.Sprintf("- Rebuttal: %s\n", seguro(texto))
		} else if c.Outcome == OutcomeSustained {
			out += "- Rebuttal: none, the window closed in silence\n"
		}
		out += "\n"
	}
	return out
}
