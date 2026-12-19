package pulse_badges

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func seedHash(s string) uint64 {
	var h uint64 = 14695981039346656037
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}

func buildBadgeSVG(seed, kind string) string {
	h := seedHash(seed)

	if kind == "gnome" {
		bgs := []string{"#F4EFE6", "#EAF4EE", "#EEF2F7", "#F7F1E8", "#EBF3F1", "#F5EEEA"}
		hats := []string{"#1D3C2E", "#9E3B2E", "#2C5282", "#744210", "#4A5568", "#2B6CB0", "#6B46C1", "#285E61"}
		trims := []string{"#D69E2E", "#38A169", "#E53E3E", "#DD6B20", "#319795", "#B7791F"}
		beards := []string{"#FFFFFF", "#E2E8F0", "#D6B588", "#A0522D", "#CBD5E0"}
		tunics := []string{"#2F5233", "#4A5568", "#7B341E", "#2C5282", "#553C9A", "#285E61"}

		bg := bgs[h%uint64(len(bgs))]
		hat := hats[(h>>4)%uint64(len(hats))]
		trim := trims[(h>>8)%uint64(len(trims))]
		beard := beards[(h>>12)%uint64(len(beards))]
		tunic := tunics[(h>>16)%uint64(len(tunics))]
		tilt := int((h>>20)%5) - 2

		return ufmt.Sprintf(`<svg viewBox="0 0 200 200" width="200" height="200" xmlns="http://www.w3.org/2000/svg"><circle cx="100" cy="100" r="95" fill="%s" stroke="%s" stroke-width="4"/><path d="M56,155 Q100,130 144,155 L150,185 Q100,198 50,185 Z" fill="%s"/><polygon points="100,14 54,84 146,84" fill="%s" stroke="#14261E" stroke-width="2"/><rect x="52" y="76" width="96" height="9" rx="4" fill="%s"/><ellipse cx="100" cy="96" rx="28" ry="18" fill="#F2D2B6"/><circle cx="90" cy="92" r="2.8" fill="#14261E"/><circle cx="110" cy="92" r="2.8" fill="#14261E"/><circle cx="100" cy="99" r="7" fill="#E3A582"/><path d="M68,98 Q100,148 132,98 Q116,108 100,106 Q84,108 68,98 Z" fill="%s" stroke="#CBD5E0" stroke-width="1.5"/><g transform="rotate(%d 100 146)"><rect x="30" y="126" width="140" height="40" rx="6" fill="#E9D8B4" stroke="#6B4F2C" stroke-width="3"/><circle cx="42" cy="146" r="5" fill="#F2D2B6" stroke="#6B4F2C" stroke-width="1.5"/><circle cx="158" cy="146" r="5" fill="#F2D2B6" stroke="#6B4F2C" stroke-width="1.5"/><text x="100" y="151" text-anchor="middle" fill="#2B1D0E" font-family="monospace" font-size="16" font-weight="bold">Gnot 4 work</text></g></svg>`, bg, hat, tunic, hat, trim, beard, tilt)
	}

	if kind == "atone" {
		rings := []string{"#3B82F6", "#6366F1", "#0EA5E9", "#818CF8", "#2563EB"}
		ring := rings[h%uint64(len(rings))]
		rot := int((h >> 6) % 180)
		return ufmt.Sprintf(`<svg viewBox="0 0 200 200" width="200" height="200" xmlns="http://www.w3.org/2000/svg"><circle cx="100" cy="100" r="95" fill="#0F172A" stroke="%s" stroke-width="4"/><g transform="rotate(%d 100 100)"><ellipse cx="100" cy="100" rx="68" ry="26" fill="none" stroke="%s" stroke-width="2.5" opacity="0.85"/><ellipse cx="100" cy="100" rx="26" ry="68" fill="none" stroke="#93C5FD" stroke-width="2" opacity="0.7"/></g><circle cx="100" cy="100" r="24" fill="%s"/><circle cx="100" cy="100" r="9" fill="#F8FAFC"/><text x="100" y="176" text-anchor="middle" fill="#BFDBFE" font-family="monospace" font-size="13" font-weight="bold">ATONE PULSE</text></svg>`, ring, rot, ring, ring)
	}

	// Default Badger (shown until wallet locks in a one-time mint, or if minted as badger)
	bgs := []string{"#ECE7DF", "#E5EFE9", "#EFECE6", "#E8ECF1"}
	furs := []string{"#2D3748", "#1F2937", "#3B3A36", "#292524"}
	bg := bgs[h%uint64(len(bgs))]
	fur := furs[(h>>5)%uint64(len(furs))]
	return ufmt.Sprintf(`<svg viewBox="0 0 200 200" width="200" height="200" xmlns="http://www.w3.org/2000/svg"><circle cx="100" cy="100" r="95" fill="%s" stroke="%s" stroke-width="4"/><circle cx="58" cy="64" r="16" fill="%s"/><circle cx="142" cy="64" r="16" fill="%s"/><circle cx="58" cy="64" r="8" fill="#F7FAFC"/><circle cx="142" cy="64" r="8" fill="#F7FAFC"/><ellipse cx="100" cy="108" rx="54" ry="46" fill="#F7FAFC" stroke="%s" stroke-width="3"/><path d="M56,74 Q74,104 68,142 Q50,122 56,74 Z" fill="%s"/><path d="M144,74 Q126,104 132,142 Q150,122 144,74 Z" fill="%s"/><circle cx="76" cy="104" r="5" fill="#F7FAFC"/><circle cx="124" cy="104" r="5" fill="#F7FAFC"/><ellipse cx="100" cy="128" rx="12" ry="8" fill="%s"/><text x="100" y="176" text-anchor="middle" fill="%s" font-family="monospace" font-size="12" font-weight="bold">PULSE BADGER</text></svg>`, bg, fur, fur, fur, fur, fur, fur, fur, fur)
}

