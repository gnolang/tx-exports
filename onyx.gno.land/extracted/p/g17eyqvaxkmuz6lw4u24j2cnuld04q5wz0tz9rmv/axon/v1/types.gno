// Package axon holds the shared pure types for the axon keeper and
// event bus: the cross-realm interfaces, the view structs used by
// Render/JSON getters, and the protocol bounds. It is stateless; all
// state lives in the core realm gno.land/r/<ns>/axon/v1.
package axon

// Protocol bounds (storage discipline: nothing in the core realm grows
// without a cap).
const (
	// MaxSubscribersPerTopic caps subscriptions per topic.
	MaxSubscribersPerTopic = 32
	// MaxTopics caps how many topics can ever be created, so the
	// topic registry cannot be spammed into unbounded state growth.
	MaxTopics = 256
	// MaxPublishersPerTopic caps the publisher ACL of a restricted
	// topic (v1).
	MaxPublishersPerTopic = 32
	// TopicOutboxCapacity bounds retained events PER TOPIC (v1):
	// eviction in one topic can never evict another topic's events.
	TopicOutboxCapacity = 32
	// MaxRelayers caps the optional relayer allowlist per job and
	// per subscription (v1).
	MaxRelayers = 16
	// DLQCapacity is the dead-letter ring buffer size.
	DLQCapacity = 100
	// HistoryCapacity is the execution-history ring buffer size.
	HistoryCapacity = 100
	// MaxRewardUgnot caps the per-execution keeper reward and the
	// per-delivery relayer reward (10 GNOT).
	MaxRewardUgnot int64 = 10_000_000
	// MaxPayloadLen caps bus payload size in bytes.
	MaxPayloadLen = 512
	// MaxNameLen caps job names; MaxTopicLen caps topic names.
	MaxNameLen  = 32
	MaxTopicLen = 48
)

// Event is the bus payload envelope. Source is filled by the bus from
// the publishing realm's pkgpath (cur.Previous().PkgPath()); publishers
// cannot forge it.
type Event struct {
	ID      uint64
	Topic   string
	Source  string
	Payload string
	Height  int64
}

// UpkeepTarget is implemented by realms that want keeper execution.
// Registration is self-registration: the implementing realm passes its
// own object to the core realm's RegisterJob via a cross call (objects
// cannot travel through MsgCall arguments).
type UpkeepTarget interface {
	CheckUpkeep() (ready bool, payload string)
	PerformUpkeep(cur realm, payload string)
}

// EventHandler is implemented by realms that subscribe to the bus.
type EventHandler interface {
	OnEvent(cur realm, ev Event)
}

// JobInfo is the read-only view of a keeper job.
type JobInfo struct {
	ID             uint64
	Name           string
	Owner          string
	TargetPath     string
	IntervalBlocks int64
	RewardUgnot    int64
	Balance        int64
	Paused         bool
	Failures       int
	MaxFailures    int
	Executions     int
	LastRunHeight  int64
	NextRunHeight  int64
}

// TopicInfo is the read-only view of a bus topic.
type TopicInfo struct {
	Name        string
	Creator     string
	Owner       string
	OpenPublish bool
	Subscribers int
	Active      int
	Events      uint64
}

// DLQEntry is one dead-lettered delivery: an event whose subscriber
// aborted and was isolated by the bus.
type DLQEntry struct {
	EventID uint64
	SubID   uint64
	Topic   string
	Source  string
	Payload string
	Height  int64
}

// ExecRecord is one keeper execution attempt (success or failure).
type ExecRecord struct {
	JobID   uint64
	Height  int64
	Keeper  string
	Payload string
	Success bool
}
