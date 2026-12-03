package gate

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/r/g13rr8kk06y08jdyja86m80a8herg4zpr084rtep/registry"
)

var webPath string

func init() {
	webPath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// Render shows Guildgate's access list with each member's status read live
// from Guildmark.
//
// Routes:
//
//	""                         access list
//	"attestation/{n}"          cross-realm read of a Guildmark attestation
//	"check/{guild}/{address}"  cross-realm verification check
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "attestation" && len(parts) == 2:
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# Invalid attestation id\n"
		}
		return renderAttestation(id)
	case parts[0] == "check" && len(parts) == 3:
		return renderCheck(parts[1], address(parts[2]))
	}
	return "# Not found\n\n[Back](" + webPath + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Guildgate\n\n")
	b.WriteString("An independent realm that consumes [Guildmark](" + registryWebPath() + "). ")
	b.WriteString("Contributors verified by a guild's maintainers can `Join` the guild's access list. ")
	b.WriteString("Every status below is read from Guildmark at render time: if an attestation is revoked ")
	b.WriteString("upstream, access is suspended here immediately.\n\n")
	if members.Size() == 0 {
		b.WriteString("_No members yet._\n")
		return b.String()
	}
	b.WriteString("| Guild | Member | Joined (block) | Guildmark status | Access |\n|---|---|---|---|---|\n")
	members.Iterate("", "", func(_ string, v any) bool {
		m := v.(*member)
		verified := registry.IsVerified(m.guildID, m.addr)
		status, access := "verified", "**active**"
		if !verified {
			status, access = "no valid attestation (revoked)", "**suspended**"
		}
		b.WriteString("| " + m.guildID + " | `" + m.addr.String() + "` | " + strconv.FormatInt(m.joinedH, 10) +
			" | " + status + " | " + access + " |\n")
		return false
	})
	return b.String()
}

func renderAttestation(id int) string {
	var b strings.Builder
	b.WriteString("# Cross-realm read: attestation #" + strconv.Itoa(id) + "\n\n")
	v, ok := registry.GetAttestation(id)
	if !ok {
		b.WriteString("Guildmark has no attestation with this id.\n")
		return b.String()
	}
	b.WriteString("Read from Guildmark via `registry.GetAttestation(" + strconv.Itoa(id) + ")`:\n\n")
	b.WriteString("- **Status:** " + strings.ToUpper(v.Status) + "\n")
	b.WriteString("- **Guild:** " + v.GuildID + "\n")
	b.WriteString("- **Contributor:** `" + v.Contributor.String() + "`\n")
	b.WriteString("- **Issuer:** `" + v.Issuer.String() + "`\n")
	b.WriteString("- **Pull request:** " + v.Repo + "#" + strconv.Itoa(v.PRNumber) + "\n")
	if v.Revoked {
		b.WriteString("- **Revoked by:** `" + v.RevokedBy.String() + "` at block " + strconv.FormatInt(v.RevokedHeight, 10) + "\n")
	}
	b.WriteString("\n[View in Guildmark](" + registryWebPath() + ":attestation/" + strconv.Itoa(id) + ")\n")
	return b.String()
}

func renderCheck(guildID string, addr address) string {
	if !addr.IsValid() {
		return "# Invalid address\n"
	}
	res := "NOT VERIFIED"
	if registry.IsVerified(guildID, addr) {
		res = "VERIFIED"
	}
	acc := "no"
	if HasAccess(guildID, addr) {
		acc = "yes"
	}
	return "# Cross-realm check\n\n- **Guild:** " + guildID + "\n- **Address:** `" + addr.String() +
		"`\n- **Guildmark says:** " + res + "\n- **Guildgate access:** " + acc + "\n"
}

// registryWebPath is the Guildmark realm's gnoweb path, read from the
// imported package itself so it follows any deployment namespace.
func registryWebPath() string {
	return strings.TrimPrefix(registry.RealmPath(), "gno.land")
}
