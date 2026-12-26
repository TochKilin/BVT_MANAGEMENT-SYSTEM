import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:khqr_sdk/khqr_sdk.dart';

import '../../models/cart_item.dart';
import '../../services/sales_api.dart';
import 'invoice_screen.dart';

const _green = Color(0xFF008575);
const _ink = Color(0xFF17213D);

class PaymentScreen extends StatefulWidget {
  final List<CartItem> items;
  const PaymentScreen({super.key, required this.items});

  @override
  State<PaymentScreen> createState() => _PaymentScreenState();
}

class _PaymentScreenState extends State<PaymentScreen> {
  String _method = 'Cash';
  double? _received;
  bool _busy = false;
  String? _khqr;
  String? _khqrMd5;
  String _merchantName = 'KILIN TOCH';
  String _merchantCity = 'Phnom Penh';
  String _paymentStatus = 'សូមស្កេន KHQR ដើម្បីបង់ប្រាក់';
  Timer? _pollTimer;
  bool _checking = false;
  double get _total =>
      widget.items.fold(0, (sum, item) => sum + item.lineTotal);
  double get _amountReceived => _received ?? _total;

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _startBakong() async {
    if (_khqrMd5 != null) return;
    setState(() {
      _busy = true;
      _paymentStatus = 'កំពុងបង្កើត KHQR...';
    });
    try {
      final config = await SalesApi.getBakongConfig();
      final name = config['merchant_name']?.toString() ?? 'KILIN TOCH';
      final city = config['merchant_city']?.toString() ?? 'Phnom Penh';
      final accountId = config['account_id']?.toString() ?? '';
      final response = KhqrSdk.generateIndividual(
        IndividualInfo(
          bakongAccountId: accountId,
          merchantName: name,
          merchantCity: city,
          currency: KhqrCurrency.usd,
          amount: _total,
          billNumber: 'SO-${DateTime.now().millisecondsSinceEpoch}',
          expirationTimestamp: DateTime.now()
              .add(const Duration(minutes: 10))
              .millisecondsSinceEpoch,
        ),
      );
      if (!response.isSuccess || response.data == null) {
        throw StateError(response.status.message ?? 'មិនអាចបង្កើត KHQR បាន');
      }
      if (!mounted) return;
      setState(() {
        _merchantName = name;
        _merchantCity = city;
        _khqr = response.data!.qr;
        _khqrMd5 = response.data!.md5Hash;
        _paymentStatus = 'សូមឲ្យអតិថិជនស្កេន QR ហើយបង់ប្រាក់';
        _busy = false;
      });
      _pollTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => _checkPayment(),
      );
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _paymentStatus = error.toString();
        });
      }
    }
  }

  Future<void> _checkPayment() async {
    final md5 = _khqrMd5;
    if (md5 == null || _checking || _busy) return;
    _checking = true;
    try {
      final paid = await SalesApi.checkBakongPayment(md5: md5, amount: _total);
      if (!mounted) return;
      if (paid) {
        _pollTimer?.cancel();
        setState(() => _paymentStatus = 'ទទួលបានការទូទាត់!');
        await _completeCheckout(bakongMd5: md5);
      }
    } catch (error) {
      if (mounted) {
        final message = error.toString();
        if (message.contains('Bakong is not configured')) {
          _pollTimer?.cancel();
          setState(() => _paymentStatus = message);
        } else {
          setState(() => _paymentStatus = 'កំពុងរង់ចាំការបញ្ជាក់ពី Bakong...');
        }
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> _completeCheckout({String? bakongMd5}) async {
    setState(() => _busy = true);
    try {
      final method = bakongMd5 == null ? _method : 'Bakong KHQR';
      final sale = await SalesApi.checkout(
        widget.items,
        paymentMethod: method,
        amountReceived: _total,
        bakongMd5: bakongMd5,
      );
      if (!mounted) return;
      await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => InvoiceScreen(
            items: widget.items,
            sale: sale,
            paid: _total,
            paymentMethod: method,
          ),
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Future<void> _pay() async {
    if (_method == 'QR') {
      if (_khqr == null) await _startBakong();
      return;
    }
    await _completeCheckout();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    appBar: AppBar(
      backgroundColor: Colors.white,
      foregroundColor: _ink,
      elevation: 0,
      centerTitle: true,
      title: const Text(
        'ការទូទាត់',
        style: TextStyle(fontWeight: FontWeight.w800),
      ),
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(22),
        children: [
          Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFE5EEFF)),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'វិក្កយបត្រសរុប',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Text(
                  '\$${_total.toStringAsFixed(2)}',
                  style: const TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                const Row(
                  children: [
                    Icon(Icons.check_circle_outline, color: _green, size: 18),
                    SizedBox(width: 6),
                    Text('បានគិតតម្លៃទំនិញរួចរាល់'),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'វិធីសាស្ត្រទូទាត់',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              TextButton.icon(
                onPressed: () {},
                icon: const Icon(Icons.lock_outline, size: 17),
                label: const Text('POS មានសុវត្ថិភាព'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: _methodCard('Cash', Icons.payments_outlined)),
              const SizedBox(width: 10),
              Expanded(child: _methodCard('Card', Icons.credit_card)),
              const SizedBox(width: 10),
              Expanded(child: _methodCard('QR', Icons.qr_code_2)),
            ],
          ),
          if (_method == 'QR') ...[
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFFE5EEFF)),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                children: [
                  Text(
                    _paymentStatus,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  if (_khqr case final qr?)
                    KhqrCardWidget(
                      qr: qr,
                      receiverName: _merchantName,
                      amount: _total,
                      currency: KhqrCurrency.usd,
                      width: 260,
                      duration: const Duration(minutes: 10),
                      showShadow: false,
                    )
                  else if (_busy)
                    const Padding(
                      padding: EdgeInsets.all(30),
                      child: CircularProgressIndicator(color: _green),
                    ),
                  Text(
                    _merchantCity,
                    style: TextStyle(color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'POS នឹងបញ្ជាក់ការទូទាត់ដោយស្វ័យប្រវត្តិ',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 34),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'ទឹកប្រាក់ទទួលបាន',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              Text(
                'បញ្ចុះតម្លៃ (0%)',
                style: TextStyle(color: Colors.grey.shade700),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (v) =>
                setState(() => _received = double.tryParse(v) ?? 0),
            decoration: InputDecoration(
              prefixText: '\$',
              hintText: _total.toStringAsFixed(2),
              suffixIcon: IconButton(
                onPressed: () => setState(() => _received = null),
                icon: const Icon(Icons.close),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
          const SizedBox(height: 22),
          const Text(
            'ចំនួនទឹកប្រាក់រហ័ស',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [_total, 20.0, 30.0, 50.0]
                .map(
                  (amount) => ActionChip(
                    label: Text(
                      amount == _total
                          ? 'ត្រឹមត្រូវ (\$${amount.toStringAsFixed(2)})'
                          : '\$${amount.toStringAsFixed(2)}',
                    ),
                    onPressed: () => setState(() => _received = amount),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFDDDDDD)),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ប្រាក់អាប់ត្រូវប្រគល់',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Text(
                  '\$${(_amountReceived > _total ? _amountReceived - _total : 0).toStringAsFixed(2)} USD',
                  style: const TextStyle(
                    color: _green,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          SizedBox(
            height: 56,
            child: FilledButton(
              onPressed: _busy ? null : _pay,
              style: FilledButton.styleFrom(
                backgroundColor: _green,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: _busy
                  ? const CircularProgressIndicator(color: Colors.white)
                  : const Text(
                      'បញ្ជាក់ការទូទាត់',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _methodCard(String name, IconData icon) {
    final selected = _method == name;
    return InkWell(
      onTap: () => setState(() => _method = name),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        height: 105,
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(
            color: selected ? _green : const Color(0xFFD8D8D8),
            width: selected ? 1.5 : 1,
          ),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Stack(
          children: [
            if (selected)
              const Positioned(
                right: 8,
                top: 8,
                child: Icon(Icons.check_circle, color: _green, size: 18),
              ),
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: selected ? _green : _ink, size: 29),
                  const SizedBox(height: 8),
                  Text(
                    name,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
