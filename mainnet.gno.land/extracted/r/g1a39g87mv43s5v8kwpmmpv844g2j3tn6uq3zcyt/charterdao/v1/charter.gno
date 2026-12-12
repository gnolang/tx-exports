package charterdao

import "strconv"

// CharterText is version 1 of the charter, committed to the charter repo
// by init. Every number in it is spliced in from the constants the code
// enforces, so the prose cannot drift from the rules.
func CharterText() string {
	period := strconv.FormatInt(VotingPeriod, 10)
	return "# Charter of the Redline Charter DAO\n" +
		"\n" +
		"Version 1. This text lives in the redline repository `" + RepoName + "` owned by the DAO realm\n" +
		"`" + PkgPath + "`. Changes to it are proposed, voted and merged on-chain.\n" +
		"\n" +
		"## Article 1. Members\n" +
		"\n" +
		"1.1 The founding members are listed in the realm source at deployment.\n" +
		"1.2 A member is added or removed only by a passed proposal.\n" +
		"1.3 The last remaining member cannot be removed.\n" +
		"1.4 There is no administrator. No person, key or realm other than the DAO can\n" +
		"    change this charter, its merge policy or its member list.\n" +
		"\n" +
		"## Article 2. Proposals\n" +
		"\n" +
		"2.1 Any member may propose: an amendment of this charter (a branch of the charter\n" +
		"    repository to be merged into main), adding a member, or removing a member.\n" +
		"2.2 Voting on a proposal lasts " + period + " blocks from the block it was made in.\n" +
		"2.3 Only members at the time of the proposal may vote on it, one vote each.\n" +
		"    A member may change their vote until voting ends.\n" +
		"\n" +
		"## Article 3. Decisions\n" +
		"\n" +
		"3.1 Quorum: votes that count must number at least " + strconv.Itoa(QuorumPercent) + "% of the members\n" +
		"    who could vote on the proposal.\n" +
		"3.2 Majority: more than " + strconv.Itoa(MajorityPercent) + "% of the votes that count must be yes.\n" +
		"3.3 A vote counts only if its member is still a member when the proposal is executed.\n" +
		"3.4 After voting ends, anyone may execute the proposal. It is executed at most once;\n" +
		"    a proposal that is not passed, or can no longer be applied, is closed with a\n" +
		"    final status instead.\n" +
		"\n" +
		"## Article 4. Amendments\n" +
		"\n" +
		"4.1 Only members who signed the current version of this charter may vote on an\n" +
		"    amendment, and their vote counts only if that signature is still on the\n" +
		"    current version when the amendment is executed.\n" +
		"4.2 An amendment is merged exactly as voted: if its branch or main changed after\n" +
		"    it was proposed, it is not merged and must be proposed again.\n" +
		"4.3 The repository policy lets only the DAO merge, and only " + period + " blocks after the\n" +
		"    merge request last changed.\n" +
		"4.4 When an amendment is merged, every earlier signature stops counting until the\n" +
		"    member reads the redline and signs the new version.\n"
}
