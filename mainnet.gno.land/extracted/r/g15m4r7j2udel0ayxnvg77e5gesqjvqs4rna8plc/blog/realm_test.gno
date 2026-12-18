package blog

import (
	"testing"

	pblog "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
	"gno.land/p/nt/avl/v0"
)

const (
	testAddressString  = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	otherAddressString = "g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh"
	thirdAddressString = "g1pymrz428hx9fwat04ahwxe9y9hlvetjw7y0p2t"
)

var (
	testAddress  = address(testAddressString)
	otherAddress = address(otherAddressString)
	thirdAddress = address(thirdAddressString)
)

// resetBlogState gives every test a clean realm store. The gno test runner
// reuses the package state across subtests, so each case starts from zero.
func resetBlogState() {
	posts = avl.Tree{}
	postOrder = avl.Tree{}
	postSequences = avl.Tree{}
	authorIndex = avl.Tree{}
	tagIndex = avl.Tree{}
	marketIndex = avl.Tree{}
	likes = avl.Tree{}
	likeCounts = avl.Tree{}
	comments = avl.Tree{}
	commentCounts = avl.Tree{}
	reposts = avl.Tree{}
	repostCounts = avl.Tree{}
	nextPostSequence = 0
	nextCommentSequence = 0
}

// assertBlogPanic uses the revive builtin, the sanctioned way to catch a
// panic from a crossing call in Gno tests (defer/recover only covers the
// current realm).
func assertBlogPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	if got := revive(fn); got != want {
		t.Fatalf("panic %v, want %q", got, want)
	}
}

func mustPostForTest(t *testing.T, author address, slug string) pblog.Post {
	t.Helper()
	post := GetPost(author.String(), slug)
	if !post.Author.IsValid() {
		t.Fatalf("post %s:%s missing", author.String(), slug)
	}
	return post
}
