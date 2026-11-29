// Package grassclub is the Grass Club: a members-only lawn that admits
// exactly the wallets holding a Bureau 404 Permit to Touch Grass.
//
// It is the integration example for Bureau 404 credentials. The club
// statically imports the Bureau realm and asks it, at the moment of entry,
// whether the signer of the transaction holds the "grass" permit. The club
// keeps no copy of the permit rules and trusts no address supplied by the
// caller: EnterClub takes no arguments.
package grassclub

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
	bureau "gno.land/r/g15qx5d5gj0ts0ydtrhnehakfc7jvymfawlga3c6/bureau404/v1"
)

// RequiredPermit is the Bureau permit checked at the gate.
const RequiredPermit = "grass"

const pageSize = 20

// member is a decoded membership record. Records are stored as compact
// "<number>|<credential ID>|<height>" strings, which cost far less storage
// than a struct per member (see the Bureau's docs/architecture.md).
type member struct {
	Address    address
	Credential string
	Number     int
	Height     int64
}

// rosterPage holds the addresses of members pageSize at a time, in order
// of admission, so listing a page is a single lookup.
type rosterPage struct {
	Rows []address
}

var (
	selfPath string
	members  = bptree.NewBPTree32() // address -> "<number>|<credential>|<height>"
	roster   = bptree.NewBPTree32() // padded page number -> *rosterPage
	count    int
)

func encodeMember(m member) string {
	return strconv.Itoa(m.Number) + "|" + m.Credential + "|" + strconv.FormatInt(m.Height, 10)
}

func getMember(addr string) (member, bool) {
	v := members.Get(addr)
	if v == nil {
		return member{}, false
	}
	f := strings.Split(v.(string), "|")
	if len(f) != 3 {
		return member{}, false
	}
	n, err1 := strconv.Atoi(f[0])
	h, err2 := strconv.ParseInt(f[2], 10, 64)
	if err1 != nil || err2 != nil {
		return member{}, false
	}
	return member{Address: address(addr), Credential: f[1], Number: n, Height: h}, true
}

func memberAt(n int) (member, bool) {
	if n < 1 || n > count {
		return member{}, false
	}
	v := roster.Get(pad((n-1)/pageSize + 1))
	if v == nil {
		return member{}, false
	}
	pg := v.(*rosterPage)
	slot := (n - 1) % pageSize
	if slot >= len(pg.Rows) {
		return member{}, false
	}
	return getMember(pg.Rows[slot].String())
}

func init() {
	selfPath = unsafe.CurrentRealm().PkgPath()
}

// EnterClub admits the signer if, and only if, the Bureau has issued them a
// Permit to Touch Grass. The caller must be a user signing directly (a call,
// or their own run script); entering through another realm is refused, so
// nobody can enter on someone else's permit.
//
// Results: "WELCOME" (admitted now, or already a member), or
// "DENIED:GRASS_PERMIT_REQUIRED" / "DENIED:USER_SIGNATURE_REQUIRED", in
// which case nothing is recorded.
func EnterClub(cur realm) string {
	prev := cur.Previous()
	if !prev.IsUser() {
		return "DENIED:USER_SIGNATURE_REQUIRED"
	}
	who := prev.Address().String()

	// The actual gate: a read-only query against the Bureau's register.
	if !bureau.HasPermit(who, RequiredPermit) {
		return "DENIED:GRASS_PERMIT_REQUIRED"
	}
	if members.Has(who) {
		return "WELCOME"
	}
	count++
	m := member{
		Address:    address(who),
		Credential: bureau.GetCredentialID(who, RequiredPermit),
		Number:     count,
		Height:     runtime.ChainHeight(),
	}
	members.Set(who, encodeMember(m))
	key := pad((count-1)/pageSize + 1)
	var pg *rosterPage
	if v := roster.Get(key); v != nil {
		pg = v.(*rosterPage)
	} else {
		pg = &rosterPage{}
		roster.Set(key, pg)
	}
	pg.Rows = append(pg.Rows, m.Address)
	chain.Emit("GrassClubEntered", "member", who, "credential", m.Credential, "number", strconv.Itoa(count))
	return "WELCOME"
}

