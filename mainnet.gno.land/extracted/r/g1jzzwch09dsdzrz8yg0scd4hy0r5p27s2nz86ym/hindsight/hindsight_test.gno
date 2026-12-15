package hindsight

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

const (
	secret = "k3y-0f-at-least-16"
	text   = "Bitcoin closes 2027 above 150k USD"
)

func reset() {
	nextID = 1
	predictions = avl.NewTree()
	byAuthor = avl.NewTree()
	byFingerprint = avl.NewTree()
}

// advance moves block time forward. Set the caller again afterwards, in the test itself.
func advance(d time.Duration) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(d)
	testing.SetContext(ctx)
}

func inDays(n int) int64 { return time.Now().Add(time.Duration(n) * 24 * time.Hour).Unix() }

func TestFingerprintMatchesKnownValue(t *testing.T) {
	// echo -n 'abc:hello' | sha256sum
	uassert.Equal(t, "5249764f782538c02d1816f48f32c00bc95e1f539a25de85f89d8bf808bacc17", Fingerprint("hello", "abc"))
}

func TestSealOpenJudgeFlow(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), Fingerprint(text, secret), "Bitcoin price, end of 2027", inDays(10))
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, Count())

	p, ok := Get(id)
	uassert.True(t, ok)
	uassert.Equal(t, alice, p.Author)
	uassert.Equal(t, "", p.Text, "text must stay hidden before opening")
	uassert.Equal(t, int(StatusSealed), int(mustGet(id).Status()))
	uassert.False(t, strings.Contains(Render("p/1"), text), "page must not show the text")

	// too early
	uassert.AbortsContains(t, cur, "too early", func() { Open(cross(cur), text, secret) })

	advance(11 * 24 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int(StatusReady), int(mustGet(id).Status()))

	// only the author
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the author can open this prediction", func() { Open(cross(cur), text, secret) })

	// exact text and secret only
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "no sealed prediction matches this text and secret",
		func() { Open(cross(cur), text+"!", secret) })
	uassert.AbortsWithMessage(t, cur, "no sealed prediction matches this text and secret",
		func() { Open(cross(cur), text, secret+"x") })

	Open(cross(cur), text, secret)
	uassert.AbortsWithMessage(t, cur, "this prediction is already open", func() { Open(cross(cur), text, secret) })
	uassert.Equal(t, int(StatusAwaiting), int(mustGet(id).Status()))
	uassert.True(t, strings.Contains(Render("p/1"), "Bitcoin closes 2027 above 150k USD"))

	// judging
	uassert.AbortsWithMessage(t, cur, "you cannot judge your own prediction", func() { Judge(cross(cur), id, "right") })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, `verdict must be "right" or "wrong"`, func() { Judge(cross(cur), id, "maybe") })
	Judge(cross(cur), id, "Right")
	uassert.AbortsWithMessage(t, cur, "you already judged this prediction", func() { Judge(cross(cur), id, "wrong") })
	testing.SetRealm(testing.NewUserRealm(carol))
	Judge(cross(cur), id, "right")
	uassert.Equal(t, int(StatusAwaiting), int(mustGet(id).Status()), "2 votes is not enough")
	testing.SetRealm(testing.NewUserRealm(dave))
	Judge(cross(cur), id, "wrong")
	uassert.Equal(t, int(StatusCalledIt), int(mustGet(id).Status()))
	uassert.Equal(t, "right", mustGet(id).VoteOf(bob))
	uassert.Equal(t, "", mustGet(id).VoteOf(alice))

	board := Render("board")
	uassert.True(t, strings.Contains(board, "| 1 | "), board)
	uassert.True(t, strings.Contains(board, "| 1 | 0 | 0 |"), board)
}

func TestMissedAndTie(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), Fingerprint(text, secret), "A tie", inDays(1))
	advance(2 * 24 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	Open(cross(cur), text, secret)
	for i, v := range []string{"right", "wrong", "wrong", "right"} {
		advance(time.Minute)
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("voter" + strconv.Itoa(i))))
		Judge(cross(cur), id, v)
	}
	uassert.Equal(t, int(StatusAwaiting), int(mustGet(id).Status()), "2 to 2 is a tie")
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("voter9")))
	Judge(cross(cur), id, "wrong")
	uassert.Equal(t, int(StatusMissed), int(mustGet(id).Status()))
}

