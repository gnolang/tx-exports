package hearthstead

import (
	"testing"
)

var agentKey = chainAddr(950)

func TestAgentPlaysAndIsMarked(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeAgent(cross(cur), agentKey, 24)
	if !villagers[alice].Agent || !AgentPlaying(alice) {
		t.Fatal("agent not recorded")
	}

	// The agent acts for Alice but cannot move value out.
	testing.SetRealm(testing.NewUserRealm(agentKey))
	Forage(cross(cur))
	eq(t, "agent foraged for Alice", villagers[alice].Forages, 1)
	mustAbort(t, "own wallet", func() { AuthorizeAgent(cross(cur), chainAddr(951), 2) })
	mustAbort(t, "own wallet", func() { DeclareAgent(cross(cur)) })

	out := Render("api/live/alice")
	mustHave(t, out, `"agentLive":true`, `"teams":{"humans":[1,`, `"ai":[1,`, `"aiLeaders":[{"name":"Alice"`)
	mustHave(t, Render("v/alice"), "AI agent is playing")

	// A normal game session takes the controls back; the mark stays.
	testing.SetRealm(testing.NewUserRealm(alice))
	AuthorizeSession(cross(cur), sessKey, 24)
	if AgentPlaying(alice) || !villagers[alice].Agent {
		t.Fatal("session should replace the agent and keep the mark")
	}
	mustHave(t, Render("v/alice"), "has been played by an AI agent")

	// An agent with its own wallet declares itself.
	testing.SetRealm(testing.NewUserRealm(bob))
	DeclareAgent(cross(cur))
	mustHave(t, Render("api/live"), `"ai":[2,`)
	mustHave(t, Render(""), "🤖")
}
