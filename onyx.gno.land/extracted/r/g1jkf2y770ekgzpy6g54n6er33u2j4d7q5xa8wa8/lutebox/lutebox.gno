// Package lutebox is an on-chain chiptune studio.
//
// Anyone can compose a four-track, 32-step tune, edit it note by note from
// gnoweb, open it up as a jam for others to play along, and finally "press"
// it, which freezes it forever. Any song can be remixed: a remix copies the
// music and remembers its parent, building an on-chain family tree.
//
// Tips flow up that tree. When someone tips a song, its composer keeps 75%
// and 25% goes to the song it remixed, which keeps 75% of that and passes
// 25% on, and so on, up to eight generations. Original composers earn from
// every remix of their work, automatically.
//
// The music engine (notation, scales, ABC, SVG and JSON) lives in the
// stateless package gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/chiptune
// so other realms can import it.
package lutebox

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/chiptune"
)

// Limits.
const (
	MaxTitleLen = 48
	MinTip      = 1000 // ugnot; prevents dust tips
)

// Song is one tune plus its social metadata.
type Song struct {
	ID       uint64
	Title    string
	Composer address
	Parent   uint64   // 0 when the song is an original
	Remixes  []uint64 // direct remixes, oldest first
	Music    chiptune.Song

	Jam     bool // anyone may edit while true
	Pressed bool // frozen forever once true

	Created int64 // block height
	Updated int64 // block height of the last edit
	Edits   int

	contributors *avl.Tree // address -> int (edits made)
	applauders   *avl.Tree // address -> true
	Applause     int

	TipsDirect  int64 // ugnot tipped to this song by listeners
	RoyaltiesIn int64 // ugnot received from tips on its remixes
}

// Composer aggregates one address's activity.
type Composer struct {
	Addr     address
	Songs    []uint64
	Earned   int64 // ugnot received, direct tips and royalties
	Applause int   // applause received on all their songs
	Edits    int   // notes written, on own songs and jams
}

var (
	songs     = avl.NewTree() // songKey(id) -> *Song
	composers = avl.NewTree() // address -> *Composer
	lastID    uint64
	totalTips int64 // ugnot tipped through lutebox, all time
	playerURL string
)

// ---------------------------------------------------------------- writes

// Compose creates a new, empty song and returns its ID. key is a note name
// such as "D" or "F#"; scale is one of chiptune.Scales(); tempo is 60-200.
func Compose(cur realm, title, key, scale string, tempo int) uint64 {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	music, err := chiptune.NewSong(key, scale, tempo)
	must(err)
	return newSong(caller, mustTitle(title), 0, music).ID
}

// Write replaces a whole track with a 32-step pattern. Allowed for the
// composer, or for anyone while the song is an open jam.
func Write(cur realm, id uint64, track int, pattern string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	s := mustEditable(id, caller)
	must(chiptune.ValidateTrack(track, pattern))
	s.Music.Tracks[track] = pattern
	touch(s, caller, "Write")
}

// Edit changes a single step of a track. note is one symbol: "." rest,
// "-" hold, "0"-"9"/"a"-"e" scale degree, or "k" "s" "h" "o" for drums.
func Edit(cur realm, id uint64, track, step int, note string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	s := mustEditable(id, caller)
	if track < 0 || track >= chiptune.NumTracks {
		panic(chiptune.ErrBadTrack.Error())
	}
	p, err := chiptune.SetStep(track, s.Music.Tracks[track], step, note)
	must(err)
	s.Music.Tracks[track] = p
	touch(s, caller, "Edit")
}

// Retune changes key, scale and tempo. Composer only. Because notes are
// stored as scale degrees, the whole song follows.
func Retune(cur realm, id uint64, key, scale string, tempo int) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	s := mustOwned(id, caller)
	mustNotPressed(s)
	music := s.Music
	pc, err := chiptune.ParseKey(key)
	must(err)
	music.Key, music.Scale, music.Tempo = pc, strings.ToLower(strings.TrimSpace(scale)), tempo
	must(music.Validate())
	s.Music = music
	touch(s, caller, "Retune")
}

