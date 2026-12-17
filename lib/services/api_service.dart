import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../data/dummy_data.dart';
import '../models/ai_verdict.dart';
import '../models/auth_session.dart';
import '../models/product.dart';

/// Thrown when the live FastAPI server responds with a semantic client/server error
/// (e.g., 401 Invalid credentials) rather than being unreachable.
class ApiException implements Exception {
  final String message;
  final int? statusCode;

  const ApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Wrapper for FastAPI calls with automatic offline dummy fallback so the UI
/// stays fully interactive when the local Python server is not running.
class ApiService {
  ApiService({
    required this.baseUrl,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String baseUrl;
  final http.Client _client;

  static const Duration _requestTimeout = Duration(seconds: 20);

  String? _authToken;
  bool isOfflineMode = false;

  void setAuthToken(String? token) {
    _authToken = token;
  }

  Map<String, String> get _headers => {
        HttpHeaders.contentTypeHeader: 'application/json; charset=UTF-8',
        HttpHeaders.acceptHeader: 'application/json',
        if (_authToken != null && _authToken!.isNotEmpty)
          HttpHeaders.authorizationHeader: 'Bearer $_authToken',
      };

  Uri _endpoint(String path) {
    final normalizedBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    return Uri.parse('$normalizedBase$normalizedPath');
  }

  /// Authenticates against `POST /login`.
  ///
  /// Throws [ApiException] if the server explicitly rejects credentials (401/403/422).
  /// Falls back to an offline demo session if the server cannot be reached.
  Future<AuthSession> login({
    required String email,
    required String password,
  }) async {
    try {
      final response = await _client
          .post(
            _endpoint('/login'),
            headers: _headers,
            body: jsonEncode({
              'email': email.trim(),
              'password': password,
            }),
          )
          .timeout(_requestTimeout);

      if (response.statusCode == 200 || response.statusCode == 201) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final session = AuthSession.fromJson(decoded, fallbackEmail: email);
        _authToken = session.token;
        isOfflineMode = false;
        return session;
      }

      if (response.statusCode == 401 ||
          response.statusCode == 403 ||
          response.statusCode == 422) {
        String detail = 'Invalid email or password.';
        try {
          final body = jsonDecode(response.body);
          if (body is Map<String, dynamic> && body['detail'] != null) {
            detail = body['detail'].toString();
          }
        } catch (_) {
          // Ignore malformed error body and use default message.
        }
        throw ApiException(detail, statusCode: response.statusCode);
      }

      // Any unexpected 5xx falls back to demo mode so presentation/testing isn't blocked.
      isOfflineMode = true;
      return AuthSession.offlineFallback(email: email);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      isOfflineMode = true;
      return AuthSession.offlineFallback(email: email);
    } on SocketException {
      isOfflineMode = true;
      return AuthSession.offlineFallback(email: email);
    } on http.ClientException {
      isOfflineMode = true;
      return AuthSession.offlineFallback(email: email);
    }
  }

  /// Authenticates against `POST /login` as a guest user.
  /// Falls back to an offline guest session if the server cannot be reached.
  Future<AuthSession> loginAsGuest() async {
    try {
      final response = await _client
          .post(
            _endpoint('/login'),
            headers: _headers,
            body: jsonEncode({'guest': true}),
          )
          .timeout(_requestTimeout);

      if (response.statusCode == 200 || response.statusCode == 201) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final session = AuthSession.fromJson(
          decoded,
          fallbackEmail: 'guest@pricepulse.demo',
        );
        _authToken = session.token;
        isOfflineMode = false;
        return session;
      }
    } catch (_) {
      // Fall back to offline guest session when server is unreachable.
    }

    final guestSession = AuthSession.guest();
    _authToken = guestSession.token;
    isOfflineMode = true;
    return guestSession;
  }

  /// Fetches tracked products from `GET /products`, falling back to dummy data if offline.
  Future<({List<TrackedProduct> products, bool fromFallback})> fetchProducts() async {
    try {
      final response = await _client
          .get(_endpoint('/products'), headers: _headers)
          .timeout(_requestTimeout);

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        final List<dynamic> items;
        if (decoded is List<dynamic>) {
          items = decoded;
        } else if (decoded is Map<String, dynamic> &&
            decoded['products'] is List<dynamic>) {
          items = decoded['products'] as List<dynamic>;
        } else {
          items = const [];
        }

        final products = items
            .whereType<Map<String, dynamic>>()
            .map(TrackedProduct.fromJson)
            .toList();

        isOfflineMode = false;
        return (products: products, fromFallback: false);
      }
    } catch (_) {
      // Network/timeout/parse failure triggers offline dummy fallback below.
    }

