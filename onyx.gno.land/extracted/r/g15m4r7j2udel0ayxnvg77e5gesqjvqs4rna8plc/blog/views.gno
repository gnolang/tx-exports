package blog

import (
	"strconv"
	"strings"

	pblog "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
	"gno.land/p/nt/avl/v0"
)

// maxListLimit bounds every listing read so a frontend cannot force the realm
// to walk an unbounded slice in one call.
const maxListLimit = uint64(100)

func boundedLimit(limit uint64) uint64 {
	if limit == 0 || limit > maxListLimit {
		return maxListLimit
	}
	return limit
}

func lookupPost(author, slug string) (pblog.Post, bool) {
	addr, ok := parseAddress(author)
	if !ok || !pblog.ValidSlug(slug) {
		return pblog.Post{}, false
	}
	return postByAuthorSlug(addr, slug)
}

// GetPost returns the post, or the zero Post when it does not exist
// (post.Author.IsValid() is the existence check).
func GetPost(author string, slug string) pblog.Post {
	post, _ := lookupPost(author, slug)
	return post
}

// listIndex walks one index newest-first with limit/offset pagination. A zero
// limit means the maximum page size.
func listIndex(tree *avl.Tree, prefix string, limit, offset uint64) []pblog.Post {
	out := []pblog.Post{}
	// offset is compared against the whole tree size, an upper bound for any
	// prefix range, so the int conversion below can never overflow.
	if offset >= uint64(tree.Size()) {
		return out
	}
	maximum := boundedLimit(limit)
	start, end := "", ""
	if prefix != "" {
		start, end = pblog.PrefixRange(prefix)
	}
	skipped := uint64(0)
	tree.ReverseIterate(start, end, func(_ string, value any) bool {
		key, ok := value.(string)
		if !ok {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		post, ok := postByKey(key)
		if !ok {
			return false
		}
		out = append(out, post)
		return uint64(len(out)) >= maximum
	})
	return out
}

// ListPosts returns the newest posts across all authors.
func ListPosts(limit, offset uint64) []pblog.Post {
	return listIndex(&postOrder, "", limit, offset)
}

// ListPostsByAuthor returns one author's posts, newest first.
func ListPostsByAuthor(author string, limit, offset uint64) []pblog.Post {
	addr, ok := parseAddress(author)
	if !ok {
		return []pblog.Post{}
	}
	return listIndex(&authorIndex, addr.String()+":", limit, offset)
}

// ListPostsByTag returns the posts carrying one tag, newest first.
func ListPostsByTag(tag string, limit, offset uint64) []pblog.Post {
	tag = pblog.NormalizeTag(tag)
	if !pblog.ValidTag(tag) {
		return []pblog.Post{}
	}
	return listIndex(&tagIndex, tag+":", limit, offset)
}

// ListPostsByMarket returns the posts attached to one market, newest first.
func ListPostsByMarket(marketID int64, limit, offset uint64) []pblog.Post {
	if marketID < 0 {
		return []pblog.Post{}
	}
	return listIndex(&marketIndex, pblog.OrderedSequence(uint64(marketID))+":", limit, offset)
}

// GetLikes returns the like count of a post.
func GetLikes(author, slug string) int64 {
	post, ok := lookupPost(author, slug)
	if !ok {
		return 0
	}
	return countIn(&likeCounts, pblog.PostKey(post.Author, post.Slug))
}

// GetComments returns the newest comments of a post, up to limit.
func GetComments(author, slug string, limit uint64) []pblog.Comment {
	post, ok := lookupPost(author, slug)
	if !ok {
		return []pblog.Comment{}
	}
	maximum := boundedLimit(limit)
	out := []pblog.Comment{}
	start, end := pblog.PrefixRange(pblog.PostKey(post.Author, post.Slug) + ":")
	comments.ReverseIterate(start, end, func(_ string, value any) bool {
		comment, ok := value.(pblog.Comment)
		if !ok {
			return false
		}
		out = append(out, comment)
		return uint64(len(out)) >= maximum
	})
	return out
}

// GetReposts returns the repost count of a post.
func GetReposts(author, slug string) int64 {
	post, ok := lookupPost(author, slug)
	if !ok {
		return 0
	}
	return countIn(&repostCounts, pblog.PostKey(post.Author, post.Slug))
}

func writePostJSON(b *strings.Builder, post pblog.Post, includeBody bool) {
	key := pblog.PostKey(post.Author, post.Slug)
	b.WriteString(`{"author":`)
	b.WriteString(pblog.JSONString(post.Author.String()))
	b.WriteString(`,"slug":`)
	b.WriteString(pblog.JSONString(post.Slug))
	b.WriteString(`,"title":`)
	b.WriteString(pblog.JSONString(post.Title))
	b.WriteString(`,"tags":`)
	b.WriteString(pblog.JSONString(post.Tags))
	if includeBody {
		b.WriteString(`,"body":`)
		b.WriteString(pblog.JSONString(post.Body))
	}
	b.WriteString(`,"marketId":"`)
	b.WriteString(strconv.FormatInt(post.MarketID, 10))
	b.WriteString(`","createdAt":"`)
	b.WriteString(strconv.FormatInt(post.CreatedAt, 10))
	b.WriteString(`","updatedAt":"`)
	b.WriteString(strconv.FormatInt(post.UpdatedAt, 10))
	b.WriteString(`","likes":`)
	b.WriteString(strconv.FormatInt(countIn(&likeCounts, key), 10))
	b.WriteString(`,"comments":`)
	b.WriteString(strconv.FormatInt(countIn(&commentCounts, key), 10))
	b.WriteString(`,"reposts":`)
	b.WriteString(strconv.FormatInt(countIn(&repostCounts, key), 10))
	b.WriteByte('}')
}

// GetPostsJSON is the frontend listing view. It never returns markdown.
func GetPostsJSON(limit, offset uint64) string {
	var b strings.Builder
	b.WriteString(`{"posts":[`)
	for i, post := range ListPosts(limit, offset) {
		if i > 0 {
			b.WriteByte(',')
		}
		writePostJSON(&b, post, false)
	}
	b.WriteString(`]}`)
	return b.String()
}

// GetPostJSON is the frontend detail view, or "null" when missing.
func GetPostJSON(author, slug string) string {
	post, ok := lookupPost(author, slug)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writePostJSON(&b, post, true)
	return b.String()
}

// GetCommentsJSON is the frontend comment view.
func GetCommentsJSON(author, slug string, limit uint64) string {
	var b strings.Builder
	b.WriteString(`{"comments":[`)
	for i, comment := range GetComments(author, slug, limit) {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"id":"`)
		b.WriteString(strconv.FormatUint(comment.ID, 10))
		b.WriteString(`","author":`)
		b.WriteString(pblog.JSONString(comment.Author.String()))
		b.WriteString(`,"body":`)
		b.WriteString(pblog.JSONString(comment.Body))
		b.WriteString(`,"createdAt":"`)
		b.WriteString(strconv.FormatInt(comment.CreatedAt, 10))
		b.WriteString(`"}`)
	}
	b.WriteString(`]}`)
	return b.String()
}
