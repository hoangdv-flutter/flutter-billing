import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:flutter_billing/billing/billing_helper.dart';
import 'package:flutter_billing/billing/product_item.dart';
import 'package:flutter_billing/billing/purchase_response.dart';
import 'package:flutter_billing/billing/purchase_verifier.dart';
import 'package:flutter_billing/billing/signature_checker.dart';
// flutter_core gom mọi thứ vào một thư viện `core.dart` (các file con là
// `part of`), nên import lẻ từng file sẽ không biên dịch được.
import 'package:flutter_core/core.dart';
import 'package:get_it/get_it.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';
import 'package:injectable/injectable.dart';
import 'package:rxdart/rxdart.dart';

/// Store không dùng được (máy tắt mua hàng, chưa đăng nhập store, sandbox lỗi).
class BillingUnavailable implements Exception {
  const BillingUnavailable([this.reason, this.storeDisabled = false]);

  final String? reason;

  /// `true` khi chính máy báo không mua được (`isAvailable() == false`: Screen
  /// Time / MDM, chưa đăng nhập tài khoản store). `false` khi store trả lời
  /// nhưng lỗi — thường là cấu hình gói phía cửa hàng.
  final bool storeDisabled;

  @override
  String toString() => 'BillingUnavailable(${reason ?? 'store not available'})';
}

/// Store từ chối mở luồng thanh toán (`buyNonConsumable` trả `false`).
///
/// Chỉ Google Play làm vậy — `launchBillingFlow` trả mã khác `OK` (đã sở hữu
/// gói, cấu hình sai...) và **không** phát gì lên `purchaseStream`. Bản 0.2.x
/// nuốt giá trị này, nên bên gọi chờ một kết quả không bao giờ tới.
class PurchaseNotLaunched implements Exception {
  const PurchaseNotLaunched(this.productId);

  final String productId;

  @override
  String toString() => 'PurchaseNotLaunched($productId)';
}

abstract class BillingRepository extends Executable {
  ValueStream<List<ProductItem>> get productsStream;

  Stream<PurchaseResponse> get purchaseResponseStream;

  void queryAllProducts();

  /// Bản **chờ được** của [queryAllProducts] — trả về danh sách sau khi hỏi
  /// store xong, ném [BillingUnavailable] nếu store không dùng được.
  ///
  /// Có mặt từ 0.1.0: [queryAllProducts] chạy qua `executeSingleTask`, mà hàm đó
  /// **nuốt mọi exception**, nên bên gọi không có cách nào phân biệt "store trả
  /// về 0 gói" với "gọi store thất bại". Màn paywall cần phân biệt để chọn giữa
  /// trạng thái rỗng và trạng thái lỗi-có-nút-thử-lại.
  Future<List<ProductItem>> loadProducts({bool force = false});

  /// Mở luồng thanh toán. `Future` hoàn tất khi store **nhận** yêu cầu, KHÔNG
  /// phải khi mua xong — kết quả về qua [purchaseResponseStream]. Ném
  /// [PurchaseNotLaunched] khi store từ chối mở luồng.
  ///
  /// [appAccountToken] (từ 0.2.1): mã **tài khoản của app** đang mua, phải là
  /// UUID. StoreKit 2 ghi nó vào giao dịch đã ký (`appAccountToken` trong JWS),
  /// Play Billing ghi vào `obfuscatedAccountId`, nên server biết chắc ai trả
  /// tiền kể cả khi về sau tài khoản khác khôi phục giao dịch đó.
  ///
  /// Ưu đãi App Store có chữ ký đi theo [ProductItem.promotionalOffer].
  Future<void> buyProduct(ProductItem productItem, {String? appAccountToken});

  /// Khôi phục giao dịch cũ (bắt buộc phải có nút này theo luật App Store).
  Future<void> restorePurchases();

  /// iOS: `AppStore.sync()` — ép App Store đồng bộ giao dịch của Apple ID về
  /// máy. **Hiện hộp thoại đăng nhập Apple ID**, nên chỉ gọi khi người dùng tự
  /// bấm "Khôi phục", ngay trước [restorePurchases]. Nền tảng khác: không làm gì.
  Future<void> syncWithStore();

