package kinlock

import (
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxMembers   = 20
	MaxLog       = 50
	RequestTTL   = 7 * 24 * time.Hour
	SetupWindow  = 24 * time.Hour
	MaxNameLen   = 48
	MaxHandleLen = 32
	MaxReasonLen = 140
)

var (
	circles      = avl.NewTree() // padded id -> *Circle
	byMember     = avl.NewTree() // address string -> []uint64 circle ids
	nextCircleID uint64
	totalBalance int64 // sum of all circle balances, ugnot

	// Global stats for the home page.
	statMembers  int
	statChecksOK int
	statVetoes   int
	statPaidOut  int64
	statRequests int
)

func getCircle(id uint64) (*Circle, bool) {
	v, ok := treeGet(circles, padID(id))
	if !ok {
		return nil, false
	}
	return v.(*Circle), true
}

func mustCircle(id uint64) *Circle {
	c, ok := getCircle(id)
	if !ok {
		panic("circle not found")
	}
	return c
}

func memberOf(c *Circle, addr address) (*Member, bool) {
	v, ok := treeGet(c.Members, addr.String())
	if !ok {
		return nil, false
	}
	m := v.(*Member)
	return m, m.Active
}

func mustMember(c *Circle, addr address) *Member {
	m, ok := memberOf(c, addr)
	if !ok {
		panic("not a member of this circle")
	}
	return m
}

func memberByID(c *Circle, id uint64) (*Member, bool) {
	v, ok := treeGet(c.MembersByID, padID(id))
	if !ok {
		return nil, false
	}
	return v.(*Member), true
}

func activeMemberCount(c *Circle) int {
	n := 0
	c.MembersByID.Iterate("", "", func(_ string, v any) bool {
		if v.(*Member).Active {
			n++
		}
		return false
	})
	return n
}

func mustRequest(c *Circle, id uint64) *Request {
	v, ok := treeGet(c.Requests, padID(id))
	if !ok {
		panic("request not found")
	}
	return v.(*Request)
}

func mustCheck(c *Circle, id uint64) *Check {
	v, ok := treeGet(c.Checks, padID(id))
	if !ok {
		panic("check not found")
	}
	return v.(*Check)
}

// countApprovals counts approvals from members whose approval still counts.
func countApprovals(c *Circle, r *Request) int {
	n := 0
	r.Approvals.Iterate("", "", func(k string, _ any) bool {
		id, err := strconv.ParseUint(k, 10, 64)
		if err != nil {
			return false
		}
		if m, ok := memberByID(c, id); ok && canApprove(r, m) {
			n++
		}
		return false
	})
	return n
}

func addMember(c *Circle, addr address, handle string, role Role, now time.Time) *Member {
	if activeMemberCount(c) >= MaxMembers {
		panic("circle is full")
	}
	c.NextMemberID++
	m := &Member{
		ID:       c.NextMemberID,
		Addr:     addr,
		Handle:   handle,
		Role:     role,
		JoinedAt: now,
		Active:   true,
	}
	c.Members.Set(addr.String(), m)
	c.MembersByID.Set(padID(m.ID), m)
	indexMember(addr, c.ID)
	statMembers++
	return m
}

func indexMember(addr address, circleID uint64) {
	var ids []uint64
	if v, ok := treeGet(byMember, addr.String()); ok {
		ids = v.([]uint64)
	}
	ids = append(ids, circleID)
	byMember.Set(addr.String(), ids)
}

func addLog(c *Circle, now time.Time, actor, text string) {
	c.Log = append(c.Log, LogEntry{At: now, Actor: actor, Text: text})
	if len(c.Log) > MaxLog {
		c.Log = c.Log[len(c.Log)-MaxLog:]
	}
}

func unindexMember(addr address, circleID uint64) {
	v, ok := treeGet(byMember, addr.String())
	if !ok {
		return
	}
	var kept []uint64
	for _, id := range v.([]uint64) {
		if id != circleID {
			kept = append(kept, id)
		}
	}
	if len(kept) == 0 {
		byMember.Remove(addr.String())
		return
	}
	byMember.Set(addr.String(), kept)
}

// CirclesOf returns the ids of circles addr belongs to.
func CirclesOf(addr address) []uint64 {
	v, ok := treeGet(byMember, addr.String())
	if !ok {
		return nil
	}
	return v.([]uint64)
}

func validName(s string) bool {
	if len(s) == 0 || len(s) > MaxNameLen {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == ' ' || r == '-' || r == '_' || r == '\'') {
			return false
		}
	}
	return true
}

// validHandle allows only lowercase letters, digits, '-' and '_' so handles
// can never inject markdown into rendered pages.
func validHandle(s string) bool {
	if len(s) == 0 || len(s) > MaxHandleLen {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-' || r == '_') {
			return false
		}
	}
	return true
}

func validReason(s string) bool {
	if len(s) > MaxReasonLen {
		return false
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

// treeGet wraps avl.Tree.Get, which returns nil for a missing key.
func treeGet(t *avl.Tree, key string) (any, bool) {
	v := t.Get(key)
	return v, v != nil
}

// nowForTest exists so tests read the same block time the realm uses.
func nowForTest() time.Time { return time.Now() }
