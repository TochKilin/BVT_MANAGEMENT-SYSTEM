import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

class BakongService {
  static const _baseUrl = 'https://api-bakong.nbc.gov.kh';

  static String get accountId =>
      Platform.environment['BAKONG_ACCOUNT_ID']?.trim().isNotEmpty == true
      ? Platform.environment['BAKONG_ACCOUNT_ID']!.trim()
      : 'toch_kilin@bkrt';
  static String get merchantName =>
      Platform.environment['BAKONG_MERCHANT_NAME']?.trim().isNotEmpty == true
      ? Platform.environment['BAKONG_MERCHANT_NAME']!.trim()
      : 'KILIN TOCH';
  static String get merchantCity =>
      Platform.environment['BAKONG_CITY']?.trim().isNotEmpty == true
      ? Platform.environment['BAKONG_CITY']!.trim()
      : 'Phnom Penh';

  static Future<bool> isPaid(String md5, double expectedAmount) async {
    final token = Platform.environment['BAKONG_TOKEN']?.trim() ?? '';
    if (token.isEmpty) {
      throw StateError(
        'Bakong is not configured. Set BAKONG_TOKEN on the API server.',
      );
    }
    if (accountId.isEmpty) {
      throw StateError(
        'Bakong is not configured. Set BAKONG_ACCOUNT_ID on the API server.',
      );
    }

    final response = await http
        .post(
          Uri.parse('$_baseUrl/v1/check_transaction_by_md5'),
          headers: {
            'authorization': 'Bearer $token',
            'content-type': 'application/json',
          },
          body: jsonEncode({'md5': md5}),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('Bakong API returned ${response.statusCode}');
    }

    final result = jsonDecode(response.body) as Map<String, dynamic>;
    if (result['responseCode'] != 0 || result['data'] is! Map) return false;
    final transaction = Map<String, dynamic>.from(result['data'] as Map);
    final receivedAmount = double.tryParse(transaction['amount'].toString());
    final currency = transaction['currency']?.toString().toUpperCase();
    final receiver = transaction['toAccountId']?.toString().toLowerCase();
    return receiver == accountId.toLowerCase() &&
        currency == 'USD' &&
        receivedAmount != null &&
        (receivedAmount - expectedAmount).abs() < 0.005;
  }
}
