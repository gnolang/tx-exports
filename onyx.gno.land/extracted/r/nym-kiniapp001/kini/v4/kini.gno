// Package kini publishes articles that know when they stop being true.
//
// A realm reports a fact with Record. An author writes a claim about that fact
// in an article. The status of the claim is worked out from the fact every time
// the article is read. It is never stored, so it cannot lag behind the data.
//
// Kini proves which realm reported a value. It does not prove that the realm is
// honest, so every fact links to the source code of the realm behind it.
package kini

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nym-kiniapp001/claim/v4"
)

const (
	maxName     = 64
	maxValue    = 128
	maxTitle    = 120
	maxBody     = 8000
	maxText     = 200
	maxKey      = 320
	maxClaims   = 20
	maxHistory  = 30
	maxLive     = 50 // live values in one text
	maxRecent   = 10
	maxPerRealm = 3 // of maxRecent, so that one realm cannot push out the others
	maxWeight   = 10
	maxPicks    = 5
	maxImpact   = 50
	maxEditors  = 10
	maxFlips    = 20 // changes looked at for the timeline of one claim
)

// fact is the latest value one realm reported under one name. It exists before
// the first report if a claim already refers to it.
type fact struct {
	id      int
	key     string    // "<realm path>:<name>"
	height  int64     // last report, even if the value stayed the same
	log     string    // the changes, oldest first; see change.line
	citedBy []premise // the claims that use it
}

type change struct {
	value  string
	note   string // why, in the words of the realm that reported it
	height int64
}

// line is how a change is kept in fact.log. One string per fact makes a change
// cost about 20 bytes of storage instead of 500. Values and notes cannot hold
// control characters, so the separators are safe.
func (c change) line() string { return num(c.height) + "\t" + c.value + "\t" + c.note }

func parseChange(line string) change {
	p := strings.Split(line, "\t")
	height, _ := strconv.ParseInt(p[0], 10, 64)
	return change{p[1], p[2], height}
}

// statement is a claim about a fact, a deadline (until is set) or a conclusion
// (restsOn is set).
type statement struct {
	n      int // stable number within the article
	text   string
	weight int   // how many statements it takes to work out this one
	added  int64 // block

	fact   *fact
	op     string
	want   string
	other  *fact // compare with this fact instead of want
	maxAge int64

	until int64 // unix time

	restsOn []premise
	above   []premise // the conclusions that rest on this one
}

// premise names a statement. It can only name one that existed first, and
// statements never change, so conclusions cannot form a circle.
type premise struct {
	article, n int
	not        bool // it must not hold
}

type article struct {
	id       int
	title    string
	body     string
	author   address
	editors  []address // may change the article, but not choose other editors
	revision int
	height   int64
	lastN    int
	claims   []*statement
}

var (
	facts     = bptree.NewBPTree32() // key -> *fact
	factsByID = bptree.NewBPTree32() // id -> *fact
	articles  = bptree.NewBPTree32() // id -> *article
	recent    []int                  // cited facts whose value changed, newest first
	picks     []int                  // articles shown first, newest pick first
	owner     address                // chooses picks, and can do nothing else
	offered   address                // may become the owner
)

func init(cur realm) { owner = cur.Previous().Address() }

// Record reports the current value of a fact owned by the calling realm:
//
//	kini.Record(cross(cur), "coffee-price", "25000")
//
// Only a realm can record, and only under its own path. Record never panics and
// changes nothing when it refuses, so it is safe to call from a function that
// must not fail. It returns false if the caller is not a realm, or if the name
// or the value is not acceptable.
func Record(cur realm, name, value string) bool { return RecordWithNote(cur, name, value, "") }

