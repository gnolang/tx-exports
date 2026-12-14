// Package game keeps the results of King of the Mine on chain. The game
// server referees the matches off chain, so that a move costs the players
// nothing; once a match is over, the server writes its result here, in one
// transaction: who played, who won, the scores. When the match is ranked,
// this realm then changes the players' ratings: their rating of the
// current season (seasons.gno), here, and their all-time rating in
// r/players.
//
// Every byte of state is paid for, so a result is not kept forever
// here: it goes out in the MatchRecorded event of its transaction, which the
// chain's history keeps, with its proof. The realm keeps what the game needs
// (each player's profile, the rankings), the last results for gnoweb, and
// one bit per match recorded, so that none is recorded twice.
package game

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/elo/v1"
	"gno.land/p/nym-kingofthemine042/glossary/v1"
	"gno.land/p/nym-kingofthemine042/packed/v1"
	"gno.land/r/nym-kingofthemine042/players"
)

const (
	numFormats = glossary.NumFormats // 0 for 1v1, 1 for 2v2
	numLengths = 3                   // 0 for 3 minutes, 1 for 5, 2 for 15
	numRaces   = glossary.NumRaces
	// rankedLevel is the level every player needs for a ranked match.
	rankedLevel = 5
	// maxMatchID bounds the id of a match: a profile keeps the ids of its
	// last matches in lastIDWidth digits.
	maxMatchID uint64 = 999_999_999_999
	// maxGems bounds a score, in milli-gems: far above anything a match can mine.
	maxGems int64 = 1_000_000_000_000_000
	// maxPlayerID bounds the id of a seat "#id": any id a seat can write, as
	// r/players then says whether the player exists.
	maxPlayerID int64 = 1<<63 - 1
	// maxSeatXP bounds the experience of one seat in one match. The game
	// server counts it; it can hold the experience
	// gained off chain, carried with the player's next ranked match.
	maxSeatXP int64 = 1_000_000_000
	// recentKept is how many results this realm keeps, newest last; older
	// ones are in their MatchRecorded event. Every result rewrites the list,
	// so it stays short.
	recentKept = 20
)

// seatKind is who holds a seat: a player on chain, or a guest or a bot,
// whom the game server keeps off chain.
type seatKind uint8

const (
	onChain seatKind = iota
	guestSeat
	botSeat
	numSeatKinds
)

// seatKindNames name the kinds in RecordMatch's seats, in the results and in
// ResultJSON.
var seatKindNames = [numSeatKinds]string{"player", "guest", "bot"}

func (k seatKind) String() string { return seatKindNames[k] }

// offChainKind reads the player of a seat written as "guest" or "bot".
func offChainKind(token string) (seatKind, bool) {
	switch token {
	case seatKindNames[guestSeat]:
		return guestSeat, true
	case seatKindNames[botSeat]:
		return botSeat, true
	}
	return onChain, false
}

type resultPlayer struct {
	playerID uint64   // 0 for a guest or a bot
	kind     seatKind // onChain, guestSeat or botSeat
	team     int
	race     int
	score    int64 // milli-gems at the end
	produced int64 // milli-gems produced during the match, the tie-break
	eloDelta int64 // the change of the season rating
	xp       int64 // experience the match gave, counted by the game server
}

type result struct {
	id            uint64 // the id of the match on the game server
	format        int
	length        int
	startAt       int64
	endedAt       int64
	recordedAt    int64
	winner        int // the winning team, -1 for a draw
	surrenderTeam int // the team that surrendered, -1 if none
	ranked        bool
	players       []resultPlayer
	proof         string // sha256 of the server's journal of moves, in hex
}

// lengthSeconds is how long a match of each length lasts.
var lengthSeconds = [numLengths]int64{180, 300, 900}

var (
	recent      []string   // the last results, encoded (encodeResult); once full, recent[recentNext] goes next
	recentNext  int        // the place of the oldest result in recent, once it holds recentKept
	recorded    packed.Map // codec.IDKey(id / 64) → a word whose bit id % 64 is set once match id is recorded
	resultCount int64      // the matches recorded
)

