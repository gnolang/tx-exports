// Package ironhearth_guild is a companion consumer realm demonstrating live cross-realm
// composability with Ironhearth Raid: relic-gated guild membership, war orders reading
// active Boss DNA, and damage-weighted treasury distribution using raidmath/v1.
package ironhearth_guild_v5

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/base64"
	"strconv"
	"strings"

	raidmath "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/raidmath_v5/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	ironhearth "gno.land/r/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/ironhearth_v5"
)

type WarOrder struct {
	Author    string
	Message   string
	BossWave  int
	Carapace  string
	WeakClass string
	Height    int64
}

type Guild struct {
	ID            string
	Name          string
	Founder       address
	RequiredRelic string
	TreasuryUgnot int64
	Members       []address
	Orders        []WarOrder
}

var (
	guilds     *avl.Tree
	guildOrder []string
	claimable  *avl.Tree
)

func init() {
	guilds = avl.NewTree()
	claimable = avl.NewTree()
}

func sanitizeGuildID(raw string) string {
	norm := strings.ToLower(strings.TrimSpace(raw))
	if len(norm) < 2 || len(norm) > 24 {
		return ""
	}
	for _, r := range norm {
		ok := (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' || r == '_'
		if !ok {
			return ""
		}
	}
	return norm
}

func isMember(g *Guild, addr address) bool {
	for _, m := range g.Members {
		if m == addr {
			return true
		}
	}
	return false
}

func verifyRelicGate(addr address, requiredRelic string) {
	req := strings.TrimSpace(requiredRelic)
	if req == "" {
		return
	}
	if !ironhearth.HasRelic(addr.String(), req) {
		panic("guild requires Ironhearth relic: " + req)
	}
}

// CreateGuild establishes a relic-gated guild anchored to Ironhearth Raid progression.
func CreateGuild(cur realm, guildID string, name string, requiredRelic string) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can create guilds")
	}
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("create guild is free: do not attach coins")
	}

	id := sanitizeGuildID(guildID)
	if id == "" {
		panic("invalid guildID")
	}
	if guilds.Has(id) {
		panic("guildID already exists")
	}

	caller := cur.Previous().Address()
	verifyRelicGate(caller, requiredRelic)

	cleanName := strings.TrimSpace(name)
	if cleanName == "" {
		cleanName = "Ironhearth Guild"
	}

	g := &Guild{
		ID:            id,
		Name:          cleanName,
		Founder:       caller,
		RequiredRelic: strings.TrimSpace(requiredRelic),
		Members:       []address{caller},
	}
	guilds.Set(id, g)
	guildOrder = append(guildOrder, id)

	chain.Emit("GuildCreated", "id", id, "founder", caller.String(), "relic", g.RequiredRelic)
}

// JoinGuild verifies the caller holds the guild's required Ironhearth relic on-chain.
func JoinGuild(cur realm, guildID string) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can join guilds")
	}
	id := sanitizeGuildID(guildID)
	g, ok := guilds.Get(id).(*Guild)
	if !ok || g == nil {
		panic("guild not found")
	}

	caller := cur.Previous().Address()
	if isMember(g, caller) {
		panic("already a guild member")
	}
	verifyRelicGate(caller, g.RequiredRelic)

	summary, enlisted := ironhearth.GetRaiderInfo(caller.String())
	if !enlisted || summary.Level < 1 {
		panic("enlist in Ironhearth Raid first before joining a guild")
	}

	g.Members = append(g.Members, caller)
	guilds.Set(id, g)
	chain.Emit("GuildJoined", "id", id, "member", caller.String())
}

// PostWarOrder records a tactical raid order stamped with live Ironhearth Boss DNA state.
func PostWarOrder(cur realm, guildID string, message string) {
	if !cur.Previous().IsUser() {
		panic("only user accounts can post war orders")
	}
	id := sanitizeGuildID(guildID)
	g, ok := guilds.Get(id).(*Guild)
	if !ok || g == nil {
		panic("guild not found")
	}
	caller := cur.Previous().Address()
	if !isMember(g, caller) {
		panic("only guild members can post war orders")
	}

	msg := strings.TrimSpace(message)
	if msg == "" {
		panic("war order message must not be empty")
	}
	if len(msg) > 140 {
		msg = msg[:140]
	}

	genome := ironhearth.GetBossGenomeStruct()
	summary, _ := ironhearth.GetRaiderInfo(caller.String())
	author := summary.Callsign
	if author == "" {
		author = caller.String()
	}

	order := WarOrder{
		Author:    author,
		Message:   msg,
		BossWave:  genome.Generation + 1,
		Carapace:  genome.CarapaceLabel,
		WeakClass: genome.WeakClass,
		Height:    runtime.ChainHeight(),
	}
	g.Orders = append([]WarOrder{order}, g.Orders...)
	if len(g.Orders) > 10 {
		g.Orders = g.Orders[:10]
	}
	guilds.Set(id, g)
}

