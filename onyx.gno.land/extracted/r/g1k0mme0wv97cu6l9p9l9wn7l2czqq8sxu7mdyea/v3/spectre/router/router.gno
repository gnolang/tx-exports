// Package router is the Router realm: IBC core v2 as ibc-go v10 runs it for
// Spectre on AtomOne (client registry, counterparty registration, update
// client, send, receive, acknowledge, timeout).
//
// Packet commitments, receipts and acknowledgement commitments are realm
// params at the raw ICS24 v2 key, so they sit at main-store key
// "/pv/vm:<this realm path>:" ‖ key with the raw value bytes, provable with
// abci_query prove=true on ".store/main/<key>".
package router

import (
	"bytes"
	"chain"
	"chain/params"
	"chain/runtime/unsafe"
	"encoding/hex"
	"path"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/ibc"
)

// MaxTimeoutDelta is ibc-go v10's limit on how far ahead a send may time out.
const MaxTimeoutDelta = 24 * time.Hour

// MaxAllowedRelayers is ibc-go v10's limit on a client's allowed relayers.
const MaxAllowedRelayers = 20

type counterparty struct {
	ClientID     string
	MerklePrefix [][]byte
}

var (
	nextClientSeq  uint64
	clientTypes    = map[string]string{}  // client id -> client type
	creators       = map[string]address{} // client id -> CreateClient signer
	counterparties = map[string]counterparty{}
	nextSeqSend    = map[string]uint64{}
	lightClients   = map[string]ibc.LightClient{} // client type -> implementation
	apps           = map[string]ibc.App{}         // port -> application
	appRealms      = map[string]string{}          // port -> application realm path
	relayers       = map[string][]address{}       // client id -> allowed relayers; none: anyone

	// admin is the deployer; like ibc-go's authority it sets client configs.
	admin = unsafe.OriginCaller()
)

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// assertNamespace admits only realms under this realm's namespace (for
// gno.land/r/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/router: gno.land/r/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/...). Light-client types and
// ports are chain wiring, as in ibc-go where they are compiled in.
func assertNamespace(cur realm) {
	if !strings.HasPrefix(cur.Previous().PkgPath(), path.Dir(cur.PkgPath())+"/") {
		panic("unauthorized: caller is outside the router's namespace")
	}
}

// RegisterLightClient binds a light-client implementation to a client type.
func RegisterLightClient(cur realm, clientType string, lc ibc.LightClient) {
	assertNamespace(cur)
	if _, ok := lightClients[clientType]; ok {
		panic("light client type already registered: " + clientType)
	}
	if lc == nil || clientType == "" {
		panic("invalid light client registration")
	}
	lightClients[clientType] = lc
}

// RegisterApp binds an application to a port. Only the registering realm may
// send packets from that port.
func RegisterApp(cur realm, port string, app ibc.App) {
	assertNamespace(cur)
	if app == nil {
		panic("nil app")
	}
	check(ibc.Payload{SourcePort: port, DestinationPort: port, Version: "-", Encoding: "-", Value: []byte{0}}.ValidateBasic())
	if _, ok := apps[port]; ok {
		panic("port already bound: " + port)
	}
	apps[port] = app
	appRealms[port] = cur.Previous().PkgPath()
}

func clientOf(clientID string) ibc.LightClient {
	t, ok := clientTypes[clientID]
	if !ok {
		panic("client not found: " + clientID)
	}
	return lightClients[t]
}

func assertActive(cur realm, lc ibc.LightClient, clientID string) {
	if s := lc.Status(cross(cur), clientID); s != ibc.Active {
		panic("client " + clientID + " is not active: " + s)
	}
}

func u64(v uint64) string { return strconv.FormatUint(v, 10) }

// CreateClient mirrors MsgCreateClient: it assigns the id "<clientType>-<n>"
// and initialises the light client. Returns the client id.
func CreateClient(cur realm, clientType string, clientState, consensusState []byte) string {
	lc, ok := lightClients[clientType]
	if !ok {
		panic("light client type not registered: " + clientType)
	}
	clientID := clientType + "-" + u64(nextClientSeq)
	check(ibc.ValidateClientID(clientID))
	nextClientSeq++
	clientTypes[clientID] = clientType
	creators[clientID] = cur.Previous().Address()
	check(lc.Initialize(cross(cur), clientID, clientState, consensusState))
	assertActive(cur, lc, clientID)
	chain.Emit("create_client", "client_id", clientID, "client_type", clientType,
		"consensus_heights", "0-"+u64(lc.LatestHeight(cross(cur), clientID)))
	return clientID
}