func Render(path string) string {
	if strings.HasPrefix(path, "svg/wallet/") {
		addr := strings.TrimPrefix(path, "svg/wallet/")
		if b, ok := activeBadgeFor(addr); ok {
			return buildBadgeSVG(b.Seed, b.Kind)
		}
		return buildBadgeSVG(addr, "badger")
	}
	if strings.HasPrefix(path, "svg/") {
		idStr := strings.TrimPrefix(path, "svg/")
		raw := tokens.Get(idStr)
		if raw == nil {
			return "404: token not found"
		}
		b := raw.(*PulseBadge)
		return buildBadgeSVG(b.Seed, b.Kind)
	}
	if strings.HasPrefix(path, "json/wallet/") {
		addr := strings.TrimPrefix(path, "json/wallet/")
		hasMinted := mintedByAddr.Has(addr)
		if b, ok := activeBadgeFor(addr); ok {
			return ufmt.Sprintf(
				`{"wallet":%q,"locked":true,"has_minted":%v,"token_id":%d,"kind":%q,"seed":%q,"transfers_enabled":%v}`,
				addr, hasMinted, b.TokenID, b.Kind, b.Seed, transfersEnabled,
			)
		}
		return ufmt.Sprintf(
			`{"wallet":%q,"locked":false,"has_minted":%v,"token_id":0,"kind":"badger","seed":%q,"transfers_enabled":%v}`,
			addr, hasMinted, addr, transfersEnabled,
		)
	}

	out := ufmt.Sprintf("# %s (%s)\n\n", Name(), Symbol())
	out += ufmt.Sprintf("- **Total Minted:** %d\n- **Marketplace Transfers Enabled:** %v\n\n", nextTokenID, transfersEnabled)
	if nextTokenID == 0 {
		return out + "_No Pulse Badges minted yet. Unminted wallets display the default Badger until locked._\n"
	}
	out += "| Token ID | Kind | Current Owner | Original Seed | SVG |\n| :--- | :--- | :--- | :--- | :--- |\n"
	for i := uint64(1); i <= nextTokenID; i++ {
		raw := tokens.Get(strconv.FormatUint(i, 10))
		if raw == nil {
			continue
		}
		b := raw.(*PulseBadge)
		out += ufmt.Sprintf("| #%d | **%s** | `%s` | `%s` | [View SVG](:svg/%d) |\n",
			b.TokenID, b.Kind, b.Owner.String(), b.Seed, b.TokenID)
	}
	return out
}
