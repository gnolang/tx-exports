// Package grants gives small builder grants to people with proven work on
// Gild. It is the second app on the Gild work record: it holds no list of
// approved people and asks no oracle. It imports the Gild board and trusts
// its record with one call, gild.HasVerified.
//
// Anyone can add GNOT to the pool with Fund. A builder who was paid by at
// least MinVerified different posters on Gild (each for 5 GNOT or more, not
// counting pairs who paid each other) can Claim one grant of GrantAmount,
// once, with a short note on what they will build.
//
// Limits, stated plainly: Verified raises the cost of a fake record, but a
// group of funded wallets can still build one. So grants are small, each
// address claims once, and at most MaxClaimsPerDay grants go out in any UTC
// day. There is no admin key: nobody can take the pool out or change these
// rules.
package grants

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	gild "gno.land/r/g1jw2yrfqnd4fp90qadw88pnjgpden4vgagjvpe6/gild/v2"
)

// Rules. They are constants so anyone can read them in the source.
const (
	Denom                 = "ugnot"
	GrantAmount     int64 = 5_000_000 // 5 GNOT per grant
	MinFund         int64 = 1_000_000 // 1 GNOT
	MinVerified           = 2         // distinct verified posters on Gild
	MaxClaimsPerDay       = 5         // grants paid per UTC day, across everyone
	MaxNote               = 280
	MaxPage               = 50
)

// Error messages, one per failure.
const (
	ErrUserCallOnly = "grants: fund must be a direct user call"
	ErrFund         = "grants: send one coin of at least 1 GNOT in " + Denom
	ErrNotVerified  = "grants: you need paid work from at least 2 different Gild posters"
	ErrClaimed      = "grants: this address already claimed a grant"
	ErrEmpty        = "grants: the pool has less than one grant left"
	ErrDailyLimit   = "grants: today's grants are all claimed; try again after 00:00 UTC"
	ErrNote         = "grants: say what you will build, in 1 to 280 characters"
)

// Grant is one paid grant.
type Grant struct {
	ID      seqid.ID
	Builder address
	Amount  int64
	Note    string
	At      time.Time
}

var (
	grants    avl.Tree // id key -> *Grant
	byBuilder avl.Tree // address -> *Grant
	funders   avl.Tree // address -> int64 total funded
	nextID    seqid.ID

	pool       int64 // GNOT available for grants, in Denom
	fundedSum  int64 // everything ever funded
	paidSum    int64 // everything ever paid out
	day        int64 // the UTC day claimsToday counts
	claimsDone int   // grants paid on that day

	webPath string
)

func init(cur realm) {
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Fund adds the coins sent with the call to the pool. It must be a direct
// user call (maketx call) with one coin of Denom, 1 GNOT or more. Funds cannot
// be taken back: they only leave as grants.
func Fund(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrUserCallOnly)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount < MinFund {
		panic(ErrFund)
	}
	amount := sent[0].Amount
	pool += amount
	fundedSum += amount
	key := prev.Address().String()
	total := amount
	if v := funders.Get(key); v != nil {
		total += v.(int64)
	}
	funders.Set(key, total)
}

// Claim pays the caller one grant. The caller must have a verified Gild record
// (HasVerified with MinVerified), must not have claimed before, and the pool
// and today's limit must allow it. note says what they will build.
func Claim(cur realm, note string) {
	caller := cur.Previous().Address()
	note = strings.TrimSpace(note)
	if !validNote(note) {
		panic(ErrNote)
	}
	if byBuilder.Has(caller.String()) {
		panic(ErrClaimed)
	}
	if !gild.HasVerified(caller, MinVerified) {
		panic(ErrNotVerified)
	}
	if pool < GrantAmount {
		panic(ErrEmpty)
	}
	now := time.Now()
	today := now.Unix() / 86400
	if today != day {
		day = today
		claimsDone = 0
	}
	if claimsDone >= MaxClaimsPerDay {
		panic(ErrDailyLimit)
	}

	g := &Grant{ID: nextID.Next(), Builder: caller, Amount: GrantAmount, Note: note, At: now}
	grants.Set(g.ID.Binary(), g)
	byBuilder.Set(caller.String(), g)
	pool -= GrantAmount
	paidSum += GrantAmount
	claimsDone++

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom, GrantAmount}})
}

