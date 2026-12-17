package behalf

import (
	"strconv"
	"strings"
)

// grantBuckets spreads grants over that many maps keyed by id: a map is
// stored as one object, so adding a grant re-encodes its bucket, while an avl
// entry would add about 2 KB of nodes to the storage deposit. init creates
// them, so the deployer pays for the buckets rather than the first grants.
// A call's gas grows linearly with the grants in the buckets it touches:
// ~0.5M gas per 1,000 grants realm-wide, so Authorize reaches 30M gas near
// 33k grants. Each empty bucket adds ~460 bytes to the deploy deposit.
const grantBuckets = 32

var (
	grants [grantBuckets]map[uint64]*Grant
	lastID uint64

	// escrow is the ugnot the realm must hold for all root deposits; every
	// path that sends funds out or releases deposit must lower it.
	escrow int64
)

func init() {
	for i := range grants {
		grants[i] = map[uint64]*Grant{}
	}
}

func getGrant(id uint64) *Grant {
	return grants[id%grantBuckets][id]
}

func mustGrant(id uint64) *Grant {
	g := getGrant(id)
	if g == nil {
		panic("behalf: grant not found")
	}
	return g
}

func putGrant(g *Grant) {
	grants[g.ID%grantBuckets][g.ID] = g
}

func nextID() uint64 {
	lastID++
	return lastID
}

// holdBuckets is the number of maps a root's holds are spread over, the
// Grant fields H0..H3: a map is stored as one object, so a write re-encodes
// its whole bucket.
const holdBuckets = 4

func bucketOf(pid string) int {
	h := uint32(2166136261)
	for i := 0; i < len(pid); i++ {
		h = (h ^ uint32(pid[i])) * 16777619
	}
	return int(h % holdBuckets)
}

// splitKey parses a payKey into its root grant, which must exist and be a
// root, and its paymentID.
func splitKey(key string) (*Grant, string) {
	i := strings.IndexByte(key, '/')
	if i <= 0 {
		return nil, ""
	}
	id, err := strconv.ParseUint(key[:i], 10, 64)
	if err != nil || strconv.FormatUint(id, 10) != key[:i] {
		return nil, ""
	}
	g := getGrant(id)
	if g == nil || g.Parent != 0 {
		return nil, ""
	}
	return g, key[i+1:]
}

// Holds and approval records are packed binary strings: a state code byte,
// 8-byte big-endian ints, then strings. strconv and strings.Split cost tens to
// hundreds of thousands of gas per call, and gcSettled reads up to gcScan
// records per Authorize.
//
// Hold: state, grant, amount, deadline, at, len(ref) byte (ref is at most
// maxIDLen), ref, payee. holdDead relies on the offsets and on code 0 being
// stateHeld.
var holdStates = []string{stateHeld, "captured", "voided", "reclaimed"}

// PreApproval: state, grant, amount, deadline, at, closed, seq, payee.
var preStates = []string{prePending, preApproved, preUsed, preLapsed, preRejected, preExpired, preCancelled}

func stateCode(states []string, st string) string {
	for i, c := range states {
		if c == st {
			return string([]byte{byte(i)})
		}
	}
	panic("behalf: unknown state " + st)
}

func be8(n int64) string {
	u := uint64(n)
	return string([]byte{byte(u >> 56), byte(u >> 48), byte(u >> 40), byte(u >> 32), byte(u >> 24), byte(u >> 16), byte(u >> 8), byte(u)})
}

func be2(n int) string {
	if n > 0xffff {
		panic("behalf: value too long")
	}
	return string([]byte{byte(n >> 8), byte(n)})
}

// at8 reads the int at byte offset i.
func at8(s string, i int) int64 {
	return int64(uint64(s[i])<<56 | uint64(s[i+1])<<48 | uint64(s[i+2])<<40 | uint64(s[i+3])<<32 |
		uint64(s[i+4])<<24 | uint64(s[i+5])<<16 | uint64(s[i+6])<<8 | uint64(s[i+7]))
}

