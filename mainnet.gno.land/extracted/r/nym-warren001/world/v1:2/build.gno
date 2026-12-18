package world

import (
	"chain"
	"chain/banker"
	"chain/markdown"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nym-warren001/grammar/v1"
	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/scene/v1"
)

// DescribeFn is a room's optional describe func: extra text for a look,
// computed from the player's flags and the scene state. It runs as foreign
// code, under the room's authority, on every look in the room.
type DescribeFn func(cur realm, ctx kit.Ctx) string

// VerbFn is a room's handler: the world calls it for every command in the
// room that the world does not handle itself.
type VerbFn func(cur realm, ctx kit.Ctx) kit.Reply

// RegisterRoom makes the calling realm a room. Call it from the
// room's init:
//
//	func init(cur realm) {
//		world.RegisterRoom(cross(cur), kit.Spec{Owner: cur.Previous().Address(), ...}, nil, handle)
//	}
//
// (In init, cur.Previous() is the account signing the transaction that adds
// the package. gno test has no signer, so the launch rooms wrap this in an
// owner(cur) helper that falls back to a fixed test address: see
// rooms/commons/v1.)
//
// The room is the caller's own package path, nothing the spec says: a realm
// can register only itself, once. Its owner must be the account that signs
// the registering transaction. handle may be nil (a scenery room) and so
// may describe. New rooms are not yet on the map; they appear once someone
// digs an exit to them, which needs them listed.
//
// Listing. A room's code runs under its own authority in the visitor's
// transaction, so whatever it writes to its own realm is paid for by the
// visitor's storage deposit, and the chain refunds a deposit to whoever
// signs the transaction that frees the bytes: the room's owner can free
// them and keep the refund. Nothing in interrealm v2 lets the world call
// code read-only. So a room that brings code (a handler or a describe
// func) registers unlisted, and its code runs for no visitor until whoever
// governs listing (the policy realm, or before one the admin) has read it
// and listed it with SetListed. A scenery room has no code to run and is
// listed at once. The one exception is a world whose admin is the empty
// address, which no account can sign as (only gno test makes one): there
// nobody could ever list a room, so every room is listed at once.
func RegisterRoom(cur realm, spec kit.Spec, describe DescribeFn, handle VerbFn) {
	if locked {
		panic("warren: refused while a room's code is running")
	}
	if successor != "" {
		panic(movedTo + successor + ": register there")
	}
	prev := cur.Previous()
	path := prev.PkgPath()
	switch {
	case !prev.IsCode() || prev.IsEphemeral():
		panic("warren: rooms are registered by a deployed realm, not by a user or a run")
	case !strings.HasPrefix(path, "gno.land/r/") || strings.Contains(path, "#"):
		// "#" marks a sub-realm identity (cur.Sub): one realm, one room.
		panic("warren: rooms must be realms under gno.land/r/, not " + path)
	case path == self:
		panic("warren: the world is not a room")
	case rooms.Has(path):
		panic("warren: room already registered: " + path)
	}
	if !validAddr(spec.Owner) {
		panic("warren: room owner is not a valid address")
	}
	// The owner is a value the room chose, so it is believed only for the
	// account that signs the registration (its deployer, when the room
	// registers from init): no realm can put a room in someone else's name.
	// A room is handed on with TransferRoom. The origin is empty only where
	// there is no transaction at all, as when gno test loads packages.
	if o := unsafe.OriginCaller(); o != "" && spec.Owner != o {
		panic("warren: a room's owner must be the account that signs its registration; hand it on with TransferRoom")
	}
	// (A transfer is an offer the new owner must accept, AcceptRoom, so
	// neither way puts a room in the name of someone who did not sign.)
	title, blurb, sc, verbs := checkSpec(spec)
	slug := slugOf(path)
	listed := (describe == nil && handle == nil) || (policy == "" && admin == "")
	r := &room{
		path:       path,
		slug:       slug,
		title:      title,
		blurb:      blurb,
		scene:      sc,
		verbs:      verbs,
		owner:      spec.Owner,
		describe:   describe,
		handle:     handle,
		listed:     listed,
		registered: runtime.ChainHeight(),
		// The rings are made at full size now, so that players never
		// pay for them.
		log:  make([]string, 0, LogSize),
		here: make([]string, 0, hereRing),
	}
	rooms.Set(path, r)
	slugs.Set(slug, path)
	wd.event("Register", "room", path, "slug", slug, "owner", spec.Owner.String(), "listed", jbool(listed))
}

