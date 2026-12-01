package governance

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/access/v1"
	policy "gno.land/p/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/governance/v1"
	"gno.land/r/g1asfwry7jqdv5ae5xdm0aduxmn8e6vg7nhdz4qz/realm/project/v1"
)

type proposal struct {
	id         string
	projectID  string
	title      string
	motion     string
	eligible   map[address]bool
	ballots    map[address]string
	yes        int64
	no         int64
	abstain    int64
	quorum     int64
	approval   int64
	deadline   int64
	status     string
}

var voters = make(map[string][]address)
var proposals = make(map[string]*proposal)
var history = make(map[string][]string)

func actor(cur realm) address {
	if !cur.Previous().IsUserCall() || len(unsafe.OriginSend()) > 0 {
		panic("governance requires a direct wallet call without funds")
	}
	return cur.Previous().Address()
}

func SetVoter(cur realm, projectID string, account address, enabled bool) {
	if project.Access(projectID, actor(cur)) != "owner" || !account.IsValid() {
		panic("only the project owner can update the electorate")
	}
	group := voters[projectID]
	for i, addr := range group {
		if addr == account {
			if !enabled {
				voters[projectID] = append(group[:i], group[i+1:]...)
			}
			return
		}
	}
	if enabled {
		if len(group) >= 100 {
			panic("electorate is full")
		}
		voters[projectID] = append(group, account)
	}
	chain.Emit("GovernanceElectorateUpdated", "project", projectID, "voter", string(account), "enabled", strconv.FormatBool(enabled))
}

func Propose(cur realm, projectID string, id string, title string, motion string, deadline int64, quorum int64, approval int64) {
	author := actor(cur)
	if !project.HasRole(projectID, author, access.Maintainer) {
		panic("only project maintainers can open proposals")
	}
	key := projectID + "/" + id
	group := voters[projectID]
	now := time.Now().Unix()
	if len(group) == 0 || !access.ID(id) || !access.Text(title, 120) || !access.Text(motion, 1000) || strings.TrimSpace(title) == "" ||
		proposals[key] != nil || deadline <= now || deadline > now+90*86400 ||
		quorum < 1 || quorum > 10000 || approval < 5001 || approval > 10000 {
		panic("invalid proposal, thresholds, or electorate")
	}
	eligible := make(map[address]bool)
	for _, voter := range group {
		eligible[voter] = true
	}
	p := &proposal{id: id, projectID: projectID, title: title, motion: motion, eligible: eligible, ballots: make(map[address]string),
		deadline: deadline, quorum: quorum, approval: approval, status: "open"}
	proposals[key] = p
	history[projectID] = append(history[projectID], key)
	chain.Emit("GovernanceProposalOpened", "project", projectID, "proposal", id)
}

func Vote(cur realm, projectID string, id string, choice string) {
	voter := actor(cur)
	p := proposals[projectID+"/"+id]
	if p == nil || !p.eligible[voter] || p.ballots[voter] != "" || time.Now().Unix() >= p.deadline {
		panic("ballot is unavailable")
	}
	switch choice {
	case "yes":
		p.yes++
	case "no":
		p.no++
	case "abstain":
		p.abstain++
	default:
		panic("unknown vote choice")
	}
	p.ballots[voter] = choice
	chain.Emit("GovernanceVoteRecorded", "project", projectID, "proposal", id, "voter", string(voter), "choice", choice)
}

func Finalize(cur realm, projectID string, id string) {
	actor(cur)
	p := proposals[projectID+"/"+id]
	if p == nil || p.status != "open" || time.Now().Unix() < p.deadline {
		panic("proposal is not ready to finalize")
	}
	p.status = "rejected"
	if policy.Passes(int64(len(p.eligible)), p.yes, p.no, p.abstain, p.quorum, p.approval) {
		p.status = "passed"
	}
	chain.Emit("GovernanceProposalFinalized", "project", projectID, "proposal", id, "status", p.status)
}

func encode(p *proposal) string {
	return `{"id":` + strconv.Quote(p.id) + `,"title":` + strconv.Quote(p.title) + `,"motion":` + strconv.Quote(p.motion) +
		`,"status":` + strconv.Quote(p.status) + `,"yes":` + strconv.FormatInt(p.yes, 10) + `,"no":` + strconv.FormatInt(p.no, 10) +
		`,"abstain":` + strconv.FormatInt(p.abstain, 10) + `,"deadline":` + strconv.FormatInt(p.deadline, 10) +
		`,"quorum":` + strconv.FormatInt(p.quorum, 10) + `,"approval":` + strconv.FormatInt(p.approval, 10) +
		`,"voters":` + strconv.Itoa(len(p.eligible)) + "}"
}

func Read(projectID string, id string) string {
	if p := proposals[projectID+"/"+id]; p != nil {
		return encode(p)
	}
	return "null"
}

func List(projectID string, offset int) string {
	if offset < 0 {
		panic("invalid offset")
	}
	items := history[projectID]
	rows := make([]string, 0, 20)
	for i := len(items)-1-offset; i >= 0 && len(rows) < 20; i-- {
		rows = append(rows, encode(proposals[items[i]]))
	}
	return "[" + strings.Join(rows, ",") + "]"
}

func Voters(projectID string) string {
	group := voters[projectID]
	rows := make([]string, 0, len(group))
	for _, addr := range group {
		rows = append(rows, strconv.Quote(string(addr)))
	}
	return "[" + strings.Join(rows, ",") + "]"
}

func Render(projectID string) string {
	return "# Realm Governance\n\n" + strconv.Itoa(len(history[projectID])) + " project proposals.\n\nView and cast ballots in Realm."
}
