package lutebox

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
	fan   = testutils.TestAddress("fan")

	realmAddr = chain.PackageAddress("gno.land/r/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/lutebox")
)

const (
	jigLead  = "0-2-4-..7-6-4-2-0-......4-2-0..."
	jigBass  = "0---....4---....5---....4---...."
	jigDrums = "k.h.s.h.k.h.s.h.k.h.s.h.k.hks.ho"
)

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

func TestComposeAndWrite(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Compose(cross(cur), "Mead Hall Jig", "D", "dorian", 132)
	s := mustGet(id)
	uassert.Equal(t, "Mead Hall Jig", s.Title)
	uassert.Equal(t, alice, s.Composer)
	uassert.Equal(t, "D dorian", s.Music.KeyLabel())
	uassert.Equal(t, 0, s.Music.NoteCount())

	Write(cross(cur), id, 0, jigLead)
	Write(cross(cur), id, 2, jigBass)
	Write(cross(cur), id, 3, jigDrums)
	Edit(cross(cur), id, 1, 0, "4")
	Edit(cross(cur), id, 1, 1, "-")
	uassert.Equal(t, jigLead, s.Music.Tracks[0])
	uassert.True(t, strings.HasPrefix(s.Music.Tracks[1], "4-."))
	uassert.Equal(t, 5, s.Edits)
	uassert.Equal(t, 5, getComposer(alice).Edits)

	// invalid music is rejected with a helpful message
	uassert.AbortsWithMessage(t, cur, "pattern must be exactly 32 steps", func() { Write(cross(cur), id, 0, "0-2") })
	uassert.AbortsWithMessage(t, cur, "'-' (hold) must follow a note or another hold", func() { Edit(cross(cur), id, 0, 31, "-") })
	uassert.AbortsWithMessage(t, cur, ErrTrackMsg, func() { Edit(cross(cur), id, 7, 0, "1") })
	uassert.AbortsWithMessage(t, cur, "unknown scale", func() { Compose(cross(cur), "x", "C", "lydianish", 120) })
	uassert.AbortsWithMessage(t, cur, "title may only use letters, digits, spaces and - ' . , ! ? & :",
		func() { Compose(cross(cur), "[x](javascript:1)", "C", "major", 120) })
	uassert.AbortsWithMessage(t, cur, "title must be 1-48 characters", func() { Compose(cross(cur), "   ", "C", "major", 120) })
}

const ErrTrackMsg = "track must be 0 (lead), 1 (harmony), 2 (bass) or 3 (drums)"

func TestPermissionsAndJam(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Compose(cross(cur), "Private Tune", "C", "major", 100)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "this song is not an open jam; remix it to make your own version",
		func() { Edit(cross(cur), id, 0, 0, "1") })
	uassert.AbortsWithMessage(t, cur, "only the composer can do this", func() { SetJam(cross(cur), id, true) })
	uassert.AbortsWithMessage(t, cur, "only the composer can do this", func() { Retune(cross(cur), id, "A", "minor", 90) })

	testing.SetRealm(testing.NewUserRealm(alice))
	SetJam(cross(cur), id, true)
	testing.SetRealm(testing.NewUserRealm(bob))
	Edit(cross(cur), id, 0, 0, "1") // jam: bob may play along
	s := mustGet(id)
	uassert.Equal(t, byte('1'), s.Music.Tracks[0][0])
	uassert.Equal(t, 1, s.contributors.Get(bob.String()).(int))

	testing.SetRealm(testing.NewUserRealm(alice))
	Retune(cross(cur), id, "Bb", "Blues", 140)
	uassert.Equal(t, "A# blues", s.Music.KeyLabel())
	uassert.Equal(t, 140, s.Music.Tempo)
	uassert.AbortsWithMessage(t, cur, "tempo must be between 60 and 200 BPM", func() { Retune(cross(cur), id, "C", "major", 500) })
	Rename(cross(cur), id, "Not So Private")
	uassert.Equal(t, "Not So Private", s.Title)

	Press(cross(cur), id)
	uassert.True(t, s.Pressed)
	uassert.False(t, s.Jam)
	uassert.AbortsWithMessage(t, cur, "song #"+idStr(id)+" is pressed and can no longer change",
		func() { Edit(cross(cur), id, 0, 1, "2") })
	uassert.AbortsWithMessage(t, cur, "song #"+idStr(id)+" is pressed and can no longer change",
		func() { Rename(cross(cur), id, "Again") })

	silent := Compose(cross(cur), "Silence", "C", "major", 100)
	uassert.AbortsWithMessage(t, cur, "cannot press a silent song", func() { Press(cross(cur), silent) })
	uassert.AbortsWithMessage(t, cur, "song #999 not found", func() { Applaud(cross(cur), 999) })
}

