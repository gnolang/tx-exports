package blog

import (
	"strconv"
	"strings"
	"time"

	pblog "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
	susers "gno.land/r/sys/users"
)

const (
	blogRealmPath   = "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
	marketRealmPath = "gno.land/r/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"

	indexPageSize   = uint64(20)
	listingPageSize = uint64(50)
	commentPageSize = uint64(20)
)

// Render serves the gnoweb views of the blog:
//
//	""            index, newest 20 posts
//	"@author:slug" one post
//	"@author"      one author's posts
//	"t/tag"        one tag's posts
//
// Every author-supplied string goes through pblog escaping before it is
// concatenated into the returned markdown.
func Render(path string) string {
	route := strings.TrimPrefix(path, "/")
	switch {
	case route == "":
		return renderIndex()
	case strings.HasPrefix(route, "@"):
		return renderAuthorRoute(route[1:])
	case strings.HasPrefix(route, "t/"):
		return renderTag(strings.TrimPrefix(route, "t/"))
	default:
		return renderNotFound()
	}
}

func realmLink() string {
	return "/r/" + strings.TrimPrefix(blogRealmPath, "gno.land/r/")
}

func postLink(post pblog.Post) string {
	return realmLink() + ":@" + post.Author.String() + ":" + post.Slug
}

func authorLink(author address) string {
	return realmLink() + ":@" + author.String()
}

func tagLink(tag string) string {
	return realmLink() + ":t/" + tag
}

func marketLink(marketID int64) string {
	return "/r/" + strings.TrimPrefix(marketRealmPath, "gno.land/r/") + ":market/" + strconv.FormatInt(marketID, 10)
}

// displayName resolves an address to its registered name at render time and
// falls back to a shortened address. Names can change or be transferred, so
// the address stays the identity everywhere else in the realm.
func displayName(author address) string {
	if user := susers.ResolveAddress(author); user != nil {
		if name := user.Name(); name != "" {
			return pblog.InlineText("@" + name)
		}
	}
	return pblog.InlineText(shortAddress(author))
}

func shortAddress(author address) string {
	text := author.String()
	if text == "" {
		return "unknown"
	}
	if len(text) <= 16 {
		return text
	}
	return text[:8] + "..." + text[len(text)-5:]
}

func formatDate(seconds int64) string {
	if seconds <= 0 {
		return "unknown date"
	}
	return time.Unix(seconds, 0).UTC().Format("2006-01-02")
}

func writeTags(b *strings.Builder, tags string) {
	list := pblog.NormalizeTags(tags)
	for i, tag := range list {
		if i > 0 {
			b.WriteString(" ")
		}
		b.WriteString("[`")
		b.WriteString(pblog.InlineText(tag))
		b.WriteString("`](")
		b.WriteString(tagLink(tag))
		b.WriteString(")")
	}
}

func writePostCard(b *strings.Builder, post pblog.Post) {
	b.WriteString("## [")
	b.WriteString(pblog.InlineText(post.Title))
	b.WriteString("](")
	b.WriteString(postLink(post))
	b.WriteString(")\n\n")
	b.WriteString("by [")
	b.WriteString(displayName(post.Author))
	b.WriteString("](")
	b.WriteString(authorLink(post.Author))
	b.WriteString(") · ")
	b.WriteString(formatDate(post.CreatedAt))
	if post.Tags != "" {
		b.WriteString(" · ")
		writeTags(b, post.Tags)
	}
	b.WriteString("\n\n")
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# Vinalize Blog\n\n")
	b.WriteString("On-chain posts written by the Vinalize community. Publish, edit, like, comment and repost directly through this realm.\n\n")
	posts := ListPosts(indexPageSize, 0)
	if len(posts) == 0 {
		b.WriteString("No posts yet. Publish the first one with `Publish(slug, title, tags, body, marketID)`.\n")
		return b.String()
	}
	for _, post := range posts {
		writePostCard(&b, post)
	}
	return b.String()
}

