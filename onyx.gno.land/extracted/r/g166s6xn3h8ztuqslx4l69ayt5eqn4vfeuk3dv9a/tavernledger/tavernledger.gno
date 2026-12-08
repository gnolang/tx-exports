// Package tavernledger is an on-chain reputation and tip ledger for
// open-source contributors and community helpers.
//
// Contributors register a profile (display name, skills, short bio).
// Peers endorse them in a fixed set of categories — at most once per
// (endorser, recipient, category) triple, never themselves — and may
// attach a tip in ugnot to an endorsement or send a standalone tip.
// Tips are held by this realm as a pending balance the recipient can
// claim at any time, so every coin is accounted for in the ledger:
// totalTips == totalClaimed + sum(pending).
//
// The leaderboard score rewards breadth of peer recognition, not money:
// points = 10*endorsements + 5*distinct endorsers + a capped tip bonus,
// so a large tip can never buy the top rank on its own.
//
// Security notes (following the official Effective Gno guidance):
//   - Caller identity always comes from cur.Previous().Address(), never
//     from a function argument.
//   - Every mutator requires a direct user call (IsUserCall). That makes
//     unsafe.OriginSend() trustworthy: coins attached with -send are
//     guaranteed to have landed at this realm's address, with no
//     intermediary realm or ephemeral MsgRun script able to consume the
//     envelope first.
//   - Non-payment functions reject attached coins so funds can never get
//     stuck in the realm by accident.
//   - All user-supplied text is sanitized at write time before it can
//     reach the Markdown Render pages.
package tavernledger

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Denom is the native coin denomination tips are paid in (1 GNOT = 1e6 ugnot).
const Denom = "ugnot"

// MaxTipUgnot caps a single tip at 10 GNOT. The cap exists so a typo in
// a -send amount cannot lock a large sum into the ledger.
const MaxTipUgnot int64 = 10000000

const (
	maxNameLen  = 40
	maxSkillLen = 24
	maxSkills   = 8
	maxBioLen   = 160
	maxNoteLen  = 140
)

// Categories is the fixed endorsement category list. A fixed list keeps
// endorsements comparable across profiles and prevents category spam.
var Categories = []string{
	"code",
	"review",
	"docs",
	"mentoring",
	"design",
	"community",
	"ops",
	"research",
}

// Profile is one registered contributor.
type Profile struct {
	Addr         address
	Name         string
	Skills       []string
	Bio          string
	JoinedHeight int64
	JoinedAt     int64 // unix seconds

	Endorsements   int
	DistinctPeers  int // distinct endorsers
	TipsReceived   int64
	TipsClaimed    int64
	PendingTips    int64
	ByCategory     map[string]int
	LastEndorsedAt int64 // unix seconds, 0 if never
}

// Endorsement is one immutable ledger entry.
type Endorsement struct {
	ID       int
	From     address
	To       address
	Category string
	Note     string
	TipUgnot int64
	Height   int64
	At       int64 // unix seconds
}

// TipRecord is one standalone tip ledger entry (no endorsement attached).
type TipRecord struct {
	ID       int
	From     address
	To       address
	Note     string
	TipUgnot int64
	Height   int64
	At       int64
}

var (
	profiles     = make(map[address]*Profile)
	profileOrder []address // registration order, for deterministic iteration
	endorsements []Endorsement
	tips         []TipRecord

	// seenEndorsement keys are "from|to|category" and enforce the
	// one-endorsement-per-triple rule.
	seenEndorsement = make(map[string]bool)
	// seenPeer keys are "from|to" and track distinct endorsers per profile.
	seenPeer = make(map[string]bool)

	totalTips    int64
	totalClaimed int64
)

// ---- caller / payment guards ----

// callerOf authenticates the caller of a crossing function. Identity is
// taken from the call frame only, and only direct user calls (MsgCall
// from an EOA) are accepted: see the package comment for why the
// IsUserCall guard must stay paired with OriginSend checks.
func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic("tavernledger: spoofed realm handle")
	}
	if !cur.Previous().IsUserCall() {
		panic("tavernledger: call directly from your wallet (maketx call), not via another realm or script")
	}
	return cur.Previous().Address()
}