// RecordMatch writes the result of a match the game server refereed. Only
// the server key can call it, once per match: the server sends only the
// matches of "Find a player" between ranked players.
//
// id is the match's id on the game server, from 1 to maxMatchID. seats
// lists the players in seat order, each as six fields: the address, the
// team, the race, the score and the gems produced, in milli-gems, and the
// experience the game server counted for the seat. Each field is its
// length, as one character ('0' plus the length), then its value: "5guest"
// is the field "guest", "3160" the number 160. Reading the fields this way
// needs no search for a separator, which costs ~4,400 gas a character on
// chain.
//
// A seat may name its player "#id" instead of an address: the player the
// server noted when the lobby filled, whose key left it during the match,
// so that the result still goes to them. A guest or a bot stays off chain:
// its seat names "guest" or "bot" instead of an address, and gains nothing
// here. An address the chain has never seen becomes a player.
//
// The match is ranked when every seat is a ranked player at level 5 at
// least: then the ratings change, as Elo between the two teams, the rating
// of the season running and the all-time one, and the rankings follow
// (ranking.gno). surrenderTeam is the team that
// surrendered, -1 if none. startAt and endedAt are the start and the end of
// play; a team that surrenders during the countdown ends the match before
// its start. proof is the sha256 of the server's journal of the match's
// moves, in hex: anyone can fetch the journal from the server, hash it, and
// replay it with the open referee.
func RecordMatch(cur realm, id uint64, format, length, winner, surrenderTeam int, startAt, endedAt int64, seats, proof string) {
	assertServer(cur, "game: only the game server records results")
	now := clock()
	match := &result{
		id:            id,
		format:        format,
		length:        length,
		startAt:       startAt,
		endedAt:       endedAt,
		recordedAt:    now,
		winner:        winner,
		surrenderTeam: surrenderTeam,
		proof:         proof,
	}
	match.check()
	addresses, seatRows := parseSeats(seats, seatCount(format))
	match.players = seatRows
	states := seatPlayers(cur, match, addresses)
	number := seasonAt(now).number
	rate(cur, match, states, number)
	updateProfiles(match, states, number)
	publish(match)
}

// assertServer panics with message unless the caller is the game server's
// key, as r/players names it.
func assertServer(cur realm, message string) {
	if server := serverKey(); server == "" || cur.Previous().Address() != server {
		panic(message)
	}
}

// serverKey reads the game server's key in r/players. It is a variable so
// that the tests can name a server: in gno test, r/players has no deployer,
// so no admin can call SetServer. Nothing else changes it.
var serverKey = func() address { return players.Server() }

// check refuses a result whose id, proof, format, length, teams or times
// are wrong, or whose match is already recorded.
func (r *result) check() {
	if r.id == 0 || r.id > maxMatchID {
		panic("game: a match id is from 1 to " + strconv.FormatUint(maxMatchID, 10))
	}
	if !validProof(r.proof) {
		panic("game: a proof is 64 hexadecimal digits")
	}
	if isRecorded(r.id) {
		panic("game: match already recorded")
	}
	if r.format < 0 || r.format >= numFormats {
		panic("game: unknown format")
	}
	if r.length < 0 || r.length >= numLengths {
		panic("game: unknown length")
	}
	if r.winner < -1 || r.winner > 1 || r.surrenderTeam < -1 || r.surrenderTeam > 1 {
		panic("game: a team is 0, 1 or -1")
	}
	if r.surrenderTeam >= 0 && r.winner != 1-r.surrenderTeam {
		panic("game: the team that surrendered loses")
	}
	if r.startAt <= 0 || r.endedAt <= 0 || r.endedAt-r.startAt > lengthSeconds[r.length] {
		panic("game: invalid start or end time")
	}
}

// seatState is what recording a match reads once about the player of a
// seat on chain: their profile, and whether they can stand in the rankings.
type seatState struct {
	profile     profile
	canBeRanked bool
}

