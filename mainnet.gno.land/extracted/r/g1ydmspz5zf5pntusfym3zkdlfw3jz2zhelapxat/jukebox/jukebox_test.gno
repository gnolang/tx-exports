package jukebox

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const pkgPath = "gno.land/r/g1ydmspz5zf5pntusfym3zkdlfw3jz2zhelapxat/jukebox"

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

var tuneSeq = 0

// Each test starts from the same block time while realm state carries over,
// so skipping "far ahead" has to mean further each time.
var epoch int64 = 0

func later() int64 {
	epoch += 100_000
	return epoch
}

// uniqueTune returns a valid tune that no other test has used: the jukebox
// refuses exact duplicates.
func uniqueTune() string {
	tuneSeq++
	n := tuneSeq
	lead := ""
	for i := 0; i < 4; i++ {
		lead += strconv.Itoa(n%9+1) + "..."
		n /= 9
	}
	return "bpm=120;key=C;scale=minor;kick=x...x...x...x...;lead=" + lead
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", n))
}

func TestPublish(cur realm, t *testing.T) {
	testing.SetOriginSend(nil)
	text := uniqueTune()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "  First Light  ", text)
	s := mustSong(id)
	uassert.Equal(t, "First Light", s.Title)
	uassert.Equal(t, alice, s.Composer)
	uassert.Equal(t, 0, s.Parent)
	uassert.Equal(t, id, s.Root)
	uassert.Equal(t, 120, s.Tune.BPM)

	// The same tune can't be published twice, even reworded.
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, ErrDuplicateTune.Error(), func() {
		testing.SetRealm(testing.NewUserRealm(bob))
		Publish(cross(cur), "Mine now", strings.ReplaceAll(text, ";", "\n"))
	})
}

func TestPublishRejects(cur realm, t *testing.T) {
	testing.SetOriginSend(nil)
	cases := map[string]string{
		"":                      ErrTitle.Error(),
		strings.Repeat("a", 49): ErrTitle.Error(),
		"bad\nline":             ErrTitle.Error(),
		"sneaky‮eman":           ErrTitle.Error(),
	}
	for title, msg := range cases {
		uassert.AbortsWithMessage(t, cur, msg, func() {
			testing.SetRealm(testing.NewUserRealm(alice))
			Publish(cross(cur), title, uniqueTune())
		})
	}
	uassert.AbortsWithMessage(t, cur, "tune: bpm must be a whole number from 60 to 180", func() {
		testing.SetRealm(testing.NewUserRealm(alice))
		Publish(cross(cur), "Too fast", "bpm=300;key=C;scale=major;kick=x...x...x...x...")
	})
}

func TestRemixLineage(cur realm, t *testing.T) {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	a := Publish(cross(cur), "Original", uniqueTune())
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bob))
	b := Remix(cross(cur), a, "Bob's take", uniqueTune())
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(carol))
	c := Remix(cross(cur), b, "Carol's take", uniqueTune())

	sc := mustSong(c)
	uassert.Equal(t, b, sc.Parent)
	uassert.Equal(t, a, sc.Root)
	uassert.Equal(t, 2, sc.Depth)
	uassert.Equal(t, 1, mustSong(a).Remixes)
	uassert.Equal(t, 1, mustSong(b).Remixes)

	// A remix must change the tune, and its parent must exist.
	parent := mustSong(c).Tune.String()
	uassert.AbortsWithMessage(t, cur, ErrDuplicateTune.Error(), func() {
		testing.SetRealm(testing.NewUserRealm(carol))
		Remix(cross(cur), c, "Copy", parent)
	})
	uassert.AbortsWithMessage(t, cur, ErrNoSong.Error(), func() {
		testing.SetRealm(testing.NewUserRealm(carol))
		Remix(cross(cur), 999_999, "Orphan", uniqueTune())
	})

	js := SongJSON(c)
	uassert.True(t, strings.Contains(js, `"lineage":[{"id":`+strconv.Itoa(b)), js)
	uassert.True(t, strings.Contains(SongJSON(a), `"children":[{"id":`+strconv.Itoa(b)))
}

