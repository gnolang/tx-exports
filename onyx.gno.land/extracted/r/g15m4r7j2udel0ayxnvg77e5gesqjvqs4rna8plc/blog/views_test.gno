package blog

import (
	"strings"
	"testing"
)

func TestBlogJSONViews(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "json-post", `Quote " and \ slash`, "", `Body with "quotes" and \ slash.`, 5)
	testing.SetRealm(testing.NewUserRealm(otherAddress))
	Comment(cross(cur), testAddressString, "json-post", `Hello "json" comment`)

	listing := GetPostsJSON(10, 0)
	if !strings.HasPrefix(listing, `{"posts":[`) || !strings.HasSuffix(listing, `]}`) {
		t.Fatalf("listing shape: %s", listing)
	}
	if !strings.Contains(listing, `"title":"Quote \" and \\ slash"`) {
		t.Fatalf("listing title not JSON-escaped: %s", listing)
	}
	if !strings.Contains(listing, `"marketId":"5"`) {
		t.Fatalf("listing market id: %s", listing)
	}
	if !strings.Contains(listing, `"likes":0`) || !strings.Contains(listing, `"comments":1`) {
		t.Fatalf("listing counters: %s", listing)
	}

	detail := GetPostJSON(testAddressString, "json-post")
	if !strings.Contains(detail, `"body":"Body with \"quotes\" and \\ slash."`) {
		t.Fatalf("detail body not JSON-escaped: %s", detail)
	}
	if !strings.Contains(detail, `"slug":"json-post"`) {
		t.Fatalf("detail slug: %s", detail)
	}

	if got := GetPostJSON(testAddressString, "missing"); got != "null" {
		t.Fatalf("missing post JSON %s", got)
	}
	if got := GetPostJSON("not-an-address", "json-post"); got != "null" {
		t.Fatalf("invalid author JSON %s", got)
	}

	comments := GetCommentsJSON(testAddressString, "json-post", 10)
	if !strings.Contains(comments, `"body":"Hello \"json\" comment"`) {
		t.Fatalf("comments JSON not escaped: %s", comments)
	}
	if got := GetCommentsJSON(testAddressString, "missing", 10); got != `{"comments":[]}` {
		t.Fatalf("missing comments JSON %s", got)
	}
}

func TestBlogViewsRejectNonCanonicalAuthor(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "json-post", "Title", "", "A body long enough to publish.", 0)

	upper := strings.ToUpper(testAddressString)
	if got := GetPost(upper, "json-post"); got.Author.IsValid() {
		t.Fatalf("uppercase author resolved: %s", got.Author)
	}
	if got := len(ListPostsByAuthor(upper, 10, 0)); got != 0 {
		t.Fatalf("uppercase author listed %d posts", got)
	}
	if got := GetLikes(testAddressString, "missing"); got != 0 {
		t.Fatalf("missing post likes %d", got)
	}
	if got := GetReposts(testAddressString, "missing"); got != 0 {
		t.Fatalf("missing post reposts %d", got)
	}
}