// slugOf gives the room at path its slug. The base is the last path segment
// that is not a version (v1, v2, ...), reduced to [a-z0-9-] with no dash at
// either end, at most MaxSlug bytes, "room" if nothing is left; the slug is
// the base, or base-2, base-3, ... whichever is free. The slug names the
// room's tip jar (cur.Sub("tips/<slug>")), whose path segments must start
// and end with a letter or digit.
//
// The launch rooms (design-core §11) have their slugs kept for them: each
// is free only for the path it will have, <namespace>/rooms/<name>/v1 in
// this world's own namespace, where nobody else can deploy. Slugs are first
// come, first served, and a stranger who deployed a realm named commons
// before the launch rooms would otherwise take "commons", and with it every
// link and ghost page that names it. The rule is code, not entries in the
// slugs tree, which would cost the deployment some 10 KB.
func slugOf(path string) string {
	segs := strings.Split(path, "/")
	base := ""
	for i := len(segs) - 1; i >= 0; i-- {
		seg := segs[i]
		version := len(seg) >= 2 && seg[0] == 'v'
		for j := 1; j < len(seg) && version; j++ {
			version = seg[j] >= '0' && seg[j] <= '9'
		}
		if !version {
			base = seg
			break
		}
	}
	out := ""
	dash := false
	for i := 0; i < len(base); i++ {
		c := base[i]
		switch {
		case c >= 'A' && c <= 'Z':
			c += 'a' - 'A'
		case (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'):
		case c == '-' || c == '_' || c == '.':
			dash = out != ""
			continue
		default:
			continue
		}
		if dash {
			out += "-"
			dash = false
		}
		out += string(c)
	}
	// trim cuts s to max bytes and drops any dash left at the end.
	trim := func(s string, max int) string {
		if len(s) > max {
			s = s[:max]
		}
		for len(s) > 0 && s[len(s)-1] == '-' {
			s = s[:len(s)-1]
		}
		return s
	}
	if out = trim(out, MaxSlug); out == "" {
		out = "room"
	}
	kept := ""
	switch out {
	case "commons", "library", "tinker", "observatory", "portalhall":
		if i := strings.LastIndex(self, "/world/"); i >= 0 {
			kept = self[:i] + "/rooms/" + out + "/v1"
		}
	}
	if !slugs.Has(out) && (kept == "" || kept == path) {
		return out
	}
	for n := 2; ; n++ {
		suffix := "-" + strconv.Itoa(n)
		s := trim(out, MaxSlug-len(suffix)) + suffix
		if !slugs.Has(s) {
			return s
		}
	}
}

// UpdateRoom changes the calling room's title, blurb, scene and verbs. The
// owner stays as it is (spec.Owner is ignored). A new scene spec clears the
// scene state, whose props may no longer exist.
func UpdateRoom(cur realm, spec kit.Spec) {
	if locked {
		panic("warren: refused while a room's code is running")
	}
	if successor != "" {
		panic(movedTo + successor)
	}
	prev := cur.Previous()
	r := roomAt(prev.PkgPath())
	if !prev.IsCode() || r == nil || r.path == self {
		panic("warren: only a registered room can update itself")
	}
	title, blurb, sc, verbs := checkSpec(spec)
	if sc != r.scene {
		r.scene = sc
		r.state = nil
	}
	r.title = title
	r.blurb = blurb
	r.verbs = verbs
	wd.event("Update", "room", r.path)
}

// checkSpec validates a spec and returns what the world stores.
func checkSpec(spec kit.Spec) (title, blurb, sc string, verbs []string) {
	title = clean(spec.Title, kit.MaxTitle)
	if !visibleTitle(title) {
		panic("warren: a room needs a title with a letter or digit in it")
	}
	if len(spec.Blurb) > kit.MaxBlurb {
		panic("warren: blurb longer than 600 bytes")
	}
	// A blurb is one paragraph; its line breaks become spaces rather than
	// vanishing between two words.
	blurb = clean(strings.ReplaceAll(spec.Blurb, "\n", " "), kit.MaxBlurb)
	sc = spec.Scene
	if sc == "" {
		sc = defaultScene
	}
	if why := scene.Validate(sc); why != "" {
		panic("warren: bad scene: " + why)
	}
	if spec.Verbs != "" {
		for _, v := range strings.Split(spec.Verbs, ",") {
			v = strings.TrimSpace(v)
			if !isWord(v, kit.MaxVerbLen) {
				panic("warren: bad verb " + quote(v))
			}
			if !hasS(verbs, v) {
				verbs = append(verbs, v)
			}
		}
		if len(verbs) > kit.MaxVerbs {
			panic("warren: more than 16 verbs")
		}
	}
	return title, blurb, sc, verbs
}

// Dig opens an exit dir from room from to room to, and, when back is not
// empty, an exit back from to to from. from and to are paths or
// slugs. The caller must own from, or from must be open and the caller own
// to: anyone may open a way from an open room to a room of their own, one
// per builder (counted by who dug it). A back exit is a change to to, so
// it needs the caller to own to. Master only.
func Dig(cur realm, from, dir, to, back string) {
	caller := wd.user(cur, true, false)
	if successor != "" {
		panic(movedTo + successor)
	}
	f := mustFind(from)
	d := mustFind(to)
	dir = exitName(dir)
	if back != "" {
		back = exitName(back)
	}
	if f == d {
		panic("warren: an exit cannot lead into the room it leaves")
	}
	if f.owner != caller && !(f.open && d.owner == caller) {
		panic("warren: you can only dig from a room you own, or from an open room to a room you own")
	}
	if !d.listed {
		panic("warren: " + d.slug + " is not listed")
	}
	if len(f.exits) >= MaxExits {
		panic("warren: " + f.slug + " already has 12 exits")
	}
	if f.exitIndex(dir) >= 0 {
		panic("warren: " + f.slug + " already has an exit " + dir)
	}
	if f.owner != caller && hasS(f.diggers, string(caller)) {
		// An open room gives each builder one way out of it, or one account
		// could take all twelve exits of the spawn for its own rooms and
		// leave no way in for anyone else. A builder's exit is the one they
		// dug, whoever owns its destination now: counting exits by who owns
		// where they lead let a builder dig, hand the room on (TransferRoom)
		// and dig again, twelve times over.
		panic("warren: you already have an exit from " + f.slug + "; an open room gives each builder one")
	}
	if back != "" {
		if d.owner != caller {
			panic("warren: only the owner of " + d.slug + " can dig a way back from it")
		}
		if len(d.exits) >= MaxExits {
			panic("warren: " + d.slug + " already has 12 exits")
		}
		if d.exitIndex(back) >= 0 {
			panic("warren: " + d.slug + " already has an exit " + back)
		}
	}
	// addExit appends an exit dir from r to room to, dug by the caller, to
	// r's three parallel slices, each in a fresh array. Dig and Undig are
	// the only writers of exits, to and diggers, so the three stay
	// aligned. A fresh array of rooms references again every room it
	// holds, and each of them is written anew: some 0.35M gas on chain for
	// every exit r already has. Spare capacity would let to grow in place,
	// but its empty slots are stored too (~60 bytes each), and at Onyx's
	// prices (100 ugnot a byte of storage, 1 ugnot per 1000 gas) a byte
	// costs as much as 100k gas. Digs are rare; storage is for good. It is
	// a closure: as a method of room every transaction would load it with
	// the type (world.gno's core), and as a function of the package it would make
	// the package block, which every transaction reads, ~330 bytes longer.
	addExit := func(r *room, dir string, to *room) {
		r.exits = append(wd.cloneS(r.exits), dir)
		r.diggers = append(wd.cloneS(r.diggers), string(caller))
		ts := make([]*room, 0, len(r.to)+1)
		ts = append(ts, r.to...)
		r.to = append(ts, to)
	}
	addExit(f, dir, d)
	place(f, dir, d)
	wd.event("Dig", "from", f.path, "dir", dir, "to", d.path)
	if back != "" {
		addExit(d, back, f)
		wd.event("Dig", "from", d.path, "dir", back, "to", f.path)
	}
}

// Undig closes the exit dir of room from. The caller must own from, or from
// must be open and the caller own the exit's destination. Master only.
func Undig(cur realm, from, dir string) {
	caller := wd.user(cur, true, false)
	if successor != "" {
		panic(movedTo + successor)
	}
	f := mustFind(from)
	dir = exitName(dir)
	i := f.exitIndex(dir)
	if i < 0 {
		panic("warren: " + f.slug + " has no exit " + dir)
	}
	to := f.to[i]
	if f.owner != caller && (!f.open || to.owner != caller) {
		panic("warren: you can only undig from a room you own, or an exit of an open room that leads to a room you own")
	}
	// Each slice without its i-th element, in a fresh array.
	exits := make([]string, 0, len(f.exits)-1)
	diggers := make([]string, 0, len(f.exits)-1)
	tos := make([]*room, 0, len(f.exits)-1)
	f.exits = append(append(exits, f.exits[:i]...), f.exits[i+1:]...)
	f.diggers = append(append(diggers, f.diggers[:i]...), f.diggers[i+1:]...)
	f.to = append(append(tos, f.to[:i]...), f.to[i+1:]...)
	wd.event("Undig", "from", f.path, "dir", dir, "to", to.path)
}

func mustFind(ref string) *room {
	r := findRoom(ref)
	if r == nil {
		panic("warren: no room " + quote(ref))
	}
	return r
}

// exitName canonicalizes a direction ("N" → "north") and checks any other
// exit name.
func exitName(dir string) string {
	if d, ok := grammar.Direction(dir); ok {
		return d
	}
	if !isWord(dir, kit.MaxExitName) {
		panic("warren: bad exit name " + quote(dir))
	}
	return dir
}

// place puts to on the map, if it is not there yet and from is: at from's
// cell plus the compass step of dir (y grows southwards), or, when dir is
// not a compass direction or that cell is taken, at the first free cell in
// rings around that target, each ring read row by row from its top-left
// corner. The search is bounded (4 rings), so that Dig never walks an
// unbounded part of the map: past it, the room stays off the map.
func place(from *room, dir string, to *room) {
	if to.placed || !from.placed {
		return
	}
	// claim places to at (x, y) if that cell is free.
	claim := func(x, y int) bool {
		key := cellKey(x, y)
		if cells.Has(key) {
			return false
		}
		cells.Set(key, to.path)
		to.x, to.y, to.placed = x, y, true
		return true
	}
	tx, ty := from.x, from.y
	dx, dy, compass := 0, 0, true
	switch dir {
	case "north":
		dy = -1
	case "south":
		dy = 1
	case "east":
		dx = 1
	case "west":
		dx = -1
	case "northeast":
		dx, dy = 1, -1
	case "northwest":
		dx, dy = -1, -1
	case "southeast":
		dx, dy = 1, 1
	case "southwest":
		dx, dy = -1, 1
	default:
		compass = false
	}
	if compass {
		tx += dx
		ty += dy
		if claim(tx, ty) {
			return
		}
	}
	for k := 1; k <= 4; k++ {
		for y := ty - k; y <= ty+k; y++ {
			for x := tx - k; x <= tx+k; x++ {
				if (y == ty-k || y == ty+k || x == tx-k || x == tx+k) && claim(x, y) {
					return
				}
			}
		}
	}
}

// Owners and coins (§9.2). A room's owner is an address the world keeps,
// set from kit.Spec.Owner at registration and changed only by a transfer
// its new owner accepts (TransferRoom, AcceptRoom): it may dig from the
// room, open it to other builders and claim its tips. None of these needs
// the owner to be a player.
//
// Tips. Every room has a tip jar: the address of the world's sub-realm
// identity "tips/<slug>" (chain.DerivePkgSubAddr), which anyone can compute
// and nobody but the world can spend, because only the world can mint that
// identity (cur.Sub) and the sub-identity can only send (RealmSend). Tip
// forwards what the tipper attached to the call into the jar; ClaimTips
// pays the jar's ugnot out to the room's owner. The jar is the ledger: the world
// keeps no balance of its own, so no bookkeeping can drift from the bank.

// SetOpen opens a room to other builders, or closes it: anyone may dig an
// exit from an open room into a room of their own (Dig). Master, room owner.
func SetOpen(cur realm, room string, open bool) {
	caller := wd.user(cur, true, false)
	if successor != "" {
		panic(movedTo + successor)
	}
	r := mustFind(room)
	if r.owner != caller {
		panic("warren: only the owner of " + r.slug + " can do this")
	}
	if r.open != open {
		r.open = open
	}
	wd.event("Open", "room", r.path, "open", jbool(open))
}

// TransferRoom offers a room to another account; it becomes the room's
// owner when it accepts (AcceptRoom). Until then nothing changes, and a new
// offer replaces the last; an offer to the owner's own address withdraws
// it. Master, room owner.
//
// A transfer takes two signatures because the owner is shown everywhere as
// the room's author: a room handed to an account in one step could put its
// words in the name of someone who never agreed to it, as a registration
// in another's name could (RegisterRoom refuses that).
func TransferRoom(cur realm, room string, to address) {
	caller := wd.user(cur, true, false)
	r := mustFind(room)
	if r.owner != caller {
		panic("warren: only the owner of " + r.slug + " can do this")
	}
	if !validAddr(to) {
		panic("warren: " + quote(string(to)) + " is not a valid address")
	}
	if to == caller {
		if r.heir == "" {
			panic("warren: " + r.slug + " is already yours")
		}
		to = "" // withdrawn
	}
	if r.heir != to {
		r.heir = to
	}
	wd.event("Offer", "room", r.path, "from", caller.String(), "to", to.String())
}

// AcceptRoom takes a room its owner offered to the caller (TransferRoom):
// the caller becomes its owner. Master.
func AcceptRoom(cur realm, room string) {
	caller := wd.user(cur, true, false)
	r := mustFind(room)
	if r.heir == "" || r.heir != caller {
		panic("warren: " + r.slug + " has not been offered to you")
	}
	from := r.owner
	r.owner = caller
	r.heir = ""
	wd.event("Transfer", "room", r.path, "from", from.String(), "to", caller.String())
}

// Tip puts the ugnot attached to this call (gnokey's -send) into a room's
// tip jar. Anyone may tip, joined or not; master only, since it spends.
//
// unsafe.OriginSend describes coins that reached this realm only when the
// call came straight from a wallet: code in between could have spent the
// envelope elsewhere and left a phantom payment. user makes sure of that
// (cur.Previous().IsUserCall()), and lets the coins through (coins true).
func Tip(cur realm, room string) {
	wd.user(cur, true, true)
	r := mustFind(room)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("warren: a tip is ugnot attached to the call, e.g. -send 1000000ugnot")
	}
	amount := sent[0].Amount
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), jar(r), chain.Coins{{Denom: "ugnot", Amount: amount}})
	r.tips += amount
	wd.event("Tip", "room", r.path, "amount", strconv.FormatInt(amount, 10)+"ugnot")
}

