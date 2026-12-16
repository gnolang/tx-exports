// Package selo implements the Seal of Powers.
//
// Who can drain this realm? The seal answers, and records forever who answered
// wrong.
//
// Every realm declares, on chain, who controls it: who holds admin powers, who
// can move funds out, whether the code can still change. Anyone can contest a
// declaration by pointing at the published source that contradicts it. The
// declarer has a window to rebut. Silence settles the contest against them, and
// the seal is marked broken, permanently.
//
// There is no judge and no admin key in this realm. Nobody can delete a seal,
// clear a broken one, or decide a contest by hand: the chain height does it.
// A registry that asks who can rug you has no business holding that power
// itself.
package selo

import (
	"chain/runtime"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Seal status.
const (
	StatusDeclared  = "declared"  // a live declaration, no open contest
	StatusContested = "contested" // a contest is open, waiting on the declarer
	StatusBroken    = "broken"    // a contest settled against the declaration
)

// RebuttalWindow is how long the declarer has to answer a contest. One day, so
// an honest declarer who went to sleep does not lose the seal, and a declarer
// who vanished does.
//
// It is measured in block time, not in blocks. A block count would be a
// different amount of time on every chain: the Onyx testnet produces a block
// about every 3.4 seconds, so the 43200 blocks this realm used to wait came out
// at 40 hours, not the day the comment promised. Block time comes from the same
// consensus the rest of the state does, so it is just as hard to forge and it
// means the same thing everywhere.
const RebuttalWindow = 24 * time.Hour

// Seal is one realm's public declaration of who controls it.
type Seal struct {
	Target      string  // realm path the declaration is about
	Declarer    address // who signed the declaration
	Admin       string  // who holds admin powers, as declared
	CanWithdraw string  // who can move funds out, as declared
	Upgradable  bool    // whether the declarer claims the code can still change
	Status      string
	DeclaredAt  int64     // block height, kept as provenance
	Contests    []Contest // every contest ever opened, kept forever
}

// Contest is a claim that a declaration is false. Nothing here is ever deleted:
// a rebutted contest stays visible, and so does the rebuttal.
type Contest struct {
	Challenger    address
	Evidence      string // the function or line in the published source that contradicts the declaration
	OpenedAtBlock int64  // block height, kept as provenance
	OpenedAt      int64  // block time the contest was opened, unix seconds
	Deadline      int64  // block time the rebuttal window closes, unix seconds
	Rebuttal      string // the declarer's answer, empty while unanswered
	Outcome       string // "open", "rebutted" or "sustained"
}

// Contest outcomes.
const (
	OutcomeOpen      = "open"
	OutcomeRebutted  = "rebutted"
	OutcomeSustained = "sustained"
)

var (
	seals = avl.NewTree() // target path -> *Seal

	// selfPath is where this realm was actually deployed, learned from the
	// first write that crosses into it. Render has no realm parameter to read
	// it from, and reading it off the call stack would mean the unsafe
	// package, which this realm does not import.
	selfPath string
)

// Register publishes a declaration for a realm path. A seal is never silently
// overwritten: the whole point is that a declaration carries a permanent
// consequence, so a second one would let a declarer escape the first.
func Register(cur realm, target, admin, canWithdraw string, upgradable bool) {
	rememberSelf(cur)
	target = strings.TrimSpace(target)
	if target == "" {
		panic("selo: target realm path is empty")
	}
	if seals.Has(target) {
		panic("selo: this realm already has a seal: " + target)
	}
	seals.Set(target, &Seal{
		Target:      target,
		Declarer:    cur.Previous().Address(),
		Admin:       strings.TrimSpace(admin),
		CanWithdraw: strings.TrimSpace(canWithdraw),
		Upgradable:  upgradable,
		Status:      StatusDeclared,
		DeclaredAt:  runtime.ChainHeight(),
	})
}

// OpenContest opens a contest against a seal. Anyone can do it, including the
// declarer, and the evidence must say where the published source contradicts
// the declaration. One contest at a time, so a flood of contests cannot be used
// to bury an honest declaration or to hide a dishonest one behind noise.
func OpenContest(cur realm, target, evidence string) {
	s := mustGet(target)
	evidence = strings.TrimSpace(evidence)
	if evidence == "" {
		panic("selo: evidence is empty, say which function contradicts the declaration")
	}
	if s.Status == StatusBroken {
		panic("selo: this seal is already broken: " + target)
	}
	if s.Status == StatusContested {
		panic("selo: this seal already has an open contest: " + target)
	}

	now := time.Now()
	s.Contests = append(s.Contests, Contest{
		Challenger:    cur.Previous().Address(),
		Evidence:      evidence,
		OpenedAtBlock: runtime.ChainHeight(),
		OpenedAt:      now.Unix(),
		Deadline:      now.Add(RebuttalWindow).Unix(),
		Outcome:       OutcomeOpen,
	})
	s.Status = StatusContested
}

// Rebut answers the open contest. Only the declarer can answer, and only before
// the deadline. The answer is recorded next to the accusation, forever.
func Rebut(cur realm, target, answer string) {
	s := mustGet(target)
	if s.Status != StatusContested {
		panic("selo: no open contest on this seal: " + target)
	}
	if cur.Previous().Address() != s.Declarer {
		panic("selo: only the declarer can rebut")
	}
	answer = strings.TrimSpace(answer)
	if answer == "" {
		panic("selo: rebuttal is empty")
	}

	c := &s.Contests[len(s.Contests)-1]
	if time.Now().Unix() > c.Deadline {
		panic("selo: the rebuttal window has closed, this contest can only be settled")
	}
	c.Rebuttal = answer
	c.Outcome = OutcomeRebutted
	s.Status = StatusDeclared
}

// Settle closes an unanswered contest after the deadline and breaks the seal.
// Anyone can call it, nobody can stop it, and no later call can undo it.
func Settle(cur realm, target string) {
	s := mustGet(target)
	if s.Status != StatusContested {
		panic("selo: no open contest on this seal: " + target)
	}

	c := &s.Contests[len(s.Contests)-1]
	if time.Now().Unix() <= c.Deadline {
		panic("selo: the rebuttal window is still open, wait for the deadline")
	}
	c.Outcome = OutcomeSustained
	s.Status = StatusBroken
}

func mustGet(target string) *Seal {
	s, ok := Get(strings.TrimSpace(target))
	if !ok {
		panic("selo: no seal for this realm: " + target)
	}
	return s
}

// Get returns a seal by target path.
func Get(target string) (*Seal, bool) {
	v := seals.Get(target)
	if v == nil {
		return nil, false
	}
	return v.(*Seal), true
}

// Count returns how many seals exist, how many have an open contest and how
// many are broken.
func Count() (total, contested, broken int) {
	seals.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Seal)
		total++
		switch s.Status {
		case StatusContested:
			contested++
		case StatusBroken:
			broken++
		}
		return false
	})
	return total, contested, broken
}