  /// Đưa giao dịch đang nằm ở store qua **đúng đường xử lý** của
  /// `purchaseStream` (verify → phát kết quả → đóng), rồi chờ tới khi xong.
  ///
  /// - iOS StoreKit 2: đọc `Transaction.unfinished` (phát với trạng thái
  ///   `purchased`) và, nếu [includeEntitlements], `Transaction.currentEntitlements`
  ///   (phát `restored`). Không hỏi Apple ID, không cần mở lại app.
  /// - Mọi nền tảng: chờ các giao dịch đã nhận từ `purchaseStream` xử lý xong.
  ///
  /// [where] lọc giao dịch nào được xử lý. Trả về **mọi** giao dịch đọc được,
  /// kể cả cái bị lọc, để app log/đối soát. Nền tảng khác iOS trả `[]`.
  ///
  /// Dùng khi verifier từng trả `unavailable` (giao dịch còn treo) và app muốn
  /// thử lại ngay — lúc đăng nhập xong, lúc mở lại app từ nền — thay vì chờ
  /// StoreKit phát lại ở lần khởi động sau.
  Future<List<PurchaseDetails>> recoverTransactions({
    bool includeEntitlements = true,
    bool Function(PurchaseDetails purchase)? where,
  });
}

@Singleton(as: BillingRepository)
// ignore: camel_case_types
class BillingRepository_Impl extends BillingRepository {
  BillingRepository_Impl(this.premiumHolder, this.billingRequestProvider) {
    _listenPurchaseUpdate();
    if (billingRequestProvider.loadOnStart) queryAllProducts();
  }

  final BillingRequestProvider billingRequestProvider;

  final PremiumHolder premiumHolder;

  /// Verifier gắn thẳng, ưu tiên hơn bản đăng ký trong GetIt. Dùng khi verifier
  /// phụ thuộc ngược vào repository (không dựng qua DI được) và trong test.
  PurchaseVerifier? verifier;

  late final StreamController<PurchaseResponse> _purchaseResponseSC =
      StreamController.broadcast();

  @override
  Stream<PurchaseResponse> get purchaseResponseStream =>
      _purchaseResponseSC.stream;

  late final _productsItem = <ProductItem>[];

  @override
  ValueStream<List<ProductItem>> get productsStream => _productItemsBS.stream;

  late final BehaviorSubject<List<ProductItem>> _productItemsBS =
      BehaviorSubject();

  StreamSubscription? _purchaseStreamSubscription;

  /// Chỉ xoá quyền Premium khi danh sách rỗng đến **sau một lượt khôi phục**.
  ///
  /// `purchaseStream` phát `[]` để báo "khôi phục xong, không có giao dịch nào".
  /// Bản 0.0.1 coi mọi lượt `[]` là mất quyền — nghĩa là một lượt phát rỗng lạc
  /// nhịp cũng đủ thổi bay Premium của người đã trả tiền.
  bool _restoreInFlight = false;

  /// Mọi giao dịch — từ `purchaseStream` lẫn [recoverTransactions] — xử lý
  /// **lần lượt** qua đây.
  ///
  /// Bản 0.2.x xử lý tuần tự trong một lượt phát, nhưng hai lượt phát chạy
  /// chồng lên nhau (callback `async` của `listen` không chờ nhau): verifier
  /// thấy hai giao dịch cùng lúc, còn bên đọc kết quả không biết lỗi vừa nhận
  /// là của giao dịch nào.
  Future<void> _queue = Future.value();

  @override
  @disposeMethod
  Future<void> dispose() async {
    _purchaseStreamSubscription?.cancel();
    _productItemsBS.close();
    _purchaseResponseSC.close();
  }

  void updateProductItem(List<ProductItem> productItems) {
    _productsItem
      ..clear()
      ..addAll(productItems);
    _productItemsBS.addSafety(productItems);
  }