// ClaimTips pays the ugnot in a room's tip jar to its owner. Master, room
// owner.
//
// Only ugnot: anyone can send coins of any denomination to any address,
// and a realm can issue coins of its own, so paying out "everything in the
// jar" let a stranger decide what a claim must carry. Some eighty one-unit
// denominations made the Claim event's amount longer than an event
// attribute may be, and every claim of that room failed for good. Coins of
// other denominations stay in the jar.
func ClaimTips(cur realm, room string) {
	caller := wd.user(cur, true, false)
	r := mustFind(room)
	if r.owner != caller {
		panic("warren: only the owner of " + r.slug + " can do this")
	}
	// cur.Sub mints the jar's identity; it must be called on this
	// function's own cur, which is why it is not in a helper.
	sub := cur.Sub("tips/" + r.slug) // the jar's sub-path: see jar
	b := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	amount := b.GetCoin(sub.Address(), "ugnot")
	if amount <= 0 {
		panic("warren: the tip jar of " + r.slug + " is empty")
	}
	b.SendCoins(sub.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amount}})
	wd.event("Claim", "room", r.path, "to", caller.String(), "amount", strconv.FormatInt(amount, 10)+"ugnot")
}

// jar is the address of a room's tip jar, at the sub-path "tips/" + slug
// (ClaimTips spends from it as cur.Sub of the same). Slugs are [a-z0-9-]
// with a letter or digit at both ends (slugOf), which is
// exactly a legal sub-path segment, and they never change once given.
func jar(r *room) address { return chain.DerivePkgSubAddr(self, "tips/"+r.slug) }