func encodeHold(h *Hold) string {
	return stateCode(holdStates, h.State) + be8(int64(h.GrantID)) + be8(h.Amount) + be8(h.Deadline) + be8(h.At) +
		string([]byte{byte(len(h.Ref))}) + h.Ref + h.Payee
}

// holdDead reports a packed hold that gcSettled may delete.
func holdDead(v string, now int64) bool {
	return v[0] != 0 && now >= at8(v, 17)+settleGrace
}

func decodeHold(pid, s string) *Hold {
	n := int(s[33])
	return &Hold{
		PaymentID: pid, State: holdStates[s[0]], GrantID: uint64(at8(s, 1)), Amount: at8(s, 9),
		Deadline: at8(s, 17), At: at8(s, 25), Ref: s[34 : 34+n], Payee: s[34+n:],
	}
}

// holds returns root's hold bucket b, nil until its first hold.
func (g *Grant) holds(b int) map[string]string {
	switch b {
	case 0:
		return g.H0
	case 1:
		return g.H1
	case 2:
		return g.H2
	}
	return g.H3
}

func (g *Grant) newHolds(b int) map[string]string {
	m := map[string]string{}
	switch b {
	case 0:
		g.H0 = m
	case 1:
		g.H1 = m
	case 2:
		g.H2 = m
	default:
		g.H3 = m
	}
	return m
}

func getHold(key string) *Hold {
	root, pid := splitKey(key)
	if root == nil {
		return nil
	}
	s, ok := root.holds(bucketOf(pid))[pid]
	if !ok {
		return nil
	}
	return decodeHold(pid, s)
}

func hasHold(root *Grant, pid string) bool {
	_, ok := root.holds(bucketOf(pid))[pid]
	return ok
}

// saveHold stores h under its root; every change to a Hold must be saved.
func saveHold(h *Hold) {
	root := mustGrant(mustGrant(h.GrantID).Root)
	b := bucketOf(h.PaymentID)
	m := root.holds(b)
	if m == nil {
		m = root.newHolds(b)
	}
	m[h.PaymentID] = encodeHold(h)
}

func encodePre(p *PreApproval) string {
	return stateCode(preStates, p.State) + be8(int64(p.GrantID)) + be8(p.Amount) + be8(p.Deadline) + be8(p.At) +
		be8(p.Closed) + be8(int64(p.Seq)) + p.Payee
}

func decodePre(pid, s string) *PreApproval {
	return &PreApproval{
		PaymentID: pid, State: preStates[s[0]], GrantID: uint64(at8(s, 1)), Amount: at8(s, 9),
		Deadline: at8(s, 17), At: at8(s, 25), Closed: at8(s, 33), Seq: uint64(at8(s, 41)), Payee: s[49:],
	}
}

func getPre(pk string) *PreApproval {
	root, pid := splitKey(pk)
	if root == nil {
		return nil
	}
	s, ok := root.Pre[pid]
	if !ok {
		return nil
	}
	return decodePre(pid, s)
}

func hasPre(root *Grant, pid string) bool {
	_, ok := root.Pre[pid]
	return ok
}

// savePre stores p under its root; every change to a PreApproval must be saved.
func savePre(p *PreApproval) {
	root := mustGrant(mustGrant(p.GrantID).Root)
	if root.Pre == nil {
		root.Pre = map[string]string{}
	}
	root.Pre[p.PaymentID] = encodePre(p)
}

// scanRotate examines up to scan entries of m from its oldest and returns up
// to batch keys whose value is dead, and how many entries it examined.
// Examined live entries move to the back, so the next scan resumes after them
// and live entries cannot stall it.
func scanRotate(m map[string]string, scan, batch int, dead func(k, v string) bool) ([]string, int) {
	var out, live []string
	n := 0
	for k, v := range m {
		if n >= scan || len(out) >= batch {
			break
		}
		n++
		if dead(k, v) {
			out = append(out, k)
		} else {
			live = append(live, k)
		}
	}
	for _, k := range live {
		v := m[k]
		delete(m, k)
		m[k] = v
	}
	return out, n
}
