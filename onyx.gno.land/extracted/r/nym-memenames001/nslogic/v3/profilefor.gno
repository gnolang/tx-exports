package nslogic

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/ed25519"
	"crypto/sha256"
	"strconv"
	"time"

	"gno.land/r/nym-memenames001/nsdata/v1"
	"gno.land/r/nym-memenames001/nsreserve/v1"
)

/*
SET PROFILE FOR A FREE HOLDER, PAID BY THE PROJECT (audit S-4, 2026-12-03).

A free name's holder minted it with a voucher and may hold no GNOT after
that: editing the profile was a paid transaction they could not send. Here
the GRANTER sends it and pays, for the four profile fields of a FREE name
and nothing else.

TWO KEYS, NOT ONE. The granter is a warm key on a server; if it alone could
write profiles, a stolen granter would rewrite every free holder's website
link into a phishing page. So the exact values must also carry a VOUCHER
from the mint approver (the ed25519 key nsreserve already holds, read with
nsreserve.VoucherKey), which our worker signs only after the holder's fresh
X sign-in: this name, this wallet, THESE four values (a digest), requested
at this second, valid until that one. Forging an edit takes both keys.

WHAT IT CANNOT DO. Touch a paid name (the owner pays their own way), any
field but the four (no `ref`, no pay addresses, no SetNameField), a name
whose owner is not the wallet in the voucher, an expired name, or the same
voucher twice: each name keeps the request time of its last edit in
`_profat` (a reserved key no holder can write) and only a later one is
accepted, so an old voucher cannot roll a profile back. The granter's day is
capped by the same number as its reservations (nsreserve.DailyCap), and
recovery's quarantine and a restore window close it like every giveaway.

Clearing the voucher key (nsreserve.ClearVoucherKey) or the granter
(SetGranter "") stops it at once.
*/

const (
	keyProfileAt     = "_profat"     // name extra: request time of the last granter-paid edit
	profileVoucherV  = "mns-profile-v1"
	maxProfileSecs   = int64(24 * 3600) // a profile voucher lives a day at most
	maxProfileAge    = int64(24 * 3600) // and was requested in the last day
	maxProfileSkew   = int64(5 * 60)
)

// logicPath is this realm's own package path, read once at deploy: it goes
// into every profile voucher, so one signed for another chain or another
// logic generation is worth nothing here.
var logicPath string

func init() { logicPath = unsafe.CurrentRealm().PkgPath() }

// The granter's profile edits today, held to nsreserve's daily cap. Lost on
// a logic swap, which costs one day's count and nothing else.
var (
	profileDay   int64
	profileCount int
)

// ProfileDigest is the hex sha256 of the four values, each prefixed by its
// byte length, so no value can borrow bytes from its neighbour.
func ProfileDigest(displayName, bio, website, avatar string) string {
	s := ""
	for _, f := range []string{displayName, bio, website, avatar} {
		s += strconv.Itoa(len(f)) + ":" + f
	}
	sum := sha256.Sum256([]byte(s))
	const hx = "0123456789abcdef"
	out := make([]byte, 0, 64)
	for _, b := range sum {
		out = append(out, hx[b>>4], hx[b&15])
	}
	return string(out)
}

// ProfileMessage is the exact text the mint approver signs for SetProfileFor.
func ProfileMessage(label, domainLabel string, holder address, digest string, requestedAt, validUntil int64) string {
	return profileVoucherV + "\n" + runtime.ChainID() + "\n" + logicPath + "\n" +
		domainLabel + "*" + label + "\n" + holder.String() + "\n" + digest + "\n" +
		strconv.FormatInt(requestedAt, 10) + "\n" + strconv.FormatInt(validUntil, 10)
}

func profilesToday(now int64) int {
	if now/86400 != profileDay {
		return 0
	}
	return profileCount
}

