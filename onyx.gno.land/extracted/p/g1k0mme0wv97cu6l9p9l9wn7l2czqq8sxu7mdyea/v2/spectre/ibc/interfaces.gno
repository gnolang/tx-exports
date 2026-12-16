package ibc

// Every method is a crossing method: the Router realm calls it with
// cross(cur), so the implementation runs in its own realm context and can
// check that cur.Previous().PkgPath() is the Router realm.

// Status values a light client reports (ibc-go exported.Status).
const (
	Active  = "Active"
	Frozen  = "Frozen"
	Expired = "Expired"
)

// LightClient is the Router realm's light-client interface, the subset of
// ibc-go v10's LightClientModule that IBC v2 uses. One implementation serves
// every client of its type and keeps its state keyed by client id. Heights
// are revision heights; the revision number is always 0. Every method fails
// closed: an error rejects the message.
type LightClient interface {
	Initialize(cur realm, clientID string, clientState, consensusState []byte) error
	// UpdateState verifies clientMsg (header or misbehaviour) and applies it.
	UpdateState(cur realm, clientID string, clientMsg []byte) error
	Status(cur realm, clientID string) string
	LatestHeight(cur realm, clientID string) uint64
	// TimestampAtHeight returns the consensus timestamp in nanoseconds.
	TimestampAtHeight(cur realm, clientID string, height uint64) (uint64, error)
	// VerifyMembership proves value at path, where path is the counterparty
	// merkle prefix with the ICS24 key appended to its last element.
	VerifyMembership(cur realm, clientID string, height uint64, proof []byte, path [][]byte, value []byte) error
	VerifyNonMembership(cur realm, clientID string, height uint64, proof []byte, path [][]byte) error
}

// Recv statuses (ibc-go PacketStatus; async acknowledgements are not supported).
const (
	RecvSuccess = 1
	RecvFailure = 2
)

// RecvResult is what an application returns from OnRecvPacket.
type RecvResult struct {
	Status          int
	Acknowledgement []byte
}

// App is an IBC v2 application bound to a port (ibc-go IBCModule v2 without
// OnSendPacket: applications send by calling the Router realm's SendPacket).
// A failed receive must leave the application's state unchanged, since the
// Router realm cannot roll it back; a panic aborts the whole transaction.
type App interface {
	OnRecvPacket(cur realm, sourceClient, destinationClient string, sequence uint64, payload Payload, relayer address) RecvResult
	OnAcknowledgementPacket(cur realm, sourceClient, destinationClient string, sequence uint64, acknowledgement []byte, payload Payload, relayer address) error
	OnTimeoutPacket(cur realm, sourceClient, destinationClient string, sequence uint64, payload Payload, relayer address) error
}