// Eligible reports whether addr could claim right now, ignoring the pool and
// the daily limit: a verified record and no earlier claim.
func Eligible(addr address) bool {
	return !byBuilder.Has(addr.String()) && gild.HasVerified(addr, MinVerified)
}

// HasClaimed reports whether addr already claimed its grant.
func HasClaimed(addr address) bool { return byBuilder.Has(addr.String()) }

// Pool returns the GNOT available for grants, in Denom.
func Pool() int64 { return pool }

// ClaimsLeftToday returns how many grants can still go out today.
func ClaimsLeftToday() int {
	if time.Now().Unix()/86400 != day {
		return MaxClaimsPerDay
	}
	return MaxClaimsPerDay - claimsDone
}

// ---- JSON views for apps ----

// StatsJSON returns the pool, totals and rules.
func StatsJSON() string {
	var b strings.Builder
	b.WriteString(`{"pool":`)
	b.WriteString(strconv.FormatInt(pool, 10))
	b.WriteString(`,"funded":`)
	b.WriteString(strconv.FormatInt(fundedSum, 10))
	b.WriteString(`,"paid":`)
	b.WriteString(strconv.FormatInt(paidSum, 10))
	b.WriteString(`,"grants":`)
	b.WriteString(strconv.Itoa(grants.Size()))
	b.WriteString(`,"funders":`)
	b.WriteString(strconv.Itoa(funders.Size()))
	b.WriteString(`,"grantAmount":`)
	b.WriteString(strconv.FormatInt(GrantAmount, 10))
	b.WriteString(`,"minVerified":`)
	b.WriteString(strconv.Itoa(MinVerified))
	b.WriteString(`,"leftToday":`)
	b.WriteString(strconv.Itoa(ClaimsLeftToday()))
	b.WriteString(`,"denom":"` + Denom + `"}`)
	return b.String()
}

// StatusJSON tells an app where addr stands: verified count, whether they
// claimed, and whether they can claim now.
func StatusJSON(addr address) string {
	var b strings.Builder
	b.WriteString(`{"address":"`)
	b.WriteString(addr.String())
	b.WriteString(`","verified":`)
	b.WriteString(strconv.Itoa(gild.Verified(addr)))
	b.WriteString(`,"claimed":`)
	b.WriteString(strconv.FormatBool(HasClaimed(addr)))
	b.WriteString(`,"eligible":`)
	b.WriteString(strconv.FormatBool(Eligible(addr)))
	b.WriteString(`,"canClaimNow":`)
	b.WriteString(strconv.FormatBool(Eligible(addr) && pool >= GrantAmount && ClaimsLeftToday() > 0))
	b.WriteByte('}')
	return b.String()
}

// GrantsJSON lists grants, newest first.
func GrantsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit < 1 || limit > MaxPage {
		limit = MaxPage
	}
	var b strings.Builder
	b.WriteString(`{"total":`)
	b.WriteString(strconv.Itoa(grants.Size()))
	b.WriteString(`,"items":[`)
	first := true
	grants.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		g := v.(*Grant)
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":`)
		b.WriteString(strconv.FormatInt(int64(g.ID), 10))
		b.WriteString(`,"builder":"`)
		b.WriteString(g.Builder.String())
		b.WriteString(`","amount":`)
		b.WriteString(strconv.FormatInt(g.Amount, 10))
		b.WriteString(`,"note":`)
		b.WriteString(jsonStr(g.Note))
		b.WriteString(`,"at":`)
		b.WriteString(strconv.FormatInt(g.At.Unix(), 10))
		b.WriteByte('}')
		return false
	})
	b.WriteString("]}")
	return b.String()
}

// ---- gnoweb ----

