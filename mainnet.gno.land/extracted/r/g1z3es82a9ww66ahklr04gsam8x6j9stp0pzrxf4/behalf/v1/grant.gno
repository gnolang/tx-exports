package behalf

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/policy/v1"
	"gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v1"
)

// Grant is an owner's signed spending permission for an agent. Root grants
// hold the deposit; children draw from their root's vault.
type Grant struct {
	ID       uint64
	Owner    address
	Agent    address
	KeyType  string // session | account
	Approver address
	Parent   uint64 // 0 for a root grant
	Root     uint64 // own ID for a root grant
	// policy.Rules and policy.Counters, flattened: each nested struct is one
	// more stored object, and each field adds to the Grant's. Rules() and
	// Counters() rebuild them.
	RulesBin                        string // setRules
	Spent, PeriodSpent, PeriodStart int64
	PeriodCount                     int
	Deposit                         int64  // root only: deposited minus withdrawn
	Paid                            int64  // root only: captured total
	Held                            int64  // root only: sum of open holds; Paid+Held <= Deposit
	ChargeSeq                       uint64 // root only: last generated charge-<n> payment id
	GCCursor                        int    // root only: hold bucket gcSettled scans next
	GCSeen                          int    // root only: holds of that bucket gcSettled examined
	// Hold buckets (holdBuckets), root only, each from its first hold:
	// paymentID -> encodeHold. Fields, not an array: an array is one more
	// stored object.
	H0, H1, H2, H3 map[string]string
	Pre            map[string]string // root only: paymentID -> encodePre
	OpenHolds      int               // held holds authorized by this grant
	PendingKeys    []string          // payKeys of this grant's pending approval requests, oldest first; len <= maxPending
	Revoked        bool
	// Newest recentSize encoded LogEntries, newest first, each after its
	// 2-byte length; one string, as an array is one more stored object.
	Recent      string
	RecentN     uint64 // entries ever appended
	Children    []uint64
	CreatedAt   int64
	AP2Mandate  string // sha256 of the open AP2 mandate, lowercase hex; "" if unbound
	AP2Verifier string // ed25519 pubkey of the attestation verifier, lowercase hex
	AP2Live     string // hold key of this grant's last AP2 hold
}

const (
	maxChildren = 16
	maxDepth    = 4 // root is depth 0; a grant at maxDepth cannot delegate
)

// Rules decodes RulesBin: the 9 rule ints as 8 bytes each (expires relies on
// the offsets), then period, payees and charge payees, each string and each
// list's count after 2 bytes.
func (g *Grant) Rules() policy.Rules {
	n := g.RulesBin
	r := policy.Rules{
		Budget: at8(n, 0), PeriodBudget: at8(n, 8), Min: at8(n, 16), Max: at8(n, 24), ApproveAbove: at8(n, 32),
		SubMax: at8(n, 40), Recurrence: int(at8(n, 48)), NotBefore: at8(n, 56), Expires: at8(n, 64),
	}
	i := 72
	u16 := func() int {
		i += 2
		return int(n[i-2])<<8 | int(n[i-1])
	}
	str := func() string {
		l := u16()
		i += l
		return n[i-l : i]
	}
	list := func() []string {
		c := u16()
		if c == 0 {
			return nil
		}
		out := make([]string, c)
		for k := range out {
			out[k] = str()
		}
		return out
	}
	r.Period = str()
	r.Payees = list()
	r.Charge = list()
	return r
}

// expires is Rules().Expires without decoding the rest.
func (g *Grant) expires() int64 { return at8(g.RulesBin, 64) }

func (g *Grant) setRules(r policy.Rules) {
	s := be8(r.Budget) + be8(r.PeriodBudget) + be8(r.Min) + be8(r.Max) + be8(r.ApproveAbove) +
		be8(r.SubMax) + be8(int64(r.Recurrence)) + be8(r.NotBefore) + be8(r.Expires) + be2(len(r.Period)) + r.Period
	for _, l := range [][]string{r.Payees, r.Charge} {
		s += be2(len(l))
		for _, p := range l {
			s += be2(len(p)) + p
		}
	}
	g.RulesBin = s
}

func (g *Grant) Counters() policy.Counters {
	return policy.Counters{Spent: g.Spent, PeriodSpent: g.PeriodSpent, PeriodCount: g.PeriodCount, PeriodStart: g.PeriodStart}
}

func (g *Grant) setCounters(c policy.Counters) {
	g.Spent, g.PeriodSpent, g.PeriodCount, g.PeriodStart = c.Spent, c.PeriodSpent, c.PeriodCount, c.PeriodStart
}

