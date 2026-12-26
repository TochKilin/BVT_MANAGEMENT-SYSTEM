import 'dart:convert';

import 'package:mongo_dart/mongo_dart.dart';
import 'package:shelf/shelf.dart';

import '../config/database.dart';
import '../service/bakong_service.dart';
import '../utils/json_utils.dart';

class SalesController {
  static const _headers = {'content-type': 'application/json'};

  Response bakongConfig(Request request) {
    if (BakongService.accountId.isEmpty) {
      return Response(
        503,
        body: jsonEncode({'error': 'Bakong account is not configured'}),
        headers: _headers,
      );
    }
    return Response.ok(
      jsonEncode({
        'account_id': BakongService.accountId,
        'merchant_name': BakongService.merchantName,
        'merchant_city': BakongService.merchantCity,
      }),
      headers: _headers,
    );
  }

  Future<Response> checkBakongPayment(Request request) async {
    try {
      final body =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final md5 = body['md5']?.toString() ?? '';
      final amount = body['amount'];
      if (md5.isEmpty || amount is! num || amount <= 0) {
        return _bad('A valid payment hash and amount are required');
      }
      final paid = await BakongService.isPaid(md5, amount.toDouble());
      return Response.ok(jsonEncode({'paid': paid}), headers: _headers);
    } catch (error) {
      return Response(
        error is StateError ? 503 : 502,
        body: jsonEncode({'error': error.toString()}),
        headers: _headers,
      );
    }
  }

