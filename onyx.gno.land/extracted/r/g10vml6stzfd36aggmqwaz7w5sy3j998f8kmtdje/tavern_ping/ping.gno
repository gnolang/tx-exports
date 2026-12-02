// Package tavern_ping is a throwaway realm used to prove that the three
// pieces of Tavern Royale talk to each other end to end:
//
//   - the house orchestrator (Go, gnoclient) calls HouseTick,
//   - any player (web page + Adena, gnoweb, or gnokey) calls Ping,
//   - the web page and the orchestrator read StateJSON over RPC,
//   - gnoweb shows Render.
package tavern_ping

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// MaxMessageLen is the longest message Ping accepts.
const MaxMessageLen = 64

var (
	// house is the only account allowed to call HouseTick (the orchestrator).
	house = address("g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje")

	houseTicks     int
	lastTickHeight int64

	pings          int
	lastPinger     address
	lastPingHeight int64
	lastMessage    string
)

// HouseTick can only be called by the house account. It stands in for the
// future Advance(seed, nextCommit) call of the roulette.
func HouseTick(cur realm) int {
	assertHouse(cur)
	houseTicks++
	lastTickHeight = runtime.ChainHeight()
	chain.Emit("HouseTick", "ticks", strconv.Itoa(houseTicks))
	return houseTicks
}

// Ping can be called by anyone. It stands in for the future PlaceBet call.
func Ping(cur realm, message string) int {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	if err := validateMessage(message); err != "" {
		panic(err)
	}
	pings++
	lastPinger = cur.Previous().Address()
	lastPingHeight = runtime.ChainHeight()
	lastMessage = message
	chain.Emit("Ping", "from", lastPinger.String(), "count", strconv.Itoa(pings))
	return pings
}

// StateJSON returns the realm state as a JSON object, for the web page and
// the orchestrator (read with vm/qeval, no gas).
func StateJSON() string {
	return "{" +
		`"house":` + strconv.Quote(house.String()) +
		`,"houseTicks":` + strconv.Itoa(houseTicks) +
		`,"lastTickHeight":` + strconv.FormatInt(lastTickHeight, 10) +
		`,"pings":` + strconv.Itoa(pings) +
		`,"lastPinger":` + strconv.Quote(lastPinger.String()) +
		`,"lastPingHeight":` + strconv.FormatInt(lastPingHeight, 10) +
		`,"lastMessage":` + strconv.Quote(lastMessage) +
		`,"height":` + strconv.FormatInt(runtime.ChainHeight(), 10) +
		"}"
}

func Render(path string) string {
	out := "# Tavern ping\n\n"
	out += "Realm de prueba de Tavern Royale: comprueba que el orquestador, " +
		"la web y gnoweb hablan con la cadena.\n\n"
	out += "## Casa\n\n"
	out += "- Ticks de la casa: **" + strconv.Itoa(houseTicks) + "**"
	if houseTicks > 0 {
		out += " (último en el bloque " + strconv.FormatInt(lastTickHeight, 10) + ")"
	}
	out += "\n\n## Jugadores\n\n"
	out += "- Pings: **" + strconv.Itoa(pings) + "**\n"
	if pings > 0 {
		out += "- Último: " + sanitize.InlineCode(lastPinger.String()) +
			" en el bloque " + strconv.FormatInt(lastPingHeight, 10) +
			": " + sanitize.InlineText(lastMessage) + "\n"
	}
	out += "\n[Hacer ping](" + txlink.NewLink("Ping").AddArgs("message", "hola").URL() + ")\n"
	return out
}

func assertHouse(cur realm) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	if cur.Previous().Address() != house {
		panic("house only")
	}
}

// validateMessage accepts 1..MaxMessageLen printable ASCII characters, so
// the message is always safe to embed in StateJSON.
func validateMessage(m string) string {
	if len(m) == 0 {
		return "empty message"
	}
	if len(m) > MaxMessageLen {
		return "message too long"
	}
	for i := 0; i < len(m); i++ {
		if m[i] < 0x20 || m[i] > 0x7e {
			return "message must be printable ASCII"
		}
	}
	return ""
}