// RecordWithNote is Record with a short reason, shown next to the change. The
// note is dropped if the value did not change.
func RecordWithNote(cur realm, name, value, note string) bool {
	source, _, _ := chain.SplitPkgSubPath(cur.Previous().PkgPath())
	if !isRealmPath(source) || !validName(name) || !validLine(value, maxValue) || (note != "" && !validLine(note, maxText)) {
		return false
	}
	f := factFor(source + ":" + name)
	f.height = runtime.ChainHeight()
	known := f.reported()
	if known && f.value() == value {
		return true
	}
	line := change{value, note, f.height}.line()
	if known {
		line = f.log + "\n" + line
	}
	if strings.Count(line, "\n") == maxHistory {
		line = line[strings.Index(line, "\n")+1:]
	}
	f.log = line
	if known && len(f.citedBy) > 0 {
		remember(f)
	}
	chain.Emit("FactChanged", "fact", f.key, "value", value, "note", note)
	return true
}

// Publish stores a new article and returns its number.
func Publish(cur realm, title, body string) int {
	checkText(title, body)
	a := &article{
		id:       articles.Size() + 1,
		title:    title,
		body:     body,
		author:   cur.Previous().Address(),
		revision: 1,
		height:   runtime.ChainHeight(),
	}
	articles.Set(idKey(a.id), a)
	chain.Emit("ArticlePublished", "article", itoa(a.id))
	return a.id
}

// PublishWithClaim stores a new article and its first claim in one transaction.
// See AddClaim for the last five arguments. It returns the article number.
func PublishWithClaim(cur realm, title, body, text, fact, op, want string, maxAge int64) int {
	id := Publish(cur, title, body)
	AddClaim(cur, id, text, fact, op, want, maxAge)
	return id
}

// Edit replaces the title and body of an article. Claims are kept.
func Edit(cur realm, id int, title, body string) {
	a := mustOwn(id, cur.Previous().Address())
	checkText(title, body)
	a.title, a.body = title, body
	a.touch()
}

// SetEditor lets somebody else change an article, or stops that. Only the author
// can choose editors; an editor can take themselves off.
func SetEditor(cur realm, id int, editor address, on bool) {
	caller := cur.Previous().Address()
	a := getArticle(id)
	if a == nil {
		panic("no such article")
	}
	if caller != a.author && (on || caller != editor) {
		panic("only the author can choose editors")
	}
	if !editor.IsValid() || editor == a.author {
		panic("the editor must be a valid address other than the author")
	}
	var next []address
	for _, e := range a.editors {
		if e != editor {
			next = append(next, e)
		}
	}
	if on {
		if len(next) >= maxEditors {
			panic("an article can have at most " + itoa(maxEditors) + " editors")
		}
		next = append(next, editor)
	}
	a.editors = next
	chain.Emit("EditorSet", "article", itoa(id), "editor", editor.String(), "on", strconv.FormatBool(on))
}

// AddClaim attaches a checked statement to an article and returns its number.
//
// fact is "<realm path>:<name>"; it may be a fact that was not reported yet.
// op is "is", "is-not", "at-least", "at-most" or "within". want is a value, or
// the key of another fact to compare with; for "within" it is a range such as
// "98..102". maxAge is how many blocks a report stays good for; 0 means it
// never goes stale.
func AddClaim(cur realm, id int, text, fact, op, want string, maxAge int64) int {
	a := mustOwn(id, cur.Previous().Address())
	if !validKey(fact) {
		panic(`fact must look like "gno.land/r/name/realm:fact-name"`)
	}
	if !claim.ValidOp(op) {
		panic(`op must be "is", "is-not", "at-least", "at-most" or "within"`)
	}
	if _, _, ok := claim.Range(want); op == claim.Within && !ok {
		panic("within needs two numbers, such as 98..102")
	}
	versus := validKey(want)
	if !versus && !validLine(want, maxValue) {
		panic("the expected value must be one line of 1 to " + itoa(maxValue) + " bytes")
	}
	if !versus && (op == claim.AtLeast || op == claim.AtMost) && !claim.IsNumber(want) {
		panic("at-least and at-most need a number")
	}
	if maxAge < 0 {
		panic("maxAge cannot be negative")
	}
	s := &statement{text: text, weight: 1, op: op, want: want, maxAge: maxAge}
	ref := premise{article: a.id, n: a.add(s)}
	s.fact = factFor(fact)
	s.fact.citedBy = append(s.fact.citedBy, ref)
	if versus {
		s.other, s.want = factFor(want), ""
		s.other.citedBy = append(s.other.citedBy, ref)
	}
	return s.n
}

