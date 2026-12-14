package brawl

import (
	"strconv"
	"testing"
)

func fake(id int, who string, g int) string {
	return encode(&Ghost{ID: id, Player: address(who), Name: "p" + strconv.Itoa(id), Gold: g, Inputs: "a|b"})
}

func TestBoard(t *testing.T) {
	board = [TopSize]string{}
	for i := 0; i < 12; i++ {
		who := "player" + strconv.Itoa(i)
		g := 10 + i
		if p := place(who, g); p >= 0 {
			insert(fake(100+i, who, g), who)
		}
	}
	if gold(board[0]) != 21 || gold(board[TopSize-1]) != 12 {
		t.Fatalf("board ends: %d .. %d", gold(board[0]), gold(board[TopSize-1]))
	}
	if place("newcomer", 12) != -1 || place("newcomer", 13) != TopSize-1 {
		t.Fatal("a newcomer must beat the 10th place")
	}
	// a player keeps one place, and only a better score moves it
	if place("player5", 14) != -1 {
		t.Fatal("player5 already has 15")
	}
	insert(fake(200, "player5", 30), "player5")
	n := 0
	for _, s := range board {
		if player(s) == "player5" {
			n++
		}
	}
	if n != 1 || gold(board[0]) != 30 {
		t.Fatalf("player5 holds %d places, top is %d", n, gold(board[0]))
	}
	if g := decode(board[0]); g.Inputs != "a|b" || g.Name != "p200" {
		t.Fatalf("decode: %+v", g)
	}
	board = [TopSize]string{}
}
