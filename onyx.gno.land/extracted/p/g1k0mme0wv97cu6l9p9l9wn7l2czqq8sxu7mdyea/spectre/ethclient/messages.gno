package ethclient

import "errors"

// Decoded gno.ethclient.v1 messages. Lengths of fixed-size fields are checked
// here, so the verification code only sees well-formed values.

const pubkeySize = 48

// Fork is one entry of the fork schedule.
type Fork struct {
	Version [4]byte
	Epoch   uint64
}

// ClientState is the chain spec the client follows.
type ClientState struct {
	ChainID                      uint64
	GenesisValidatorsRoot        [32]byte
	SyncCommitteeSize            uint64
	GenesisTime                  uint64
	GenesisSlot                  uint64
	Forks                        []Fork // genesis, altair, bellatrix, capella, deneb, electra, fulu, gloas
	SecondsPerSlot               uint64
	SlotsPerEpoch                uint64
	EpochsPerSyncCommitteePeriod uint64
	IbcContractAddress           []byte   // 20 bytes
	IbcCommitmentSlot            [32]byte // big-endian
}

// SyncCommittee is a committee with its committee-keys proof.
type SyncCommittee struct {
	Pubkeys         [][]byte
	AggregatePubkey []byte
	Fingerprint     [32]byte
	Proof           []byte
}

type consensusMsg struct {
	Slot      uint64
	StateRoot [32]byte
	Timestamp uint64
	Current   *SyncCommittee
	Next      *SyncCommittee
}

// BeaconBlockHeader is the beacon block header.
type BeaconBlockHeader struct {
	Slot          uint64
	ProposerIndex uint64
	ParentRoot    [32]byte
	StateRoot     [32]byte
	BodyRoot      [32]byte
}

// ExecutionPayloadHeader is the Deneb-to-Fulu execution payload header (the
// pre-Gloas light client header format).
type ExecutionPayloadHeader struct {
	ParentHash       [32]byte
	FeeRecipient     []byte // 20
	StateRoot        [32]byte
	ReceiptsRoot     [32]byte
	LogsBloom        []byte // 256
	PrevRandao       [32]byte
	BlockNumber      uint64
	GasLimit         uint64
	GasUsed          uint64
	Timestamp        uint64
	ExtraData        []byte   // <= 32
	BaseFeePerGas    [32]byte // big-endian
	BlockHash        [32]byte
	TransactionsRoot [32]byte
	WithdrawalsRoot  [32]byte
	BlobGasUsed      uint64
	ExcessBlobGas    uint64
}

type headerMsg struct {
	TrustedSlot uint64
	Attested    BeaconBlockHeader
	Finalized   BeaconBlockHeader
	// The finalized header carries exactly one of Execution (pre-Gloas format)
	// and ExecutionBlockHash (Gloas format, 32 bytes); the decoder checks it.
	Execution          *ExecutionPayloadHeader
	ExecutionBlockHash []byte
	ExecutionBranch    [][32]byte
	// ExecutionHeaderRLP is the RLP execution block header a Gloas-format
	// finalized header needs for its state root and timestamp.
	ExecutionHeaderRLP []byte
	FinalityBranch  [][32]byte
	SignatureSlot   uint64
	StepProof       []byte
	Next            *SyncCommittee
	NextBranch      [][32]byte
}

type membershipMsg struct {
	StorageRoot  [32]byte
	AccountProof [][]byte
	Key          [32]byte
	Value        [32]byte
	StorageProof [][]byte
}

func decodeFork(bz []byte) (Fork, error) {
	var f Fork
	m, err := parse(bz, []int{2}, []int{1})
	if err != nil {
		return f, err
	}
	v, err := m.fixed(1, 4, "fork version")
	if err != nil {
		return f, err
	}
	copy(f.Version[:], v)
	f.Epoch = m.u[2]
	return f, nil
}

