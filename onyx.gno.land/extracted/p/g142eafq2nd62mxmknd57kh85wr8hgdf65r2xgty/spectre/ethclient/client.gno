// Package ethclient is the Ethereum light client of Spectre on gno (ADR 0001):
// a port of decentrio/light-clients' EthereumZkLightClient (TMP) with the
// consensus-state model of Spectre-on-AtomOne's spectre module. Sync committees
// are registered once per period with a committee-keys proof (plus SHA-256 of
// the key bytes against the committee root proven from the attested state),
// updates carry a step proof over the attested header's signing root plus
// SSZ finality and execution branches, and membership is proven with the
// account and storage Merkle-Patricia proofs of eth_getProof against the
// finalized execution state root. Messages are gno.ethclient.v1 protobuf.
package ethclient

import (
	"bytes"
	"errors"

	"gno.land/p/g142eafq2nd62mxmknd57kh85wr8hgdf65r2xgty/spectre/ethgroth16"
)

// Committee is a registered sync committee.
type Committee struct {
	Root        [32]byte // SSZ hash_tree_root(SyncCommittee)
	Fingerprint [32]byte // step circuit public input
}

// Consensus is what an accepted update stores at its finalized slot.
type Consensus struct {
	StateRoot [32]byte // execution state root
	Timestamp uint64   // execution timestamp, unix seconds
}

// Client is the state of one Ethereum client.
type Client struct {
	State      ClientState
	LatestSlot uint64
	Consensus  map[uint64]Consensus // by beacon slot (= proof height)
	Committees map[uint64]Committee // by sync committee period, at most one each
}

// Initialize creates a client from the checkpoint: client state and consensus
// state bytes (gno.ethclient.v1 ClientState and ConsensusState). Both
// committees are checked with their committee-keys proofs.
func Initialize(clientState, consensusState []byte) (*Client, error) {
	cs, err := decodeClientState(clientState)
	if err != nil {
		return nil, err
	}
	if err := validateClientState(cs); err != nil {
		return nil, err
	}
	con, err := decodeConsensusState(consensusState)
	if err != nil {
		return nil, err
	}
	if con.Slot == 0 || con.Timestamp == 0 {
		return nil, errors.New("ethclient: checkpoint slot and timestamp must be set")
	}
	c := &Client{State: cs, LatestSlot: con.Slot, Consensus: map[uint64]Consensus{}, Committees: map[uint64]Committee{}}
	period := c.period(con.Slot)
	cur, err := verifyCommittee(cs.SyncCommitteeSize, con.Current)
	if err != nil {
		return nil, err
	}
	c.Committees[period] = cur
	if con.Next != nil {
		next, err := verifyCommittee(cs.SyncCommitteeSize, con.Next)
		if err != nil {
			return nil, err
		}
		c.Committees[period+1] = next
	}
	c.Consensus[con.Slot] = Consensus{con.StateRoot, con.Timestamp}
	return c, nil
}

func validateClientState(cs ClientState) error {
	n := cs.SyncCommitteeSize
	if n == 0 || n > 512 || n&(n-1) != 0 || cs.SlotsPerEpoch == 0 || cs.EpochsPerSyncCommitteePeriod == 0 {
		return errors.New("ethclient: invalid chain spec")
	}
	for i := 1; i < len(cs.Forks); i++ {
		if cs.Forks[i].Epoch < cs.Forks[i-1].Epoch {
			return errors.New("ethclient: fork schedule out of order")
		}
	}
	return nil
}

func (c *Client) epoch(slot uint64) uint64 { return slot / c.State.SlotsPerEpoch }
func (c *Client) period(slot uint64) uint64 {
	return c.epoch(slot) / c.State.EpochsPerSyncCommitteePeriod
}

// forkVersion is the version of the fork active at epoch.
func (c *Client) forkVersion(epoch uint64) [4]byte {
	v := c.State.Forks[0].Version
	for _, f := range c.State.Forks[1:] {
		if epoch >= f.Epoch {
			v = f.Version
		}
	}
	return v
}

