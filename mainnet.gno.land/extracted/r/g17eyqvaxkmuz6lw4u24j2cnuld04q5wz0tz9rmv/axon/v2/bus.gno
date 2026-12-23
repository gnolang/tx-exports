package axon

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	lib "gno.land/p/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v1"
)

// Delivery model — why there is an outbox:
//
// revive() is enabled only in the gno test VM in v1.8.0 (gnolang
// Machine.ReviveEnabled: "only in testing mode for now"). On a real
// chain, a cross-realm call that aborts rolls back the whole
// transaction, so inline fan-out delivery from Publish would let one
// poison subscriber abort every publish (and, via PerformUpkeep, the
// keeper execution that triggered it). The bus therefore splits
// transactions:
//
//   - Publish only appends the event to the topic's bounded outbox
//     and snapshots the pending deliveries. It never calls handlers,
//     so it cannot be poisoned.
//   - DeliverTo performs exactly one delivery in its own transaction.
//     Success is recorded on-chain. If the handler aborts, the
//     transaction fails atomically and nothing is recorded — the
//     relayer observes the failed transaction off-chain and finalizes
//     the failure with MarkDeliveryFailed.
//   - MarkDeliveryFailed records the failure in core state (never in
//     subscriber state), dead-letters the event, counts the failure
//     and quarantines at the subscriber's budget. It is an attested
//     call (optionally restricted by the v1 relayer allowlist). That
//     is the same trust class as keeper execution itself (bounded
//     harm: a wrongful mark costs one delivery and counts toward
//     quarantine, which the owner can reset); it can never move
//     funds.
//
// v1 changes vs v0: per-topic publisher ACLs (open or restricted
// topics), per-topic bounded outboxes (eviction is topic-local),
// fee-sponsored delivery (a funded subscription pays its relayer on
// successful delivery, under the same unified money invariant as
// keeper rewards), optional relayer allowlists on subscriptions, and
// the quarantined-delivery wart fix (no more failure counts past the
// budget).

type subscription struct {
	id          uint64
	topic       string
	owner       address
	handler     lib.EventHandler
	handlerPath string
	failures    int
	maxFailures int
	quarantined bool
	received    uint64
	delivering  bool // true while this sub's OnEvent is on the stack

	// v1: fee-sponsored delivery escrow.
	balance             int64 // funded ugnot held for delivery rewards
	deliveryRewardUgnot int64 // paid to the relayer per successful delivery (0 = self-hosted)

	allowRelayers []address // v1: optional attested-mark allowlist
}

type topicState struct {
	name       string
	creator    string // creator realm pkgpath ("" if created by a user)
	owner      address
	openPublish bool
	publishers map[string]bool // ACL keys: realm pkgpaths or user addresses
	subIDs     []uint64
	events     uint64
	eventIDs   []uint64 // this topic's retained event IDs, oldest first
}

// delivery status values
const (
	dlvPending   = 0
	dlvDelivered = 1
	dlvFailed    = 2
)

type eventState struct {
	ev     lib.Event
	status map[uint64]uint8 // subID -> delivery status
}

var (
	topics      = map[string]*topicState{}
	topicNames  []string
	subs        = map[uint64]*subscription{}
	nextSubID   uint64 = 1
	nextEventID uint64 = 1
	dlqBuf      []lib.DLQEntry

	outbox    = map[uint64]*eventState{}
	outboxIDs []uint64 // retained event IDs across topics, ascending
)

