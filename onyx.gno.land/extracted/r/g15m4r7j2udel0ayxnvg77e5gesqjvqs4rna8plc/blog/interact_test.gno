package blog

import (
	"strconv"
	"strings"
	"testing"

	pblog "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
)

func TestBlogLikesCountOncePerAddress(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "hello-world", "Title", "", "A body long enough to publish.", 0)

	testing.SetRealm(testing.NewUserRealm(otherAddress))
	Like(cross(cur), testAddressString, "hello-world")
	Like(cross(cur), testAddressString, "hello-world")
	if got := GetLikes(testAddressString, "hello-world"); got != 1 {
		t.Fatalf("like count after double like %d, want 1", got)
	}

	testing.SetRealm(testing.NewUserRealm(thirdAddress))
	Like(cross(cur), testAddressString, "hello-world")
	if got := GetLikes(testAddressString, "hello-world"); got != 2 {
		t.Fatalf("like count with two addresses %d, want 2", got)
	}

	testing.SetRealm(testing.NewUserRealm(otherAddress))
	Unlike(cross(cur), testAddressString, "hello-world")
	if got := GetLikes(testAddressString, "hello-world"); got != 1 {
		t.Fatalf("like count after unlike %d, want 1", got)
	}
	Unlike(cross(cur), testAddressString, "hello-world")
	if got := GetLikes(testAddressString, "hello-world"); got != 1 {
		t.Fatalf("like count after double unlike %d, want 1", got)
	}

	testing.SetRealm(testing.NewUserRealm(testAddress))
	Like(cross(cur), testAddressString, "hello-world")
	if got := GetLikes(testAddressString, "hello-world"); got != 2 {
		t.Fatalf("self like count %d, want 2", got)
	}
}

func TestBlogCommentStoresAndCounts(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "hello-world", "Title", "", "A body long enough to publish.", 0)

	testing.SetRealm(testing.NewUserRealm(otherAddress))
	Comment(cross(cur), testAddressString, "hello-world", " First comment ")
	assertBlogPanic(t, "invalid comment", func() {
		Comment(cross(cur), testAddressString, "hello-world", "   ")
	})
	assertBlogPanic(t, "invalid comment", func() {
		Comment(cross(cur), testAddressString, "hello-world", strings.Repeat("x", 2001))
	})

	testing.SetRealm(testing.NewUserRealm(thirdAddress))
	Comment(cross(cur), testAddressString, "hello-world", "Second comment")

	comments := GetComments(testAddressString, "hello-world", 10)
	if len(comments) != 2 {
		t.Fatalf("comment count %d, want 2", len(comments))
	}
	if comments[0].Body != "Second comment" || comments[1].Body != "First comment" {
		t.Fatalf("comment order %q, %q; want newest first", comments[0].Body, comments[1].Body)
	}
	if comments[0].Author != thirdAddress {
		t.Fatalf("comment author %s", comments[0].Author)
	}
	if got := GetComments(testAddressString, "hello-world", 1); len(got) != 1 {
		t.Fatalf("limited comments %d, want 1", len(got))
	}
}

func TestBlogRepostOncePerAddress(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "hello-world", "Title", "", "A body long enough to publish.", 0)

	testing.SetRealm(testing.NewUserRealm(otherAddress))
	Repost(cross(cur), testAddressString, "hello-world", "worth reading")
	Repost(cross(cur), testAddressString, "hello-world", "again")
	if got := GetReposts(testAddressString, "hello-world"); got != 1 {
		t.Fatalf("repost count after double repost %d, want 1", got)
	}
	testing.SetRealm(testing.NewUserRealm(thirdAddress))
	Repost(cross(cur), testAddressString, "hello-world", "")
	if got := GetReposts(testAddressString, "hello-world"); got != 2 {
		t.Fatalf("repost count with two addresses %d, want 2", got)
	}
}

func TestBlogInteractionsRequireExistingPost(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	assertBlogPanic(t, "post not found", func() {
		Like(cross(cur), testAddressString, "missing")
	})
	assertBlogPanic(t, "post not found", func() {
		Comment(cross(cur), testAddressString, "missing", "hello")
	})
	assertBlogPanic(t, "post not found", func() {
		Repost(cross(cur), testAddressString, "missing", "")
	})
	assertBlogPanic(t, "invalid author", func() {
		Like(cross(cur), "not-an-address", "missing")
	})
}

func TestBlogListOrderingAndPagination(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	for i := 1; i <= 5; i++ {
		number := strconv.Itoa(i)
		Publish(cross(cur), "post-"+number, "Post "+number, "", "Body of post number "+number+".", 0)
	}

	assertSlugs(t, "newest page", ListPosts(2, 0), []string{"post-5", "post-4"})
	assertSlugs(t, "second page", ListPosts(2, 2), []string{"post-3", "post-2"})
	assertSlugs(t, "last page", ListPosts(2, 4), []string{"post-1"})
	assertSlugs(t, "past the end", ListPosts(2, 10), []string{})
	assertSlugs(t, "zero limit means max", ListPosts(0, 0), []string{"post-5", "post-4", "post-3", "post-2", "post-1"})
	assertSlugs(t, "author page", ListPostsByAuthor(testAddressString, 2, 1), []string{"post-4", "post-3"})
	assertSlugs(t, "invalid author", ListPostsByAuthor("nope", 2, 0), []string{})
}

func assertSlugs(t *testing.T, label string, posts []pblog.Post, want []string) {
	t.Helper()
	got := make([]string, 0, len(posts))
	for _, post := range posts {
		got = append(got, post.Slug)
	}
	if len(got) != len(want) {
		t.Fatalf("%s: slugs %v, want %v", label, got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("%s: slugs %v, want %v", label, got, want)
		}
	}
}

func TestBlogListFiltersByMarket(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "post-a", "Post A", "", "Body of the first post.", 7)
	Publish(cross(cur), "post-b", "Post B", "", "Body of the second post.", 9)
	Publish(cross(cur), "post-c", "Post C", "", "Body of the third post.", 7)
	Publish(cross(cur), "post-d", "Post D", "", "Body of the fourth post.", 0)

	assertSlugs(t, "market 7", ListPostsByMarket(7, 10, 0), []string{"post-c", "post-a"})
	assertSlugs(t, "market 9", ListPostsByMarket(9, 10, 0), []string{"post-b"})
	assertSlugs(t, "market 0", ListPostsByMarket(0, 10, 0), []string{"post-d"})
	assertSlugs(t, "negative market", ListPostsByMarket(-1, 10, 0), []string{})
}

func TestBlogListFiltersByTag(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "post-a", "Post A", "gno, defi", "Body of the first post.", 0)
	Publish(cross(cur), "post-b", "Post B", "gno", "Body of the second post.", 0)
	Publish(cross(cur), "post-c", "Post C", "other", "Body of the third post.", 0)

	assertSlugs(t, "tag gno", ListPostsByTag("gno", 10, 0), []string{"post-b", "post-a"})
	assertSlugs(t, "tag case folded", ListPostsByTag("GNO", 10, 0), []string{"post-b", "post-a"})
	assertSlugs(t, "tag defi", ListPostsByTag("defi", 10, 0), []string{"post-a"})
	assertSlugs(t, "unknown tag", ListPostsByTag("missing", 10, 0), []string{})
	assertSlugs(t, "malformed tag", ListPostsByTag("not a tag", 10, 0), []string{})
}