// RegisterCounterparty mirrors MsgRegisterCounterparty. merklePrefix is the
// protobuf encoding of `repeated bytes counterparty_merkle_prefix = 1` (MsgCall
// cannot carry [][]byte); Spectre's Ethereum counterparty uses [""], i.e. 0x0a00.
func RegisterCounterparty(cur realm, clientID string, merklePrefix []byte, counterpartyClientID string) {
	if _, ok := clientTypes[clientID]; !ok {
		panic("client not found: " + clientID)
	}
	if creators[clientID] != cur.Previous().Address() {
		panic("unauthorized: expected the CreateClient signer")
	}
	if _, ok := counterparties[clientID]; ok {
		panic("cannot register counterparty once it is already set")
	}
	prefix, err := ibc.UnmarshalRepeatedBytes(merklePrefix)
	check(err)
	if len(prefix) == 0 {
		panic("counterparty merkle prefix cannot be empty")
	}
	check(ibc.ValidateClientID(counterpartyClientID))
	counterparties[clientID] = counterparty{ClientID: counterpartyClientID, MerklePrefix: prefix}
	nextSeqSend[clientID] = 1
}

// UpdateClientConfig mirrors MsgUpdateClientConfig: it sets the relayers
// allowed to update clientID and to receive, acknowledge and time out its
// packets. allowedRelayers is a comma-separated address list (MsgCall cannot
// carry []address); empty allows anyone, ibc-go's default. As in ibc-go, only
// the admin (ibc-go's authority) or the client's CreateClient signer may call it.
func UpdateClientConfig(cur realm, clientID, allowedRelayers string) {
	if _, ok := clientTypes[clientID]; !ok {
		panic("client not found: " + clientID)
	}
	if caller := cur.Previous().Address(); caller != admin && caller != creators[clientID] {
		panic("unauthorized: expected the router admin or the CreateClient signer")
	}
	if allowedRelayers == "" {
		delete(relayers, clientID)
		return
	}
	var list []address
	for _, s := range strings.Split(allowedRelayers, ",") {
		if !address(s).IsValid() {
			panic("invalid relayer address: " + s)
		}
		list = append(list, address(s))
	}
	if len(list) > MaxAllowedRelayers {
		panic("allowed relayers length must not exceed " + strconv.Itoa(MaxAllowedRelayers) + " items")
	}
	relayers[clientID] = list
}

// AllowedRelayers returns clientID's allowed relayers, comma-separated (empty:
// anyone may relay).
func AllowedRelayers(clientID string) string {
	var out []string
	for _, a := range relayers[clientID] {
		out = append(out, a.String())
	}
	return strings.Join(out, ",")
}

// assertRelayer mirrors ibc-go's Config.IsAllowedRelayer: an empty list allows anyone.
func assertRelayer(cur realm, clientID string) {
	list := relayers[clientID]
	if len(list) == 0 {
		return
	}
	caller := cur.Previous().Address()
	for _, a := range list {
		if a == caller {
			return
		}
	}
	panic("unauthorized: relayer " + caller.String() + " is not allowed for client " + clientID)
}

// UpdateClient mirrors MsgUpdateClient.
func UpdateClient(cur realm, clientID string, clientMessage []byte) {
	assertRelayer(cur, clientID)
	lc := clientOf(clientID)
	assertActive(cur, lc, clientID)
	check(lc.UpdateState(cross(cur), clientID, clientMessage))
	chain.Emit("update_client", "client_id", clientID, "client_type", clientTypes[clientID],
		"consensus_heights", "0-"+u64(lc.LatestHeight(cross(cur), clientID)))
}

// SendPacket mirrors ibc-go's sendPacket. Only the realm bound to
// payload.SourcePort may call it. Returns the packet sequence.
func SendPacket(cur realm, sourceClient string, timeoutTimestamp uint64, payload ibc.Payload) uint64 {
	if r, ok := appRealms[payload.SourcePort]; !ok || r != cur.Previous().PkgPath() {
		panic("unauthorized: caller is not bound to port " + payload.SourcePort)
	}
	cp, ok := counterparties[sourceClient]
	if !ok {
		panic("counterparty not found for client: " + sourceClient)
	}
	now := time.Now()
	timeout := time.Unix(int64(timeoutTimestamp), 0)
	if !timeout.After(now) {
		panic("timeout elapsed: timeout is less than or equal the current block timestamp")
	}
	if timeout.After(now.Add(MaxTimeoutDelta)) {
		panic("invalid timeout: timeout exceeds the maximum expected value")
	}
	seq := nextSeqSend[sourceClient]
	p := ibc.Packet{seq, sourceClient, cp.ClientID, timeoutTimestamp, []ibc.Payload{payload}}
	check(p.ValidateBasic())
	lc := clientOf(sourceClient)
	assertActive(cur, lc, sourceClient)
	latest := lc.LatestHeight(cross(cur), sourceClient)
	if latest == 0 {
		panic("cannot send packet using client with zero height")
	}
	ts, err := lc.TimestampAtHeight(cross(cur), sourceClient, latest)
	check(err)
	if ts/1e9 >= timeoutTimestamp {
		panic("timeout elapsed: latest client timestamp is at or past the timeout")
	}
	nextSeqSend[sourceClient] = seq + 1
	setParam(ibc.PacketCommitmentKey(sourceClient, seq), ibc.CommitPacket(p))
	emitPacket("send_packet", p)
	return seq
}

