package hello // khai báo package tên hello [tự đặt]

import "strconv" // thư viện chuẩn đổi số thành chữ

var count int // biến đếm, tự lưu lên chain sau mỗi giao dịch [tự đặt]

func Increment(_ realm) int { // hàm tăng đếm; tham số realm biến nó thành hàm được gọi qua giao dịch [tự đặt]
	count++      // cộng thêm 1
	return count // trả về giá trị mới
} // hết hàm Increment

func Render(path string) string { // gnoweb gọi hàm này để vẽ trang; tên Render do Gno quy định
	return "Count: " + strconv.Itoa(count) // trả về chữ markdown hiển thị số đếm
} // hết hàm Render
