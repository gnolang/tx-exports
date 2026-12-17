package latido

import (
	"strconv"
	"strings"
	"time"
	"unicode"
)

// Encode punctuation as character references before Markdown parsing.
// Keep arbitrary names out of links and bound display work only.
func displayName(name string) string {
	var out strings.Builder
	for i, r := range name {
		if i >= 160 {
			out.WriteString("…")
			break
		}
		if !unicode.IsPrint(r) {
			out.WriteString(" ")
		} else if r == ' ' || unicode.IsLetter(r) || unicode.IsDigit(r) {
			out.WriteString(string(r))
		} else {
			out.WriteString("&#" + strconv.Itoa(int(r)) + ";")
		}
	}
	return out.String()
}

func status(c Challenge) string {
	if c.Expires <= blockTime() {
		return "Vencido"
	}
	if !c.Active {
		return "Inactivo"
	}
	return "Activo"
}

func Render(cur realm, path string) string {
	return render("/"+strings.SplitN(cur.PkgPath(), "/", 2)[1]+":", path)
}

func render(base, path string) string {
	const missing = "# LATIDO\n\nPágina no encontrada."
	if path == "" {
		var out strings.Builder
		out.WriteString("# LATIDO\n\n" + strconv.Itoa(ProofCount()) + " pruebas aceptadas · " + strconv.Itoa(ChallengeCount()) + " desafíos\n\n## Desafíos\n\n")
		for _, c := range Challenges(0, 10) {
			out.WriteString("- [" + c.ID + "](" + base + "challenge/" + c.ID + ") · " + displayName(c.Name) + " · " + status(c) + "\n")
		}
		offset := ProofCount() - 10
		if offset < 0 {
			offset = 0
		}
		out.WriteString("\n## Últimas pruebas\n\n" + proofLinks(base, History(offset, 10)))
		return out.String()
	}
	parts := strings.SplitN(path, "/", 2)
	if len(parts) != 2 {
		return missing
	}
	id := parts[1]
	switch parts[0] {
	case "challenge":
		if validID(id) {
			if c, ok := ChallengeByID(id); ok {
				return "# Desafío " + id + "\n\n" + displayName(c.Name) + "\n\n" + status(c) + " · Vence en " + strconv.FormatInt(c.Expires, 10) + " (Unix UTC)"
			}
		}
	case "user":
		if validUser(id) {
			offset := ProofCountOf(id) - 10
			if offset < 0 {
				offset = 0
			}
			return "# Cuenta " + id + "\n\n" + strconv.FormatInt(PointsOf(id), 10) + " puntos · Racha de " + strconv.Itoa(StreakOf(id)) + " días · " + strconv.Itoa(ProofCountOf(id)) + " pruebas\n\n" + proofLinks(base, HistoryOf(id, offset, 10))
		}
	case "proof":
		if validHash(id) {
			if p, ok := ProofByHash(id); ok {
				return "# Prueba " + strconv.Itoa(p.Number) + "\n\n" + p.SessionHash + "\n\n[" + p.User + "](" + base + "user/" + p.User + ") · [" + p.ChallengeID + "](" + base + "challenge/" + p.ChallengeID + ")\n\n" + strconv.Itoa(p.Score) + " puntos · " + time.Unix(p.Day*86400, 0).UTC().Format("2006-01-02") + " UTC"
			}
		}
	}
	return missing
}

func proofLinks(base string, page []Proof) string {
	var out strings.Builder
	for _, p := range page {
		out.WriteString("- [Prueba " + strconv.Itoa(p.Number) + "](" + base + "proof/" + p.SessionHash + ") · " + p.ChallengeID + " · " + strconv.Itoa(p.Score) + " puntos\n")
	}
	return out.String()
}
