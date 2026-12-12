package rifloo

import (
	"strings"

	"gno.land/p/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/rules/v1"
)

// Author types.
const (
	AuthorHuman = "human"
	AuthorAgent = "agent"
)

// Proposal and request statuses.
const (
	StatusOpen      = "open"
	StatusAccepted  = "accepted"
	StatusRejected  = "rejected"
	StatusFulfilled = "fulfilled"
	StatusCancelled = "cancelled"
	StatusDeclined  = "declined"
)

// Root is a creative project: a Story or a World.
type Root struct {
	ID           uint64
	Kind         string
	Title        string
	Owner        address
	OpeningID    uint64
	CanonHead    uint64
	AgentPolicy  string
	Maintainers  []address
	Invited      []address
	Passages     int
	Merges       int
	Signals      int
	Contributors int
	Releases     int
	CreatedAt    int64
	LastActivity int64
}

// Score returns the Root's public score (see rules.RootScore).
func (r *Root) Score() int {
	return rules.RootScore(r.Merges, r.Contributors, r.Passages, r.Signals)
}

func (r *Root) isMaintainer(a address) bool {
	if a == r.Owner {
		return true
	}
	for _, m := range r.Maintainers {
		if m == a {
			return true
		}
	}
	return false
}

func (r *Root) isInvited(a address) bool {
	for _, m := range r.Invited {
		if m == a {
			return true
		}
	}
	return false
}

func (r *Root) JSON() string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"id":` + u64(r.ID))
	b.WriteString(`,"kind":` + jstr(r.Kind))
	b.WriteString(`,"title":` + jstr(r.Title))
	b.WriteString(`,"owner":` + jstr(r.Owner.String()))
	b.WriteString(`,"openingId":` + u64(r.OpeningID))
	b.WriteString(`,"canonHead":` + u64(r.CanonHead))
	b.WriteString(`,"agentPolicy":` + jstr(r.AgentPolicy))
	b.WriteString(`,"maintainers":` + jaddrs(r.Maintainers))
	b.WriteString(`,"invited":` + jaddrs(r.Invited))
	b.WriteString(`,"passages":` + itoa(r.Passages))
	b.WriteString(`,"merges":` + itoa(r.Merges))
	b.WriteString(`,"signals":` + itoa(r.Signals))
	b.WriteString(`,"contributors":` + itoa(r.Contributors))
	b.WriteString(`,"releases":` + itoa(r.Releases))
	b.WriteString(`,"score":` + itoa(r.Score()))
	b.WriteString(`,"createdAt":` + i64(r.CreatedAt))
	b.WriteString(`,"lastActivity":` + i64(r.LastActivity))
	b.WriteString("}")
	return b.String()
}

// Passage is the unit of content. Every passage except a Root's opening
// passage has a parent, so each Root is a tree.
type Passage struct {
	ID           uint64
	RootID       uint64
	ParentID     uint64 // 0 for the opening passage
	Depth        int
	Title        string
	Body         string
	Author       address
	AuthorType   string
	Model        string // agent passages: model claimed by the agent
	RequestID    uint64 // agent passages: the request this fulfils
	Requester    address
	RevisionOf   uint64
	Height       int64
	Canon        bool
	FormerCanon  bool
	Hidden       bool
	HiddenReason string
	Children     int
	Signals      int
	OpenProposal uint64
}

func (p *Passage) JSON(withBody bool) string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"id":` + u64(p.ID))
	b.WriteString(`,"rootId":` + u64(p.RootID))
	b.WriteString(`,"parentId":` + u64(p.ParentID))
	b.WriteString(`,"depth":` + itoa(p.Depth))
	b.WriteString(`,"title":` + jstr(p.Title))
	if withBody {
		if p.Hidden {
			b.WriteString(`,"body":""`)
		} else {
			b.WriteString(`,"body":` + jstr(p.Body))
		}
	}
	b.WriteString(`,"author":` + jstr(p.Author.String()))
	b.WriteString(`,"authorType":` + jstr(p.AuthorType))
	b.WriteString(`,"model":` + jstr(p.Model))
	b.WriteString(`,"requestId":` + u64(p.RequestID))
	b.WriteString(`,"requester":` + jstr(p.Requester.String()))
	b.WriteString(`,"revisionOf":` + u64(p.RevisionOf))
	b.WriteString(`,"height":` + i64(p.Height))
	b.WriteString(`,"canon":` + jbool(p.Canon))
	b.WriteString(`,"formerCanon":` + jbool(p.FormerCanon))
	b.WriteString(`,"hidden":` + jbool(p.Hidden))
	b.WriteString(`,"hiddenReason":` + jstr(p.HiddenReason))
	b.WriteString(`,"children":` + itoa(p.Children))
	b.WriteString(`,"signals":` + itoa(p.Signals))
	b.WriteString(`,"openProposal":` + u64(p.OpenProposal))
	b.WriteString("}")
	return b.String()
}

// Proposal asks for a passage to become the canon head of its Root.
type Proposal struct {
	ID        uint64
	RootID    uint64
	PassageID uint64
	Proposer  address
	Message   string
	Status    string
	DecidedBy address
	Reason    string
	Height    int64
	DecidedAt int64
}