// CreateTopic registers a topic with an explicit owner and a publish
// mode (v1). openPublish=true keeps the v0 behavior (anyone may
// publish); openPublish=false restricts Publish to the topic owner
// and the ACL (AllowPublisher). A creating realm is automatically
// added to its own topic's ACL. Idempotent: returns "exists" when the
// topic is already there.
func CreateTopic(cur realm, name string, owner address, openPublish bool) string {
	noteSelf(cur)
	if !lib.ValidTopicName(name) {
		panic("axon: invalid topic name")
	}
	if _, ok := topics[name]; ok {
		return "exists"
	}
	if len(topicNames) >= lib.MaxTopics {
		panic("axon: topic registry full")
	}
	if string(owner) == "" {
		panic("axon: owner required")
	}
	creator := cur.Previous().PkgPath()
	t := &topicState{
		name: name, creator: creator, owner: owner,
		openPublish: openPublish, publishers: map[string]bool{},
	}
	if creator != "" {
		t.publishers[creator] = true
	}
	topics[name] = t
	topicNames = append(topicNames, name)
	chain.Emit("TopicCreated", "topic", name)
	return "created"
}

func mustTopic(name string) *topicState {
	t, ok := topics[name]
	if !ok {
		panic("axon: unknown topic " + name)
	}
	return t
}

// canManageTopic: the topic owner (by address) or the creating realm
// (by pkgpath) may manage the topic's ACL and publish mode.
func canManageTopic(cur realm, t *topicState) bool {
	if cur.Previous().Address() == t.owner {
		return true
	}
	return t.creator != "" && cur.Previous().PkgPath() == t.creator
}

// AllowPublisher adds a publisher (realm pkgpath or user address) to
// a topic's ACL (topic owner or creator realm only).
func AllowPublisher(cur realm, topicName string, publisher string) {
	t := mustTopic(topicName)
	if !canManageTopic(cur, t) {
		panic("axon: only the topic owner or creator realm")
	}
	if publisher == "" {
		panic("axon: publisher required")
	}
	if t.publishers[publisher] {
		return
	}
	if len(t.publishers) >= lib.MaxPublishersPerTopic {
		panic("axon: publisher ACL full")
	}
	t.publishers[publisher] = true
	chain.Emit("PublisherAllowed", "topic", topicName, "publisher", publisher)
}

// RevokePublisher removes a publisher from a topic's ACL (topic owner
// or creator realm only).
func RevokePublisher(cur realm, topicName string, publisher string) {
	t := mustTopic(topicName)
	if !canManageTopic(cur, t) {
		panic("axon: only the topic owner or creator realm")
	}
	delete(t.publishers, publisher)
	chain.Emit("PublisherRevoked", "topic", topicName, "publisher", publisher)
}

// SetTopicOpen flips a topic between open and restricted publishing
// (topic owner or creator realm only).
func SetTopicOpen(cur realm, topicName string, open bool) {
	t := mustTopic(topicName)
	if !canManageTopic(cur, t) {
		panic("axon: only the topic owner or creator realm")
	}
	t.openPublish = open
	chain.Emit("TopicModeSet", "topic", topicName, "open", strconv.FormatBool(open))
}

// Subscribe is called BY the handler realm (self-registration, same
// pattern as RegisterJob): the realm passes its own EventHandler
// object. The explicit owner address controls Unsubscribe/
// ResetCircuit and the subscription's funds from a wallet or CLI.
// Per-topic subscriptions are capped. deliveryRewardUgnot (v1) is
// the per-delivery relayer reward drawn from the subscription's
// funded balance; 0 keeps the self-hosted v0 behavior.
func Subscribe(cur realm, topicName string, owner address, handler lib.EventHandler, maxFailures int, deliveryRewardUgnot int64) uint64 {
	noteSelf(cur)
	t, ok := topics[topicName]
	if !ok {
		panic("axon: unknown topic " + topicName)
	}
	if len(t.subIDs) >= lib.MaxSubscribersPerTopic {
		panic("axon: topic subscriber cap reached")
	}
	if string(owner) == "" {
		panic("axon: owner required")
	}
	if handler == nil {
		panic("axon: nil event handler")
	}
	if deliveryRewardUgnot < 0 || deliveryRewardUgnot > lib.MaxRewardUgnot {
		panic("axon: delivery reward out of bounds")
	}
	src := cur.Previous().PkgPath()
	if src == "" {
		panic("axon: Subscribe must be called by the handler realm")
	}
	if maxFailures < 1 {
		maxFailures = 3
	}
	if maxFailures > 1000 {
		maxFailures = 1000
	}
	id := nextSubID
	nextSubID++
	subs[id] = &subscription{
		id: id, topic: topicName, owner: owner, handler: handler,
		handlerPath: src, maxFailures: maxFailures,
		deliveryRewardUgnot: deliveryRewardUgnot,
	}
	t.subIDs = append(t.subIDs, id)
	chain.Emit("Subscribed", "topic", topicName, "handler", src)
	return id
}