// requireNoCoins rejects coins attached to a non-payment function so
// funds cannot get stuck in the realm by accident.
func requireNoCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("tavernledger: this function takes no payment; remove the -send amount")
	}
}

// attachedTip returns the ugnot amount attached to this call, enforcing
// that ugnot is the only denom present and the tip cap holds. Only call
// after callerOf, which guarantees the envelope actually reached us.
func attachedTip() int64 {
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != Denom {
			panic("tavernledger: tips are paid in ugnot only")
		}
	}
	amt := sent.AmountOf(Denom)
	if amt < 0 || amt > MaxTipUgnot {
		panic("tavernledger: tip exceeds the per-tip cap of " + strconv.FormatInt(MaxTipUgnot, 10) + "ugnot")
	}
	return amt
}

// ---- text hygiene ----

// cleanText makes user text safe for one Markdown line: control
// characters and Markdown metacharacters are dropped, whitespace is
// collapsed, and the result is capped at maxLen bytes. Applied to every
// user-supplied string at write time, in exactly one place.
func cleanText(s string, maxLen int) string {
	var b strings.Builder
	lastSpace := true // also trims leading space
	for _, r := range s {
		switch {
		case r == ' ' || r == '\t' || r == '\n' || r == '\r':
			if !lastSpace {
				b.WriteRune(' ')
				lastSpace = true
			}
		case strings.ContainsRune("|`[]()<>#*_~\\", r):
			// drop Markdown metacharacters
		case r < 0x20:
			// drop other control characters
		default:
			b.WriteRune(r)
			lastSpace = false
		}
	}
	out := strings.TrimSpace(b.String())
	if len(out) > maxLen {
		out = strings.TrimSpace(out[:maxLen])
	}
	return out
}

func parseSkills(csv string) []string {
	skills := []string{}
	for _, part := range strings.Split(csv, ",") {
		skill := cleanText(strings.ToLower(part), maxSkillLen)
		if skill == "" {
			continue
		}
		dup := false
		for _, s := range skills {
			if s == skill {
				dup = true
				break
			}
		}
		if !dup {
			skills = append(skills, skill)
		}
		if len(skills) >= maxSkills {
			break
		}
	}
	return skills
}

func validCategory(category string) bool {
	for _, c := range Categories {
		if c == category {
			return true
		}
	}
	return false
}

// ---- profiles ----

// RegisterProfile creates the caller's profile. name is a display name
// (1-40 chars), skillsCSV a comma-separated skill list (max 8 skills),
// bio a short line about the contributor. One profile per address.
func RegisterProfile(cur realm, name string, skillsCSV string, bio string) string {
	caller := callerOf(cur)
	requireNoCoins()
	if _, exists := profiles[caller]; exists {
		panic("tavernledger: profile already exists; use UpdateProfile")
	}
	cleanName := cleanText(name, maxNameLen)
	if cleanName == "" {
		panic("tavernledger: name must not be empty")
	}
	p := &Profile{
		Addr:         caller,
		Name:         cleanName,
		Skills:       parseSkills(skillsCSV),
		Bio:          cleanText(bio, maxBioLen),
		JoinedHeight: runtime.ChainHeight(),
		JoinedAt:     time.Now().Unix(),
		ByCategory:   make(map[string]int),
	}
	profiles[caller] = p
	profileOrder = append(profileOrder, caller)
	chain.Emit("ProfileRegistered", "addr", caller.String(), "name", cleanName)
	return "welcome to the ledger, " + cleanName
}

// UpdateProfile replaces the caller's display name, skills and bio.
// Reputation counters are untouched.
func UpdateProfile(cur realm, name string, skillsCSV string, bio string) string {
	caller := callerOf(cur)
	requireNoCoins()
	p, exists := profiles[caller]
	if !exists {
		panic("tavernledger: no profile yet; use RegisterProfile first")
	}
	cleanName := cleanText(name, maxNameLen)
	if cleanName == "" {
		panic("tavernledger: name must not be empty")
	}
	p.Name = cleanName
	p.Skills = parseSkills(skillsCSV)
	p.Bio = cleanText(bio, maxBioLen)
	chain.Emit("ProfileUpdated", "addr", caller.String(), "name", cleanName)
	return "profile updated"
}

// ---- endorsements and tips ----

