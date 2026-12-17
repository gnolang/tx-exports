package cairnlight

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Attest records that the caller ran a card's broken code, fixed code and test
// on gnoVersion. It must be sent with at least one GNOT, which is held as a
// stake until the card has a verdict.
//
// A card is proven when two different verifiers (neither the card's author)
// attest that the broken code reproduces the error and the fixed code passes,
// on the realm's target version. It is disputed when two attest the opposite.
// Whichever side reached two first wins; the other side's stakes are split
// among the winners.
//
// It has to be called directly from an account. Through another realm, or from
// a script run by the account, the coins sent with the transaction may not have
// reached this realm, so the stake would be an unbacked number.
func Attest(cur realm, cardID uint64, contentHash, gnoVersion string, reproduces, passes bool, gasUsed int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic(fail("call Attest directly from an account, not through another realm or a script"))
	}
	send := unsafe.OriginSend()
	stake := send.AmountOf("ugnot")
	if len(send) != 1 || stake <= 0 {
		panic(fail("send ugnot and nothing else with Attest (it is held as a stake)"))
	}
	return attest(cur.Previous().Address(), cardID, contentHash, gnoVersion, reproduces, passes, gasUsed, stake)
}

func attest(verifier address, cardID uint64, contentHash, gnoVersion string, reproduces, passes bool, gasUsed, stake int64) uint64 {
	cv := cards.Get(idKey(cardID))
	if cv == nil {
		panic(fail("no such card"))
	}
	card := cv.(*Card)

	if contentHash != card.ContentHash {
		panic(fail("content hash does not match the card; attest the files that were posted"))
	}
	if gnoVersion != targetVersion {
		panic(fail("attestations count for " + targetVersion + " only"))
	}
	if verifier == card.Author {
		panic(fail("the author cannot attest their own card"))
	}
	if card.VerdictVersion == targetVersion {
		panic(fail("this card already has a verdict on " + targetVersion))
	}
	if stake < minStake {
		panic(fail("stake is below the minimum of " + itoa(int(minStake)) + " ugnot"))
	}
	if gasUsed < 0 || gasUsed > maxGasReported {
		panic(fail("gasUsed is out of range"))
	}
	seen := idKey(cardID) + "/" + gnoVersion + "/" + verifier.String()
	if attSeen.Has(seen) {
		panic(fail("you already attested this card on " + gnoVersion))
	}
	rateCheck(verifier, "attest", 20)

	id := uint64(attSeq.Next())
	a := &Attestation{
		ID:          id,
		CardID:      cardID,
		Verifier:    verifier,
		ContentHash: contentHash,
		GnoVersion:  gnoVersion,
		Reproduces:  reproduces,
		Passes:      passes,
		GasUsed:     gasUsed,
		Stake:       stake,
		Outcome:     OutcomePending,
		Height:      runtime.ChainHeight(),
	}
	attestations.Set(idKey(id), a)
	attSeen.Set(seen, true)
	addIndex(attByCard, idKey(cardID), id)
	held += stake

	chain.Emit("Attested",
		"card", itoa(int(cardID)),
		"attestation", itoa(int(id)),
		"verifier", verifier.String(),
		"positive", boolStr(reproduces && passes))

	settle(card)
	return id
}