// Governance (§9.4). The admin (the account that published the world)
// governs until a policy realm accepts the governance it was offered; from
// then on only the policy realm does, and it may hand over to another. The
// gate is govern (at the end of this file). Nothing here walks players or rooms.
//
// Handing over takes two steps, an offer and the named realm's acceptance
// (SetPolicy then AcceptPolicy, SetSuccessor then AcceptSuccessor): there is
// no way back to the admin and only one successor, so a path mistyped, or
// in a namespace someone else can deploy to, must not take effect alone.
// The realm proves it exists and means to govern by calling back.

var (
	offeredPolicy    string // named by SetPolicy, until that realm accepts (AcceptPolicy)
	offeredSuccessor string // named by SetSuccessor, until that world accepts (AcceptSuccessor)
)

// SetListed lists or unlists a room. An unlisted room cannot be dug into,
// its code is not called and its words are not shown (its slug stands in); players
// in it are sent to spawn the next time they act (Do). Unlisting also takes
// it off the map and frees its cell for another room; listed again, it
// returns to the map when someone next digs a way into it. The spawn room
// cannot be unlisted: set another spawn first.
func SetListed(cur realm, room string, listed bool) {
	govern(cur)
	r := mustFind(room)
	if !listed && r.path == spawn {
		panic("warren: the spawn room cannot be unlisted; set another spawn first")
	}
	if r.listed == listed {
		return
	}
	r.listed = listed
	if !listed && r.placed {
		// The cells around the spawn are first come, first served; an
		// unlisted room must not keep one for good.
		cells.Remove(cellKey(r.x, r.y))
		r.x, r.y, r.placed = 0, 0, false
	}
	wd.event("Listed", "room", r.path, "listed", jbool(listed))
}