func decodeClientState(bz []byte) (ClientState, error) {
	var cs ClientState
	m, err := parse(bz, []int{1, 4, 5, 6, 8, 9, 10}, []int{2, 7, 14, 15})
	if err != nil {
		return cs, err
	}
	cs.ChainID, cs.SyncCommitteeSize, cs.GenesisTime, cs.GenesisSlot = m.u[1], m.u[4], m.u[5], m.u[6]
	cs.SecondsPerSlot, cs.SlotsPerEpoch, cs.EpochsPerSyncCommitteePeriod = m.u[8], m.u[9], m.u[10]
	if cs.GenesisValidatorsRoot, err = m.root(2, "genesis validators root"); err != nil {
		return cs, err
	}
	if cs.IbcContractAddress, err = m.fixed(14, 20, "ibc contract address"); err != nil {
		return cs, err
	}
	if cs.IbcCommitmentSlot, err = m.root(15, "ibc commitment slot"); err != nil {
		return cs, err
	}
	fp, err := m.one(7)
	if err != nil {
		return cs, err
	}
	if fp == nil {
		return cs, errors.New("ethclient: missing fork parameters")
	}
	fm, err := parse(fp, []int{2}, []int{1, 3, 4, 5, 6, 7, 8, 9})
	if err != nil {
		return cs, err
	}
	gv, err := fm.fixed(1, 4, "genesis fork version")
	if err != nil {
		return cs, err
	}
	genesis := Fork{Epoch: 0}
	copy(genesis.Version[:], gv)
	cs.Forks = []Fork{genesis}
	for f := 3; f <= 9; f++ {
		fb, err := fm.one(f)
		if err != nil {
			return cs, err
		}
		if fb == nil {
			return cs, errors.New("ethclient: missing fork in the schedule")
		}
		fk, err := decodeFork(fb)
		if err != nil {
			return cs, err
		}
		cs.Forks = append(cs.Forks, fk)
	}
	return cs, nil
}

func decodeSyncCommittee(bz []byte) (*SyncCommittee, error) {
	m, err := parse(bz, nil, []int{1, 2, 3, 4})
	if err != nil {
		return nil, err
	}
	sc := &SyncCommittee{Pubkeys: m.b[1]}
	for _, pk := range sc.Pubkeys {
		if len(pk) != pubkeySize {
			return nil, errors.New("ethclient: pubkey has the wrong length")
		}
	}
	if sc.AggregatePubkey, err = m.fixed(2, pubkeySize, "aggregate pubkey"); err != nil {
		return nil, err
	}
	if sc.Fingerprint, err = m.root(3, "fingerprint"); err != nil {
		return nil, err
	}
	if sc.Proof, err = m.one(4); err != nil {
		return nil, err
	}
	return sc, nil
}

func optCommittee(m pmsg, f int) (*SyncCommittee, error) {
	bz, err := m.one(f)
	if err != nil || bz == nil {
		return nil, err
	}
	return decodeSyncCommittee(bz)
}

func decodeConsensusState(bz []byte) (consensusMsg, error) {
	var c consensusMsg
	m, err := parse(bz, []int{1, 3}, []int{2, 4, 5})
	if err != nil {
		return c, err
	}
	c.Slot, c.Timestamp = m.u[1], m.u[3]
	if c.StateRoot, err = m.root(2, "state root"); err != nil {
		return c, err
	}
	if c.Current, err = optCommittee(m, 4); err != nil {
		return c, err
	}
	if c.Current == nil {
		return c, errors.New("ethclient: missing current sync committee")
	}
	c.Next, err = optCommittee(m, 5)
	return c, err
}

func decodeBeaconHeader(bz []byte) (BeaconBlockHeader, error) {
	var h BeaconBlockHeader
	if bz == nil {
		return h, errors.New("ethclient: missing beacon header")
	}
	m, err := parse(bz, []int{1, 2}, []int{3, 4, 5})
	if err != nil {
		return h, err
	}
	h.Slot, h.ProposerIndex = m.u[1], m.u[2]
	if h.ParentRoot, err = m.root(3, "parent root"); err != nil {
		return h, err
	}
	if h.StateRoot, err = m.root(4, "state root"); err != nil {
		return h, err
	}
	h.BodyRoot, err = m.root(5, "body root")
	return h, err
}

