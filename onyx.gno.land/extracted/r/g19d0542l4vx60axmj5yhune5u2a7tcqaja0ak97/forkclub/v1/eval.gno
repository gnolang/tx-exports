package forkclub

import (
	"chain/runtime"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/policy/v0"

	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/commons/v1"
	"gno.land/r/sys/users"
)

// scanCap bounds how many posts one page evaluates, to stay inside the
// per-query budget.
const scanCap = 100

// judged is a commons post with this lens's verdict on it.
type judged struct {
	Post    commons.Post
	Verdict policy.Visibility
	Labels  []policy.Label
	Pinned  bool
	Failed  bool // the policy failed; only the labels decided
}

// effectiveLabels returns the club's labels on a post, plus the labels it
// inherits from its ancestors: those applied before each fork.
func effectiveLabels(c *Club, id uint64) []policy.Label {
	out := []policy.Label{}
	limit := ^uint64(0)
	for cl := c; cl != nil && !cl.virtual; {
		for _, l := range cl.labelsOn(id) {
			if l.Seq <= limit {
				out = append(out, l.Label)
			}
		}
		if !cl.InheritLabels || cl.Parent == "" {
			break
		}
		if cl.ForkSeq < limit {
			limit = cl.ForkSeq
		}
		next, ok := lookupClub(cl.Parent)
		if !ok {
			break
		}
		cl = next
	}
	return out
}

// judge evaluates one post through one club's policy.
func judge(c *Club, p commons.Post, height int64) judged {
	labels := effectiveLabels(c, p.ID)
	params := map[string]string{}
	for k, v := range c.Params {
		params[k] = v
	}
	view := policy.Post{
		ID:                p.ID,
		Parent:            p.Parent,
		Author:            p.Author,
		AuthorName:        nameOf(p.Author),
		AuthorFirstHeight: commons.FirstSeen(p.Author),
		Anchor:            p.Anchor,
		Body:              p.Body,
		Height:            p.Height,
		Retracted:         p.Retracted,
	}
	ctx := policy.Context{Club: c.ID, Height: height, Labels: labels, Params: params}

	var fn policy.Func = policy.Open
	if v := policies.Get(c.Policy); v != nil {
		fn = v.(*PolicyEntry).Fn
	}
	verdict, failed := safeEval(fn, view, ctx)
	return judged{Post: p, Verdict: verdict, Labels: labels, Pinned: ctx.HasLabel(policy.LabelPin), Failed: failed}
}

// safeEval runs a policy. If it panics or returns an unknown verdict, the
// moderators' labels decide alone (policy.Base), so a broken policy can
// neither blank a club nor un-hide spam. Recovering works because policies
// are plain functions from /p/ packages running in this realm's context; a
// panic that crossed a realm boundary could not be recovered (interrealm
// spec v2, section 9).
func safeEval(fn policy.Func, p policy.Post, c policy.Context) (v policy.Visibility, failed bool) {
	defer func() {
		if r := recover(); r != nil {
			v = policy.Base(p, c)
			failed = true
		}
	}()
	v = fn(p, c)
	if v != policy.Show && v != policy.Collapse && v != policy.Hide {
		return policy.Base(p, c), true
	}
	return v, false
}

// threadPage lists a club's threads below the post ID before (0 for the
// newest): up to n shown or folded, plus how many it hid and the ID to
// continue from. The first page starts with the club's pinned threads.
func threadPage(c *Club, before uint64, n int) (shown []judged, hidden int, next uint64) {
	height := runtime.ChainHeight()
	pinned := map[uint64]bool{}
	if before == 0 {
		for i := len(c.pins) - 1; i >= 0 && len(shown) < n; i-- {
			p, ok := commons.Get(c.pins[i])
			if !ok || p.Family != c.Family || p.Parent != 0 {
				continue
			}
			pinned[p.ID] = true
			if j := judge(c, p, height); j.Verdict != policy.Hide {
				shown = append(shown, j)
			}
		}
	}
	roots := commons.FamilyThreads(c.Family, before, scanCap)
	for _, p := range roots {
		if len(shown) >= n {
			break
		}
		next = p.ID
		if pinned[p.ID] {
			continue
		}
		if j := judge(c, p, height); j.Verdict == policy.Hide {
			hidden++
		} else {
			shown = append(shown, j)
		}
	}
	if len(roots) < scanCap && len(shown) < n {
		next = 0 // nothing older
	}
	return shown, hidden, next
}

// hiddenPosts returns up to n posts of the family that this club hides,
// newest threads first, checking at most scanCap posts.
func hiddenPosts(c *Club, n int) []judged {
	height := runtime.ChainHeight()
	out := []judged{}
	scanned := 0
	for _, root := range commons.FamilyThreads(c.Family, 0, 20) {
		posts := []commons.Post{root}
		replies, _ := commons.ThreadPage(root.ID, 0, scanCap)
		posts = append(posts, replies...)
		for _, p := range posts {
			if j := judge(c, p, height); j.Verdict == policy.Hide {
				out = append(out, j)
				if len(out) >= n {
					return out
				}
			}
			scanned++
			if scanned >= scanCap {
				return out
			}
		}
	}
	return out
}

// Verdict returns what a club shows for a post: "show", "collapse" or
// "hide". Other realms and clients can use it to mirror a lens.
func Verdict(clubID string, postID uint64) string {
	c, ok := lookupClub(clubID)
	if !ok {
		panic("club not found: " + clubID)
	}
	p, ok := commons.Get(postID)
	if !ok {
		panic("post not found")
	}
	if p.Family != c.Family {
		return policy.Hide.String()
	}
	return judge(c, p, runtime.ChainHeight()).Verdict.String()
}

func nameOf(addr address) string {
	u := users.ResolveAddress(addr)
	if u == nil {
		return ""
	}
	return u.Name()
}