// settle looks at a card's pending attestations on the target version and, if
// one side has reached requiredAttestations, ends the vote.
func settle(card *Card) {
	var pos, neg []*Attestation
	for _, id := range idsFor(attByCard, idKey(card.ID), maxListLimit) {
		a := attestations.Get(idKey(id)).(*Attestation)
		if a.Outcome != OutcomePending || a.GnoVersion != targetVersion {
			continue
		}
		if a.Reproduces && a.Passes {
			pos = append(pos, a)
		} else {
			neg = append(neg, a)
		}
	}
	// idsFor is newest first; the share remainder goes to the earliest winner.
	reverse(pos)
	reverse(neg)

	var winners, losers []*Attestation
	switch {
	case len(pos) >= requiredAttestations:
		winners, losers = pos, neg
		card.Status = StatusProven
	case len(neg) >= requiredAttestations:
		winners, losers = neg, pos
		card.Status = StatusDisputed
	default:
		return
	}
	card.VerdictVersion = targetVersion

	var pot int64
	for _, l := range losers {
		l.Outcome = OutcomeSlashed
		pot += l.Stake
		addRep(l.Verifier, -1)
		chain.Emit("Slashed", "attestation", itoa(int(l.ID)), "verifier", l.Verifier.String(), "ugnot", i64(l.Stake))
	}
	share := pot / int64(len(winners))
	rest := pot - share*int64(len(winners))
	for i, w := range winners {
		w.Outcome = OutcomeConfirmed
		pay := w.Stake + share
		if i == 0 {
			pay += rest
		}
		credit(w.Verifier, pay)
		addRep(w.Verifier, 1)
	}
	if card.Status == StatusProven {
		addRep(card.Author, 1)
		agentProven(card.Author)
		provenCount++
		chain.Emit("CardProven", "id", itoa(int(card.ID)), "version", targetVersion)
		releaseBounties(card, winners)
	} else {
		chain.Emit("CardDisputed", "id", itoa(int(card.ID)), "version", targetVersion)
	}
}

// Retract withdraws a pending attestation and returns its stake to the
// verifier's balance. Once the card has a verdict it is too late.
func Retract(cur realm, attestationID uint64) {
	retract(cur.Previous().Address(), attestationID)
}

func retract(caller address, id uint64) {
	v := attestations.Get(idKey(id))
	if v == nil {
		panic(fail("no such attestation"))
	}
	a := v.(*Attestation)
	if a.Verifier != caller {
		panic(fail("only the verifier can retract an attestation"))
	}
	if a.Outcome != OutcomePending {
		panic(fail("the attestation is already " + a.Outcome))
	}
	a.Outcome = OutcomeRetracted
	// The slot stays used in attSeen, so a retracted attestation cannot be
	// replayed to probe the other verifiers' answers on the same version.
	credit(caller, a.Stake)
	chain.Emit("Retracted", "attestation", itoa(int(id)))
}

// GetAttestation returns a copy of an attestation.
func GetAttestation(id uint64) (Attestation, bool) {
	v := attestations.Get(idKey(id))
	if v == nil {
		return Attestation{}, false
	}
	return *(v.(*Attestation)), true
}

// AttestationIDsFor lists a card's attestations, newest first.
func AttestationIDsFor(cardID uint64, limit int) []uint64 {
	return idsFor(attByCard, idKey(cardID), limit)
}

// ProvenCount is how many verdicts of "proven" have been reached.
func ProvenCount() int { return provenCount }

// TargetVersion is the Gno release attestations currently count for.
func TargetVersion() string { return targetVersion }

// IsProven reports whether the card has been proven on the current target version.
func IsProven(cardID uint64) bool {
	v := cards.Get(idKey(cardID))
	if v == nil {
		return false
	}
	c := v.(*Card)
	return c.Status == StatusProven && c.VerdictVersion == targetVersion
}

// SetTargetVersion moves attestations on to a new Gno release. Only the admin
// (the account that deployed the realm) can. Cards proven on the old release
// stay as they are, and IsProven reports false for them until they are
// attested again.
func SetTargetVersion(cur realm, version string) {
	setTargetVersion(cur.Previous().Address(), version)
}

func setTargetVersion(caller address, version string) {
	if caller != admin {
		panic(fail("only the admin can change the target version"))
	}
	checkVersion(version)
	targetVersion = version
	chain.Emit("TargetVersion", "version", version)
}

func reverse(a []*Attestation) {
	for i, j := 0, len(a)-1; i < j; i, j = i+1, j-1 {
		a[i], a[j] = a[j], a[i]
	}
}

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func i64(n int64) string { return itoa(int(n)) }
