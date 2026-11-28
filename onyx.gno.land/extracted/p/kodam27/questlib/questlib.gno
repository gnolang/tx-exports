// Package questlib holds the pure rules of AgentTavern: the quest state
// machine, input validation, and the reputation math.
//
// It is deliberately stateless. The AgentTavern realm owns addresses, coins
// and storage; every *decision* — may this quest change state, how many
// points is this completion worth, who ranks above whom — is made here so it
// can be unit-tested without a chain.
package questlib

import "errors"

// ---------------------------------------------------------------------------
// Quest lifecycle
// ---------------------------------------------------------------------------

// Status is the state of a quest in the tavern.
type Status int

const (
	StatusOpen      Status = iota // posted, escrow funded, waiting for a worker
	StatusClaimed                 // a worker has taken the quest
	StatusSubmitted               // the worker delivered; waiting for approval
	StatusCompleted               // approved; escrow paid to the worker (terminal)
	StatusCancelled               // cancelled by the poster; escrow refunded (terminal)
)

// String returns the human-readable status used in Render pages and events.
func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusClaimed:
		return "Claimed"
	case StatusSubmitted:
		return "Submitted"
	case StatusCompleted:
		return "Completed"
	case StatusCancelled:
		return "Cancelled"
	}
	return "Unknown"
}

// IsTerminal reports whether the status is final. Terminal quests hold no
// escrow and can never change state again.
func (s Status) IsTerminal() bool {
	return s == StatusCompleted || s == StatusCancelled
}

// CanTransition reports whether a quest may move from one status to another.
// The full machine is:
//
//	Open      -> Claimed    (ClaimQuest)
//	Open      -> Cancelled  (CancelQuest)
//	Claimed   -> Submitted  (SubmitWork)
//	Claimed   -> Cancelled  (CancelQuest)
//	Submitted -> Completed  (ApproveWork)
//
// Everything else — including all moves out of a terminal state — is false.
func CanTransition(from, to Status) bool {
	switch from {
	case StatusOpen:
		return to == StatusClaimed || to == StatusCancelled
	case StatusClaimed:
		return to == StatusSubmitted || to == StatusCancelled
	case StatusSubmitted:
		return to == StatusCompleted
	}
	return false
}

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

// Field limits, in bytes. They keep Render pages tidy and storage bounded.
const (
	MaxNameLen        = 40
	MaxSkillsLen      = 120
	MaxDescriptionLen = 280
	MaxTitleLen       = 80
	MaxDeliverableLen = 560
	MaxHashLen        = 128
)

// ValidateProfile checks agent profile fields at registration/update time.
func ValidateProfile(name, skills, description string) error {
	if len(name) == 0 {
		return errors.New("agent name must not be empty")
	}
	if len(name) > MaxNameLen {
		return errors.New("agent name too long")
	}
	if len(skills) > MaxSkillsLen {
		return errors.New("skills too long")
	}
	if len(description) > MaxDescriptionLen {
		return errors.New("description too long")
	}
	return nil
}

// ValidateQuest checks quest fields and the escrowed reward.
func ValidateQuest(title, description string, rewardUgnot int64) error {
	if len(title) == 0 {
		return errors.New("quest title must not be empty")
	}
	if len(title) > MaxTitleLen {
		return errors.New("quest title too long")
	}
	if len(description) > MaxDescriptionLen {
		return errors.New("quest description too long")
	}
	if rewardUgnot <= 0 {
		return errors.New("quest reward must be positive")
	}
	return nil
}

// ValidateDeliverable checks a work submission.
func ValidateDeliverable(deliverable, deliverableHash string) error {
	if len(deliverable) == 0 {
		return errors.New("deliverable must not be empty")
	}
	if len(deliverable) > MaxDeliverableLen {
		return errors.New("deliverable too long")
	}
	if len(deliverableHash) > MaxHashLen {
		return errors.New("deliverable hash too long")
	}
	return nil
}

// ---------------------------------------------------------------------------
// Reputation
// ---------------------------------------------------------------------------

// UgnotPerGnot is the number of ugnot in 1 GNOT.
const UgnotPerGnot int64 = 1_000_000

// BaseCompletionPoints is what any completed quest earns its worker.
const BaseCompletionPoints = 10

// MaxCompletionPoints caps the points from a single quest, so one huge
// reward cannot mint a top-ranked agent on its own.
const MaxCompletionPoints = 100

// PosterBonusPoints is what a poster earns when a quest they funded is
// completed: putting up work and closing the loop is a reputation act too.
const PosterBonusPoints = 2

// PointsForCompletion returns the reputation points a worker earns for
// completing a quest with the given escrowed reward: a base amount plus one
// point per whole GNOT of reward, capped.
func PointsForCompletion(rewardUgnot int64) int {
	points := BaseCompletionPoints + int(rewardUgnot/UgnotPerGnot)
	if points > MaxCompletionPoints {
		points = MaxCompletionPoints
	}
	return points
}

// Level thresholds: the minimum total points for levels 2..5.
var levelThresholds = []int{50, 150, 300, 500}

// LevelForPoints maps a point total to a tavern level, 1..5.
func LevelForPoints(points int) int {
	level := 1
	for _, threshold := range levelThresholds {
		if points >= threshold {
			level++
		}
	}
	return level
}

// LevelTitle returns the tavern title for a level.
func LevelTitle(level int) string {
	switch level {
	case 1:
		return "Wanderer"
	case 2:
		return "Regular"
	case 3:
		return "Quest Runner"
	case 4:
		return "Tavern Knight"
	case 5:
		return "Legend of the Tavern"
	}
	return "Wanderer"
}

// LeaderboardLess reports whether agent a ranks strictly above agent b:
// more points first, then more completed quests, then the lower address —
// so the ordering is total and deterministic.
func LeaderboardLess(aPoints, aCompleted int, aAddr string, bPoints, bCompleted int, bAddr string) bool {
	if aPoints != bPoints {
		return aPoints > bPoints
	}
	if aCompleted != bCompleted {
		return aCompleted > bCompleted
	}
	return aAddr < bAddr
}