// ProfileForRefusal is why SetProfileFor would refuse these values right
// now, or "". For the worker, before it spends the granter's gas.
func ProfileForRefusal(label, domainLabel string, holder address, displayName, bio, website, avatar string, requestedAt, validUntil int64, sig string) string {
	now := time.Now().Unix()
	if st, _ := readRestoreState(nsdata.GetGlobal(keyRestore), now); st == "open" {
		return "the registry is being restored"
	}
	if nsdata.IsPaused() {
		return "the registry is paused"
	}
	if q := nsdata.QuarantineUntil(); now < q {
		return "recovery has quarantined giveaways until unix " + strconv.FormatInt(q, 10)
	}
	if !nsdata.NameExists(label, domainLabel) || nsdata.GetNameOwner(label, domainLabel) != holder {
		return "restricted to name owner"
	}
	if _, _, _, _, _, paid := nsdata.GetNameInfo(label, domainLabel); paid {
		return label + "*" + domainLabel + " is a paid name; its owner sets the profile with SetProfile"
	}
	if !nsdata.IsNameValid(label, domainLabel) {
		return "this name has expired"
	}
	if now > validUntil {
		return "this voucher has expired; ask for a new one"
	}
	if validUntil > now+maxProfileSecs {
		return "a profile voucher is valid for at most 24 hours"
	}
	if requestedAt > now+maxProfileSkew {
		return "voucher requested in the future"
	}
	if now-requestedAt > maxProfileAge {
		return "this voucher was requested more than a day ago"
	}
	if last := nsdata.GetNameExtra(label, domainLabel, keyProfileAt); last != "" {
		if at, err := strconv.ParseInt(last, 10, 64); err == nil && requestedAt <= at {
			return "a newer profile edit was already written"
		}
	}
	if profilesToday(now) >= nsreserve.DailyCap() {
		return "today's free profile edits are all used; try tomorrow"
	}
	key, ok := unhexStr(nsreserve.VoucherKey())
	if !ok || len(key) != 32 {
		return "free profile edits are off: no mint approver is set"
	}
	rawSig, ok := unhexStr(sig)
	if !ok || len(rawSig) != 64 {
		return "a voucher signature is 128 lowercase hex characters"
	}
	msg := ProfileMessage(label, domainLabel, holder, ProfileDigest(displayName, bio, website, avatar), requestedAt, validUntil)
	if !ed25519.Verify([]byte(key), []byte(msg), []byte(rawSig)) {
		return "this voucher was not signed for this wallet, this name and these values"
	}
	return ""
}

/*
SetProfileFor writes the four profile fields of a free name on its holder's
behalf. GRANTER (or admin) only; the granter pays. The holder's consent is
the mint approver's voucher over the exact values (see above).
*/
func SetProfileFor(cur realm, label, domainLabel string, holder address, displayName, bio, website, avatar string, requestedAt, validUntil int64, sig string) {
	assertNoSend(cur)
	assertMayGrant(cur)
	if r := ProfileForRefusal(label, domainLabel, holder, displayName, bio, website, avatar, requestedAt, validUntil, sig); r != "" {
		panic("nslogic: " + r)
	}
	now := time.Now().Unix()
	if d := now / 86400; d != profileDay {
		profileDay, profileCount = d, 0
	}
	profileCount++
	setExtra(cur, label, domainLabel, keyProfileAt, strconv.FormatInt(requestedAt, 10))
	setExtra(cur, label, domainLabel, keyDisplayName, displayName)
	setExtra(cur, label, domainLabel, keyBio, bio)
	setExtra(cur, label, domainLabel, keyWebsite, website)
	setExtra(cur, label, domainLabel, keyAvatar, avatar)
	chain.Emit("ProfileSetFor", "tid", label+"*"+domainLabel, "holder", holder.String(),
		"by", cur.Previous().Address().String(), "requested", strconv.FormatInt(requestedAt, 10))
}

// unhexStr: lowercase hex to raw bytes, or false.
func unhexStr(s string) (string, bool) {
	if len(s)%2 != 0 {
		return "", false
	}
	out := make([]byte, len(s)/2)
	for i := 0; i < len(s); i += 2 {
		hi, ok1 := nib(s[i])
		lo, ok2 := nib(s[i+1])
		if !ok1 || !ok2 {
			return "", false
		}
		out[i/2] = hi<<4 | lo
	}
	return string(out), true
}

func nib(c byte) (byte, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	}
	return 0, false
}