func TestQueueSchedule(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Schedule", uniqueTune()) // 120 bpm: 4 s loop, 32 s play
	now := nowMs()

	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Queue(cross(cur), id, "")
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(carol))
	Queue(cross(cur), id, "")

	urequire.Equal(t, 2, len(queue))
	uassert.Equal(t, now+LeadInMs, queue[0].Start)
	uassert.Equal(t, queue[0].Start+32_000, queue[0].End)
	uassert.Equal(t, queue[0].End+ChangeoverMs, queue[1].Start) // record change

	playing, upcoming := split(nowMs())
	uassert.True(t, playing == nil) // still in the lead-in
	uassert.Equal(t, 2, len(upcoming))

	testing.SkipHeights(1) // +5 s
	playing, upcoming = split(nowMs())
	urequire.True(t, playing != nil)
	uassert.Equal(t, bob, playing.Patron)
	uassert.Equal(t, 1, len(upcoming))
	uassert.True(t, strings.Contains(NowJSON(), `"playing":{"song":`+strconv.Itoa(id)))

	testing.SkipHeights(7) // +35 s: the second play has begun
	playing, _ = split(nowMs())
	uassert.Equal(t, carol, playing.Patron)

	testing.SkipHeights(later()) // past every scheduled play
	playing, upcoming = split(nowMs())
	uassert.True(t, playing == nil)
	uassert.Equal(t, 0, len(upcoming))
	uassert.Equal(t, 2, mustSong(id).Plays)
}

func TestQueuePaymentGuards(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Guards", uniqueTune())

	testing.SetOriginSend(ugnot(QueuePrice - 1))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrWrongPayment.Error(), func() { Queue(cross(cur), id, "") })
	testing.SetOriginSend(ugnot(QueuePrice + 1))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrWrongPayment.Error(), func() { Queue(cross(cur), id, "") })

	testing.SetOriginSend(nil)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", QueuePrice), chain.NewCoin("foo", 1)))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrOnlyUgnot.Error(), func() { Queue(cross(cur), id, "") })

	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrNoSong.Error(), func() { Queue(cross(cur), 999_999, "") })

	// A realm in the middle (or a `maketx run` script) could have spent the
	// attached coins before calling us, so it is refused even when the
	// origin envelope looks right.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", QueuePrice)))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/middleman"))
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { Queue(cross(cur), id, "") })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/middleman"))
	uassert.AbortsWithMessage(t, cur, ErrNotUserCall.Error(), func() { Tip(cross(cur), id, "") })
}

func TestQueueFull(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Crowd pleaser", uniqueTune())
	for i := 0; i < MaxUpcoming; i++ {
		testing.SetOriginSend(ugnot(QueuePrice))
		testing.SetRealm(testing.NewUserRealm(bob))
		Queue(cross(cur), id, "")
	}
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrQueueFull.Error(), func() { Queue(cross(cur), id, "") })

	// Once the first song has finished, there is room again.
	testing.SkipHeights(8)
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Queue(cross(cur), id, "")
	uassert.True(t, len(history) > 0)
	testing.SkipHeights(later()) // past every scheduled play
}

func TestSelfPlayDoesNotChart(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Own horn", uniqueTune())
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(alice))
	Queue(cross(cur), id, "")
	uassert.Equal(t, 0, mustSong(id).Plays)
	uassert.Equal(t, QueuePrice, mustSong(id).Revenue)
	testing.SkipHeights(later()) // past every scheduled play
}

func TestRoyaltiesFlowUpTheTree(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	a := Publish(cross(cur), "Root", uniqueTune())
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(bob))
	b := Remix(cross(cur), a, "Branch", uniqueTune())
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(carol))
	c := Remix(cross(cur), b, "Leaf", uniqueTune())

	ca, cb, cc := creditOf(alice), creditOf(bob), creditOf(carol)
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(dave))
	Queue(cross(cur), c, "")

	// 1 GNOT on the leaf: carol keeps 80%, bob 80% of the 20% passed up,
	// alice the remaining 4%.
	uassert.Equal(t, int64(800_000), creditOf(carol)-cc)
	uassert.Equal(t, int64(160_000), creditOf(bob)-cb)
	uassert.Equal(t, int64(40_000), creditOf(alice)-ca)
	uassert.Equal(t, int64(200_000), mustSong(b).Upstream)
	uassert.Equal(t, int64(40_000), mustSong(a).Upstream)

	// An odd tip never loses a coin to rounding.
	ca, cb, cc = creditOf(alice), creditOf(bob), creditOf(carol)
	testing.SetOriginSend(ugnot(10_001))
	testing.SetRealm(testing.NewUserRealm(dave))
	Tip(cross(cur), c, "")
	uassert.Equal(t, int64(10_001), (creditOf(alice)-ca)+(creditOf(bob)-cb)+(creditOf(carol)-cc))
	testing.SkipHeights(later()) // past every scheduled play
}

func TestRoyaltyHopsAreBounded(cur realm, t *testing.T) {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Deep 0", uniqueTune())
	for i := 1; i <= MaxRoyaltyHops+3; i++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		id = Remix(cross(cur), id, "Deep "+strconv.Itoa(i), uniqueTune())
	}
	before := creditOf(alice)
	testing.SetOriginSend(ugnot(1_000_000))
	testing.SetRealm(testing.NewUserRealm(dave))
	Tip(cross(cur), id, "")
	// alice wrote every song, so she gets the whole tip whatever the depth.
	uassert.Equal(t, int64(1_000_000), creditOf(alice)-before)
}

