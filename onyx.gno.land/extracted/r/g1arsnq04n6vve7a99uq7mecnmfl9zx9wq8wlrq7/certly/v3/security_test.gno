package certly // test các điểm sửa ở CP6

import ( // thư viện dùng trong test
	"testing" // thư viện test chuẩn

	"gno.land/p/nt/uassert/v0" // hàm kiểm tra tiện lợi
) // hết import

var carol = address("g1arsnq04n6vve7a99uq7mecnmfl9zx9wq8wlrq7") // người cấp thứ hai, dùng để thử spam [tự đặt]

func TestHasCertIndexAndSpam(cur realm, t *testing.T) { // điểm 1: chỉ mục tra 1 lần, spam không ảnh hưởng [tự đặt]
	testing.SetRealm(testing.NewUserRealm(carol))                                     // carol là người cấp lạ
	RegisterIssuer(cross(cur), "Spammer", "https://spam.example")                     // đăng ký
	IssueBatch(cross(cur), "Junk", "j-1|"+bob.String()+"||X;j-2|"+bob.String()+"||Y") // nhét chứng chỉ rác vào ví bob
	testing.SetRealm(testing.NewUserRealm(alice))                                     // alice là người cấp thật
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")              // đăng ký
	a := Issue(cross(cur), "t-15", "Bob", bob.String(), "Gno 401", "")                // chứng chỉ thứ nhất [tự đặt]
	b := Issue(cross(cur), "t-16", "Bob", bob.String(), "Gno 401", "")                // chứng chỉ thứ hai cùng khóa [tự đặt]
	uassert.True(t, HasCert(bob, alice, "Gno 401"))                                   // có chứng chỉ thật
	uassert.False(t, HasCert(bob, alice, "Junk"))                                     // rác của người khác không tính cho alice
	Revoke(cross(cur), a, "duplicate")                                                // thu hồi 1 cái
	uassert.True(t, HasCert(bob, alice, "Gno 401"))                                   // vẫn còn 1 cái hợp lệ
	Revoke(cross(cur), b, "duplicate")                                                // thu hồi nốt
	uassert.False(t, HasCert(bob, alice, "Gno 401"))                                  // hết hợp lệ
} // hết test

func TestRenameKeepsOldCertName(cur realm, t *testing.T) { // điểm 2: đổi tên không sửa chứng chỉ cũ [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                   // alice gọi
	RegisterIssuer(cross(cur), "ABC Center", "https://abc.example") // tên ban đầu
	id := Issue(cross(cur), "t-17", "Lan", "", "IELTS", "")         // cấp dưới tên cũ [tự đặt]
	RegisterIssuer(cross(cur), "Other Name", "https://abc.example") // đổi tên
	uassert.Equal(t, "ABC Center", mustCert(id).IssuerName)         // chứng chỉ giữ tên lúc cấp
	uassert.Equal(t, "Other Name", mustIssuer(alice).Name)          // trang người cấp hiện tên mới
	uassert.True(t, mustIssuer(alice).Count > 0)                    // đổi tên không làm mất số đã cấp
} // hết test

func TestHiddenCharsStripped(cur realm, t *testing.T) { // điểm 3: bỏ ký tự ẩn [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                    // alice gọi
	RegisterIssuer(cross(cur), "AB‮C​", "https://abc.example")       // tên có ký tự đảo chiều và vô hình
	uassert.Equal(t, "ABC", mustIssuer(alice).Name)                  // đã bị lọc sạch
	id := Issue(cross(cur), "t-18", "L​an", bob.String(), "T‮1", "") // người nhận và tên khóa có ký tự ẩn [tự đặt]
	uassert.Equal(t, "Lan", mustCert(id).RecipientName)              // tên người nhận sạch
	uassert.True(t, HasCert(bob, alice, "T‮1"))                      // tra bằng tên có ký tự ẩn vẫn khớp
} // hết test

func TestBatchErrorNamesEntry(cur realm, t *testing.T) { // điểm 4: lỗi nói rõ người thứ mấy [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                                                                                                          // alice gọi
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                                                                                   // đăng ký
	before := lastID                                                                                                                                       // mã số trước khi thử [tự đặt]
	uassert.AbortsWithMessage(t, cur, "entry 2: invalid recipient address", func() { IssueBatch(cross(cur), "W", "e-1|||Lan;e-2|g1bad||Minh;e-3|||Hoa") }) // người thứ 2 sai ví
	uassert.AbortsWithMessage(t, cur, "entry 3: recipient name is required", func() { IssueBatch(cross(cur), "W", "e-1|||Lan;e-2|||Minh;e-3||| ") })       // người thứ 3 thiếu tên
	uassert.Equal(t, before, lastID)                                                                                                                       // không cấp ai khi có lỗi
} // hết test
