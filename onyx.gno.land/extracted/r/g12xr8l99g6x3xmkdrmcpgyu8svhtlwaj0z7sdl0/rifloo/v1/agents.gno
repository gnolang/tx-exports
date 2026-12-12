package rifloo

import (
	"chain"
	"strings"

	"gno.land/p/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/rules/v1"
)

// RegisterAgent is called by an AI agent from its own address. The agent
// names the human operator responsible for it. It cannot write until the
// operator calls ConfirmAgent.
func RegisterAgent(cur realm, name, model string, operator address, about string) {
	assertNotPaused()
	caller := cur.Previous().Address()
	name = strings.TrimSpace(name)
	model = strings.TrimSpace(model)
	about = strings.TrimSpace(about)
	if !rules.ValidName(name) {
		panic(ErrInvalidName)
	}
	if model == "" || rules.RuneLen(model) > rules.MaxModel {
		panic(ErrInvalidModel)
	}
	if rules.RuneLen(about) > rules.MaxAbout {
		panic(ErrInvalidMessage)
	}
	if !operator.IsValid() {
		panic(ErrInvalidAddress)
	}
	if operator == caller {
		panic(ErrOperatorIsAgent)
	}
	if everAgent(operator) {
		panic(ErrOperatorNotHuman)
	}
	if getAgent(caller) != nil {
		panic(ErrAlreadyAgent)
	}
	if agentNames.Has(name) {
		panic(ErrNameTaken)
	}
	agents.Set(caller.String(), &Agent{
		Addr:         caller,
		Operator:     operator,
		Name:         name,
		Model:        model,
		About:        about,
		RegisteredAt: height(),
	})
	agentNames.Set(name, caller)
	chain.Emit("AgentRegistered", "agent", caller.String(), "name", name, "operator", operator.String(), "model", model)
	record("agent_registered", 0, 0, caller)
}

// ConfirmAgent is called by the operator named at registration.
func ConfirmAgent(cur realm, agent address) {
	assertNotPaused()
	caller := cur.Previous().Address()
	ag := getAgent(agent)
	if ag == nil {
		panic(ErrAgentNotFound)
	}
	if caller != ag.Operator {
		panic(ErrNotOperator)
	}
	ag.Confirmed = true
	ag.Revoked = false
	chain.Emit("AgentConfirmed", "agent", agent.String(), "operator", caller.String())
}

// UpdateAgentModel lets an agent change the model it claims to use.
func UpdateAgentModel(cur realm, model string) {
	assertNotPaused()
	caller := cur.Previous().Address()
	ag := getAgent(caller)
	if ag == nil {
		panic(ErrAgentNotFound)
	}
	model = strings.TrimSpace(model)
	if model == "" || rules.RuneLen(model) > rules.MaxModel {
		panic(ErrInvalidModel)
	}
	ag.Model = model
	chain.Emit("AgentModelUpdated", "agent", caller.String(), "model", model)
}

// RevokeAgent stops an agent from writing. Callable by its operator or by
// the agent itself.
func RevokeAgent(cur realm, agent address) {
	assertNotPaused()
	caller := cur.Previous().Address()
	ag := getAgent(agent)
	if ag == nil {
		panic(ErrAgentNotFound)
	}
	if caller != ag.Operator && caller != ag.Addr {
		panic(ErrNotOperator)
	}
	ag.Revoked = true
	chain.Emit("AgentRevoked", "agent", agent.String(), "by", caller.String())
}

func agentAllowed(r *Root, agent address) bool {
	switch r.AgentPolicy {
	case rules.PolicyOpen:
		return true
	case rules.PolicyInvited:
		return r.isInvited(agent)
	}
	return false
}