func mustSub(id uint64) *subscription {
	s, ok := subs[id]
	if !ok {
		panic("axon: unknown subscription")
	}
	return s
}

// canManage: the subscription owner (by address) or the handler realm
// itself (by pkgpath) may manage a subscription.
func canManage(cur realm, s *subscription) bool {
	return cur.Previous().Address() == s.owner || cur.Previous().PkgPath() == s.handlerPath
}

// --- v1: subscription funds (fee-sponsored delivery escrow) ---

// FundSub credits a subscription with the ugnot attached to a direct
// user call (same banker envelope as FundJob).
func FundSub(cur realm, subID uint64) int64 {
	noteSelf(cur)
	if !cur.Previous().IsUserCall() {
		panic("axon: funding requires a direct user call")
	}
	s := mustSub(subID)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("axon: no ugnot sent")
	}
	s.balance += sent
	chain.Emit("SubFunded", "sub", strconv.FormatUint(subID, 10), "amount", strconv.FormatInt(sent, 10))
	return s.balance
}

// WithdrawSub returns a subscription's whole remaining delivery
// balance to its owner. STRICTLY owner-only (address), and refused
// while a delivery is in flight: a handler whose owner is its own
// realm could otherwise call WithdrawSub from inside OnEvent, drain
// the escrow, and let DeliverTo pay the relayer out of other
// subscriptions' money (the delivery-side twin of the v0 WithdrawJob
// drain).
func WithdrawSub(cur realm, subID uint64) int64 {
	s := mustSub(subID)
	if cur.Previous().Address() != s.owner {
		panic("axon: only the subscription owner")
	}
	if s.delivering {
		panic("axon: subscription is delivering")
	}
	amt := s.balance
	if amt <= 0 {
		panic("axon: nothing to withdraw")
	}
	s.balance = 0
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), s.owner, chain.NewCoins(chain.NewCoin("ugnot", amt)))
	chain.Emit("SubWithdrawn", "sub", strconv.FormatUint(subID, 10), "amount", strconv.FormatInt(amt, 10))
	return amt
}

// SubBalance returns a subscription's remaining delivery balance.
func SubBalance(subID uint64) int64 { return mustSub(subID).balance }

// --- v1: optional relayer allowlist on subscriptions ---

// AddSubRelayer adds an address to the subscription's relayer
// allowlist (subscription owner only, by address).
func AddSubRelayer(cur realm, subID uint64, relayer address) {
	s := mustSub(subID)
	if cur.Previous().Address() != s.owner {
		panic("axon: only the subscription owner")
	}
	if string(relayer) == "" {
		panic("axon: relayer required")
	}
	if inAddrList(s.allowRelayers, relayer) {
		return
	}
	if len(s.allowRelayers) >= lib.MaxRelayers {
		panic("axon: relayer allowlist full")
	}
	s.allowRelayers = append(s.allowRelayers, relayer)
}

// RemoveSubRelayer removes an address from the subscription's
// allowlist (subscription owner only, by address).
func RemoveSubRelayer(cur realm, subID uint64, relayer address) {
	s := mustSub(subID)
	if cur.Previous().Address() != s.owner {
		panic("axon: only the subscription owner")
	}
	for i, x := range s.allowRelayers {
		if x == relayer {
			s.allowRelayers = append(s.allowRelayers[:i], s.allowRelayers[i+1:]...)
			return
		}
	}
}

