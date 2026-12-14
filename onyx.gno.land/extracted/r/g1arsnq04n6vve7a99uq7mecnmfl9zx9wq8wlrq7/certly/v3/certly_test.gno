package certly // test nằm cùng package với realm

import ( // thư viện dùng trong test
	"strings" // xử lý chuỗi
	"testing" // thư viện test chuẩn

	"gno.land/p/nt/uassert/v0" // hàm kiểm tra tiện lợi, có kiểm tra giao dịch bị từ chối
) // hết import

var ( // các ví giả dùng trong test
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5") // người cấp [tự đặt]
	bob   = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5") // người nhận, cũng là người lạ [tự đặt]
	hash  = strings.Repeat("ab", 32)                            // mã băm hợp lệ 64 ký tự [tự đặt]
) // hết var

func TestIssueAndVerify(cur realm, t *testing.T) { // đường đúng: đăng ký, cấp, tra [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                        // alice gọi
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example") // đăng ký người cấp
	id := Issue(cross(cur), "t-1", "Bob", bob.String(), "Gno 101", hash) // cấp cho bob [tự đặt]
	uassert.True(t, IsValid(id))                                         // chứng chỉ còn hiệu lực
	uassert.True(t, VerifyFile(id, strings.ToUpper(hash)))               // mã băm khớp, không phân biệt hoa thường
	uassert.False(t, VerifyFile(id, strings.Repeat("cd", 32)))           // mã băm khác thì không khớp
	uassert.True(t, HasCert(bob, alice, "Gno 101"))                      // realm khác hỏi được
	uassert.False(t, HasCert(bob, alice, "Gno 102"))                     // sai tên khóa thì không có
	uassert.False(t, HasCert(bob, bob, "Gno 101"))                       // sai người cấp thì không có
	uassert.False(t, IsValid(9999))                                      // mã số không tồn tại
} // hết test

func TestRegisterTwiceKeepsHeight(cur realm, t *testing.T) { // gọi lặp: đăng ký lại chỉ sửa thông tin [tự đặt]
	testing.SetRealm(testing.NewUserRealm(alice))                          // alice gọi
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")   // lần 1
	first := issuers.Get(alice.String()).(*Issuer).Height                  // block lần 1 [tự đặt]
	testing.SkipHeights(5)                                                 // cho chain chạy thêm 5 block
	RegisterIssuer(cross(cur), "Alice Academy 2", "https://alice.example") // lần 2 đổi tên
	got := issuers.Get(alice.String()).(*Issuer)                           // đọc lại [tự đặt]
	uassert.Equal(t, "Alice Academy 2", got.Name)                          // tên đã đổi
	uassert.Equal(t, first, got.Height)                                    // block đăng ký giữ nguyên
} // hết test

func TestNotIssuer(cur realm, t *testing.T) { // sai quyền: chưa đăng ký mà cấp
	testing.SetRealm(testing.NewUserRealm(bob))                                                                                   // bob chưa đăng ký
	uassert.AbortsWithMessage(t, cur, "caller is not a registered issuer", func() { Issue(cross(cur), "t-2", "X", "", "T", "") }) // cấp 1 bị từ chối
	uassert.AbortsWithMessage(t, cur, "caller is not a registered issuer", func() { IssueBatch(cross(cur), "T", "x|||X") })       // cấp hàng loạt bị từ chối
} // hết test