func TestRemixLineageAndApplause(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	orig := Compose(cross(cur), "Goblin Shanty", "A", "minor", 120)
	Write(cross(cur), orig, 0, jigLead)
	Press(cross(cur), orig) // pressed songs can still be remixed

	testing.SetRealm(testing.NewUserRealm(bob))
	r1 := Remix(cross(cur), orig, "")
	uassert.Equal(t, "Goblin Shanty - remix", mustGet(r1).Title)
	uassert.Equal(t, jigLead, mustGet(r1).Music.Tracks[0])
	Edit(cross(cur), r1, 0, 0, "7") // the remix is bob's, and not pressed

	testing.SetRealm(testing.NewUserRealm(carol))
	r2 := Remix(cross(cur), r1, "Shanty of the Shanty")
	uassert.Equal(t, 2, len(Lineage(r2)))
	uassert.Equal(t, r1, Lineage(r2)[0])
	uassert.Equal(t, orig, Lineage(r2)[1])
	uassert.Equal(t, 1, len(mustGet(orig).Remixes))
	// the original was not modified by the remix edit
	uassert.Equal(t, byte('0'), mustGet(orig).Music.Tracks[0][0])

	testing.SetRealm(testing.NewUserRealm(fan))
	Applaud(cross(cur), orig)
	uassert.AbortsWithMessage(t, cur, "you already applauded this song", func() { Applaud(cross(cur), orig) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "you cannot applaud your own song", func() { Applaud(cross(cur), orig) })
	uassert.Equal(t, 1, mustGet(orig).Applause)

	long := strings.Repeat("x", 45)
	testing.SetRealm(testing.NewUserRealm(bob))
	id := Compose(cross(cur), long, "C", "major", 120)
	uassert.Equal(t, 48, len(mustGet(Remix(cross(cur), id, "")).Title))
}

func TestRoyaltiesMath(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	a := Compose(cross(cur), "Root", "C", "major", 120)
	testing.SetRealm(testing.NewUserRealm(bob))
	b := Remix(cross(cur), a, "")
	testing.SetRealm(testing.NewUserRealm(carol))
	c := Remix(cross(cur), b, "")

	shares := Royalties(c, 1_000_000)
	uassert.Equal(t, 3, len(shares))
	uassert.Equal(t, int64(750_000), shares[0].Amount)
	uassert.Equal(t, carol, shares[0].To)
	uassert.Equal(t, int64(187_500), shares[1].Amount)
	uassert.Equal(t, bob, shares[1].To)
	uassert.Equal(t, int64(62_500), shares[2].Amount)
	uassert.Equal(t, alice, shares[2].To)

	// an original keeps everything
	solo := Royalties(a, 12345)
	uassert.Equal(t, 1, len(solo))
	uassert.Equal(t, int64(12345), solo[0].Amount)

	// a 12-generation chain stops after MaxRoyaltyDepth hops, and the
	// shares always add up exactly, with odd amounts too
	last := a
	for i := 0; i < 12; i++ {
		last = Remix(cross(cur), last, "")
	}
	for _, amount := range []int64{1000, 1001, 999_999, 7_777_777} {
		sh := Royalties(last, amount)
		var sum int64
		for _, x := range sh {
			uassert.True(t, x.Amount > 0)
			sum += x.Amount
		}
		uassert.Equal(t, amount, sum)
		uassert.True(t, len(sh) <= MaxRoyaltyDepth+1)
	}
	uassert.Equal(t, 0, len(Royalties(a, 0)))
}

func TestTip(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	a := Compose(cross(cur), "Tip Me", "C", "major", 120)
	testing.SetRealm(testing.NewUserRealm(bob))
	b := Remix(cross(cur), a, "Tip Me Too")

	before := map[address]int64{alice: balance(alice), bob: balance(bob)}

	// a fan tips 2 GNOT on bob's remix: bob gets 75%, alice 25%
	testing.SetRealm(testing.NewUserRealm(fan))
	send := chain.Coins{{"ugnot", 2_000_000}}
	testing.SetOriginSend(send)
	testing.IssueCoins(realmAddr, send) // the coins land on the realm with the call
	Tip(cross(cur), b)

	uassert.Equal(t, int64(1_500_000), balance(bob)-before[bob])
	uassert.Equal(t, int64(500_000), balance(alice)-before[alice])
	uassert.Equal(t, int64(1_500_000), mustGet(b).TipsDirect)
	uassert.Equal(t, int64(500_000), mustGet(a).RoyaltiesIn)
	uassert.Equal(t, int64(0), balance(realmAddr)) // the realm keeps nothing

	// too small, or wrong denom
	testing.SetOriginSend(chain.Coins{{"ugnot", 10}})
	uassert.AbortsWithMessage(t, cur, "attach at least 1000ugnot, and nothing else", func() { Tip(cross(cur), b) })
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}, {"uatom", 1}})
	uassert.AbortsWithMessage(t, cur, "attach at least 1000ugnot, and nothing else", func() { Tip(cross(cur), b) })

	// an intermediate code realm could have spent the envelope: rejected
	testing.SetOriginSend(send)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/wrapper"))
	uassert.AbortsWithMessage(t, cur, "Tip must be called directly from a wallet (maketx call)", func() { Tip(cross(cur), b) })
	testing.SetOriginSend(nil)
}