// checkSubMarker enforces the allowlist for MarkDeliveryFailed: open
// while the list is empty; otherwise the subscription owner, the
// handler realm itself, or a listed relayer may mark. The owner and
// the handler realm always qualify, so a dead relayer set can never
// deadlock failure finalization.
func checkSubMarker(cur realm, s *subscription) {
	if len(s.allowRelayers) == 0 {
		return
	}
	if cur.Previous().Address() == s.owner || cur.Previous().PkgPath() == s.handlerPath {
		return
	}
	if inAddrList(s.allowRelayers, cur.Previous().Address()) {
		return
	}
	panic("axon: relayer not allowed")
}

// Unsubscribe removes a subscription (owner or handler realm).
// v1 guards: refused while a delivery is in flight, and refused
// while the subscription still holds a delivery balance — withdraw
// first, so funds can never be locked forever by deleting the only
// record that tracks them.
func Unsubscribe(cur realm, subID uint64) {
	s := mustSub(subID)
	if !canManage(cur, s) {
		panic("axon: only the subscription owner or handler realm")
	}
	if s.delivering {
		panic("axon: subscription is delivering")
	}
	if s.balance > 0 {
		panic("axon: withdraw sub balance first")
	}
	t := topics[s.topic]
	for i, id := range t.subIDs {
		if id == subID {
			t.subIDs = append(t.subIDs[:i], t.subIDs[i+1:]...)
			break
		}
	}
	delete(subs, subID)
	chain.Emit("Unsubscribed", "topic", s.topic, "sub", strconv.FormatUint(subID, 10))
}

// ResetCircuit clears a subscription's failure count and quarantine
// (owner or handler realm).
func ResetCircuit(cur realm, subID uint64) {
	s := mustSub(subID)
	if !canManage(cur, s) {
		panic("axon: only the subscription owner or handler realm")
	}
	s.failures = 0
	s.quarantined = false
	chain.Emit("CircuitReset", "topic", s.topic, "sub", strconv.FormatUint(subID, 10))
}

// Publish appends an event to the topic's outbox and snapshots one
// pending delivery per active subscriber. Source attribution is taken
// from the calling realm and cannot be forged by the publisher.
// Publish never calls handlers, so a broken subscriber cannot abort
// it. Returns the event ID for relayers.
//
// v1 access rule: on a restricted topic (openPublish=false) the
// publisher must be the topic owner (by address) or on the topic ACL
// (by realm pkgpath or user address); the topic's creating realm is
// on the ACL from creation.
func Publish(cur realm, topicName string, payload string) uint64 {
	t, ok := topics[topicName]
	if !ok {
		panic("axon: unknown topic " + topicName)
	}
	if len(payload) > lib.MaxPayloadLen {
		panic("axon: payload too large")
	}
	source := cur.Previous().PkgPath()
	if source == "" {
		// Direct user/CLI publish: attribute to the caller's address
		// (same fallback CreateTopic uses) so Source is never empty.
		source = string(cur.Previous().Address())
	}
	if !t.openPublish {
		if cur.Previous().Address() != t.owner && !t.publishers[source] {
			panic("axon: publisher not allowed")
		}
	}
	ev := lib.Event{
		ID:      nextEventID,
		Topic:   topicName,
		Source:  source,
		Payload: payload,
		Height:  runtime.ChainHeight(),
	}
	nextEventID++
	t.events++
	st := &eventState{ev: ev, status: map[uint64]uint8{}}
	for _, subID := range t.subIDs {
		if s := subs[subID]; s != nil && !s.quarantined {
			st.status[subID] = dlvPending
		}
	}
	outbox[ev.ID] = st
	outboxIDs = append(outboxIDs, ev.ID)
	// Per-topic bounded retention (v1): evicting this topic's oldest
	// events never touches another topic's outbox.
	t.eventIDs = append(t.eventIDs, ev.ID)
	for len(t.eventIDs) > lib.TopicOutboxCapacity {
		old := t.eventIDs[0]
		t.eventIDs = t.eventIDs[1:]
		delete(outbox, old)
		removeOutboxID(old)
	}
	chain.Emit("BusEvent", "topic", topicName, "source", ev.Source, "event", strconv.FormatUint(ev.ID, 10))
	return ev.ID
}