func decodeExecution(bz []byte) (*ExecutionPayloadHeader, error) {
	e := &ExecutionPayloadHeader{}
	m, err := parse(bz, []int{7, 8, 9, 10, 16, 17}, []int{1, 2, 3, 4, 5, 6, 11, 12, 13, 14, 15})
	if err != nil {
		return e, err
	}
	e.BlockNumber, e.GasLimit, e.GasUsed, e.Timestamp = m.u[7], m.u[8], m.u[9], m.u[10]
	e.BlobGasUsed, e.ExcessBlobGas = m.u[16], m.u[17]
	roots := []struct {
		f    int
		dst  *[32]byte
		name string
	}{
		{1, &e.ParentHash, "parent hash"}, {3, &e.StateRoot, "execution state root"},
		{4, &e.ReceiptsRoot, "receipts root"}, {6, &e.PrevRandao, "prev randao"},
		{12, &e.BaseFeePerGas, "base fee"}, {13, &e.BlockHash, "block hash"},
		{14, &e.TransactionsRoot, "transactions root"}, {15, &e.WithdrawalsRoot, "withdrawals root"},
	}
	for _, r := range roots {
		if *r.dst, err = m.root(r.f, r.name); err != nil {
			return e, err
		}
	}
	if e.FeeRecipient, err = m.fixed(2, 20, "fee recipient"); err != nil {
		return e, err
	}
	if e.LogsBloom, err = m.fixed(5, 256, "logs bloom"); err != nil {
		return e, err
	}
	if e.ExtraData, err = m.one(11); err != nil {
		return e, err
	}
	if len(e.ExtraData) > 32 {
		return e, errors.New("ethclient: extra data longer than 32 bytes")
	}
	return e, nil
}

func decodeHeader(bz []byte) (headerMsg, error) {
	var h headerMsg
	m, err := parse(bz, []int{1, 5}, []int{2, 3, 4, 6, 7, 8, 9})
	if err != nil {
		return h, err
	}
	h.TrustedSlot, h.SignatureSlot = m.u[1], m.u[5]
	ab, err := m.one(2)
	if err != nil {
		return h, err
	}
	if h.Attested, err = decodeBeaconHeader(ab); err != nil {
		return h, err
	}
	fb, err := m.one(3)
	if err != nil {
		return h, err
	}
	if fb == nil {
		return h, errors.New("ethclient: missing finalized header")
	}
	lm, err := parse(fb, nil, []int{1, 2, 3, 4})
	if err != nil {
		return h, err
	}
	bb, err := lm.one(1)
	if err != nil {
		return h, err
	}
	if h.Finalized, err = decodeBeaconHeader(bb); err != nil {
		return h, err
	}
	eb, err := lm.one(2)
	if err != nil {
		return h, err
	}
	if h.ExecutionBlockHash, err = lm.one(4); err != nil {
		return h, err
	}
	if (eb == nil) == (h.ExecutionBlockHash == nil) {
		return h, errors.New("ethclient: finalized header must carry exactly one of execution and execution_block_hash")
	}
	if eb != nil {
		if h.Execution, err = decodeExecution(eb); err != nil {
			return h, err
		}
	} else if len(h.ExecutionBlockHash) != 32 {
		return h, errors.New("ethclient: execution block hash has the wrong length")
	}
	if h.ExecutionBranch, err = lm.roots(3, "execution branch"); err != nil {
		return h, err
	}
	if h.FinalityBranch, err = m.roots(4, "finality branch"); err != nil {
		return h, err
	}
	if h.StepProof, err = m.one(6); err != nil {
		return h, err
	}
	if h.Next, err = optCommittee(m, 7); err != nil {
		return h, err
	}
	if h.NextBranch, err = m.roots(8, "next sync committee branch"); err != nil {
		return h, err
	}
	h.ExecutionHeaderRLP, err = m.one(9)
	return h, err
}

func decodeMembershipProof(bz []byte) (membershipMsg, error) {
	var p membershipMsg
	m, err := parse(bz, nil, []int{1, 2})
	if err != nil {
		return p, err
	}
	ab, err := m.one(1)
	if err != nil {
		return p, err
	}
	sb, err := m.one(2)
	if err != nil {
		return p, err
	}
	if ab == nil || sb == nil {
		return p, errors.New("ethclient: missing account or storage proof")
	}
	am, err := parse(ab, nil, []int{1, 2})
	if err != nil {
		return p, err
	}
	if p.StorageRoot, err = am.root(1, "storage root"); err != nil {
		return p, err
	}
	p.AccountProof = am.b[2]
	sm, err := parse(sb, nil, []int{1, 2, 3})
	if err != nil {
		return p, err
	}
	if p.Key, err = sm.root(1, "storage key"); err != nil {
		return p, err
	}
	if p.Value, err = sm.root(2, "storage value"); err != nil {
		return p, err
	}
	p.StorageProof = sm.b[3]
	return p, nil
}