func TestTips(cur realm, t *testing.T) {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Tip jar", uniqueTune())
	testing.SetOriginSend(ugnot(MinTip - 1))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrTipTooSmall.Error(), func() { Tip(cross(cur), id, "") })
	testing.SetOriginSend(ugnot(MinTip))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrSelfTip.Error(), func() { Tip(cross(cur), id, "") })
	testing.SetOriginSend(ugnot(250_000))
	testing.SetRealm(testing.NewUserRealm(bob))
	Tip(cross(cur), id, "")
	uassert.Equal(t, int64(250_000), mustSong(id).Tips)
}

func TestClaim(cur realm, t *testing.T) {
	realmAddr := chain.PackageAddress(pkgPath)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Payday", uniqueTune())
	testing.SetOriginSend(ugnot(300_000))
	testing.SetRealm(testing.NewUserRealm(bob))
	Tip(cross(cur), id, "")
	// The test VM doesn't move -send coins, so put them where a real tx would.
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", totalIn-totalClaimed)))

	owed := creditOf(alice)
	urequire.True(t, owed >= 300_000)
	bnk := banker.NewReadonlyBanker()
	before := bnk.GetCoin(alice, "ugnot")

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Claim(cross(cur))
	uassert.Equal(t, owed, got)
	uassert.Equal(t, before+owed, bnk.GetCoin(alice, "ugnot"))
	uassert.Equal(t, int64(0), creditOf(alice))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrNothingToPay.Error(), func() { Claim(cross(cur)) })

	// What the realm holds always covers what it owes.
	uassert.True(t, bnk.GetCoin(realmAddr, "ugnot") >= totalIn-totalClaimed)
}

func TestListsAndJSON(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	hit := Publish(cross(cur), "Chart topper", uniqueTune())
	for i := 0; i < 3; i++ {
		testing.SetOriginSend(ugnot(QueuePrice))
		testing.SetRealm(testing.NewUserRealm(bob))
		Queue(cross(cur), hit, "")
	}
	// The chart is ordered by plays, most first, and the hit is on it.
	top := listSongs("top", 0, 50)
	urequire.True(t, len(top) > 1)
	found := false
	for i, s := range top {
		if i > 0 {
			uassert.True(t, top[i-1].Plays >= s.Plays, "chart out of order")
		}
		if s.ID == hit {
			found = true
			uassert.Equal(t, 3, s.Plays)
		}
	}
	uassert.True(t, found)
	uassert.Equal(t, 1, len(listSongs("top", 0, 1)))

	newest := listSongs("new", 0, 1)
	uassert.Equal(t, hit, newest[0].ID)

	js := SongsJSON("top", 0, 5)
	uassert.True(t, strings.HasPrefix(js, `{"total":`))
	uassert.True(t, strings.Contains(ComposerJSON(alice.String()), `"title":"Chart topper"`))
	uassert.True(t, strings.Contains(StatsJSON(), `"remixShare":20`))
	uassert.Equal(t, "null", SongJSON(999_999))
	testing.SkipHeights(later()) // past every scheduled play
}

func TestRender(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Render me [now](javascript:x)", uniqueTune())
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Queue(cross(cur), id, "")
	testing.SkipHeights(1)

	home := Render("")
	uassert.True(t, strings.Contains(home, "## Now playing"))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(home, "func=Queue"))
	uassert.False(t, strings.Contains(home, "](javascript:"), "titles must not become links")

	song := Render("song/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(song, "## The tune"))
	uassert.True(t, strings.Contains(Render("composer/"+alice.String()), "## Songs"))
	uassert.True(t, strings.Contains(Render("write"), "<gno-form exec=\"Publish\">"))
	uassert.True(t, strings.Contains(Render("song/abc"), "# Not found"))
	uassert.True(t, strings.Contains(Render("composer/nope"), "# Not found"))
	uassert.True(t, strings.Contains(Render("elsewhere"), "# Not found"))
	testing.SkipHeights(later()) // past every scheduled play
}

func TestGnotFormat(t *testing.T) {
	uassert.Equal(t, "1 GNOT", gnot(1_000_000))
	uassert.Equal(t, "0.1 GNOT", gnot(100_000))
	uassert.Equal(t, "2.05 GNOT", gnot(2_050_000))
	uassert.Equal(t, "0 GNOT", gnot(0))
}