  Future<T> _store<T>(Future<T> call) {
    final timeout = billingRequestProvider.storeTimeout;
    return timeout == null ? call : call.timeout(timeout);
  }

  /// Chữ ký chỉ kiểm tra khi app **có đăng ký** [SignatureChecker].
  ///
  /// Bản 0.0.1 gọi thẳng `appInject<SignatureChecker>()`: app nào quên đăng ký
  /// là `GetIt` ném ngay trong listener của `purchaseStream` — lỗi rơi vào chỗ
  /// không ai bắt, và người dùng thấy màn thanh toán treo im.
  bool _validSignature() {
    final checker = GetIt.I.isRegistered<SignatureChecker>()
        ? GetIt.I<SignatureChecker>()
        : null;
    return checker?.validSignature() ?? true;
  }

  void _listenPurchaseUpdate() {
    _purchaseStreamSubscription = InAppPurchase.instance.purchaseStream.listen(
      (purchaseDetails) {
        if (purchaseDetails.isEmpty) {
          if (_restoreInFlight) {
            _restoreInFlight = false;
            _activePremium(null);
          }
          return;
        }
        _restoreInFlight = false;
        unawaited(_enqueue(purchaseDetails));
      },
      // Không có nhánh này thì lỗi của stream rơi vào zone gốc, còn UI đang
      // chờ kết quả thì chờ mãi.
      onError: (Object error) {
        debugPrint('[flutter_billing] purchaseStream lỗi: $error');
        _emit(
          PurchaseResponse.error(
            '',
            errorCode: BillingErrorCode.streamError,
            errorMessage: '$error',
            cause: error,
          ),
        );
      },
    );
  }

  Future<void> _enqueue(List<PurchaseDetails> purchases) {
    return _queue = _queue.then((_) async {
      for (final purchase in purchases) {
        try {
          await _handleOne(purchase);
        } catch (error) {
          debugPrint(
            '[flutter_billing] xử lý ${purchase.productID} lỗi: $error',
          );
          _emit(
            PurchaseResponse.error(
              purchase.productID,
              details: purchase,
              errorCode: BillingErrorCode.handleFailed,
              errorMessage: '$error',
              cause: error,
            ),
          );
        }
      }
    });
  }

  Future<void> _handleOne(PurchaseDetails purchase) async {
    switch (purchase.status) {
      // Chờ duyệt (Ask to Buy của trẻ em, thẻ cần xác thực thêm). KHÔNG phải
      // lỗi — bản 0.0.1 báo `error` nên UI đóng màn và người dùng tưởng hỏng,
      // rồi vài phút sau giao dịch về thì không còn chỗ nào hiện ra.
      //
      // Đang chờ thì `pendingCompletePurchase` là `false`; không đóng gì cả.
      case PurchaseStatus.pending:
        _emit(PurchaseResponse.pending(purchase.productID, details: purchase));
        return;

      // Người dùng bấm huỷ. Bản 0.0.1 không có nhánh này nên rơi tọt xuống đáy
      // vòng lặp: UI kẹt ở spinner vĩnh viễn.
      case PurchaseStatus.canceled:
        _emit(PurchaseResponse.cancelled(purchase.productID, details: purchase));
      case PurchaseStatus.error:
        _emit(
          PurchaseResponse.error(
            purchase.productID,
            details: purchase,
            errorCode: purchase.error?.code,
            errorMessage: purchase.error?.message,
          ),
        );
      case PurchaseStatus.purchased:
      case PurchaseStatus.restored:
        if (!_validSignature()) {
          _emit(
            PurchaseResponse.error(
              purchase.productID,
              details: purchase,
              errorCode: BillingErrorCode.invalidSignature,
            ),
          );
          break;
        }
        switch (await _verifyWithServer(purchase)) {
          case VerifyResult.granted:
            _emit(
              PurchaseResponse.purchased(purchase.productID, details: purchase),
            );
            _activePremium(purchase);
          case VerifyResult.rejected:
            // Server nói KHÔNG và sẽ mãi nói không ⇒ đóng giao dịch (rơi xuống
            // dưới). Giữ lại chỉ để store phát lại một giao dịch vô dụng mỗi lần
            // mở app.
            _emit(
              PurchaseResponse.error(
                purchase.productID,
                details: purchase,
                errorCode: BillingErrorCode.serverRejected,
              ),
            );
          case VerifyResult.unavailable:
            // **Chưa biết** ⇒ KHÔNG đóng: store giữ giao dịch lại và phát lại ở
            // lần mở app sau, lúc đó verify lại. Đóng bây giờ là vứt mất cơ hội
            // đó và người vừa trả tiền phải tự bấm "Khôi phục".
            _emit(
              PurchaseResponse.error(
                purchase.productID,
                details: purchase,
                errorCode: BillingErrorCode.verifyUnavailable,
              ),
            );
            return;
        }
    }

    // Giao dịch chưa "finish" thì StoreKit phát lại nó mỗi lần mở app, và Apple
    // từ chối bản build để nguyên như vậy — nên vẫn phải đóng cả với trường hợp
    // lỗi/huỷ/bị server từ chối.
    await _complete(purchase);
  }

