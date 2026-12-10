package tavernquiz

import (
	"strings"
	"testing"
)

// testOwner adalah alamat caller default di `gno test` (terverifikasi
// lewat probe 9 Des 2026). PERHATIAN: alamat ini diturunkan dari path
// modul realm — saat path modul diganti ke namespace alamat deployer
// (g130z4mqf9axl365rlsaupnrugxj7c5273zcp73u), caller default berubah
// dan testOwner WAJIB di-probe ulang (nilai baru di bawah, probe
// 9 Des 2026 malam). Tiap test meng-assign var owner langsung
// karena init() di test env tidak punya konteks tx (OriginCaller kosong).
// On-chain, owner diisi init() dari EOA deployer — verifikasi saat deploy.
var testOwner = address("g1uecd3mquhffa5s8p0szuzad97ppep9jpkjfwsq")

// CATATAN: `gno test` menjalankan semua test dalam SATU machine dengan
// state realm yang dipakai bersama (init hanya jalan sekali). Karena itu
// tidak ada test yang boleh mengasumsikan ID soal, jumlah soal, atau skor
// awal — tiap test memakai soal baru yang ia tambahkan sendiri.

// addTestQuestion menambahkan satu soal baru dan mengembalikan ID-nya.
func addTestQuestion(cur realm, t *testing.T, text string, correct int) int {
	before := QuestionCount()
	id := AddQuestion(cross(cur), text, "Pilihan A", "Pilihan B", "Pilihan C", "Pilihan D", correct)
	if id != before {
		t.Fatalf("expected new id %d, got %d", before, id)
	}
	return id
}

func TestSeedAndActiveQuestion(cur realm, t *testing.T) {
	owner = testOwner
	before := QuestionCount()
	msg := SeedQuestions(cross(cur))
	if before == 0 {
		if msg != "seeded 7 questions" {
			t.Fatalf("expected seeded message, got %q", msg)
		}
		if QuestionCount() != 7 {
			t.Fatalf("expected 7 questions, got %d", QuestionCount())
		}
	} else if msg != "already seeded" {
		t.Fatalf("expected already seeded, got %q", msg)
	}
	// Seed kedua kali harus selalu ditolak.
	msg2 := SeedQuestions(cross(cur))
	if msg2 != "already seeded" {
		t.Fatalf("expected already seeded, got %q", msg2)
	}
	q, ok := GetActiveQuestion()
	if !ok {
		t.Fatalf("expected active question")
	}
	if q.Text == "" || q.Choices[0] == "" {
		t.Fatalf("active question is empty")
	}
}

func TestAddQuestionAndSetActive(cur realm, t *testing.T) {
	owner = testOwner
	id := addTestQuestion(cur, t, "Hewan apa yang suka berendam di air panas?", 0)
	SetActiveQuestion(cross(cur), id)
	if GetActiveID() != id {
		t.Fatalf("expected active id %d, got %d", id, GetActiveID())
	}
	q, ok := GetQuestion(id)
	if !ok || q.Correct != 0 {
		t.Fatalf("question %d not stored correctly", id)
	}
}

func TestAnswerCorrect(cur realm, t *testing.T) {
	owner = testOwner
	id := addTestQuestion(cur, t, "Soal benar", 1)
	before := GetScore(testOwner)
	ok, msg := Answer(cross(cur), id, 1)
	if !ok {
		t.Fatalf("expected correct answer, got msg %q", msg)
	}
	if GetScore(testOwner) != before+1 {
		t.Fatalf("expected score %d, got %d", before+1, GetScore(testOwner))
	}
}

func TestAnswerWrong(cur realm, t *testing.T) {
	owner = testOwner
	id := addTestQuestion(cur, t, "Soal salah", 1)
	before := GetScore(testOwner)
	ok, _ := Answer(cross(cur), id, 2)
	if ok {
		t.Fatalf("expected wrong answer")
	}
	if GetScore(testOwner) != before {
		t.Fatalf("expected score unchanged %d, got %d", before, GetScore(testOwner))
	}
}

func TestAnswerTwiceRejected(cur realm, t *testing.T) {
	owner = testOwner
	id := addTestQuestion(cur, t, "Soal dua kali", 3)
	before := GetScore(testOwner)
	ok, _ := Answer(cross(cur), id, 3)
	if !ok {
		t.Fatalf("first answer should be correct")
	}
	ok2, msg2 := Answer(cross(cur), id, 3)
	if ok2 {
		t.Fatalf("second answer must be rejected")
	}
	if msg2 != "already answered this question" {
		t.Fatalf("unexpected second-answer message %q", msg2)
	}
	if GetScore(testOwner) != before+1 {
		t.Fatalf("expected score %d, got %d", before+1, GetScore(testOwner))
	}
}

func TestAnswerInvalidQuestion(cur realm, t *testing.T) {
	owner = testOwner
	ok, msg := Answer(cross(cur), 9999, 0)
	if ok {
		t.Fatalf("answer to missing question must fail")
	}
	if msg != "question not found" {
		t.Fatalf("unexpected message %q", msg)
	}
}

func TestLeaderboard(cur realm, t *testing.T) {
	owner = testOwner
	id1 := addTestQuestion(cur, t, "Soal leaderboard 1", 0)
	id2 := addTestQuestion(cur, t, "Soal leaderboard 2", 2)
	before := GetScore(testOwner)
	Answer(cross(cur), id1, 0) // benar +1
	Answer(cross(cur), id2, 2) // benar +1
	if GetScore(testOwner) != before+2 {
		t.Fatalf("expected score %d, got %d", before+2, GetScore(testOwner))
	}
	board := Leaderboard()
	found := false
	for _, e := range board {
		if e.Address == testOwner.String() {
			found = true
			if e.Score != before+2 {
				t.Fatalf("leaderboard score mismatch: expected %d, got %d", before+2, e.Score)
			}
		}
	}
	if !found {
		t.Fatalf("owner not found in leaderboard")
	}
}

func TestRender(cur realm, t *testing.T) {
	owner = testOwner
	id := addTestQuestion(cur, t, "Soal render unik: hewan apa ini?", 0)
	SetActiveQuestion(cross(cur), id)
	out := Render("")
	if !strings.Contains(out, "Tavern Quiz") {
		t.Fatalf("render missing title")
	}
	if !strings.Contains(out, "Soal render unik") {
		t.Fatalf("render missing active question")
	}
	if !strings.Contains(out, "Leaderboard") {
		t.Fatalf("render missing leaderboard")
	}
}