func TestKeptClosed(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), Fingerprint(text, secret), "Hidden miss", inDays(1))
	advance(1*24*time.Hour + time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int(StatusReady), int(mustGet(id).Status()))
	advance(8 * 24 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, int(StatusKeptClosed), int(mustGet(id).Status()))
	uassert.True(t, strings.Contains(Render("board"), "| 0 | 0 | 1 |"), "kept closed shows on the board")
	// opening late is still allowed, the record just stays honest until then
	Open(cross(cur), text, secret)
	uassert.Equal(t, int(StatusAwaiting), int(mustGet(id).Status()))
}

func TestSealValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fp := Fingerprint(text, secret)
	uassert.AbortsContains(t, cur, "fingerprint must be 64 hex", func() { Seal(cross(cur), "abc", "x", inDays(1)) })
	uassert.AbortsContains(t, cur, "fingerprint must be 64 hex", func() { Seal(cross(cur), strings.Repeat("z", 64), "x", inDays(1)) })
	uassert.AbortsContains(t, cur, "topic is required", func() { Seal(cross(cur), fp, " \n ", inDays(1)) })
	uassert.AbortsContains(t, cur, "topic is too long", func() { Seal(cross(cur), fp, strings.Repeat("a", 81), inDays(1)) })
	uassert.AbortsContains(t, cur, "at least 5 minutes", func() { Seal(cross(cur), fp, "x", time.Now().Unix()) })
	uassert.AbortsContains(t, cur, "within 5 years", func() { Seal(cross(cur), fp, "x", inDays(6*365)) })
	// upper case fingerprints are accepted and stored in lower case
	id := Seal(cross(cur), strings.ToUpper(fp), "Line\nbreaks fold", inDays(1))
	uassert.Equal(t, fp, mustGet(id).Fingerprint)
	uassert.Equal(t, "Line breaks fold", mustGet(id).Topic)
	uassert.AbortsContains(t, cur, "already sealed", func() { Seal(cross(cur), fp, "again", inDays(1)) })
}

func TestSealLimitPerAuthor(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	fp := Fingerprint(text, secret)
	for i := 0; i < MaxOpenPerUser; i++ {
		Seal(cross(cur), Fingerprint(text, secret+strconv.Itoa(i)), "n"+strconv.Itoa(i), inDays(1))
	}
	uassert.AbortsContains(t, cur, "open some first", func() { Seal(cross(cur), fp, "one more", inDays(1)) })
	testing.SetRealm(testing.NewUserRealm(bob))
	Seal(cross(cur), Fingerprint(text, "bob-secret-0123456"), "bob is fine", inDays(1))
}

func TestRenderEscapesMarkdown(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	evil := "[click](https://evil.example) <script>"
	Seal(cross(cur), Fingerprint(text, secret), evil, inDays(1))
	home := Render("")
	uassert.False(t, strings.Contains(home, "[click](https://evil.example)"), "topic links must be escaped")
	uassert.False(t, strings.Contains(home, "<script>"), "raw html must be escaped")
	uassert.True(t, strings.Contains(home, "Opening soon"))
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "Be the first"))
	uassert.True(t, strings.Contains(Render("p/99"), "Not found"))
	uassert.True(t, strings.Contains(Render("p/abc"), "Not found"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))
	uassert.True(t, strings.Contains(Render("board"), "No verdicts yet"))
	uassert.True(t, strings.Contains(Render("u/"+bob.String()), "No predictions yet"))

	testing.SetRealm(testing.NewUserRealm(alice))
	Seal(cross(cur), Fingerprint(text, secret), "Topic one", inDays(3))
	uassert.True(t, strings.Contains(Render("all?page=1"), "Topic one"))
	person := Render("u/" + alice.String())
	uassert.True(t, strings.Contains(person, "Topic one"))
	uassert.True(t, strings.Contains(person, "1** still sealed"))
	uassert.True(t, strings.Contains(Render("p/1"), "Sealed"))
	uassert.True(t, strings.Contains(Render("p/1"), "(in 3 days)"), Render("p/1"))
	uassert.True(t, strings.Contains(Render(""), "opens in 3 days"), "home shows the countdown")
}

func TestStatusIcons(t *testing.T) {
	for s := StatusSealed; s <= StatusMissed; s++ {
		ic := s.Icon()
		if !strings.HasPrefix(ic, "![](data:image/svg+xml,%3Csvg") || !strings.HasSuffix(ic, "%3C/svg%3E)") {
			t.Errorf("%s: icon is not an svg data image: %s", s.Label(), ic)
		}
		inner := ic[len("![]("):len(ic)-1]
		if strings.ContainsAny(inner, " ()<>#'\"") {
			t.Errorf("%s: icon has unescaped characters", s.Label())
		}
	}
}
