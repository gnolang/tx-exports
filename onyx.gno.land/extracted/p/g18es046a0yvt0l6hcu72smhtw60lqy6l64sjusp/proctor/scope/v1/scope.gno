// Package scope parses, explains, matches and rates session allow-path entries, exactly as
// the chain does (PRD §7.1).
//
// It mirrors gno.land/pkg/gnoland/allow_paths.go (the create-time grammar) and
// checkSessionRestrictions in gno.land/pkg/gnoland/app.go (the ante-time match), as of
// Gno v1.8.1-rc.1, which Onyx runs. The TypeScript SDK mirrors this package; both are
// checked against the same vectors.json.
package scope

import (
	"errors"
	"strconv"
	"strings"
)

// Kind is a message kind as the chain names it: "<route>/<type>", or "*" in an allow-path
// entry. Covers also accepts kinds that can never appear in an entry, such as
// "auth/create_session", so callers can ask whether a session could sign them.
type Kind string

const (
	Wildcard  Kind = "*"
	Exec      Kind = "vm/exec"
	Run       Kind = "vm/run"
	Send      Kind = "bank/send"
	MultiSend Kind = "bank/multisend"
)

// MaxEntries mirrors std.MaxAllowPathsPerSession.
const MaxEntries = 8

// Risk thresholds (PRD §7.1). The SDK repeats them; changing one is a version bump.
const (
	UgnotPerGnot     = 1000000
	ShortExpirySecs  = 7 * 24 * 60 * 60  // at most this, and the grant can be Low
	LongExpirySecs   = 30 * 24 * 60 * 60 // more than this is at least Medium
	SmallSpendUgnot  = 5 * UgnotPerGnot  // at most this, and the grant can be Low
	LargeLifetimeCap = 10 * UgnotPerGnot // a lifetime cap above this is at least Medium
)

// Entry is one parsed allow-path entry.
type Entry struct {
	Kind Kind
	Path string // only for Exec; "" means any realm
}

// String renders the entry back in the chain's syntax.
func (e Entry) String() string {
	if e.Path != "" {
		return string(e.Kind) + ":" + e.Path
	}
	return string(e.Kind)
}

// Parse applies the chain's create-time grammar:
//
//	entry := "*" | route_type [":" path]
//
// route_type is one of vm/exec, vm/run, bank/send, bank/multisend. A path is only legal
// after "vm/exec:", must be non-empty and has no trailing slash. "*:<path>" and bare routes
// ("bank", "vm") are rejected. It splits on the first colon, like the chain.
func Parse(s string) (Entry, error) {
	if s == "" {
		return Entry{}, errors.New("empty allow-paths entry")
	}
	if s == string(Wildcard) {
		return Entry{Kind: Wildcard}, nil
	}

	routeType, path, hasPath := s, "", false
	if i := strings.Index(s, ":"); i >= 0 {
		routeType, path, hasPath = s[:i], s[i+1:], true
	}

	if routeType == string(Wildcard) {
		return Entry{}, errors.New("wildcard '*' must not have a path suffix")
	}
	kind := Kind(routeType)
	if !isRouteType(kind) {
		return Entry{}, errors.New("unknown route_type " + strconv.Quote(routeType) +
			" (want one of: *, vm/exec, vm/run, bank/send, bank/multisend)")
	}
	if !hasPath {
		return Entry{Kind: kind}, nil
	}
	if kind != Exec {
		return Entry{}, errors.New("only vm/exec accepts a path suffix; " + strconv.Quote(routeType) + " does not")
	}
	if path == "" {
		return Entry{}, errors.New("vm/exec entry requires a non-empty path after ':'")
	}
	if strings.HasSuffix(path, "/") {
		return Entry{}, errors.New("path " + strconv.Quote(path) + " has a trailing slash")
	}
	return Entry{Kind: kind, Path: path}, nil
}

// ParseAll parses a whole AllowPaths list. Like the chain, it rejects an empty list and more
// than MaxEntries entries, and reports the index of the first bad entry.
func ParseAll(entries []string) ([]Entry, error) {
	if len(entries) == 0 {
		return nil, errors.New("AllowPaths is required (use [\"*\"] for unrestricted)")
	}
	if len(entries) > MaxEntries {
		return nil, errors.New("too many allow-paths entries: " + strconv.Itoa(len(entries)) +
			" (max " + strconv.Itoa(MaxEntries) + ")")
	}
	out := make([]Entry, 0, len(entries))
	for i, s := range entries {
		e, err := Parse(s)
		if err != nil {
			return nil, errors.New("allow_paths[" + strconv.Itoa(i) + "]: " + err.Error())
		}
		out = append(out, e)
	}
	return out, nil
}

func isRouteType(k Kind) bool {
	switch k {
	case Exec, Run, Send, MultiSend:
		return true
	}
	return false
}

// AlwaysDenied reports whether no session can ever sign this kind of message, whatever its
// entries say, even "*": any auth/* message (creating or revoking sessions), and the vm
// messages that deploy or approve code.
func AlwaysDenied(kind Kind) bool {
	k := string(kind)
	if k == "auth" || strings.HasPrefix(k, "auth/") {
		return true
	}
	switch k {
	case "vm/add_package", "vm/enable_package", "vm/reject_package":
		return true
	}
	return false
}

