package blog

import (
	"strconv"
	"strings"
)

// sequenceDigits fixes the width of every ordered component so lexicographic
// tree order equals numeric order for the whole uint64 range.
const sequenceDigits = 20

// OrderedSequence renders an order component as a fixed-width decimal.
func OrderedSequence(sequence uint64) string {
	decimal := strconv.FormatUint(sequence, 10)
	return strings.Repeat("0", sequenceDigits-len(decimal)) + decimal
}

// PostKey is the primary key of a post: author address then slug. Slugs and
// bech32 addresses cannot contain ':', so the key is unambiguous.
func PostKey(author address, slug string) string {
	return author.String() + ":" + slug
}

// AuthorIndexKey orders one author's posts by creation sequence.
func AuthorIndexKey(author address, sequence uint64) string {
	return author.String() + ":" + OrderedSequence(sequence)
}

// TagIndexKey orders one tag's posts by creation sequence.
func TagIndexKey(tag string, sequence uint64) string {
	return tag + ":" + OrderedSequence(sequence)
}

// MarketIndexKey orders one market's posts by creation sequence.
func MarketIndexKey(marketID int64, sequence uint64) string {
	return OrderedSequence(uint64(marketID)) + ":" + OrderedSequence(sequence)
}

// LikeKey is one like: one entry per (post, liker).
func LikeKey(postKey string, liker address) string {
	return postKey + ":" + liker.String()
}

// CommentKey orders a post's comments by the global comment sequence.
func CommentKey(postKey string, sequence uint64) string {
	return postKey + ":" + OrderedSequence(sequence)
}

// RepostKey is one repost: one entry per (post, reposter).
func RepostKey(postKey string, reposter address) string {
	return postKey + ":" + reposter.String()
}

// PrefixRange returns the inclusive lower and upper bounds for iterating
// every key that starts with prefix. '\xff' sorts after every byte a key
// component can contain.
func PrefixRange(prefix string) (string, string) {
	return prefix, prefix + "\xff"
}
