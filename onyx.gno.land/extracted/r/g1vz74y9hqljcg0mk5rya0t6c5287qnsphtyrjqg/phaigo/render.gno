package phaigo

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"

	p "gno.land/p/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
)

const (
	barColor    = "#d9480f"
	recentLimit = 10
)

// Render serves the gnoweb pages:
//
//	""               overview, stats, recent drops
//	"link/<id>"      one link drop
//	"packet/<id>"    one red packet with its claims
//	"airdrop/<id>"   one merkle airdrop
//	"batch/<id>"     one batch send
//	"creator/<addr>" everything an address created
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if path == "" {
		return renderHome()
	}
	if len(parts) != 2 {
		return notFound()
	}
	switch parts[0] {
	case KindLink, KindPacket, KindAirdrop, KindBatch:
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return notFound()
		}
		switch parts[0] {
		case KindLink:
			return renderLink(id)
		case KindPacket:
			return renderPacket(id)
		case KindAirdrop:
			return renderAirdrop(id)
		default:
			return renderBatch(id)
		}
	case "creator":
		addr := address(parts[1])
		if !addr.IsValid() {
			return notFound()
		}
		return renderCreator(addr)
	}
	return notFound()
}

func notFound() string { return "# Not found\n\n[Back to Phaigo](" + home() + ")\n" }

func home() string { return strings.TrimPrefix(realmPath, "gno.land") }

func link(sub string) string { return home() + ":" + sub }

func amountStr(a Asset, amount int64) string {
	if a.Kind == AssetNative {
		return p.FormatAmount(amount, 6) + " GNOT"
	}
	return strconv.FormatInt(amount, 10) + " " + sanitize.InlineText(a.TokenKey)
}