// AddDeadline attaches a statement that holds until a moment such as
// "2026-12-31T23:59:59Z", and returns its number.
func AddDeadline(cur realm, id int, text, until string) int {
	a := mustOwn(id, cur.Previous().Address())
	t, err := time.Parse(time.RFC3339, until)
	if err != nil {
		panic(`the deadline must look like "2026-12-31T23:59:59Z"`)
	}
	if !t.After(time.Now()) {
		panic("the deadline must be in the future")
	}
	return a.add(&statement{text: text, weight: 1, until: t.Unix()})
}

// AddConclusion attaches a statement that holds only while other claims hold,
// and returns its number. restsOn lists them as article.claim, for example
// "1.2, !3.1", where ! means that the claim must not hold. They may belong to
// any author and may be conclusions themselves.
func AddConclusion(cur realm, id int, text, restsOn string) int {
	a := mustOwn(id, cur.Previous().Address())
	s := &statement{text: text, weight: 1}
	for _, ref := range strings.Split(restsOn, ",") {
		ref = strings.TrimSpace(ref)
		not := strings.HasPrefix(ref, "!")
		left, right, _ := strings.Cut(strings.TrimPrefix(ref, "!"), ".")
		p := premise{atoi(left), atoi(right), not}
		if p.article == 0 || p.n == 0 {
			panic(`restsOn must list claims as article.claim, like "1.2, 3.1"`)
		}
		base := p.find()
		if base == nil {
			panic("no such claim: " + p.String())
		}
		for _, other := range s.restsOn {
			if other.same(p) {
				panic("a claim is listed twice: " + p.String())
			}
		}
		s.weight += base.weight
		if s.weight > maxWeight {
			panic("a conclusion can rest on at most " + itoa(maxWeight) + " claims, counting what those rest on")
		}
		s.restsOn = append(s.restsOn, p)
	}
	ref := premise{article: a.id, n: a.add(s)}
	for _, p := range s.restsOn {
		base := p.find()
		base.above = append(base.above, ref)
	}
	return s.n
}

// RemoveClaim removes one claim from an article.
func RemoveClaim(cur realm, id, number int) {
	a := mustOwn(id, cur.Previous().Address())
	for i, s := range a.claims {
		if s.n == number {
			a.claims = append(append([]*statement{}, a.claims[:i]...), a.claims[i+1:]...)
			ref := premise{article: a.id, n: s.n}
			if s.fact != nil {
				s.fact.citedBy = without(s.fact.citedBy, ref)
			}
			if s.other != nil {
				s.other.citedBy = without(s.other.citedBy, ref)
			}
			for _, p := range s.restsOn {
				if base := p.find(); base != nil {
					base.above = without(base.above, ref)
				}
			}
			a.touch()
			return
		}
	}
	panic("no such claim")
}

// Pick puts an article at the top of the front page, or takes it off again.
// Only the owner can. It changes nothing else: every article stays readable.
func Pick(cur realm, id int, on bool) {
	mustBeOwner(cur.Previous().Address())
	if getArticle(id) == nil {
		panic("no such article")
	}
	var next []int
	if on {
		next = append(next, id)
	}
	for _, old := range picks {
		if old != id && len(next) < maxPicks {
			next = append(next, old)
		}
	}
	picks = next
}

// OfferOwnership lets to become the owner of Kini by calling AcceptOwnership. The
// second step shows that somebody holds that key, or that a multisig works.
func OfferOwnership(cur realm, to address) {
	mustBeOwner(cur.Previous().Address())
	offered = to
}