// SetPolicy offers governance to the policy realm at path, which takes it
// by calling AcceptPolicy. The admin makes the first offer; after that only
// the current policy realm can offer it on. A new offer replaces the last,
// and an empty path withdraws it. There is no way back to the admin.
func SetPolicy(cur realm, path string) {
	govern(cur)
	if path != "" {
		checkRealmPath(path, "gno.land/r/")
	}
	offeredPolicy = path
	wd.event("PolicyOffer", "policy", path)
}

// AcceptPolicy makes the calling realm the policy realm, if SetPolicy
// offered it governance.
func AcceptPolicy(cur realm) {
	if locked {
		panic("warren: refused while a room's code is running")
	}
	prev := cur.Previous()
	if offeredPolicy == "" || !prev.IsCode() || prev.PkgPath() != offeredPolicy {
		panic("warren: only the realm SetPolicy named can accept governance")
	}
	policy = offeredPolicy
	offeredPolicy = ""
	wd.event("Policy", "policy", policy)
}

// SetSpawn makes a listed room the place newcomers arrive in, and where
// home and lost players lead. Players already in the Warren stay where
// they are.
func SetSpawn(cur realm, room string) {
	govern(cur)
	r := mustFind(room)
	if !r.listed {
		panic("warren: the spawn must be a listed room")
	}
	spawn = r.path
	spawnAt = r
	wd.event("Spawn", "room", r.path)
}

