// Package poll is a stateful Croft widget realm for on-chain signaling polls.
// Each poll is scoped to (owner, pageID) with 2..5 options, optional block-height
// deadline, strict 1-address-1-vote enforcement (T14), and owner close control.
//
// Poll never imports the host realm (zero import cycles).
package poll

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

const (
	realmPath        = "gno.land/r/nym-croft001/poll/v1"
	croftHostPkgPath = "gno.land/r/nym-croft001/croft/v1"
	MaxQuestionBytes = 140
	MaxOptionBytes   = 60
	MinOptions        = 2
	MaxOptions        = 5
	MaxDurationBlocks = int64(10_000_000)
)

// Poll stores a single signaling poll scoped to (owner, pageID).
type Poll struct {
	Question    string
	Options     []string
	Counts      []int
	TotalVotes  int
	Voters      avl.Tree // voter address string -> int (option index)
	Closed      bool
	CloseHeight int64 // 0 = no block deadline
	CloseUnix   int64 // estimated UTC close time (seconds)
	Created     int64
}

var (
	polls        avl.Tree // croftkit.ScopeKey(owner, pageID) -> *Poll
	totalVotes   int      // non-owner visitor votes
	uniqueVoters avl.Tree // non-owner voter address string -> bool
)

// Stats returns aggregate non-owner visitor poll vote counts.
func Stats() (votes int, voters int) {
	return totalVotes, uniqueVoters.Size()
}

// Create creates (or replaces) a poll on the caller's page scoped by pageID.
// optionsList is ';'-separated (2..5 options). durationBlocks == 0 means no deadline.
func Create(cur realm, pageID, question, optionsList string, durationBlocks int64) {
	createPoll(requireUserCaller(cur), pageID, question, optionsList, durationBlocks)
}

// CreateForOwner creates or replaces a poll on (owner, pageID).
// Rejects any non-owner caller outright in simulation (0 gas spent).
func CreateForOwner(cur realm, owner address, pageID, question, optionsList string, durationBlocks int64) {
	caller := requireUserCaller(cur)
	if caller != owner {
		panic("unauthorized: only the page owner can create a poll on this page")
	}
	createPoll(caller, pageID, question, optionsList, durationBlocks)
}

func createPoll(owner address, pageID, question, optionsList string, durationBlocks int64) {
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}

	q := strings.TrimSpace(question)
	if q == "" {
		panic("question cannot be empty")
	}
	if len(q) > MaxQuestionBytes {
		panic("question exceeds max size of " + strconv.Itoa(MaxQuestionBytes) + " bytes")
	}
	if err := croftkit.CheckPrintableSingleLine(q); err != nil {
		panic("invalid question: " + err.Error())
	}

	opts, err := parseOptions(optionsList)
	if err != nil {
		panic("invalid options: " + err.Error())
	}
	if durationBlocks < 0 {
		panic("durationBlocks cannot be negative")
	}
	if durationBlocks > MaxDurationBlocks {
		panic("durationBlocks exceeds max of " + strconv.FormatInt(MaxDurationBlocks, 10))
	}

	now := runtime.ChainHeight()
	closeHeight := int64(0)
	closeUnix := int64(0)
	if durationBlocks > 0 {
		closeHeight = now + durationBlocks
		closeUnix = time.Now().Unix() + durationBlocks*5
	}

	polls.Set(croftkit.ScopeKey(owner, pageID), &Poll{
		Question:    q,
		Options:     opts,
		Counts:      make([]int, len(opts)),
		CloseHeight: closeHeight,
		CloseUnix:   closeUnix,
		Created:     now,
	})
}

// Vote casts a single vote (1 address = 1 vote, T14) on (owner, pageID)'s poll.
func Vote(cur realm, owner address, pageID string, option int) {
	voter := requireUserCaller(cur)
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	p := getPoll(owner, pageID)
	if p == nil {
		panic("poll not found")
	}
	if isClosed(p) {
		panic("poll is closed")
	}
	if option < 0 || option >= len(p.Options) {
		panic("option index out of range")
	}
	if p.Voters.Has(voter.String()) {
		panic("address has already voted in this poll")
	}

	p.Voters.Set(voter.String(), option)
	p.Counts[option]++
	p.TotalVotes++
	if voter != owner {
		totalVotes++
		uniqueVoters.Set(voter.String(), true)
	}
}

// Close closes the caller's poll on pageID so no further votes are accepted.
func Close(cur realm, pageID string) {
	owner := requireUserCaller(cur)
	p := getPoll(owner, pageID)
	if p == nil {
		panic("poll not found")
	}
	p.Closed = true
}

