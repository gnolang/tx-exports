package cachet

import (
	"chain"
	"strings"

	"gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim"
)

// Key tiers, strongest first.
const (
	TierDNSSEC    = "dnssec"    // proven from the DNS root (planned)
	TierSeeded    = "seeded"    // added by the admin from public DNS
	TierWitnessed = "witnessed" // proposed with a bond, unchallenged for a window
)

// Key statuses.
const (
	KeyPending  = "pending"
	KeyActive   = "active"
	KeyDisputed = "disputed"
	KeyRevoked  = "revoked"
)

const (
	// ProposalBond is locked by ProposeKey and by DisputeKey.
	ProposalBond int64 = 1_000_000 // 1 GNOT
	// WitnessWindow is how long a proposed key waits before it can be activated.
	WitnessWindow int64 = 24 * 60 * 60 // seconds
)

// KeyEntry is one DKIM key in the registry. The key is stored parsed, so a
// verification does not pay to decode it again.
type KeyEntry struct {
	Domain     string
	Selector   string
	TXT        string // the TXT record as proposed, kept for anyone to compare with DNS
	Tier       string
	Status     string
	Proposer   address
	Bond       int64
	Disputer   address
	ProposedAt int64
	ActiveAt   int64
	Uses       int

	keyType string
	bits    int
	n, e    []byte
	ed      []byte
	strict  bool
}

func keyID(domain, selector string) string {
	return strings.ToLower(domain) + "/" + strings.ToLower(selector)
}

func newKeyEntry(domain, selector, txt string) *KeyEntry {
	domain, selector = strings.ToLower(strings.TrimSpace(domain)), strings.ToLower(strings.TrimSpace(selector))
	if !validDomain(domain) {
		panic("invalid domain")
	}
	if !validSelector(selector) {
		panic("invalid selector")
	}
	if len(txt) > 2048 {
		panic("key record too long")
	}
	pk, err := dkim.ParseKeyRecord(txt)
	if err != nil {
		panic(err.Error())
	}
	if pk.Revoked {
		panic("key record is revoked (empty p=)")
	}
	if pk.KeyType == dkim.KeyRSA && (pk.Bits() < dkim.MinRSABits || pk.Bits() > dkim.MaxRSABits) {
		panic("RSA key size not accepted")
	}
	return &KeyEntry{
		Domain: domain, Selector: selector, TXT: txt,
		keyType: pk.KeyType, bits: pk.Bits(), n: pk.N, e: pk.E, ed: pk.Ed25519, strict: pk.Strict,
	}
}

func validDomain(d string) bool {
	if len(d) < 3 || len(d) > 253 || !strings.Contains(d, ".") || d[0] == '.' || d[len(d)-1] == '.' {
		return false
	}
	for i := 0; i < len(d); i++ {
		c := d[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '.') {
			return false
		}
	}
	return !strings.Contains(d, "..")
}

// KeyType returns "rsa" or "ed25519"; Bits the key size.
func (k *KeyEntry) KeyType() string { return k.keyType }
func (k *KeyEntry) Bits() int       { return k.bits }

// DigCommand is the command anyone can run to compare the key with DNS.
func (k *KeyEntry) DigCommand() string {
	return "dig TXT " + k.Selector + "._domainkey." + k.Domain + " +short"
}

func getKey(domain, selector string) *KeyEntry {
	v := keys.Get(keyID(domain, selector))
	if v == nil {
		return nil
	}
	return v.(*KeyEntry)
}

// validSelector accepts what DNS allows in a selector: dot-separated labels of
// letters, digits, '-' and '_'. Anything else could break the Markdown pages.
func validSelector(s string) bool {
	if s == "" || len(s) > 63 || s[0] == '.' || s[len(s)-1] == '.' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == '.') {
			return false
		}
	}
	return true
}

// hasAdminKey reports whether domain, a parent of it or a subdomain of it has
// a seeded or DNSSEC key that is not revoked. Such a domain is managed from
// DNS: nobody may add a witnessed key in its tree, or an unwatched proposal
// could start forging its mail (a parent key signs for every subdomain, and a
// subdomain badge passes HasDomain for the parent).
func hasAdminKey(domain string) bool {
	found := false
	keys.Iterate("", "", func(_ string, v any) bool {
		k := v.(*KeyEntry)
		if k.Status == KeyRevoked || (k.Tier != TierSeeded && k.Tier != TierDNSSEC) {
			return false
		}
		d := k.Domain
		found = d == domain || strings.HasSuffix(domain, "."+d) || strings.HasSuffix(d, "."+domain)
		return found
	})
	return found
}

// KeyTier returns the tier of an active key ("domain/selector", as
// VerifyHeaders returns it), or "" if it is unknown or not active. Realms
// that move funds on a proof should accept only "seeded" and "dnssec".
func KeyTier(key string) string {
	v := keys.Get(strings.ToLower(key))
	if v == nil || v.(*KeyEntry).Status != KeyActive {
		return ""
	}
	return v.(*KeyEntry).Tier
}

func mustKey(domain, selector string) *KeyEntry {
	k := getKey(domain, selector)
	if k == nil {
		panic("unknown key " + keyID(domain, selector))
	}
	return k
}