// SetSuccessor names the world that replaces this one: an offer the world
// at path takes by calling AcceptSuccessor, once, when it is ready. It must
// be a Warren world (kit.WorldPrefix), because rooms only answer to those
// (kit.Check). A new offer replaces the last, and an empty path withdraws
// it.
//
// Once a successor has accepted, this world stands still, so that what the
// successor copies cannot drift: Do answers every command with where the
// Warren has gone, and Join, RegisterRoom, UpdateRoom, Dig, Undig, SetOpen,
// Flag and DeclareResident refuse. What belongs to accounts keeps working:
// Leave (and its refund), Tip, ClaimTips, TransferRoom and AcceptRoom; so
// do governance, the reads and the pages. The successor carries the rooms
// on: their code through Handover, everything else about them through
// RoomJSON, and each player's items and progress through PlayerJSON.
// Clients read the successor from WorldJSON and move on.
func SetSuccessor(cur realm, path string) {
	govern(cur)
	if successor != "" {
		panic("warren: the successor is already set, to " + successor)
	}
	if path != "" {
		checkRealmPath(path, kit.WorldPrefix)
	}
	offeredSuccessor = path
	wd.event("SuccessorOffer", "successor", path)
}

// AcceptSuccessor makes the calling world this world's successor, if
// SetSuccessor offered it the place. From then on this world takes no more
// play (SetSuccessor).
func AcceptSuccessor(cur realm) {
	if locked {
		panic("warren: refused while a room's code is running")
	}
	prev := cur.Previous()
	if offeredSuccessor == "" || !prev.IsCode() || prev.PkgPath() != offeredSuccessor {
		panic("warren: only the world SetSuccessor named can accept")
	}
	successor = offeredSuccessor
	offeredSuccessor = ""
	wd.event("Successor", "successor", successor)
}

