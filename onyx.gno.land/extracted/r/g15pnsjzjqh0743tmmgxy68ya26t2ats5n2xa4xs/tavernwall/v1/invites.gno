package tavernwall

import (
	"chain"
	"strings"
)

// Invites reward players for bringing in newcomers who actually play. At
// Register time a newcomer may name an inviter; the inviter can later claim a
// one-time bonus once that newcomer has painted InvitePixels pixels (by their
// own hand, not via tools) across InviteDays distinct days. Each inviter can
// claim at most MaxInvitesPerSeason such bonuses per season.

// trackDirectPaint records a player's own (non-tool) paint for invite
// qualification: a running total and the count of distinct days painted. Called
// from Paint/PaintMany only, never from tools, so tool paints can't farm the
// invite bonus. PaintDayKey starts at -1 (see newPlayer) so the first paint
// always counts as a new day.
func trackDirectPaint(p *Player, now int64) {
	p.DirectPaints++
	if d := dayOf(now); p.PaintDayKey != d {
		p.PaintDayKey = d
		p.PaintDays++
	}
}

// inviteQualified reports whether an invitee has met the paint/day thresholds.
func inviteQualified(inv *Player) bool {
	return inv.DirectPaints >= int64(settings.InvitePixels) &&
		inv.PaintDays >= settings.InviteDays
}

// ClaimInvite lets the caller (the inviter) claim the bonus for one invitee who
// named them at registration and has since qualified. The bonus is a milestone
// reward credited directly (not subject to the daily paint-earn cap). Each
// invitee can be claimed once; each inviter is capped per season.
func ClaimInvite(cur realm, invitee string) {
	now := nowUnix()
	ensureSeason(now)
	inviter := mustPlayer(cur.Previous().Address())

	inv, ok := playerByAddr(address(invitee))
	if !ok {
		panic("tavernwall: invitee is not registered")
	}
	if inv.InvitedBy != inviter.ID {
		panic("tavernwall: you did not invite this player")
	}
	if inv.InviteClaimed {
		panic("tavernwall: this invite was already claimed")
	}
	// lazily reset the per-season invite allowance at the season boundary.
	if inviter.InvitesSeason != season.Number {
		inviter.InvitesAwarded = 0
		inviter.InvitesSeason = season.Number
	}
	if inviter.InvitesAwarded >= settings.MaxInvitesPerSeason {
		panic("tavernwall: invite limit reached for this season")
	}
	if !inviteQualified(inv) {
		panic("tavernwall: invitee has not qualified yet")
	}

	inv.InviteClaimed = true
	inviter.InvitesAwarded++
	inviter.Points += settings.InviteBonus

	chain.Emit("Invite",
		"inviter", inviter.Addr.String(),
		"invitee", inv.Addr.String(),
		"bonus", i64toa(settings.InviteBonus),
	)
}

// InviteJSON reports an invitee's qualification progress and whether their
// invite has been claimed, for the inviter's UI.
func InviteJSON(invitee string) string {
	inv, ok := playerByAddr(address(invitee))
	if !ok {
		return `{"found":false}`
	}
	var b strings.Builder
	b.WriteString(`{"found":true,"invitee":`)
	b.WriteString(jsonString(inv.Addr.String()))
	b.WriteString(`,"invitedBy":`)
	b.WriteString(u32toa(inv.InvitedBy))
	b.WriteString(`,"directPaints":`)
	b.WriteString(i64toa(inv.DirectPaints))
	b.WriteString(`,"paintDays":`)
	b.WriteString(itoa(inv.PaintDays))
	b.WriteString(`,"needPixels":`)
	b.WriteString(itoa(settings.InvitePixels))
	b.WriteString(`,"needDays":`)
	b.WriteString(itoa(settings.InviteDays))
	b.WriteString(`,"qualified":`)
	b.WriteString(boolStr(inviteQualified(inv)))
	b.WriteString(`,"claimed":`)
	b.WriteString(boolStr(inv.InviteClaimed))
	b.WriteByte('}')
	return b.String()
}
