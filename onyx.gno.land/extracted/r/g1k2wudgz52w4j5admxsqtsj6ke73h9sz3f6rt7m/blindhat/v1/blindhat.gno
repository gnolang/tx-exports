package blindhat

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/bhcrypto/v1"
)

// publisher may extend the occasions, designs and awards lists. prepare-realms
// rewrites it to the deploying address.
const publisher address = "g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m"

const (
	occasionSecretSanta = "secret-santa"

	minMembers = 4

	// checkWindow is how long the hat must stay unchanged before Start, so
	// checkers have time to flag a bad mix.
	checkWindow int64 = 30 * 60
	// drawLead is how far "draw by" must be from Start.
	drawLead int64 = 24 * 60 * 60
	// prizeAfter is when Detectives can claim, counted from reveal night;
	// prizeWindow is how long they have before the host can take the rest.
	prizeAfter  int64 = 7 * 24 * 60 * 60
	prizeWindow int64 = 7 * 24 * 60 * 60

	// relayFee is paid from the gas pot to whoever sends a link request for
	// someone else (normally the checking service). Measured on gnodev, a
	// relayed Request uses 13.1–13.3M gas and stores 318 bytes: at Onyx's prices
	// (1 ugnot per 1,000 gas, 100 ugnot per byte) and the 20% extra gas a
	// sender asks for, about 47,500 ugnot, or 51,500 with a 40-byte name.
	relayFee int64 = 60_000

	maxTitle = 80
	maxRules = 1000
	maxName  = 40
	maxWish  = 280

	hashBytes  = 32
	linkKeyLen = 32
	linkSigLen = 64

	ugnot = "ugnot"
)

// Why a member is no longer in the round. Every one of them is barred from
// joining it again.
const (
	outLeft    = "left"
	outRemoved = "removed"
	outAbsent  = "absent"
	outCheated = "cheated"
)

const (
	kindJoin  = "join"
	kindLeave = "leave"
	kindMix   = "mix"
)

// state is what the realm stores for a round. Members, changes, flags and
// requests are packed into strings (codec.gno); the working round unpacks
// what a call needs and packs it back.
type state struct {
	ID         uint64
	Host       address
	Occasion   string
	Design     string // the design id its keepsakes are drawn in
	Theme      string // the host's theme key; "" lets the round seed pick
	Title      string
	Rules      string
	RegisterBy int64
	DrawBy     int64
	ExchangeAt int64
	RevealAt   int64 // 0: no reveal night
	Starter    int64
	Referrer   address
	CreatedAt  int64
	Cancelled  bool

	GasPot       int64
	DetectivePot int64

	invited  map[string]string // address -> "wallet" or "link"
	links    map[string]string // link public key -> "open" or "used"
	requests map[string]string // address -> packed request
	members  []string          // packed members, first registration first

	hat        []byte
	hatHash    string
	step       uint32 // the version the next change builds on; never goes down
	redraws    uint32
	history    []string // every change, packed, in order
	live       string   // 4-byte indexes into history: the changes the current hat is made of
	mixFrom    int      // every member needs a live join or mix at or after this position
	waiting    bool     // a wind-back waits for Restore
	want       string   // the hash Restore must match
	lastChange int64

	StartedAt int64 // 0: not started
	opened    int
	RoundSeed string
	flags     []string // packed flags

	finished   bool // the first keepsake is minted
	prizeFixed bool
	winners    []address
	share      int64
	Refunded   bool
}

// round is a round as one call works on it. Members are unpacked when first
// used; a call that changes any calls save before it returns.
type round struct {
	*state
	mem   map[int]*member
	where map[address]int
}

type request struct {
	Addr    address
	Name    string
	Link    string // the link's public key
	Status  string // "pending", "approved" or "declined"
	Relayer address
	At      int64
}

type member struct {
	Addr     address
	Name     string
	Wish     string
	X        string
	Y        string
	SaltHash string
	Salt     string
	joinPos  int
	mixPos   int
	Out      string
	Asked    bool // the host asked them to leave
	Opened   bool
	Pieces   string // hash of their open pieces
	OpenedAt int64  // block height of their Open, so readers can fetch the pieces
	Guess    address
	Card     int // revealed card, -1 until revealed

	// The keepsake: its token id, and the name it is drawn with, fixed at
	// mint. The round holds its design and theme.
	Keepsake string
	KeptName string
	KeptAt   int64
	Claimed  bool

	pos int // place in the member list; not stored
}

