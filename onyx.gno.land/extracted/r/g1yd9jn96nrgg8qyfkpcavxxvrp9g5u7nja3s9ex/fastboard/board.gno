// Package fastboard is slowboard with every Assayer finding fixed. It keeps
// the same public API (AddPost, Like, Delete, SetTitle, TopAuthor, Render) so
// the same bench config measures both and `assayer diff` shows the gain.
//
//   - posts live in an avl.Tree: an append persists O(log n) nodes, not the
//     whole slice (AS-T01), and Delete is tree.Remove (AS-T03)
//   - likes are a field of the post, so a like rewrites one object (AS-T01)
//   - post bodies and titles are length-capped (AS-T02)
//   - SetTitle is owner-only and ownership can be transferred (AS-S06, AS-S07)
//   - TopAuthor reads a ranking index instead of a nested loop (AS-G04)
//   - Render is paginated with pager and uses strings.Builder (AS-G02, AS-G03)
package fastboard

import (
	"strconv"
	"strings"

	guard "gno.land/p/g1yd9jn96nrgg8qyfkpcavxxvrp9g5u7nja3s9ex/guard/v0"
	pager "gno.land/p/g1yd9jn96nrgg8qyfkpcavxxvrp9g5u7nja3s9ex/pager/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

const (
	// MaxBodyLen caps the size of one post.
	MaxBodyLen = 280
	// MaxTitleLen caps the board title.
	MaxTitleLen = 64
)

// Post is one guestbook entry.
type Post struct {
	ID     int
	Author address
	Body   string
	Likes  int
}

var (
	owner   = ownable.NewWithAddress("g1yd9jn96nrgg8qyfkpcavxxvrp9g5u7nja3s9ex")
	title   = "Fast board"
	posts   = avl.NewTree() // padded id -> *Post
	counts  = avl.NewTree() // author -> int (posts by author)
	ranking = avl.NewTree() // padded count + "|" + author -> author
	nextID  = 0
)

// AddPost adds a message and returns its id.
func AddPost(cur realm, body string) int {
	guard.RequireNonEmpty(body, "body")
	guard.RequireMaxLen(body, MaxBodyLen, "body")
	author := cur.Previous().Address()
	id := nextID
	nextID++
	posts.Set(pad(id), &Post{ID: id, Author: author, Body: body})
	bump(author, 1)
	return id
}

// Like adds one like to a post.
func Like(cur realm, id int) {
	getPost(id).Likes++
}

// Delete removes one of the caller's posts.
func Delete(cur realm, id int) {
	p := getPost(id)
	if p.Author != cur.Previous().Address() {
		panic("not your post")
	}
	posts.Remove(pad(id))
	bump(p.Author, -1)
}

// SetTitle changes the board title. Owner only.
func SetTitle(cur realm, t string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	guard.RequireMaxLen(t, MaxTitleLen, "title")
	title = t
}

// TransferOwnership hands the board to a new owner. Owner only.
func TransferOwnership(cur realm, newOwner address) {
	if err := owner.TransferOwnership(0, cur, newOwner); err != nil {
		panic(err)
	}
}

// TopAuthor returns the author with the most posts, in O(log n).
func TopAuthor() string {
	if ranking.Size() == 0 {
		return ""
	}
	_, v := ranking.GetByIndex(ranking.Size() - 1)
	a, _ := v.(address)
	return a.String()
}

// Count returns the number of posts.
func Count() int { return posts.Size() }

// Render lists posts newest first, one page at a time.
func Render(path string) string {
	offset, limit := pager.Parse(path)
	page := pager.Of(posts, offset, limit, true)

	var b strings.Builder
	b.WriteString("# " + title + "\n\n")
	for _, it := range page.Items {
		p, ok := it.Value.(*Post)
		if !ok {
			continue
		}
		b.WriteString(strconv.Itoa(p.ID) + ". " + p.Body + " (" + strconv.Itoa(p.Likes) + " likes)\n")
	}
	b.WriteString(page.Nav(""))
	b.WriteString("\n" + strconv.Itoa(posts.Size()) + " posts\n")
	return b.String()
}

func getPost(id int) *Post {
	v := posts.Get(pad(id))
	if v == nil {
		panic("no such post")
	}
	p, ok := v.(*Post)
	if !ok {
		panic("corrupt post")
	}
	return p
}

// bump moves author's post count by delta and keeps the ranking index in sync.
func bump(author address, delta int) {
	key := author.String()
	n := 0
	if v := counts.Get(key); v != nil {
		n, _ = v.(int)
		ranking.Remove(pad(n) + "|" + key)
	}
	n += delta
	if n <= 0 {
		counts.Remove(key)
		return
	}
	counts.Set(key, n)
	ranking.Set(pad(n)+"|"+key, author)
}

// pad gives fixed-width keys so avl order matches numeric order.
func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