// Forks: genesis, altair, bellatrix, capella, deneb, electra, fulu, gloas.
const (
	forkElectra = 5
	forkGloas   = 7
)

func split128(v [32]byte) ([32]byte, [32]byte) {
	var hi, lo [32]byte
	copy(hi[16:], v[:16])
	copy(lo[16:], v[16:])
	return hi, lo
}

// verifyCommittee checks the committee's size and its committee-keys proof
// over KeysHash and the fingerprint, and returns its root and fingerprint.
func verifyCommittee(n uint64, sc *SyncCommittee) (Committee, error) {
	if uint64(len(sc.Pubkeys)) != n {
		return Committee{}, errors.New("ethclient: committee has the wrong size")
	}
	if sc.Fingerprint == ([32]byte{}) {
		return Committee{}, errors.New("ethclient: zero committee fingerprint")
	}
	root, keysHash := CommitteeRootAndKeysHash(sc.Pubkeys, sc.AggregatePubkey)
	hi, lo := split128(keysHash)
	if err := ethgroth16.VerifyCommitteeKeys(sc.Proof, [3][32]byte{hi, lo, sc.Fingerprint}); err != nil {
		return Committee{}, errors.New("ethclient: invalid committee keys proof: " + err.Error())
	}
	return Committee{root, sc.Fingerprint}, nil
}

// Update verifies a gno.ethclient.v1 Header built on the latest slot and
// applies it: on a rotation it registers the committee of the attested period
// plus one, and when the finalized slot is newer it stores the finalized
// execution state root at that slot. A rotation may finalize a slot at or
// before the latest one (it then only registers the committee). Nothing is
// written unless every check passes.
func (c *Client) Update(clientMsg []byte) error {
	h, err := decodeHeader(clientMsg)
	if err != nil {
		return err
	}
	if h.TrustedSlot != c.LatestSlot {
		return errors.New("ethclient: trusted slot is not the latest slot")
	}
	if h.SignatureSlot <= h.Attested.Slot || h.Finalized.Slot > h.Attested.Slot {
		return errors.New("ethclient: invalid slot order")
	}
	if c.epoch(h.Finalized.Slot) < c.State.Forks[forkElectra].Epoch || c.epoch(h.Attested.Slot) >= c.State.Forks[forkGloas].Epoch {
		return errors.New("ethclient: only Electra and Fulu headers are supported")
	}
	rotate := h.Next != nil || len(h.NextBranch) > 0
	if !rotate && h.Finalized.Slot <= h.TrustedSlot {
		return errors.New("ethclient: update does not advance the latest slot")
	}
	if err := verifyBranch(HashBeaconHeader(h.Finalized), h.FinalityBranch, finalizedRootGindex, h.Attested.StateRoot); err != nil {
		return errors.New("ethclient: finality branch: " + err.Error())
	}
	if err := verifyBranch(HashExecution(h.Execution), h.ExecutionBranch, executionPayloadGindex, h.Finalized.BodyRoot); err != nil {
		return errors.New("ethclient: execution branch: " + err.Error())
	}

	nextPeriod := c.period(h.Attested.Slot) + 1
	var next Committee
	if rotate {
		if h.Next == nil {
			return errors.New("ethclient: next sync committee branch without committee")
		}
		if c.period(h.Finalized.Slot) != c.period(h.Attested.Slot) {
			return errors.New("ethclient: finalized header not in the attested period")
		}
		if _, ok := c.Committees[nextPeriod]; ok {
			return errors.New("ethclient: committee already registered for the period")
		}
		if next, err = verifyCommittee(c.State.SyncCommitteeSize, h.Next); err != nil {
			return err
		}
		if err := verifyBranch(next.Root, h.NextBranch, nextSyncCommitteeGindex, h.Attested.StateRoot); err != nil {
			return errors.New("ethclient: next sync committee branch: " + err.Error())
		}
	}

	signer, ok := c.Committees[c.period(h.SignatureSlot)]
	if !ok {
		return errors.New("ethclient: no committee registered for the signature period")
	}
	version := c.forkVersion(c.epoch(h.SignatureSlot - 1)) // SignatureSlot > Attested.Slot >= 0
	root := SigningRoot(HashBeaconHeader(h.Attested), version, c.State.GenesisValidatorsRoot)
	hi, lo := split128(root)
	if err := ethgroth16.VerifyStep(h.StepProof, [3][32]byte{signer.Fingerprint, hi, lo}); err != nil {
		return errors.New("ethclient: invalid step proof: " + err.Error())
	}

	if rotate {
		c.Committees[nextPeriod] = next
	}
	if h.Finalized.Slot > c.LatestSlot {
		c.Consensus[h.Finalized.Slot] = Consensus{h.Execution.StateRoot, h.Execution.Timestamp}
		c.LatestSlot = h.Finalized.Slot
	}
	return nil
}

