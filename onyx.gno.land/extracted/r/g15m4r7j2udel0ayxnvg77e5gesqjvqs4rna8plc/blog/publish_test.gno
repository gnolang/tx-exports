package blog

import (
	"strings"
	"testing"
)

func TestBlogPublishStoresPost(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))

	Publish(cross(cur), " hello-world ", " Hello World ", "gno, Defi, gno", "This is the first blog post body.", 7)

	post := mustPostForTest(t, testAddress, "hello-world")
	if post.Author != testAddress {
		t.Fatalf("author %s, want %s", post.Author, testAddress)
	}
	if post.Slug != "hello-world" {
		t.Fatalf("slug %q", post.Slug)
	}
	if post.Title != "Hello World" {
		t.Fatalf("title %q", post.Title)
	}
	if post.Tags != "gno, defi" {
		t.Fatalf("tags %q, want normalized %q", post.Tags, "gno, defi")
	}
	if post.Body != "This is the first blog post body." {
		t.Fatalf("body %q", post.Body)
	}
	if post.MarketID != 7 {
		t.Fatalf("market id %d", post.MarketID)
	}
	if post.UpdatedAt != post.CreatedAt {
		t.Fatalf("new post updatedAt %d != createdAt %d", post.UpdatedAt, post.CreatedAt)
	}
}

func TestBlogPublishValidatesInput(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))

	cases := []struct {
		name     string
		slug     string
		title    string
		tags     string
		body     string
		marketID int64
		want     string
	}{
		{"short slug", "ab", "Title", "", "Long enough body here.", 0, "invalid slug"},
		{"uppercase slug", "Hello", "Title", "", "Long enough body here.", 0, "invalid slug"},
		{"underscore slug", "hello_world", "Title", "", "Long enough body here.", 0, "invalid slug"},
		{"short title", "hello", "ab", "", "Long enough body here.", 0, "invalid title"},
		{"short body", "hello", "Title", "", "too short", 0, "invalid body"},
		{"bad tag", "hello", "Title", "not a tag", "Long enough body here.", 0, "invalid tags"},
		{"negative market", "hello", "Title", "", "Long enough body here.", -1, "invalid market ID"},
	}
	for _, tt := range cases {
		t.Run(tt.name, func(t *testing.T) {
			assertBlogPanic(t, tt.want, func() {
				Publish(cross(cur), tt.slug, tt.title, tt.tags, tt.body, tt.marketID)
			})
		})
	}
	if len(ListPosts(10, 0)) != 0 {
		t.Fatal("rejected publish changed state")
	}
}

func TestBlogDuplicateSlugSameAuthorPanics(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "hello-world", "First", "", "The first version of the body.", 0)

	assertBlogPanic(t, "post exists", func() {
		Publish(cross(cur), "hello-world", "Second", "", "The second version of the body.", 0)
	})
	if len(ListPosts(10, 0)) != 1 {
		t.Fatal("duplicate publish added a post")
	}
}

func TestBlogSameSlugDifferentAuthorAllowed(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "hello-world", "Author One", "", "Body written by the first author.", 0)
	testing.SetRealm(testing.NewUserRealm(otherAddress))
	Publish(cross(cur), "hello-world", "Author Two", "", "Body written by the second author.", 0)

	if got := mustPostForTest(t, testAddress, "hello-world").Title; got != "Author One" {
		t.Fatalf("first author title %q", got)
	}
	if got := mustPostForTest(t, otherAddress, "hello-world").Title; got != "Author Two" {
		t.Fatalf("second author title %q", got)
	}
	if got := len(ListPosts(10, 0)); got != 2 {
		t.Fatalf("post count %d, want 2", got)
	}
}

func TestBlogEditAndDeleteAreAuthorOnly(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "hello-world", "Original", "gno", "The original body of the post.", 0)

	testing.SetRealm(testing.NewUserRealm(otherAddress))
	assertBlogPanic(t, "post not found", func() {
		Edit(cross(cur), "hello-world", "Hijacked", "", "A body long enough to pass validation.", 0)
	})
	assertBlogPanic(t, "post not found", func() {
		Delete(cross(cur), "hello-world")
	})
	if got := mustPostForTest(t, testAddress, "hello-world").Title; got != "Original" {
		t.Fatalf("non-author edit changed title to %q", got)
	}

	testing.SetRealm(testing.NewUserRealm(testAddress))
	Edit(cross(cur), "hello-world", "Edited", "defi", "The edited body of the post.", 9)
	post := mustPostForTest(t, testAddress, "hello-world")
	if post.Title != "Edited" || post.Tags != "defi" || post.MarketID != 9 {
		t.Fatalf("edit stored %+v", post)
	}
	if post.UpdatedAt < post.CreatedAt {
		t.Fatalf("updatedAt %d < createdAt %d", post.UpdatedAt, post.CreatedAt)
	}
	if got := len(ListPostsByTag("gno", 10, 0)); got != 0 {
		t.Fatalf("stale tag index kept %d posts", got)
	}
	if got := len(ListPostsByTag("defi", 10, 0)); got != 1 {
		t.Fatalf("new tag index has %d posts, want 1", got)
	}

	Delete(cross(cur), "hello-world")
	if GetPost(testAddressString, "hello-world").Author.IsValid() {
		t.Fatal("deleted post is still readable")
	}
	if got := len(ListPosts(10, 0)); got != 0 {
		t.Fatalf("post count after delete %d", got)
	}
}

func TestBlogDeleteClearsInteractions(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "hello-world", "Title", "", "A body long enough to publish.", 0)
	testing.SetRealm(testing.NewUserRealm(otherAddress))
	Like(cross(cur), testAddressString, "hello-world")
	Comment(cross(cur), testAddressString, "hello-world", "A comment")
	Repost(cross(cur), testAddressString, "hello-world", "A repost")

	testing.SetRealm(testing.NewUserRealm(testAddress))
	Delete(cross(cur), "hello-world")
	if got := GetLikes(testAddressString, "hello-world"); got != 0 {
		t.Fatalf("like count after delete %d", got)
	}
	if got := len(GetComments(testAddressString, "hello-world", 10)); got != 0 {
		t.Fatalf("comment count after delete %d", got)
	}
	if got := GetReposts(testAddressString, "hello-world"); got != 0 {
		t.Fatalf("repost count after delete %d", got)
	}

	// Republishing the same slug starts clean instead of inheriting the old
	// interactions.
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "hello-world", "Title", "", "A body long enough to publish.", 0)
	if got := GetLikes(testAddressString, "hello-world"); got != 0 {
		t.Fatalf("republished post inherited %d likes", got)
	}
}

func TestBlogLongBodyBoundary(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "long-body", "Long", "", strings.Repeat("a", 10), 0)
	assertBlogPanic(t, "invalid body", func() {
		Publish(cross(cur), "too-long", "Long", "", strings.Repeat("a", 12001), 0)
	})
}
