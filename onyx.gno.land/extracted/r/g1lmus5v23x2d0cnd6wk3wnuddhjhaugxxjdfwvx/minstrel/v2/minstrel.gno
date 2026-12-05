// Package minstrel is an on-chain songbook for tiny four-channel chiptunes.
//
// Bards publish tunes written in the chiptune notation, other bards toast the
// ones they like, tip the composer in GNOT, and remix any tune into a new one
// that keeps a link to its parent. Every tune is stored as four short lines of
// text and drawn as a piano roll straight from chain state.
package minstrel

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"

	ct "gno.land/p/g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx/chiptune/v1"
)

const (
	MaxTitleRunes = 48
	MinTipUgnot   = 1000 // 0.001 GNOT
)

var (
	ErrNoSong       = errors.New("no song with that number")
	ErrTitle        = errors.New("the title must be 1 to 48 characters, without line breaks")
	ErrOwnToast     = errors.New("you cannot toast your own song")
	ErrDoubleToast  = errors.New("you already toasted this song")
	ErrOwnTip       = errors.New("you cannot tip your own song")
	ErrTipAmount    = errors.New("send at least 1000ugnot (0.001 GNOT) with Tip, and nothing but ugnot")
	ErrTipCallShape = errors.New("Tip must be called directly by a user, with gnokey maketx call or a wallet")
)

// Song is one published tune.
type Song struct {
	ID       int
	Title    string
	Composer address
	BPM      int
	Lines    [ct.NumChannels]string // canonical chiptune text per channel
	Steps    int
	Notes    int
	Parent   int // 0 for an original tune
	Remixes  []int
	Toasts   int
	Tips     int64 // total ugnot tipped
	Height   int64
	Time     time.Time
}

// Bard is what the songbook knows about one address.
type Bard struct {
	Address        address
	Songs          []int
	ToastsGiven    int
	ToastsReceived int
	TipsReceived   int64
	TipsGiven      int64
}

var (
	songs     = avl.NewTree() // padded id -> *Song
	bards     = avl.NewTree() // address -> *Bard
	toasted   = avl.NewTree() // padded id + ":" + address -> true
	byToasts  = avl.NewTree() // toastKey(song) -> id, for the "top" chart
	lastID    int
	totalNote int
	totalTips int64
	totalToas int

	// The deployer may point the pages at a new studio address; nothing else
	// in the songbook has an admin.
	owner     = ownable.NewWithAddress(address("g1lmus5v23x2d0cnd6wk3wnuddhjhaugxxjdfwvx"))
	studioURL = ""
)

