package forkclub

import (
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/policy/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/commons/v1"
	dao "gno.land/r/gov/dao"
)

const (
	// maxLenses caps how many lenses of one conversation a page compares.
	maxLenses = 20
	// MaxThreadPage caps how many posts one thread page or query returns,
	// so long posts stay inside the per-query budget.
	MaxThreadPage = 20
)

// ClubView describes a lens for apps and other realms. Read it with a
// free query, for example vm/qeval_json on ClubInfo("builders").
type ClubView struct {
	ID            string
	Name          string
	Family        string
	Parent        string
	Anchor        string
	Policy        string
	PolicyBuiltin bool
	Mods          []string
	ForkHeight    int64
	InheritLabels bool
	Posts         int
	Threads       int
	Lenses        int // lenses on the conversation, counted up to maxLenses
}

// PostView is one post as a lens shows it.
type PostView struct {
	ID         uint64
	Parent     uint64
	Root       uint64
	Depth      int
	Author     string
	AuthorName string
	Body       string
	Excerpt    string // the first line, shortened, for lists
	Height     int64
	Time       int64
	Replies    int // direct replies
	ThreadSize int // on a root: replies anywhere in the thread
	Retracted  bool
	Verdict    string   // show, collapse or hide
	Reasons    string   // why the lens folds or hides it
	Pinned     bool
	ShownIn    []string // other lenses with built-in policies that show it, when this one hides or folds it
}

// ClubInfo describes a club or an anchor root ("anchor:<anchor>").
func ClubInfo(clubID string) ClubView {
	return clubView(mustClub(clubID))
}

// Lenses lists the lenses on the club's conversation, root first, at most
// maxLenses.
func Lenses(clubID string) []ClubView {
	out := []ClubView{}
	for _, l := range familyLenses(mustClub(clubID)) {
		out = append(out, clubView(l))
	}
	return out
}

// ClubThreads lists up to n threads shown or folded by a lens, pinned
// first, starting below the post ID before (0 for the newest).
func ClubThreads(clubID string, before uint64, n int) []PostView {
	c := mustClub(clubID)
	if n <= 0 || n > threadsPerPage {
		n = threadsPerPage
	}
	shown, _, _ := threadPage(c, before, n)
	out := []PostView{}
	for _, j := range shown {
		out = append(out, postView(j, nil))
	}
	return out
}

// ThreadPosts returns one page of a thread as a lens shows it: the root
// first when after is 0, then up to n replies with IDs above after, oldest
// first. Hidden posts are included with Verdict "hide", so apps can say so.
// next is the cursor for the following page, 0 when there is none.
func ThreadPosts(clubID string, root, after uint64, n int) (posts []PostView, next uint64) {
	c := mustClub(clubID)
	if n <= 0 || n > MaxThreadPage {
		n = MaxThreadPage
	}
	posts = []PostView{}
	r, ok := commons.Get(root)
	if !ok || r.Family != c.Family || r.Parent != 0 {
		return posts, 0
	}
	page := []commons.Post{}
	if after == 0 {
		page = append(page, r)
		n--
	}
	replies, next := commons.ThreadPage(root, after, n)
	page = append(page, replies...)

	height := runtime.ChainHeight()
	others := otherLenses(c)
	for _, p := range page {
		j := judge(c, p, height)
		posts = append(posts, postView(j, shownIn(others, p, j, height)))
	}
	return posts, next
}

// PolicyNames lists the registered policies.
func PolicyNames() []string {
	out := []string{}
	policies.Iterate("", "", func(name string, _ any) bool {
		out = append(out, name)
		return false
	})
	return out
}

func clubView(c *Club) ClubView {
	mods := []string{}
	for _, m := range c.Mods {
		mods = append(mods, m.String())
	}
	posts, threads, _ := commons.FamilyInfo(c.Family)
	return ClubView{
		ID:            c.ID,
		Name:          c.Name,
		Family:        c.Family,
		Parent:        c.Parent,
		Anchor:        c.Anchor,
		Policy:        c.Policy,
		PolicyBuiltin: isBuiltinPolicy(c.Policy),
		Mods:          mods,
		ForkHeight:    c.ForkHeight,
		InheritLabels: c.InheritLabels,
		Posts:         posts,
		Threads:       threads,
		Lenses:        len(familyLenses(c)),
	}
}