  /// Đóng giao dịch. Lỗi/treo không được chặn hàng đợi: báo
  /// [BillingErrorCode.completeFailed] rồi đi tiếp — giao dịch chưa đóng sẽ
  /// được store phát lại và đóng ở lượt sau.
  Future<void> _complete(PurchaseDetails purchase) async {
    if (!purchase.pendingCompletePurchase) return;
    try {
      await _store(InAppPurchase.instance.completePurchase(purchase));
    } catch (error) {
      debugPrint(
        '[flutter_billing] completePurchase ${purchase.productID} lỗi: $error',
      );
      _emit(
        PurchaseResponse.error(
          purchase.productID,
          details: purchase,
          errorCode: BillingErrorCode.completeFailed,
          errorMessage: '$error',
          cause: error,
        ),
      );
    }
  }

  void _emit(PurchaseResponse response) =>
      _purchaseResponseSC.addSafety(response);

  /// Hỏi server của app xem giao dịch này có thật không.
  ///
  /// Không có [PurchaseVerifier] (gắn thẳng hoặc đăng ký GetIt) ⇒ tin store
  /// luôn (app không có server). Verifier ném thì coi như **chưa biết**: nó vi
  /// phạm hợp đồng của mình, và đoán "hợp lệ" ở đây là phát Premium theo lời
  /// của thiết bị.
  Future<VerifyResult> _verifyWithServer(PurchaseDetails purchase) async {
    final verifier = this.verifier ??
        (GetIt.I.isRegistered<PurchaseVerifier>()
            ? GetIt.I<PurchaseVerifier>()
            : null);
    if (verifier == null) return VerifyResult.granted;
    try {
      return await verifier.verify(purchase);
    } catch (_) {
      return VerifyResult.unavailable;
    }
  }

  @override
  void queryAllProducts() {
    // `executeSingleTask` NUỐT mọi exception (xem doc của loadProducts). Bắt lại
    // ở đây chỉ để log — không có dòng này thì lỗi hỏi store lúc khởi động biến
    // mất không dấu vết.
    executeSingleTask(() async {
      try {
        return await loadProducts();
      } catch (e) {
        debugPrint('[flutter_billing] queryAllProducts thất bại: $e');
        rethrow;
      }
    });
  }

