package oracle

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/r/sys/users"
)

// Status is the oracle's state as one JSON object, for web pages and indexers:
//
//	{"formula":"1","admin":"g1..","attesters":n,"proven":n,
//	 "roots":[{"root":"hex","total":n,"height":n,"inputs":"..","posted_at":n}]}
//
// roots are the snapshots that still verify proofs, newest first (at most 2).
func Status() string {
	var b strings.Builder
	b.WriteString(`{"formula":` + jsonStr(FormulaVersion))
	b.WriteString(`,"admin":` + jsonStr(admin.String()))
	b.WriteString(`,"attesters":` + strconv.Itoa(attesters.Size()))
	b.WriteString(`,"proven":` + strconv.Itoa(proven.Size()))
	b.WriteString(`,"roots":[`)
	for i := len(snapshots) - 1; i >= 0; i-- {
		s := snapshots[i]
		if i != len(snapshots)-1 {
			b.WriteString(",")
		}
		b.WriteString(`{"root":` + jsonStr(hex.EncodeToString(s.Root)))
		b.WriteString(`,"total":` + strconv.Itoa(s.Total))
		b.WriteString(`,"height":` + strconv.FormatInt(s.Height, 10))
		b.WriteString(`,"inputs":` + jsonStr(s.Inputs))
		b.WriteString(`,"posted_at":` + strconv.FormatInt(s.PostedAt, 10) + `}`)
	}
	b.WriteString("]}")
	return b.String()
}

// Wallet is everything the oracle knows about one wallet as one JSON object:
//
//	{"address":"g1..","proven":bool,"facts":{"gs":0,...every leaf key}|null,
//	 "root":"hex"|"","height":n,"person":n,"contribution":n,"base_person":n,
//	 "username":"name"|"","agent":{"owner":"g1..","label":"..","accepted":bool}|null,
//	 "agents":[{"agent":"g1..","label":"..","accepted":bool}],
//	 "vouches_in":[{"from":"g1..","counts":bool}],"vouches_out":["g1.."],"vouch_points":n}
//
// person is min(100, base_person + vouch_points), and 0 with both parts 0 for an agent.
// agent is the owner this wallet accepts (AcceptOwner); agents are the wallets it claims
// (ClaimAgent). accepted is true once both sides agreed, and a label is "" until then.
// Every list is short: 16 agents, 8 vouchers, 3 vouches.
func Wallet(addr address) string {
	addr, ok := canonical(addr) // another spelling of a key reads that key
	if !ok {
		panic(errAddress)
	}
	var b strings.Builder
	b.WriteString(`{"address":` + jsonStr(addr.String()))
	if f := storedFacts(addr); f == nil {
		b.WriteString(`,"proven":false,"facts":null,"root":"","height":0`)
	} else {
		b.WriteString(`,"proven":true,"facts":{`)
		for i, n := range factValues(f) {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(jsonStr(leafKeys[i]) + ":" + strconv.Itoa(n))
		}
		b.WriteString(`},"root":` + jsonStr(f.Root))
		b.WriteString(`,"height":` + strconv.FormatInt(f.Height, 10))
	}
	b.WriteString(`,"person":` + strconv.Itoa(PersonScore(addr)))
	b.WriteString(`,"contribution":` + strconv.Itoa(ContributionScore(addr)))
	b.WriteString(`,"base_person":` + strconv.Itoa(basePerson(addr)))
	name := ""
	if u := users.ResolveAddress(addr); u != nil {
		name = u.Name()
	}
	b.WriteString(`,"username":` + jsonStr(name))
	b.WriteString(`,"agent":`)
	if owner := acceptedOwner(addr); owner != "" {
		_, bound := AgentOwner(addr)
		b.WriteString(`{"owner":` + jsonStr(owner.String()))
		b.WriteString(`,"label":` + jsonStr(boundLabel(owner, addr)))
		b.WriteString(`,"accepted":` + strconv.FormatBool(bound) + `}`)
	} else {
		b.WriteString("null")
	}
	b.WriteString(`,"agents":[`)
	for i, c := range claimsOf(addr) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"agent":` + jsonStr(c.Agent.String()))
		b.WriteString(`,"label":` + jsonStr(boundLabel(addr, c.Agent)))
		b.WriteString(`,"accepted":` + strconv.FormatBool(acceptedOwner(c.Agent) == addr) + `}`)
	}
	b.WriteString(`],"vouches_in":[`)
	for i, from := range listOf(vouchesIn, addr) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"from":` + jsonStr(from.String()))
		b.WriteString(`,"counts":` + strconv.FormatBool(counts(from)) + `}`)
	}
	b.WriteString(`],"vouches_out":[`)
	for i, to := range listOf(vouchesOut, addr) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonStr(to.String()))
	}
	b.WriteString(`],"vouch_points":` + strconv.Itoa(vouchPoints(addr)) + "}")
	return b.String()
}

const hexDigits = "0123456789abcdef"

// jsonStr quotes s as a JSON string in plain ASCII. Quotes, backslashes, control
// characters, <, >, & and everything outside printable ASCII are escaped, and broken
// UTF-8 becomes U+FFFD. Usernames and labels come from the chain: attacker input.
func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r == '\n':
			b.WriteString(`\n`)
		case r == '\r':
			b.WriteString(`\r`)
		case r == '\t':
			b.WriteString(`\t`)
		case r < 0x20 || r >= 0x7f || r == '<' || r == '>' || r == '&':
			if r > 0xffff {
				r -= 0x10000
				writeU(&b, 0xd800+(r>>10))
				writeU(&b, 0xdc00+(r&0x3ff))
			} else {
				writeU(&b, r)
			}
		default:
			b.WriteByte(byte(r))
		}
	}
	b.WriteByte('"')
	return b.String()
}

func writeU(b *strings.Builder, r rune) {
	b.WriteString(`\u`)
	for shift := 12; shift >= 0; shift -= 4 {
		b.WriteByte(hexDigits[(r>>uint(shift))&0xf])
	}
}