// Render shows the pool, the rules and recent grants.
func Render(path string) string {
	if path != "" {
		return "# Not found\n\n[Back to Grants](" + webPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Gild Grants\n\n")
	b.WriteString("Small grants for builders with **proven, paid work** on Gild. ")
	b.WriteString("This realm keeps no list of approved people: it imports the Gild board and asks it one question, ")
	b.WriteString("`gild.HasVerified(address, " + strconv.Itoa(MinVerified) + ")`.\n\n")
	b.WriteString("[Gild board](" + siblingPath("gild/v2") + ") · [Source](" + webPath + "$source) · [Fund the pool](" + webPath + "$help&func=Fund) · [Claim a grant](" + webPath + "$help&func=Claim)\n\n")
	b.WriteString("| In the pool | Grant size | Grants paid | Left today |\n|---|---|---|---|\n")
	b.WriteString("| " + gnot(pool) + " | " + gnot(GrantAmount) + " | " + strconv.Itoa(grants.Size()) + " | " + strconv.Itoa(ClaimsLeftToday()) + " of " + strconv.Itoa(MaxClaimsPerDay) + " |\n\n")
	b.WriteString("## Rules\n\n")
	b.WriteString("- **Who can claim:** anyone paid on Gild by at least " + strconv.Itoa(MinVerified) + " different posters, each for 5 GNOT or more, not counting pairs who paid each other.\n")
	b.WriteString("- **How much:** " + gnot(GrantAmount) + ", once per address. Say in one line what you will build.\n")
	b.WriteString("- **Limit:** at most " + strconv.Itoa(MaxClaimsPerDay) + " grants per UTC day, across everyone.\n")
	b.WriteString("- **Funding:** anyone can add GNOT with `Fund`. Funds only leave as grants. There is no admin key.\n\n")
	b.WriteString("Verified raises the cost of a fake record, but it is not proof of identity. That is why grants are small, once per address, and capped per day.\n\n")
	if grants.Size() == 0 {
		b.WriteString("No grants yet.\n")
		return b.String()
	}
	b.WriteString("## Recent grants\n\n| Builder | What they will build | When |\n|---|---|---|\n")
	grants.ReverseIterateByOffset(0, 20, func(_ string, v any) bool {
		g := v.(*Grant)
		s := g.Builder.String()
		b.WriteString("| [" + s[:6] + "…" + s[len(s)-4:] + "](" + siblingPath("gild/v2") + ":u/" + s + ") | " + cell(g.Note) + " | " + g.At.UTC().Format("Jan 2, 2006") + " |\n")
		return false
	})
	return b.String()
}

// ---- helpers ----

func validNote(s string) bool {
	n := 0
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return false
		}
		n++
	}
	return n >= 1 && n <= MaxNote
}

func siblingPath(rel string) string {
	p := webPath
	if i := strings.Index(p, "/grants/"); i >= 0 {
		p = p[:i]
	}
	return p + "/" + rel
}

func gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:]
		s += "." + strings.TrimRight(f, "0")
	}
	return s + " GNOT"
}

// cell makes user text safe inside a markdown table cell.
func cell(s string) string {
	r := strings.NewReplacer(
		`\`, `\\`, "[", `\[`, "]", `\]`, "(", `\(`, ")", `\)`,
		"<", "&lt;", ">", "&gt;", "`", "\\`", "*", `\*`, "_", `\_`, "#", `\#`, "!", `\!`,
		"|", `\|`,
	)
	return r.Replace(strings.Join(strings.Fields(s), " "))
}

// jsonStr returns s as a JSON string literal, also escaping <, > and &.
func jsonStr(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r < 0x20 || r == '<' || r == '>' || r == '&' || r == 0x2028 || r == 0x2029:
			b.WriteString(`\u`)
			b.WriteByte(hex[(r>>12)&0xf])
			b.WriteByte(hex[(r>>8)&0xf])
			b.WriteByte(hex[(r>>4)&0xf])
			b.WriteByte(hex[r&0xf])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}