  @override
  Future<List<ProductItem>> loadProducts({bool force = false}) async {
    if (!force && _productsItem.isNotEmpty) return List.of(_productsItem);

    if (!await _store(InAppPurchase.instance.isAvailable())) {
      updateProductItem([]);
      // Máy tắt mua hàng (Screen Time / MDM), hoặc chưa đăng nhập tài khoản
      // store. Phải log: không có nó thì cả luồng im lặng tuyệt đối và không ai
      // biết phân biệt với "chưa ai mở màn paywall".
      debugPrint('[flutter_billing] InAppPurchase.isAvailable() = false');
      throw const BillingUnavailable(
        'in-app purchase disabled on this device',
        true,
      );
    }

    final requested = billingRequestProvider.allProducts;
    final response = await _store(
      InAppPurchase.instance.queryProductDetails(requested),
    );
    if (response.error != null) {
      updateProductItem([]);
      // In cả danh sách id đã hỏi: câu hỏi đầu tiên khi store trả rỗng luôn là
      // "nó hỏi id nào", và không có dòng này thì phải đi đọc code mới biết.
      //
      // `storekit_no_response` của in_app_purchase_storekit KHÔNG phải lỗi mạng:
      // plugin ném nó khi `Product.products(for:)` trả về danh sách RỖNG, tức là
      // App Store không khớp id nào. Gần như luôn là cấu hình phía cửa hàng —
      // hợp đồng Paid Applications chưa ký, gói còn "Missing Metadata", hoặc id
      // gõ khác.
      debugPrint(
        '[flutter_billing] queryProductDetails lỗi: '
        '${response.error!.code} ${response.error!.message} '
        '(${response.error!.details}) — đã hỏi: ${requested.join(", ")}',
      );
      throw BillingUnavailable(response.error!.message);
    }

    // Chỉ **một** id chưa duyệt xong ở App Store Connect là bản 0.0.1 ném đi
    // sạch catalog và màn paywall trắng trơn. Giữ những gói store trả về được;
    // `notFoundIDs` là chuyện cấu hình, không phải lỗi phiên mua.
    //
    // Nhưng PHẢI log: id không khớp là lỗi cấu hình im lặng nhất của cả luồng
    // này — thẻ gói biến mất khỏi màn và không có gì trên UI nói vì sao.
    if (response.notFoundIDs.isNotEmpty) {
      debugPrint(
        '[flutter_billing] store KHÔNG có ${response.notFoundIDs.length} id: '
        '${response.notFoundIDs.join(", ")} — kiểm tra product id ở App Store '
        'Connect / Play Console, trạng thái duyệt, và hợp đồng Paid Apps.',
      );
    }
    final items = _mapProductDetail(response.productDetails);
    debugPrint(
      '[flutter_billing] store trả ${items.length}/${requested.length} gói: '
      '${items.map((e) => "${e.productDetail.id}=${e.productDetail.price}").join(" | ")}',
    );
    updateProductItem(items);

    // Đọc lại quyền từ giao dịch cũ. Không `await` để trả gói về cho UI ngay —
    // kết quả khôi phục đi đường `purchaseStream`.
    if (billingRequestProvider.restoreAfterLoad) {
      unawaited(
        restorePurchases().catchError(
          (Object e) => debugPrint(
              '[flutter_billing] khôi phục sau loadProducts lỗi: $e'),
        ),
      );
    }
    return items;
  }

  List<ProductItem> _mapProductDetail(List<ProductDetails> productDetails) {
    final requests = billingRequestProvider.productRequestMap;
    final productItems = <ProductItem>[];
    for (final product in productDetails) {
      final billingRequest = requests[product.id];
      if (billingRequest == null) continue;
      productItems.add(
        ProductItem(label: billingRequest.label, productDetail: product)
          ..saleOff = billingRequest.saleOff,
      );
    }
    productItems.sort(
      (a, b) => a.productDetail.rawPrice.compareTo(b.productDetail.rawPrice),
    );
    return productItems;
  }

  @override
  Future<void> buyProduct(
    ProductItem productItem, {
    String? appAccountToken,
  }) async {
    final offer = productItem.promotionalOffer;
    // `applicationUserName`: StoreKit 2 chuyển thành
    // `Product.PurchaseOption.appAccountToken`, Play Billing thành
    // `obfuscatedAccountId`. Offer của Play lấy từ `offerToken` của chính
    // `GooglePlayProductDetails`.
    final purchaseParams = offer == null
        ? PurchaseParam(
            productDetails: productItem.productDetail,
            applicationUserName: appAccountToken,
          )
        : Sk2PurchaseParam(
            productDetails: productItem.productDetail,
            applicationUserName: appAccountToken,
            promotionalOffer: offer,
          );
    final launched = await InAppPurchase.instance.buyNonConsumable(
      purchaseParam: purchaseParams,
    );
    if (!launched) throw PurchaseNotLaunched(productItem.productDetail.id);
  }

