// Arena Rewards escrows native ugnot
package arena_ledger

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	legacyEntry  int64 = 2000
	publicEntry  int64 = 2000000
	maxEntry     int64 = 1000000000000
	minPlayers         = 3
	maxPlayers         = 10
	lobbySeconds int64 = 1800
	defaultRound int64 = 120
	minRound     int64 = 30
	maxRound     int64 = 600
	voteSeconds  int64 = 600
)

type match struct {
	host      address
	roster    []address
	mapID     string
	public    bool
	minimum   int
	entry     int64
	round     int64
	joinUntil int64
	starts    int64
	voteUntil int64
	boost     int64
	closed    bool
	votes     map[address]string
	totals    map[string]int
	result    string
	proposal  string
}

var matches = make(map[string]*match)
var claims = make(map[address]int64)
var community int64
var publicID string
var admin address

/**
 * Records the deployer's wallet as the recipient of private-room fees.
 */
func init() { admin = unsafe.OriginCaller() }

/**
 * Requires a direct wallet call to the current realm.
 *
 * @param cur The realm context supplied to the crossing function.
 * @return The calling wallet's address.
 */
func user(cur realm) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("wallet call required")
	}
	return cur.Previous().Address()
}

/**
 * Rejects transactions that attach coins to a nonpayable action.
 */
func noFunds() {
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected payment")
	}
}

/**
 * Checks that a match code has exactly 12 lowercase ASCII letters or digits.
 *
 * @param id The match code to validate.
 * @return Whether the code has the required format.
 */