// Rename sets a new title. Composer only, before pressing.
func Rename(cur realm, id uint64, title string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	s := mustOwned(id, caller)
	mustNotPressed(s)
	s.Title = mustTitle(title)
	touch(s, caller, "Rename")
}

// SetJam opens (true) or closes (false) a song for collaborative editing.
func SetJam(cur realm, id uint64, open bool) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	s := mustOwned(id, caller)
	mustNotPressed(s)
	s.Jam = open
	chain.Emit("Jam", "id", idStr(id), "open", strconv.FormatBool(open))
}

// Press freezes a song forever: no more edits, retunes or renames.
// Remixing stays possible. Composer only.
func Press(cur realm, id uint64) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	s := mustOwned(id, caller)
	mustNotPressed(s)
	if s.Music.NoteCount() == 0 {
		panic("cannot press a silent song")
	}
	s.Pressed = true
	s.Jam = false
	chain.Emit("Press", "id", idStr(id))
}

// Remix copies a song (any song, pressed or not) into a new one owned by
// the caller, linked to its parent. Returns the new song ID.
func Remix(cur realm, id uint64, title string) uint64 {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	parent := mustGet(id)
	t := strings.TrimSpace(title)
	if t == "" {
		t = remixTitle(parent.Title)
	}
	child := newSong(caller, mustTitle(t), parent.ID, parent.Music)
	parent.Remixes = append(parent.Remixes, child.ID)
	return child.ID
}

// Applaud gives a song one round of applause. One per address per song;
// you cannot applaud your own song.
func Applaud(cur realm, id uint64) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	s := mustGet(id)
	if caller == s.Composer {
		panic("you cannot applaud your own song")
	}
	if s.applauders.Has(caller.String()) {
		panic("you already applauded this song")
	}
	s.applauders.Set(caller.String(), true)
	s.Applause++
	getComposer(s.Composer).Applause++
	chain.Emit("Applaud", "id", idStr(id), "by", caller.String())
}

// Tip sends the attached ugnot to the song's composer, with 25% flowing up
// the remix lineage at every generation (see Royalties).
//
// Call it directly from a wallet with -send, for example:
//
//	gnokey maketx call -func Tip -args 3 -send 1000000ugnot ...
func Tip(cur realm, id uint64) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	// Payment guard, two checks that only work together: a direct EOA call
	// guarantees the -send coins landed on this realm, so OriginSend is
	// what we actually received. A code realm or a `maketx run` script in
	// between could have spent the envelope first.
	if !cur.Previous().IsUserCall() {
		panic("Tip must be called directly from a wallet (maketx call)")
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf("ugnot")
	if len(sent) != 1 || amount < MinTip {
		panic("attach at least " + strconv.Itoa(MinTip) + "ugnot, and nothing else")
	}
	s := mustGet(id)
	tipper := cur.Previous().Address()

	shares := Royalties(id, amount)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, sh := range shares {
		song := mustGet(sh.SongID)
		if sh.SongID == id {
			song.TipsDirect += sh.Amount
		} else {
			song.RoyaltiesIn += sh.Amount
		}
		getComposer(sh.To).Earned += sh.Amount
		bk.SendCoins(cur.Address(), sh.To, chain.NewCoins(chain.NewCoin("ugnot", sh.Amount)))
	}
	totalTips += amount
	chain.Emit("Tip", "id", idStr(s.ID), "from", tipper.String(), "ugnot", strconv.FormatInt(amount, 10))
}

// SetPlayerURL sets the web player link shown on song pages. Only the
// owner of this realm's namespace (gno.land/r/<address>/...) may call it.
func SetPlayerURL(cur realm, url string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	if caller != namespaceOwner(cur.PkgPath()) {
		panic("only the realm namespace owner can set the player URL")
	}
	if url != "" && !strings.HasPrefix(url, "https://") {
		panic("player URL must start with https://")
	}
	if strings.ContainsAny(url, " ()[]<>\"'") {
		panic("player URL contains forbidden characters")
	}
	playerURL = url
}

// ----------------------------------------------------------------- reads

// SongCount returns how many songs exist.
func SongCount() int { return songs.Size() }

// SongJSON returns a song as JSON, including the MIDI pitches of every step.
func SongJSON(id uint64) string { return songJSON(mustGet(id)) }