// lookupActive is the dkim.KeyLookup used by every verification.
func lookupActive(domain, selector string) (*dkim.PublicKey, bool) {
	k := getKey(domain, selector)
	if k == nil || k.Status != KeyActive {
		return nil, false
	}
	return &dkim.PublicKey{KeyType: k.keyType, N: k.n, E: k.e, Ed25519: k.ed, Strict: k.strict}, true
}

func putKey(k *KeyEntry) {
	if !keys.Has(keyID(k.Domain, k.Selector)) {
		stats.Keys++
	}
	keys.Set(keyID(k.Domain, k.Selector), k)
}

// ---------------------------------------------------------------- admin keys

// SeedKey adds a key the admin copied from public DNS. It is active at once,
// with tier "seeded". Anyone can re-check it with the key's dig command.
func SeedKey(cur realm, domain, selector, txt string) {
	assertCurrent(cur)
	assertAdmin(cur)
	seed(domain, selector, txt, cur.Previous().Address())
}

func seed(domain, selector, txt string, by address) {
	k := newKeyEntry(domain, selector, txt)
	if old := getKey(k.Domain, k.Selector); old != nil && old.Status != KeyRevoked {
		panic("key already registered")
	}
	k.Tier, k.Status, k.Proposer = TierSeeded, KeyActive, by
	k.ProposedAt, k.ActiveAt = now(), now()
	putKey(k)
	chain.Emit("KeyActivated", "key", keyID(k.Domain, k.Selector), "tier", k.Tier)
}

// RevokeKey takes a key out of use, for rotation or compromise. Badges
// already issued keep a record of the key and tier they used.
func RevokeKey(cur realm, domain, selector string) {
	assertCurrent(cur)
	assertAdmin(cur)
	k := mustKey(domain, selector)
	k.Status = KeyRevoked
	chain.Emit("KeyRevoked", "key", keyID(k.Domain, k.Selector))
	record("key", "revoked "+keyID(k.Domain, k.Selector))
}

// ---------------------------------------------------------------- witnessed keys

// ProposeKey adds a key anyone can vouch for. Send exactly ProposalBond
// ugnot. The key stays pending for WitnessWindow; if nobody disputes it,
// ActivateKey makes it active with tier "witnessed" and returns the bond.
func ProposeKey(cur realm, domain, selector, txt string) {
	assertCurrent(cur)
	if received(cur) != ProposalBond {
		panic("send exactly the proposal bond: 1000000ugnot")
	}
	k := newKeyEntry(domain, selector, txt)
	if old := getKey(k.Domain, k.Selector); old != nil && old.Status != KeyRevoked {
		panic("key already registered")
	}
	if hasAdminKey(k.Domain) {
		panic(k.Domain + " or a domain above or below it has keys seeded from DNS; ask the registry admin to add this selector")
	}
	k.Tier, k.Status = TierWitnessed, KeyPending
	k.Proposer, k.Bond, k.ProposedAt = cur.Previous().Address(), ProposalBond, now()
	putKey(k)
	chain.Emit("KeyProposed", "key", keyID(k.Domain, k.Selector), "proposer", k.Proposer.String())
	record("key", "proposed "+keyID(k.Domain, k.Selector))
}

// DisputeKey challenges a pending key. Send exactly ProposalBond ugnot. The
// admin then resolves it and the winner takes both bonds.
func DisputeKey(cur realm, domain, selector string) {
	assertCurrent(cur)
	if received(cur) != ProposalBond {
		panic("send exactly the dispute bond: 1000000ugnot")
	}
	k := mustKey(domain, selector)
	if k.Status != KeyPending {
		panic("only pending keys can be disputed")
	}
	k.Status, k.Disputer = KeyDisputed, cur.Previous().Address()
	chain.Emit("KeyDisputed", "key", keyID(k.Domain, k.Selector), "disputer", k.Disputer.String())
	record("key", "disputed "+keyID(k.Domain, k.Selector))
}

// ResolveDispute settles a disputed key. If keyIsValid, the key becomes
// active and the proposer receives both bonds; otherwise it is revoked and
// the disputer receives both.
func ResolveDispute(cur realm, domain, selector string, keyIsValid bool) {
	assertCurrent(cur)
	assertAdmin(cur)
	k := mustKey(domain, selector)
	if k.Status != KeyDisputed {
		panic("key is not disputed")
	}
	winner := k.Disputer
	if keyIsValid {
		k.Status, k.ActiveAt, winner = KeyActive, now(), k.Proposer
	} else {
		k.Status = KeyRevoked
	}
	k.Bond = 0
	pay(cur, winner, 2*ProposalBond)
	chain.Emit("KeyResolved", "key", keyID(k.Domain, k.Selector), "status", k.Status)
}

// ActivateKey activates a pending key once WitnessWindow has passed. Anyone
// may call it; the bond goes back to the proposer.
func ActivateKey(cur realm, domain, selector string) {
	assertCurrent(cur)
	k := mustKey(domain, selector)
	if k.Status != KeyPending {
		panic("key is not pending")
	}
	if now() < k.ProposedAt+WitnessWindow {
		panic("witness window still open")
	}
	k.Status, k.ActiveAt = KeyActive, now()
	bond := k.Bond
	k.Bond = 0
	pay(cur, k.Proposer, bond)
	chain.Emit("KeyActivated", "key", keyID(k.Domain, k.Selector), "tier", k.Tier)
	record("key", "activated "+keyID(k.Domain, k.Selector))
}