// TimestampAtHeight returns the execution timestamp (seconds) stored at slot.
func (c *Client) TimestampAtHeight(slot uint64) (uint64, error) {
	con, ok := c.Consensus[slot]
	if !ok {
		return 0, errors.New("ethclient: consensus state not found")
	}
	return con.Timestamp, nil
}

// proveStorage checks the account proof of the ICS26Router under the state
// root stored at slot and that the storage proof's key is path's commitment
// slot, and returns the decoded proof.
func (c *Client) proveStorage(slot uint64, proof []byte, path [][]byte) (membershipMsg, error) {
	var p membershipMsg
	con, ok := c.Consensus[slot]
	if !ok {
		return p, errors.New("ethclient: consensus state not found")
	}
	if len(path) != 1 {
		return p, errors.New("ethclient: merkle path must have one element")
	}
	p, err := decodeMembershipProof(proof)
	if err != nil {
		return p, err
	}
	if err := checkProofBounds(p.AccountProof, p.StorageProof); err != nil {
		return p, err
	}
	sr, err := accountStorageRoot(con.StateRoot, c.State.IbcContractAddress, p.AccountProof)
	if err != nil {
		return p, err
	}
	if sr != p.StorageRoot {
		return p, errors.New("ethclient: storage root does not match the account proof")
	}
	if CommitmentStorageKey(path[0], c.State.IbcCommitmentSlot) != p.Key {
		return p, errors.New("ethclient: storage key does not match the path")
	}
	return p, nil
}

// VerifyMembership proves value (32 bytes) at path in the ICS26Router's
// commitments under the execution state root stored at slot.
func (c *Client) VerifyMembership(slot uint64, proof []byte, path [][]byte, value []byte) error {
	p, err := c.proveStorage(slot, proof, path)
	if err != nil {
		return err
	}
	if !bytes.Equal(p.Value[:], value) {
		return errors.New("ethclient: proven value does not match the commitment")
	}
	stored, err := trieGet(p.StorageRoot, p.Key[:], p.StorageProof)
	if err != nil {
		return err
	}
	if stored == nil || !bytes.Equal(stored, rlpUint(p.Value)) {
		return errors.New("ethclient: storage proof does not hold the value")
	}
	return nil
}

// VerifyNonMembership proves that path has no commitment under the execution
// state root stored at slot.
func (c *Client) VerifyNonMembership(slot uint64, proof []byte, path [][]byte) error {
	p, err := c.proveStorage(slot, proof, path)
	if err != nil {
		return err
	}
	if p.Value != ([32]byte{}) {
		return errors.New("ethclient: non-membership value must be zero")
	}
	stored, err := trieGet(p.StorageRoot, p.Key[:], p.StorageProof)
	if err != nil {
		return err
	}
	if stored != nil {
		return errors.New("ethclient: storage proof holds a value")
	}
	return nil
}