// RecvPacket mirrors MsgRecvPacket. packet is ibc-go v10 protobuf Packet
// bytes; proofHeight is the revision height (revision 0). Returns "SUCCESS",
// or "NOOP" (no state change) if the packet was already received.
func RecvPacket(cur realm, packet, proofCommitment []byte, proofHeight uint64) string {
	p := decodePacket(packet, proofCommitment)
	assertRelayer(cur, p.DestinationClient)
	cp := counterpartyFor(p.DestinationClient, p.SourceClient)
	if uint64(time.Now().Unix()) >= p.TimeoutTimestamp {
		panic("timeout elapsed")
	}
	receiptKey := ibc.PacketReceiptKey(p.DestinationClient, p.Sequence)
	if len(getParam(receiptKey)) != 0 {
		return "NOOP"
	}
	lc := clientOf(p.DestinationClient)
	assertActive(cur, lc, p.DestinationClient)
	check(lc.VerifyMembership(cross(cur), p.DestinationClient, proofHeight, proofCommitment,
		merklePath(cp.MerklePrefix, ibc.PacketCommitmentKey(p.SourceClient, p.Sequence)), ibc.CommitPacket(p)))
	setParam(receiptKey, ibc.ReceiptValue)
	emitPacket("recv_packet", p)

	errAck := ibc.ErrorAcknowledgement()
	var ack ibc.Acknowledgement
	for _, pd := range p.Payloads {
		res := appFor(pd.DestinationPort).OnRecvPacket(cross(cur), p.SourceClient, p.DestinationClient,
			p.Sequence, pd, cur.Previous().Address())
		switch res.Status {
		case ibc.RecvSuccess:
			if bytes.Equal(res.Acknowledgement, errAck) {
				panic("application acknowledgement cannot be sentinel error acknowledgement")
			}
			ack.AppAcknowledgements = append(ack.AppAcknowledgements, res.Acknowledgement)
		case ibc.RecvFailure:
			ack = ibc.Acknowledgement{[][]byte{errAck}}
		default:
			panic("unsupported recv status " + strconv.Itoa(res.Status))
		}
		if res.Status == ibc.RecvFailure {
			break
		}
	}
	check(ack.Validate())
	ackKey := ibc.PacketAcknowledgementKey(p.DestinationClient, p.Sequence)
	if len(getParam(ackKey)) != 0 {
		panic("acknowledgement already exists")
	}
	setParam(ackKey, ibc.CommitAcknowledgement(ack))
	emitPacket("write_acknowledgement", p, "encoded_acknowledgement_hex", hex.EncodeToString(ack.Marshal()))
	return "SUCCESS"
}

// Acknowledgement mirrors MsgAcknowledgement. acknowledgement is ibc-go v10
// protobuf Acknowledgement bytes. Returns "SUCCESS", or "NOOP" if the
// commitment is already cleared.
func Acknowledgement(cur realm, packet, acknowledgement, proofAcked []byte, proofHeight uint64) string {
	p := decodePacket(packet, proofAcked)
	assertRelayer(cur, p.SourceClient)
	ack, err := ibc.UnmarshalAcknowledgement(acknowledgement)
	check(err)
	check(ack.Validate())
	cp := counterpartyFor(p.SourceClient, p.DestinationClient)
	commitKey := ibc.PacketCommitmentKey(p.SourceClient, p.Sequence)
	if !assertCommitted(commitKey, p) {
		return "NOOP"
	}
	lc := clientOf(p.SourceClient)
	assertActive(cur, lc, p.SourceClient)
	check(lc.VerifyMembership(cross(cur), p.SourceClient, proofHeight, proofAcked,
		merklePath(cp.MerklePrefix, ibc.PacketAcknowledgementKey(p.DestinationClient, p.Sequence)),
		ibc.CommitAcknowledgement(ack)))
	setParam(commitKey, nil)
	emitPacket("acknowledge_packet", p)

	recvSuccess := !bytes.Equal(ack.AppAcknowledgements[0], ibc.ErrorAcknowledgement())
	for i, pd := range p.Payloads {
		appAck := ibc.ErrorAcknowledgement()
		if recvSuccess {
			appAck = ack.AppAcknowledgements[i]
		}
		check(appFor(pd.SourcePort).OnAcknowledgementPacket(cross(cur), p.SourceClient, p.DestinationClient,
			p.Sequence, appAck, pd, cur.Previous().Address()))
	}
	return "SUCCESS"
}