func postView(j judged, shown []*Club) PostView {
	v := PostView{
		ID:         j.Post.ID,
		Parent:     j.Post.Parent,
		Root:       j.Post.Root,
		Depth:      j.Post.Depth,
		Author:     j.Post.Author.String(),
		AuthorName: nameOf(j.Post.Author),
		Body:       j.Post.Body,
		Excerpt:    title(j.Post),
		Height:     j.Post.Height,
		Time:       j.Post.Time,
		Replies:    j.Post.Replies,
		ThreadSize: j.Post.ThreadSize,
		Retracted:  j.Post.Retracted,
		Verdict:    j.Verdict.String(),
		Pinned:     j.Pinned,
	}
	if j.Verdict != policy.Show {
		v.Reasons = reasons(j)
	}
	for _, l := range shown {
		v.ShownIn = append(v.ShownIn, l.ID)
	}
	return v
}

func isBuiltinPolicy(name string) bool {
	v := policies.Get(name)
	return v != nil && v.(*PolicyEntry).Builtin
}

// familyLenses returns the root lens of c's conversation and the forks
// below it, depth first, at most maxLenses.
func familyLenses(c *Club) []*Club {
	root, ok := familyRoot(c.Family)
	if !ok {
		root = c
	}
	out := []*Club{}
	var walk func(cl *Club, depth int)
	walk = func(cl *Club, depth int) {
		if len(out) >= maxLenses || depth > 8 {
			return
		}
		out = append(out, cl)
		children.Iterate(cl.ID+"\x00", cl.ID+"\x01", func(k string, _ any) bool {
			if child, ok := lookupClub(k[len(cl.ID)+1:]); ok {
				walk(child, depth+1)
			}
			return len(out) >= maxLenses
		})
	}
	walk(root, 0)
	return out
}

// otherLenses returns the other lenses of c's conversation that use a
// built-in policy. Only those are evaluated on c's pages, so a custom
// policy chosen by some fork can never break another club's pages.
func otherLenses(c *Club) []*Club {
	out := []*Club{}
	for _, l := range familyLenses(c) {
		if l.ID != c.ID && isBuiltinPolicy(l.Policy) {
			out = append(out, l)
		}
	}
	return out
}

// shownIn lists the other lenses that show a post this lens hides or folds.
func shownIn(others []*Club, p commons.Post, j judged, height int64) []*Club {
	out := []*Club{}
	if j.Verdict == policy.Show {
		return out
	}
	for _, l := range others {
		if judge(l, p, height).Verdict == policy.Show {
			out = append(out, l)
			if len(out) >= 5 {
				break
			}
		}
	}
	return out
}

// LabelView is one of a club's own labels.
type LabelView struct {
	Post   uint64
	Kind   string
	By     string
	Height int64
	Reason string
}

// ClubLabels returns a club's own labels (not inherited ones), oldest post
// first, at most 500. With the log, it lets a later lens version or an
// outside app rebuild or audit the club's moderation.
func ClubLabels(clubID string) []LabelView {
	c := mustClub(clubID)
	out := []LabelView{}
	if c.labels == nil {
		return out
	}
	c.labels.Iterate("", "", func(k string, v any) bool {
		id, _ := seqid.FromBinary(k)
		for _, l := range v.([]storedLabel) {
			out = append(out, LabelView{Post: uint64(id), Kind: l.Kind, By: l.By.String(), Height: l.Height, Reason: l.Reason})
		}
		return len(out) >= 500
	})
	return out
}

// ClubLog returns up to n entries of a club's moderation log, newest first.
func ClubLog(clubID string, n int) []LogEntry {
	c := mustClub(clubID)
	if n <= 0 || n > 200 {
		n = 200
	}
	out := []LogEntry{}
	for ci := len(c.logs) - 1; ci >= 0 && len(out) < n; ci-- {
		chunk := c.logs[ci]
		for i := len(chunk) - 1; i >= 0 && len(out) < n; i-- {
			out = append(out, chunk[i])
		}
	}
	return out
}

