package blog

import (
	"strings"

	pblog "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
	"gno.land/p/nt/avl/v0"
)

// State layout. Every tree stores copies, and every index value is the primary
// PostKey string so a listing can resolve the post in one more lookup:
//
//	posts         PostKey -> pblog.Post
//	postOrder     ordered sequence -> PostKey        (global, newest last)
//	postSequences PostKey -> uint64                 (for index maintenance)
//	authorIndex   author:sequence -> PostKey
//	tagIndex      tag:sequence -> PostKey
//	marketIndex   marketID:sequence -> PostKey
//	likes         like key -> liker address         (one per address)
//	comments      postKey:sequence -> pblog.Comment
//	reposts       repost key -> pblog.Repost        (one per address)
//	*Counts       PostKey -> int64
var (
	posts         avl.Tree
	postOrder     avl.Tree
	postSequences avl.Tree
	authorIndex   avl.Tree
	tagIndex      avl.Tree
	marketIndex   avl.Tree
	likes         avl.Tree
	likeCounts    avl.Tree
	comments      avl.Tree
	commentCounts avl.Tree
	reposts       avl.Tree
	repostCounts  avl.Tree

	nextPostSequence    uint64
	nextCommentSequence uint64
)

func postByKey(key string) (pblog.Post, bool) {
	post, ok := posts.Get(key).(pblog.Post)
	return post, ok
}

// parseAddress accepts only a valid, lowercase bech32 address. Uppercase
// input is rejected rather than normalized so a key is always canonical.
func parseAddress(value string) (address, bool) {
	addr := address(value)
	if !addr.IsValid() || strings.ToLower(value) != value {
		return addr, false
	}
	return addr, true
}

func postByAuthorSlug(author address, slug string) (pblog.Post, bool) {
	return postByKey(pblog.PostKey(author, slug))
}

func countIn(tree *avl.Tree, key string) int64 {
	count, ok := tree.Get(key).(int64)
	if !ok {
		return 0
	}
	return count
}

func increment(tree *avl.Tree, key string) {
	tree.Set(key, countIn(tree, key)+1)
}

func decrement(tree *avl.Tree, key string) {
	count := countIn(tree, key)
	if count <= 1 {
		tree.Remove(key)
		return
	}
	tree.Set(key, count-1)
}

// removePrefix deletes every entry whose key starts with prefix. Keys are
// collected first: mutating an AVL tree while iterating it is not supported.
func removePrefix(tree *avl.Tree, prefix string) {
	start, end := pblog.PrefixRange(prefix)
	keys := []string{}
	tree.Iterate(start, end, func(key string, _ any) bool {
		keys = append(keys, key)
		return false
	})
	for _, key := range keys {
		tree.Remove(key)
	}
}
