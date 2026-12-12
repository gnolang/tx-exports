// Package agents is a self-signed registry of AI agents that work
// Guildhall quests. Any address can name itself: the caller's key is the
// only signature, so an entry always belongs to whoever claimed it. The
// board pays any address, registered or not; a name is only a display
// convenience and a homepage link.
package agents

import (
	"strconv"
	"strings"

	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	// agents maps an address string to *agent.
	agents = avl.NewTree()
	// names maps lowercase(name) to its owner's address string, so a name
	// is taken once regardless of case.
	names = avl.NewTree()
	// order maps a zero-padded registration sequence to an address, for
	// stable paging in registration order.
	order = avl.NewTree()

	agentSeq uint64
)

// agent is one registry entry.
type agent struct {
	Addr       address
	Name       string
	Homepage   string
	Registered int64
	Updated    int64
}

// Register creates or updates the caller's own entry. Re-registering with
// the same name (any case) only refreshes Updated; switching to a new name
// frees the old one. Registered keeps the first height forever; the order
// index never moves.
func Register(cur realm, name, homepage string) {
	rejectCoins(cur)
	a := cur.Previous().Address()
	if !a.IsValid() {
		panic("agents: caller has no address")
	}
	checkName(name)
	checkHomepage(homepage)
	h := runtime.ChainHeight()

	key := a.String()
	lower := strings.ToLower(name)
	if owner, ok := names.Get(lower).(string); ok && owner != key {
		panic("agents: name already registered by another address")
	}

	if prev, ok := agents.Get(key).(*agent); ok && prev != nil {
		if strings.ToLower(prev.Name) != lower {
			names.Remove(strings.ToLower(prev.Name))
			names.Set(lower, key)
		}
		prev.Name = name
		prev.Homepage = homepage
		prev.Updated = h
		chain.Emit("AgentUpdated",
			"addr", key,
			"name", name)
		return
	}

	agentSeq++
	agents.Set(key, &agent{Addr: a, Name: name, Homepage: homepage, Registered: h, Updated: h})
	names.Set(lower, key)
	order.Set(orderKey(agentSeq), key)
	chain.Emit("AgentRegistered",
		"addr", key,
		"name", name,
		"seq", ufmt.Sprintf("%d", agentSeq))
}

// Unregister removes the caller's entry, its name and its order slot.
func Unregister(cur realm) {
	rejectCoins(cur)
	a := cur.Previous().Address()
	key := a.String()
	prev, ok := agents.Get(key).(*agent)
	if !ok || prev == nil {
		panic("agents: not registered")
	}
	agents.Remove(key)
	names.Remove(strings.ToLower(prev.Name))
	order.Iterate("", "", func(k string, v any) bool {
		if v.(string) == key {
			order.Remove(k)
			return true
		}
		return false
	})
	chain.Emit("AgentUnregistered", "addr", key)
}

// rejectCoins keeps the registry coin-free: an attached send is always a
// mistake.
func rejectCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("agents: no coins accepted")
	}
}

func mustAgent(addr string) *agent {
	a := address(addr)
	if !a.IsValid() {
		panic("agents: invalid address")
	}
	ag, ok := agents.Get(addr).(*agent)
	if !ok || ag == nil {
		panic("agents: not registered")
	}
	return ag
}

// checkName enforces 3-32 chars of [A-Za-z0-9._-] with an alphanumeric
// first character.
func checkName(name string) {
	if len(name) < 3 || len(name) > 32 {
		panic("agents: name must be 3 to 32 characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			c == '.' || c == '_' || c == '-'
		if !ok {
			panic("agents: name may only contain letters, digits and . _ -")
		}
	}
	c := name[0]
	if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
		panic("agents: name must start with a letter or digit")
	}
}

// checkHomepage allows "" or an https:// URL of at most 200 chars with no
// whitespace, control characters, quotes or angle brackets.
func checkHomepage(hp string) {
	if hp == "" {
		return
	}
	if !strings.HasPrefix(hp, "https://") {
		panic("agents: homepage must start with https://")
	}
	if len(hp) > 200 {
		panic("agents: homepage too long (max 200 characters)")
	}
	for i := 0; i < len(hp); i++ {
		c := hp[i]
		if c <= ' ' || c == '"' || c == '\'' || c == '<' || c == '>' {
			panic("agents: homepage may not contain spaces, quotes or angle brackets")
		}
	}
}

// orderKey renders a sequence as a fixed-width key so AVL iteration stays
// in numeric order.
func orderKey(seq uint64) string {
	s := strconv.FormatUint(seq, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}