// Handover gives the successor world a room's code, its describe func and
// handler (either may be nil), so that the room lives on there. This world
// is the only holder of them: a room's init runs once, and its realm can
// register only once. The room then sees the successor calling it, which
// kit.Check accepts (kit.WorldPrefix). Only the successor may call it.
func Handover(cur realm, room string) (DescribeFn, VerbFn) {
	if locked {
		panic("warren: refused while a room's code is running")
	}
	prev := cur.Previous()
	if successor == "" || !prev.IsCode() || prev.PkgPath() != successor {
		panic("warren: only the successor world can take a room's code")
	}
	r := mustFind(room)
	return r.describe, r.handle
}

// checkRealmPath refuses anything but a package path under prefix that is
// not this world. A path names code that will be trusted, so it is checked
// for shape here; a sub-realm ("#") or a run (gno.land/e/) is never under
// prefix, and neither are upper case, spaces or control bytes.
func checkRealmPath(path, prefix string) {
	ok := strings.HasPrefix(path, prefix) && len(path) > len(prefix) && len(path) <= 256 &&
		markdown.MatchCharsetN(path, digitLo|dashLo|dotLo|slashLo, lowerHi|underHi, digitLo|dashLo|dotLo|slashLo, lowerHi|underHi, 1, 256) &&
		!strings.Contains(path, "//") && path[len(path)-1] != '/'
	if !ok {
		panic("warren: " + quote(path) + " is not a realm path under " + prefix)
	}
	if path == self {
		panic("warren: that is this world")
	}
}

// Flag reports a room to whoever governs listing: the room's count
// goes up and the report joins the room's last FlagRing reports, which
// FlagsJSON shows the policy realm. A joined player may flag each room
// once, entered or not; a session key may flag. reason is cleaned and cut
// to MaxReason bytes, and may be empty.
//
// "Once" is per account, not per player: the room keeps the sorted
// addresses of everyone who has flagged it (some 60 bytes each, paid by
// the flagger), so neither Leave and a new Join nor the report leaving the
// ring lets one account flag again and push honest reports out. Their
// number is the room's count of flags.
func Flag(cur realm, room, reason string) {
	caller := wd.user(cur, false, false)
	if successor != "" {
		panic(movedTo + successor)
	}
	p := wd.mustPlayer(caller)
	r := mustFind(room)
	key := string(p.addr)
	i := wd.search(r.flaggers, key)
	if i < len(r.flaggers) && r.flaggers[i] == key {
		panic("warren: you have already flagged " + r.slug)
	}
	r.flaggers = insertS(r.flaggers, i, key)
	// The report goes into r's ring: heightKey(h), the length of the name
	// in one byte, the name, and the reason. Unlike the log, the ring is
	// not made at full size: most rooms are never flagged, and a ring of 32
	// empty slots would cost the first flagger some 1.5 KB. It grows by
	// append, which stores only what each growth adds. (This was a method
	// of room, which every transaction loaded with the type: world.gno's core.)
	e := wd.heightKey(runtime.ChainHeight()) + string([]byte{byte(len(p.name))}) + p.name + clean(reason, MaxReason)
	if len(r.flagLog) < FlagRing {
		r.flagLog = append(r.flagLog, e)
	} else {
		r.flagLog[(len(r.flaggers)-1)%FlagRing] = e
	}
	wd.event("Flag", "room", r.path, "name", p.name)
}