// AcceptOwnership makes the caller the owner, if it was offered to them.
func AcceptOwnership(cur realm) {
	if caller := cur.Previous().Address(); caller != offered {
		panic("Kini was not offered to you")
	}
	owner, offered = offered, ""
	chain.Emit("OwnerChanged", "owner", owner.String())
}

func mustBeOwner(caller address) {
	if caller != owner {
		panic("only the owner of Kini can do this")
	}
}

// Status returns "TRUE", "NO LONGER TRUE", "STALE", "NO DATA" or, for a
// conclusion, "UNSUPPORTED", so other realms can act on it. It returns "" if
// there is no such claim.
func Status(id, number int) string {
	p := premise{article: id, n: number}
	if p.find() == nil {
		return ""
	}
	return newMemo().verdict(p, 0).String()
}

// Require stops the caller unless a claim is TRUE. One line makes a document
// part of the code that it describes:
//
//	kini.Require(1, 2)
func Require(id, number int) {
	switch status := Status(id, number); status {
	case "TRUE":
	case "":
		panic("claim " + premise{article: id, n: number}.String() + " does not exist")
	default:
		panic("claim " + premise{article: id, n: number}.String() + " does not hold: " + status)
	}
}

// StatusAt is Status with the values facts had at an earlier block, whether or
// not the claim existed then. Only the last changes of a fact are kept, so far
// enough back it is "NO DATA". Maximum ages are ignored, because the blocks of
// unchanged reports are not kept.
func StatusAt(id, number int, height int64) string {
	p := premise{article: id, n: number}
	if p.find() == nil || height < 1 {
		return ""
	}
	return newMemo().verdict(p, height).String()
}

// Title returns the title of an article, or "" if there is no such article.
func Title(id int) string {
	if a := getArticle(id); a != nil {
		return a.title
	}
	return ""
}

// Fact returns the latest value reported for a key and the block of that report.
func Fact(key string) (value string, height int64, ok bool) {
	f, found := facts.Get(key).(*fact)
	if !found || !f.reported() {
		return "", 0, false
	}
	return f.value(), f.height, true
}

func (p premise) find() *statement {
	if a := getArticle(p.article); a != nil {
		for _, s := range a.claims {
			if s.n == p.n {
				return s
			}
		}
	}
	return nil
}

func (p premise) same(q premise) bool { return p.article == q.article && p.n == q.n }

func (p premise) String() string { return itoa(p.article) + "." + itoa(p.n) }

// memo remembers what was worked out while one page is written or one question is
// answered, so that nothing is read twice. It must not outlive that.
type memo struct {
	histories map[int][]change
	verdicts  map[string]claim.Status
}

func newMemo() *memo { return &memo{map[int][]change{}, map[string]claim.Status{}} }

// history returns the changes of f, oldest first.
func (m *memo) history(f *fact) []change {
	out, ok := m.histories[f.id]
	if !ok {
		out = f.history()
		m.histories[f.id] = out
	}
	return out
}

// changeAt returns the change that gave f its value at a block or, for 0, now.
func (m *memo) changeAt(f *fact, at int64) (change, bool) {
	if !f.reported() {
		return change{}, false
	}
	if at == 0 {
		return f.last(), true
	}
	history := m.history(f)
	for i := len(history) - 1; i >= 0; i-- {
		if history[i].height <= at {
			return history[i], true
		}
	}
	return change{}, false
}

// premise is what p adds to a conclusion, at a block or, for 0, now.
func (m *memo) premise(p premise, at int64) claim.Status {
	if p.not && p.find() != nil {
		return claim.Not(m.verdict(p, at))
	}
	return m.verdict(p, at)
}

