// Realm board provides a tavern-themed bounty board on Gno.land (v1.8 API).
//
// API notes (Gno v1.8, cf. examples/gno.land/r/demo/disperse):
//   - `address` and `realm` are built-in types; caller is cur.Previous().Address().
//   - Payment intake is unsafe.OriginSend(), guarded FIRST by
//     cur.Previous().IsUserCall() — IsUser() would also accept maketx-run
//     ephemeral realms that can consume the send envelope first.
//   - Coins move with a RealmSend banker; balances are read with the
//     readonly banker's GetCoin(addr, denom), never GetCoins().
//   - State is updated before coins move (checks-effects-interactions).
//   - Render() input is attacker-controlled: user text goes through
//     sanitize.InlineText / sanitize.Block, never raw interpolation.
//   - Read functions return value copies, never pointers into realm state.
//
// Money flow:
//   - PostBounty locks exactly one ugnot coin (>= 1,000,000 ugnot) in escrow.
//   - Approve pays the worker from the realm balance.
//   - Cancel refunds an Open bounty to its poster.
//   - ClaimExpired refunds an overdue Open/Claimed bounty to its poster,
//     and pays the worker for an overdue Submitted bounty (poster silent
//     past the review deadline = approval by silence).
package board

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g15wuuukdm97pu2u9ukpjs6yss96we6zncyvn4rs/questboard/escrow"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const denom = "ugnot"

// Reputation tracks user history.
type Reputation struct {
	Posted       int
	Completed    int
	TotalEarned  int64
	TotalPaidOut int64
}

// Stats tracks global metrics.
type Stats struct {
	TotalPosted   int
	TotalPaid     int
	TotalEarned   int64
	TotalEscrowed int64
}

// Profile is a user's reputation plus their bounties (value copy).
type Profile struct {
	Address           string
	Posted            int
	Completed         int
	Earned            int64
	PaidOut           int64
	PostedBounties    []escrow.Bounty
	CompletedBounties []escrow.Bounty
}

// LeaderboardEntry is one row of the leaderboard (value copy).
type LeaderboardEntry struct {
	Address   string
	Posted    int
	Completed int
	Earned    int64
}

var (
	// bounties maps zero-padded id ("b000001") -> *escrow.Bounty.
	// Zero-padding keeps AVL iteration in numeric id order.
	bounties avl.Tree
	// reputation maps address string -> *Reputation.
	reputation    avl.Tree
	bountyCounter int64
	stats         Stats
)