    isOfflineMode = true;
    return (products: DummyData.initialProducts(), fromFallback: true);
  }

  /// Registers a new product URL + optional target price via `POST /products`.
  /// Throws [ApiException] for server/scraping errors (e.g., CAPTCHA or 404).
  /// Falls back to a local placeholder only when the server itself is unreachable.
  Future<({TrackedProduct product, bool fromFallback})> addProduct({
    required String url,
    double? targetPrice,
    String currency = 'INR',
  }) async {
    try {
      final body = <String, dynamic>{
        'url': url.trim(),
        'currency': currency,
        if (targetPrice != null && targetPrice > 0) 'target_price': targetPrice,
      };

      final response = await _client
          .post(
            _endpoint('/products'),
            headers: _headers,
            body: jsonEncode(body),
          )
          .timeout(_requestTimeout);

      if (response.statusCode == 200 || response.statusCode == 201) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final payload = decoded['product'] is Map<String, dynamic>
            ? decoded['product'] as Map<String, dynamic>
            : decoded;
        isOfflineMode = false;
        return (
          product: TrackedProduct.fromJson(payload),
          fromFallback: false,
        );
      }

      String detail = 'Could not track this product (HTTP ${response.statusCode}).';
      try {
        final errorBody = jsonDecode(response.body);
        if (errorBody is Map<String, dynamic> && errorBody['detail'] != null) {
          detail = errorBody['detail'].toString();
        }
      } catch (_) {
        // Use default detail message when response body is not JSON.
      }
      isOfflineMode = false;
      throw ApiException(detail, statusCode: response.statusCode);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      // Server unreachable / timed out -> offline fallback below.
    } on SocketException {
      // Server unreachable -> offline fallback below.
    } on http.ClientException {
      // Network client error -> offline fallback below.
    }

    isOfflineMode = true;
    return (
      product: DummyData.buildProductFromUrl(
        url: url,
        targetPrice: targetPrice,
        currencyCode: currency,
      ),
      fromFallback: true,
    );
  }

  /// Re-scrapes a tracked product via `POST /products/{id}/refresh`.
  Future<TrackedProduct> refreshProduct(String productId) async {
    final response = await _client
        .post(_endpoint('/products/$productId/refresh'), headers: _headers)
        .timeout(_requestTimeout);

    if (response.statusCode == 200) {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final payload = decoded['product'] is Map<String, dynamic>
          ? decoded['product'] as Map<String, dynamic>
          : decoded;
      isOfflineMode = false;
      return TrackedProduct.fromJson(payload);
    }

    String detail = 'Could not refresh price (HTTP ${response.statusCode}).';
    try {
      final body = jsonDecode(response.body);
      if (body is Map<String, dynamic> && body['detail'] != null) {
        detail = body['detail'].toString();
      }
    } catch (_) {}
    throw ApiException(detail, statusCode: response.statusCode);
  }

  /// Deletes a tracked product via `DELETE /products/{id}`.
  /// Returns `true` if deleted on server, `false` if deleted only locally (offline).
  Future<bool> deleteProduct(String productId) async {
    try {
      final response = await _client
          .delete(_endpoint('/products/$productId'), headers: _headers)
          .timeout(_requestTimeout);

      if (response.statusCode == 200 || response.statusCode == 204) {
        isOfflineMode = false;
        return true;
      }
    } catch (_) {
      // Allow UI removal even if server is offline.
    }

    isOfflineMode = true;
    return false;
  }

  /// Requests a Gemini-powered deal recommendation from `POST /ai-verdict`.
  /// Falls back to a local trend heuristic if the FastAPI server is offline.
  Future<AiVerdict> getAiVerdict(TrackedProduct product) async {
    try {
      final response = await _client
          .post(
            _endpoint('/ai-verdict'),
            headers: _headers,
            body: jsonEncode({
              'product_id': product.id,
              'title': product.title,
              'url': product.url,
              'current_price': product.currentPrice,
              'target_price': product.targetPrice,
              'currency': product.currency,
              'price_history':
                  product.priceHistory.map((p) => p.toJson()).toList(),
            }),
          )
          .timeout(const Duration(seconds: 25));

      if (response.statusCode == 200 || response.statusCode == 201) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        isOfflineMode = false;
        return AiVerdict.fromJson(decoded, isFallback: false);
      }
    } catch (_) {
      // Fall back to offline trend analysis below.
    }

    isOfflineMode = true;
    return DummyData.buildOfflineVerdict(product);
  }
}