// VoteCount returns total votes cast on (owner, pageID)'s poll.
func VoteCount(owner address, pageID string) int {
	p := getPoll(owner, pageID)
	if p == nil {
		return 0
	}
	return p.TotalVotes
}

// Render renders a standalone view at /r/.../poll/v0:<owner>[/<pageID>].
func Render(path string) string {
	p := strings.TrimSpace(path)
	if p == "" {
		return "# Croft Polls\n\nOn-chain signaling polls (1 address = 1 vote). Pass `:<owner_address>` to view a poll."
	}
	ownerStr := p
	pageID := ""
	if idx := strings.IndexByte(p, '/'); idx >= 0 {
		ownerStr = p[:idx]
		pageID = p[idx+1:]
	}
	owner := address(ownerStr)
	if !owner.IsValid() {
		return "# Invalid address\n\n`" + croftkit.SanitizeInline(p) + "` is not a valid Gno address."
	}
	return (adapter{}).Render(croftkit.RenderCtx{Owner: owner, PageID: pageID})
}

// Widget returns the croftkit.Widget adapter for registration in the host realm
// or in Mode B standalone realms.
func Widget() croftkit.Widget {
	return adapter{}
}

type adapter struct{}

func (adapter) Kind() string { return "poll" }

func (adapter) Describe() string {
	return "On-chain poll (1 address = 1 vote, 2-5 options, live bar chart)"
}

// SyncFromHost creates or updates a poll on (owner, pageID) from a Croftfile
// poll slot config ("Question :: Option 1 ; Option 2 ; ..."). Host-realm only.
func SyncFromHost(cur realm, owner address, pageID, cfg string) {
	if cur.Previous().PkgPath() != croftHostPkgPath {
		panic("unauthorized: SyncFromHost may only be called by croft host realm")
	}
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	q, opts, err := parsePollCfg(cfg)
	if err != nil || q == "" {
		return
	}
	if existing := getPoll(owner, pageID); existing != nil {
		if existing.TotalVotes > 0 {
			return
		}
		if existing.Question == q {
			newOpts, optErr := parseOptions(opts)
			if optErr == nil && len(newOpts) == len(existing.Options) {
				same := true
				for i := range newOpts {
					if newOpts[i] != existing.Options[i] {
						same = false
						break
					}
				}
				if same {
					return
				}
			}
		}
	}
	createPoll(owner, pageID, q, opts, 0)
}

func parsePollCfg(cfg string) (string, string, error) {
	trimmed := strings.TrimSpace(cfg)
	if trimmed == "" {
		return "", "", nil
	}
	if len(trimmed) > croftkit.MaxSlotCfgBytes {
		return "", "", errors.New("poll config exceeds max size")
	}
	idx := strings.Index(trimmed, "::")
	if idx < 0 {
		return "", "", errors.New("poll config must be 'Question :: Option 1 ; Option 2' (2-5 options)")
	}
	q := strings.TrimSpace(trimmed[:idx])
	optsRaw := strings.TrimSpace(trimmed[idx+2:])
	if q == "" {
		return "", "", errors.New("poll question cannot be empty")
	}
	if len(q) > MaxQuestionBytes {
		return "", "", errors.New("poll question exceeds max size of " + strconv.Itoa(MaxQuestionBytes) + " bytes")
	}
	if err := croftkit.CheckPrintableSingleLine(q); err != nil {
		return "", "", errors.New("invalid poll question: " + err.Error())
	}
	if _, err := parseOptions(optsRaw); err != nil {
		return "", "", err
	}
	return q, optsRaw, nil
}

func (adapter) ValidateCfg(cfg string) error {
	_, _, err := parsePollCfg(cfg)
	return err
}

