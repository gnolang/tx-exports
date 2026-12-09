// Package blog is a single-author blog. Posts live on-chain and are shown
// through Render, so gnoweb serves them with no frontend.
//
// It is a thin layer over gno.land/p/gnoland/blog/v0, the package behind the
// official gno.land blog. This realm adds one rule the official one does not
// need: only the address that deployed it can publish, edit or remove posts.
// There are no moderators, no comments and no admin roles.
package blog

import (
	"strings"
	"time"

	"chain/runtime/unsafe"

	"gno.land/p/gnoland/blog/v0"
)

const (
	blogTitle = "Emmanuel on Gno"
	// prefix is this realm's path, used for post and tag links.
	prefix = "/r/emman442/blog:"

	maxSlugLen  = 80
	maxTagLen   = 30
	maxTags     = 8
	maxBodyLen  = 100_000
	maxTitleLen = 140
)

var (
	// owner is the address that deployed this realm.
	owner = unsafe.OriginCaller()

	b = &blog.Blog{
		Title:  blogTitle,
		Prefix: prefix,
	}
)

// Owner returns the only address that can change the blog.
func Owner() address { return owner }

// AddPost publishes a post. Only the owner can call it.
//
// slug is the URL name, lowercase letters, digits and hyphens. publicationDate
// is RFC3339, for example 2026-12-10T09:00:00Z, or empty for the block time.
// authors and tags are comma separated lists.
func AddPost(cur realm, slug, title, body, publicationDate, authors, tags string) {
	assertOwner(cur)
	validate(slug, title, body)
	err := b.NewPost(owner, slug, title, body, publicationDate, splitList(authors), splitTags(tags))
	checkErr(err)
}

// EditPost replaces an existing post. Only the owner can call it. An empty
// publicationDate keeps the post's original date.
//
// The post is removed and added again instead of updated in place, because
// the package's Update leaves stale list entries behind when a title or date
// changes.
func EditPost(cur realm, slug, title, body, publicationDate, authors, tags string) {
	assertOwner(cur)
	validate(slug, title, body)
	old := b.GetPost(slug)
	if old == nil {
		panic("blog: no post with that slug")
	}
	if publicationDate == "" {
		publicationDate = old.CreatedAt.Format(time.RFC3339)
	}
	publisher := old.Publisher
	b.RemovePost(slug)
	err := b.NewPost(publisher, slug, title, body, publicationDate, splitList(authors), splitTags(tags))
	checkErr(err)
}

// RemovePost deletes a post. Only the owner can call it.
func RemovePost(cur realm, slug string) {
	assertOwner(cur)
	if b.GetPost(slug) == nil {
		panic("blog: no post with that slug")
	}
	b.RemovePost(slug)
}

// PostExists reports whether a post with this slug exists.
func PostExists(slug string) bool { return b.GetPost(slug) != nil }

// PostCount is the number of published posts.
func PostCount() int { return b.Posts.Size() }

// Render serves the post list at "", a post at "p/SLUG" and a tag at "t/TAG".
func Render(path string) string { return b.Render(path) }

// RenderLastPostsWidget lists the newest posts, for other realms to embed.
func RenderLastPostsWidget(limit int) string { return b.RenderLastPostsWidget(limit) }

func assertOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("blog: only the owner can change the blog")
	}
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}

// validate keeps slugs and sizes sane. The slug becomes part of a link, so it
// is limited to characters that need no escaping.
func validate(slug, title, body string) {
	if slug == "" || len(slug) > maxSlugLen {
		panic("blog: slug must be 1 to 80 characters")
	}
	if !safeName(slug) {
		panic("blog: slug can only use lowercase letters, digits and hyphens")
	}
	if strings.TrimSpace(title) == "" || len(title) > maxTitleLen {
		panic("blog: title must be 1 to 140 characters")
	}
	if strings.ContainsAny(title, "\n\r") {
		panic("blog: title must be a single line")
	}
	if strings.TrimSpace(body) == "" {
		panic("blog: body is empty")
	}
	if len(body) > maxBodyLen {
		panic("blog: body is longer than 100000 characters")
	}
}

func safeName(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

// splitList splits a comma separated list, trimming spaces and dropping
// empty items.
func splitList(s string) []string {
	var out []string
	for _, part := range strings.Split(s, ",") {
		part = strings.TrimSpace(part)
		if part != "" {
			out = append(out, part)
		}
	}
	return out
}

// splitTags is splitList for tags, which become link names and so follow the
// same character rules as slugs.
func splitTags(s string) []string {
	tags := splitList(s)
	if len(tags) > maxTags {
		panic("blog: at most 8 tags")
	}
	for _, t := range tags {
		if len(t) > maxTagLen || !safeName(t) {
			panic("blog: tags can only use lowercase letters, digits and hyphens, up to 30 characters")
		}
	}
	return tags
}
