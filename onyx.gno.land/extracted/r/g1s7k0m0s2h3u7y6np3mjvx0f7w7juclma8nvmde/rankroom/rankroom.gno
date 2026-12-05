// RankRoom — a room where a group decides one question by ranked-choice voting,
// and the winner is *counted* on chain rather than declared by whoever opened
// the room.
//
// The state this realm keeps is deliberately dumb: a question, a list of
// options, and one ballot per address. Every number a reader sees — each round's
// tally, who was eliminated and in what order, and the final winner — is
// recomputed by tally.gno on every render. Nothing about the outcome is stored,
// so nothing about the outcome can drift from the ballots that produced it.
//
// Three rules the realm enforces rather than trusts:
//
//   - one ballot per address: casting again *replaces* your previous ranking
//     instead of adding a second vote;
//   - a ballot may rank a subset of the options, and it stays alive as long as
//     any of its ranked options survives — so a voter is never forced to rank
//     something they do not want;
//   - the count is instant-runoff, not plurality: the option with the fewest
//     first preferences is eliminated and its ballots transfer, round by round,
//     until someone holds a majority of the ballots still in play.
//
// The room owner controls only the agenda (which options exist, when voting
// closes). They cannot touch a ballot, and closing early cannot change who won —
// the winner is a function of the ballots, not of the clock.
package rankroom

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Option is one choice on the agenda. ID is assigned by the realm in creation
// order and is what ballots refer to, so renaming never happens and the tally
// tie-break (lower ID survives) has a stable meaning.
type Option struct {
	ID    int
	Label string
}

// Ballot is one voter's ranking, best first. Voter is read from the realm
// context at cast time, never from an argument.
type Ballot struct {
	Voter   string
	Ranking []int
	Height  int64
}

// Room is one decision in progress or decided.
type Room struct {
	Slug     string
	Question string
	Owner    string
	Options  []Option
	Ballots  []Ballot
	Open     bool
	nextID   int
}

var (
	rooms    []*Room
	roomBy   = map[string]*Room{}
	voterIdx = map[string]map[string]int{} // slug -> voter -> index in Room.Ballots
)

const (
	maxSlugLen     = 32
	maxQuestionLen = 200
	maxLabelLen    = 80
	maxRooms       = 100
	maxBallots     = 500
	maxOptionsRoom = MaxOptions
	renderBallots  = 10
)

// Open starts a new room with question and an empty agenda, owned by the caller.
func Open(cur realm, slug, question string) {
	caller := cur.Previous().Address().String()
	if err := checkSlug(slug); err != "" {
		panic(err)
	}
	q := strings.TrimSpace(question)
	if q == "" || len(q) > maxQuestionLen {
		panic("rankroom: question must be 1..200 bytes")
	}
	if _, ok := roomBy[slug]; ok {
		panic("rankroom: room already exists: " + slug)
	}
	if len(rooms) >= maxRooms {
		panic("rankroom: room cap reached")
	}
	r := &Room{Slug: slug, Question: q, Owner: caller, Open: true, nextID: 1}
	rooms = append(rooms, r)
	roomBy[slug] = r
	voterIdx[slug] = map[string]int{}
}

// AddOption puts label on the agenda of slug. Owner only, while voting is open.
func AddOption(cur realm, slug, label string) int {
	r := mustRoom(slug)
	mustOwner(r, cur.Previous().Address().String())
	if !r.Open {
		panic("rankroom: voting is closed")
	}
	l := strings.TrimSpace(label)
	if l == "" || len(l) > maxLabelLen {
		panic("rankroom: label must be 1..80 bytes")
	}
	if len(r.Options) >= maxOptionsRoom {
		panic("rankroom: option cap reached for this room")
	}
	id := r.nextID
	r.nextID++
	r.Options = append(r.Options, Option{ID: id, Label: l})
	return id
}

// Vote records ranking as the caller's ballot in slug. Calling again replaces
// the earlier ranking — this realm never lets one address hold two ballots.
//
// ranking is a comma-separated list of option IDs, best first ("3,1,2"). It is a
// string rather than []int because a MsgCall argument can only be a string or a
// []byte: an []int parameter would be readable in a query but impossible to vote
// with from a transaction.
func Vote(cur realm, slug, ranking string) int {
	r := mustRoom(slug)
	if !r.Open {
		panic("rankroom: voting is closed")
	}
	voter := cur.Previous().Address().String()
	ids, msg := ParseRanking(ranking)
	if msg != "" {
		panic(msg)
	}
	if msg := CheckRanking(ids, optionIDs(r)); msg != "" {
		panic(msg)
	}
	idx, seen := voterIdx[slug][voter]
	if seen {
		r.Ballots[idx].Ranking = ids
		r.Ballots[idx].Height = runtime.ChainHeight()
		return idx
	}
	if len(r.Ballots) >= maxBallots {
		panic("rankroom: ballot cap reached")
	}
	r.Ballots = append(r.Ballots, Ballot{
		Voter:   voter,
		Ranking: ids,
		Height:  runtime.ChainHeight(),
	})
	voterIdx[slug][voter] = len(r.Ballots) - 1
	return len(r.Ballots) - 1
}

