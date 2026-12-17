// Package jukebox is the Gno Tavern jukebox: a shared, on-chain jukebox.
//
// Anyone can write a two-bar loop (see gno.land/p/g1ydmspz5zf5pntusfym3zkdlfw3jz2zhelapxat/tune) and
// publish it. Patrons drop a coin (QueuePrice) to put a song on the jukebox;
// the queue is a schedule of block times, so every listener hears the same
// bar at the same moment. Every coin goes to composers: a remix passes
// RemixShare percent of what it earns up to the song it remixed, and that
// song passes the same share further up, so a hit pays its whole family tree.
//
// A coin can carry a dedication ("for Ada, happy birthday"), shown to the
// whole room while the song plays. The room keeps a short log of who played
// what, who tipped whom and who pressed a new record, so the tavern knows
// who's at the bar.
//
// There is no admin and no house cut. Coins wait in the realm until each
// composer calls Claim.
package jukebox

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1ydmspz5zf5pntusfym3zkdlfw3jz2zhelapxat/tune"
)

const (
	// QueuePrice is the coin a patron drops to queue a song: 1 GNOT.
	QueuePrice int64 = 1_000_000
	// MinTip is the smallest tip accepted: 0.01 GNOT.
	MinTip int64 = 10_000
	// RemixShare is the percent of a remix's earnings passed to its parent.
	RemixShare int64 = 20
	// MaxRoyaltyHops bounds how far up the remix tree one payment travels.
	MaxRoyaltyHops = 8
	// LoopsPerPlay is how many times the two-bar loop plays per queue.
	LoopsPerPlay = 8
	// MaxUpcoming bounds the queue.
	MaxUpcoming = 20
	// HistorySize is how many finished plays are kept.
	HistorySize = 30
	// LeadInMs gives listeners a moment to tune in before a song starts.
	LeadInMs int64 = 3000
	// ChangeoverMs is the pause between two songs while the jukebox swaps
	// records, like the real machine's arm does.
	ChangeoverMs int64 = 4000
	// MaxTitleBytes bounds a song title.
	MaxTitleBytes = 48
	// MaxNoteBytes bounds a dedication.
	MaxNoteBytes = 80
	// FeedSize is how many lines of the room's log are kept.
	FeedSize = 40
	// MaxDepth bounds the remix tree.
	MaxDepth = 64

	denom = "ugnot"
)

var (
	ErrNotUserCall   = errors.New("jukebox: pay from a wallet with a direct call (maketx call)")
	ErrWrongPayment  = errors.New("jukebox: queueing a song costs exactly 1 GNOT (1000000ugnot)")
	ErrTipTooSmall   = errors.New("jukebox: the smallest tip is 0.01 GNOT (10000ugnot)")
	ErrOnlyUgnot     = errors.New("jukebox: the jukebox only takes ugnot")
	ErrNoSong        = errors.New("jukebox: no song with that number")
	ErrTitle         = errors.New("jukebox: a title needs 1 to 48 bytes of printable text")
	ErrNote          = errors.New("jukebox: a dedication is up to 80 bytes of printable text")
	ErrDuplicateTune = errors.New("jukebox: this exact tune is already on the jukebox; remix it instead")
	ErrSameAsParent  = errors.New("jukebox: a remix has to change something")
	ErrTooDeep       = errors.New("jukebox: this remix chain is too long")
	ErrQueueFull     = errors.New("jukebox: the queue is full, try again after the next song")
	ErrSelfTip       = errors.New("jukebox: you can't tip your own song")
	ErrNothingToPay  = errors.New("jukebox: nothing to claim")
)

// Song is a published loop.
type Song struct {
	ID       int
	Title    string
	Composer address
	Tune     tune.Tune
	Parent   int // 0 for an original
	Root     int // the original at the top of this song's remix tree
	Depth    int // 0 for an original
	Created  int64
	Plays    int   // plays bought by someone other than the composer
	Tips     int64 // ugnot tipped to this song
	Revenue  int64 // ugnot paid in for this song, before royalties move up
	Remixes  int   // direct remixes
	Upstream int64 // ugnot this song has received from its remixes
}

// Play is one slot on the jukebox schedule. Times are unix milliseconds of
// block time.
type Play struct {
	Song   int
	Patron address
	Start  int64
	End    int64
	Paid   int64
	Note   string // the patron's dedication, "" for none
}

// Event is one line in the room's log.
type Event struct {
	Kind   string // "play", "tip", "press", "remix" or "claim"
	Song   int    // 0 for a claim
	Who    address
	Amount int64  // ugnot paid in, or claimed
	Note   string // a dedication, for plays and tips
	At     int64  // unix ms of block time
}

// Patron is what one address has put in the jukebox.
type Patron struct {
	Plays int   // songs queued
	Tips  int   // tips given
	Spent int64 // ugnot paid in, plays and tips together
	Last  int64 // unix ms of their last coin
}

