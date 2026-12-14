package blindhat

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"time"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/bhcrypto/v1"
)

// The realm checks only what is cheap when the hat changes: the key proof at
// Join, the ownership proof at Leave, the card count and the lock sum. Locks,
// unlocks and mixes are left to checkers, and a bad one is caught by Flag.

// Join puts the caller's card in the hat. hat is the new hat; proof is the
// Join proof (keys, key proof, one lock per card, mix proof). saltHash is
// SHA-256 of a fresh 32-byte salt, revealed at Open.
func Join(cur realm, id uint64, name, wish string, saltHash, hat, proof []byte) {
	r := mustRound(id)
	defer r.save()
	r.mustChangeHat()
	who := cur.Previous().Address()
	checkText(name, maxName, "name", false)
	checkText(wish, maxWish, "wish", true)
	if len(saltHash) != hashBytes {
		panic("The salt hash must be 32 bytes.")
	}
	m := r.member(who)
	switch {
	case m == nil:
		if _, ok := r.invited[who.String()]; !ok {
			panic("This wallet is not invited to this round.")
		}
		if time.Now().Unix() > r.RegisterBy {
			panic("Registration has closed.")
		}
	case m.Out != "":
		panic("This wallet is no longer in this round.")
	case m.joinPos >= 0:
		panic("Your card is already in the hat.")
	}

	prevN, _ := bhcrypto.HatSize(r.hat)
	n, ok := bhcrypto.HatSize(hat)
	if !ok || n != prevN+1 {
		panic("The new hat must have one card more than the current one.")
	}
	p, ok := bhcrypto.DecodeJoin(proof)
	if !ok || p.Locks() != prevN {
		panic("The registration proof is malformed.")
	}
	if !bhcrypto.VerifyKeys(r.ctx(cur, who), p.X, p.Y, r.base(), p.Tag, p.KeyProof) {
		panic("The key proof does not hold.")
	}
	if bhcrypto.Add(lockSum(r.hat), p.Y) != lockSum(hat) {
		panic("The new hat's lock sum must add your key.")
	}

	if m == nil {
		m = &member{Addr: who, joinPos: -1, mixPos: -1, Card: -1}
		r.add(m)
	}
	m.Name, m.Wish = name, wish
	m.X, m.Y = string(p.X[:]), string(p.Y[:])
	m.SaltHash = string(saltHash)
	r.record(cur, kindJoin, who, hat, proof)
	m.joinPos = r.liveLen() - 1
	m.mixPos = -1
}

// Leave takes the caller's card out and lifts their lock from every card.
// proof is the Leave proof (own card, one unlock per card).
func Leave(cur realm, id uint64, hat, proof []byte) {
	r := mustRound(id)
	defer r.save()
	r.mustChangeHat()
	who := cur.Previous().Address()
	m := r.member(who)
	if m == nil || m.Out != "" || m.joinPos < 0 {
		panic("Your card is not in the hat.")
	}
	prevN, _ := bhcrypto.HatSize(r.hat)
	n, ok := bhcrypto.HatSize(hat)
	if !ok || n != prevN-1 {
		panic("The new hat must have one card fewer than the current one.")
	}
	p, ok := bhcrypto.DecodeLeave(proof)
	if !ok || p.Unlocks() != prevN || p.Index >= prevN {
		panic("The leave proof is malformed.")
	}
	card := mustCard(r.hat, p.Index)
	if !bhcrypto.VerifyOwnCardAt(r.ctx(cur, who), point(m.X), r.base(), card.Tag, p.Own) {
		panic("The proof does not show which card is yours.")
	}
	if bhcrypto.Add(lockSum(r.hat), bhcrypto.Neg(point(m.Y))) != lockSum(hat) {
		panic("The new hat's lock sum must drop your key.")
	}
	// No flag looks at the base, so a leave must keep it as it is.
	if string(hat[1:65]) != string(r.hat[1:65]) {
		panic("A leave keeps the hat's base.")
	}
	r.record(cur, kindLeave, who, hat, proof)
	m.Out = outLeft
}

// Mix mixes the hat once more after a redraw, for a member whose card stayed
// in. proof is version | mix proof. saltHash replaces the member's salt hash.
func Mix(cur realm, id uint64, saltHash, hat, proof []byte) {
	r := mustRound(id)
	defer r.save()
	r.mustChangeHat()
	who := cur.Previous().Address()
	m := r.member(who)
	if m == nil || m.Out != "" || !r.owesMix(m) {
		panic("You do not owe a mix.")
	}
	if len(saltHash) != hashBytes {
		panic("The salt hash must be 32 bytes.")
	}
	prevN, _ := bhcrypto.HatSize(r.hat)
	n, ok := bhcrypto.HatSize(hat)
	if !ok || n != prevN {
		panic("A mix keeps the number of cards.")
	}
	if _, ok := bhcrypto.DecodeMixCall(proof, n); !ok {
		panic("The mix proof is malformed.")
	}
	if string(hat[65:129]) != string(r.hat[65:129]) {
		panic("A mix keeps the lock sum.")
	}
	m.SaltHash = string(saltHash)
	r.record(cur, kindMix, who, hat, proof)
	m.mixPos = r.liveLen() - 1
}

