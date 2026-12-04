package agentrail

import (
	"strconv"
	"strings"
)

type Agent struct {
    ID                 int
    Name               string
    Description        string
    Category           string
    Capabilities       string
    Owner              string
    VerificationStatus string
    VerificationNote   string
}

type Endorsement struct {
    AgentID int
    Endorser string
}

type AgentVersion struct {
    AgentID int
    Version string
    ChangeLog string
    Publisher string
}

var agents []Agent
var nextID int
var admin string
var verifier string
var endorsements []Endorsement
var versions []AgentVersion

// The realm deployer becomes the initial administrator.
func init(cur realm) {
    if !cur.Previous().IsUserCall() {
        panic("registry must be deployed directly by a user")
    }

    admin = string(cur.Previous().Address())
}

// Register a new AI agent.
func RegisterAgent(
	cur realm,
	name string,
	description string,
	category string,
	capabilities string,
) int {
	if !cur.IsCurrent() {
		panic("invalid caller context")
	}

	if name == "" {
		panic("agent name cannot be empty")
	}

	if description == "" {
		panic("agent description cannot be empty")
	}

	owner := string(cur.Previous().Address())

	nextID++

	agent := Agent{
    ID:                 nextID,
    Name:               name,
    Description:        description,
    Category:           category,
    Capabilities:       capabilities,
    Owner:              owner,
    VerificationStatus: "Unverified",
    VerificationNote:   "",
}

	agents = append(agents, agent)

	return nextID
}

// Retrieve an agent using its ID.
func GetAgent(id int) (Agent, bool) {
	for _, agent := range agents {
		if agent.ID == id {
			return agent, true
		}
	}

	return Agent{}, false
}

// Retrieve all registered agents.
func GetAllAgents() []Agent {
	results := make([]Agent, len(agents))
	copy(results, agents)

	return results
}

// Return the total number of registered agents.
func AgentCount() int {
	return len(agents)
}

// Search agents by keyword.
func SearchAgents(keyword string) []Agent {
	var results []Agent

	if keyword == "" {
		return GetAllAgents()
	}

	searchTerm := strings.ToLower(keyword)

	for _, agent := range agents {
		if strings.Contains(strings.ToLower(agent.Name), searchTerm) ||
			strings.Contains(strings.ToLower(agent.Description), searchTerm) ||
			strings.Contains(strings.ToLower(agent.Category), searchTerm) ||
			strings.Contains(strings.ToLower(agent.Capabilities), searchTerm) {

			results = append(results, agent)
		}
	}

	return results
}
// Filter agents by their exact category (case-insensitive).
func FilterAgentsByCategory(category string) []Agent {
    var results []Agent

    if category == "" {
        return GetAllAgents()
    }

    searchCategory := strings.ToLower(category)

    for _, agent := range agents {
        if strings.ToLower(agent.Category) == searchCategory {
            results = append(results, agent)
        }
    }

    return results
}
// Retrieve only agents with verified status.
func GetVerifiedAgents() []Agent {
    var results []Agent

    for _, agent := range agents {
        if agent.VerificationStatus == "Verified" {
            results = append(results, agent)
        }
    }

    return results
}

// Update an agent. Only its registered owner can make changes.
func UpdateAgent(
	cur realm,
	id int,
	name string,
	description string,
	category string,
	capabilities string,
) bool {
	if !cur.IsCurrent() {
		panic("invalid caller context")
	}

	caller := string(cur.Previous().Address())

	for i, agent := range agents {
		if agent.ID == id {

			if caller != agent.Owner {
				panic("unauthorized: only the agent owner can update this agent")
			}

			if name == "" {
				panic("agent name cannot be empty")
			}

			if description == "" {
				panic("agent description cannot be empty")
			}

			agents[i].Name = name
			agents[i].Description = description
			agents[i].Category = category
			agents[i].Capabilities = capabilities

			return true
		}
	}

	return false
}

// Display the registry and registered agents.
func Render(path string) string {
	output := "AgenTrail AI Agent Registry\n\n"
	output += "Discover. Verify. Trust AI Agents.\n\n"
    output += "Administrator: " + admin + "\n\n"

	output += "Registered Agents: " +
		strconv.Itoa(len(agents)) + "\n\n"

	for _, agent := range agents {
		output += "================================\n"
		output += "Agent ID: " + strconv.Itoa(agent.ID) + "\n"
		output += "Name: " + agent.Name + "\n"
		output += "Category: " + agent.Category + "\n"
		output += "Description: " + agent.Description + "\n"
		output += "Capabilities: " + agent.Capabilities + "\n"
		output += "Owner: " + agent.Owner + "\n"
        output += "Verification: " + agent.VerificationStatus + "\n"
        output += "Verification Note: " + agent.VerificationNote + "\n"
        output += "Endorsements: " + strconv.Itoa(GetEndorsementCount(agent.ID)) + "\n"
        output += "Version History:\n"

history := GetVersionHistory(agent.ID)

if len(history) == 0 {
    output += "No versions published yet.\n"
}

for _, version := range history {
    output += "Version: " + version.Version + "\n"
    output += "Changes: " + version.ChangeLog + "\n"
    output += "Published by: " + version.Publisher + "\n"
}
developerAgents, developerEndorsements, developerVerified := GetDeveloperStats(agent.Owner)

    output += "Developer Statistics:\n"
    output += "Registered Agents: " + strconv.Itoa(developerAgents) + "\n"
    output += "Total Endorsements: " + strconv.Itoa(developerEndorsements) + "\n"
    output += "Verified Agents: " + strconv.Itoa(developerVerified) + "\n"
		output += "================================\n\n"
	}

	return output
}