// IsMember reports whether addr has entered the club.
func IsMember(addr string) bool {
	return members.Has(addr)
}

// MemberCount returns the number of members.
func MemberCount() int {
	return count
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func webPath(pkgPath string) string {
	if i := strings.IndexByte(pkgPath, '/'); i >= 0 {
		return pkgPath[i:]
	}
	return "/" + pkgPath
}

// Render shows the premise, the member count and the latest members.
// "members/<page>" pages through the roster, newest first.
func Render(path string) string {
	page := 1
	if strings.HasPrefix(path, "members/") {
		n, err := strconv.Atoi(path[len("members/"):])
		if err != nil || n < 1 || n > 1000000 {
			return "# The Grass Club\n\nNo such page. The lawn is this way: [home](" + webPath(selfPath) + ").\n"
		}
		page = n
	} else if path != "" {
		return "# The Grass Club\n\nNo such page. The lawn is this way: [home](" + webPath(selfPath) + ").\n"
	}

	bureauPath := bureau.GetRealmPath()
	bureauWeb := webPath(bureauPath)
	var b strings.Builder
	b.WriteString("# The Grass Club\n\n")
	b.WriteString("*Members only. Membership requires a valid Bureau 404 Permit to Touch Grass.*\n\n")
	b.WriteString("> Fictional and for entertainment only, like the permit itself. Not affiliated with any government or with gno.land.\n\n")
	b.WriteString("The bouncer is a smart contract. When you sign `EnterClub`, this realm asks Bureau 404, " +
		"on chain and in the same transaction, whether the signer of the transaction holds a Permit to Touch Grass:\n\n")
	b.WriteString("```go\nimport bureau \"" + bureauPath + "\"\n\nif !bureau.HasPermit(signer, \"grass\") {\n\treturn \"DENIED:GRASS_PERMIT_REQUIRED\"\n}\n```\n\n")
	b.WriteString("There is no list of approved addresses here, no admin, and no argument you could use to name somebody else's wallet.\n\n")
	b.WriteString("- **No permit yet?** Get rejected first at the [Bureau](" + bureauWeb + ":permit/grass).\n")
	b.WriteString("- **Have one?** [Enter the club](" + webPath(selfPath) + "$help&func=EnterClub).\n\n")
	b.WriteString("## Members: " + strconv.Itoa(count) + "\n\n")

	if count == 0 {
		b.WriteString("The lawn is empty. The grass is untouched.\n")
		return b.String()
	}
	top := count - (page-1)*pageSize
	if top < 1 {
		b.WriteString("This page is beyond the end of the roster.\n")
		return b.String()
	}
	bottom := top - pageSize + 1
	if bottom < 1 {
		bottom = 1
	}
	b.WriteString("| # | Member | Permit | Admitted at block |\n|---:|---|---|---:|\n")
	for n := top; n >= bottom; n-- {
		m, ok := memberAt(n)
		if !ok {
			continue
		}
		b.WriteString("| " + strconv.Itoa(m.Number) + " | [" + m.Address.String() + "](" + bureauWeb + ":citizen/" + m.Address.String() + ") | [" +
			m.Credential + "](" + bureauWeb + ":verify/" + m.Credential + ") | " + strconv.FormatInt(m.Height, 10) + " |\n")
	}
	b.WriteString("\n")
	if page > 1 {
		b.WriteString("[« Newer](" + webPath(selfPath) + ":members/" + strconv.Itoa(page-1) + ") ")
	}
	if bottom > 1 {
		b.WriteString("[Older »](" + webPath(selfPath) + ":members/" + strconv.Itoa(page+1) + ")")
	}
	b.WriteString("\n")
	return b.String()
}