  Future<Response> create(Request request) async {
    try {
      final body =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final requested = (body['items'] as List? ?? const [])
          .whereType<Map>()
          .toList();
      if (requested.isEmpty) return _bad('Cart is empty');

      final medicines = await DatabaseService.getCollection('medicines');
      final prepared = <Map<String, dynamic>>[];
      final medicineCache = <String, Map<String, dynamic>>{};
      final deductions = <String, Map<String, dynamic>>{};
      var total = 0.0;
      for (final item in requested) {
        final medicineId = _parseId(item['medicine_id']);
        final batchId = _parseId(item['batch_id']);
        final quantity = item['quantity'];
        if (medicineId == null ||
            batchId == null ||
            quantity is! num ||
            quantity <= 0 ||
            quantity != quantity.toInt()) {
          return _bad('Each item needs a valid medicine, batch, and quantity');
        }
        final key = medicineId.oid;
        final medicine =
            medicineCache[key] ?? await medicines.findOne(where.id(medicineId));
        if (medicine == null) return _bad('Medicine not found');
        medicineCache[key] = medicine;
        final batches = (medicine['batches'] as List? ?? const [])
            .whereType<Map>()
            .map((b) => Map<String, dynamic>.from(b))
            .toList();
        final index = batches.indexWhere((b) => _sameId(b['_id'], batchId));
        if (index < 0) return _bad('Medicine batch not found');
        final batch = batches[index];
        final available = (batch['quantity'] as num? ?? 0).toInt();
        final batchKey = '${medicineId.oid}:${batchId.oid}';
        final alreadyRequested =
            (deductions[batchKey]?['quantity'] as int?) ?? 0;
        if (available < alreadyRequested + quantity.toInt()) {
          return _bad('Insufficient stock for ${medicine['name']}');
        }
        final expiry = DateTime.tryParse(
          batch['expiry_date']?.toString() ?? '',
        );
        if (expiry != null && expiry.isBefore(DateTime.now())) {
          return _bad(
            'Cannot sell expired batch ${batch['batch_number'] ?? ''}',
          );
        }
        final unitPrice =
            (batch['selling_price'] as num? ??
                    medicine['selling_price'] as num? ??
                    0)
                .toDouble();
        deductions[batchKey] = {
          'medicine_id': medicineId,
          'batch_id': batchId,
          'quantity': alreadyRequested + quantity.toInt(),
          'medicine_name': medicine['name']?.toString() ?? '',
        };
        final lineTotal = unitPrice * quantity;
        total += lineTotal;
        prepared.add({
          'medicine_id': medicineId,
          'batch_id': batchId,
          'medicine_name': medicine['name']?.toString() ?? '',
          'batch_number': batch['batch_number']?.toString() ?? '',
          'quantity': quantity.toInt(),
          'unit_price': unitPrice,
          'line_total': lineTotal,
        });
      }

      final paymentMethod = body['payment_method']?.toString() ?? 'Cash';
      final bakongMd5 = body['bakong_md5']?.toString();
      if (paymentMethod == 'Bakong KHQR') {
        if (bakongMd5 == null || bakongMd5.isEmpty) {
          return _bad('Bakong payment reference is required');
        }
        final sales = await DatabaseService.getCollection('sales');
        if (await sales.findOne(where.eq('bakong_md5', bakongMd5)) != null) {
          return _bad('This Bakong payment has already been used');
        }
        if (!await BakongService.isPaid(bakongMd5, total)) {
          return Response(
            402,
            body: jsonEncode({
              'error': 'Bakong payment is not confirmed for this amount',
            }),
            headers: _headers,
          );
        }
      }

      final sale = <String, dynamic>{
        'sale_number': 'SO-${DateTime.now().millisecondsSinceEpoch}',
        'items': prepared,
        'payment_method': paymentMethod,
        if (paymentMethod == 'Bakong KHQR') 'bakong_md5': bakongMd5,
        'amount_received':
            (body['amount_received'] as num?)?.toDouble() ?? total,
        'subtotal': total,
        'discount': 0,
        'tax': 0,
        'total': total,
        'created_at': DateTime.now().toIso8601String(),
      };
      final applied = <Map<String, dynamic>>[];
      try {
        for (final deduction in deductions.values) {
          final medicineId = deduction['medicine_id'] as ObjectId;
          final batchId = deduction['batch_id'] as ObjectId;
          final quantity = deduction['quantity'] as int;
          final result = await medicines.updateOne(
            {
              '_id': medicineId,
              'batches': {
                '\$elemMatch': {
                  '_id': batchId,
                  'quantity': {'\$gte': quantity},
                },
              },
            },
            {
              '\$inc': {'batches.\$.quantity': -quantity},
              '\$set': {'updated_at': DateTime.now().toIso8601String()},
            },
          );
          if (result.nModified != 1) {
            await _rollbackStock(medicines, applied);
            return Response(
              409,
              body: jsonEncode({
                'error':
                    'Stock changed during checkout. Refresh the cart and try again.',
              }),
              headers: _headers,
            );
          }
          applied.add(deduction);
        }
        final result = await (await DatabaseService.getCollection(
          'sales',
        )).insertOne(sale);
        return Response(
          201,
          body: jsonEncode(jsonSafe(result.document ?? sale)),
          headers: _headers,
        );
      } catch (_) {
        await _rollbackStock(medicines, applied);
        rethrow;
      }
    } catch (error) {
      return Response.internalServerError(
        body: jsonEncode({'error': error.toString()}),
        headers: _headers,
      );
    }
  }

  Response _bad(String message) =>
      Response(400, body: jsonEncode({'error': message}), headers: _headers);

  ObjectId? _parseId(dynamic value) {
    try {
      return ObjectId.fromHexString(value.toString());
    } catch (_) {
      return null;
    }
  }

  bool _sameId(dynamic value, ObjectId id) =>
      value is ObjectId ? value == id : value?.toString() == id.oid;

  Future<void> _rollbackStock(
    DbCollection medicines,
    List<Map<String, dynamic>> applied,
  ) async {
    for (final deduction in applied.reversed) {
      try {
        await medicines.updateOne(
          {
            '_id': deduction['medicine_id'],
            'batches._id': deduction['batch_id'],
          },
          {
            '\$inc': {'batches.\$.quantity': deduction['quantity']},
            '\$set': {'updated_at': DateTime.now().toIso8601String()},
          },
        );
      } catch (error) {
        print('Stock rollback failed for sale: $error');
      }
    }
  }
}