// effectivelyRevoked reports whether g or any ancestor is revoked. Revocation
// marks only the target grant; descendants inherit it through this walk.
func effectivelyRevoked(g *Grant) bool {
	for i := 0; i <= maxDepth; i++ {
		if g.Revoked {
			return true
		}
		if g.Parent == 0 {
			return false
		}
		g = mustGrant(g.Parent)
	}
	return false
}

func expired(g *Grant, now int64) bool {
	e := g.expires()
	return e > 0 && now >= e
}

// OpenGrant creates a root grant funded by the ugnot sent with the call.
func OpenGrant(cur realm, agent address, keyType, constraints string, approver address, expires int64) uint64 {
	prev := cur.Previous()
	_, sess := isSession()
	if !prev.IsUserCall() || sess {
		panic("behalf: must be called directly by the owner")
	}
	owner := prev.Address()
	if !agent.IsValid() {
		panic("behalf: invalid agent")
	}
	if keyType != "session" && keyType != "account" {
		panic("behalf: keyType must be session or account")
	}
	if approver == "" {
		approver = owner
	} else if !approver.IsValid() {
		panic("behalf: invalid approver")
	}
	if approver == agent {
		panic("behalf: approver must differ from agent")
	}
	rules, err := policy.Parse(constraints)
	if err != nil {
		panic("behalf: " + err.Error())
	}
	now := time.Now().Unix()
	if rules.Expires > 0 && rules.Expires <= now {
		panic("behalf: constraints expires must be in the future")
	}
	if expires != 0 {
		if expires <= now {
			panic("behalf: expires must be in the future")
		}
		if rules.Expires == 0 || expires < rules.Expires {
			rules.Expires = expires
		}
	}
	send := unsafe.OriginSend()
	for _, c := range send {
		if c.Denom != "ugnot" {
			panic("behalf: only ugnot accepted")
		}
	}
	deposit := send.AmountOf("ugnot")
	if deposit < rules.Budget {
		panic("behalf: deposit below budget")
	}
	escrow += deposit
	if banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") < escrow {
		panic("behalf: realm balance below escrowed deposits")
	}
	id := nextID()
	g := &Grant{
		ID: id, Owner: owner, Agent: agent, KeyType: keyType, Approver: approver,
		Root: id, Deposit: deposit, CreatedAt: now,
	}
	g.setRules(rules)
	putGrant(g)
	agents.Record(cross(cur), agent.String(), "granted", "", 0)
	chain.Emit("GrantOpened", "id", strconv.FormatUint(id, 10), "owner", owner.String(), "agent", agent.String())
	return id
}

// DelegateGrant lets a grant's agent or owner derive a narrower child grant.
// A session-key child acts as a session key of the root owner's account.
func DelegateGrant(cur realm, parentID uint64, child address, keyType, constraints string) uint64 {
	p := mustGrant(parentID)
	if effectivelyRevoked(p) {
		panic("behalf: parent revoked")
	}
	now := time.Now().Unix()
	if expired(p, now) {
		panic("behalf: parent expired")
	}
	byAgent := agentMatches(cur, p)
	if !byAgent && !isMasterUser(cur, p.Owner) {
		panic("behalf: unauthorized")
	}
	if !child.IsValid() {
		panic("behalf: invalid child")
	}
	if keyType != "session" && keyType != "account" {
		panic("behalf: keyType must be session or account")
	}
	// A child is bounded by its own rules, every ancestor's rules and
	// RevokeGrant on any ancestor, not by the parent's session.
	if child == p.Agent || child == p.Owner || child == p.Approver {
		panic("behalf: invalid child agent")
	}
	if len(p.Children) >= maxChildren {
		panic("behalf: too many children")
	}
	depth := 1
	for a := p; a.Parent != 0; a = mustGrant(a.Parent) {
		depth++
	}
	if depth > maxDepth {
		panic("behalf: delegation too deep")
	}
	rules, err := policy.Parse(constraints)
	if err != nil {
		panic("behalf: " + err.Error())
	}
	if rules.Expires == 0 {
		rules.Expires = p.Rules().Expires
	}
	if err := policy.Narrow(p.Rules(), rules); err != nil {
		panic("behalf: " + err.Error())
	}
	id := nextID()
	g := &Grant{
		ID: id, Owner: p.Owner, Agent: child, KeyType: keyType, Approver: p.Approver,
		Parent: parentID, Root: p.Root, CreatedAt: now,
	}
	g.setRules(rules)
	putGrant(g)
	p.Children = append(p.Children, id)
	actor := p.Owner.String()
	if byAgent {
		actor = p.Agent.String()
	}
	agents.Record(cross(cur), actor, "delegated", child.String(), 0)
	agents.Record(cross(cur), child.String(), "granted", "", 0)
	chain.Emit("GrantDelegated", "id", strconv.FormatUint(id, 10), "parent", strconv.FormatUint(parentID, 10))
	return id
}