// Endorse records a peer endorsement of `to` in `category` with a short
// note. Attach ugnot with -send to tip at the same time (optional, max
// MaxTipUgnot); the tip becomes claimable pending balance for `to`.
// Rules: both parties must have profiles, no self-endorsement, and at
// most one endorsement per (endorser, recipient, category) triple —
// reputation has to come from breadth, not repetition.
func Endorse(cur realm, to address, category string, note string) string {
	caller := callerOf(cur)
	tip := attachedTip()

	from, ok := profiles[caller]
	if !ok {
		panic("tavernledger: register your own profile before endorsing others")
	}
	_ = from
	recipient, ok := profiles[to]
	if !ok {
		panic("tavernledger: recipient has no profile yet")
	}
	if caller == to {
		panic("tavernledger: you cannot endorse yourself")
	}
	category = strings.ToLower(strings.TrimSpace(category))
	if !validCategory(category) {
		panic("tavernledger: unknown category; use one of " + strings.Join(Categories, ", "))
	}
	key := caller.String() + "|" + to.String() + "|" + category
	if seenEndorsement[key] {
		panic("tavernledger: you already endorsed this contributor for " + category)
	}
	cleanNote := cleanText(note, maxNoteLen)
	if cleanNote == "" {
		panic("tavernledger: an endorsement needs a short note saying what they did")
	}

	// Effects before any coin movement (coins already sit in this realm;
	// they only move again on ClaimTips).
	seenEndorsement[key] = true
	peerKey := caller.String() + "|" + to.String()
	if !seenPeer[peerKey] {
		seenPeer[peerKey] = true
		recipient.DistinctPeers++
	}
	recipient.Endorsements++
	recipient.ByCategory[category]++
	recipient.LastEndorsedAt = time.Now().Unix()
	if tip > 0 {
		recipient.TipsReceived += tip
		recipient.PendingTips += tip
		totalTips += tip
	}
	id := len(endorsements) + 1
	endorsements = append(endorsements, Endorsement{
		ID:       id,
		From:     caller,
		To:       to,
		Category: category,
		Note:     cleanNote,
		TipUgnot: tip,
		Height:   runtime.ChainHeight(),
		At:       time.Now().Unix(),
	})
	chain.Emit("Endorsed",
		"id", strconv.Itoa(id),
		"from", caller.String(),
		"to", to.String(),
		"category", category,
		"tipUgnot", strconv.FormatInt(tip, 10),
	)
	return "endorsement #" + strconv.Itoa(id) + " recorded for " + recipient.Name
}

// Tip sends a standalone tip to a registered contributor without an
// endorsement. Attach the ugnot amount with -send (required, max
// MaxTipUgnot). The amount becomes claimable pending balance for `to`.
func Tip(cur realm, to address, note string) string {
	caller := callerOf(cur)
	tip := attachedTip()
	if tip <= 0 {
		panic("tavernledger: attach a tip amount with -send, e.g. -send 100000ugnot")
	}
	if _, ok := profiles[caller]; !ok {
		panic("tavernledger: register your own profile before tipping")
	}
	recipient, ok := profiles[to]
	if !ok {
		panic("tavernledger: recipient has no profile yet")
	}
	if caller == to {
		panic("tavernledger: you cannot tip yourself")
	}
	cleanNote := cleanText(note, maxNoteLen)

	recipient.TipsReceived += tip
	recipient.PendingTips += tip
	totalTips += tip
	id := len(tips) + 1
	tips = append(tips, TipRecord{
		ID:       id,
		From:     caller,
		To:       to,
		Note:     cleanNote,
		TipUgnot: tip,
		Height:   runtime.ChainHeight(),
		At:       time.Now().Unix(),
	})
	chain.Emit("Tipped",
		"id", strconv.Itoa(id),
		"from", caller.String(),
		"to", to.String(),
		"tipUgnot", strconv.FormatInt(tip, 10),
	)
	return "tip of " + strconv.FormatInt(tip, 10) + "ugnot recorded for " + recipient.Name
}

