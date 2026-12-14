// Package qrcadmin is the second example built on the Quantum Recovery Commit
// registry, after the vault, and like the vault it is short enough to be read
// in full. It keeps one admin seat: the usual key of the admin does the
// everyday part, and only one of the admin's one-time keys can hand the seat
// over.
//
// Many realms have an admin, an address that can change what the realm does.
// Whoever holds the usual key of that address can, as a rule, also hand the
// seat to an address of their own, and from then on the realm is theirs.
// Here the two are apart:
//
//   - SetNotice: the usual key of the admin changes the notice the realm
//     shows. It stands for whatever a realm lets its admin do day to day.
//   - HandOver: a one-time key of the admin hands the seat to another
//     account, which must hold a commit of its own, so that the seat stays
//     behind a second key.
//
// Whoever steals the usual key of the admin can therefore change the notice,
// but not who the admin is. Anyone may send a hand-over, since the approval
// says what it does: an owner whose usual key leaked hands the seat, from any
// wallet, to a fresh account of their own, and the leaked key is the admin's
// no more. A realm built this way chooses which of its actions take a
// one-time key: those a stolen key must not be able to do.
//
// The registry gives an approval no deadline and no nonce, so the realm puts
// both in what a one-time key signs. A key approves a hand-over by signing,
// through qrc.AuthorizeMessage with the package path of this realm, the line
// HandOverPayload returns. The realm writes that line itself from the
// arguments it is given and reads none, so what runs is exactly what was
// signed.
//
//   - The nonce is the number of hand-overs so far. An approval must carry
//     the next one, so it goes through once at most.
//   - The time limit is in Unix seconds, compared with the time of the block
//     the approval lands in. An approval that leaks or gets stuck cannot be
//     used after it.
//
// As in the vault, a refused approval leaves its one-time key unspent in the
// registry with its signature public, so a wallet never signs anything else
// with that key. The realm never spends the last unspent key of the admin's
// commit, since a renewal needs one.
//
// The account that publishes the realm is its first admin. Until that account
// holds a commit in the registry, nothing can hand the seat over.
package qrcadmin

import (
	"chain"
	"chain/runtime"
	"crypto/bech32"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-rootlatch001/qrc/v1"
	"gno.land/r/nym-rootlatch001/qrcregistry/v1"
)

// NoticeMax is the length of the longest notice, in characters.
const NoticeMax = 140

// The package path of the registry imported above, for the links of the page.
const registryPath = "gno.land/r/nym-rootlatch001/qrcregistry/v1"

var (
	admin     address // the account that holds the seat
	handOvers int     // hand-overs so far, hence the nonce of the next approval
	notice    string  // the line the admin shows on the page, or ""
)

func init(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("publish this realm from an account: that account becomes its first admin")
	}
	admin = caller.Address()
}

// SetNotice makes text the notice the realm shows. The caller must be the
// admin itself, in a direct call or in a script it runs; a session key is
// refused. text is at most NoticeMax characters long, each of them printable
// ASCII, so that the page shows it as it was written.
func SetNotice(cur realm, text string) {
	caller := cur.Previous()
	if !caller.IsUser() || caller.Address() != admin {
		panic("only the admin can set the notice")
	}
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		panic("the notice must be set with the admin's own key, not a session key")
	}
	if len(text) > NoticeMax {
		panic("the notice can be at most " + strconv.Itoa(NoticeMax) + " characters long")
	}
	for i := 0; i < len(text); i++ {
		if text[i] < ' ' || text[i] > '~' {
			panic("the notice may only hold printable ASCII characters, on one line")
		}
	}
	notice = text

	chain.Emit("NoticeSet",
		"admin", admin.String(),
		"notice", text,
	)
}

// HandOver hands the seat to the account to. It takes an approval signed with
// one-time key number leaf of the admin: proofSHA256 and proofKeccak256 are
// the proofs of qrc.AuthorizeMessage for the package path of this realm and
// the payload HandOverPayload(to, nonce, validUntil). The registry checks them
// and spends the key.
//
// to must hold a commit in the registry with a one-time key left, so that the
// seat stays behind a second key, and is written as the chain writes it, in
// lower-case bech32. nonce must be the next nonce (see Nonce), and the block
// the hand-over lands in no later than validUntil, in Unix seconds.
//
// Anyone may send the transaction, since the approval fixes what it does: an
// owner who can no longer trust the usual key of the admin sends it from
// another wallet. In a transaction, the two proofs are written in base64,
// which the chain decodes before the call.
func HandOver(cur realm, to address, nonce int, validUntil int64, leaf int, proofSHA256, proofKeccak256 []byte) {
	// The same 20 bytes also read in upper case and under the bech32m
	// checksum, which IsValid accepts. One spelling keeps the line a key
	// signs, the checks and the events in step.
	if spelled, ok := canonical(to.String()); !ok || spelled != to {
		panic("to must be an address written as the chain writes it, in lower-case bech32")
	}
	if to == admin {
		panic("this account holds the seat already")
	}
	// Only a user account can register a commit, so this also keeps realms
	// out of the seat.
	if !qrcregistry.Has(to) {
		panic("the new admin has no commit in the registry: it must protect its account first, so that the seat stays behind a second key")
	}
	if keysLeft(to) == 0 {
		panic("every one-time key of the new admin is spent, so nothing could ever hand the seat over again")
	}
	checkApproval(nonce, validUntil)

	payload := HandOverPayload(to, nonce, validUntil)
	qrcregistry.Authorize(cross(cur), admin, leaf, []byte(payload), proofSHA256, proofKeccak256)

	from := admin
	admin = to
	handOvers++

	chain.Emit("HandedOver",
		"from", from.String(),
		"to", to.String(),
		"nonce", strconv.Itoa(nonce),
		"leaf", strconv.Itoa(leaf),
	)
}