// verdict works out a statement at a block or, for 0, now, whatever p.not says.
func (m *memo) verdict(p premise, at int64) claim.Status {
	if at >= runtime.ChainHeight() {
		at = 0
	}
	key := p.String() + "@" + num(at)
	out, ok := m.verdicts[key]
	if !ok {
		out = m.evaluate(p.find(), at)
		m.verdicts[key] = out
	}
	return out
}

func (m *memo) evaluate(s *statement, at int64) claim.Status {
	if s == nil {
		return claim.Unsupported // its author removed it
	}
	if s.until != 0 {
		switch {
		case time.Now().Unix() < s.until:
			return claim.True // and at every block before this one too
		case at != 0:
			return claim.NoData // the time of an old block is not known
		}
		return claim.False
	}
	if s.fact == nil {
		var premises []claim.Status
		for _, p := range s.restsOn {
			premises = append(premises, m.premise(p, at))
		}
		return claim.Conclude(premises...)
	}
	c, ok := m.changeAt(s.fact, at)
	want := s.want
	if ok && s.other != nil {
		var other change
		other, ok = m.changeAt(s.other, at)
		want = other.value
	}
	if !ok {
		return claim.NoData
	}
	age := int64(0)
	if at == 0 {
		age = s.age()
	}
	return claim.Evaluate(c.value, s.op, want, age, s.maxAge)
}

// age is how many blocks ago the older of the facts in s was reported.
func (s *statement) age() int64 {
	height := s.fact.height
	if s.other != nil && s.other.height < height {
		height = s.other.height
	}
	return runtime.ChainHeight() - height
}

// changes lists the blocks at which a fact behind s changed, newest first, also
// through the claims it rests on, as far back as the kept changes go.
func (m *memo) changes(s *statement) []int64 {
	var out []int64
	for _, f := range []*fact{s.fact, s.other} {
		if f != nil {
			for _, c := range m.history(f) {
				out = insert(out, c.height)
			}
		}
	}
	for _, p := range s.restsOn {
		if base := p.find(); base != nil {
			for _, h := range m.changes(base) {
				out = insert(out, h)
			}
		}
	}
	return out
}

// insert keeps heights sorted, newest first, and free of repeats.
func insert(heights []int64, h int64) []int64 {
	i := 0
	for i < len(heights) && heights[i] > h {
		i++
	}
	if i < len(heights) && heights[i] == h {
		return heights
	}
	return append(heights[:i], append([]int64{h}, heights[i:]...)...)
}

// since is the block from which p has had its present status, as far back as the
// claim and the newest maxFlips changes go.
func (m *memo) since(p premise, s *statement) int64 {
	now, seen := m.verdict(p, 0), s.added
	for i, h := range m.changes(s) {
		if h <= s.added {
			return s.added
		}
		if m.verdict(p, h-1) != now {
			return h
		}
		if i == maxFlips {
			return h
		}
	}
	return seen
}

// flips is the story of p: the blocks at which its status changed since it was
// added, oldest first. Like StatusAt, it ignores maximum ages.
func (m *memo) flips(p premise, s *statement) string {
	heights := []int64{}
	for _, h := range m.changes(s) {
		if h <= s.added || len(heights) == maxFlips {
			break
		}
		heights = append(heights, h)
	}
	if len(heights) < maxFlips {
		heights = append(heights, s.added)
	}
	out, last := "", claim.Status(-1)
	for i := len(heights) - 1; i >= 0; i-- {
		st := m.verdict(p, heights[i])
		if st == last {
			continue
		}
		if out != "" {
			out += ","
		}
		out += "[" + num(heights[i]) + "," + quote(st.String()) + "]"
		last = st
	}
	return "[" + out + "]"
}

// left is how many blocks remain before s goes stale, once less than a fifth of
// its maximum age is left. Otherwise it is 0.
func (s *statement) left() int64 {
	if s.maxAge == 0 || !s.fact.reported() || (s.other != nil && !s.other.reported()) {
		return 0
	}
	if left := s.maxAge - s.age(); left > 0 && left*5 <= s.maxAge {
		return left
	}
	return 0
}