// --- fork tree drawing ---

// forkTreeSVG draws a conversation's lenses as a tree, as a data URI that
// gnoweb renders as an image. The current lens is highlighted.
func forkTreeSVG(c *Club) string {
	type row struct {
		club   *Club
		depth  int
		parent int
	}
	lenses := familyLenses(c)
	index := map[string]int{}
	rows := []row{}
	maxDepth := 0
	for i, l := range lenses {
		index[l.ID] = i
		r := row{club: l, parent: -1}
		if p, ok := index[l.Parent]; ok && l.Parent != "" {
			r.parent = p
			r.depth = rows[p].depth + 1
		}
		if r.depth > maxDepth {
			maxDepth = r.depth
		}
		rows = append(rows, r)
	}

	const rowH, indent, boxW, boxH, pad = 48, 40, 300, 34, 12
	width := pad*2 + maxDepth*indent + boxW
	height := pad*2 + len(rows)*rowH - (rowH - boxH)
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(width) +
		`" height="` + strconv.Itoa(height) + `" font-family="sans-serif" font-size="13">`)
	for i, r := range rows {
		x := pad + r.depth*indent
		y := pad + i*rowH
		if r.parent >= 0 {
			px := pad + rows[r.parent].depth*indent + 14
			py := pad + r.parent*rowH + boxH
			b.WriteString(`<path d="M` + strconv.Itoa(px) + ` ` + strconv.Itoa(py) + `V` + strconv.Itoa(y+boxH/2) +
				`H` + strconv.Itoa(x) + `" fill="none" stroke="#8a8a8a" stroke-width="1.25"/>`)
		}
		stroke, text, weight := "#8a8a8a", "#8a8a8a", "400"
		if r.club.ID == c.ID {
			stroke, text, weight = "#3b82f6", "#3b82f6", "600"
		}
		b.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" width="` + strconv.Itoa(boxW) +
			`" height="` + strconv.Itoa(boxH) + `" rx="6" fill="none" stroke="` + stroke + `" stroke-width="1.5"/>`)
		b.WriteString(`<text x="` + strconv.Itoa(x+10) + `" y="` + strconv.Itoa(y+22) + `" fill="` + text +
			`" font-weight="` + weight + `">` + xmlEscape(truncateRunes(r.club.Name, 26)) + ` · ` +
			xmlEscape(r.club.Policy) + `</text>`)
	}
	b.WriteString(`</svg>`)
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String()))
}

func truncateRunes(s string, n int) string {
	i := 0
	for pos := range s {
		if i == n {
			return s[:pos] + "…"
		}
		i++
	}
	return s
}

func xmlEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;")
	return r.Replace(s)
}

// --- GovDAO ---

// govTitle returns the title of GovDAO proposal id, if it exists.
func govTitle(id int64) (string, bool) {
	p, err := dao.GetProposal(dao.ProposalID(id))
	if err != nil || p == nil {
		return "", false
	}
	return p.Title(), true
}

// latestProposal finds the highest existing GovDAO proposal ID, assuming
// IDs are sequential from 0.
func latestProposal() (int64, bool) {
	if _, ok := govTitle(0); !ok {
		return 0, false
	}
	lo, hi := int64(0), int64(1)
	for {
		if _, ok := govTitle(hi); !ok {
			break
		}
		lo = hi
		hi *= 2
		if hi > 1<<20 {
			return lo, true
		}
	}
	for hi-lo > 1 { // lo exists, hi does not
		mid := (lo + hi) / 2
		if _, ok := govTitle(mid); ok {
			lo = mid
		} else {
			hi = mid
		}
	}
	return lo, true
}

// govID returns the proposal number of a GovDAO anchor. The number must be
// written canonically, so "021" or "+21" never pass as proposal 21.
func govID(anchor string) (int64, bool) {
	if !strings.HasPrefix(anchor, GovPrefix) {
		return 0, false
	}
	suffix := strings.TrimPrefix(anchor, GovPrefix)
	n, err := strconv.ParseInt(suffix, 10, 64)
	if err != nil || n < 0 || strconv.FormatInt(n, 10) != suffix {
		return 0, false
	}
	return n, true
}