// removeOutboxID drops one event ID from the global ascending index.
func removeOutboxID(id uint64) {
	for i, x := range outboxIDs {
		if x == id {
			outboxIDs = append(outboxIDs[:i], outboxIDs[i+1:]...)
			return
		}
	}
}

// DeliverTo performs one pending delivery in its own transaction. On
// success the delivery is recorded and "delivered" returned. If the
// handler aborts, this transaction aborts with it (nothing recorded);
// the relayer then calls MarkDeliveryFailed. Soft states return
// strings so relayers can poll blindly.
//
// v1: when the subscription carries a delivery reward, the relayer
// (the transaction's caller) is paid from the subscription's funded
// balance — but only after OnEvent returns successfully, mirroring
// ExecuteJob's money-after-success rule, with the same defense in
// depth against the escrow being drained mid-delivery. A funded-out
// incentivized subscription reports "insufficient-balance" before the
// handler is ever called, so relayers never burn gas on deliveries
// that cannot pay them.
func DeliverTo(cur realm, eventID uint64, subID uint64) string {
	st, ok := outbox[eventID]
	if !ok {
		return "unknown-event"
	}
	status, ok := st.status[subID]
	if !ok {
		return "not-pending"
	}
	if status != dlvPending {
		return "already-resolved"
	}
	s := subs[subID]
	if s == nil {
		st.status[subID] = dlvFailed
		return "gone"
	}
	if s.quarantined {
		// v1 wart fix: resolve the stale delivery WITHOUT counting
		// another failure — in v0 this path ran failDelivery, so an
		// already-quarantined subscriber's counter could climb past
		// its budget (4/3) with duplicate DLQ entries.
		st.status[subID] = dlvFailed
		return "quarantined"
	}
	if s.delivering {
		// Reentrant DeliverTo from inside this subscription's own
		// OnEvent: refuse, or the handler would be invoked
		// recursively and `received` double-counted.
		return "delivering"
	}
	if s.deliveryRewardUgnot > 0 && s.balance < s.deliveryRewardUgnot {
		return "insufficient-balance"
	}
	relayer := cur.Previous().Address()
	// The status is written only after the handler returns, so an
	// aborting handler rolls the whole transaction back to pending.
	s.delivering = true
	s.handler.OnEvent(cross(cur), st.ev) // aborts propagate: tx fails
	s.delivering = false
	if st.status[subID] != dlvPending {
		// The delivery was resolved from inside OnEvent (e.g. the
		// handler dead-lettered itself via MarkDeliveryFailed).
		// Honor that outcome instead of overwriting it — and pay
		// no reward: the delivery did not complete as delivered.
		return "resolved-during-delivery"
	}
	if s.deliveryRewardUgnot > 0 {
		if s.balance < s.deliveryRewardUgnot {
			// Defense in depth: the handler (or something it
			// called) moved the escrow mid-delivery. Abort the
			// whole transaction rather than paying the relayer
			// out of other subscriptions' funds.
			panic("axon: sub balance drained during delivery")
		}
		s.balance -= s.deliveryRewardUgnot
		pending[relayer] += s.deliveryRewardUgnot
		totalPend += s.deliveryRewardUgnot
		chain.Emit("DeliveryRewarded", "topic", st.ev.Topic, "sub", strconv.FormatUint(subID, 10), "relayer", string(relayer), "amount", strconv.FormatInt(s.deliveryRewardUgnot, 10))
	}
	st.status[subID] = dlvDelivered
	s.received++
	chain.Emit("Delivered", "topic", st.ev.Topic, "event", strconv.FormatUint(eventID, 10), "sub", strconv.FormatUint(subID, 10))
	return "delivered"
}