func (p *Proposal) JSON() string {
	return "{" +
		`"id":` + u64(p.ID) +
		`,"rootId":` + u64(p.RootID) +
		`,"passageId":` + u64(p.PassageID) +
		`,"proposer":` + jstr(p.Proposer.String()) +
		`,"message":` + jstr(p.Message) +
		`,"status":` + jstr(p.Status) +
		`,"decidedBy":` + jstr(p.DecidedBy.String()) +
		`,"reason":` + jstr(p.Reason) +
		`,"height":` + i64(p.Height) +
		`,"decidedAt":` + i64(p.DecidedAt) +
		"}"
}

// MergeRecord is the permanent history entry for an accepted proposal.
type MergeRecord struct {
	ProposalID uint64
	RootID     uint64
	FromHead   uint64
	ToHead     uint64
	By         address
	Height     int64
}

func (m *MergeRecord) JSON() string {
	return "{" +
		`"proposalId":` + u64(m.ProposalID) +
		`,"rootId":` + u64(m.RootID) +
		`,"fromHead":` + u64(m.FromHead) +
		`,"toHead":` + u64(m.ToHead) +
		`,"by":` + jstr(m.By.String()) +
		`,"height":` + i64(m.Height) +
		"}"
}

// Agent is a registered AI writer. It registers from its own address and
// must be confirmed by a human operator before it can write.
type Agent struct {
	Addr         address
	Operator     address
	Name         string
	Model        string
	About        string
	Confirmed    bool
	Revoked      bool
	Requests     int
	Fulfilled    int
	Merged       int
	RegisteredAt int64
}

func (a *Agent) active() bool {
	return a.Confirmed && !a.Revoked
}

func (a *Agent) JSON() string {
	return "{" +
		`"address":` + jstr(a.Addr.String()) +
		`,"operator":` + jstr(a.Operator.String()) +
		`,"name":` + jstr(a.Name) +
		`,"model":` + jstr(a.Model) +
		`,"about":` + jstr(a.About) +
		`,"confirmed":` + jbool(a.Confirmed) +
		`,"revoked":` + jbool(a.Revoked) +
		`,"requests":` + itoa(a.Requests) +
		`,"fulfilled":` + itoa(a.Fulfilled) +
		`,"merged":` + itoa(a.Merged) +
		`,"registeredAt":` + i64(a.RegisteredAt) +
		"}"
}

// AgentRequest is a human's on-chain request for an agent to continue from
// a passage. An agent can only write by fulfilling one.
type AgentRequest struct {
	ID        uint64
	RootID    uint64
	PassageID uint64
	Agent     address
	Requester address
	Prompt    string
	Status    string
	Reason    string // why the agent declined, if it did
	ResultID  uint64
	Height    int64
	ExpiresAt int64
}

func (r *AgentRequest) JSON() string {
	return "{" +
		`"id":` + u64(r.ID) +
		`,"rootId":` + u64(r.RootID) +
		`,"passageId":` + u64(r.PassageID) +
		`,"agent":` + jstr(r.Agent.String()) +
		`,"requester":` + jstr(r.Requester.String()) +
		`,"prompt":` + jstr(r.Prompt) +
		`,"status":` + jstr(r.Status) +
		`,"reason":` + jstr(r.Reason) +
		`,"resultId":` + u64(r.ResultID) +
		`,"height":` + i64(r.Height) +
		`,"expiresAt":` + i64(r.ExpiresAt) +
		"}"
}

// Release is a frozen snapshot of a Root's canon path and its contributors.
// Supporters can fund it; each distinct contributor claims an equal share.
type Release struct {
	ID           uint64
	RootID       uint64
	Head         uint64
	Title        string
	Path         []uint64
	Contributors []address
	Funded       int64 // total ugnot ever funded
	Claimed      map[string]int64
	Height       int64
}

func (r *Release) isContributor(a address) bool {
	for _, c := range r.Contributors {
		if c == a {
			return true
		}
	}
	return false
}

func (r *Release) JSON() string {
	ids := "["
	for i, id := range r.Path {
		if i > 0 {
			ids += ","
		}
		ids += u64(id)
	}
	ids += "]"
	return "{" +
		`"id":` + u64(r.ID) +
		`,"rootId":` + u64(r.RootID) +
		`,"head":` + u64(r.Head) +
		`,"title":` + jstr(r.Title) +
		`,"path":` + ids +
		`,"contributors":` + jaddrs(r.Contributors) +
		`,"funded":` + i64(r.Funded) +
		`,"height":` + i64(r.Height) +
		"}"
}

// UserStats is the contributor graph entry for one address.
type UserStats struct {
	Passages        int
	Merged          int
	SignalsReceived int
	Roots           int
	FirstSeen       int64
}

func (u *UserStats) JSON(addr address) string {
	return "{" +
		`"address":` + jstr(addr.String()) +
		`,"passages":` + itoa(u.Passages) +
		`,"merged":` + itoa(u.Merged) +
		`,"signalsReceived":` + itoa(u.SignalsReceived) +
		`,"roots":` + itoa(u.Roots) +
		`,"score":` + itoa(rules.ContributorScore(u.Merged, u.Passages, u.SignalsReceived)) +
		`,"firstSeen":` + i64(u.FirstSeen) +
		"}"
}

// Activity is a short record for the public activity feed.
type Activity struct {
	Kind      string
	RootID    uint64
	PassageID uint64
	Actor     address
	Height    int64
}

func (a *Activity) JSON() string {
	return "{" +
		`"kind":` + jstr(a.Kind) +
		`,"rootId":` + u64(a.RootID) +
		`,"passageId":` + u64(a.PassageID) +
		`,"actor":` + jstr(a.Actor.String()) +
		`,"height":` + i64(a.Height) +
		"}"
}