var (
	songs      = avl.NewTree() // pad(id) -> *Song
	byComposer = avl.NewTree() // addr + "/" + pad(id) -> id
	children   = avl.NewTree() // pad(parent) + "/" + pad(child) -> id
	byTune     = avl.NewTree() // canonical tune text -> id
	credits    = avl.NewTree() // addr -> int64, claimable ugnot
	earned     = avl.NewTree() // addr -> int64, lifetime royalties
	patrons    = avl.NewTree() // addr -> *Patron

	queue   []Play  // playing and upcoming, oldest first
	history []Play  // finished plays, oldest first
	feed    []Event // the room's log, oldest first

	lastID       int
	totalIn      int64 // ugnot ever paid in (queues + tips)
	totalClaimed int64 // ugnot ever claimed
)

// Publish adds an original song and returns its number.
func Publish(cur realm, title, text string) int {
	return publish(cur.Previous().Address(), 0, title, text)
}

// Remix publishes a new song that builds on song parent. From then on,
// RemixShare percent of what the remix earns flows to the parent.
func Remix(cur realm, parent int, title, text string) int {
	return publish(cur.Previous().Address(), parent, title, text)
}

func publish(composer address, parent int, title, text string) int {
	title = strings.TrimSpace(title)
	if err := checkTitle(title); err != nil {
		panic(err)
	}
	t, err := tune.Parse(text)
	if err != nil {
		panic(err)
	}
	canon := t.String()
	if byTune.Has(canon) {
		panic(ErrDuplicateTune)
	}

	s := &Song{
		Title:    title,
		Composer: composer,
		Tune:     t,
		Created:  nowMs(),
	}
	if parent != 0 {
		p := mustSong(parent)
		if p.Tune.String() == canon {
			panic(ErrSameAsParent)
		}
		if p.Depth+1 > MaxDepth {
			panic(ErrTooDeep)
		}
		s.Parent = p.ID
		s.Root = p.Root
		s.Depth = p.Depth + 1
		p.Remixes++
	}

	lastID++
	s.ID = lastID
	if s.Root == 0 {
		s.Root = s.ID
	}
	songs.Set(pad(s.ID), s)
	byComposer.Set(composer.String()+"/"+pad(s.ID), s.ID)
	byTune.Set(canon, s.ID)
	if parent != 0 {
		children.Set(pad(parent)+"/"+pad(s.ID), s.ID)
	}

	kind := "press"
	if parent != 0 {
		kind = "remix"
	}
	logEvent(Event{Kind: kind, Song: s.ID, Who: composer})

	chain.Emit("Published",
		"id", strconv.Itoa(s.ID),
		"parent", strconv.Itoa(s.Parent),
		"composer", composer.String(),
	)
	return s.ID
}

// Queue puts song id on the jukebox. Attach exactly QueuePrice ugnot.
// The coin is shared out to the song's composer and, for a remix, up its
// remix tree. note is an optional dedication the room sees while it plays.
func Queue(cur realm, id int, note string) {
	// Payment guard: these two checks only mean something together.
	// IsUserCall makes sure the attached coins landed in this realm (a
	// `maketx run` script or another realm could spend them first), and
	// takePayment checks the amount.
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUserCall)
	}
	paid := takePayment()
	if paid != QueuePrice {
		panic(ErrWrongPayment)
	}
	note = strings.TrimSpace(note)
	if err := checkNote(note); err != nil {
		panic(err)
	}
	s := mustSong(id)
	patron := cur.Previous().Address()

	now := nowMs()
	prune(now)
	if len(queue) >= MaxUpcoming {
		panic(ErrQueueFull)
	}
	start := now + LeadInMs
	if n := len(queue); n > 0 && queue[n-1].End+ChangeoverMs > start {
		start = queue[n-1].End + ChangeoverMs
	}
	p := Play{
		Song:   s.ID,
		Patron: patron,
		Start:  start,
		End:    start + s.Tune.PlayMs(LoopsPerPlay),
		Paid:   paid,
		Note:   note,
	}
	queue = append(queue, p)

	// A composer can play their own song, but it doesn't climb the charts.
	if patron != s.Composer {
		s.Plays++
	}
	s.Revenue += paid
	totalIn += paid
	payRoyalties(s, paid)
	patronPaid(patron, paid, true)
	logEvent(Event{Kind: "play", Song: s.ID, Who: patron, Amount: paid, Note: note})

	chain.Emit("Queued",
		"id", strconv.Itoa(s.ID),
		"patron", patron.String(),
		"start", strconv.FormatInt(p.Start, 10),
		"end", strconv.FormatInt(p.End, 10),
		"note", note,
	)
}