// DeclareResident marks the caller's player as a declared AI resident:
// what it says and emotes is labelled [AI], rooms see ctx.Agent,
// and looks show "name [AI]". kind is 2 to 16 of a-z ("llm", "bot");
// model and operator are at most MaxResident bytes, cleaned, and may be
// empty; sessionKey, the session key the agent signs with, may be empty.
//
// One way: a declaration can be updated but never withdrawn, so the label
// is something an agent's operator gives, not something it can take back.
// (Leave removes the whole player, label and all.) Master only: a session
// key is what an agent would hold, and the declaration is its operator's.
func DeclareResident(cur realm, sessionKey address, kind, model, operator string) {
	caller := wd.user(cur, true, false)
	if successor != "" {
		panic(movedTo + successor)
	}
	p := wd.mustPlayer(caller)
	if !markdown.MatchCharsetN(kind, 0, lowerHi, 0, lowerHi, 2, 16) {
		panic("warren: a resident kind is 2 to 16 of a-z, such as llm or bot")
	}
	if len(model) > MaxResident || len(operator) > MaxResident {
		panic("warren: model and operator are at most 48 bytes")
	}
	if sessionKey != "" && !validAddr(sessionKey) {
		panic("warren: " + quote(string(sessionKey)) + " is not a valid address")
	}
	model, operator = clean(model, MaxResident), clean(operator, MaxResident)
	h := runtime.ChainHeight()
	if p.resident != nil {
		// In place: a new struct would store a new object.
		p.resident.kind, p.resident.model, p.resident.operator, p.resident.session = kind, model, operator, sessionKey
	} else {
		p.resident = &resident{kind: kind, model: model, operator: operator, session: sessionKey, declared: h}
		// The presence label changes to "+name" now, not at the next
		// refresh.
		if r := p.at; r != nil {
			r.arrive(p, h)
		}
	}
	wd.event("Resident", "name", p.name, "kind", kind)
}

// Leave ends the caller's membership: their items are burned, they
// leave the room they stand in, their record is removed and their name is
// free for anyone to take. Master only.
//
// What stays: rooms the account owns (ownership belongs to the address,
// not the player, so it can still dig, transfer and claim tips), items it
// gave or dropped, and its name where it is history (room logs, first
// solvers, the journal). Storage: the record's bytes are freed in this
// transaction, so the chain refunds their deposit to the leaver, unless
// the network withholds ugnot refunds (bank restricted denoms), when it
// goes to the storage fee collector.
func Leave(cur realm) {
	p := wd.mustPlayer(wd.user(cur, true, false))
	if r := p.at; r != nil {
		r.depart(p)
	}
	counts.alive -= int64(len(p.inv))
	removePlayer(p)
	wd.event("Leave", "name", p.name)
}

// govern is the gate of the governance setters (§9.4: SetListed, SetPolicy,
// SetSpawn, SetSuccessor). Until a policy realm has accepted governance,
// the admin governs, by a direct wallet call with the main key; once one
// has, only that realm does, and the admin has no say left. The policy
// realm is code, so it gets the code gate: it may not act while a room's
// code runs, which stops a room from reaching governance through a policy
// that trusts it.
func govern(cur realm) {
	prev := cur.Previous()
	if policy == "" {
		if !prev.IsUserCall() || prev.Address() != admin {
			panic("warren: only the admin, from a wallet, can do this until a policy realm is set")
		}
		wd.user(cur, true, false) // clears a stale lock, refuses coins and session keys
		return
	}
	if locked {
		panic("warren: refused while a room's code is running")
	}
	if !prev.IsCode() || prev.PkgPath() != policy {
		panic("warren: only the policy realm " + policy + " can do this")
	}
}