// seatPlayers finds the player of each seat on chain, and creates the
// player of an address the chain has never seen. It reads each player's
// profile, and sets whether the match is ranked: every seat must hold a
// ranked player at rankedLevel at least.
func seatPlayers(cur realm, match *result, addresses []address) []seatState {
	states := make([]seatState, len(match.players))
	match.ranked = true
	onChainSeats := 0
	for i := range match.players {
		seat := &match.players[i]
		if seat.kind != onChain {
			match.ranked = false
			continue
		}
		onChainSeats++
		if seat.playerID == 0 {
			seat.playerID = players.PlayerOf(cross(cur), addresses[i])
		} else if _, ok := players.Player(seat.playerID); !ok {
			panic("game: unknown player")
		}
		for j := 0; j < i; j++ {
			if match.players[j].playerID == seat.playerID {
				panic("game: a player holds two seats")
			}
		}
		states[i] = seatState{profile: profileOf(seat.playerID), canBeRanked: players.IsRanked(seat.playerID)}
		if !states[i].canBeRanked || levelOf(states[i].profile.xp) < rankedLevel {
			match.ranked = false
		}
	}
	if onChainSeats == 0 {
		panic("game: a result needs a player on chain")
	}
	return states
}

// rate changes the ratings after a ranked match during season number, as
// Elo between the two teams: the season ratings, whose change each seat
// notes in the match, and the all-time ratings in r/players.
func rate(cur realm, match *result, states []seatState, number int64) {
	if !match.ranked {
		return
	}
	seasonRatings := make([]int64, len(match.players))
	allTimeRatings := make([]int64, len(match.players))
	ids := make([]uint64, len(match.players))
	for i, seat := range match.players {
		seasonRatings[i] = states[i].profile.seasonRating(match.format, number)
		allTimeRatings[i] = players.Elo(seat.playerID, uint8(match.format))
		ids[i] = seat.playerID
	}
	seasonDeltas := match.eloDeltas(seasonRatings)
	allTimeDeltas := match.eloDeltas(allTimeRatings)
	seatDeltas := make([]int64, len(match.players))
	for i := range match.players {
		seat := &match.players[i]
		seat.eloDelta = seasonDeltas[seat.team]
		seatDeltas[i] = allTimeDeltas[seat.team]
	}
	players.ApplyElo(cross(cur), uint8(match.format), ids, seatDeltas)
}

// updateProfiles adds the match to the profile of each player on chain,
// and moves them in the rankings: in the rating of the format during season
// number after a ranked match, in the level after any match. A player who
// can no longer stand in the rankings leaves those of the season and the
// level ranking.
func updateProfiles(match *result, states []seatState, number int64) {
	for i, seat := range match.players {
		if seat.kind != onChain {
			continue
		}
		state := states[i]
		playerProfile := state.profile
		xpBefore := playerProfile.xp
		playerProfile.gain(seat.xp, seat.team == match.winner)
		if state.canBeRanked {
			if match.ranked {
				playerProfile.joinSeason(seat.playerID, number)
				moveRating(&playerProfile, seat.playerID, match.format, playerProfile.ratings[match.format]+seat.eloDelta)
			}
			moveLevel(&playerProfile, seat.playerID, xpBefore, playerProfile.xp)
		} else {
			leaveRankings(&playerProfile, seat.playerID, xpBefore, number)
		}
		playerProfile.remember(match, seat)
		saveProfile(seat.playerID, playerProfile)
	}
}

// publish marks the match recorded and keeps its result among the last
// ones. Its MatchRecorded event keeps the whole result, proof included, in
// the chain's history.
func publish(match *result) {
	markRecorded(match.id)
	resultCount++
	encoded := encodeResult(match)
	keep(encoded)
	chain.Emit(
		"MatchRecorded",
		"id", strconv.FormatUint(match.id, 10),
		"winner", strconv.Itoa(match.winner),
		"ranked", strconv.FormatBool(match.ranked),
		"result", encoded,
	)
}

func isRecorded(id uint64) bool {
	word, ok := recorded.Get(codec.IDKey(id / 64))
	return ok && codec.Atou(word)&(uint64(1)<<(id%64)) != 0
}