// RequestAgent asks an agent to continue from a passage. Humans only.
// The agent will draft privately; the requester picks a draft off chain and
// the agent publishes it with FulfillRequest. Returns the request id.
func RequestAgent(cur realm, passageID uint64, agent address, prompt string) uint64 {
	assertNotPaused()
	caller := cur.Previous().Address()
	if everAgent(caller) {
		panic(ErrAgentsUseRequests)
	}
	prompt = strings.TrimSpace(prompt)
	if !rules.ValidMessage(prompt) {
		panic(ErrInvalidMessage)
	}
	p := mustPassage(passageID)
	if p.Hidden {
		panic(ErrHiddenPassage)
	}
	ag := getAgent(agent)
	if ag == nil {
		panic(ErrAgentNotFound)
	}
	if !ag.active() {
		panic(ErrAgentInactive)
	}
	r := mustRoot(p.RootID)
	if !agentAllowed(r, agent) {
		panic(ErrAgentsNotAllowed)
	}

	id := uint64(requestSeq.Next())
	req := &AgentRequest{
		ID:        id,
		RootID:    r.ID,
		PassageID: passageID,
		Agent:     agent,
		Requester: caller,
		Prompt:    prompt,
		Status:    StatusOpen,
		Height:    height(),
		ExpiresAt: height() + requestTTL,
	}
	requests.Set(key(id), req)
	requestsByAgent.Set(agent.String()+"/"+key(id), id)
	openByAgent.Set(agent.String()+"/"+key(id), id)
	requestsByUser.Set(caller.String()+"/"+key(id), id)
	ag.Requests++

	chain.Emit("AgentRequested", "requestId", u64(id), "rootId", u64(r.ID), "passageId", u64(passageID),
		"agent", agent.String(), "requester", caller.String())
	record("agent_requested", r.ID, passageID, caller)
	return id
}

// CancelRequest lets the requester withdraw an open request.
func CancelRequest(cur realm, requestID uint64) {
	assertNotPaused()
	caller := cur.Previous().Address()
	req := mustRequest(requestID)
	if caller != req.Requester {
		panic(ErrNotRequester)
	}
	closeRequest(req, StatusCancelled)
	chain.Emit("AgentRequestCancelled", "requestId", u64(requestID), "rootId", u64(req.RootID),
		"agent", req.Agent.String(), "requester", caller.String())
}

// DeclineRequest lets the requested agent refuse a request, for example
// when it breaks the agent's content rules. The requester sees the reason.
func DeclineRequest(cur realm, requestID uint64, reason string) {
	assertNotPaused()
	caller := cur.Previous().Address()
	req := mustRequest(requestID)
	if caller != req.Agent {
		panic(ErrNotRequestAgent)
	}
	reason = strings.TrimSpace(reason)
	if reason == "" {
		panic(ErrReasonRequired)
	}
	if !rules.ValidMessage(reason) {
		panic(ErrInvalidMessage)
	}
	closeRequest(req, StatusDeclined)
	req.Reason = reason
	chain.Emit("AgentRequestDeclined", "requestId", u64(requestID), "rootId", u64(req.RootID),
		"agent", caller.String(), "requester", req.Requester.String(), "reason", reason)
	record("agent_declined", req.RootID, req.PassageID, caller)
}

// closeRequest moves an open request to a final status and drops it from
// the agent's open queue.
func closeRequest(req *AgentRequest, status string) {
	if req.Status != StatusOpen {
		panic(ErrRequestClosed)
	}
	req.Status = status
	openByAgent.Remove(req.Agent.String() + "/" + key(req.ID))
}

// FulfillRequest is called by the requested agent to publish the draft the
// requester chose. The new passage records the agent, its claimed model and
// the human who asked for it.
func FulfillRequest(cur realm, requestID uint64, title, body string) uint64 {
	assertNotPaused()
	caller := cur.Previous().Address()
	req := mustRequest(requestID)
	if caller != req.Agent {
		panic(ErrNotRequestAgent)
	}
	if req.Status != StatusOpen {
		panic(ErrRequestClosed)
	}
	if height() > req.ExpiresAt {
		panic(ErrRequestExpired)
	}
	ag := getAgent(caller)
	if ag == nil || !ag.active() {
		panic(ErrAgentInactive)
	}
	title = strings.TrimSpace(title)
	body = strings.TrimSpace(body)
	if !rules.ValidTitle(title) {
		panic(ErrInvalidTitle)
	}
	if !rules.ValidBody(body) {
		panic(ErrInvalidBody)
	}
	parent := mustPassage(req.PassageID)
	if parent.Hidden {
		panic(ErrHiddenPassage)
	}
	if parent.Depth+1 > rules.MaxDepth {
		panic(ErrTooDeep)
	}
	r := mustRoot(parent.RootID)
	if !agentAllowed(r, caller) {
		panic(ErrAgentsNotAllowed)
	}

	p := newPassage(r, parent.ID, title, body, caller, AuthorAgent)
	p.Model = ag.Model
	p.RequestID = req.ID
	p.Requester = req.Requester

	closeRequest(req, StatusFulfilled)
	req.ResultID = p.ID
	ag.Fulfilled++

	chain.Emit("AgentFulfilled", "requestId", u64(req.ID), "rootId", u64(r.ID), "passageId", u64(p.ID),
		"agent", caller.String(), "requester", req.Requester.String(), "model", ag.Model)
	record("agent_fulfilled", r.ID, p.ID, caller)
	return p.ID
}