// Remove takes someone out before Start. Someone with no card in the hat is
// barred at once. Someone with a card is asked to Leave; if they will not,
// the host winds back with WindBack.
func Remove(cur realm, id uint64, who address) {
	r := mustRound(id)
	defer r.save()
	r.mustHost(cur)
	r.mustLive()
	r.mustNotStarted()
	m := r.member(who)
	switch {
	case m != nil && m.Out != "":
		panic("They are already out of this round.")
	case m != nil && m.joinPos >= 0:
		m.Asked = true
	case m != nil:
		m.Out = outRemoved
	default:
		_, invited := r.invited[who.String()]
		q := r.request(who)
		if !invited && q == nil {
			panic("That wallet is not in this round.")
		}
		delete(r.invited, who.String())
		if q != nil && q.Status == "pending" {
			q.Status = "declined"
			r.setRequest(q)
		}
		r.add(&member{Addr: who, joinPos: -1, mixPos: -1, Card: -1, Out: outRemoved})
	}
	chain.Emit("Remove", "id", idStr(id), "who", who.String())
}

// WindBack removes a registered member who will not leave: the hat goes back
// to just before their registration, and everyone who registered after them
// joins again.
func WindBack(cur realm, id uint64, who address) {
	r := mustRound(id)
	defer r.save()
	r.mustHost(cur)
	r.mustLive()
	r.mustNotStarted()
	m := r.member(who)
	if m == nil || m.Out != "" || m.joinPos < 0 {
		panic("Their card is not in the hat.")
	}
	m.Out = outRemoved
	r.rewind(cur, m.joinPos, false, nil)
	chain.Emit("WindBack", "id", idStr(id), "who", who.String())
}

// Restore supplies the hat a wind-back waits for. Anyone may send it, normally
// the app, taking the bytes from the transaction that made that hat.
func Restore(cur realm, id uint64, hat []byte) {
	r := mustRound(id)
	r.mustLive()
	if !r.waiting {
		panic("No wind-back is waiting.")
	}
	if !validHat(hat) || string(hashOf(r.ref(cur), hat)) != r.want {
		panic("That is not the hat the wind-back needs.")
	}
	r.hat, r.hatHash, r.waiting, r.want = hat, r.want, false, ""
	r.lastChange = time.Now().Unix()
	chain.Emit("Restore", "id", idStr(id))
}

// Start fixes the cards. Everyone must be in the hat, the hat unchanged for
// the checking window, and "draw by" at least a day away.
func Start(cur realm, id uint64) {
	r := mustRound(id)
	r.mustHost(cur)
	r.mustChangeHat()
	act := r.active()
	if len(act) < minMembers {
		panic("A round needs at least four members.")
	}
	for _, m := range act {
		if !r.done(m) {
			panic(m.Name + " still has to register again.")
		}
	}
	if n, _ := bhcrypto.HatSize(r.hat); n != len(act) {
		panic("The hat does not hold one card per member.")
	}
	now := time.Now().Unix()
	if now-r.lastChange < checkWindow {
		panic("The hat changed less than 30 minutes ago. Wait for the checks.")
	}
	if r.DrawBy-now < drawLead {
		panic("Draw by must be at least a day after Start.")
	}
	r.StartedAt = now
	chain.Emit("Start", "id", idStr(id))
}

// Redraw follows a missed "draw by": whoever did not open is removed, the hat
// winds back to before the earliest of them, and everyone left signs once
// more before the next Start.
func Redraw(cur realm, id uint64, drawBy int64) {
	r := mustRound(id)
	defer r.save()
	r.mustHost(cur)
	r.mustLive()
	now := time.Now().Unix()
	if r.StartedAt == 0 || r.RoundSeed != "" {
		panic("Only a started round that is missing opens can be redrawn.")
	}
	if now <= r.DrawBy {
		panic("Draw by has not passed yet.")
	}
	if drawBy <= now || drawBy > r.ExchangeAt {
		panic("The new draw by must be in the future and not after exchange day.")
	}
	p := r.liveLen()
	for _, m := range r.active() {
		if !m.Opened {
			m.Out = outAbsent
			if m.joinPos < p {
				p = m.joinPos
			}
		}
	}
	r.DrawBy = drawBy
	r.rewind(cur, p, true, nil)
	chain.Emit("Redraw", "id", idStr(id))
}