func pad6(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

func nextID() string {
	bountyCounter++
	return "b" + pad6(bountyCounter)
}

func nowUnix() int64 {
	return time.Now().Unix()
}

func getBounty(id string) (*escrow.Bounty, bool) {
	v, ok := bounties.Get(id).(*escrow.Bounty)
	return v, ok
}

func putBounty(id string, b *escrow.Bounty) {
	bounties.Set(id, b)
}

func getRep(addr string) *Reputation {
	if v, ok := reputation.Get(addr).(*Reputation); ok {
		return v
	}
	rep := &Reputation{}
	reputation.Set(addr, rep)
	return rep
}

func parseTags(s string) ([]string, error) {
	if strings.TrimSpace(s) == "" {
		return nil, nil
	}
	parts := strings.Split(s, ",")
	tags := make([]string, 0, len(parts))
	for _, p := range parts {
		t := strings.TrimSpace(p)
		if t != "" {
			tags = append(tags, t)
		}
	}
	if err := escrow.ValidateTags(tags); err != nil {
		return nil, err
	}
	return tags, nil
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func realmBalance(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoin(cur.Address(), denom)
}

// PostBounty creates and funds a new bounty.
// Call with -send "<amount>ugnot" (exactly one ugnot coin, >= 1,000,000).
// tags is a comma-separated list, e.g. "docs,beginner" (max 5 tags).
func PostBounty(cur realm, title, description, tags string, claimDays, reviewDays int64) (string, error) {
	if !cur.Previous().IsUserCall() {
		panic("PostBounty: only direct user call (maketx call) accepted")
	}
	caller := cur.Previous().Address()

	if err := escrow.ValidateTitle(title); err != nil {
		return "", err
	}
	if err := escrow.ValidateDescription(description); err != nil {
		return "", err
	}
	tagList, err := parseTags(tags)
	if err != nil {
		return "", err
	}
	if err := escrow.ValidateDeadlineDays(claimDays); err != nil {
		return "", err
	}
	if err := escrow.ValidateDeadlineDays(reviewDays); err != nil {
		return "", err
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		return "", errors.New("send exactly one ugnot coin to fund bounty")
	}
	reward := sent[0].Amount
	if err := escrow.ValidateReward(reward); err != nil {
		return "", err
	}

	now := nowUnix()
	id := nextID()
	b := &escrow.Bounty{
		ID:             id,
		Poster:         caller.String(),
		Title:          escrow.Sanitize(title),
		Description:    escrow.Sanitize(description),
		Reward:         reward,
		Status:         escrow.StatusOpen,
		CreatedAt:      now,
		ClaimDeadline:  now + (claimDays * 86400),
		ReviewDeadline: now + (claimDays * 86400) + (reviewDays * 86400),
		Tags:           tagList,
	}
	putBounty(id, b)

	rep := getRep(caller.String())
	rep.Posted++
	stats.TotalPosted++
	stats.TotalEscrowed += reward

	return id, nil
}

// Claim claims an open bounty.
func Claim(cur realm, id string) error {
	caller := cur.Previous().Address()
	b, ok := getBounty(id)
	if !ok {
		return errors.New("bounty not found")
	}
	if err := escrow.TransitionClaim(b, caller.String(), nowUnix()); err != nil {
		return err
	}
	putBounty(id, b)
	return nil
}

// SubmitWork submits work for a claimed bounty.
func SubmitWork(cur realm, id, url, note string) error {
	caller := cur.Previous().Address()
	b, ok := getBounty(id)
	if !ok {
		return errors.New("bounty not found")
	}
	if err := escrow.TransitionSubmit(b, caller.String(), url, note, nowUnix()); err != nil {
		return err
	}
	putBounty(id, b)
	return nil
}

// Approve approves work and pays the worker from escrow.
func Approve(cur realm, id string) error {
	caller := cur.Previous().Address()
	b, ok := getBounty(id)
	if !ok {
		return errors.New("bounty not found")
	}
	if err := escrow.CanApprove(b, caller.String()); err != nil {
		return err
	}
	reward := b.Reward
	if stats.TotalEscrowed < reward || realmBalance(cur) < reward {
		return errors.New("insufficient realm balance")
	}
	worker := address(b.Worker)

	if err := escrow.TransitionApprove(b, caller.String()); err != nil {
		return err
	}
	putBounty(id, b)
	stats.TotalPaid++
	stats.TotalEarned += reward
	stats.TotalEscrowed -= reward
	repPoster := getRep(caller.String())
	repPoster.TotalPaidOut += reward
	repWorker := getRep(b.Worker)
	repWorker.Completed++
	repWorker.TotalEarned += reward

	pay(cur, worker, reward)
	return nil
}

// Reject rejects work. 1st rejection: back to Claimed for a retry.
// 2nd (max) rejection: worker is released and the bounty re-opens;
// the escrowed reward stays locked for the next worker.
func Reject(cur realm, id, reason string) error {
	caller := cur.Previous().Address()
	b, ok := getBounty(id)
	if !ok {
		return errors.New("bounty not found")
	}
	if err := escrow.TransitionReject(b, caller.String(), reason); err != nil {
		return err
	}
	putBounty(id, b)
	return nil
}

// Cancel cancels an open bounty and refunds the poster.
func Cancel(cur realm, id string) error {
	caller := cur.Previous().Address()
	b, ok := getBounty(id)
	if !ok {
		return errors.New("bounty not found")
	}
	if err := escrow.CanCancel(b, caller.String()); err != nil {
		return err
	}
	reward := b.Reward
	if stats.TotalEscrowed < reward || realmBalance(cur) < reward {
		return errors.New("insufficient realm balance")
	}
	if err := escrow.TransitionCancel(b, caller.String()); err != nil {
		return err
	}
	putBounty(id, b)
	stats.TotalEscrowed -= reward

	pay(cur, caller, reward)
	return nil
}

// Release allows a worker to voluntarily release a Claimed bounty.
// Submitted work cannot be released: the poster must approve or reject it.
func Release(cur realm, id string) error {
	caller := cur.Previous().Address()
	b, ok := getBounty(id)
	if !ok {
		return errors.New("bounty not found")
	}
	if b.Status != escrow.StatusClaimed {
		return errors.New("invalid status")
	}
	if b.Worker != caller.String() {
		return errors.New("only worker can release")
	}
	b.Status = escrow.StatusOpen
	b.Worker = ""
	b.FirstClaimedAt = 0
	b.SubmissionURL = ""
	b.SubmissionNote = ""
	putBounty(id, b)
	return nil
}

// ClaimExpired settles an overdue bounty. Anyone may call it.
//   - Open/Claimed past the claim deadline: refund the poster.
//   - Submitted past the review deadline: pay the worker (approval by silence).
func ClaimExpired(cur realm, id string) error {
	b, ok := getBounty(id)
	if !ok {
		return errors.New("bounty not found")
	}
	if !escrow.CanExpire(b, nowUnix()) {
		return errors.New("bounty has not expired")
	}
	reward := b.Reward
	if stats.TotalEscrowed < reward || realmBalance(cur) < reward {
		return errors.New("insufficient realm balance")
	}
	wasSubmitted := b.Status == escrow.StatusSubmitted
	worker := b.Worker
	poster := address(b.Poster)

	if err := escrow.TransitionExpire(b, nowUnix()); err != nil {
		return err
	}
	putBounty(id, b)
	stats.TotalEscrowed -= reward

	if wasSubmitted {
		stats.TotalPaid++
		stats.TotalEarned += reward
		repWorker := getRep(worker)
		repWorker.Completed++
		repWorker.TotalEarned += reward
		repPoster := getRep(b.Poster)
		repPoster.TotalPaidOut += reward
		pay(cur, address(worker), reward)
	} else {
		pay(cur, poster, reward)
	}
	return nil
}

// ---- read functions (value copies, never pointers into realm state) ----

// GetBounty returns a copy of a bounty and whether it exists.
func GetBounty(id string) (escrow.Bounty, bool) {
	b, ok := getBounty(id)
	if !ok {
		return escrow.Bounty{}, false
	}
	return *b, true
}

// ListByStatus returns up to limit bounties in the given status.
func ListByStatus(status escrow.Status, limit int) []escrow.Bounty {
	if limit <= 0 || limit > 100 {
		limit = 20
	}
	result := []escrow.Bounty{}
	bounties.Iterate("", "", func(key string, value any) bool {
		b, ok := value.(*escrow.Bounty)
		if ok && b.Status == status {
			result = append(result, *b)
		}
		return len(result) >= limit
	})
	return result
}

// ListOpen returns up to limit open bounties.
func ListOpen(limit int) []escrow.Bounty {
	return ListByStatus(escrow.StatusOpen, limit)
}

// GetStats returns a copy of the global stats.
func GetStats() Stats {
	return stats
}

// GetProfile returns a copy of a user's reputation and bounties.
func GetProfile(addr string) Profile {
	rep := getRep(addr)
	posted := []escrow.Bounty{}
	completed := []escrow.Bounty{}
	bounties.Iterate("", "", func(key string, value any) bool {
		b, ok := value.(*escrow.Bounty)
		if !ok {
			return false
		}
		if b.Poster == addr {
			posted = append(posted, *b)
		}
		if b.Worker == addr && (b.Status == escrow.StatusPaid || b.Status == escrow.StatusSubmitted) {
			completed = append(completed, *b)
		}
		return false
	})
	return Profile{
		Address:           addr,
		Posted:            rep.Posted,
		Completed:         rep.Completed,
		Earned:            rep.TotalEarned,
		PaidOut:           rep.TotalPaidOut,
		PostedBounties:    posted,
		CompletedBounties: completed,
	}
}

// Leaderboard returns up to limit users ranked by completed bounties,
// then by total earned. At most 20 rows.
func Leaderboard(limit int) []LeaderboardEntry {
	if limit <= 0 || limit > 20 {
		limit = 20
	}
	entries := []LeaderboardEntry{}
	reputation.Iterate("", "", func(key string, value any) bool {
		rep, ok := value.(*Reputation)
		if !ok || (rep.Posted == 0 && rep.Completed == 0 && rep.TotalEarned == 0) {
			return false
		}
		entries = append(entries, LeaderboardEntry{
			Address:   key,
			Posted:    rep.Posted,
			Completed: rep.Completed,
			Earned:    rep.TotalEarned,
		})
		return false
	})
	// Insertion sort, best first (small n, bounded by limit input).
	for i := 1; i < len(entries); i++ {
		for j := i; j > 0; j-- {
			a, b := entries[j], entries[j-1]
			better := a.Completed > b.Completed ||
				(a.Completed == b.Completed && a.Earned > b.Earned)
			if !better {
				break
			}
			entries[j], entries[j-1] = entries[j-1], entries[j]
		}
	}
	if len(entries) > limit {
		entries = entries[:limit]
	}
	return entries
}

// ---- Render (gnoweb UI) ----

// Render provides the web UI. User text is sanitized before rendering.
func Render(path string) string {
	parts := strings.Split(strings.TrimPrefix(path, "/"), "/")
	if len(parts) == 0 || parts[0] == "" {
		return renderHome()
	}
	switch parts[0] {
	case "bounty":
		if len(parts) > 1 {
			return renderBountyDetail(parts[1])
		}
	case "open":
		return renderOpenBounties()
	case "completed":
		return renderCompleted()
	case "leaderboard":
		return renderLeaderboard()
	case "profile":
		if len(parts) > 1 {
			return renderProfile(parts[1])
		}
	case "help":
		return renderHelp()
	}
	return "# 404 Not Found\n\nPath not found: " + sanitize.InlineText(path)
}

func countByStatus(s escrow.Status) int {
	count := 0
	bounties.Iterate("", "", func(key string, value any) bool {
		b, ok := value.(*escrow.Bounty)
		if ok && b.Status == s {
			count++
		}
		return false
	})
	return count
}

func gnot(u int64) string {
	return strconv.FormatInt(u/1_000_000, 10) + "." + pad6(u%1_000_000) + " GNOT"
}

func renderHome() string {
	out := "# 🍺 Questboard\n\nA tavern-themed bounty board on-chain.\n\n## 📊 Stats\n\n"
	out += "- **Open Bounties**: " + strconv.Itoa(countByStatus(escrow.StatusOpen)) + "\n"
	out += "- **Completed**: " + strconv.Itoa(countByStatus(escrow.StatusPaid)) + "\n"
	out += "- **Total Escrowed**: " + gnot(stats.TotalEscrowed) + "\n\n"
	out += "## 🎯 Open Bounties\n\n"
	open := ListOpen(10)
	if len(open) == 0 {
		out += "No open bounties yet.\n\n"
	} else {
		out += "| Title | Reward | Status |\n|-------|--------|--------|\n"
		for _, b := range open {
			out += "| " + sanitize.InlineText(b.Title) + " | " + gnot(b.Reward) + " | " + b.Status.String() + " |\n"
		}
	}
	return out
}

func renderBountyDetail(id string) string {
	b, ok := GetBounty(id)
	if !ok {
		return "# 404\n\nBounty not found"
	}
	out := "# " + sanitize.InlineText(b.Title) + "\n\n"
	out += "**Status**: " + b.Status.String() + "\n\n"
	out += "**Reward**: " + gnot(b.Reward) + "\n\n"
	out += "**Posted by**: " + sanitize.InlineText(b.Poster) + "\n\n"
	if b.Worker != "" {
		out += "**Worker**: " + sanitize.InlineText(b.Worker) + "\n\n"
	}
	out += "## Description\n\n"
	out += sanitize.Block(b.Description) + "\n\n"
	if b.SubmissionURL != "" {
		out += "**Submission**: " + sanitize.InlineText(b.SubmissionURL) + "\n\n"
	}
	if b.RejectionReason != "" {
		out += "**Last rejection**: " + sanitize.InlineText(b.RejectionReason) + "\n\n"
	}
	return out
}

func renderOpenBounties() string {
	out := "# Open Bounties\n\n"
	open := ListOpen(100)
	if len(open) == 0 {
		out += "No open bounties.\n"
	} else {
		for _, b := range open {
			out += "- " + sanitize.InlineText(b.Title) + " - " + gnot(b.Reward) + "\n"
		}
	}
	return out
}

func renderCompleted() string {
	out := "# Completed Bounties\n\n"
	done := ListByStatus(escrow.StatusPaid, 100)
	if len(done) == 0 {
		out += "No completed bounties yet.\n"
	} else {
		for _, b := range done {
			out += "- " + sanitize.InlineText(b.Title) + " - " + gnot(b.Reward) + " ✅\n"
		}
	}
	return out
}

func renderLeaderboard() string {
	out := "# Leaderboard\n\n"
	rows := Leaderboard(20)
	if len(rows) == 0 {
		out += "No builders yet.\n"
	} else {
		out += "| # | Builder | Completed | Earned |\n|---|---------|-----------|--------|\n"
		for i, r := range rows {
			out += "| " + strconv.Itoa(i+1) + " | " + sanitize.InlineText(r.Address) + " | " + strconv.Itoa(r.Completed) + " | " + gnot(r.Earned) + " |\n"
		}
	}
	return out
}

func renderProfile(addr string) string {
	p := GetProfile(addr)
	out := "# Profile: " + sanitize.InlineText(addr) + "\n\n"
	out += "- **Posted**: " + strconv.Itoa(p.Posted) + "\n"
	out += "- **Completed**: " + strconv.Itoa(p.Completed) + "\n"
	out += "- **Earned**: " + gnot(p.Earned) + "\n"
	out += "- **Paid out**: " + gnot(p.PaidOut) + "\n\n"
	out += "## Posted bounties\n\n"
	if len(p.PostedBounties) == 0 {
		out += "None yet.\n"
	} else {
		for _, b := range p.PostedBounties {
			out += "- " + sanitize.InlineText(b.Title) + " (" + b.Status.String() + ")\n"
		}
	}
	return out
}

func renderHelp() string {
	return `# Help & Usage

## How to Post a Bounty

` + "```" + `
gnokey maketx call -pkgpath="gno.land/r/g15wuuukdm97pu2u9ukpjs6yss96we6zncyvn4rs/questboard/board" \
  -func="PostBounty" \
  -args "Title" -args "Description" \
  -args "tag1,tag2" -args "7" -args "14" \
  -send="5000000ugnot" mykey
` + "```" + `

## How to Claim

` + "```" + `
gnokey maketx call -pkgpath="gno.land/r/g15wuuukdm97pu2u9ukpjs6yss96we6zncyvn4rs/questboard/board" \
  -func="Claim" -args "b000001" mykey
` + "```" + `

## How to Submit Work

` + "```" + `
gnokey maketx call -pkgpath="gno.land/r/g15wuuukdm97pu2u9ukpjs6yss96we6zncyvn4rs/questboard/board" \
  -func="SubmitWork" -args "b000001" \
  -args "https://github.com/pr/link" \
  -args "Completed!" mykey
` + "```" + `

## How to Approve

` + "```" + `
gnokey maketx call -pkgpath="gno.land/r/g15wuuukdm97pu2u9ukpjs6yss96we6zncyvn4rs/questboard/board" \
  -func="Approve" -args "b000001" mykey
` + "```" + `

## How to Settle an Expired Bounty

` + "```" + `
gnokey maketx call -pkgpath="gno.land/r/g15wuuukdm97pu2u9ukpjs6yss96we6zncyvn4rs/questboard/board" \
  -func="ClaimExpired" -args "b000001" mykey
` + "```" + `
Overdue Open/Claimed bounties refund the poster; overdue Submitted
bounties pay the worker.
`
}