// Tip sends the attached ugnot to song id's composer (and up its remix
// tree). Attach at least MinTip. note is an optional message for them.
func Tip(cur realm, id int, note string) {
	// Same payment guard pair as Queue.
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUserCall)
	}
	paid := takePayment()
	if paid < MinTip {
		panic(ErrTipTooSmall)
	}
	note = strings.TrimSpace(note)
	if err := checkNote(note); err != nil {
		panic(err)
	}
	s := mustSong(id)
	tipper := cur.Previous().Address()
	if tipper == s.Composer {
		panic(ErrSelfTip)
	}
	s.Tips += paid
	s.Revenue += paid
	totalIn += paid
	payRoyalties(s, paid)
	patronPaid(tipper, paid, false)
	logEvent(Event{Kind: "tip", Song: s.ID, Who: tipper, Amount: paid, Note: note})

	chain.Emit("Tipped",
		"id", strconv.Itoa(s.ID),
		"tipper", tipper.String(),
		"amount", strconv.FormatInt(paid, 10),
		"note", note,
	)
}

// Claim sends the caller everything the jukebox owes them and returns the
// amount in ugnot.
func Claim(cur realm) int64 {
	who := cur.Previous().Address()
	amount := creditOf(who)
	if amount <= 0 {
		panic(ErrNothingToPay)
	}
	// Clear the debt before the coins move.
	credits.Remove(who.String())
	totalClaimed += amount

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), who, chain.NewCoins(chain.NewCoin(denom, amount)))
	logEvent(Event{Kind: "claim", Who: who, Amount: amount})

	chain.Emit("Claimed",
		"composer", who.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return amount
}

// payRoyalties shares amount between song s's composer and its ancestors:
// each remix keeps (100 - RemixShare)% and passes the rest to its parent.
// The last song reached keeps whatever is left, so no coin is lost.
func payRoyalties(s *Song, amount int64) {
	node := s
	for hop := 0; amount > 0; hop++ {
		if node.Parent == 0 || hop >= MaxRoyaltyHops {
			credit(node.Composer, amount)
			return
		}
		up := amount * RemixShare / 100
		credit(node.Composer, amount-up)
		amount = up
		node = mustSong(node.Parent)
		node.Upstream += up
	}
}

// takePayment returns the ugnot attached to the call and refuses any other
// denomination, which would otherwise be stuck in the realm.
func takePayment() int64 {
	sent := unsafe.OriginSend()
	var amount int64
	for _, c := range sent {
		if c.Denom != denom {
			panic(ErrOnlyUgnot)
		}
		amount += c.Amount
	}
	return amount
}

func credit(addr address, amount int64) {
	if amount <= 0 {
		return
	}
	credits.Set(addr.String(), creditOf(addr)+amount)
	earned.Set(addr.String(), earnedBy(addr)+amount)
}

func creditOf(addr address) int64 {
	v := credits.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func earnedBy(addr address) int64 {
	v := earned.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// prune moves finished plays from the queue to the history.
func prune(now int64) {
	i := 0
	for i < len(queue) && queue[i].End <= now {
		i++
	}
	if i == 0 {
		return
	}
	history = append(history, queue[:i]...)
	if over := len(history) - HistorySize; over > 0 {
		history = append([]Play{}, history[over:]...)
	}
	queue = append([]Play{}, queue[i:]...)
}

// logEvent adds a line to the room's log, dropping the oldest past FeedSize.
func logEvent(e Event) {
	e.At = nowMs()
	feed = append(feed, e)
	if over := len(feed) - FeedSize; over > 0 {
		feed = append([]Event{}, feed[over:]...)
	}
}

// patronPaid adds a coin to what addr has put in the jukebox.
func patronPaid(addr address, amount int64, play bool) {
	p := patronOf(addr)
	if p == nil {
		p = &Patron{}
		patrons.Set(addr.String(), p)
	}
	if play {
		p.Plays++
	} else {
		p.Tips++
	}
	p.Spent += amount
	p.Last = nowMs()
}

func patronOf(addr address) *Patron {
	v := patrons.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Patron)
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

func checkTitle(title string) error {
	if len(title) == 0 || len(title) > MaxTitleBytes || !printable(title) {
		return ErrTitle
	}
	return nil
}

// checkNote allows an empty dedication.
func checkNote(note string) error {
	if len(note) > MaxNoteBytes || !printable(note) {
		return ErrNote
	}
	return nil
}

func printable(text string) bool {
	if !utf8.ValidString(text) {
		return false
	}
	for _, r := range text {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) {
			return false
		}
		// Bidi overrides and zero-width characters can disguise text.
		if (r >= 0x200b && r <= 0x200f) || (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) || r == 0xfeff {
			return false
		}
	}
	return true
}

func nowMs() int64 {
	return time.Now().UnixNano() / int64(time.Millisecond)
}

// pad gives ids a fixed width so tree keys sort by number.
func pad(id int) string {
	s := strconv.Itoa(id)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}