// Render draws the registry as the realm's own page. On Gno.land the page a
// reader opens is the contract itself, so this is the whole front end: no
// server, no build step, nothing between the reader and the state.
//
//	""               the registry
//	"<realm path>"   one seal, with every contest ever opened against it
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path != "" {
		s, ok := Get(path)
		if !ok {
			return header() + "No seal for `" + path + "`.\n"
		}
		return renderOne(s)
	}

	total, contested, broken := Count()
	out := header()
	out += ufmt.Sprintf("%d seals, %d contested, %d broken.\n\n", total, contested, broken)
	if total == 0 {
		return out + "_No seal registered yet._\n"
	}
	out += "| Realm | Admin | Can withdraw | Upgradable | Status |\n|---|---|---|---|---|\n"
	here := selfLink()
	seals.Iterate("", "", func(k string, v any) bool {
		s := v.(*Seal)
		out += ufmt.Sprintf("| [%s](%s) | %s | %s | %t | %s |\n",
			k, here+":"+k, s.Admin, s.CanWithdraw, s.Upgradable, badge(s.Status))
		return false
	})
	out += "\nNo admin key exists in this realm. A contest is settled by the clock the "
	out += ufmt.Sprintf("chain itself keeps, after a rebuttal window of %d hours.\n",
		int64(RebuttalWindow/time.Hour))
	return out
}

// emUTC prints a block timestamp the way a reader can check it against a clock.
func emUTC(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func rememberSelf(cur realm) {
	if selfPath == "" {
		selfPath = cur.PkgPath()
	}
}

// selfLink is the web path of this realm, derived from where it was actually
// deployed, so the page links to itself correctly on any chain and under any
// namespace instead of hardcoding one deploy path.
func selfLink() string {
	if selfPath == "" {
		return "/r/selo"
	}
	return strings.TrimPrefix(selfPath, runtime.ChainDomain())
}

func header() string {
	return "# Selo de Poderes\n\n" +
		"Who can drain this realm? The seal answers, and records forever who answered wrong.\n\n"
}

func badge(status string) string {
	switch status {
	case StatusBroken:
		return "**broken**"
	case StatusContested:
		return "_contested_"
	default:
		return status
	}
}

func renderOne(s *Seal) string {
	out := ufmt.Sprintf("# Seal: %s\n\n", s.Target)
	out += ufmt.Sprintf("- Status: %s\n", badge(s.Status))
	out += ufmt.Sprintf("- Declared by: %s, at block %d\n", s.Declarer.String(), s.DeclaredAt)
	out += ufmt.Sprintf("- Admin: %s\n", s.Admin)
	out += ufmt.Sprintf("- Can withdraw: %s\n", s.CanWithdraw)
	out += ufmt.Sprintf("- Declarer claims the code is upgradable: %t\n", s.Upgradable)

	if len(s.Contests) == 0 {
		return out + "\n_No contest has ever been opened against this declaration._\n"
	}

	out += ufmt.Sprintf("\n## Contests (%d, kept forever)\n\n", len(s.Contests))
	for i := range s.Contests {
		c := s.Contests[i]
		out += ufmt.Sprintf("### %d. %s\n\n", i+1, c.Outcome)
		out += ufmt.Sprintf("- Challenger: %s\n", c.Challenger.String())
		out += ufmt.Sprintf("- Evidence: %s\n", c.Evidence)
		out += ufmt.Sprintf("- Opened at block %d, %s\n", c.OpenedAtBlock, emUTC(c.OpenedAt))
		out += ufmt.Sprintf("- Rebuttal window closes %s\n", emUTC(c.Deadline))
		if c.Rebuttal != "" {
			out += ufmt.Sprintf("- Rebuttal: %s\n", c.Rebuttal)
		} else if c.Outcome == OutcomeSustained {
			out += "- Rebuttal: none, the window closed in silence\n"
		}
		out += "\n"
	}
	return out
}