  @override
  Future<void> restorePurchases() async {
    _restoreInFlight = true;
    try {
      await _store(InAppPurchase.instance.restorePurchases());
    } catch (_) {
      _restoreInFlight = false;
      rethrow;
    }
  }

  @override
  Future<void> syncWithStore() async {
    final addition = InAppPurchasePlatformAddition.instance;
    if (addition is! InAppPurchaseStoreKitPlatformAddition) return;
    await _store(addition.sync());
  }

  @override
  Future<List<PurchaseDetails>> recoverTransactions({
    bool includeEntitlements = true,
    bool Function(PurchaseDetails purchase)? where,
  }) async {
    if (InAppPurchasePlatform.instance is! InAppPurchaseStoreKitPlatform ||
        !InAppPurchaseStoreKitPlatform.isStoreKit2Enabled) {
      await _enqueue(const []);
      return const [];
    }
    final unfinished = await _store(SK2Transaction.unfinishedTransactions());
    final active = await _store(SK2Transaction.currentEntitlements());
    final unfinishedIds = {for (final t in unfinished) t.id};
    final transactions = {
      for (final t in active) t.id: t,
      for (final t in unfinished) t.id: t,
    };
    final found = [
      for (final t in transactions.values)
        _sk2Details(
          t,
          unfinishedIds.contains(t.id)
              ? PurchaseStatus.purchased
              : PurchaseStatus.restored,
        ),
    ];
    await _enqueue([
      for (final p in found)
        if ((includeEntitlements || p.status == PurchaseStatus.purchased) &&
            (where?.call(p) ?? true))
          p,
    ]);
    return found;
  }

  /// Dựng giống hệt thứ `purchaseStream` của StoreKit 2 phát ra, để verifier
  /// và [_complete] không phân biệt được giao dịch đến từ đường nào.
  static SK2PurchaseDetails _sk2Details(
    SK2Transaction transaction,
    PurchaseStatus status,
  ) =>
      SK2PurchaseDetails(
        productID: transaction.productId,
        purchaseID: transaction.id,
        verificationData: PurchaseVerificationData(
          localVerificationData: transaction.jsonRepresentation ?? '',
          // JWS của giao dịch — thứ server cần.
          serverVerificationData: transaction.receiptData ?? '',
          source: 'app_store',
        ),
        transactionDate: transaction.purchaseDate,
        status: status,
        appAccountToken: transaction.appAccountToken,
        expirationDate: transaction.expirationDate,
        sk2Transaction: transaction,
      );

  /// Chỉ Android mới cần: gói mua-một-lần đăng ký kiểu `consumable` phải được
  /// "tiêu thụ" thì Play mới cho mua lại. Giữ lại cho app nào dùng tới.
  Future<void> consumePurchase(PurchaseDetails purchaseDetails) async {
    if (!Platform.isAndroid) return;
    final androidAddition = InAppPurchase.instance
        .getPlatformAddition<InAppPurchaseAndroidPlatformAddition>();
    await androidAddition.consumePurchase(purchaseDetails);
  }

  void _activePremium(PurchaseDetails? purchase) {
    if (purchase == null) {
      premiumHolder.isLifetime = false;
      premiumHolder.premiumDay = 0;
      return;
    }
    final startDay = int.tryParse(purchase.transactionDate ?? '') ??
        DateTime.now().millisecondsSinceEpoch;
    final billingRequest =
        billingRequestProvider.productRequestMap[purchase.productID];
    if (billingRequest == null) return;
    if (billingRequest.premiumDay > -1) {
      premiumHolder.premiumDay =
          startDay + 86400000 * billingRequest.premiumDay;
    } else {
      premiumHolder.isLifetime = true;
    }
  }
}
