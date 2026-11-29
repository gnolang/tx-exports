package race

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

const revealWindow int64 = 90
const startLead int64 = 8
const capacity = 64

var names = [3]string{"Volt", "Tread", "Apex"}
var host = unsafe.OriginCaller()
var scout = forecast()
var scoutPick = leader(scout)
var current room
var personal = map[address]int{}
var humans, machine, settled int

type entry struct {
	player address
	lane   int
}

type room struct {
	id, win          int
	closeAt, startAt int64
	commitment, seed string
	done, cancelled  bool
	picks            []entry
}

func Open(_ realm, commitment string, pickSeconds int) {
	runtime.AssertOriginCall()
	require(unsafe.OriginCaller() == host, "only the deployer can host")
	require(current.id == 0 || current.done, "finish or cancel the current round first")
	require(hexValue(commitment), "expected a lowercase SHA-256 commitment")
	require(pickSeconds >= 15 && pickSeconds <= 300, "picking window must be 15-300 seconds")
	current = room{id: current.id + 1, win: -1, closeAt: time.Now().Unix() + int64(pickSeconds), commitment: commitment}
}

func Pick(_ realm, roundID, lane int) {
	runtime.AssertOriginCall()
	player := unsafe.OriginCaller()
	require(current.id > 0 && current.id == roundID && !current.done && time.Now().Unix() < current.closeAt, "picks are closed")
	require(player != host, "the host cannot score in its own round")
	require(lane >= 0 && lane < len(names), "unknown racer")
	require(len(current.picks) < capacity, "room is full")
	require(pickOf(player) == -1, "pick already locked")
	current.picks = append(current.picks, entry{player: player, lane: lane})
}

func Reveal(_ realm, roundID int, seed string) {
	runtime.AssertOriginCall()
	require(unsafe.OriginCaller() == host, "only the host can reveal")
	clock := time.Now().Unix()
	require(current.id > 0 && current.id == roundID && !current.done && current.seed == "", "round is not awaiting a seed")
	require(clock >= current.closeAt && clock < current.closeAt+revealWindow, "outside the reveal window")
	require(hexValue(seed), "expected a lowercase 32-byte seed")
	digest := sha256.Sum256([]byte(seed))
	require(hex.EncodeToString(digest[:]) == current.commitment, "seed does not match commitment")
	current.seed = seed
	current.startAt = clock + startLead
}

func Settle(_ realm, roundID int) {
	require(current.id > 0 && current.id == roundID && !current.done && current.seed != "", "round is not awaiting settlement")
	require(time.Now().Unix() >= current.startAt+ticks, "race still running")
	current.win = leader(finish(current.seed))
	current.done = true
	settled++
	var votes [3]int
	for _, pick := range current.picks {
		votes[pick.lane]++
		if pick.lane == current.win {
			personal[pick.player]++
		}
	}
	crowd := leader(votes)
	if crowd == current.win && votes[crowd] > votes[(crowd+1)%3] && votes[crowd] > votes[(crowd+2)%3] {
		humans++
	}
	if scoutPick == current.win {
		machine++
	}
}

func CancelExpired(_ realm, roundID int) {
	require(current.id > 0 && current.id == roundID && !current.done && current.seed == "", "round cannot be cancelled")
	require(time.Now().Unix() >= current.closeAt+revealWindow, "reveal window still open")
	current.done = true
	current.cancelled = true
}

func pickOf(player address) int {
	for _, pick := range current.picks {
		if pick.player == player {
			return pick.lane
		}
	}
	return -1
}

func hexValue(value string) bool {
	if len(value) != 64 {
		return false
	}
	for index := 0; index < len(value); index++ {
		char := value[index]
		if !(char >= '0' && char <= '9') && !(char >= 'a' && char <= 'f') {
			return false
		}
	}
	return true
}

func require(condition bool, message string) {
	if !condition {
		panic(message)
	}
}

func Render(path string) string {
	if path == "_state" {
		return strings.Join([]string{
			strconv.Itoa(current.id), strconv.FormatInt(current.closeAt, 10), strconv.FormatInt(current.startAt, 10),
			current.commitment, current.seed, strconv.Itoa(current.win), strconv.FormatBool(current.done), strconv.FormatBool(current.cancelled),
			strconv.Itoa(len(current.picks)), strconv.Itoa(humans), strconv.Itoa(machine), strconv.Itoa(settled), string(host),
			strconv.Itoa(scout[0]), strconv.Itoa(scout[1]), strconv.Itoa(scout[2]),
		}, "|")
	}
	if strings.HasPrefix(path, "score/") {
		player := address(strings.TrimPrefix(path, "score/"))
		return strconv.Itoa(current.id) + "|" + strconv.Itoa(pickOf(player)) + "|" + strconv.Itoa(personal[player])
	}
	page := "# Pitwall: Crowd vs. AI\n\nRainline Circuit - three racers, points only.\n\n"
	page += "**AI Scout:** " + names[scoutPick] + " (" + strconv.Itoa(scout[scoutPick]) + " of 48 public simulations).\n\n"
	page += "**Round wins:** Crowd " + strconv.Itoa(humans) + " / AI " + strconv.Itoa(machine) + "\n\n"
	if current.id == 0 {
		return page + "Waiting for the first round.\n"
	}
	page += "## Round " + strconv.Itoa(current.id) + "\n\n"
	if current.done {
		if current.cancelled {
			return page + "Round cancelled: the host did not reveal the seed in time.\n"
		}
		return page + "**Winner: " + names[current.win] + "**\n\nSeed: `" + current.seed + "`\n"
	}
	page += "**Locked picks:** " + strconv.Itoa(len(current.picks)) + "\n\nCommitment: `" + current.commitment + "`\n\n"
	if current.seed != "" {
		return page + "Seed revealed. Settle after the 30-second race ends using the Actions tab.\n"
	}
	return page + "To pick, use the Actions tab with this round ID and a racer: 0 Volt, 1 Tread, 2 Apex.\n"
}