func renderAuthorRoute(rest string) string {
	separator := strings.Index(rest, ":")
	if separator < 0 {
		return renderAuthor(rest)
	}
	return renderPost(rest[:separator], rest[separator+1:])
}

func renderAuthor(authorText string) string {
	addr, ok := parseAddress(authorText)
	if !ok {
		return renderNotFound()
	}
	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(displayName(addr))
	b.WriteString("\n\n")
	b.WriteString("`")
	b.WriteString(addr.String())
	b.WriteString("`\n\n")
	posts := ListPostsByAuthor(authorText, listingPageSize, 0)
	if len(posts) == 0 {
		b.WriteString("No posts by this author yet.\n")
		return b.String()
	}
	for _, post := range posts {
		writePostCard(&b, post)
	}
	return b.String()
}

func renderTag(tagText string) string {
	tag := pblog.NormalizeTag(tagText)
	if !pblog.ValidTag(tag) {
		return renderNotFound()
	}
	var b strings.Builder
	b.WriteString("# Tag: `")
	b.WriteString(pblog.InlineText(tag))
	b.WriteString("`\n\n")
	posts := ListPostsByTag(tag, listingPageSize, 0)
	if len(posts) == 0 {
		b.WriteString("No posts with this tag yet.\n")
		return b.String()
	}
	for _, post := range posts {
		writePostCard(&b, post)
	}
	return b.String()
}

func renderPost(authorText, slug string) string {
	post, ok := lookupPost(authorText, slug)
	if !ok {
		return renderNotFound()
	}
	key := pblog.PostKey(post.Author, post.Slug)

	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(pblog.InlineText(post.Title))
	b.WriteString("\n\n")
	b.WriteString("by [")
	b.WriteString(displayName(post.Author))
	b.WriteString("](")
	b.WriteString(authorLink(post.Author))
	b.WriteString(") · ")
	b.WriteString(formatDate(post.CreatedAt))
	if post.UpdatedAt > post.CreatedAt {
		b.WriteString(" · edited ")
		b.WriteString(formatDate(post.UpdatedAt))
	}
	b.WriteString("\n\n")
	if post.Tags != "" {
		b.WriteString("Tags: ")
		writeTags(&b, post.Tags)
		b.WriteString("\n\n")
	}
	if post.MarketID > 0 {
		b.WriteString("Market: [")
		b.WriteString("#")
		b.WriteString(strconv.FormatInt(post.MarketID, 10))
		b.WriteString("](")
		b.WriteString(marketLink(post.MarketID))
		b.WriteString(")\n\n")
	}
	b.WriteString(pblog.SafeBody(post.Body))
	b.WriteString("\n\n---\n\n")
	b.WriteString("Likes: ")
	b.WriteString(strconv.FormatInt(countIn(&likeCounts, key), 10))
	b.WriteString(" · Comments: ")
	b.WriteString(strconv.FormatInt(countIn(&commentCounts, key), 10))
	b.WriteString(" · Reposts: ")
	b.WriteString(strconv.FormatInt(countIn(&repostCounts, key), 10))
	b.WriteString("\n\n")
	b.WriteString("`Like(author, slug)` · `Unlike(author, slug)` · `Comment(author, slug, body)` · `Repost(author, slug, comment)`\n")

	comments := GetComments(authorText, slug, commentPageSize)
	if len(comments) > 0 {
		b.WriteString("\n## Comments\n\n")
		for _, comment := range comments {
			b.WriteString("- **")
			b.WriteString(displayName(comment.Author))
			b.WriteString("** · ")
			b.WriteString(formatDate(comment.CreatedAt))
			b.WriteString(": ")
			b.WriteString(pblog.InlineText(comment.Body))
			b.WriteString("\n")
		}
	}
	b.WriteString("\n[All posts](")
	b.WriteString(realmLink())
	b.WriteString(")\n")
	return b.String()
}

func renderNotFound() string {
	return "# Vinalize Blog\n\nThat page was not found. [Back to the blog](" + realmLink() + ").\n"
}