// Close ends voting in slug. Owner only. Closing changes nothing about the tally
// of the ballots already cast; it only stops new ones.
func Close(cur realm, slug string) {
	r := mustRoom(slug)
	mustOwner(r, cur.Previous().Address().String())
	if !r.Open {
		panic("rankroom: already closed")
	}
	r.Open = false
}

// Result returns the winner's option ID (-1 if undecided) and every round of the
// instant-runoff count, recomputed from the ballots as they stand right now.
func Result(slug string) (int, []RoundResult) {
	r := mustRoom(slug)
	return Tally(optionIDs(r), rankings(r))
}

// WinnerLabel returns the winning option's label, or "" when there is no winner
// yet. This is the one call a client needs to read a decision.
func WinnerLabel(slug string) string {
	w, _ := Result(slug)
	if w < 0 {
		return ""
	}
	for _, o := range mustRoom(slug).Options {
		if o.ID == w {
			return o.Label
		}
	}
	return ""
}

// BallotCount reports how many distinct addresses have voted in slug.
func BallotCount(slug string) int { return len(mustRoom(slug).Ballots) }

// OptionCount reports how many options are on the agenda of slug.
func OptionCount(slug string) int { return len(mustRoom(slug).Options) }

// Ranking returns the caller's own ballot in slug, or an empty slice.
func Ranking(cur realm, slug string) []int {
	r := mustRoom(slug)
	idx, ok := voterIdx[slug][cur.Previous().Address().String()]
	if !ok {
		return []int{}
	}
	return append([]int{}, r.Ballots[idx].Ranking...)
}

func mustRoom(slug string) *Room {
	r, ok := roomBy[slug]
	if !ok {
		panic("rankroom: no such room: " + slug)
	}
	return r
}

func mustOwner(r *Room, caller string) {
	if r.Owner != caller {
		panic("rankroom: caller is not the room owner")
	}
}

func optionIDs(r *Room) []int {
	ids := make([]int, len(r.Options))
	for i, o := range r.Options {
		ids[i] = o.ID
	}
	return ids
}

func rankings(r *Room) [][]int {
	out := make([][]int, len(r.Ballots))
	for i, b := range r.Ballots {
		out[i] = b.Ranking
	}
	return out
}

func checkSlug(slug string) string {
	if len(slug) == 0 || len(slug) > maxSlugLen {
		return "rankroom: slug must be 1..32 bytes"
	}
	for _, c := range slug {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok {
			return "rankroom: slug may only contain a-z, 0-9 and -"
		}
	}
	if slug[0] == '-' || slug[len(slug)-1] == '-' {
		return "rankroom: slug may not start or end with -"
	}
	return ""
}

