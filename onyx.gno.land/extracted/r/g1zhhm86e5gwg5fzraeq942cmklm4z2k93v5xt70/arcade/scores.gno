package arcade

import "chain/runtime"

type board struct{ gameID, name, mode string }
type result struct {
	player string
	score  int
}

const topLimit = 100

func CreateBoard(cur realm, id, name, mode string) string {
	runtime.AssertOriginCall()
	owned(id, caller(cur.IsCurrent(), cur.Previous().Address()))
	active(id)
	require(mode == "client" || mode == "stones-v1", "INVALID_MODE")
	key := id + "/" + slug(name)
	require(!db.Has("board/"+key), "DUPLICATE")
	db.Set("board/"+key, board{id, slug(name), mode})
	appendID("boards/"+id, key)
	if mode == "stones-v1" {
		// The slash separates this reserved key from all author-defined slugs.
		win := id + "/proof/first-win"
		if !db.Has("badge/"+win) {
			db.Set("badge/"+win, badge{win, "First verified win", "stones-v1"})
			appendID("badges/"+id, win)
		}
	}
	return key
}
func getBoard(key string) board {
	b, ok := db.Get("board/" + key).(board)
	require(ok, "BOARD_NOT_FOUND")
	return b
}
func writable(key, mode string) {
	b := getBoard(key)
	active(b.gameID)
	require(b.mode == mode, "WRONG_MODE")
}
func top(key string) []result {
	rows, _ := db.Get("top/" + key).([]result)
	return rows
}
func record(key, who string, score int) int {
	require(score >= 0 && score <= 2147483647, "INVALID_SCORE")
	path := "best/" + key + "/" + who
	old, ok := db.Get(path).(int)
	if ok && score <= old {
		return old
	}
	db.Set(path, score)
	rows := make([]result, 0, topLimit)
	added := false
	for _, row := range top(key) {
		if row.player == who {
			continue
		}
		if !added && (score > row.score || (score == row.score && who < row.player)) {
			rows = append(rows, result{who, score})
			added = true
		}
		if len(rows) == topLimit {
			break
		}
		rows = append(rows, row)
		if len(rows) == topLimit {
			break
		}
	}
	if !added && len(rows) < topLimit {
		rows = append(rows, result{who, score})
	}
	db.Set("top/"+key, rows)
	return score
}
func SubmitScore(cur realm, key string, score int) int {
	runtime.AssertOriginCall()
	who := caller(cur.IsCurrent(), cur.Previous().Address())
	writable(key, "client")
	return record(key, who, score)
}

// Replay a complete winning game in one transaction. No client-supplied score.
func FinishStones(cur realm, key string, round int, moves string) int {
	runtime.AssertOriginCall()
	who := caller(cur.IsCurrent(), cur.Previous().Address())
	writable(key, "stones-v1")
	path := "round/" + key + "/" + who
	require(round == number(path)+1, "STALE")
	require(len(moves) > 0 && len(moves) <= 21, "INVALID_MOVES")
	left := 21
	for i := 0; i < len(moves); i++ {
		take := int(moves[i]) - 48
		require(take >= 1 && take <= 3 && take <= left, "INVALID_MOVES")
		left -= take
		if left == 0 {
			require(i == len(moves)-1, "INVALID_MOVES")
			break
		}
		require(left > 2, "BOT_WINS")
		left -= 2
	}
	require(left == 0, "INCOMPLETE")
	db.Set(path, round)
	score := 22 - len(moves)
	record(key, who, score)
	win := getBoard(key).gameID + "/proof/first-win"
	if !db.Has("grant/"+who+"/"+win) {
		grant(who, win)
	}
	return score
}

type badge struct{ id, title, issuer string }

func DefineBadge(cur realm, id, name, title string) string {
	runtime.AssertOriginCall()
	who := caller(cur.IsCurrent(), cur.Previous().Address())
	owned(id, who)
	active(id)
	key := id + "/" + slug(name)
	require(!db.Has("badge/"+key), "DUPLICATE")
	db.Set("badge/"+key, badge{key, field(title, 80), who})
	appendID("badges/"+id, key)
	return key
}
func GrantBadge(cur realm, id, name string, player address) {
	runtime.AssertOriginCall()
	who := caller(cur.IsCurrent(), cur.Previous().Address())
	owned(id, who)
	active(id)
	require(player.IsValid(), "INVALID_ADDRESS")
	key := id + "/" + slug(name)
	require(db.Has("badge/"+key), "BADGE_NOT_FOUND")
	grant(string(player), key)
}

func grant(player, key string) {
	require(db.Has("badge/"+key), "BADGE_NOT_FOUND")
	require(!db.Has("grant/"+player+"/"+key), "DUPLICATE")
	db.Set("grant/"+player+"/"+key, true)
	appendID("earned/"+player, key)
}