// rewind keeps the first p live changes. Later registrants owe a rejoin. In a
// redraw everyone else owes a mix, and the opens are cleared. evidence may be
// the hat to go back to; otherwise Restore must supply it.
func (r *round) rewind(cur realm, p int, redraw bool, evidence []byte) {
	p = r.settle(p)
	members := r.all()
	for _, m := range members {
		if m.joinPos >= p {
			m.joinPos = -1
		}
		if m.mixPos >= p {
			m.mixPos = -1
		}
	}
	r.live = r.live[:4*p]
	if redraw {
		r.redraws++
		r.mixFrom = p
		r.StartedAt = 0
		r.opened = 0
		r.RoundSeed = ""
		for _, m := range members {
			m.Opened, m.Pieces, m.Salt, m.OpenedAt = false, "", "", 0
		}
	} else if r.mixFrom > p {
		r.mixFrom = p
	}
	// Any proof built on the hat being dropped is now bound to a stale step.
	r.step++
	r.lastChange = time.Now().Unix()
	ref := r.ref(cur)
	switch {
	case p == 0:
		r.hat = emptyHat()
		r.hatHash = string(hashOf(ref, r.hat))
		r.waiting, r.want = false, ""
	case evidence != nil && validHat(evidence) && string(hashOf(ref, evidence)) == r.liveAt(p-1).After:
		r.hat, r.hatHash = evidence, r.liveAt(p-1).After
		r.waiting, r.want = false, ""
	default:
		r.waiting, r.want = true, r.liveAt(p-1).After
	}
}

// settle moves p back to before the registration of anyone whose leave it
// would undo, because their card would come back.
func (r *round) settle(p int) int {
	for {
		moved := false
		for i := p; i < r.liveLen(); i++ {
			c := r.liveAt(i)
			if c.Kind != kindLeave {
				continue
			}
			if m := r.member(c.Who); m.joinPos >= 0 && m.joinPos < p {
				p = m.joinPos
				moved = true
			}
		}
		if !moved {
			return p
		}
	}
}

func (r *round) record(cur realm, kind string, who address, hat, proof []byte) {
	now := time.Now().Unix()
	ph := sha256.Sum256(proof)
	c := change{
		Step:    r.step,
		Redraws: r.redraws,
		Kind:    kind,
		Who:     who,
		Before:  r.hatHash,
		After:   string(hashOf(r.ref(cur), hat)),
		Proof:   string(ph[:]),
		Height:  runtime.ChainHeight(),
		Time:    now,
	}
	r.live = appendU32(r.live, len(r.history))
	r.history = append(r.history, c.pack())
	r.hat, r.hatHash = hat, c.After
	r.step++
	r.lastChange = now
	chain.Emit(kind, "id", idStr(r.ID), "who", who.String(), "step", idStr(uint64(c.Step)))
}

// done says whether a member has signed since the last redraw (or at all).
func (r *round) done(m *member) bool {
	return m.joinPos >= 0 && (m.joinPos >= r.mixFrom || m.mixPos >= r.mixFrom)
}

func (r *round) owesMix(m *member) bool {
	return m.joinPos >= 0 && m.joinPos < r.mixFrom && m.mixPos < r.mixFrom
}

func (r *round) mustNotStarted() {
	if r.StartedAt != 0 {
		panic("The round has started.")
	}
}

// mustChangeHat holds for every change before Start.
func (r *round) mustChangeHat() {
	r.mustLive()
	r.mustNotStarted()
	if r.waiting {
		panic("The hat is waiting for a wind-back to be restored.")
	}
}

func (r *round) base() bhcrypto.Point {
	b, ok := bhcrypto.HatBase(r.hat)
	if !ok {
		panic("The hat's base is malformed. Flag the change that made it.")
	}
	return b
}

func lockSum(hat []byte) bhcrypto.Point {
	y, ok := bhcrypto.HatLockSum(hat)
	if !ok {
		panic("A hat's lock sum is malformed.")
	}
	return y
}

func mustCard(hat []byte, k int) bhcrypto.Card {
	c, ok := bhcrypto.HatCard(hat, k)
	if !ok {
		panic("A card in the hat is malformed. Flag the change that made it.")
	}
	return c
}

func point(s string) bhcrypto.Point {
	var p bhcrypto.Point
	copy(p[:], s)
	return p
}

// emptyHat is version | G | identity | 0 cards.
func emptyHat() []byte {
	g := bhcrypto.Generator()
	b := make([]byte, 1+64+64+4)
	b[0] = bhcrypto.FormatVersion
	copy(b[1:], g[:])
	return b
}

func hashOf(ref bhcrypto.RoundRef, hat []byte) []byte {
	h := bhcrypto.HatHashBytes(ref, hat)
	return h[:]
}

func validHat(hat []byte) bool {
	_, ok := bhcrypto.HatSize(hat)
	return ok
}
