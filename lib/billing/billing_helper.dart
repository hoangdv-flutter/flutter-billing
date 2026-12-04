import 'package:flutter_billing/billing/billing_request.dart';

/// Danh mục gói + cấu hình chạy của `BillingRepository`.
///
/// Mọi tuỳ chọn mới từ 0.3.0 đều có mặc định giữ y hành vi 0.2.x.
class BillingRequestProvider {
  BillingRequestProvider(
    List<BillingRequest> billingRequest, {
    this.loadOnStart = true,
    this.restoreAfterLoad = true,
    this.storeTimeout,
  }) : _requests = List.of(billingRequest);

  List<BillingRequest> _requests;

  /// Hỏi store danh mục gói ngay khi repository được dựng (hành vi 0.2.x).
  ///
  /// Tắt khi product id chỉ biết được sau khi hỏi server — gọi
  /// [replace] rồi `loadProducts(force: true)` vào lúc có danh mục.
  final bool loadOnStart;

  /// Gọi `restorePurchases()` sau mỗi lần `loadProducts` thành công (hành vi
  /// 0.2.x).
  ///
  /// Tắt khi app tự quyết lúc nào khôi phục: mỗi lượt khôi phục đưa mọi giao
  /// dịch đang hiệu lực qua `PurchaseVerifier`, tức là một loạt request lên
  /// server mỗi lần mở paywall.
  final bool restoreAfterLoad;

  /// Chặn trên cho mỗi lần gọi store không cần người dùng thao tác: đọc gói,
  /// khôi phục, `sync`, đọc giao dịch treo và `completePurchase`. `null` = chờ
  /// mãi (hành vi 0.2.x). Không áp cho `buyProduct` — đó là lúc người dùng
  /// đang nhìn sheet thanh toán.
  final Duration? storeTimeout;

  List<BillingRequest> get billingRequest => List.unmodifiable(_requests);

  Set<String> get allProducts => {for (final e in _requests) e.id};

  Map<String, BillingRequest> get productRequestMap => {
        for (final e in _requests) e.id: e,
      };

  /// Thay toàn bộ danh mục — dùng khi product id đến từ server.
  void replace(Iterable<BillingRequest> requests) {
    _requests = List.of(requests);
  }
}