// MarkDeliveryFailed finalizes a delivery whose DeliverTo transaction
// aborted (observed off-chain by the relayer). The failure is counted
// in core state, the event is dead-lettered, and the subscriber is
// quarantined when its failure budget is exhausted.
func MarkDeliveryFailed(cur realm, eventID uint64, subID uint64) string {
	st, ok := outbox[eventID]
	if !ok {
		return "unknown-event"
	}
	// Consume-once: only a still-pending delivery can be marked, and
	// marking resolves it — a second mark finds nothing to consume
	// and cannot double-count the failure. Pending is also the only
	// state a failed DeliverTo can leave behind on a real chain: the
	// aborted transaction rolls back in full.
	status, ok := st.status[subID]
	if !ok || status != dlvPending {
		return "not-pending"
	}
	s := subs[subID]
	if s == nil {
		st.status[subID] = dlvFailed
		return "gone"
	}
	checkSubMarker(cur, s)
	// A mark means the delivery attempt has ended, so it also
	// clears the delivering guard — the same finalization idiom as
	// ReportJobFailure clearing a job's executing flag. On a real
	// chain the flag can never be stuck (an aborted DeliverTo rolls
	// back in full); where aborts do not roll back (the test VM
	// under revive), this is what unsticks it. A handler that marks
	// its own delivery from inside OnEvent simply gets its wish:
	// DeliverTo's conditional completion honors the failed status
	// instead of overwriting it with delivered.
	s.delivering = false
	failDelivery(st, s)
	return "marked-failed"
}

// failDelivery records one failed delivery for a subscription.
func failDelivery(st *eventState, s *subscription) {
	st.status[s.id] = dlvFailed
	s.failures++
	dlqBuf = lib.PushDLQ(dlqBuf, lib.DLQEntry{
		EventID: st.ev.ID, SubID: s.id, Topic: st.ev.Topic,
		Source: st.ev.Source, Payload: st.ev.Payload, Height: st.ev.Height,
	})
	chain.Emit("DeliveryFailed", "topic", st.ev.Topic, "sub", strconv.FormatUint(s.id, 10))
	if s.failures >= s.maxFailures && !s.quarantined {
		s.quarantined = true
		chain.Emit("SubscriberQuarantined", "topic", st.ev.Topic, "sub", strconv.FormatUint(s.id, 10))
	}
}

// --- read-only bus views ---

// TopicInfo returns the read-only view of one topic.
func TopicInfo(name string) lib.TopicInfo {
	t, ok := topics[name]
	if !ok {
		panic("axon: unknown topic " + name)
	}
	active := 0
	for _, id := range t.subIDs {
		if s := subs[id]; s != nil && !s.quarantined {
			active++
		}
	}
	return lib.TopicInfo{
		Name: t.name, Creator: t.creator, Owner: string(t.owner),
		OpenPublish: t.openPublish, Subscribers: len(t.subIDs),
		Active: active, Events: t.events,
	}
}

// TopicCount returns the number of topics.
func TopicCount() int { return len(topicNames) }

// SubFailures returns a subscription's current failure count.
func SubFailures(subID uint64) int { return mustSub(subID).failures }

// SubQuarantined reports whether a subscription is quarantined.
func SubQuarantined(subID uint64) bool { return mustSub(subID).quarantined }

// SubReceived returns a subscription's successful delivery count.
func SubReceived(subID uint64) uint64 { return mustSub(subID).received }

// PendingDeliveries lists subscription IDs still awaiting delivery
// for an event (empty for unknown events).
func PendingDeliveries(eventID uint64) []uint64 {
	st, ok := outbox[eventID]
	if !ok {
		return nil
	}
	var out []uint64
	for subID, status := range st.status {
		if status == dlvPending {
			out = append(out, subID)
		}
	}
	return out
}

// LastEventID returns the most recently published event ID (0 if none).
func LastEventID() uint64 {
	if nextEventID == 1 {
		return 0
	}
	return nextEventID - 1
}

// DLQ returns the dead-letter ring buffer (oldest first).
func DLQ() []lib.DLQEntry { return dlqBuf }

// DLQLen returns the current dead-letter count (<= DLQCapacity).
func DLQLen() int { return len(dlqBuf) }
