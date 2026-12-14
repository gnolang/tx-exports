package veil

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	realMerkleRoot = "15923132459317045323168917387993021405144349652834584815950824124657090990074"

	aliceNullDec = "12199727242738397341729865099473385482381891082912367066155212132246804776519"
	aliceNullHex = "0x1af8cd094136becaaa215db5b323f041112e3d5683f580041df8df3c1e004647"
	aliceProof   = "10fafa994586376b252083ff9caf10651eba3c46089552d1c9b447ca6deba08b2be65d23b0b30929eb3593b27f591669d0e85bc33c6c81f89bd288c97a64ea7f00bcd1d8e4c08e99d2ae4df8121cf0c92f8b4a6a864cc13d3160aef8042780ea031577ae5e71d3610d06c1d5a750dfb1785cd4362236aee87e8e2b01c1c95576193eb8b951226ed7863f444ef091a02c0a77d89c33bcf6057865db3fe922d9c112d928361696e7b8003b934aca9c3d162ec2bed166b00781a497d5bce7f6a33c2dc9dca1ef63d43e26c009d071f20559adda943def5a18e82d334575cdfa613b1f6579eca4f0ef3567b9b11c8c7b8ba4cda828ebe8662986eebad443e7a2d845"

	bobNullDec = "3753933852101997826493432723281703875375473298082306638489937236418847192771"
	bobProof   = "1016b1b7474ac85146ea526ce00f0a296938cd111f3eb39f34a2117c64b5a7f612661c3719c90f99f1c67925f692acf807ab42ae7bd3f3f3087370a39f627470053594176761aee3424ae39dd2097b563e545c0a9e98d8c09954bc9c8f18ce3d08a2468789cb93421c0764bcc46e3d3657c7f3f34eb9b88f401a688d27227b6f01ab71002618a6dd5985bcda6c0f8d18a664f44a9a9b0d1608dfb40fb1df815529471e574a83a9f2908cf02980f7c8e89bda6f03a026f36d00e0e346be2d331d1386dded5c6a8f33d5a28d1b48e377b8be09059cea04010ca28096556c57cee3234a22c7f0f1482471451b318e195cb663a8dc12c738d43fc44d8d4d1491c914"

	carolNullDec = "6775254212417644297105195091070816700665108408291573976873128710859889222008"
	carolProof   = "07c838b3a6ac5477ebf3c99c45390b8d9e937ed160e5fad3ed03ed40b41d0f97173b5fda8afcdbe1fb890328ace320f1f072f3bdfcb98c0dd717ab47429efce62ba2883c2abc75d560f63b8cc4205b3a95aaddbc53fc3f21bbfd1069a6784ecc2c4b3bea15b16999983b423b5f5bd7d11a9669c6f842dec0ab92ec7a04ed2f560d97b1ada5be16d1e243ed1133935960b9f182e3129d8f8acca840622c0294c62b1b1664155fc86ee51e776e1a4dd8dbdb1c0423bcee2425df7c7eb635e659010ef531c360f1e0150da520425d7cbad28c69ff3fd503b5a4c502a00439282d530d9d7d90b9c554118d25e2e2e52febb68b1e4f1e931f9858641c17a60772b3d0"
)

func resetRealm() {
	nextProposalID = 0
	proposals = avl.NewTree()
	nullifiers = avl.NewTree()
	verifiers = avl.NewTree()
	totalProposals = 0
	totalVotesVerified = 0
	totalCustomVerified = 0
	totalVerifiers = 0
}

func setTime(unix int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unix, 0)
	testing.SetContext(ctx)
}

