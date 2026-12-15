package coldchain

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1dmgu5lnzlhp6397dq3zfw6pts33sm44evlnl76/groundtruth"
)

type Shipment struct {
	ID             uint64
	SensorID       string
	Buyer          address
	Seller         address
	EscrowUgnot    int64
	MinMilli       int64
	MaxMilli       int64
	MaxExcursions  int64
	StartHeight    int64
	EndHeight      int64
	RequiredQuorum int
	Settled        bool
	RefundedBuyer  bool
	Excursions     int64
	MedianMilli    int64
	Samples        int
	SnapshotDigest [32]byte
}

var (
	shipments    *avl.Tree // strconv.FormatUint(id, 10) -> *Shipment
	nextShipment uint64 = 1
)

func init() {
	shipments = avl.NewTree()
}

// OpenShipment escrows ugnot from the buyer against a Groundtruth sensor window.
func OpenShipment(
	cur realm,
	sensorID string,
	seller address,
	minMilli int64,
	maxMilli int64,
	maxExcursions int64,
	startHeight int64,
	endHeight int64,
) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only user-call accepted")
	}
	if sensorID == "" || !seller.IsValid() || maxMilli < minMilli || maxExcursions < 0 {
		panic("invalid shipment parameters")
	}
	if startHeight <= 0 || endHeight <= startHeight || endHeight-startHeight > groundtruth.MaxHeightWindow {
		panic("invalid height window")
	}
	quorum, qOK := groundtruth.SensorQuorum(sensorID)
	if !qOK || quorum <= 0 {
		panic("unknown sensor")
	}

	escrow := unsafe.OriginSend().AmountOf("ugnot")
	if escrow <= 0 {
		panic("shipment requires positive ugnot escrow")
	}

	id := nextShipment
	nextShipment++

	shipments.Set(strconv.FormatUint(id, 10), &Shipment{
		ID:             id,
		SensorID:       sensorID,
		Buyer:          cur.Previous().Address(),
		Seller:         seller,
		EscrowUgnot:    escrow,
		MinMilli:       minMilli,
		MaxMilli:       maxMilli,
		MaxExcursions:  maxExcursions,
		StartHeight:    startHeight,
		EndHeight:      endHeight,
		RequiredQuorum: quorum,
	})
	return id
}

// Settle is permissionless once EndHeight is reached. Anyone can trigger
// parametric settlement based on Groundtruth's attested witness median.
func Settle(cur realm, shipmentID uint64) string {
	key := strconv.FormatUint(shipmentID, 10)
	raw := shipments.Get(key)
	if raw == nil {
		panic("unknown shipment")
	}
	s := raw.(*Shipment)
	if s.Settled {
		panic("shipment already settled")
	}
	if runtime.ChainHeight() < s.EndHeight {
		panic("shipment window not yet closed")
	}

	snap := groundtruth.GetFeedSnapshot(
		s.SensorID,
		s.StartHeight,
		s.EndHeight,
		s.MinMilli,
		s.MaxMilli,
	)

	// Verify feed identity, window, digest, and finalized state (no unresolved conflicts).
	if snap.SensorID != s.SensorID || snap.FromHeight != s.StartHeight || snap.ToHeight != s.EndHeight {
		panic("feed snapshot mismatch")
	}
	if snap.SnapshotDigest == [32]byte{} {
		panic("missing feed snapshot digest")
	}
	if snap.UnresolvedConflicts > 0 {
		panic("feed has unresolved equivocation conflicts")
	}

	// CEI: update state before external coin transfer.
	s.Settled = true
	s.MedianMilli = snap.MedianMilli
	s.Samples = snap.Samples
	s.Excursions = snap.Excursions
	s.SnapshotDigest = snap.SnapshotDigest

	// Fail-closed policy: require intact witness quorum and at least 50%
	// of window blocks to have valid witness quorum; otherwise refund buyer.
	windowBlocks := int(s.EndHeight - s.StartHeight + 1)
	quorumLost := snap.MinWitnesses < s.RequiredQuorum || snap.ActiveWitnesses < s.RequiredQuorum
	insufficientCoverage := !snap.OK || snap.Samples == 0 || snap.Samples*2 < windowBlocks

	recipient := s.Seller
	outcome := "PAID_SELLER"
	if quorumLost || insufficientCoverage || snap.Excursions > s.MaxExcursions {
		s.RefundedBuyer = true
		recipient = s.Buyer
		outcome = "REFUNDED_BUYER"
	}

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin("ugnot", s.EscrowUgnot)))
	return outcome
}

// Render displays all cold-chain shipments and their settlement status.
func Render(_ string) string {
	var sb strings.Builder
	sb.WriteString("# ColdChain — Parametric Shipment Escrow\n\n")
	sb.WriteString(ufmt.Sprintf("Block height: `%d` | Total shipments: `%d`\n\n", runtime.ChainHeight(), shipments.Size()))

	if shipments.Size() == 0 {
		sb.WriteString("_No shipments opened yet._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Sensor | Window | Bounds (mC) | Escrow (ugnot) | Status | Excursions |\n")
	sb.WriteString("|---|---|---|---|---|---|---|\n")
	for id := uint64(1); id < nextShipment; id++ {
		raw := shipments.Get(strconv.FormatUint(id, 10))
		if raw == nil {
			continue
		}
		s := raw.(*Shipment)
		status := "OPEN"
		if s.Settled {
			if s.RefundedBuyer {
				status = "REFUNDED_BUYER"
			} else {
				status = "PAID_SELLER"
			}
		}
		sb.WriteString(ufmt.Sprintf("| #%d | `%s` | %d..%d | [%d, %d] | %d | %s | %d |\n",
			s.ID, s.SensorID, s.StartHeight, s.EndHeight, s.MinMilli, s.MaxMilli, s.EscrowUgnot, status, s.Excursions))
	}
	return sb.String()
}