// HandOverPayload returns the line a one-time key of the admin signs to hand
// the seat to the account to, with the given nonce and time limit, in Unix
// seconds. For instance:
//
//	hand over to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 0 valid until 1767225600
func HandOverPayload(to address, nonce int, validUntil int64) string {
	return "hand over to " + to.String() +
		" nonce " + strconv.Itoa(nonce) +
		" valid until " + strconv.FormatInt(validUntil, 10)
}

// Admin returns the account that holds the seat.
func Admin() address {
	return admin
}

// Nonce returns the nonce the next approval must carry: the number of
// hand-overs so far.
func Nonce() int {
	return handOvers
}

// Notice returns the notice the admin set, or "" if none.
func Notice() string {
	return notice
}

// checkApproval panics unless the realm can take an approval of the admin
// with nonce and validUntil now. It looks at nothing a key signed, so a
// wallet learns of a refusal before signing anything.
func checkApproval(nonce int, validUntil int64) {
	if !qrcregistry.Has(admin) {
		panic("the admin has no commit in the registry, so nothing can hand the seat over: the admin must protect its account first")
	}
	if nonce != handOvers {
		panic("this approval carries nonce " + strconv.Itoa(nonce) + ", and the next approval must carry nonce " + strconv.Itoa(handOvers))
	}
	if now := time.Now().Unix(); now > validUntil {
		panic("this approval was valid until " + strconv.FormatInt(validUntil, 10) + ", and the block time is " + strconv.FormatInt(now, 10))
	}
	if keysLeft(admin) < 2 {
		panic("one unspent one-time key is left, kept for a renewal: the admin must renew its keys, then try again")
	}
}

// keysLeft returns the number of one-time keys of the current commit of
// account that were never spent, as the registry reports it. The account
// must hold a commit.
func keysLeft(account address) int {
	record := qrcregistry.Lookup(account)
	return qrc.Leaves(intField(record, "height")) - intField(record, "usedCount")
}

// intField returns the integer field name of the flat JSON object record,
// which Lookup writes. No value of that object can hold a quote, so the name
// between quotes is found only where the field is.
func intField(record, name string) int {
	key := `"` + name + `":`
	at := strings.Index(record, key)
	if at < 0 {
		panic("the registry reported no " + name)
	}
	digits := record[at+len(key):]
	end := 0
	for end < len(digits) && digits[end] >= '0' && digits[end] <= '9' {
		end++
	}
	n, err := strconv.Atoi(digits[:end])
	if err != nil {
		panic("the registry reported no " + name)
	}
	return n
}

// Render shows the seat: who holds it, the notice, and what each action
// takes. The realm has this one page, whatever the path.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Admin seat\n\n")
	b.WriteString("This realm has one admin. The usual key of the admin sets the notice below, ")
	b.WriteString("and only a one-time key of the admin, from the Quantum Recovery Commit ")
	b.WriteString("[registry](" + realmLink(registryPath, "") + "), can hand the seat to another account. ")
	b.WriteString("Whoever steals the usual key of the admin can change the notice, but not who the admin is.\n\n")

	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Admin | [" + admin.String() + "](" + realmLink(registryPath, admin.String()) + ") |\n")
	if qrcregistry.Has(admin) {
		b.WriteString("| One-time keys left | " + strconv.Itoa(keysLeft(admin)) + " |\n")
	} else {
		b.WriteString("| One-time keys left | none: the admin holds no commit, so nothing can hand the seat over |\n")
	}
	b.WriteString("| Nonce of the next hand-over | " + strconv.Itoa(handOvers) + " |\n\n")

	b.WriteString("## Notice\n\n")
	if notice == "" {
		b.WriteString("The admin has set no notice.\n\n")
	} else {
		// Indented, the notice shows as written: Markdown reads nothing in it.
		b.WriteString("    " + notice + "\n\n")
	}

	b.WriteString("## What each action takes\n\n")
	b.WriteString("| | Approved by | Sent by |\n|---|---|---|\n")
	b.WriteString("| SetNotice | the usual key of the admin | the admin |\n")
	b.WriteString("| HandOver | a one-time key of the admin | anyone: the approval says what it does |\n\n")
	b.WriteString("A one-time key approves a hand-over by signing, for this realm, a line such as\n\n")
	b.WriteString("    " + HandOverPayload("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 0, 1767225600) + "\n\n")
	b.WriteString("The nonce counts the hand-overs so far, and the last number is a time, in Unix seconds, ")
	b.WriteString("after which the approval is refused. The account handed the seat must hold a commit of its own, ")
	b.WriteString("so the seat stays behind a second key. This realm is an example built on the registry.\n")
	return b.String()
}

// canonical returns the address written in input, spelled as the chain
// writes it: in lower case, with the bech32 checksum. IsValid also accepts
// the bech32m checksum, under which the same address reads differently.
func canonical(input string) (address, bool) {
	hrp, data, err := bech32.DecodeToBase256(input)
	if err != nil || hrp != "g" || len(data) != 20 {
		return "", false
	}
	spelled, err := bech32.EncodeFromBase256(hrp, data)
	if err != nil {
		return "", false
	}
	return address(spelled), true
}

// realmLink returns the link to a page of the realm at pkgPath on gnoweb.
func realmLink(pkgPath, page string) string {
	link := "/" + strings.TrimPrefix(pkgPath, "gno.land/")
	if page != "" {
		link += ":" + page
	}
	return link
}