func TestSetPlayerURL(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "only the realm namespace owner can set the player URL",
		func() { SetPlayerURL(cross(cur), "https://example.com/") })
	owner := address("g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8")
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "player URL must start with https://",
		func() { SetPlayerURL(cross(cur), "javascript:alert(1)") })
	uassert.AbortsWithMessage(t, cur, "player URL contains forbidden characters",
		func() { SetPlayerURL(cross(cur), "https://x.y/\" onclick=\"a") })
	SetPlayerURL(cross(cur), "https://example.github.io/lutebox/player/")
	uassert.Equal(t, "https://example.github.io/lutebox/player/", playerURL)
	SetPlayerURL(cross(cur), "")
}

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(dave))
	id := Compose(cross(cur), "Render Me & You", "E", "pentatonic", 90)
	Write(cross(cur), id, 0, jigLead)
	Write(cross(cur), id, 3, jigDrums)
	sid := idStr(id)

	home := Render("")
	for _, want := range []string{"# 🎻 Lutebox", "## 🆕 Fresh tunes", "Render Me & You", "## 🏆 Top composers",
		"$help&func=Compose"} {
		uassert.True(t, strings.Contains(home, want), "home missing "+want)
	}

	page := Render("song/" + sid)
	for _, want := range []string{"# 🎵 Render Me & You", "data:image/svg+xml;base64,", "Lead     |0-2-4-..7-6-4-2-|0-......4-2-0...|",
		`<gno-form exec="Edit">`, `<gno-input name="id" type="number" value="` + sid + `" readonly="true" />`,
		"func=Applaud&id=" + sid, "func=Tip&.send=1000000ugnot&id=" + sid, "E pentatonic"} {
		uassert.True(t, strings.Contains(page, want), "song page missing "+want)
	}

	abc := Render("song/" + sid + "/abc")
	uassert.True(t, strings.Contains(abc, "T:Render Me & You"))
	uassert.True(t, strings.Contains(abc, "Q:1/4=90"))

	js := Render("song/" + sid + "/json?x=1")
	uassert.True(t, strings.HasPrefix(js, `{"id":`+sid+`,"title":"Render Me & You","composer":"`+dave.String()+`"`))
	uassert.Equal(t, js, SongJSON(id))

	uassert.True(t, strings.Contains(Render("song/"+sid+"/tree"), "⬅ you are here"))
	uassert.True(t, strings.Contains(Render("composer/"+dave.String()), "Render Me & You"))
	uassert.True(t, strings.Contains(Render("guide"), "| `dorian` | folk, tavern jig |"))
	uassert.True(t, strings.Contains(Render("songs/1"), "Page 1 of"))
	for _, bad := range []string{"song", "song/abc", "song/99999", "song/1/nope", "nope"} {
		uassert.True(t, strings.Contains(Render(bad), "That page does not exist"), "should 404: "+bad)
	}
	uassert.Equal(t, "1.5 GNOT", gnot(1_500_000))
	uassert.Equal(t, "0.0625 GNOT", gnot(62_500))
	uassert.Equal(t, "0 GNOT", gnot(0))
}