// change is one change to the hat. Its proof stays in the transaction; the
// realm keeps the hashes a flag is checked against.
type change struct {
	Step    uint32
	Redraws uint32
	Kind    string
	Who     address
	Before  string
	After   string
	Proof   string
	Height  int64
	Time    int64
}

type flag struct {
	By       address
	Offender address
	Part     string
	Time     int64
}

var (
	rounds avl.Tree // padded id -> *state
	nextID uint64
)

// Create starts a round with the caller as host. GNOT sent with the call
// funds the pots: detective ugnot go to the Detective pot, the rest to the
// gas pot. revealAt 0 means no reveal night. designID "" means the
// occasion's default design; theme "" lets the round seed pick the colours.
func Create(cur realm, occasion, designID, theme, title, rules string, registerBy, drawBy, exchangeAt, revealAt, starter, detective int64, referrer address) uint64 {
	host := cur.Previous().Address()
	sent := received()
	if sent > 0 {
		// Coins may come only straight from a user's transaction, so no realm or
		// script in between can count the same coins twice. The check counts
		// call frames, so it must be made here and not in a helper.
		runtime.AssertOriginCall()
	}
	checkTheme(theme)
	checkText(title, maxTitle, "title", false)
	checkText(rules, maxRules, "rules", true)
	now := time.Now().Unix()
	if registerBy <= now {
		panic("Register by must be in the future.")
	}
	checkDates(registerBy, drawBy, exchangeAt, revealAt)
	designID = pickDesign(occasion, designID, exchangeAt)
	if starter < 0 || detective < 0 || detective > sent {
		panic("The amounts do not add up.")
	}
	if detective > 0 && revealAt == 0 {
		panic("A Detective pot needs a reveal night.")
	}
	if referrer != "" && (!referrer.IsValid() || referrer == host) {
		panic("The referrer must be a valid wallet other than yours.")
	}

	nextID++
	r := wrap(&state{
		ID:           nextID,
		Host:         host,
		Occasion:     occasion,
		Design:       designID,
		Theme:        theme,
		Title:        title,
		Rules:        rules,
		RegisterBy:   registerBy,
		DrawBy:       drawBy,
		ExchangeAt:   exchangeAt,
		RevealAt:     revealAt,
		Starter:      starter,
		Referrer:     referrer,
		CreatedAt:    now,
		GasPot:       sent - detective,
		DetectivePot: detective,
		invited:      map[string]string{},
		links:        map[string]string{},
		requests:     map[string]string{},
		lastChange:   now,
	})
	r.hat = emptyHat()
	r.hatHash = string(hashOf(r.ref(cur), r.hat))
	rounds.Set(roundKey(r.ID), r.state)
	addStats(host, func(s *record) { s.Hosted++ })
	if referrer != "" {
		addStats(referrer, func(s *record) { s.Spark++ })
	}
	chain.Emit("Create", "id", idStr(r.ID), "host", host.String())
	return r.ID
}

// SetDates moves dates later. A date that has passed cannot change, and the
// order register ≤ draw ≤ exchange ≤ reveal must hold. Reveal night cannot be
// turned on or off.
func SetDates(cur realm, id uint64, registerBy, drawBy, exchangeAt, revealAt int64) {
	r := mustRound(id)
	r.mustHost(cur)
	r.mustLive()
	now := time.Now().Unix()
	moveLater("register by", r.RegisterBy, registerBy, now)
	moveLater("draw by", r.DrawBy, drawBy, now)
	moveLater("exchange day", r.ExchangeAt, exchangeAt, now)
	if (r.RevealAt == 0) != (revealAt == 0) {
		panic("Reveal night cannot be turned on or off.")
	}
	moveLater("reveal night", r.RevealAt, revealAt, now)
	checkDates(registerBy, drawBy, exchangeAt, revealAt)
	if r.StartedAt == 0 {
		// The look is fixed from Start; before it, the design must still be
		// available for the new exchange day.
		checkSeason(mustDesign(r.Design), exchangeAt)
	}
	r.RegisterBy, r.DrawBy, r.ExchangeAt, r.RevealAt = registerBy, drawBy, exchangeAt, revealAt
	chain.Emit("SetDates", "id", idStr(id))
}