func validID(id string) bool {
	if len(id) != 12 {
		return false
	}
	for _, c := range id {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

/**
 * Looks up a match and panics if the code is unknown.
 *
 * @param id The match code.
 * @return The stored match.
 */
func get(id string) *match {
	if matches[id] == nil {
		panic("match missing")
	}
	return matches[id]
}

/**
 * Finds a wallet's position in a match roster.
 *
 * @param m The match to search.
 * @param a The wallet address.
 * @return The zero-based roster index, or -1 if the wallet has no seat.
 */
func seat(m *match, a address) int {
	for i, p := range m.roster {
		if p == a {
			return i
		}
	}
	return -1
}

/**
 * @return The per-seat price in ugnot, using the legacy price for older matches with a zero entry field.
 */
func (m *match) entryCost() int64 {
	if m.entry == 0 {
		return legacyEntry
	}
	return m.entry
}

/**
 * Calculates the community pool's 40% share of one Quick Play entry.
 *
 * @return The share rounded down to whole ugnot, or zero for a private room.
 */
func (m *match) communityShare() int64 {
	if !m.public {
		return 0
	}
	return m.entryCost() * 40 / 100
}

/**
 * Calculates the deployer's 3% share of all private-room entries combined.
 *
 * @return The fee rounded down to whole ugnot, or zero for Quick Play.
 */
func (m *match) deployerFee() int64 {
	if m.public {
		return 0
	}
	return int64(len(m.roster)) * m.entryCost() * 3 / 100
}

/**
 * @return The base prize pool in ugnot after fees and before any boost.
 */
func (m *match) prizePool() int64 {
	return int64(len(m.roster))*(m.entryCost()-m.communityShare()) - m.deployerFee()
}

/**
 * Registers a wallet when the lobby has an open seat and the transaction pays the exact entry price.
 *
 * @param m The match to join.
 * @param a The wallet receiving the seat.
 */
func enter(m *match, a address) {
	if m.closed || m.starts != 0 || time.Now().Unix() >= m.joinUntil {
		panic("registration closed")
	}
	if len(m.roster) >= maxPlayers || seat(m, a) >= 0 {
		panic("seat unavailable")
	}
	coins := unsafe.OriginSend()
	entryCost := m.entryCost()
	if len(coins) != 1 || coins[0].Denom != "ugnot" || coins[0].Amount != entryCost {
		panic("send exactly " + strconv.FormatInt(entryCost, 10) + "ugnot")
	}
	m.roster = append(m.roster, a)
}

/**
 * Opens a lobby and registers the paying caller as its first player.
 *
 * @param cur The current realm context.
 * @param id The unique 12-character match code.
 * @param mapID The arena map identifier.
 * @param minimum The number of players needed to start, from 3 to 10.
 * @param public Whether to publish a Quick Play lobby at 2 GNOT. Private lobbies use the legacy price.
 */
func Open(cur realm, id string, mapID string, minimum int, public bool) {
	entry := legacyEntry
	if public {
		entry = publicEntry
	}
	openMatch(user(cur), id, mapID, minimum, public, entry, defaultRound)
}

/**
 * Creates a custom-priced private room and registers the paying caller as host.
 *
 * @param cur The current realm context.
 * @param id The unique 12-character match code.
 * @param mapID The arena map identifier.
 * @param minimum The number of players needed to start, from 3 to 10.
 * @param entry The price per seat in ugnot, including the host's seat.
 * @param round The round length in seconds, from 30 to 600.
 */
func OpenPaid(cur realm, id string, mapID string, minimum int, entry int64, round int64) {
	openMatch(user(cur), id, mapID, minimum, false, entry, round)
}

/**
 * Validates lobby settings, registers the host, and stores the match.
 *
 * @param a The host wallet.
 * @param id The unique match code.
 * @param mapID The selected arena map.
 * @param minimum The roster size required to start.
 * @param public Whether to list the lobby for Quick Play.
 * @param entry The exact price per seat in ugnot.
 * @param round The round length in seconds.
 */
func openMatch(a address, id string, mapID string, minimum int, public bool, entry int64, round int64) {
	if !validID(id) {
		panic("invalid match id: expected 12 lowercase letters or digits")
	}
	if matches[id] != nil {
		panic("match id already exists")
	}
	if minimum < minPlayers || minimum > maxPlayers {
		panic("invalid match settings")
	}
	if round < minRound || round > maxRound {
		panic("round length must be between " + strconv.FormatInt(minRound, 10) + " and " + strconv.FormatInt(maxRound, 10) + " seconds")
	}
	if entry < 1 || entry > maxEntry {
		panic("entry price must be between 1 and " + strconv.FormatInt(maxEntry, 10) + "ugnot")
	}
	if mapID != "foundry" && mapID != "jungle" && mapID != "atoll" {
		panic("invalid map")
	}
	if public && PublicMatch() != "" {
		panic("public match already available")
	}
	m := &match{host: a, mapID: mapID, public: public, minimum: minimum, entry: entry, round: round, joinUntil: time.Now().Unix() + lobbySeconds, votes: make(map[address]string), totals: make(map[string]int)}
	enter(m, a)
	matches[id] = m
	if public {
		publicID = id
	}
}

/**
 * Adds the calling wallet to an open lobby when it pays the exact entry price.
 *
 * @param cur The current realm context.
 * @param id The match code.
 */
func JoinMatch(cur realm, id string) { enter(get(id), user(cur)) }

/**
 * Locks the roster and schedules the round to begin in 15 seconds.
 * The host starts a private room, and any seated wallet can start Quick Play.
 * Quick Play reserves a bonus equal to the base prize pool when available funds cover it.
 *
 * @param cur The current realm context.
 * @param id The match code.
 */
func Start(cur realm, id string) {
	a := user(cur)
	noFunds()
	m := get(id)
	now := time.Now().Unix()
	if m.closed || m.starts != 0 || now >= m.joinUntil || len(m.roster) < m.minimum {
		panic("match cannot start")
	}
	if a != m.host && (!m.public || seat(m, a) < 0) {
		panic("wallet cannot start this match")
	}
	m.starts = now + 15
	m.voteUntil = m.starts + m.round + voteSeconds
	// Reserve the full bonus from the available pool so other matches cannot spend it.
	if m.public {
		bonus := m.prizePool()
		if community >= bonus {
			m.boost = bonus
			community -= bonus
		}
	}
}

/**
 * Adds a prize or refund to a wallet's claimable balance.
 *
 * @param a The recipient wallet.
 * @param amount The amount in ugnot.
 */
func credit(a address, amount int64) {
	claims[a] += amount
}

/**
 * @param a The wallet address.
 * @return The total prizes and refunds available to withdraw in ugnot.
 */
func Claimable(a address) int64 { return claims[a] }

/**
 * Clears the caller's claimable balance and transfers it to their wallet.
 * Panics if the balance is empty or the call attaches coins.
 *
 * @param cur The current realm context.
 */
func ClaimRewards(cur realm) {
	a := user(cur)
	noFunds()
	amount := Claimable(a)
	if amount <= 0 {
		panic("nothing to claim")
	}
	delete(claims, a)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), a, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

/**
 * Validates a canonical score table, including each value's range and formatting.
 *
 * @param table Comma-separated kills:deaths pairs in roster order.
 * @param count The number of rows required.
 * @return The kill counts in roster order.
 */
func parseScores(table string, count int) []int {
	if len(table) > 8*maxPlayers {
		panic("invalid table length")
	}
	rows := strings.Split(table, ",")
	if len(rows) != count {
		panic("invalid table size")
	}
	scores := make([]int, count)
	for i, row := range rows {
		stats := strings.Split(row, ":")
		if len(stats) != 2 {
			panic("invalid score row")
		}
		kills, killErr := strconv.Atoi(stats[0])
		deaths, deathErr := strconv.Atoi(stats[1])
		if killErr != nil || deathErr != nil || kills < 0 || kills > 999 || deaths < 0 || deaths > 999 ||
			strconv.Itoa(kills) != stats[0] || strconv.Itoa(deaths) != stats[1] {
			panic("invalid score")
		}
		scores[i] = kills
	}
	return scores
}

/**
 * Records a seated wallet's one-time approval. A strict majority settles the
 * result, credits prizes, and pays any private-room fee to the deployer.
 *
 * @param cur The current realm context.
 * @param id The match code.
 * @param table Canonical comma-separated kills:deaths pairs in frozen roster order.
 */
func Vote(cur realm, id string, table string) {
	a := user(cur)
	noFunds()
	fee := approve(votingMatch(id), a, table)
	if fee > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), admin, chain.Coins{{Denom: "ugnot", Amount: fee}})
	}
}

