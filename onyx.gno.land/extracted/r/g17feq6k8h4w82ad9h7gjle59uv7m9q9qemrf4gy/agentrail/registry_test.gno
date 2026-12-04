package agentrail
import (
    "testing"
    "strings"
)
func TestRegisterAgent(cur realm, t *testing.T) {
	id := RegisterAgent(
		cross(cur),
		"AgenTrail Assistant",
		"An AI assistant for discovering AI agents.",
		"Productivity",
		"Research, discovery, analysis",
	)

	if id != 1 {
		t.Fatalf("expected agent ID 1, got %d", id)
	}

	agent, found := GetAgent(id)

	if !found {
		t.Fatal("agent was not found")
	}

	if agent.Name != "AgenTrail Assistant" {
		t.Fatalf("unexpected agent name: %s", agent.Name)
	}

	if AgentCount() != 1 {
		t.Fatalf("expected 1 registered agent, got %d", AgentCount())
	}
}

func TestSearchAgents(cur realm, t *testing.T) {
	RegisterAgent(
		cross(cur),
		"Research Assistant",
		"An AI research agent.",
		"Research",
		"Web research and analysis",
	)

	results := SearchAgents("web research")

	if len(results) != 1 {
		t.Fatalf("expected 1 search result, got %d", len(results))
	}

	if results[0].Name != "Research Assistant" {
		t.Fatalf("unexpected search result: %s", results[0].Name)
	}
}
func TestUpdateAgent(cur realm, t *testing.T) {
	id := RegisterAgent(
		cross(cur),
		"Update Test Agent",
		"Original description.",
		"Research",
		"Research",
	)

	updated := UpdateAgent(
		cross(cur),
		id,
		"Updated Research Agent",
		"Updated description.",
		"Productivity",
		"Research, analysis and automation",
	)

	if !updated {
		t.Fatal("agent update failed")
	}

	agent, found := GetAgent(id)

	if !found {
		t.Fatal("updated agent was not found")
	}

	if agent.Name != "Updated Research Agent" {
		t.Fatalf("unexpected agent name: %s", agent.Name)
	}

	if agent.Category != "Productivity" {
		t.Fatalf("unexpected category: %s", agent.Category)
	}
}

func TestEndorseAgentRejectsSelfEndorsement(cur realm, t *testing.T) {
    id := RegisterAgent(
        cross(cur),
        "Self Endorsement Test",
        "Testing self endorsement protection.",
        "Research",
        "Research and analysis",
    )

    endorsed := EndorseAgent(cross(cur), id)

    if endorsed {
        t.Fatal("agent owner should not be able to endorse their own agent")
    }

    if GetEndorsementCount(id) != 0 {
        t.Fatal("self endorsement should not increase endorsement count")
    }
}

func TestPublishVersion(cur realm, t *testing.T) {
    id := RegisterAgent(
        cross(cur),
        "Version Test Agent",
        "Testing version publishing.",
        "Productivity",
        "Research and automation",
    )

    published := PublishVersion(
        cross(cur),
        id,
        "1.0.0",
        "Initial release.",
    )

    if !published {
        t.Fatal("version publishing failed")
    }

    history := GetVersionHistory(id)

    if len(history) != 1 {
        t.Fatalf("expected 1 version, got %d", len(history))
    }

    if history[0].Version != "1.0.0" {
        t.Fatalf("unexpected version: %s", history[0].Version)
    }
}

func TestGetDeveloperStats(cur realm, t *testing.T) {
    id := RegisterAgent(
        cross(cur),
        "Developer Stats Test",
        "Testing developer statistics.",
        "Research",
        "Research and analysis",
    )

    agent, found := GetAgent(id)

    if !found {
        t.Fatal("agent was not found")
    }

    agentCount, totalEndorsements, verifiedAgents :=
        GetDeveloperStats(agent.Owner)

    if agentCount < 1 {
        t.Fatalf("expected at least 1 agent, got %d", agentCount)
    }

    if totalEndorsements < 0 {
        t.Fatalf("invalid endorsement count: %d", totalEndorsements)
    }

    if verifiedAgents < 0 {
        t.Fatalf("invalid verified agent count: %d", verifiedAgents)
    }
}

func TestDuplicateVersionRejected(cur realm, t *testing.T) {
    id := RegisterAgent(
        cross(cur),
        "Duplicate Version Test",
        "Testing duplicate version protection.",
        "Research",
        "Research and analysis",
    )

    first := PublishVersion(
        cross(cur),
        id,
        "1.0.0",
        "Initial release.",
    )

    if !first {
        t.Fatal("first version publishing failed")
    }

    second := PublishVersion(
        cross(cur),
        id,
        "1.0.0",
        "Attempting duplicate release.",
    )

    if second {
        t.Fatal("duplicate version should have been rejected")
    }

    history := GetVersionHistory(id)

    if len(history) != 1 {
        t.Fatalf("expected 1 version in history, got %d", len(history))
    }
}

func TestNonexistentAgentOperations(cur realm, t *testing.T) {
    nonexistentID := 999999

    updated := UpdateAgent(
        cross(cur),
        nonexistentID,
        "Fake Agent",
        "This agent does not exist.",
        "Research",
        "Research",
    )

    if updated {
        t.Fatal("updating a nonexistent agent should fail")
    }

    published := PublishVersion(
        cross(cur),
        nonexistentID,
        "1.0.0",
        "Fake release.",
    )

    if published {
        t.Fatal("publishing a version for a nonexistent agent should fail")
    }

    endorsed := EndorseAgent(cross(cur), nonexistentID)

    if endorsed {
        t.Fatal("endorsing a nonexistent agent should fail")
    }
}

func TestFilterAgentsByCategory(cur realm, t *testing.T) {
    RegisterAgent(
        cross(cur),
        "Category Test Agent One",
        "First agent for category filtering.",
        "CategoryFilterTest",
        "Research",
    )

    RegisterAgent(
        cross(cur),
        "Category Test Agent Two",
        "Second agent for category filtering.",
        "categoryfiltertest",
        "Analysis",
    )

    results := FilterAgentsByCategory("CATEGORYFILTERTEST")

    if len(results) != 2 {
        t.Fatalf("expected 2 agents, got %d", len(results))
    }

    for _, agent := range results {
        if strings.ToLower(agent.Category) != "categoryfiltertest" {
            t.Fatal("category filter returned an incorrect agent")
        }
    }

    allAgents := FilterAgentsByCategory("")

    if len(allAgents) != AgentCount() {
        t.Fatal("empty category should return all registered agents")
    }
}