func markRecorded(id uint64) {
	var word uint64
	if stored, ok := recorded.Get(codec.IDKey(id / 64)); ok {
		word = codec.Atou(stored)
	}
	recorded.Set(codec.IDKey(id/64), strconv.FormatUint(word|uint64(1)<<(id%64), 10))
}

// keep adds an encoded result to the last ones, in place of the oldest once
// recentKept are kept: the state stops growing.
func keep(encoded string) {
	if len(recent) < recentKept {
		recent = append(recent, encoded)
		return
	}
	recent[recentNext] = encoded
	recentNext = (recentNext + 1) % recentKept
}

// latest calls visit with the kept results, newest first, until visit
// returns true.
func latest(visit func(match *result) bool) {
	kept := len(recent)
	if kept == 0 {
		return
	}
	newest := (recentNext - 1 + kept) % kept // recentNext stays 0 until the list is full: the newest is then the last
	for age := 0; age < kept; age++ {
		if visit(decodeResult(recent[(newest-age+kept)%kept])) {
			return
		}
	}
}

// encodeResult writes a result on one line, for the event and the last
// results: "id|format|length|startAt|endedAt|recordedAt|winner|
// surrenderTeam|ranked|proof|seats", ranked as 1 or 0, the seats separated
// by ";", each as "player,team,race,score,produced,eloDelta,xp", player
// being the player's id, or "guest" or "bot" for a seat off chain.
func encodeResult(match *result) string {
	seats := ""
	for i, seat := range match.players {
		if i > 0 {
			seats += ";"
		}
		seats += seatToken(seat) + "," + strconv.Itoa(seat.team) + "," + strconv.Itoa(seat.race) + "," +
			strconv.FormatInt(seat.score, 10) + "," + strconv.FormatInt(seat.produced, 10) + "," +
			strconv.FormatInt(seat.eloDelta, 10) + "," + strconv.FormatInt(seat.xp, 10)
	}
	ranked := "0"
	if match.ranked {
		ranked = "1"
	}
	return strconv.FormatUint(match.id, 10) + "|" + strconv.Itoa(match.format) + "|" + strconv.Itoa(match.length) + "|" +
		strconv.FormatInt(match.startAt, 10) + "|" + strconv.FormatInt(match.endedAt, 10) + "|" + strconv.FormatInt(match.recordedAt, 10) + "|" +
		strconv.Itoa(match.winner) + "|" + strconv.Itoa(match.surrenderTeam) + "|" + ranked + "|" + match.proof + "|" + seats
}

// decodeResult reads a line of encodeResult; this realm wrote it.
func decodeResult(encoded string) *result {
	parts := strings.Split(encoded, "|")
	match := &result{
		id:            codec.Atou(parts[0]),
		format:        storedInt(parts[1]),
		length:        storedInt(parts[2]),
		startAt:       storedInt64(parts[3]),
		endedAt:       storedInt64(parts[4]),
		recordedAt:    storedInt64(parts[5]),
		winner:        storedInt(parts[6]),
		surrenderTeam: storedInt(parts[7]),
		ranked:        parts[8] == "1",
		proof:         parts[9],
	}
	for _, encodedSeat := range strings.Split(parts[10], ";") {
		values := strings.Split(encodedSeat, ",")
		seat := resultPlayer{
			team: storedInt(values[1]), race: storedInt(values[2]), score: storedInt64(values[3]),
			produced: storedInt64(values[4]), eloDelta: storedInt64(values[5]), xp: storedInt64(values[6]),
		}
		if kind, ok := offChainKind(values[0]); ok {
			seat.kind = kind
		} else {
			seat.playerID = codec.Atou(values[0])
		}
		match.players = append(match.players, seat)
	}
	return match
}

// seatToken is the player of a seat in encodeResult: their id, or "guest" or
// "bot".
func seatToken(seat resultPlayer) string {
	if seat.kind != onChain {
		return seat.kind.String()
	}
	return strconv.FormatUint(seat.playerID, 10)
}

// storedInt64 reads a number this realm wrote (encodeResult): it needs no
// check.
func storedInt64(text string) int64 {
	value, _ := strconv.ParseInt(text, 10, 64)
	return value
}

