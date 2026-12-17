package hearthstead

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// Game sessions let a player approve one wallet transaction and then play
// without a wallet popup for every action. The player authorizes a temporary
// key (kept by the game client) to act for their villager for a few hours.
// A session can do everything in the game except move value out: it cannot
// Transfer HEARTH, Give resources, or create other sessions.

const (
	MaxSessionHours = 3 * 24
	WalkTilesPerSec = 6   // how fast Walk lets a villager move
	MaxWalk         = 128 // tiles per Walk call
)

type Session struct {
	Owner   address
	Expires time.Time
	Agent   bool // an AI agent plays with this key
}

var (
	sessions  = map[address]*Session{} // session key -> grant
	sessionOf = map[address]address{}  // owner -> their current session key
)

// realCaller is the account that signed the call.
func realCaller() address { return unsafe.PreviousRealm().Address() }

// caller is the villager an action is for: the signer, or the owner of the
// signer's live session.
func caller() address {
	notPaused()
	a := realCaller()
	if s, ok := sessions[a]; ok && time.Now().Before(s.Expires) {
		return s.Owner
	}
	return a
}

// releaseKey frees an address that someone else named as their game key. Keys
// are granted without the key's consent, so when that address signs a call of
// its own (joining, paying GNOT) it proves it is a person and takes itself back.
func releaseKey(a address) {
	s, ok := sessions[a]
	if !ok {
		return
	}
	if sessionOf[s.Owner] == a {
		delete(sessionOf, s.Owner)
	}
	delete(sessions, a)
	chain.Emit("RevokeSession", "owner", s.Owner.String())
}

// payer is the wallet paying GNOT into the realm. Value is always credited to
// the signer's own villager, never to a session owner.
func payer() address {
	notPaused()
	a := realCaller()
	releaseKey(a)
	return a
}

// ownerOnly returns the signer and refuses calls made through a session.
func ownerOnly() address {
	notPaused()
	a := realCaller()
	if s, ok := sessions[a]; ok && time.Now().Before(s.Expires) {
		panic("this needs your own wallet, not a game session")
	}
	return a
}

// AuthorizeSession lets `session` act for your villager for `hours` hours.
// Authorizing a new key replaces the old one.
func AuthorizeSession(cur realm, session address, hours int) {
	grant(ownerOnly(), session, hours, false)
}

// AuthorizeAgent hands your villager to an AI agent: `agent` is the agent's
// own key and plays for you for `hours` hours, exactly like a game session
// (it cannot move value out). Your villager is marked 🤖 on the leaderboard
// from then on, so humans and agents compete in the open. Starting a normal
// game session, or RevokeSession, takes the controls back.
func AuthorizeAgent(cur realm, agent address, hours int) {
	owner := ownerOnly()
	grant(owner, agent, hours, true)
	villagers[owner].Agent = true
}

// DeclareAgent marks your villager as played by an AI, for agents that hold
// their own wallet and Join directly. It cannot be undone.
func DeclareAgent(cur realm) {
	owner := ownerOnly()
	mustVillager(owner).Agent = true
	chain.Emit("DeclareAgent", "owner", owner.String())
}

// AgentPlaying reports whether an AI agent holds a live session for owner.
func AgentPlaying(owner address) bool {
	k, ok := sessionOf[owner]
	if !ok {
		return false
	}
	s := sessions[k]
	return s != nil && s.Owner == owner && s.Agent && time.Now().Before(s.Expires)
}

func grant(owner, session address, hours int, agent bool) {
	mustVillager(owner)
	now := time.Now()
	if hours < 1 || hours > MaxSessionHours {
		panic("hours must be between 1 and " + strconv.Itoa(MaxSessionHours))
	}
	if !session.IsValid() || session == owner {
		panic("invalid session address")
	}
	if _, isVillager := villagers[session]; isVillager {
		panic("that address is a villager itself")
	}
	if s, ok := sessions[session]; ok && s.Owner != owner {
		if now.Before(s.Expires) {
			panic("that key already plays for someone else")
		}
		// An expired key changes hands: its old owner no longer points at it.
		if sessionOf[s.Owner] == session {
			delete(sessionOf, s.Owner)
		}
	}
	if old, ok := sessionOf[owner]; ok {
		if s := sessions[old]; s != nil && s.Owner == owner {
			delete(sessions, old)
		}
	}
	sessions[session] = &Session{Owner: owner, Expires: now.Add(time.Duration(hours) * time.Hour), Agent: agent}
	sessionOf[owner] = session
	ev := "AuthorizeSession"
	if agent {
		ev = "AuthorizeAgent"
	}
	chain.Emit(ev, "owner", owner.String(), "session", session.String(), "hours", strconv.Itoa(hours))
}

// RevokeSession ends your current session; the owner or the session itself may call it.
func RevokeSession(cur realm) {
	a := realCaller()
	owner := a
	if s, ok := sessions[a]; ok {
		owner = s.Owner
	}
	k, ok := sessionOf[owner]
	if !ok {
		panic("no session to revoke")
	}
	if s := sessions[k]; s != nil && s.Owner == owner {
		delete(sessions, k)
	}
	delete(sessionOf, owner)
	chain.Emit("RevokeSession", "owner", owner.String())
}

// SessionOf returns an owner's session key and when it expires (zero if none).
func SessionOf(owner address) (address, time.Time) {
	k, ok := sessionOf[owner]
	if !ok {
		return "", time.Time{}
	}
	s := sessions[k]
	if s == nil || s.Owner != owner {
		return "", time.Time{}
	}
	return k, s.Expires
}

// Walk moves your villager straight to (x, y) as fast as a person can walk:
// at most WalkTilesPerSec tiles for every second since the last move (plus a
// little slack), so the game client can let players roam freely and only
// tell the chain where they stand when they act.
func Walk(cur realm, x, y int) {
	v := mustVillager(caller())
	now := time.Now()
	if v.Job != noJob {
		panic("you are at work; collect first")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if !inWorld(x, y) {
		panic("that is outside the world")
	}
	t := terrainAt(x, y)
	b := buildingAt(x, y)
	if worldSolidAt(x, y) {
		panic("a block stands in the way")
	}
	if !walkable(t) && !(b != nil && b.Kind == Bridge) && !worldBridgeAt(x, y) {
		panic("you cannot stand on " + terrainNames[t])
	}
	d := dist(v.X, v.Y, x, y)
	if d == 0 {
		return
	}
	budget := walkBudget(v, now)
	if d > budget {
		panic("too far to walk so quickly: " + strconv.Itoa(d) + " tiles, at most " + strconv.Itoa(budget) + " now")
	}
	oldC, newC := chunkOf(v.X, v.Y), chunkOf(x, y)
	v.FromX, v.FromY = x, y
	v.X, v.Y = x, y
	v.LastMove = now
	if oldC != newC {
		removeVillagerFromChunk(v.Addr, oldC)
		addVillagerToChunk(v.Addr, newC)
	}
}

// walkBudget is how many tiles a villager may have walked since their last move.
func walkBudget(v *Villager, now time.Time) int {
	budget := 2 + int(now.Sub(v.LastMove)/time.Second)*WalkTilesPerSec
	if budget > MaxWalk {
		budget = MaxWalk
	}
	return budget
}