// DepositGuildTreasury deposits ugnot into a guild's raid war-chest.
func DepositGuildTreasury(cur realm, guildID string) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user-call (maketx call) accepted")
	}
	id := sanitizeGuildID(guildID)
	g, ok := guilds.Get(id).(*Guild)
	if !ok || g == nil {
		panic("guild not found")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("send positive ugnot only")
	}
	g.TreasuryUgnot += sent[0].Amount
	guilds.Set(id, g)
}

// DistributeTreasury splits the guild treasury across members proportionally to live
// Ironhearth Raid TotalDamage using raidmath.SplitProportional (pull-payment safe).
func DistributeTreasury(cur realm, guildID string) int64 {
	if !cur.Previous().IsUser() {
		panic("only user accounts can distribute treasury")
	}
	id := sanitizeGuildID(guildID)
	g, ok := guilds.Get(id).(*Guild)
	if !ok || g == nil {
		panic("guild not found")
	}
	if !isMember(g, cur.Previous().Address()) {
		panic("only guild members can distribute treasury")
	}
	pool := g.TreasuryUgnot
	if pool <= 0 {
		panic("guild treasury is empty")
	}
	g.TreasuryUgnot = 0
	guilds.Set(id, g)

	weights := make([]int64, len(g.Members))
	for i, m := range g.Members {
		info, found := ironhearth.GetRaiderInfo(m.String())
		w := int64(1)
		if found && info.TotalDamage > 0 {
			w = info.TotalDamage
		}
		weights[i] = w
	}

	shares, rem := raidmath.SplitProportional(pool, 100, weights)
	if len(shares) > 0 {
		shares[0] += rem
	}

	for i, m := range g.Members {
		if shares[i] <= 0 {
			continue
		}
		k := m.String()
		prev, _ := claimable.Get(k).(int64)
		claimable.Set(k, prev+shares[i])
	}
	return pool
}

// ClaimGuildShare withdraws the caller's distributed guild treasury share.
func ClaimGuildShare(cur realm) int64 {
	if !cur.Previous().IsUser() {
		panic("only user accounts can claim guild share")
	}
	caller := cur.Previous().Address()
	key := caller.String()
	amt, ok := claimable.Get(key).(int64)
	if !ok || amt <= 0 {
		panic("no claimable guild share")
	}
	claimable.Set(key, int64(0))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amt}})
	return amt
}

func renderGuildBannerSVG(guildCount int, genomeJSON string) string {
	_ = genomeJSON
	g := ironhearth.GetBossGenomeStruct()
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="760" height="96" viewBox="0 0 760 96">` +
		`<rect width="760" height="96" rx="12" fill="#091512"/>` +
		`<text x="20" y="34" fill="#10b981" font-family="monospace" font-size="13" font-weight="bold">IRONHEARTH GUILDHALL • RELIC-GATED WAR COUNCIL</text>` +
		ufmt.Sprintf(`<text x="20" y="62" fill="#d8f3dc" font-family="sans-serif" font-size="12">Live Boss DNA: %s | Counter Weak: %s | Active Guilds: %d</text>`,
			g.CarapaceLabel, g.WeakClass, guildCount) +
		`</svg>`
	return "![Ironhearth Guildhall](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// Render displays the Guildhall overview paired with live Ironhearth Boss DNA.
func Render(_ string) string {
	genomeJSON := ironhearth.GetBossGenome()
	var sb strings.Builder
	sb.WriteString("# Ironhearth Guildhall\n\n")
	sb.WriteString(renderGuildBannerSVG(len(guildOrder), genomeJSON) + "\n\n")
	sb.WriteString("Composable companion realm querying `ironhearth.HasRelic()`, `ironhearth.GetRaiderInfo()`, and `ironhearth.GetBossGenome()` directly on-chain.\n\n")

	if len(guildOrder) == 0 {
		sb.WriteString("_No guilds founded yet._\n")
		return sb.String()
	}

	sb.WriteString("| Guild | Name | Relic Gate | Members | Treasury | Latest War Order |\n")
	sb.WriteString("|---|---|---|---:|---:|---|\n")
	for _, id := range guildOrder {
		g, ok := guilds.Get(id).(*Guild)
		if !ok || g == nil {
			continue
		}
		gate := g.RequiredRelic
		if gate == "" {
			gate = "Open"
		}
		latest := "-"
		if len(g.Orders) > 0 {
			latest = g.Orders[0].Author + ": " + g.Orders[0].Message
		}
		sb.WriteString(ufmt.Sprintf("| `%s` | %s | %s | %s | %s | %s |\n",
			g.ID, g.Name, gate, strconv.Itoa(len(g.Members)), raidmath.FormatGNOT(g.TreasuryUgnot), latest))
	}
	return sb.String()
}