func pad(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

// toastKey orders songs by toasts (descending), then by id (ascending).
func toastKey(s *Song) string {
	return pad(999999999-s.Toasts) + ":" + pad(s.ID)
}

func getSong(id int) (*Song, bool) {
	v := songs.Get(pad(id))
	if v == nil {
		return nil, false
	}
	return v.(*Song), true
}

func mustSong(id int) *Song {
	s, ok := getSong(id)
	if !ok {
		panic(ErrNoSong)
	}
	return s
}

func bard(addr address) *Bard {
	if v := bards.Get(addr.String()); v != nil {
		return v.(*Bard)
	}
	b := &Bard{Address: addr}
	bards.Set(addr.String(), b)
	return b
}

func checkTitle(title string) (string, error) {
	title = strings.TrimSpace(title)
	n := utf8.RuneCountInString(title)
	if n == 0 || n > MaxTitleRunes {
		return "", ErrTitle
	}
	for _, r := range title {
		if r == utf8.RuneError || unicode.IsControl(r) {
			return "", ErrTitle
		}
	}
	return title, nil
}

// Publish stores a new tune and returns its number. The four channel lines
// use the chiptune notation; empty channels are allowed as long as at least
// one note plays somewhere. The lines are stored in canonical form.
func Publish(cur realm, title string, bpm int, lead, harmony, bass, drums string) int {
	return publish(cur.Previous().Address(), 0, title, bpm, lead, harmony, bass, drums)
}

// Remix publishes a new tune that credits parent as its source.
func Remix(cur realm, parent int, title string, bpm int, lead, harmony, bass, drums string) int {
	mustSong(parent)
	return publish(cur.Previous().Address(), parent, title, bpm, lead, harmony, bass, drums)
}

func publish(composer address, parent int, title string, bpm int, lead, harmony, bass, drums string) int {
	title, err := checkTitle(title)
	if err != nil {
		panic(err)
	}
	tune, err := ct.NewSong(bpm, lead, harmony, bass, drums)
	if err != nil {
		panic(err)
	}
	lastID++
	s := &Song{
		ID:       lastID,
		Title:    title,
		Composer: composer,
		BPM:      bpm,
		Lines:    tune.Lines(),
		Steps:    tune.Steps(),
		Notes:    tune.NoteCount(),
		Parent:   parent,
		Height:   runtime.ChainHeight(),
		Time:     time.Now(),
	}
	songs.Set(pad(s.ID), s)
	byToasts.Set(toastKey(s), s.ID)
	if parent != 0 {
		p := mustSong(parent)
		p.Remixes = append(p.Remixes, s.ID)
	}
	b := bard(composer)
	b.Songs = append(b.Songs, s.ID)
	totalNote += s.Notes

	ev := []string{"id", strconv.Itoa(s.ID), "composer", composer.String(), "title", title}
	if parent != 0 {
		ev = append(ev, "parent", strconv.Itoa(parent))
		chain.Emit("Remix", ev...)
	} else {
		chain.Emit("Publish", ev...)
	}
	return s.ID
}

// Toast raises a mug to a song. Each address can toast a song once, and not
// its own.
func Toast(cur realm, id int) {
	caller := cur.Previous().Address()
	s := mustSong(id)
	if s.Composer == caller {
		panic(ErrOwnToast)
	}
	key := pad(id) + ":" + caller.String()
	if toasted.Has(key) {
		panic(ErrDoubleToast)
	}
	toasted.Set(key, true)
	byToasts.Remove(toastKey(s))
	s.Toasts++
	byToasts.Set(toastKey(s), s.ID)
	bard(caller).ToastsGiven++
	bard(s.Composer).ToastsReceived++
	totalToas++
	chain.Emit("Toast", "id", strconv.Itoa(id), "from", caller.String())
}

// Tip forwards the ugnot sent with the call to the song's composer, in the
// same transaction. The realm never keeps the coins.
func Tip(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic(ErrTipCallShape)
	}
	caller := cur.Previous().Address()
	s := mustSong(id)
	if s.Composer == caller {
		panic(ErrOwnTip)
	}
	sent := unsafe.OriginSend()
	amount := sent.AmountOf("ugnot")
	if amount < MinTipUgnot || len(sent) != 1 {
		panic(ErrTipAmount)
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), s.Composer, chain.Coins{chain.NewCoin("ugnot", amount)})
	s.Tips += amount
	bard(caller).TipsGiven += amount
	bard(s.Composer).TipsReceived += amount
	totalTips += amount
	chain.Emit("Tip", "id", strconv.Itoa(id), "from", caller.String(), "to", s.Composer.String(), "ugnot", strconv.FormatInt(amount, 10))
}

// SetStudioURL sets the address of the web studio linked from every page.
// Only the deployer can change it; an empty value hides the links.
func SetStudioURL(cur realm, url string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	if url != "" && !strings.HasPrefix(url, "https://") {
		panic("the studio URL must start with https://")
	}
	studioURL = strings.TrimRight(url, "/")
}

// Count returns the number of published songs.
func Count() int { return lastID }

// GetSong returns a copy of a song, for other realms and tools.
func GetSong(id int) (Song, bool) {
	s, ok := getSong(id)
	if !ok {
		return Song{}, false
	}
	c := *s
	c.Remixes = append([]int(nil), s.Remixes...)
	return c, true
}

// HasToasted reports whether addr has toasted song id.
func HasToasted(id int, addr address) bool {
	return toasted.Has(pad(id) + ":" + addr.String())
}

// Tune parses a stored song back into a chiptune.Song.
func Tune(id int) (*ct.Song, error) {
	s, ok := getSong(id)
	if !ok {
		return nil, ErrNoSong
	}
	return ct.NewSong(s.BPM, s.Lines[0], s.Lines[1], s.Lines[2], s.Lines[3])
}

// Owner returns the address allowed to change the studio link.
func Owner() address { return owner.Owner() }
