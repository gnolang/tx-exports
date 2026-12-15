package hush

import (
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

// ClientURL is the Hush web client, which makes identities and proofs in the browser.
const ClientURL = "https://sontrh.github.io/hush/"

// GroupCount and PollCount are the numbers of groups and polls; ids run from 1.
func GroupCount() int { return len(groups) }
func PollCount() int  { return len(polls) }

// Members returns the first n commitments of a group (all of them if n <= 0), comma-separated, in
// the order they joined: what a client needs to rebuild the tree and make a proof.
func Members(groupID uint64, n int) string {
	g := getGroup(groupID)
	if n <= 0 || n > g.tree.Size() {
		n = g.tree.Size()
	}
	out := make([]string, n)
	for i := 0; i < n; i++ {
		out[i] = hex.EncodeToString(g.tree.Leaf(i))
	}
	return strings.Join(out, ",")
}

// GroupJSON describes a group as JSON, with its last 100 polls.
func GroupJSON(groupID uint64) string {
	g := getGroup(groupID)
	return "{" + strings.Join([]string{
		field("id", utoa(g.id)),
		field("name", strconv.Quote(g.name)),
		field("admin", strconv.Quote(g.admin.String())),
		field("open", strconv.FormatBool(g.open)),
		field("members", strconv.Itoa(g.tree.Size())),
		field("root", strconv.Quote(hex.EncodeToString(g.tree.Root()))),
		field("polls", "["+joinU(lastN(g.polls, 100))+"]"),
	}, ",") + "}"
}

// PollJSON describes a poll as JSON, with everything a client needs to make a proof. Once the poll
// has started, root, members and depth are its snapshot: prove that you are among the first
// members of the group (see Members) at that depth. Before it starts, root is empty and members is
// how many have joined so far.
func PollJSON(pollID uint64) string {
	p := getPoll(pollID)
	opts := make([]string, len(p.options))
	for i, o := range p.options {
		opts[i] = strconv.Quote(o)
	}
	tally := make([]string, len(p.tally))
	for i, c := range p.tally {
		tally[i] = strconv.Itoa(c)
	}
	root, members, depth, started := p.snapshot()
	if !started {
		members = groups[p.group-1].tree.Size()
	}
	return "{" + strings.Join([]string{
		field("id", utoa(p.id)),
		field("group", utoa(p.group)),
		field("question", strconv.Quote(p.question)),
		field("options", "["+strings.Join(opts, ",")+"]"),
		field("root", strconv.Quote(hex.EncodeToString(root))),
		field("members", strconv.Itoa(members)),
		field("depth", strconv.Itoa(depth)),
		field("scope", strconv.Quote(hex.EncodeToString(p.scope))),
		field("starts", strconv.FormatInt(p.starts.Unix(), 10)),
		field("ends", strconv.FormatInt(p.ends.Unix(), 10)),
		field("started", strconv.FormatBool(started)),
		field("open", strconv.FormatBool(started && time.Now().Before(p.ends))),
		field("tally", "["+strings.Join(tally, ",")+"]"),
	}, ",") + "}"
}

func field(k, v string) string { return strconv.Quote(k) + ":" + v }

func joinU(ids []uint64) string {
	s := make([]string, len(ids))
	for i, id := range ids {
		s[i] = utoa(id)
	}
	return strings.Join(s, ",")
}

func lastN(ids []uint64, n int) []uint64 {
	if len(ids) > n {
		return ids[len(ids)-n:]
	}
	return ids
}
