package blog

import (
	"strings"
	"testing"

	pblog "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/blog"
)

func TestBlogRenderEscapesUserContent(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	title := `<script>alert(1)</script>`
	body := "Intro with <img src=x onerror=alert(1)> raw html.\n\n" +
		"[bad](javascript:alert(1)) [ok](https://example.com) " +
		"![no](http://example.com/x.png) ![yes](https://example.com/x.png)\n\n" +
		"\\`[tick](javascript:alert(1))`\n\n<script>steal()</script>"
	Publish(cross(cur), "escape-check", title, "", body, 0)

	for _, path := range []string{"", "/@" + testAddressString + ":escape-check"} {
		rendered := Render(path)
		for _, bad := range []string{"<script>", "<img src=x onerror=alert(1)>"} {
			if strings.Contains(rendered, bad) {
				t.Fatalf("render %q contains %q:\n%s", path, bad, rendered)
			}
		}
		if hasRawLink(rendered, "javascript:") || hasRawLink(rendered, "http://") || hasRawTag(rendered, "<script") || hasRawTag(rendered, "<img") {
			t.Fatalf("render %q has an unescaped dangerous fragment:\n%s", path, rendered)
		}
	}
	detail := Render("/@" + testAddressString + ":escape-check")
	if !strings.Contains(detail, "](https://example.com)") {
		t.Fatalf("render dropped the https link:\n%s", detail)
	}
	if !strings.Contains(detail, "![yes](https://example.com/x.png)") {
		t.Fatalf("render dropped the https image:\n%s", detail)
	}
}

func TestBlogRenderRoutes(cur realm, t *testing.T) {
	resetBlogState()
	testing.SetRealm(testing.NewUserRealm(testAddress))
	Publish(cross(cur), "routed-post", "Routed Post", "gno, defi", "A body long enough to render.", 3)

	index := Render("")
	if !strings.Contains(index, "# Vinalize Blog") || !strings.Contains(index, "[Routed Post]") {
		t.Fatalf("index:\n%s", index)
	}
	detail := Render("/@" + testAddressString + ":routed-post")
	for _, want := range []string{"# Routed Post", "Market: [#3]", "Likes: 0", "Comments: 0", "Reposts: 0"} {
		if !strings.Contains(detail, want) {
			t.Fatalf("detail missing %q:\n%s", want, detail)
		}
	}
	author := Render("/@" + testAddressString)
	if !strings.Contains(author, "[Routed Post]") || !strings.Contains(author, testAddressString) {
		t.Fatalf("author page:\n%s", author)
	}
	tag := Render("/t/gno")
	if !strings.Contains(tag, "# Tag: `gno`") || !strings.Contains(tag, "[Routed Post]") {
		t.Fatalf("tag page:\n%s", tag)
	}
	if !strings.Contains(Render("/t/missing"), "No posts with this tag yet.") {
		t.Fatal("empty tag page")
	}
	if !strings.Contains(Render("/nope"), "That page was not found.") {
		t.Fatal("unknown route")
	}
	if !strings.Contains(Render("/@nope"), "That page was not found.") {
		t.Fatal("invalid author route")
	}
}

func TestSafeBodyEscapesRawHTML(t *testing.T) {
	got := pblog.SafeBody("<script>alert(1)</script>")
	if strings.Contains(got, "<script>") {
		t.Fatalf("raw html survived: %q", got)
	}
	if !strings.Contains(got, `\<script\>`) {
		t.Fatalf("html not escaped: %q", got)
	}
}

func TestSafeBodyLinkPolicy(t *testing.T) {
	if got := pblog.SafeBody("[x](javascript:alert(1))"); hasRawLink(got, "javascript:") {
		t.Fatalf("javascript link survived: %q", got)
	}
	if got := pblog.SafeBody("[x](https://example.com)"); !strings.Contains(got, "](https://example.com)") {
		t.Fatalf("https link dropped: %q", got)
	}
	if got := pblog.SafeBody("[x](http://example.com)"); !strings.Contains(got, "](http://example.com)") {
		t.Fatalf("http link dropped: %q", got)
	}
	if got := pblog.SafeBody("![x](http://example.com/a.png)"); hasRawLink(got, "http://") {
		t.Fatalf("http image survived: %q", got)
	}
	if got := pblog.SafeBody("![x](https://example.com/a.png)"); !strings.Contains(got, "![x](https://example.com/a.png)") {
		t.Fatalf("https image dropped: %q", got)
	}
	if got := pblog.SafeBody("[x](&#x6a;avascript:alert(1))"); hasRawLink(got, "&#x6a;avascript:") {
		t.Fatalf("entity-encoded javascript link survived: %q", got)
	}
	if got := pblog.SafeBody("\\`[x](javascript:alert(1))`"); hasRawLink(got, "javascript:") {
		t.Fatalf("backtick escape trick survived: %q", got)
	}
	if got := pblog.SafeBody("[x](https://example.com/&quot;)"); strings.Contains(got, "&quot;") {
		t.Fatalf("entity in destination survived: %q", got)
	}
}

// hasRawLink reports whether text contains a link destination with scheme
// whose closing bracket is not backslash-escaped.
func hasRawLink(text, scheme string) bool {
	return hasUnescaped(text, "]("+scheme)
}

// hasRawTag reports whether text contains an unescaped occurrence of tag.
func hasRawTag(text, tag string) bool {
	return hasUnescaped(text, tag)
}

func hasUnescaped(text, needle string) bool {
	for i := 0; i+len(needle) <= len(text); i++ {
		if text[i:i+len(needle)] != needle {
			continue
		}
		backslashes := 0
		for j := i - 1; j >= 0 && text[j] == '\\'; j-- {
			backslashes++
		}
		if backslashes%2 == 0 {
			return true
		}
	}
	return false
}

func TestSafeBodyReferenceAndFenceHandling(t *testing.T) {
	got := pblog.SafeBody("[label]: https://evil.example\n\ntext [ref][label]")
	if strings.Contains(got, "label]:") {
		t.Fatalf("link reference definition survived: %q", got)
	}
	if strings.Contains(got, "[ref][label]") {
		t.Fatalf("reference link survived: %q", got)
	}

	fenced := pblog.SafeBody("```go\n<script>alert(1)</script>\n```")
	if !strings.HasPrefix(fenced, "```go") {
		t.Fatalf("fence opener lost: %q", fenced)
	}
	if !strings.Contains(fenced, "<script>") {
		t.Fatalf("code fence content was altered: %q", fenced)
	}

	unclosed := pblog.SafeBody("```\nhello")
	if !strings.HasSuffix(unclosed, "```\n") {
		t.Fatalf("unclosed fence was not closed: %q", unclosed)
	}

	iframe := pblog.SafeBody(`<iframe src="https://www.youtube.com/embed/x"></iframe>`)
	if hasRawTag(iframe, "<iframe") {
		t.Fatalf("iframe survived: %q", iframe)
	}
	youtube := pblog.SafeBody("[watch](https://www.youtube.com/watch?v=abc)")
	if !strings.Contains(youtube, "](https://www.youtube.com/watch?v=abc)") {
		t.Fatalf("youtube link dropped: %q", youtube)
	}
}