// Covers reports whether the entries allow a message of this kind on this path. pkgPath is
// the realm a vm/exec call targets, and is ignored for other kinds. A path-scoped entry uses
// the chain's prefix guard: the target is the path itself or below it, so "gno.land/r/demo"
// does not cover "gno.land/r/demo_evil".
func Covers(entries []Entry, kind Kind, pkgPath string) bool {
	if AlwaysDenied(kind) {
		return false
	}
	for _, e := range entries {
		if e.Kind == Wildcard {
			return true
		}
		if e.Kind != kind {
			continue
		}
		if e.Path == "" {
			return true
		}
		// Only a realm call carries a package path, so only it can match a scoped entry.
		if kind == Exec && (pkgPath == e.Path || strings.HasPrefix(pkgPath, e.Path+"/")) {
			return true
		}
	}
	return false
}

// Describe returns one plain-English line for an entry. names maps realm paths to app
// names and may be nil. An entry it cannot explain is described as high risk (fail closed).
func Describe(e Entry, names map[string]string) string {
	switch e.Kind {
	case Wildcard:
		return "Can do almost anything your account can, except create sessions or deploy code"
	case Exec:
		if e.Path == "" {
			return "Can call any realm"
		}
		if name, ok := names[e.Path]; ok && name != "" {
			return "Can use " + name
		}
		return "Can call " + e.Path + " and the realms under it"
	case Run:
		return "Can run any script as you"
	case Send:
		return "Can send your GNOT to anyone, up to the spend limit"
	case MultiSend:
		return "Can send your GNOT to many addresses at once, up to the spend limit"
	}
	return "Unknown scope: treat as high risk"
}

// Level is a risk rating.
type Level int

const (
	Low Level = iota
	Medium
	High
)

func (l Level) String() string {
	switch l {
	case Low:
		return "Low"
	case Medium:
		return "Medium"
	case High:
		return "High"
	}
	return "High"
}

// Limits are a grant's limits, as the chain stores them.
type Limits struct {
	ExpiresAt   int64 // unix seconds, 0 = never
	Now         int64 // unix seconds, to measure the expiry against
	SpendUgnot  int64 // 0 = no GNOT spending
	SpendPeriod int64 // seconds, 0 = lifetime cap
}

// Reason texts, shown to users as they are.
const (
	ReasonNoScope        = "No scope: treat as high risk"
	ReasonUnknown        = "Unknown scope: treat as high risk"
	ReasonWildcard       = "Can act almost anywhere on your account"
	ReasonSend           = "Can send your GNOT to anyone, up to the spend limit"
	ReasonRun            = "Can run arbitrary scripts"
	ReasonAnyRealm       = "Can call any realm"
	ReasonNeverExpires   = "Never expires"
	ReasonLongExpiry     = "Lasts more than 30 days"
	ReasonLargeCap       = "Large lifetime spending cap"
	ReasonOverWeek       = "Lasts more than 7 days"
	ReasonOverSmallSpend = "Can spend more than 5 GNOT"
)

// Risk rates a grant and returns the reasons, most serious first.
//
//   - High: "*", bank/send or bank/multisend, vm/run, vm/exec with no path, an entry it
//     cannot read, or no entries at all.
//   - At least Medium: no expiry, expiry more than 30 days away, or a lifetime cap over
//     10 GNOT.
//   - Low: only path-scoped vm/exec entries, ending within 7 days, spending at most 5 GNOT.
//   - Anything else is Medium, with the reason that kept it from Low.
func Risk(entries []Entry, l Limits) (Level, []string) {
	var high, medium []string
	addHigh := func(r string) {
		for _, x := range high {
			if x == r {
				return
			}
		}
		high = append(high, r)
	}

	if len(entries) == 0 {
		addHigh(ReasonNoScope)
	}
	for _, e := range entries {
		switch e.Kind {
		case Wildcard:
			addHigh(ReasonWildcard)
		case Send, MultiSend:
			addHigh(ReasonSend)
		case Run:
			addHigh(ReasonRun)
		case Exec:
			if e.Path == "" {
				addHigh(ReasonAnyRealm)
			}
		default:
			addHigh(ReasonUnknown)
		}
	}

	remaining := l.ExpiresAt - l.Now
	if l.ExpiresAt == 0 {
		medium = append(medium, ReasonNeverExpires)
	} else if remaining > LongExpirySecs {
		medium = append(medium, ReasonLongExpiry)
	}
	if l.SpendPeriod == 0 && l.SpendUgnot > LargeLifetimeCap {
		medium = append(medium, ReasonLargeCap)
	}

	reasons := append(high, medium...)
	if len(high) > 0 {
		return High, reasons
	}
	if len(medium) > 0 {
		return Medium, reasons
	}

	// Not High and no Medium rule fired: Low only if it also stays short and small.
	if remaining > ShortExpirySecs {
		reasons = append(reasons, ReasonOverWeek)
	}
	if l.SpendUgnot > SmallSpendUgnot {
		reasons = append(reasons, ReasonOverSmallSpend)
	}
	if len(reasons) > 0 {
		return Medium, reasons
	}
	return Low, nil
}