// factFor returns the fact stored under key, creating an unreported one if needed.
func factFor(key string) *fact {
	f, ok := facts.Get(key).(*fact)
	if !ok {
		f = &fact{id: facts.Size() + 1, key: key}
		facts.Set(key, f)
		factsByID.Set(idKey(f.id), f)
	}
	return f
}

func (f *fact) reported() bool { return f.log != "" }

func (f *fact) last() change { return parseChange(f.log[strings.LastIndex(f.log, "\n")+1:]) }

func (f *fact) value() string { return f.last().value }

// history returns the changes, oldest first.
func (f *fact) history() []change {
	out := []change{}
	if f.reported() {
		for _, line := range strings.Split(f.log, "\n") {
			out = append(out, parseChange(line))
		}
	}
	return out
}

// without returns refs less the first one that names the same statement as ref.
func without(refs []premise, ref premise) []premise {
	for i, got := range refs {
		if got.same(ref) {
			return append(append([]premise{}, refs[:i]...), refs[i+1:]...)
		}
	}
	return refs
}

// add checks what every statement needs, numbers s and stores it.
func (a *article) add(s *statement) int {
	if len(a.claims) >= maxClaims {
		panic("an article can hold at most " + itoa(maxClaims) + " claims")
	}
	if !validLine(s.text, maxText) {
		panic("the claim must be one line of 1 to " + itoa(maxText) + " bytes")
	}
	a.lastN++
	s.n, s.added = a.lastN, runtime.ChainHeight()
	a.claims = append(a.claims, s)
	a.touch()
	return s.n
}

func (a *article) touch() {
	a.revision++
	a.height = runtime.ChainHeight()
	chain.Emit("ArticleEdited", "article", itoa(a.id), "revision", itoa(a.revision))
}

func getArticle(id int) *article {
	a, _ := articles.Get(idKey(id)).(*article)
	return a
}

func mustOwn(id int, caller address) *article {
	a := getArticle(id)
	if a == nil {
		panic("no such article")
	}
	if a.author == caller {
		return a
	}
	for _, e := range a.editors {
		if e == caller {
			return a
		}
	}
	panic("only the author and the editors can change this article")
}

func remember(f *fact) {
	next, same := []int{f.id}, 1
	for _, id := range recent {
		if id == f.id || len(next) == maxRecent {
			continue
		}
		if factsByID.Get(idKey(id)).(*fact).source() == f.source() {
			if same == maxPerRealm {
				continue
			}
			same++
		}
		next = append(next, id)
	}
	recent = next
}

func (f *fact) source() string {
	source, _, _ := strings.Cut(f.key, ":")
	return source
}

func checkText(title, body string) {
	if !validLine(title, maxTitle) {
		panic("the title must be one line of 1 to " + itoa(maxTitle) + " bytes")
	}
	if strings.TrimSpace(body) == "" || len(body) > maxBody {
		panic("the body must be 1 to " + itoa(maxBody) + " bytes")
	}
}

// validLine accepts non-blank text without control characters.
func validLine(s string, max int) bool {
	if len(s) > max || strings.TrimSpace(s) == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < ' ' || s[i] == 0x7f {
			return false
		}
	}
	return true
}

func validName(s string) bool { return s != "" && len(s) <= maxName && only(s, "-_.") }

func isRealmPath(s string) bool {
	return strings.HasPrefix(s, "gno.land/r/") && only(s, "-_./")
}

func validKey(s string) bool {
	path, name, ok := strings.Cut(s, ":")
	return ok && len(s) <= maxKey && isRealmPath(path) && validName(name)
}

// only reports whether s holds just lower-case letters, digits and extra.
func only(s, extra string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') && strings.IndexByte(extra, c) < 0 {
			return false
		}
	}
	return true
}

func idKey(id int) string { return seqid.ID(id).String() }