// SongABC returns a song in ABC sheet-music notation.
func SongABC(id uint64) string {
	s := mustGet(id)
	return s.Music.ABC(s.Title, s.Composer.String())
}

// Lineage returns the song's ancestors, nearest first (parent, grandparent...).
func Lineage(id uint64) []uint64 {
	var out []uint64
	s := mustGet(id)
	for s.Parent != 0 && len(out) < 64 {
		out = append(out, s.Parent)
		s = mustGet(s.Parent)
	}
	return out
}

// ---------------------------------------------------------------- helpers

func newSong(composer address, title string, parent uint64, music chiptune.Song) *Song {
	lastID++
	h := runtime.ChainHeight()
	s := &Song{
		ID:           lastID,
		Title:        title,
		Composer:     composer,
		Parent:       parent,
		Music:        music,
		Created:      h,
		Updated:      h,
		contributors: avl.NewTree(),
		applauders:   avl.NewTree(),
	}
	songs.Set(songKey(s.ID), s)
	c := getComposer(composer)
	c.Songs = append(c.Songs, s.ID)
	if parent == 0 {
		chain.Emit("Compose", "id", idStr(s.ID), "by", composer.String())
	} else {
		chain.Emit("Remix", "id", idStr(s.ID), "parent", idStr(parent), "by", composer.String())
	}
	return s
}

// touch records an edit by caller.
func touch(s *Song, caller address, action string) {
	s.Edits++
	s.Updated = runtime.ChainHeight()
	n := 0
	if v := s.contributors.Get(caller.String()); v != nil {
		n = v.(int)
	}
	s.contributors.Set(caller.String(), n+1)
	getComposer(caller).Edits++
	chain.Emit(action, "id", idStr(s.ID), "by", caller.String())
}

// assertCurrent rejects a realm token that does not belong to the running
// call frame. Note that cur.Previous() must be read in the crossing function
// itself: it is relative to the frame it is called from.
func assertCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
}

func mustGet(id uint64) *Song {
	v := songs.Get(songKey(id))
	if v == nil {
		panic("song #" + idStr(id) + " not found")
	}
	return v.(*Song)
}

func mustOwned(id uint64, caller address) *Song {
	s := mustGet(id)
	if s.Composer != caller {
		panic("only the composer can do this")
	}
	return s
}

func mustEditable(id uint64, caller address) *Song {
	s := mustGet(id)
	mustNotPressed(s)
	if s.Composer != caller && !s.Jam {
		panic("this song is not an open jam; remix it to make your own version")
	}
	return s
}

func mustNotPressed(s *Song) {
	if s.Pressed {
		panic("song #" + idStr(s.ID) + " is pressed and can no longer change")
	}
}

func getComposer(addr address) *Composer {
	if v := composers.Get(addr.String()); v != nil {
		return v.(*Composer)
	}
	c := &Composer{Addr: addr}
	composers.Set(addr.String(), c)
	return c
}

// mustTitle trims and validates a title: 1-48 characters from a safe set
// that cannot break Markdown, SVG or JSON.
func mustTitle(t string) string {
	t = strings.TrimSpace(t)
	if t == "" || len(t) > MaxTitleLen {
		panic("title must be 1-" + strconv.Itoa(MaxTitleLen) + " characters")
	}
	for i := 0; i < len(t); i++ {
		c := t[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			strings.IndexByte(" -'.,!?&:", c) >= 0
		if !ok {
			panic("title may only use letters, digits, spaces and - ' . , ! ? & :")
		}
	}
	return t
}

func remixTitle(parent string) string {
	const suffix = " - remix"
	if len(parent)+len(suffix) > MaxTitleLen {
		parent = strings.TrimSpace(parent[:MaxTitleLen-len(suffix)])
	}
	return parent + suffix
}

// namespaceOwner extracts <address> from "gno.land/r/<address>/...".
func namespaceOwner(pkgPath string) address {
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 3 {
		return ""
	}
	a := address(parts[2])
	if !a.IsValid() {
		return ""
	}
	return a
}

func songKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 10-len(s)) + s
}

func idStr(id uint64) string { return strconv.FormatUint(id, 10) }

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}
