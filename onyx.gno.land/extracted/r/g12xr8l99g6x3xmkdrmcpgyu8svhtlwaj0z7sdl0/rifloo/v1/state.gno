package rifloo

import (
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Requests expire after this many blocks if no agent fulfils them.
const requestTTL int64 = 20000

// Activity feed keeps only the most recent entries.
const maxActivity = 200

var (
	admin   address
	paused  bool
	pkgPath string

	rootSeq     seqid.ID
	passageSeq  seqid.ID
	proposalSeq seqid.ID
	requestSeq  seqid.ID
	releaseSeq  seqid.ID
	activitySeq seqid.ID

	roots           *avl.Tree // rootKey -> *Root
	rootsByActivity *avl.Tree // pad(lastActivity)/rootKey -> rootID
	rootsByOwner    *avl.Tree // owner/rootKey -> rootID
	passages        *avl.Tree // passageKey -> *Passage
	passagesByRoot  *avl.Tree // rootKey/passageKey -> passageID
	children        *avl.Tree // parentKey/childKey -> childID
	byAuthor        *avl.Tree // author/passageKey -> passageID
	proposals       *avl.Tree // proposalKey -> *Proposal
	proposalsByRoot *avl.Tree // rootKey/proposalKey -> proposalID
	openProposals   *avl.Tree // rootKey/proposalKey -> proposalID, open proposals only
	merges          *avl.Tree // rootKey/proposalKey -> *MergeRecord
	signals         *avl.Tree // passageKey/address -> true
	agents          *avl.Tree // address -> *Agent
	agentNames      *avl.Tree // name -> address
	requests        *avl.Tree // requestKey -> *AgentRequest
	requestsByAgent *avl.Tree // agent/requestKey -> requestID
	openByAgent     *avl.Tree // agent/requestKey -> requestID, open requests only
	requestsByUser  *avl.Tree // requester/requestKey -> requestID
	releases        *avl.Tree // releaseKey -> *Release
	releasesByRoot  *avl.Tree // rootKey/releaseKey -> releaseID
	users           *avl.Tree // address -> *UserStats
	rootContribs    *avl.Tree // rootKey/address -> passage count
	activity        *avl.Tree // activityKey -> *Activity
)

func init() {
	// During package deployment the origin caller is the deployer.
	admin = unsafe.OriginCaller()
	pkgPath = unsafe.CurrentRealm().PkgPath()
	resetState()
	initRouter()
}

// resetState (re)initialises every collection. Used by init and tests.
func resetState() {
	paused = false
	rootSeq = 0
	passageSeq = 0
	proposalSeq = 0
	requestSeq = 0
	releaseSeq = 0
	activitySeq = 0

	roots = avl.NewTree()
	rootsByActivity = avl.NewTree()
	rootsByOwner = avl.NewTree()
	passages = avl.NewTree()
	passagesByRoot = avl.NewTree()
	children = avl.NewTree()
	byAuthor = avl.NewTree()
	proposals = avl.NewTree()
	proposalsByRoot = avl.NewTree()
	openProposals = avl.NewTree()
	merges = avl.NewTree()
	signals = avl.NewTree()
	agents = avl.NewTree()
	agentNames = avl.NewTree()
	requests = avl.NewTree()
	requestsByAgent = avl.NewTree()
	openByAgent = avl.NewTree()
	requestsByUser = avl.NewTree()
	releases = avl.NewTree()
	releasesByRoot = avl.NewTree()
	users = avl.NewTree()
	rootContribs = avl.NewTree()
	activity = avl.NewTree()
}

// ---- lookups (panic when missing) ----

func mustRoot(id uint64) *Root {
	v := roots.Get(key(id))
	if v == nil {
		panic(ErrRootNotFound)
	}
	return v.(*Root)
}

func mustPassage(id uint64) *Passage {
	v := passages.Get(key(id))
	if v == nil {
		panic(ErrPassageNotFound)
	}
	return v.(*Passage)
}

func mustProposal(id uint64) *Proposal {
	v := proposals.Get(key(id))
	if v == nil {
		panic(ErrProposalNotFound)
	}
	return v.(*Proposal)
}

func mustRequest(id uint64) *AgentRequest {
	v := requests.Get(key(id))
	if v == nil {
		panic(ErrRequestNotFound)
	}
	return v.(*AgentRequest)
}

func mustRelease(id uint64) *Release {
	v := releases.Get(key(id))
	if v == nil {
		panic(ErrReleaseNotFound)
	}
	return v.(*Release)
}

func getAgent(a address) *Agent {
	v := agents.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*Agent)
}

// isAgent reports whether a is a registered, non-revoked agent address.
func isAgent(a address) bool {
	ag := getAgent(a)
	return ag != nil && !ag.Revoked
}

// everAgent reports whether a was ever registered as an agent. Human-only
// actions check this, so a revoked agent can't keep writing as a "human".
func everAgent(a address) bool {
	return getAgent(a) != nil
}

func userStats(a address) *UserStats {
	v := users.Get(a.String())
	if v != nil {
		return v.(*UserStats)
	}
	u := &UserStats{FirstSeen: height()}
	users.Set(a.String(), u)
	return u
}

// ---- shared mutations ----

// touchRoot updates the Root's activity index.
func touchRoot(r *Root) {
	rootsByActivity.Remove(pad(r.LastActivity) + "/" + key(r.ID))
	r.LastActivity = height()
	rootsByActivity.Set(pad(r.LastActivity)+"/"+key(r.ID), r.ID)
}

// countContribution records that author wrote a passage in root r.
func countContribution(r *Root, author address) {
	k := key(r.ID) + "/" + author.String()
	v := rootContribs.Get(k)
	if v == nil {
		rootContribs.Set(k, 1)
		r.Contributors++
		return
	}
	rootContribs.Set(k, v.(int)+1)
}

// newPassage stores a passage and all its indexes.
func newPassage(r *Root, parentID uint64, title, body string, author address, authorType string) *Passage {
	depth := 0
	if parentID != 0 {
		parent := mustPassage(parentID)
		depth = parent.Depth + 1
		parent.Children++
	}
	id := uint64(passageSeq.Next())
	p := &Passage{
		ID:         id,
		RootID:     r.ID,
		ParentID:   parentID,
		Depth:      depth,
		Title:      title,
		Body:       body,
		Author:     author,
		AuthorType: authorType,
		Height:     height(),
	}
	passages.Set(key(id), p)
	passagesByRoot.Set(key(r.ID)+"/"+key(id), id)
	byAuthor.Set(author.String()+"/"+key(id), id)
	if parentID != 0 {
		children.Set(key(parentID)+"/"+key(id), id)
	}
	r.Passages++
	countContribution(r, author)
	userStats(author).Passages++
	touchRoot(r)
	return p
}

func record(kind string, rootID, passageID uint64, actor address) {
	k := activitySeq.Next().String()
	activity.Set(k, &Activity{Kind: kind, RootID: rootID, PassageID: passageID, Actor: actor, Height: height()})
	for activity.Size() > maxActivity {
		first, _ := activity.GetByIndex(0)
		activity.Remove(first)
	}
}

func assertNotPaused() {
	if paused {
		panic(ErrPaused)
	}
}