func (adapter) Render(ctx croftkit.RenderCtx) string {
	pid := strings.TrimSpace(ctx.PageID)
	var sb strings.Builder
	sb.WriteString("### Poll\n\n")

	p := getPoll(ctx.Owner, pid)
	if p == nil {
		createURL := txlink.Realm(realmPath).NewLink("CreateForOwner").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid, "durationBlocks", "0").
			URL()
		sb.WriteString("> [!TIP]\n> **Owner tip:** Click **Create poll** below, enter your `question`, list 2–5 options separated by `;` (e.g. `Yes ; No ; Maybe`), and leave `durationBlocks` at `0` for no deadline.\n\n")
		sb.WriteString("_No active poll yet._ ")
		sb.WriteString(`<gno-button href="`)
		sb.WriteString(createURL)
		sb.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "📊") + `Create poll" variant="` + croftkit.AccentButtonVariant(ctx.ButtonStyle, ctx.Accent) + `" />`)
		sb.WriteByte('\n')
		return sb.String()
	}

	closed := isClosed(p)
	sb.WriteString("**")
	sb.WriteString(croftkit.SanitizeInline(p.Question))
	sb.WriteString("**")
	if closed {
		sb.WriteString(" _(closed)_")
	} else if p.CloseHeight > 0 {
		if p.CloseUnix > 0 {
			sb.WriteString(" _(closes " + time.Unix(p.CloseUnix, 0).UTC().Format("Jan 2, 2006 · 15:04 UTC") + ")_")
		} else {
			sb.WriteString(" _(open)_")
		}
	}
	sb.WriteString("\n\n")

	for i, opt := range p.Options {
		count := p.Counts[i]
		pct := 0
		if p.TotalVotes > 0 {
			pct = (count * 100) / p.TotalVotes
		}
		sb.WriteString("- **")
		sb.WriteString(croftkit.SanitizeInline(opt))
		sb.WriteString("** — `")
		sb.WriteString(progressBar(pct))
		sb.WriteString("` ")
		sb.WriteString(strconv.Itoa(pct))
		sb.WriteString("% (")
		sb.WriteString(strconv.Itoa(count))
		sb.WriteString(")\n")
	}
	sb.WriteString("\n_Total votes: " + strconv.Itoa(p.TotalVotes) + "_\n")

	if !closed {
		sb.WriteByte('\n')
		for i, opt := range p.Options {
			if i > 0 {
				sb.WriteByte(' ')
			}
			voteURL := txlink.Realm(realmPath).NewLink("Vote").
				AddArgs("owner", ctx.Owner.String(), "pageID", pid, "option", strconv.Itoa(i)).
				URL()
			label := "Vote: " + safeButtonAttr(croftkit.EnforceBudget(opt, 24))
			sb.WriteString(`<gno-button href="`)
			sb.WriteString(voteURL)
			sb.WriteString(`" label="`)
			sb.WriteString(label)
			sb.WriteString(`" variant="` + croftkit.AccentButtonVariant(ctx.ButtonStyle, ctx.Accent) + `" />`)
		}
		sb.WriteByte('\n')
	}
	return sb.String()
}

// --- Internal helpers ---

func requireUserCaller(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	return caller.Address()
}

func getPoll(owner address, pageID string) *Poll {
	v := polls.Get(croftkit.ScopeKey(owner, pageID))
	if v == nil {
		return nil
	}
	return v.(*Poll)
}

func isClosed(p *Poll) bool {
	if p.Closed {
		return true
	}
	if p.CloseHeight > 0 && runtime.ChainHeight() >= p.CloseHeight {
		return true
	}
	return false
}

func parseOptions(raw string) ([]string, error) {
	if err := croftkit.CheckPrintableSingleLine(raw); err != nil {
		return nil, err
	}
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil, errors.New("options are required")
	}
	delim := ";"
	if !strings.Contains(trimmed, ";") && strings.Contains(trimmed, ",") {
		delim = ","
	}
	parts := strings.Split(trimmed, delim)
	opts := make([]string, 0, len(parts))
	for _, rp := range parts {
		o := strings.TrimSpace(rp)
		if o == "" {
			continue
		}
		if len(o) > MaxOptionBytes {
			return nil, errors.New("option exceeds max size of " + strconv.Itoa(MaxOptionBytes) + " bytes")
		}
		opts = append(opts, o)
	}
	if len(opts) < MinOptions || len(opts) > MaxOptions {
		return nil, errors.New("poll requires between " + strconv.Itoa(MinOptions) + " and " + strconv.Itoa(MaxOptions) + " options")
	}
	return opts, nil
}

func progressBar(pct int) string {
	if pct < 0 {
		pct = 0
	}
	if pct > 100 {
		pct = 100
	}
	filled := pct / 10
	return strings.Repeat("█", filled) + strings.Repeat("░", 10-filled)
}

func safeButtonAttr(s string) string {
	r := strings.ReplaceAll(s, `&`, `&amp;`)
	r = strings.ReplaceAll(r, `"`, `'`)
	r = strings.ReplaceAll(r, `<`, ``)
	r = strings.ReplaceAll(r, `>`, ``)
	return r
}