// Render draws the room index, or one room when path names it.
func Render(path string) string {
	var b strings.Builder
	path = strings.Trim(path, "/")
	if path == "" {
		b.WriteString("# RankRoom\n\n")
		b.WriteString("Decisions counted on chain. Each room is one question; every ")
		b.WriteString("ballot is a ranking, and the winner comes from an instant-runoff ")
		b.WriteString("count that anyone can recompute.\n\n")
		b.WriteString("```\nOpen(cur realm, slug, question string)\n")
		b.WriteString("AddOption(cur realm, slug, label string) int\n")
		b.WriteString("Vote(cur realm, slug, ranking string) int   // ranking = \"1,3\"\n")
		b.WriteString("Close(cur realm, slug)\n")
		b.WriteString("Result(slug string) (int, []RoundResult)\n```\n\n")
		if len(rooms) == 0 {
			b.WriteString("_No rooms yet._\n")
			return b.String()
		}
		b.WriteString("| Room | Question | Options | Ballots | State | Winner |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, r := range rooms {
			state := "open"
			if !r.Open {
				state = "closed"
			}
			b.WriteString("| [" + r.Slug + "](/r/" + curPath() + "/" + r.Slug + ") | " +
				escape(r.Question) + " | " + strconv.Itoa(len(r.Options)) + " | " +
				strconv.Itoa(len(r.Ballots)) + " | " + state + " | " + escape(WinnerLabel(r.Slug)) + " |\n")
		}
		return b.String()
	}

	r, ok := roomBy[path]
	if !ok {
		return "# RankRoom\n\n_No such room: " + escape(path) + "_\n"
	}
	b.WriteString("# " + escape(r.Question) + "\n\n")
	b.WriteString("- **Room:** `" + r.Slug + "`\n")
	b.WriteString("- **Opened by:** `" + r.Owner + "`\n")
	if r.Open {
		b.WriteString("- **Voting:** open\n")
	} else {
		b.WriteString("- **Voting:** closed\n")
	}
	b.WriteString("- **Ballots cast:** " + strconv.Itoa(len(r.Ballots)) + "\n\n")

	b.WriteString("## Options\n\n")
	if len(r.Options) == 0 {
		b.WriteString("_No options yet._\n\n")
	} else {
		b.WriteString("| ID | Option |\n| --- | --- |\n")
		for _, o := range r.Options {
			b.WriteString("| " + strconv.Itoa(o.ID) + " | " + escape(o.Label) + " |\n")
		}
		b.WriteString("\n")
	}

	winner, rounds := Result(r.Slug)
	b.WriteString("## Count\n\n")
	if len(rounds) == 0 {
		b.WriteString("_No winner yet: ")
		if len(r.Options) == 0 {
			b.WriteString("no options on the agenda")
		} else {
			b.WriteString("no ballots cast")
		}
		b.WriteString("._\n\n")
	} else {
		b.WriteString("Instant runoff: the fewest first preferences drop out each round and ")
		b.WriteString("their ballots transfer to the next option those voters ranked. ")
		b.WriteString("A tie for last place drops the higher option ID.\n\n")
		for _, rr := range rounds {
			b.WriteString("**Round " + strconv.Itoa(rr.Round) + "** — ")
			b.WriteString(strconv.Itoa(rr.Total) + " ballots live, majority at " +
				strconv.Itoa(rr.Majority) + "\n\n")
			b.WriteString("| Option | Votes |\n| --- | --- |\n")
			for i, id := range rr.Active {
				b.WriteString("| " + escape(labelOf(r, id)) + " | " + strconv.Itoa(rr.Counts[i]) + " |\n")
			}
			b.WriteString("\n")
			if rr.Exhausted > 0 {
				b.WriteString(strconv.Itoa(rr.Exhausted) + " ballot(s) had no option left in play.\n\n")
			}
			if rr.Winner >= 0 {
				b.WriteString("**Winner: " + escape(labelOf(r, rr.Winner)) + "**")
				if len(rounds) > 1 {
					b.WriteString(" (after " + strconv.Itoa(len(rounds)) + " rounds)")
				}
				b.WriteString("\n\n")
			} else if rr.Eliminated >= 0 {
				b.WriteString("Eliminated: " + escape(labelOf(r, rr.Eliminated)) + " — its ballots transfer.\n\n")
			}
		}
		_ = winner
	}

	b.WriteString("## Ballots\n\n")
	if len(r.Ballots) == 0 {
		b.WriteString("_None yet._\n")
	} else {
		shown := len(r.Ballots)
		if shown > renderBallots {
			shown = renderBallots
		}
		b.WriteString("One ballot per address; a later ballot from the same address replaces the earlier one.\n\n")
		for i := 0; i < shown; i++ {
			bl := r.Ballots[i]
			parts := make([]string, len(bl.Ranking))
			for k, id := range bl.Ranking {
				parts[k] = labelOf(r, id)
			}
			b.WriteString("- `" + bl.Voter + "` at block " + strconv.FormatInt(bl.Height, 10) +
				": " + escape(strings.Join(parts, " > ")) + "\n")
		}
		if len(r.Ballots) > shown {
			b.WriteString("- _… " + strconv.Itoa(len(r.Ballots)-shown) + " more_\n")
		}
	}
	return b.String()
}

func labelOf(r *Room, id int) string {
	for _, o := range r.Options {
		if o.ID == id {
			return o.Label
		}
	}
	return "#" + strconv.Itoa(id)
}

// curPath is the realm's own path, so links in the index resolve to this
// deployment instead of a hardcoded one.
func curPath() string {
	return unsafe.CurrentRealm().PkgPath()
}

func escape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "|", "\\|")
	return s
}