// Cancel ends the round before exchange day. Nobody gets a keepsake.
func Cancel(cur realm, id uint64) {
	r := mustRound(id)
	r.mustHost(cur)
	r.mustLive()
	if time.Now().Unix() >= r.ExchangeAt {
		panic("A round cannot be cancelled from exchange day on.")
	}
	r.Cancelled = true
	chain.Emit("Cancel", "id", idStr(id))
}

func moveLater(name string, old, next, now int64) {
	if next < old {
		panic("Dates can only move later: " + name + ".")
	}
	if next != old && old <= now {
		panic("This date has passed and cannot change: " + name + ".")
	}
}

func checkDates(registerBy, drawBy, exchangeAt, revealAt int64) {
	if !(registerBy <= drawBy && drawBy <= exchangeAt) {
		panic("Dates must run register by, draw by, then exchange day.")
	}
	if revealAt != 0 && revealAt < exchangeAt {
		panic("Reveal night must not be before exchange day.")
	}
}

func checkText(s string, max int, what string, empty bool) {
	if !utf8.ValidString(s) {
		panic("The " + what + " is not valid text.")
	}
	if len(s) > max {
		panic("The " + what + " is too long.")
	}
	if !empty && len(s) == 0 {
		panic("The " + what + " is empty.")
	}
}

// received reads the ugnot sent with the call.
func received() int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if len(sent) != 1 || sent[0].Denom != ugnot || sent[0].Amount < 0 {
		panic("Send only ugnot.")
	}
	return sent[0].Amount
}

func mustRound(id uint64) *round {
	v := rounds.Get(roundKey(id))
	if v == nil {
		panic("Round does not exist.")
	}
	return wrap(v.(*state))
}

func wrap(s *state) *round {
	return &round{state: s, mem: map[int]*member{}, where: map[address]int{}}
}

// save packs every member this call unpacked back into the stored list.
func (r *round) save() {
	for i, m := range r.mem {
		r.members[i] = m.pack()
	}
}

func (r *round) mustHost(cur realm) {
	if cur.Previous().Address() != r.Host {
		panic("Only the host can do this.")
	}
}

func (r *round) mustLive() {
	if r.Cancelled {
		panic("This round was cancelled.")
	}
}

func (r *round) ref(cur realm) bhcrypto.RoundRef {
	return bhcrypto.RoundRef{ChainID: runtime.ChainID(), Realm: cur.PkgPath(), Round: r.ID}
}

// ctx is what a proof by who at the current version is bound to.
func (r *round) ctx(cur realm, who address) bhcrypto.Context {
	return r.ctxAt(cur, who, r.step, r.redraws)
}

func (r *round) ctxAt(cur realm, who address, step, redraws uint32) bhcrypto.Context {
	return bhcrypto.Context{
		ChainID: runtime.ChainID(),
		Realm:   cur.PkgPath(),
		Round:   r.ID,
		Caller:  who.String(),
		Step:    step,
		Redraws: redraws,
	}
}

func (r *round) member(who address) *member {
	if i, ok := r.where[who]; ok {
		return r.memberAt(i)
	}
	a := who.String()
	for i, s := range r.members {
		// Unpacked members are all in where already; a new one is still "".
		if _, ok := r.mem[i]; ok {
			continue
		}
		if firstStr(s) == a {
			return r.memberAt(i)
		}
	}
	return nil
}

func (r *round) memberAt(i int) *member {
	if m, ok := r.mem[i]; ok {
		return m
	}
	m := unpackMember(r.members[i])
	m.pos = i
	r.mem[i] = m
	r.where[m.Addr] = i
	return m
}

// add puts a new member at the end of the list.
func (r *round) add(m *member) {
	m.pos = len(r.members)
	r.members = append(r.members, "")
	r.mem[m.pos] = m
	r.where[m.Addr] = m.pos
}