/**
 * Uses the seated caller's ballot to record a dispute without approving a score table.
 *
 * @param cur The current realm context.
 * @param id The match code.
 */
func Dispute(cur realm, id string) {
	a := user(cur)
	noFunds()
	m := votingMatch(id)
	if seat(m, a) < 0 || m.votes[a] != "" {
		panic("wallet cannot vote")
	}
	m.votes[a] = "disputed"
}

/**
 * Requires the round to have ended and the voting window to remain open.
 *
 * @param id The match code.
 * @return The match accepting ballots.
 */
func votingMatch(id string) *match {
	m := get(id)
	now := time.Now().Unix()
	if m.closed || m.starts == 0 || now < m.starts+m.round || now >= m.voteUntil {
		panic("vote closed")
	}
	return m
}

/**
 * Tallies an approval and settles the match when a table reaches a strict majority.
 * Settlement credits the ranked prizes and adds Quick Play's share to the community pool.
 *
 * @param m The match accepting the ballot.
 * @param a The seated wallet casting the vote.
 * @param table The canonical score table to approve.
 * @return The deployer fee to transfer in ugnot, or zero if no fee is due.
 */
func approve(m *match, a address, table string) int64 {
	if m.closed || seat(m, a) < 0 || m.votes[a] != "" {
		panic("wallet cannot vote")
	}
	scores := parseScores(table, len(m.roster))
	m.votes[a] = table
	m.totals[table]++
	count := m.totals[table]
	if count > m.totals[m.proposal] {
		m.proposal = table
	}
	if count <= len(m.roster)/2 {
		return 0
	}

	m.closed = true
	m.result = table
	community += int64(len(m.roster)) * m.communityShare()
	pool := m.prizePool() + m.boost
	// Split 60/30/10 among the top three. Earlier roster seats win ties.
	order := make([]int, len(scores))
	for i := range order {
		order[i] = i
	}
	for i := 1; i < len(order); i++ {
		for j := i; j > 0 && scores[order[j]] > scores[order[j-1]]; j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	second, third := pool*30/100, pool*10/100
	credit(m.roster[order[0]], pool-second-third)
	credit(m.roster[order[1]], second)
	credit(m.roster[order[2]], third)
	return m.deployerFee()
}

/**
 * Closes an unsettled match once its registration or voting deadline passes.
 * Credits full entry refunds and releases any reserved boost.
 *
 * @param cur The current realm context.
 * @param id The match code.
 */
func Expire(cur realm, id string) {
	user(cur)
	noFunds()
	m := get(id)
	deadline := m.joinUntil
	if m.starts != 0 {
		deadline = m.voteUntil
	}
	if m.closed || time.Now().Unix() < deadline {
		panic("match cannot expire")
	}
	refund(m)
}

/**
 * Closes the match, returns its boost to the community pool, and credits all entrants.
 *
 * @param m The match whose entry payments must be refunded.
 */
func refund(m *match) {
	m.closed = true
	community += m.boost
	for _, a := range m.roster {
		credit(a, m.entryCost())
	}
}

/**
 * @return The code of the public lobby accepting entries, or an empty string if none is available.
 */
func PublicMatch() string {
	if publicID == "" {
		return ""
	}
	m := get(publicID)
	if m.closed || m.starts != 0 || time.Now().Unix() >= m.joinUntil || len(m.roster) >= maxPlayers {
		return ""
	}
	return publicID
}

/**
 * @return The unreserved community pool balance in ugnot.
 */
func CommunityPool() int64 { return community }

/**
 * Encodes a match for the browser using pipe-delimited fields.
 *
 * @param id The match code.
 * @return The lobby details, roster, voting state, entry price, base prize pool, and reserved boost.
 */
func MatchStatus(id string) string {
	m := get(id)
	roster := make([]string, len(m.roster))
	for i, a := range m.roster {
		roster[i] = a.String()
	}
	closed := "0"
	if m.closed {
		closed = "1"
	}
	return strings.Join([]string{m.host.String(), m.mapID, strconv.Itoa(m.minimum),
		strconv.FormatInt(m.joinUntil, 10), strconv.FormatInt(m.starts, 10),
		strconv.FormatInt(m.voteUntil, 10), strconv.FormatInt(m.boost, 10),
		closed, strings.Join(roster, ","), m.result, m.proposal, strconv.FormatBool(m.public),
		strconv.FormatInt(m.entryCost(), 10), strconv.FormatInt(m.prizePool(), 10),
		strconv.FormatInt(m.round, 10)}, "|")
}

/**
 * @param id The match code.
 * @param table The canonical score table.
 * @return The number of wallets that approved that exact table.
 */
func Approvals(id string, table string) int { return get(id).totals[table] }

/**
 * Serves read-only views used by the game and realm explorer.
 *
 * @param path The public lobby, claim, ballot, vote count, or match lookup path.
 * @return The requested lookup value, or the realm summary for an unrecognized path.
 */
func Render(path string) string {
	if path == "public" {
		return PublicMatch()
	}
	if strings.HasPrefix(path, "claim/") {
		return strconv.FormatInt(Claimable(address(strings.TrimPrefix(path, "claim/"))), 10)
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "signers" && matches[parts[1]] != nil {
		m := matches[parts[1]]
		out := make([]string, len(m.roster))
		for i, a := range m.roster {
			out[i] = a.String() + "=" + m.votes[a]
		}
		return strings.Join(out, ";")
	}
	if len(parts) == 3 && parts[0] == "ballot" && matches[parts[1]] != nil {
		return matches[parts[1]].votes[address(parts[2])]
	}
	if len(parts) == 3 && parts[0] == "votes" && validID(parts[1]) && matches[parts[1]] != nil {
		return strconv.Itoa(Approvals(parts[1], parts[2]))
	}
	if validID(path) && matches[path] != nil {
		return MatchStatus(path)
	}
	return "# Arena Rewards\n\nCommunity pool: " + strconv.FormatInt(community, 10) + " ugnot"
}
