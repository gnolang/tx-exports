package blog

import (
	"strings"
	"time"

	pblog "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
)

// mustPost resolves the target post of an interaction. Author is a bech32
// string because it arrives from a frontend or a gnoweb path; it is
// canonicalized through address() and rejected unless valid and lowercase.
func mustPost(author, slug string) pblog.Post {
	addr, ok := parseAddress(author)
	if !ok {
		panic("invalid author")
	}
	if !pblog.ValidSlug(slug) {
		panic("invalid slug")
	}
	post, ok := postByAuthorSlug(addr, slug)
	if !ok {
		panic("post not found")
	}
	return post
}

// Like records one like from the caller. A second like from the same address
// is a no-op, so the count is exactly one per (post, address).
func Like(cur realm, author string, slug string) {
	assertDirectUserCall(cur)
	post := mustPost(author, slug)
	liker := cur.Previous().Address()
	key := pblog.LikeKey(pblog.PostKey(post.Author, post.Slug), liker)
	if likes.Has(key) {
		return
	}
	likes.Set(key, liker)
	increment(&likeCounts, pblog.PostKey(post.Author, post.Slug))
}

// Unlike removes the caller's like if present. A second unlike is a no-op.
func Unlike(cur realm, author string, slug string) {
	assertDirectUserCall(cur)
	post := mustPost(author, slug)
	liker := cur.Previous().Address()
	key := pblog.LikeKey(pblog.PostKey(post.Author, post.Slug), liker)
	if !likes.Has(key) {
		return
	}
	likes.Remove(key)
	decrement(&likeCounts, pblog.PostKey(post.Author, post.Slug))
}

// Comment appends a 1-2000 rune comment from the caller to a post.
func Comment(cur realm, author string, slug string, body string) {
	assertDirectUserCall(cur)
	post := mustPost(author, slug)
	body = strings.TrimSpace(body)
	if !pblog.ValidComment(body) {
		panic("invalid comment")
	}
	if nextCommentSequence == ^uint64(0) {
		panic("comment sequence overflow")
	}
	nextCommentSequence++
	comments.Set(pblog.CommentKey(pblog.PostKey(post.Author, post.Slug), nextCommentSequence), pblog.Comment{
		ID:        nextCommentSequence,
		Author:    cur.Previous().Address(),
		Body:      body,
		CreatedAt: time.Now().Unix(),
	})
	increment(&commentCounts, pblog.PostKey(post.Author, post.Slug))
}

// Repost records one repost from the caller with an optional comment. A
// second repost from the same address is a no-op.
func Repost(cur realm, author string, slug string, comment string) {
	assertDirectUserCall(cur)
	post := mustPost(author, slug)
	comment = strings.TrimSpace(comment)
	if !pblog.ValidRepostComment(comment) {
		panic("invalid repost comment")
	}
	reposter := cur.Previous().Address()
	key := pblog.RepostKey(pblog.PostKey(post.Author, post.Slug), reposter)
	if reposts.Has(key) {
		return
	}
	reposts.Set(key, pblog.Repost{
		Author:    reposter,
		Comment:   comment,
		CreatedAt: time.Now().Unix(),
	})
	increment(&repostCounts, pblog.PostKey(post.Author, post.Slug))
}