// Timeout mirrors MsgTimeout. Returns "SUCCESS", or "NOOP" if the commitment
// is already cleared.
func Timeout(cur realm, packet, proofUnreceived []byte, proofHeight uint64) string {
	p := decodePacket(packet, proofUnreceived)
	assertRelayer(cur, p.SourceClient)
	cp := counterpartyFor(p.SourceClient, p.DestinationClient)
	lc := clientOf(p.SourceClient)
	ts, err := lc.TimestampAtHeight(cross(cur), p.SourceClient, proofHeight)
	check(err)
	if ts/1e9 < p.TimeoutTimestamp {
		panic("timeout not reached")
	}
	commitKey := ibc.PacketCommitmentKey(p.SourceClient, p.Sequence)
	if !assertCommitted(commitKey, p) {
		return "NOOP"
	}
	assertActive(cur, lc, p.SourceClient)
	check(lc.VerifyNonMembership(cross(cur), p.SourceClient, proofHeight, proofUnreceived,
		merklePath(cp.MerklePrefix, ibc.PacketReceiptKey(p.DestinationClient, p.Sequence))))
	setParam(commitKey, nil)
	emitPacket("timeout_packet", p)
	for _, pd := range p.Payloads {
		check(appFor(pd.SourcePort).OnTimeoutPacket(cross(cur), p.SourceClient, p.DestinationClient,
			p.Sequence, pd, cur.Previous().Address()))
	}
	return "SUCCESS"
}

// GetPacketCommitment, GetPacketReceipt and GetPacketAcknowledgement read the
// provable state (empty when absent). They are crossing because realm params
// are keyed by the current realm.
func GetPacketCommitment(cur realm, clientID string, sequence uint64) []byte {
	return getParam(ibc.PacketCommitmentKey(clientID, sequence))
}

func GetPacketReceipt(cur realm, clientID string, sequence uint64) []byte {
	return getParam(ibc.PacketReceiptKey(clientID, sequence))
}

func GetPacketAcknowledgement(cur realm, clientID string, sequence uint64) []byte {
	return getParam(ibc.PacketAcknowledgementKey(clientID, sequence))
}

func decodePacket(bz, proof []byte) ibc.Packet {
	p, err := ibc.UnmarshalPacket(bz)
	check(err)
	check(p.ValidateBasic())
	if len(proof) == 0 {
		panic("proof cannot be empty")
	}
	return p
}

// counterpartyFor returns clientID's counterparty and checks it is peerID.
func counterpartyFor(clientID, peerID string) counterparty {
	cp, ok := counterparties[clientID]
	if !ok {
		panic("counterparty not found for client: " + clientID)
	}
	if cp.ClientID != peerID {
		panic("counterparty id (" + cp.ClientID + ") does not match packet id (" + peerID + ")")
	}
	return cp
}

// assertCommitted reports whether a commitment is stored and panics unless it
// is the commitment of p.
func assertCommitted(key []byte, p ibc.Packet) bool {
	stored := getParam(key)
	if len(stored) == 0 {
		return false
	}
	if !bytes.Equal(stored, ibc.CommitPacket(p)) {
		panic("packet commitment bytes are not equal")
	}
	return true
}

func appFor(port string) ibc.App {
	app, ok := apps[port]
	if !ok {
		panic("no app bound to port " + port)
	}
	return app
}

// merklePath appends key to the last element of prefix (ibc-go BuildMerklePath).
func merklePath(prefix [][]byte, key []byte) [][]byte {
	out := make([][]byte, len(prefix))
	copy(out, prefix)
	last := make([]byte, 0, len(prefix[len(prefix)-1])+len(key))
	out[len(out)-1] = append(append(last, prefix[len(prefix)-1]...), key...)
	return out
}

// Raw binary keys and raw values: the params keeper stores SetBytes values
// unwrapped, and a nil value deletes the key.
func setParam(key, value []byte) { params.SetBytes(string(key), value) }

func getParam(key []byte) []byte {
	v, _ := params.GetBytes(string(key))
	return v
}

func emitPacket(typ string, p ibc.Packet, extra ...string) {
	attrs := []string{
		"packet_source_client", p.SourceClient,
		"packet_dest_client", p.DestinationClient,
		"packet_sequence", u64(p.Sequence),
		"packet_timeout_timestamp", u64(p.TimeoutTimestamp),
		"encoded_packet_hex", hex.EncodeToString(p.Marshal()),
	}
	chain.Emit(typ, append(attrs, extra...)...)
}
