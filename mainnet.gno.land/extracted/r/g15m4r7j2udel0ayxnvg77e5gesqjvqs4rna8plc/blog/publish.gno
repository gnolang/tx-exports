package blog

import (
	"strings"
	"time"

	pblog "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
)

// requireDirectUserCall is the shared guard for every state-changing entry
// point: the realm must be the current realm and its immediate caller must be
// a user account, so cur.Previous().Address() is the transaction signer and
// never an intermediate contract realm.
//
// The leading sentinel keeps this a non-crossing helper, allowing the guard
// to be exercised with a synthetic realm in same-package tests (same shape as
// r/vinalize).
func requireDirectUserCall(_ int, rlm realm) {
	if !rlm.IsCurrent() || !rlm.Previous().IsUserCall() {
		panic("direct user call required")
	}
}

func assertDirectUserCall(cur realm) {
	requireDirectUserCall(0, cur)
}

func assertValidPost(slug, title, tags, body string, marketID int64) {
	if !pblog.ValidSlug(slug) {
		panic("invalid slug")
	}
	if !pblog.ValidTitle(title) {
		panic("invalid title")
	}
	if !pblog.ValidTags(tags) {
		panic("invalid tags")
	}
	if !pblog.ValidBody(body) {
		panic("invalid body")
	}
	if !pblog.ValidMarketID(marketID) {
		panic("invalid market ID")
	}
}

// Publish stores a new post for the caller. Slugs are unique per author; the
// same slug by another author is a different post.
func Publish(cur realm, slug, title, tags, body string, marketID int64) {
	assertDirectUserCall(cur)

	slug = strings.TrimSpace(slug)
	title = strings.TrimSpace(title)
	tags = pblog.FormatTags(tags)
	body = strings.TrimSpace(body)
	assertValidPost(slug, title, tags, body, marketID)

	author := cur.Previous().Address()
	key := pblog.PostKey(author, slug)
	if posts.Has(key) {
		panic("post exists")
	}
	if nextPostSequence == ^uint64(0) {
		panic("post sequence overflow")
	}
	nextPostSequence++
	sequence := nextPostSequence

	now := time.Now().Unix()
	post := pblog.Post{
		Author:    author,
		Slug:      slug,
		Title:     title,
		Tags:      tags,
		Body:      body,
		MarketID:  marketID,
		CreatedAt: now,
		UpdatedAt: now,
	}
	posts.Set(key, post)
	postOrder.Set(pblog.OrderedSequence(sequence), key)
	postSequences.Set(key, sequence)
	writeIndexes(post, sequence)
}

// Edit replaces the mutable fields of the caller's own post. The slug is the
// identity and cannot change; tag and market indexes are rewritten in place.
func Edit(cur realm, slug, title, tags, body string, marketID int64) {
	assertDirectUserCall(cur)

	slug = strings.TrimSpace(slug)
	if !pblog.ValidSlug(slug) {
		panic("invalid slug")
	}
	author := cur.Previous().Address()
	key := pblog.PostKey(author, slug)
	post, ok := postByKey(key)
	if !ok {
		panic("post not found")
	}

	title = strings.TrimSpace(title)
	tags = pblog.FormatTags(tags)
	body = strings.TrimSpace(body)
	assertValidPost(slug, title, tags, body, marketID)

	sequence, ok := postSequences.Get(key).(uint64)
	if !ok {
		panic("post index missing")
	}
	removeIndexes(post, sequence)

	post.Title = title
	post.Tags = tags
	post.Body = body
	post.MarketID = marketID
	post.UpdatedAt = time.Now().Unix()
	posts.Set(key, post)
	writeIndexes(post, sequence)
}

// Delete removes the caller's own post together with its indexes, likes,
// comments and reposts. The freed bytes are refunded to the transaction
// sender by the VM's storage-deposit settlement; because Delete is author-only
// and a direct user call, that sender is the author.
func Delete(cur realm, slug string) {
	assertDirectUserCall(cur)

	slug = strings.TrimSpace(slug)
	if !pblog.ValidSlug(slug) {
		panic("invalid slug")
	}
	author := cur.Previous().Address()
	key := pblog.PostKey(author, slug)
	post, ok := postByKey(key)
	if !ok {
		panic("post not found")
	}
	sequence, ok := postSequences.Get(key).(uint64)
	if !ok {
		panic("post index missing")
	}

	removeIndexes(post, sequence)
	postOrder.Remove(pblog.OrderedSequence(sequence))
	postSequences.Remove(key)
	posts.Remove(key)
	clearInteractions(key)
}

func writeIndexes(post pblog.Post, sequence uint64) {
	key := pblog.PostKey(post.Author, post.Slug)
	authorIndex.Set(pblog.AuthorIndexKey(post.Author, sequence), key)
	for _, tag := range pblog.NormalizeTags(post.Tags) {
		tagIndex.Set(pblog.TagIndexKey(tag, sequence), key)
	}
	marketIndex.Set(pblog.MarketIndexKey(post.MarketID, sequence), key)
}

func removeIndexes(post pblog.Post, sequence uint64) {
	authorIndex.Remove(pblog.AuthorIndexKey(post.Author, sequence))
	for _, tag := range pblog.NormalizeTags(post.Tags) {
		tagIndex.Remove(pblog.TagIndexKey(tag, sequence))
	}
	marketIndex.Remove(pblog.MarketIndexKey(post.MarketID, sequence))
}

func clearInteractions(postKey string) {
	prefix := postKey + ":"
	removePrefix(&likes, prefix)
	removePrefix(&comments, prefix)
	removePrefix(&reposts, prefix)
	likeCounts.Remove(postKey)
	commentCounts.Remove(postKey)
	repostCounts.Remove(postKey)
}
