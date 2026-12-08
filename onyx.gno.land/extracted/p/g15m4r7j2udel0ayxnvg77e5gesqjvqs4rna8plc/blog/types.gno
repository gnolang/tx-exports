// Package blog is the pure half of the Vinalize blog: the post and comment
// value types, input validation, state-key builders, markdown escaping and
// JSON string encoding. It holds no state and makes no realm calls; r/blog
// owns the avl trees and the exported entry points.
package blog

// Post is one published post. Slug is unique per author and immutable after
// publication; CreatedAt and UpdatedAt are Unix seconds from the chain clock.
type Post struct {
	Author    address
	Slug      string
	Title     string
	Tags      string
	Body      string
	MarketID  int64
	CreatedAt int64
	UpdatedAt int64
}

// Comment is one comment attached to a post, addressed by its global
// sequence number so a post's comments keep chain order.
type Comment struct {
	ID        uint64
	Author    address
	Body      string
	CreatedAt int64
}

// Repost is one repost of a post by an address, optionally with a short
// comment. Only one repost per address per post is kept.
type Repost struct {
	Author    address
	Comment   string
	CreatedAt int64
}