// Allow only the administrator to appoint a verifier.
func SetVerifier(cur realm, address string) {
    if !cur.IsCurrent() {
        panic("invalid caller context")
    }

    caller := string(cur.Previous().Address())

    if caller != admin {
        panic("unauthorized: administrator only")
    }

    if address == "" {
        panic("verifier address cannot be empty")
    }

    verifier = address
}

// Allow the appointed verifier to approve an agent.
func VerifyAgent(cur realm, id int, note string) bool {
    if !cur.IsCurrent() {
        panic("invalid caller context")
    }

    caller := string(cur.Previous().Address())

    if caller != verifier {
        panic("unauthorized: verifier only")
    }

    if note == "" {
        panic("verification note cannot be empty")
    }

    for i, agent := range agents {
        if agent.ID == id {
            agents[i].VerificationStatus = "Verified"
            agents[i].VerificationNote = note
            return true
        }
    }

    return false
}

// Allow the appointed verifier to revoke an agent's verification.
func RevokeVerification(cur realm, id int, reason string) bool {
    if !cur.IsCurrent() {
        panic("invalid caller context")
    }

    caller := string(cur.Previous().Address())

    if caller != verifier {
        panic("unauthorized: verifier only")
    }

    if reason == "" {
        panic("revocation reason cannot be empty")
    }

    for i, agent := range agents {
        if agent.ID == id {
            agents[i].VerificationStatus = "Revoked"
            agents[i].VerificationNote = reason
            return true
        }
    }

    return false
}
// Allow users to endorse registered agents.
func EndorseAgent(cur realm, id int) bool {
    if !cur.IsCurrent() {
        panic("invalid caller context")
    }

    caller := string(cur.Previous().Address())

    for _, agent := range agents {
        if agent.ID == id {
            // Agents cannot endorse themselves.
            if caller == agent.Owner {
                return false
            }

            // Prevent duplicate endorsements.
            for _, endorsement := range endorsements {
                if endorsement.AgentID == id &&
                    endorsement.Endorser == caller {
                    return false
                }
            }

            endorsements = append(endorsements, Endorsement{
                AgentID:  id,
                Endorser: caller,
            })

            return true
        }
    }

    return false
}

// Return the total endorsements received by an agent.
func GetEndorsementCount(id int) int {
    count := 0

    for _, endorsement := range endorsements {
        if endorsement.AgentID == id {
            count++
        }
    }

    return count
}

// Allow an agent owner to publish a new version.
func PublishVersion(cur realm, id int, version string, changeLog string) bool {
    if !cur.IsCurrent() {
        panic("invalid caller context")
    }

    caller := string(cur.Previous().Address())

    if version == "" || changeLog == "" {
        return false
    }

    for _, agent := range agents {
        if agent.ID == id {
            if agent.Owner != caller {
                panic("unauthorized: agent owner only")
            }

            // Prevent duplicate version numbers.
            for _, existing := range versions {
                if existing.AgentID == id && existing.Version == version {
                    return false
                }
            }

            versions = append(versions, AgentVersion{
                AgentID: id,
                Version: version,
                ChangeLog: changeLog,
                Publisher: caller,
            })

            return true
        }
    }

    return false
}

// Return the version history of an agent.
func GetVersionHistory(id int) []AgentVersion {
    var history []AgentVersion

    for _, version := range versions {
        if version.AgentID == id {
            history = append(history, version)
        }
    }

    return history
}

// Calculate a developer's reputation statistics.
func GetDeveloperStats(owner string) (int, int, int) {
    agentCount := 0
    totalEndorsements := 0
    verifiedAgents := 0

    for _, agent := range agents {
        if agent.Owner == owner {
            agentCount++

            totalEndorsements += GetEndorsementCount(agent.ID)

            if agent.VerificationStatus == "Verified" {
                verifiedAgents++
            }
        }
    }

    return agentCount, totalEndorsements, verifiedAgents
}