// RevokeGrant revokes a grant and, effectively, all its descendants. Allowed
// for the owner and for the parent grant's agent.
func RevokeGrant(cur realm, id uint64) {
	g := mustGrant(id)
	ok := isMasterUser(cur, g.Owner)
	if !ok && g.Parent != 0 {
		ok = agentMatches(cur, mustGrant(g.Parent))
	}
	if !ok {
		panic("behalf: unauthorized")
	}
	g.Revoked = true
	chain.Emit("Revoked", "id", strconv.FormatUint(id, 10))
}

// Withdraw returns free (unpaid, unheld) deposit of a root grant to its owner.
func Withdraw(cur realm, id uint64, amount int64) {
	g := mustGrant(id)
	if g.Parent != 0 {
		panic("behalf: only root grants hold funds")
	}
	if !isMasterUser(cur, g.Owner) {
		panic("behalf: unauthorized")
	}
	if amount <= 0 {
		panic("behalf: amount must be positive")
	}
	free := freeFunds(g)
	if amount > free {
		panic("behalf: amount exceeds free funds")
	}
	if escrow < amount || banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") < amount {
		panic("behalf: realm balance too low")
	}
	g.Deposit -= amount
	escrow -= amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), g.Owner, chain.Coins{{"ugnot", amount}})
	chain.Emit("Withdrawn", "id", strconv.FormatUint(id, 10), "amount", strconv.FormatInt(amount, 10))
}

// BindAP2 binds an open AP2 mandate to grant gid, once: AuthorizeAP2 then
// accepts payments attested by verifierKey for that mandate, and gid and its
// descendants no longer spend through Authorize or Charge. Owner only.
func BindAP2(cur realm, gid uint64, mandateHash, verifierKey string) {
	g := mustGrant(gid)
	if !isMasterUser(cur, g.Owner) {
		panic("behalf: unauthorized")
	}
	if g.AP2Mandate != "" {
		panic("behalf: AP2 mandate already bound")
	}
	if effectivelyRevoked(g) || expired(g, time.Now().Unix()) {
		panic("behalf: grant not active")
	}
	if !isHex(mandateHash, 64) {
		panic("behalf: mandateHash must be 64 lowercase hex")
	}
	if !isHex(verifierKey, 64) {
		panic("behalf: verifierKey must be 64 lowercase hex")
	}
	g.AP2Mandate, g.AP2Verifier = mandateHash, verifierKey
	chain.Emit("AP2Bound", "grant", strconv.FormatUint(gid, 10), "mandate", mandateHash, "verifier", verifierKey)
}

func isHex(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for i := 0; i < len(s); i++ {
		if c := s[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// GetGrant returns the public fields of a grant as JSON, or {} if unknown.
func GetGrant(id uint64) string {
	g := getGrant(id)
	if g == nil {
		return "{}"
	}
	u := func(v uint64) string { return strconv.FormatUint(v, 10) }
	i := func(v int64) string { return strconv.FormatInt(v, 10) }
	kids := make([]string, len(g.Children))
	for n, c := range g.Children {
		kids[n] = u(c)
	}
	return `{"id":` + u(g.ID) +
		`,"owner":"` + g.Owner.String() +
		`","agent":"` + g.Agent.String() +
		`","keyType":"` + g.KeyType +
		`","approver":"` + g.Approver.String() +
		`","parent":` + u(g.Parent) +
		`,"root":` + u(g.Root) +
		`,"rules":"` + g.Rules().String() +
		`","spent":` + i(g.Counters().Spent) +
		`,"periodSpent":` + i(g.Counters().PeriodSpent) +
		`,"periodCount":` + strconv.Itoa(g.Counters().PeriodCount) +
		`,"deposit":` + i(g.Deposit) +
		`,"paid":` + i(g.Paid) +
		`,"held":` + i(g.Held) +
		`,"revoked":` + strconv.FormatBool(effectivelyRevoked(g)) +
		`,"children":[` + strings.Join(kids, ",") + `]` +
		`,"expires":` + i(g.expires()) +
		`,"ap2Mandate":"` + g.AP2Mandate +
		`","ap2Verifier":"` + g.AP2Verifier +
		`","ap2Live":"` + g.AP2Live + `"}`
}
