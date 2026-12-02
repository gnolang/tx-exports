package tavern

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/fairness"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render is the secondary interface, shown by gnoweb. Paths:
//
//	""               table, current round, recent rounds
//	"round/<id>"     one round, step-by-step verification
//	"player/<addr>"  a player's balance and bets
//	"stats"          frequency of each number
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "round/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "round/"), 10, 64)
		if err != nil {
			return "# Ronda no válida\n"
		}
		return renderRound(id)
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(address(strings.TrimPrefix(path, "player/")))
	case path == "stats":
		return renderStats()
	}
	return "# 404\n\n[Volver a la mesa](" + realmLink("") + ")\n"
}

const disclaimer = "> Demo técnica: las fichas TAV no tienen valor y no se pueden canjear.\n\n"

func renderHome() string {
	h := runtime.ChainHeight()
	out := "# 🎰 Tavern Royale · Ruleta\n\n" + disclaimer
	out += "Ruleta europea *provably fair*: la casa se compromete con su semilla antes de cada ronda " +
		"y cada jugador aporta la suya. Tu número es `sha256(semilla ‖ ronda ‖ jugador ‖ tu semilla) mod 37`.\n\n"
	out += "Banca: **" + strconv.FormatInt(bank, 10) + " TAV** (reservado: " +
		strconv.FormatInt(reserved, 10) + ") · Bloque " + strconv.FormatInt(h, 10) + "\n\n"

	out += "## Ronda actual\n\n"
	r := getRound(currentRound)
	if r == nil {
		out += "Todavía no hay ninguna ronda abierta.\n\n"
	} else {
		out += "Ronda **#" + strconv.FormatUint(r.ID, 10) + "** · " + phaseLabel(r.Phase(h))
		if r.Phase(h) == "open" {
			if r.ClosesAt == 0 {
				out += " · la cuenta atrás empieza con la primera apuesta"
			} else {
				out += " · cierra en " + strconv.FormatInt(r.ClosesAt-h, 10) + " bloques"
			}
		}
		out += " · " + strconv.Itoa(len(r.Bets)) + " apuestas\n\n"
		out += "Compromiso: `" + r.Commit + "`\n\n"
		if r.Phase(h) == "open" {
			out += "- [Pedir fichas](" + txlink.NewLink("Faucet").URL() + ")\n"
			out += "- [Apostar 10 al rojo](" + txlink.NewLink("PlaceBet").
				AddArgs("roundID", strconv.FormatUint(r.ID, 10), "clientSeed", "cambia-esto", "wagers", "red:10").URL() + ")\n"
			out += "- [Apostar 5 al 17](" + txlink.NewLink("PlaceBet").
				AddArgs("roundID", strconv.FormatUint(r.ID, 10), "clientSeed", "cambia-esto", "wagers", "straight:17:5").URL() + ")\n\n"
		}
	}

	out += "## Últimas rondas\n\n| Ronda | Estado | Apuestas | Verificar |\n|---|---|---|---|\n"
	n := 0
	rounds.ReverseIterate("", "", func(_ string, v any) bool {
		rr := v.(*Round)
		out += "| #" + strconv.FormatUint(rr.ID, 10) + " | " + phaseLabel(rr.Phase(h)) + " | " +
			strconv.Itoa(len(rr.Bets)) + " | [ver](" + realmLink("round/"+strconv.FormatUint(rr.ID, 10)) + ") |\n"
		n++
		return n >= 10
	})
	out += "\n[Estadísticas](" + realmLink("stats") + ")\n"
	return out
}