func when(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func expiryLine(expiresAt int64) string {
	left := expiresAt - now()
	if left <= 0 {
		return "expired " + when(expiresAt)
	}
	return when(expiresAt) + " (" + durationStr(left) + " left)"
}

func durationStr(s int64) string {
	switch {
	case s >= 86400:
		return strconv.FormatInt(s/86400, 10) + "d " + strconv.FormatInt((s%86400)/3600, 10) + "h"
	case s >= 3600:
		return strconv.FormatInt(s/3600, 10) + "h " + strconv.FormatInt((s%3600)/60, 10) + "m"
	case s >= 60:
		return strconv.FormatInt(s/60, 10) + "m"
	}
	return strconv.FormatInt(s, 10) + "s"
}

func memoLine(memo string) string {
	if memo == "" {
		return ""
	}
	return "> " + sanitize.InlineText(memo) + "\n\n"
}

func addrLink(a address) string {
	return "[" + string(a) + "](" + link("creator/"+string(a)) + ")"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Phaigo\n\n")
	b.WriteString("Claimable link drops, red packets, batch sends and Merkle airdrops for GNOT and GRC20 tokens. ")
	b.WriteString("Funds stay in this realm until claimed or returned to their creator.\n\n")

	held, owed, ok := VerifyNativeSolvency()
	solv := "yes"
	if !ok {
		solv = "NO"
	}
	b.WriteString("## Stats\n\n| | |\n|---|---|\n")
	b.WriteString("| Link drops | " + strconv.FormatInt(stats.TotalLinkDrops, 10) + " |\n")
	b.WriteString("| Red packets | " + strconv.FormatInt(stats.TotalPackets, 10) + " |\n")
	b.WriteString("| Merkle airdrops | " + strconv.FormatInt(stats.TotalAirdrops, 10) + " |\n")
	b.WriteString("| Batch sends | " + strconv.FormatInt(stats.TotalBatches, 10) + " (" + strconv.FormatInt(stats.TotalDispersedRecipients, 10) + " recipients) |\n")
	b.WriteString("| Claims | " + strconv.FormatInt(stats.TotalClaims, 10) + " by " + strconv.Itoa(uniqueClaimers.Size()) + " addresses |\n")
	b.WriteString("| GNOT held / owed | " + p.FormatAmount(held, 6) + " / " + p.FormatAmount(owed, 6) + " |\n")
	b.WriteString("| Solvent | " + solv + " |\n\n")

	b.WriteString("## Open red packets\n\n")
	n := 0
	redPackets.ReverseIterate("", "", func(_ string, v any) bool {
		pk := v.(*RedPacket)
		if packetStatus(pk) != "open" {
			return false
		}
		n++
		claimed := pk.TotalSlots - pk.RemainingSlots
		b.WriteString("- [#" + strconv.FormatUint(pk.ID, 10) + "](" + link("packet/"+strconv.FormatUint(pk.ID, 10)) + ") " +
			amountStr(pk.Asset, pk.TotalAmount) + ", " + strconv.FormatInt(claimed, 10) + "/" + strconv.FormatInt(pk.TotalSlots, 10) + " claimed " +
			p.ProgressBarImage("progress", claimed, pk.TotalSlots, 120, 10, barColor) + "\n")
		return n >= recentLimit
	})
	if n == 0 {
		b.WriteString("None right now.\n")
	}

	b.WriteString("\n## Recent link drops\n\n")
	n = 0
	linkDrops.ReverseIterate("", "", func(_ string, v any) bool {
		d := v.(*LinkDrop)
		n++
		b.WriteString("- [#" + strconv.FormatUint(d.ID, 10) + "](" + link("link/"+strconv.FormatUint(d.ID, 10)) + ") " +
			amountStr(d.Asset, d.Amount) + ", " + linkStatus(d) + "\n")
		return n >= recentLimit
	})
	if n == 0 {
		b.WriteString("None yet.\n")
	}

	b.WriteString("\n## Recent airdrops\n\n")
	n = 0
	airdrops.ReverseIterate("", "", func(_ string, v any) bool {
		ad := v.(*MerkleAirdrop)
		n++
		b.WriteString("- [#" + strconv.FormatUint(ad.ID, 10) + "](" + link("airdrop/"+strconv.FormatUint(ad.ID, 10)) + ") " +
			amountStr(ad.Asset, ad.TotalAmount) + ", " + strconv.FormatInt(ad.ClaimCount, 10) + " claims, " + airdropStatus(ad) + "\n")
		return n >= recentLimit
	})
	if n == 0 {
		b.WriteString("None yet.\n")
	}

	b.WriteString("\n## Create\n\n")
	b.WriteString("The [web app](" + webAppURL + ") generates secrets, Merkle trees and share links in the browser. From gnoweb you can also call the realm directly:\n\n")
	b.WriteString("- [Public red packet, 5 equal shares of 1 GNOT](" + txlink.NewLink("CreateRedPacketNative").
		AddArgs("slots", "5", "random", "false", "minUnit", "0", "secretHash", "", "memo", "", "expirySeconds", "86400", "requireCommit", "false").
		SetSend("5000000ugnot").URL() + ")\n")
	b.WriteString("- [Batch send](" + txlink.NewLink("BatchSendNative").URL() + ") (attach the exact total)\n")
	return b.String()
}

func renderLink(id uint64) string {
	v := linkDrops.Get(padID(id))
	if v == nil {
		return notFound()
	}
	d := v.(*LinkDrop)
	ids := strconv.FormatUint(id, 10)
	var b strings.Builder
	b.WriteString("# Link drop #" + ids + "\n\n")
	b.WriteString(memoLine(d.Memo))
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Amount | " + amountStr(d.Asset, d.Amount) + " |\n")
	b.WriteString("| Status | " + linkStatus(d) + " |\n")
	b.WriteString("| Creator | " + addrLink(d.Creator) + " |\n")
	mode := "instant (one transaction)"
	if d.RequireCommit {
		mode = "commit-reveal (two transactions)"
	}
	b.WriteString("| Claim mode | " + mode + " |\n")
	b.WriteString("| Expires | " + expiryLine(d.ExpiresAt) + " |\n")
	if d.Claimed {
		b.WriteString("| Claimed by | " + addrLink(d.ClaimedBy) + " at " + when(d.ClaimedAt) + " |\n")
	}
	b.WriteString("\n")

	if linkStatus(d) == "open" {
		if d.RequireCommit {
			b.WriteString("This drop needs a commitment before the secret is revealed. Open the share link in the web app, which does both steps.\n\n")
		} else {
			b.WriteString("## Claim\n\nPaste the secret (the part of the share link after `#`).\n\n")
			b.WriteString("<gno-form exec=\"ClaimLinkDrop\">\n")
			b.WriteString("<gno-input name=\"dropID\" type=\"number\" value=\"" + ids + "\" readonly=\"true\" />\n")
			b.WriteString("<gno-input name=\"secret\" type=\"password\" placeholder=\"secret\" />\n")
			b.WriteString("</gno-form>\n\n")
		}
	}
	if !d.Claimed && !d.Refunded {
		b.WriteString("Creator: [reclaim](" + txlink.NewLink("ReclaimLinkDrop").AddArgs("dropID", ids).URL() + ")\n")
	}
	return b.String()
}

func renderPacket(id uint64) string {
	v := redPackets.Get(padID(id))
	if v == nil {
		return notFound()
	}
	pk := v.(*RedPacket)
	ids := strconv.FormatUint(id, 10)
	claimed := pk.TotalSlots - pk.RemainingSlots
	var b strings.Builder
	b.WriteString("# Red packet #" + ids + "\n\n")
	b.WriteString(memoLine(pk.Memo))
	b.WriteString(p.ProgressBarImage("claimed", claimed, pk.TotalSlots, 320, 16, barColor) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Pool | " + amountStr(pk.Asset, pk.TotalAmount) + " |\n")
	b.WriteString("| Left | " + amountStr(pk.Asset, pk.RemainingAmount) + " |\n")
	b.WriteString("| Shares claimed | " + strconv.FormatInt(claimed, 10) + " / " + strconv.FormatInt(pk.TotalSlots, 10) + " |\n")
	split := "equal"
	if pk.Random {
		split = "random (each share between " + amountStr(pk.Asset, pk.MinUnit) + " and twice the remaining average)"
	}
	b.WriteString("| Split | " + split + " |\n")
	access := "public"
	if pk.SecretHash != "" {
		access = "needs the link secret"
		if pk.RequireCommit {
			access += ", commit-reveal"
		}
	}
	b.WriteString("| Access | " + access + " |\n")
	b.WriteString("| Status | " + packetStatus(pk) + " |\n")
	b.WriteString("| Creator | " + addrLink(pk.Creator) + " |\n")
	b.WriteString("| Expires | " + expiryLine(pk.ExpiresAt) + " |\n\n")

	if packetStatus(pk) == "open" {
		switch {
		case pk.SecretHash == "":
			b.WriteString("[Claim a share](" + txlink.NewLink("ClaimRedPacket").AddArgs("packetID", ids, "secret", "").URL() + ")\n\n")
		case !pk.RequireCommit:
			b.WriteString("## Claim\n\n<gno-form exec=\"ClaimRedPacket\">\n")
			b.WriteString("<gno-input name=\"packetID\" type=\"number\" value=\"" + ids + "\" readonly=\"true\" />\n")
			b.WriteString("<gno-input name=\"secret\" type=\"password\" placeholder=\"secret\" />\n")
			b.WriteString("</gno-form>\n\n")
		default:
			b.WriteString("Claiming needs a commitment first. Open the share link in the web app, which does both steps.\n\n")
		}
	}

	if claimed > 0 {
		var best int64 = -1
		pk.Claimers.Iterate("", "", func(_ string, v any) bool {
			if c := v.(*PacketClaim); c.Amount > best {
				best = c.Amount
			}
			return false
		})
		b.WriteString("## Claims\n\n| # | Address | Amount |\n|---|---|---|\n")
		n := 0
		pk.ClaimOrder.ReverseIterate("", "", func(_ string, v any) bool {
			c := pk.Claimers.Get(string(v.(address))).(*PacketClaim)
			mark := ""
			if pk.Random && c.Amount == best {
				mark = " (largest)"
			}
			b.WriteString("| " + strconv.FormatInt(c.SlotIndex+1, 10) + " | " + string(c.Claimer) + " | " + amountStr(pk.Asset, c.Amount) + mark + " |\n")
			n++
			return n >= maxRecentClaims
		})
		b.WriteString("\n")
	}
	if !pk.Refunded && pk.RemainingAmount > 0 && now() >= pk.ExpiresAt {
		b.WriteString("Creator: [reclaim the rest](" + txlink.NewLink("ReclaimRedPacket").AddArgs("packetID", ids).URL() + ")\n")
	}
	return b.String()
}

func renderAirdrop(id uint64) string {
	v := airdrops.Get(padID(id))
	if v == nil {
		return notFound()
	}
	ad := v.(*MerkleAirdrop)
	ids := strconv.FormatUint(id, 10)
	paid := ad.TotalAmount - ad.RemainingAmount
	var b strings.Builder
	b.WriteString("# Merkle airdrop #" + ids + "\n\n")
	b.WriteString(memoLine(ad.Memo))
	b.WriteString(p.ProgressBarImage("distributed", paid, ad.TotalAmount, 320, 16, barColor) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Total | " + amountStr(ad.Asset, ad.TotalAmount) + " |\n")
	b.WriteString("| Left | " + amountStr(ad.Asset, ad.RemainingAmount) + " |\n")
	b.WriteString("| Claims | " + strconv.FormatInt(ad.ClaimCount, 10) + " |\n")
	b.WriteString("| Root | `" + ad.MerkleRoot + "` |\n")
	b.WriteString("| Status | " + airdropStatus(ad) + " |\n")
	b.WriteString("| Creator | " + addrLink(ad.Creator) + " |\n")
	b.WriteString("| Expires | " + expiryLine(ad.ExpiresAt) + " |\n\n")
	if airdropStatus(ad) == "open" {
		b.WriteString("## Claim\n\nUse the index, amount and proof from the creator's `proofs.json` (proof hashes comma-separated).\n\n")
		b.WriteString("<gno-form exec=\"ClaimMerkleAirdrop\">\n")
		b.WriteString("<gno-input name=\"airdropID\" type=\"number\" value=\"" + ids + "\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"index\" type=\"number\" placeholder=\"index\" />\n")
		b.WriteString("<gno-input name=\"amount\" type=\"number\" placeholder=\"amount\" />\n")
		b.WriteString("<gno-input name=\"proof\" placeholder=\"proof\" />\n")
		b.WriteString("</gno-form>\n\n")
	}
	if !ad.Refunded && ad.RemainingAmount > 0 && now() >= ad.ExpiresAt {
		b.WriteString("Creator: [reclaim the rest](" + txlink.NewLink("ReclaimMerkleAirdrop").AddArgs("airdropID", ids).URL() + ")\n")
	}
	return b.String()
}

func renderBatch(id uint64) string {
	v := batches.Get(padID(id))
	if v == nil {
		return notFound()
	}
	bt := v.(*Batch)
	var b strings.Builder
	b.WriteString("# Batch send #" + strconv.FormatUint(id, 10) + "\n\n")
	b.WriteString(memoLine(bt.Memo))
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Total | " + amountStr(bt.Asset, bt.Total) + " |\n")
	b.WriteString("| Recipients | " + strconv.FormatInt(bt.Recipients, 10) + " |\n")
	b.WriteString("| Sender | " + addrLink(bt.Creator) + " |\n")
	b.WriteString("| Time | " + when(bt.CreatedAt) + " |\n")
	return b.String()
}

func renderCreator(creator address) string {
	var b strings.Builder
	b.WriteString("# Created by " + string(creator) + "\n\n")
	prefix := string(creator) + ":"
	n := 0
	b.WriteString("| Kind | Id | Amount | Status | |\n|---|---|---|---|---|\n")
	creatorIndex.ReverseIterate(prefix, prefix+"\xff", func(k string, _ any) bool {
		rest := k[len(prefix):]
		sep := strings.IndexByte(rest, ':')
		kind, pid := rest[:sep], rest[sep+1:]
		n++
		switch kind {
		case KindLink:
			d := linkDrops.Get(pid).(*LinkDrop)
			ids := strconv.FormatUint(d.ID, 10)
			action := ""
			if !d.Claimed && !d.Refunded {
				action = "[reclaim](" + txlink.NewLink("ReclaimLinkDrop").AddArgs("dropID", ids).URL() + ")"
			}
			b.WriteString("| link | [" + ids + "](" + link("link/"+ids) + ") | " + amountStr(d.Asset, d.Amount) + " | " + linkStatus(d) + " | " + action + " |\n")
		case KindPacket:
			pk := redPackets.Get(pid).(*RedPacket)
			ids := strconv.FormatUint(pk.ID, 10)
			action := ""
			if !pk.Refunded && pk.RemainingAmount > 0 && now() >= pk.ExpiresAt {
				action = "[reclaim](" + txlink.NewLink("ReclaimRedPacket").AddArgs("packetID", ids).URL() + ")"
			}
			b.WriteString("| packet | [" + ids + "](" + link("packet/"+ids) + ") | " + amountStr(pk.Asset, pk.TotalAmount) + " | " + packetStatus(pk) + " | " + action + " |\n")
		case KindAirdrop:
			ad := airdrops.Get(pid).(*MerkleAirdrop)
			ids := strconv.FormatUint(ad.ID, 10)
			action := ""
			if !ad.Refunded && ad.RemainingAmount > 0 && now() >= ad.ExpiresAt {
				action = "[reclaim](" + txlink.NewLink("ReclaimMerkleAirdrop").AddArgs("airdropID", ids).URL() + ")"
			}
			b.WriteString("| airdrop | [" + ids + "](" + link("airdrop/"+ids) + ") | " + amountStr(ad.Asset, ad.TotalAmount) + " | " + airdropStatus(ad) + " | " + action + " |\n")
		case KindBatch:
			bt := batches.Get(pid).(*Batch)
			ids := strconv.FormatUint(bt.ID, 10)
			b.WriteString("| batch | [" + ids + "](" + link("batch/"+ids) + ") | " + amountStr(bt.Asset, bt.Total) + " | sent | |\n")
		}
		return n >= 100
	})
	if n == 0 {
		return "# Created by " + string(creator) + "\n\nNothing yet.\n"
	}
	return b.String()
}