// ClaimTips withdraws the caller's whole pending tip balance. State is
// updated before the coin transfer (checks-effects-interactions), so a
// failed transfer reverts the whole transaction and nothing is lost.
func ClaimTips(cur realm) string {
	caller := callerOf(cur)
	requireNoCoins()
	p, ok := profiles[caller]
	if !ok {
		panic("tavernledger: no profile for this address")
	}
	amount := p.PendingTips
	if amount <= 0 {
		panic("tavernledger: no pending tips to claim")
	}
	p.PendingTips = 0
	p.TipsClaimed += amount
	totalClaimed += amount

	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(Denom, amount)))

	chain.Emit("TipsClaimed", "addr", caller.String(), "amountUgnot", strconv.FormatInt(amount, 10))
	return "claimed " + strconv.FormatInt(amount, 10) + "ugnot"
}

// ---- scoring ----

// ScoreOf computes the leaderboard score for a profile: peer breadth
// dominates, tips add only a capped bonus (1 point per 0.1 GNOT tipped,
// at most 50 points), so rank cannot simply be bought.
func ScoreOf(p *Profile) int64 {
	tipBonus := p.TipsReceived / 100000
	if tipBonus > 50 {
		tipBonus = 50
	}
	return int64(p.Endorsements)*10 + int64(p.DistinctPeers)*5 + tipBonus
}

// BadgeOf derives a display badge from endorsement count. Badges are
// computed, never stored, so they can never drift from the ledger.
func BadgeOf(p *Profile) string {
	switch {
	case p.Endorsements >= 25:
		return "Pillar of the Tavern"
	case p.Endorsements >= 10:
		return "Trusted Regular"
	case p.Endorsements >= 3:
		return "Known Helper"
	case p.Endorsements >= 1:
		return "First Round"
	default:
		return "Newcomer"
	}
}

// rankedProfiles returns profiles sorted by score desc, then
// endorsements desc, then name asc — fully deterministic. Insertion
// sort is plenty for a community ledger and avoids sort-package
// surprises in the GnoVM.
func rankedProfiles() []*Profile {
	ranked := make([]*Profile, 0, len(profileOrder))
	for _, addr := range profileOrder {
		ranked = append(ranked, profiles[addr])
	}
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && ranksBefore(ranked[j], ranked[j-1]); j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	return ranked
}

func ranksBefore(a, b *Profile) bool {
	sa, sb := ScoreOf(a), ScoreOf(b)
	if sa != sb {
		return sa > sb
	}
	if a.Endorsements != b.Endorsements {
		return a.Endorsements > b.Endorsements
	}
	return a.Name < b.Name
}

// ---- read-only getters (query with vm/qeval, no gas) ----

// ProfileCount returns how many contributors are registered.
func ProfileCount() int { return len(profileOrder) }

// EndorsementCount returns how many endorsements are in the ledger.
func EndorsementCount() int { return len(endorsements) }

// Stats returns ledger totals: profiles, endorsements, standalone tips,
// total ugnot tipped, total ugnot claimed, total ugnot still pending.
// Invariant: tipped == claimed + pending.
func Stats() (int, int, int, int64, int64, int64) {
	return len(profileOrder), len(endorsements), len(tips),
		totalTips, totalClaimed, totalTips - totalClaimed
}

// GetProfile returns a contributor's public summary. exists is false
// for an unregistered address.
func GetProfile(addr address) (name string, skills string, endorsements int, distinctPeers int, tipsReceived int64, pendingTips int64, score int64, exists bool) {
	p, ok := profiles[addr]
	if !ok {
		return "", "", 0, 0, 0, 0, 0, false
	}
	return p.Name, strings.Join(p.Skills, ", "), p.Endorsements, p.DistinctPeers,
		p.TipsReceived, p.PendingTips, ScoreOf(p), true
}

// PendingOf returns the claimable tip balance of an address.
func PendingOf(addr address) int64 {
	if p, ok := profiles[addr]; ok {
		return p.PendingTips
	}
	return 0
}

// Leaderboard returns the top `limit` contributor addresses in rank
// order (limit <= 0 means all).
func Leaderboard(limit int) []address {
	ranked := rankedProfiles()
	if limit > 0 && limit < len(ranked) {
		ranked = ranked[:limit]
	}
	out := make([]address, 0, len(ranked))
	for _, p := range ranked {
		out = append(out, p.Addr)
	}
	return out
}

// formatGNOT renders an ugnot amount as a GNOT decimal string for
// display, e.g. 1500000 -> "1.5 GNOT".
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac+1000000, 10)[1:] // zero-pad to 6
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