func TestRevoke(cur realm, t *testing.T) { // thu hồi: đúng quyền, sai quyền, gọi lặp
	testing.SetRealm(testing.NewUserRealm(alice))                                                              // alice gọi
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                                       // đăng ký
	id := Issue(cross(cur), "t-3", "Bob", bob.String(), "Gno 201", "")                                         // cấp chứng chỉ [tự đặt]
	testing.SetRealm(testing.NewUserRealm(bob))                                                                // bob thử thu hồi
	uassert.AbortsWithMessage(t, cur, "only the issuer can revoke", func() { Revoke(cross(cur), id, "nope") }) // sai quyền
	testing.SetRealm(testing.NewUserRealm(alice))                                                              // alice thu hồi
	uassert.AbortsWithMessage(t, cur, "reason is required", func() { Revoke(cross(cur), id, " ") })            // thiếu lý do
	Revoke(cross(cur), id, "issued by mistake")                                                                // thu hồi thành công
	uassert.False(t, IsValid(id))                                                                              // hết hiệu lực
	uassert.False(t, HasCert(bob, alice, "Gno 201"))                                                           // realm khác thấy đã hết
	uassert.AbortsWithMessage(t, cur, "already revoked", func() { Revoke(cross(cur), id, "again") })           // sai thời điểm: thu hồi lần 2
	uassert.AbortsWithMessage(t, cur, "certificate not found", func() { Revoke(cross(cur), 9999, "x") })       // mã số không tồn tại
} // hết test

func TestBadInput(cur realm, t *testing.T) { // sai input
	testing.SetRealm(testing.NewUserRealm(alice))                                                                                         // alice gọi
	uassert.AbortsWithMessage(t, cur, "website must start with https://", func() { RegisterIssuer(cross(cur), "A", "http://a.example") }) // website không https
	uassert.AbortsWithMessage(t, cur, "name is required", func() { RegisterIssuer(cross(cur), "", "https://a.example") })                 // thiếu tên
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                                                                  // đăng ký hợp lệ
	long := strings.Repeat("x", 101)                                                                                                      // chuỗi quá dài [tự đặt]
	uassert.AbortsWithMessage(t, cur, "title is too long", func() { Issue(cross(cur), "t-4", "Bob", "", long, "") })                      // tên khóa quá dài
	uassert.AbortsWithMessage(t, cur, "recipient name is required", func() { Issue(cross(cur), "t-5", "", "", "T", "") })                 // thiếu tên người nhận
	uassert.AbortsWithMessage(t, cur, "recipient name must be one line", func() { Issue(cross(cur), "t-6", "a\nb", "", "T", "") })        // có xuống dòng
	uassert.AbortsWithMessage(t, cur, "invalid recipient address", func() { Issue(cross(cur), "t-7", "Bob", "g1notvalid", "T", "") })     // địa chỉ sai
	uassert.AbortsWithMessage(t, cur, "file hash must be 64 hex characters", func() { Issue(cross(cur), "t-8", "Bob", "", "T", "zz") })   // mã băm sai
} // hết test

func TestIssueBatch(cur realm, t *testing.T) { // cấp hàng loạt: đúng, rỗng, quá nhiều
	testing.SetRealm(testing.NewUserRealm(alice))                                                                           // alice gọi
	RegisterIssuer(cross(cur), "Alice Academy", "https://alice.example")                                                    // đăng ký
	out := IssueBatch(cross(cur), "Workshop", "b-1|"+bob.String()+"|"+hash+"|Bob; b-2 ||| Smith, Carol ")                   // cấp cho 2 người [tự đặt]
	ids := strings.Split(out, ",")                                                                                          // tách mã số [tự đặt]
	uassert.Equal(t, 2, len(ids))                                                                                           // đúng 2 chứng chỉ
	uassert.True(t, HasCert(bob, alice, "Workshop"))                                                                        // bob có chứng chỉ
	c := certs.Get(certKey(lastID)).(*Cert)                                                                                 // chứng chỉ thứ 2 [tự đặt]
	uassert.Equal(t, "Smith, Carol", c.RecipientName)                                                                       // tên đã bỏ khoảng trắng
	uassert.AbortsWithMessage(t, cur, "recipients must have 1 to 50 entries", func() { IssueBatch(cross(cur), "W", "") })   // rỗng
	many := strings.Repeat("x|||X;", 50) + "x|||X"                                                                          // 51 người [tự đặt]
	uassert.AbortsWithMessage(t, cur, "recipients must have 1 to 50 entries", func() { IssueBatch(cross(cur), "W", many) }) // quá nhiều
} // hết test
