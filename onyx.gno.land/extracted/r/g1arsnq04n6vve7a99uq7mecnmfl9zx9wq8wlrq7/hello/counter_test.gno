package hello // test nằm cùng package với realm

import "testing" // thư viện test chuẩn

func TestIncrement(cur realm, t *testing.T) { // hàm test; cur là realm hiện tại [tự đặt: TestIncrement]
	val := Increment(cross(cur)) // gọi Increment kiểu giao dịch thật [tự đặt: val]
	if val != 1 {                // lần gọi đầu phải ra 1
		t.Fatalf("expected 1, got %d", val) // sai thì báo lỗi và dừng test
	} // hết if
} // hết hàm test
