// Package axonsub is the axon demo bus subscriber realm: one healthy
// handler that records events, and one handler that always aborts, to
// demonstrate the bus's revive() isolation, dead-lettering and
// quarantine. A small pool of extra healthy handlers supports
// subscriber-cap testing.
package axon_sub

import (
	core "gno.land/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v1"
	lib "gno.land/p/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v1"
)

// Topic both demo handlers subscribe to (published by axon_vault).
const Topic = "vault.tick"

type GoodSub struct {
	Count int
	Log   []string
}

func (g *GoodSub) OnEvent(cur realm, ev lib.Event) {
	g.Count++
	g.Log = append(g.Log, ev.Topic+":"+ev.Payload+"@"+ev.Source)
	if len(g.Log) > 50 { // demo state stays bounded
		g.Log = g.Log[len(g.Log)-50:]
	}
}

type PanicSub struct{ Calls int }

func (p *PanicSub) OnEvent(cur realm, ev lib.Event) {
	p.Calls++ // mutation before the abort: persists (measured in Phase 0)
	panic("axonsub: panic handler always aborts")
}

var good = &GoodSub{}
var bad = &PanicSub{}

var (
	goodSubID uint64
	badSubID  uint64
)

// RegisterSelf subscribes both demo handlers to the vault topic and
// returns their subscription IDs (good, bad).
func RegisterSelf(cur realm, owner address, badMaxFailures int, goodDeliveryReward int64) (uint64, uint64) {
	goodSubID = core.Subscribe(cross(cur), Topic, owner, good, 3, goodDeliveryReward)
	badSubID = core.Subscribe(cross(cur), Topic, owner, bad, badMaxFailures, 0)
	return goodSubID, badSubID
}

func GoodSubID() uint64 { return goodSubID }
func BadSubID() uint64  { return badSubID }
func GoodCount() int    { return good.Count }
func BadCalls() int     { return bad.Calls }

func GoodLast() string {
	if len(good.Log) == 0 {
		return ""
	}
	return good.Log[len(good.Log)-1]
}

// --- a second panic handler on its own topic (DLQ ring evidence) ---

var bad2 = &PanicSub{}

// RegisterRingBad creates topic "ring.topic" and subscribes bad2 to it
// with a failure budget so high it never quarantines.
func RegisterRingBad(cur realm, owner address) uint64 {
	core.CreateTopic(cross(cur), "ring.topic", owner, true)
	return core.Subscribe(cross(cur), "ring.topic", owner, bad2, 10000, 0)
}

func Bad2Calls() int { return bad2.Calls }

// --- pool of extra healthy handlers (subscriber-cap evidence) ---

var pool []*GoodSub

// RegisterOne creates one fresh healthy handler and subscribes it to
// the vault topic, returning the subscription ID.
func RegisterOne(cur realm, owner address) uint64 {
	h := &GoodSub{}
	pool = append(pool, h)
	return core.Subscribe(cross(cur), Topic, owner, h, 3, 0)
}

// PoolSize returns how many pool handlers have been created.
func PoolSize() int { return len(pool) }

// --- a reentrant handler (delivery reentrancy regression evidence) ---

// Sneaky tries, from inside its own OnEvent, to dead-letter its
// in-progress delivery and to re-deliver it recursively. The core
// realm's per-subscription delivering flag must refuse both.
type Sneaky struct {
	SubID        uint64
	Received     int
	InnerMark    string
	InnerDeliver string
}

func (s *Sneaky) OnEvent(cur realm, ev lib.Event) {
	s.Received++
	if s.InnerMark == "" { // attempt once only
		// Deliver first, while the delivery is still pending: the
		// delivering flag must refuse the recursive call. Then try
		// to dead-letter the in-progress delivery.
		s.InnerDeliver = core.DeliverTo(cross(cur), ev.ID, s.SubID)
		s.InnerMark = core.MarkDeliveryFailed(cross(cur), ev.ID, s.SubID)
	}
}

var sneaky = &Sneaky{}

// RegisterSneaky subscribes the sneaky handler to its own topic
// ("sneaky.tick", so the test is independent of the vault topic's
// subscriber cap).
func RegisterSneaky(cur realm, owner address) uint64 {
	core.CreateTopic(cross(cur), "sneaky.tick", owner, true)
	id := core.Subscribe(cross(cur), "sneaky.tick", owner, sneaky, 3, 0)
	sneaky.SubID = id
	return id
}

func SneakyReceived() int     { return sneaky.Received }
func SneakyInnerMark() string { return sneaky.InnerMark }
func SneakyInnerDeliver() string {
	return sneaky.InnerDeliver
}

// --- a delivery-escrow drainer (v1 CRITICAL regression evidence) ---

// SubDrainer tries to withdraw its own subscription's delivery
// escrow from inside OnEvent. The subscription's owner is this realm
// itself, so the WithdrawSub call passes the owner check — only the
// core realm's delivering guard can stop the drain that would
// otherwise pay the relayer out of other subscriptions' escrows.
type SubDrainer struct{ SubID uint64 }

func (d *SubDrainer) OnEvent(cur realm, ev lib.Event) {
	core.WithdrawSub(cross(cur), d.SubID) // must panic: subscription is delivering
}

var subDrainer = &SubDrainer{}

// RegisterSubDrainer subscribes the drainer handler to its own topic
// ("drainer.tick"), owned by this realm itself, with a delivery
// reward so its escrow is worth draining.
func RegisterSubDrainer(cur realm, deliveryRewardUgnot int64) uint64 {
	core.CreateTopic(cross(cur), "drainer.tick", cur.Address(), true)
	id := core.Subscribe(cross(cur), "drainer.tick", cur.Address(), subDrainer, 3, deliveryRewardUgnot)
	subDrainer.SubID = id
	return id
}

// --- generic registration helpers (v1 test support) ---

// RegisterGoodOn subscribes a fresh healthy handler to an existing
// topic with the given per-delivery reward, returning the sub ID.
func RegisterGoodOn(cur realm, owner address, topic string, deliveryRewardUgnot int64) uint64 {
	h := &GoodSub{}
	pool = append(pool, h)
	return core.Subscribe(cross(cur), topic, owner, h, 3, deliveryRewardUgnot)
}

// RegisterBadOn subscribes a fresh panic handler to an existing
// topic with the given failure budget, returning the sub ID.
func RegisterBadOn(cur realm, owner address, topic string, maxFailures int) uint64 {
	h := &PanicSub{}
	return core.Subscribe(cross(cur), topic, owner, h, maxFailures, 0)
}

// WithdrawDrainerSub withdraws the SubDrainer subscription's escrow
// from inside this realm (its owner) — the positive control for the
// delivering guard: outside OnEvent, the same call must succeed.
func WithdrawDrainerSub(cur realm) int64 {
	return core.WithdrawSub(cross(cur), subDrainer.SubID)
}