func TestAnonymousGovDAOVotingEndToEndWithRealGroth16Proofs(cur realm, t *testing.T) {
	resetRealm()
	setTime(1_800_000_000)

	creator := testutils.TestAddress("govdao")
	relayer := testutils.TestAddress("relayer")

	testing.SetRealm(testing.NewUserRealm(creator))
	pid := CreateProposal(cross(cur),
		"GP-42: Fund Gno.land ZK Ecosystem Grants",
		"Anonymous GovDAO ballot using BN254 Groth16 proofs.",
		realMerkleRoot, 4, 86400,
	)
	uassert.Equal(t, uint64(1), pid)

	// Relayer submits Alice's real Groth16 YES proof (Alice's wallet never touches chain!)
	testing.SetRealm(testing.NewUserRealm(relayer))
	CastAnonymousVote(cross(cur), pid, aliceProof, aliceNullDec, VoteYes)
	uassert.True(t, IsNullifierSpent(pid, aliceNullDec))
	uassert.True(t, IsNullifierSpent(pid, aliceNullHex))

	// Double-vote replay using 0x-hex variant of the SAME nullifier MUST panic!
	testing.SetRealm(testing.NewUserRealm(relayer))
	uassert.AbortsContains(t, cur, "double vote rejected", func() {
		CastAnonymousVote(cross(cur), pid, aliceProof, aliceNullHex, VoteYes)
	})

	// Front-runner tries to swap Bob's real NO proof into YES -> MUST fail BN254 pairing check!
	testing.SetRealm(testing.NewUserRealm(relayer))
	uassert.AbortsContains(t, cur, "invalid Groth16", func() {
		CastAnonymousVote(cross(cur), pid, bobProof, bobNullDec, VoteYes)
	})

	// Valid NO proof (Bob) & ABSTAIN proof (Carol) succeed
	testing.SetRealm(testing.NewUserRealm(relayer))
	CastAnonymousVote(cross(cur), pid, bobProof, bobNullDec, VoteNo)
	testing.SetRealm(testing.NewUserRealm(relayer))
	CastAnonymousVote(cross(cur), pid, carolProof, carolNullDec, VoteAbstain)

	p := mustProposal(pid)
	uassert.Equal(t, uint64(1), p.YesVotes)
	uassert.Equal(t, uint64(1), p.NoVotes)
	uassert.Equal(t, uint64(1), p.AbstainVotes)
	uassert.Equal(t, uint64(3), totalVotesVerified)

	// Verify native gnoweb Render outputs SVG tally chart and receipts
	home := Render("")
	uassert.True(t, strings.Contains(home, "Veil"))
	uassert.True(t, strings.Contains(home, "GP-42"))
	detail := Render("p/1")
	uassert.True(t, strings.Contains(detail, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(detail, "Verified Anonymous Ballots"))
	uassert.True(t, strings.Contains(StatsJSON(), `"totalVotesVerified":3`))
}

func TestUniversalGroth16VerifierRegistry(cur realm, t *testing.T) {
	resetRealm()
	setTime(1_810_000_000)

	dev := testutils.TestAddress("zkdev")
	testing.SetRealm(testing.NewUserRealm(dev))

	// Register the real compiled Circom VK into Veil's universal developer registry
	RegisterVerifier(cross(cur),
		"govdao-anon-v1",
		"Depth-8 Poseidon Merkle Anonymous Ballot Circuit",
		"245229d9b076b3c0e8a4d70bde8c1cccffa08a9fae7557b165b3b0dbd653e2c7253ec85988dbb84e46e94b5efa3373b47a000b4ac6c86b2d4b798d274a182302",
		"07090a82e8fabbd39299be24705b92cf208ee8b3487f6f2b39ff27978a29a1db2424bcc1f60a5472685fd50705b2809626e170120acaf441e133a2bd5e61d2440ae1135cffdaf227c5dc266740607aa930bc3bd92ddc2b135086d9da2dfd3e2a2b86859fd3d55c9d150fb3f0aeba798826493dd73d357ab0f9fdaced9fc81829",
		"198e9393920d483a7260bfb731fb5d25f1aa493335a9e71297e485b7aef312c21800deef121f1e76426a00665e5c4479674322d4f75edadd46debd5cd992f6ed090689d0585ff075ec9e99ad690c3395bc4b313370b38ef355acdadcd122975b12c85ea5db8c6deb4aab71808dcb408fe3d1e7690c43d37b4ce6cc0166fa7daa",
		"1bc61d6fc9ac80b12eba0e5c7b43fabc3d538b3c2637862e5363d5c52db8b460294eca037bee270935f3e4b0fe4c68c5ed53c8722c92109b56a505488a336c100a5d810a5f3b659c7bb47e8d94991fec54f1445d40d883aea1f15644807cf7d4147f2d77e2ab3c69dd255d998544bc76359b15c8630b065c9d4680c15ea619a2",
		strings.Join([]string{
			"17234028c547c10189714141a64e26370e162a1b6b72fd81dfd80726f916675a00bad685dc23e5f2b8801eda4d645522fb70c1bfc1d76ff77ed8139e6ecb3032",
			"2a79f4d2979f6ed71b738fa4b25bf108e740cc54adfbbda5f21f9844310d31af00178119c757a5568943bb5711532e510c2b6a82d3b9d37f229c11b8ce537eb0",
			"02cd71d1f81a2d06d730007564f267d3ed8b12bcf0ee8c83615412c5cdb6ce761eb91bee3f0dadde4c524a037b364b12fd5a32c979f2d2150e58d0cd60d8bd6a",
			"1e9920f541c3b0d5b5d640492329930efb86cc09aa66dc55fc8d347297b880562ab9ee7739cdac17ee98d0db3d5fb4645bc7689633823f38b4cc8b6fdb5c7e8e",
			"0799d6158410838f6ed472538ab4a9064675cbf9f7d567a8891761b92227e13707d0498a06e0ff87b09e8537fd36290cb423000d317239076207b160c40010d2",
		}, ","),
	)

	pubCSV := realMerkleRoot + "," + aliceNullDec + ",1,1"
	uassert.True(t, VerifyRegisteredProof("govdao-anon-v1", aliceProof, pubCSV))
	uassert.False(t, VerifyRegisteredProof("govdao-anon-v1", aliceProof, realMerkleRoot+","+aliceNullDec+",1,0"))

	testing.SetRealm(testing.NewUserRealm(dev))
	uassert.True(t, AttestCustomProof(cross(cur), "govdao-anon-v1", aliceProof, pubCSV))
	uassert.Equal(t, uint64(1), totalCustomVerified)
}