// storedInt reads a small number this realm wrote (encodeResult).
func storedInt(text string) int {
	value, _ := strconv.Atoi(text)
	return value
}

// parseSeats reads the seats of RecordMatch: count of them, the two teams
// of the same size. The address of a seat off chain, or of a seat "#id",
// is "".
func parseSeats(seats string, count int) ([]address, []resultPlayer) {
	addresses := make([]address, count)
	rows := make([]resultPlayer, count)
	var teamSize [2]int
	at := 0
	for i := 0; i < count; i++ {
		var fields [6]string
		for j := range fields {
			fields[j], at = readField(seats, at)
		}
		player, team, race := fields[0], seatNumber(fields[1], 0, 1), seatNumber(fields[2], 0, numRaces-1)
		teamSize[team]++
		rows[i] = resultPlayer{team: int(team), race: int(race), score: seatNumber(fields[3], 0, maxGems), produced: seatNumber(fields[4], 0, maxGems)}
		if kind, ok := offChainKind(player); ok {
			rows[i].kind = kind // a guest or a bot gains nothing here
			continue
		}
		if len(player) > 1 && player[0] == '#' {
			// The player the game server noted when the lobby filled, whose key left it since.
			rows[i].playerID = uint64(seatNumber(player[1:], 1, maxPlayerID))
		} else {
			addr := address(player)
			if !addr.IsValid() {
				panic("game: invalid address")
			}
			addresses[i] = addr
		}
		rows[i].xp = seatNumber(fields[5], 0, maxSeatXP)
	}
	if at != len(seats) {
		panic("game: wrong number of seats for this format")
	}
	if teamSize[0] != teamSize[1] {
		panic("game: the teams must have the same size")
	}
	return addresses, rows
}

// readField reads the field of seats at position at: its length, as '0'
// plus the length, then its value. It returns the value and the position
// after it.
func readField(seats string, at int) (string, int) {
	if at >= len(seats) {
		panic("game: wrong number of seats for this format")
	}
	length := int(seats[at]) - '0'
	if length < 0 || at+1+length > len(seats) {
		panic("game: a field of the seats is cut short")
	}
	return seats[at+1 : at+1+length], at + 1 + length
}

// validProof accepts an empty proof, or a sha256 in lowercase hex.
func validProof(proof string) bool {
	if proof == "" {
		return true
	}
	if len(proof) != 64 {
		return false
	}
	for i := 0; i < len(proof); i++ {
		if !(proof[i] >= '0' && proof[i] <= '9' || proof[i] >= 'a' && proof[i] <= 'f') {
			return false
		}
	}
	return true
}

// seatNumber reads a number of the seats, between min and max, and panics
// on anything else: the server sent it.
func seatNumber(text string, min, max int64) int64 {
	value, ok := codec.ParseInt(text)
	if !ok || value < min || value > max {
		panic("game: invalid seat value " + strconv.Quote(text))
	}
	return value
}

// seatCount is the number of seats of format: 2 in 1v1, 4 in 2v2.
func seatCount(format int) int {
	if format == 1 {
		return 4
	}
	return 2
}

// eloDeltas is the rating change of each team, Elo between the average
// ratings of the two teams; ratings are those of the seats before the
// match.
func (r *result) eloDeltas(ratings []int64) [2]int64 {
	var teams [2][]int64
	for i, seat := range r.players {
		teams[seat.team] = append(teams[seat.team], ratings[i])
	}
	rating0, rating1 := elo.TeamRating(teams[0]), elo.TeamRating(teams[1])
	score0 := elo.Draw
	switch r.winner {
	case 0:
		score0 = elo.Win
	case 1:
		score0 = elo.Loss
	}
	return [2]int64{elo.Delta(rating0, rating1, score0), elo.Delta(rating1, rating0, elo.Win-score0)}
}

// getResult is a result among the last kept.
func getResult(id uint64) (*result, bool) {
	prefix := strconv.FormatUint(id, 10) + "|"
	var found *result
	for _, encoded := range recent {
		if strings.HasPrefix(encoded, prefix) {
			found = decodeResult(encoded)
		}
	}
	return found, found != nil
}