// all is every member, in registration order.
func (r *round) all() []*member {
	out := make([]*member, len(r.members))
	for i := range r.members {
		out[i] = r.memberAt(i)
	}
	return out
}

// active is every member still in the round, in registration order.
func (r *round) active() []*member {
	var out []*member
	for _, m := range r.all() {
		if m.Out == "" {
			out = append(out, m)
		}
	}
	return out
}

func (m *member) pack() string {
	p := &packer{}
	p.str(m.Addr.String()).str(m.Name).str(m.Wish).str(m.X).str(m.Y).str(m.SaltHash).str(m.Salt)
	p.num(int64(m.joinPos)).num(int64(m.mixPos)).str(m.Out).bit(m.Asked).bit(m.Opened).str(m.Pieces).num(m.OpenedAt)
	p.str(m.Guess.String()).num(int64(m.Card))
	p.str(m.Keepsake).str(m.KeptName).num(m.KeptAt).bit(m.Claimed)
	return p.done()
}

func unpackMember(s string) *member {
	u := &unpacker{s: s}
	m := &member{}
	m.Addr, m.Name, m.Wish, m.X, m.Y, m.SaltHash, m.Salt = address(u.str()), u.str(), u.str(), u.str(), u.str(), u.str(), u.str()
	m.joinPos, m.mixPos, m.Out, m.Asked, m.Opened, m.Pieces, m.OpenedAt = int(u.num()), int(u.num()), u.str(), u.bit(), u.bit(), u.str(), u.num()
	m.Guess, m.Card = address(u.str()), int(u.num())
	m.Keepsake, m.KeptName, m.KeptAt, m.Claimed = u.str(), u.str(), u.num(), u.bit()
	return m
}

// The changes the current hat is made of, by position.
func (r *round) liveLen() int { return len(r.live) / 4 }

func (r *round) liveAt(i int) *change { return unpackChange(r.history[u32At(r.live, i)]) }

func (r *round) liveChanges() []*change {
	out := make([]*change, r.liveLen())
	for i := range out {
		out[i] = r.liveAt(i)
	}
	return out
}

func (r *round) historyChanges() []*change {
	out := make([]*change, len(r.history))
	for i, s := range r.history {
		out[i] = unpackChange(s)
	}
	return out
}

func (c *change) pack() string {
	p := &packer{}
	p.num(int64(c.Step)).num(int64(c.Redraws)).str(c.Kind).str(c.Who.String())
	p.str(c.Before).str(c.After).str(c.Proof).num(c.Height).num(c.Time)
	return p.done()
}

func unpackChange(s string) *change {
	u := &unpacker{s: s}
	c := &change{}
	c.Step, c.Redraws, c.Kind, c.Who = uint32(u.num()), uint32(u.num()), u.str(), address(u.str())
	c.Before, c.After, c.Proof, c.Height, c.Time = u.str(), u.str(), u.str(), u.num(), u.num()
	return c
}

func (f flag) pack() string {
	return (&packer{}).str(f.By.String()).str(f.Offender.String()).str(f.Part).num(f.Time).done()
}

func (r *round) flagAt(i int) flag {
	u := &unpacker{s: r.flags[i]}
	return flag{By: address(u.str()), Offender: address(u.str()), Part: u.str(), Time: u.num()}
}

func (r *round) request(who address) *request {
	s, ok := r.requests[who.String()]
	if !ok {
		return nil
	}
	u := &unpacker{s: s}
	return &request{Addr: address(u.str()), Name: u.str(), Link: u.str(), Status: u.str(), Relayer: address(u.str()), At: u.num()}
}

func (r *round) setRequest(q *request) {
	p := &packer{}
	p.str(q.Addr.String()).str(q.Name).str(q.Link).str(q.Status).str(q.Relayer.String()).num(q.At)
	r.requests[q.Addr.String()] = p.done()
}

func (r *round) barred(who address) bool {
	m := r.member(who)
	return m != nil && m.Out != ""
}

func roundKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func idStr(id uint64) string { return strconv.FormatUint(id, 10) }