func TestDedications(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Publish(cross(cur), "Birthday | song", uniqueTune())

	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Queue(cross(cur), id, "  for carol, happy birthday  ")
	urequire.Equal(t, 1, len(queue))
	uassert.Equal(t, "for carol, happy birthday", queue[0].Note)
	uassert.True(t, strings.Contains(NowJSON(), `"note":"for carol, happy birthday"`))

	// Dedications are short, printable and can't hide text.
	bad := []string{
		strings.Repeat("a", MaxNoteBytes+1),
		"line\nbreak",
		"sneaky‮eman",
		"zero​width",
	}
	for _, note := range bad {
		testing.SetOriginSend(ugnot(QueuePrice))
		testing.SetRealm(testing.NewUserRealm(bob))
		uassert.AbortsWithMessage(t, cur, ErrNote.Error(), func() { Queue(cross(cur), id, note) })
		testing.SetOriginSend(ugnot(MinTip))
		testing.SetRealm(testing.NewUserRealm(bob))
		uassert.AbortsWithMessage(t, cur, ErrNote.Error(), func() { Tip(cross(cur), id, note) })
	}
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Queue(cross(cur), id, strings.Repeat("é", MaxNoteBytes/2)) // 80 bytes exactly

	// A dedication can't break the gnoweb page: no new links, no new columns.
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(carol))
	Queue(cross(cur), id, "[click](javascript:x) | ## hi")
	testing.SkipHeights(1)
	home := Render("")
	uassert.True(t, strings.Contains(home, "> “for carol, happy birthday”"), home)
	uassert.False(t, strings.Contains(home, "](javascript:"))
	uassert.True(t, strings.Contains(home, `\| \#\# hi`))
	uassert.True(t, strings.Contains(home, `Birthday \| song`))
	testing.SkipHeights(later()) // past every scheduled play
}

func TestFeedAndPatrons(cur realm, t *testing.T) {
	testing.SkipHeights(later()) // past every scheduled play
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(carol))
	id := Publish(cross(cur), "Regular's choice", uniqueTune())
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(alice))
	rx := Remix(cross(cur), id, "Regular's remix", uniqueTune())

	before := patronOf(dave)
	spent, plays, tips := int64(0), 0, 0
	if before != nil {
		spent, plays, tips = before.Spent, before.Plays, before.Tips
	}
	testing.SetOriginSend(ugnot(QueuePrice))
	testing.SetRealm(testing.NewUserRealm(dave))
	Queue(cross(cur), id, "for the whole bar")
	testing.SetOriginSend(ugnot(50_000))
	testing.SetRealm(testing.NewUserRealm(dave))
	Tip(cross(cur), rx, "lovely remix")

	p := patronOf(dave)
	urequire.True(t, p != nil)
	uassert.Equal(t, plays+1, p.Plays)
	uassert.Equal(t, tips+1, p.Tips)
	uassert.Equal(t, spent+QueuePrice+50_000, p.Spent)

	// The log is newest first: the tip, the play, the remix, the press.
	f := FeedJSON(4)
	uassert.True(t, strings.HasPrefix(f, `[{"kind":"tip","song":`+strconv.Itoa(rx)), f)
	uassert.True(t, strings.Contains(f, `"note":"lovely remix"`))
	uassert.True(t, strings.Contains(f, `{"kind":"play","song":`+strconv.Itoa(id)))
	uassert.True(t, strings.Contains(f, `{"kind":"remix","song":`+strconv.Itoa(rx)))
	uassert.True(t, strings.Contains(f, `{"kind":"press","song":`+strconv.Itoa(id)))
	uassert.Equal(t, 4, strings.Count(f, `"kind":`))
	uassert.True(t, strings.Contains(NowJSON(), `"feed":[{"kind":"tip"`))

	// The log stays bounded.
	for i := 0; i < FeedSize+5; i++ {
		testing.SetOriginSend(ugnot(MinTip))
		testing.SetRealm(testing.NewUserRealm(bob))
		Tip(cross(cur), id, "")
	}
	uassert.Equal(t, FeedSize, len(feed))
	uassert.Equal(t, FeedSize, strings.Count(FeedJSON(0), `"kind":`))

	// The regulars are ordered by what they've put in.
	js := PatronsJSON(10)
	uassert.True(t, strings.Contains(js, `"address":"`+dave.String()+`"`), js)
	uassert.True(t, strings.Contains(ComposerJSON(dave.String()), `"played":`+strconv.Itoa(plays+1)))
	uassert.True(t, strings.Contains(Render(""), "## At the bar"))
	uassert.True(t, strings.Contains(Render(""), "## Regulars"))
	testing.SkipHeights(later()) // past every scheduled play
}
