package rooms_v2

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func (h *Hub) Render(path string) string {
	if strings.HasPrefix(path, "json/room/") {
		raw := strings.TrimPrefix(path, "json/room/")
		roomID, cursor := raw, 0
		if idx := strings.Index(raw, "?cursor="); idx != -1 {
			roomID = raw[:idx]
			if c, err := strconv.Atoi(raw[idx+8:]); err == nil && c >= 0 {
				cursor = c
			}
		}
		return h.renderRoomJSON(roomID, cursor)
	}
	if strings.HasPrefix(path, "room/") {
		return h.renderRoomDetail(strings.TrimPrefix(path, "room/"))
	}
	if path == "" {
		return h.renderHome()
	}
	return "# 404 — Route Not Found\n\n[← Back to All Rooms](:)"
}

func (h *Hub) renderHome() string {
	var sb strings.Builder
	totalRooms := h.Rooms.Size()
	totalPosts := 0
	h.Rooms.Iterate("", "", func(_ string, v any) bool {
		totalPosts += len(v.(*Room).Posts)
		return false
	})

	sb.WriteString("# " + h.Title + "\n\n")
	sb.WriteString("Gated on-chain coordination rooms supporting **Public Boards** and **E2EE Private Vaults**.\n\n")
	sb.WriteString("[+ Create Room]($help&func=CreateRoom) · [Register Encryption Key]($help&func=RegisterEncryptionKey)\n\n")
	sb.WriteString(ufmt.Sprintf("**Rooms:** %d · **Total Public Posts:** %d · **Registered E2EE Keys:** %d\n\n---\n\n",
		totalRooms, totalPosts, h.EncPubKeys.Size()))

	if totalRooms == 0 {
		sb.WriteString("_No rooms created yet. Use **Create Room** above to initialize the first channel._\n")
		return sb.String()
	}

	sb.WriteString("| Room | Mode | Gate Rule | Context | Activity | Status |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	h.Rooms.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Room)
		modeLabel := "Public Board"
		activity := ufmt.Sprintf("%d posts", len(r.Posts))
		if r.Mode == ModePrivateVault {
			modeLabel = "Private Vault (E2EE)"
			if r.HeadCID == "" {
				activity = "No CID synced"
			} else {
				activity = "`" + shortStr(r.HeadCID, 14) + "`"
			}
		}
		status := "Active"
		if r.Archived {
			status = "Archived"
		}
		ctxRef := r.ContextRef
		if ctxRef == "" {
			ctxRef = "—"
		}
		sb.WriteString(ufmt.Sprintf("| [**%s**](:room/%s) | %s | `%s` | `%s` | %s | %s |\n",
			r.ID, r.ID, modeLabel, r.GateRule, ctxRef, activity, status))
		return false
	})
	return sb.String()
}

func (h *Hub) renderRoomDetail(roomID string) string {
	v := h.Rooms.Get(roomID)
	if v == nil {
		return ufmt.Sprintf("# Room Not Found: `%s`\n\n[← Back to All Rooms](:)", roomID)
	}
	r := v.(*Room)

	var sb strings.Builder
	sb.WriteString("[← Back to All Rooms](:) · [JSON Feed](:json/room/" + r.ID + ")\n\n")
	sb.WriteString("# Room: " + r.ID + "\n\n")

	modeLabel := "Public Board"
	if r.Mode == ModePrivateVault {
		modeLabel = "Private Vault (E2EE)"
	}
	status := "Active"
	if r.Archived {
		status = "Archived (Read-Only)"
	}
	ctxRef := r.ContextRef
	if ctxRef == "" {
		ctxRef = "None"
	}

	sb.WriteString("| Property | Value |\n| :--- | :--- |\n")
	sb.WriteString(ufmt.Sprintf("| **Mode** | %s |\n", modeLabel))
	sb.WriteString(ufmt.Sprintf("| **Gate Rule** | `%s` |\n", r.GateRule))
	sb.WriteString(ufmt.Sprintf("| **Context Ref** | `%s` |\n", ctxRef))
	sb.WriteString(ufmt.Sprintf("| **Creator** | `%s` |\n", shortStr(r.Creator.String(), 16)))
	sb.WriteString(ufmt.Sprintf("| **Status** | %s |\n\n", status))

	if !r.Archived {
		if r.Mode == ModePublicBoard {
			sb.WriteString("[+ Post Reply via Adena]($help&func=PostPublic)\n\n")
		} else {
			sb.WriteString("[Sync Encrypted Head]($help&func=SyncEncryptedHead) · [Set Wrapped Key]($help&func=SetWrappedKey)\n\n")
		}
	}

	sb.WriteString("---\n\n")
	if r.Mode == ModePrivateVault {
		sb.WriteString("## Encrypted Vault State\n\n")
		if r.HeadCID == "" {
			sb.WriteString("_No encrypted IPFS snapshot synced yet._\n\n")
		} else {
			sb.WriteString(ufmt.Sprintf("- **Latest Encrypted Head CID:** `%s`\n", r.HeadCID))
		}
		sb.WriteString(ufmt.Sprintf("- **Authorized Wrapped Keys:** %d member(s)\n", r.WrappedKeys.Size()))
		return sb.String()
	}

	sb.WriteString(ufmt.Sprintf("## Thread (%d posts)\n\n", len(r.Posts)))
	if len(r.Posts) == 0 {
		sb.WriteString("_No posts yet. Be the first to post using **Post Reply via Adena** above._\n")
		return sb.String()
	}
	for i, p := range r.Posts {
		sb.WriteString(ufmt.Sprintf("### #%d · `%s` · Block %d\n\n", i+1, shortStr(p.Sender.String(), 16), p.BlockHeight))
		sb.WriteString("> " + p.BodyOrCID + "\n\n")
	}
	return sb.String()
}

func (h *Hub) renderRoomJSON(roomID string, cursor int) string {
	v := h.Rooms.Get(roomID)
	if v == nil {
		return `{"error":"room not found"}`
	}
	r := v.(*Room)
	var postsJSON strings.Builder
	postsJSON.WriteString("[")
	for i := cursor; i < len(r.Posts); i++ {
		if i > cursor {
			postsJSON.WriteString(",")
		}
		p := r.Posts[i]
		postsJSON.WriteString(ufmt.Sprintf(`{"sender":%q,"body_or_cid":%q,"block_height":%d}`,
			p.Sender.String(), p.BodyOrCID, p.BlockHeight))
	}
	postsJSON.WriteString("]")
	return ufmt.Sprintf(`{"id":%q,"mode":%d,"gate_rule":%q,"context_ref":%q,"head_cid":%q,"archived":%v,"total_posts":%d,"posts":%s}`,
		r.ID, uint8(r.Mode), r.GateRule, r.ContextRef, r.HeadCID, r.Archived, len(r.Posts), postsJSON.String())
}

func shortStr(s string, max int) string {
	if len(s) <= max || max < 8 {
		return s
	}
	return s[:max-6] + "..." + s[len(s)-4:]
}
