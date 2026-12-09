package tc

import (
	"sort"
	"strings"

	"gno.land/r/nym-thoughtcrime001/tc/storage"
)

// Shared read queries used by both Render() and the JSON API. Every query
// touches a bounded number of entries, so pages stay under the query gas
// limit however large the forum grows.

const (
	// MaxSortScan bounds "top" sorting of a tag or a thread's replies: only
	// the newest MaxSortScan entries are ranked.
	MaxSortScan = 1000
	// MaxSearchScan bounds the naive search to the newest threads.
	MaxSearchScan = 500
	MaxSearchHits = 50
	TopTagsShown  = 12
)

func pageNum(page, total int) (p, pages, lo int) {
	pages = (total + PageSize - 1) / PageSize
	if pages == 0 {
		pages = 1
	}
	p = page
	if p < 1 {
		p = 1
	}
	if p > pages {
		p = pages
	}
	return p, pages, (p - 1) * PageSize
}

func window(n, lo int) (int, int) {
	if lo > n {
		lo = n
	}
	hi := lo + PageSize
	if hi > n {
		hi = n
	}
	return lo, hi
}

type byFn struct {
	n    int
	swap func(i, j int)
	less func(i, j int) bool
}

func (b *byFn) Len() int           { return b.n }
func (b *byFn) Less(i, j int) bool { return b.less(i, j) }
func (b *byFn) Swap(i, j int)      { b.swap(i, j) }

func normSort(s string) string {
	if s == "top" {
		return "top"
	}
	return "new"
}

// listThreads returns one page of threads (tag "" = all), newest first or by score.
func listThreads(tag, sortBy string, page int) (list []*storage.Thread, p, pages, total int) {
	if tag == "" {
		total = storage.ThreadCount()
		p, pages, lo := pageNum(page, total)
		if sortBy == "top" {
			return storage.Top(lo, PageSize), p, pages, total
		}
		return storage.Newest(lo, PageSize), p, pages, total
	}
	total = storage.TagSize(tag)
	if sortBy != "top" {
		p, pages, lo := pageNum(page, total)
		return storage.ByTag(tag, lo, PageSize), p, pages, total
	}
	all := storage.ByTag(tag, 0, MaxSortScan)
	sort.Sort(&byFn{n: len(all), swap: func(i, j int) { all[i], all[j] = all[j], all[i] }, less: func(i, j int) bool {
		return all[i].Score > all[j].Score || (all[i].Score == all[j].Score && all[i].ID > all[j].ID)
	}})
	total = len(all)
	p, pages, lo := pageNum(page, total)
	lo, hi := window(total, lo)
	return all[lo:hi], p, pages, total
}

// listReplies returns one page of a thread's replies, oldest first or by score.
func listReplies(t *storage.Thread, sortBy string, page int) (list []*storage.Reply, p, pages int) {
	total := t.ReplyCount()
	if sortBy != "top" {
		p, pages, lo := pageNum(page, total)
		return t.Replies(lo, PageSize), p, pages
	}
	all := t.Replies(0, MaxSortScan)
	sort.Sort(&byFn{n: len(all), swap: func(i, j int) { all[i], all[j] = all[j], all[i] }, less: func(i, j int) bool {
		return all[i].Score > all[j].Score || (all[i].Score == all[j].Score && all[i].ID < all[j].ID)
	}})
	p, pages, lo := pageNum(page, len(all))
	lo, hi := window(len(all), lo)
	return all[lo:hi], p, pages
}

// listUser returns one page of threads started by addr, newest first.
func listUser(addr string, page int) (list []*storage.Thread, p, pages int) {
	p, pages, lo := pageNum(page, storage.AuthorSize(addr))
	return storage.ByAuthor(addr, lo, PageSize), p, pages
}

// search is a naive case-insensitive text search over the newest threads.
func search(q string) []*storage.Thread {
	q = strings.ToLower(strings.TrimSpace(q))
	if q == "" {
		return nil
	}
	var out []*storage.Thread
	for _, t := range storage.Newest(0, MaxSearchScan) {
		if strings.Contains(strings.ToLower(t.Title), q) || strings.Contains(strings.ToLower(t.Body), q) {
			out = append(out, t)
			if len(out) == MaxSearchHits {
				break
			}
		}
	}
	return out
}

// snippet returns the first line of a post, at most 140 runes.
func snippet(b string) string {
	if i := strings.Index(b, "\n"); i >= 0 {
		b = b[:i]
	}
	n := 0
	for i := range b {
		if n == 140 {
			return b[:i] + "…"
		}
		n++
	}
	return b
}