func renderRound(id uint64) string {
	r := getRound(id)
	if r == nil {
		return "# Ronda #" + strconv.FormatUint(id, 10) + "\n\nNo existe o ya se ha podado.\n"
	}
	h := runtime.ChainHeight()
	out := "# Ronda #" + strconv.FormatUint(id, 10) + " · " + phaseLabel(r.Phase(h)) + "\n\n"
	out += "- Abierta en el bloque " + strconv.FormatInt(r.OpenedAt, 10)
	if r.ClosesAt != 0 {
		out += ", cierre en " + strconv.FormatInt(r.ClosesAt, 10) +
			", timeout en " + strconv.FormatInt(r.ClosesAt+RevealTimeout, 10)
	} else {
		out += ", sin apuestas todavía"
	}
	out += "\n"
	out += "- Compromiso `C = " + r.Commit + "`\n"
	if r.Revealed() {
		out += "- Semilla revelada `S = " + r.Seed + "`\n"
		seed, _ := fairness.ParseHex32(r.Seed)
		commit, _ := fairness.ParseHex32(r.Commit)
		out += "- Comprobación `sha256(S) == C`: " + checkMark(fairness.VerifyCommit(seed[:], commit)) + "\n"
	} else {
		out += "- Semilla: sin revelar todavía\n"
	}
	out += "\n## Apuestas\n\n| Jugador | Semilla del jugador | Apuestas | Número | Pago | Estado |\n|---|---|---|---|---|---|\n"
	for _, b := range r.Bets {
		num := "–"
		if b.Result >= 0 {
			num = numberLabel(b.Result)
		}
		out += "| [" + shortAddr(b.Player) + "](" + realmLink("player/"+b.Player.String()) + ") | " +
			sanitize.InlineCode(b.ClientSeed) + " | " + sanitize.InlineCode(b.Wagers) + " | " +
			num + " | " + strconv.FormatInt(b.Payout, 10) + " | " + b.Status.String() + " |\n"
	}
	if r.Revealed() {
		out += "\n## Cómo verificarlo tú\n\n```\n" +
			"input = S (32 bytes) ‖ uint64_be(" + strconv.FormatUint(r.ID, 10) + ") ‖ len(jugador) (1 byte) ‖ jugador ‖ semilla_jugador\n" +
			"n     = uint64_be(sha256(input)[0:8]) mod 37\n```\n"
	}
	return out
}

func renderPlayer(addr address) string {
	if !addr.IsValid() {
		return "# Dirección no válida\n"
	}
	h := runtime.ChainHeight()
	out := "# Jugador " + sanitize.InlineCode(addr.String()) + "\n\n" + disclaimer
	p := getPlayer(addr)
	if p == nil {
		return out + "Todavía no ha jugado. [Pedir fichas](" + txlink.NewLink("Faucet").URL() + ")\n"
	}
	out += "Saldo: **" + strconv.FormatInt(p.Balance, 10) + " TAV**\n\n"
	out += "| Ronda | Apuestas | Número | Pago | Estado |\n|---|---|---|---|---|\n"
	for i := len(p.Rounds) - 1; i >= 0; i-- {
		r := getRound(p.Rounds[i])
		if r == nil {
			continue
		}
		b := r.betOf(addr)
		if b == nil {
			continue
		}
		num := "–"
		if b.Result >= 0 {
			num = numberLabel(b.Result)
		}
		status := b.Status.String()
		if b.Status == BetPending && r.Phase(h) == "expired" {
			status = "[reclamar timeout](" + txlink.NewLink("ClaimTimeout").
				AddArgs("roundID", strconv.FormatUint(r.ID, 10)).URL() + ")"
		}
		out += "| [#" + strconv.FormatUint(r.ID, 10) + "](" + realmLink("round/"+strconv.FormatUint(r.ID, 10)) + ") | " +
			sanitize.InlineCode(b.Wagers) + " | " + num + " | " +
			strconv.FormatInt(b.Payout, 10) + " | " + status + " |\n"
	}
	return out
}

func renderStats() string {
	out := "# Estadísticas\n\n"
	out += "Tiradas: " + strconv.FormatInt(totalSpins, 10) + " · Apostado: " + strconv.FormatInt(totalStaked, 10) +
		" · Pagado: " + strconv.FormatInt(totalPaid, 10) + "\n\n| Número | Veces |\n|---|---|\n"
	for n, c := range numberCounts {
		out += "| " + numberLabel(n) + " | " + strconv.FormatInt(c, 10) + " |\n"
	}
	return out
}

func phaseLabel(p string) string {
	switch p {
	case "open":
		return "🟢 abierta"
	case "closed":
		return "⏳ cerrada, esperando revelado"
	case "revealed":
		return "✅ revelada"
	}
	return "⌛ caducada (timeout)"
}

func numberLabel(n int) string {
	switch {
	case n == 0:
		return "🟢 0"
	case IsRed(n):
		return "🔴 " + strconv.Itoa(n)
	}
	return "⚫ " + strconv.Itoa(n)
}

func checkMark(ok bool) string {
	if ok {
		return "✅"
	}
	return "❌"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// realmLink returns a gnoweb link to a path of this realm, wherever it is
// deployed (development path or the final /v1).
func realmLink(path string) string {
	pkg := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	if path == "" {
		return pkg
	}
	return pkg + ":" + path
}
