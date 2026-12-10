import 'package:material_ui/material_ui.dart';

import '../../../core/formatters/currency_input_formatter.dart';

import '../data/sale_repository.dart';
import '../../customers/data/customer_wallet_repository.dart';
import '../data/sale_return_repository.dart';
import 'sale_returns_page.dart';
import '../../receipts/presentation/receipt_share_launcher.dart';
import '../../business/data/business_profile_repository.dart';
import '../../business/presentation/business_identity_header.dart';

class SalesHistoryPage extends StatefulWidget {
  const SalesHistoryPage({super.key});

  @override
  State<SalesHistoryPage> createState() => _SalesHistoryPageState();
}

class _SalesHistoryPageState extends State<SalesHistoryPage> {
  final SaleRepository _repository = SaleRepository();
  final TextEditingController _search = TextEditingController();
  List<Map<String, Object?>> _sales = [];
  bool _loading = true;
  String _paymentFilter = '';
  DateTime? _fromDate;
  DateTime? _toDate;

  String _filterDateLabel(DateTime? value) => value == null
      ? 'Semua'
      : '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}';

  Future<void> _pickFilterDate({required bool start}) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: (start ? _fromDate : _toDate) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (selected == null || !mounted) return;
    setState(() {
      if (start) {
        _fromDate = selected;
        if (_toDate != null && _toDate!.isBefore(selected)) _toDate = selected;
      } else {
        _toDate = selected;
        if (_fromDate != null && _fromDate!.isAfter(selected)) _fromDate = selected;
      }
    });
    await _loadSales();
  }

  @override
  void initState() {
    super.initState();
    _loadSales();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _rupiah(int amount) {
    final digits = amount.toString();
    final buffer = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write('.');
      buffer.write(digits[i]);
    }
    return 'Rp$buffer';
  }

  String _dateLabel(Object? value) {
    final date = DateTime.tryParse(value?.toString() ?? '')?.toLocal();
    if (date == null) return '-';
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$day/$month/${date.year} $hour:$minute';
  }

  Future<void> _loadSales() async {
    setState(() => _loading = true);
    try {
      final result = await _repository.getSales(
        keyword: _search.text,
        paymentStatus: _paymentFilter.isEmpty ? null : _paymentFilter,
        fromDate: _fromDate,
        toDate: _toDate,
      );
      if (!mounted) return;
      setState(() {
        _sales = result;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gagal memuat riwayat penjualan: $error')),
      );
    }
  }

  Future<void> _addPayment(int id, int remaining) async {
    final controller = TextEditingController(text: formatCurrencyInput(remaining));
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Catat pembayaran susulan'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          inputFormatters: const [CurrencyInputFormatter()],
          decoration: InputDecoration(labelText: 'Jumlah pembayaran (Rp)', helperText: 'Sisa tagihan: ${_rupiah(remaining)}'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Simpan pembayaran')),
        ],
      ),
    );
    if (confirmed != true || !mounted) { controller.dispose(); return; }
    final amount = parseCurrencyInput(controller.text);
    controller.dispose();
    try {
      await _repository.addSalePayment(id: id, amount: amount);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pembayaran susulan berhasil dicatat.')));
      await _loadSales();
      if (mounted) await _showDetail(id);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Pembayaran gagal: $error')));
    }
  }

  Future<void> _paySaleFromWallet(Map<String, Object?> sale, Map<String, Object?> returnSummary) async {
    final customerId = sale['customer_id'] as int?;
    final id = sale['id'] as int;
    if (customerId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Penjualan pelanggan umum tidak dapat memakai saldo deposit.')));
      return;
    }
    final total = (sale['total'] as num?)?.toInt() ?? 0;
    final paid = (sale['paid'] as num?)?.toInt() ?? 0;
    final returned = (returnSummary['returned_amount'] as num?)?.toInt() ?? 0;
    final refunded = (returnSummary['refunded_amount'] as num?)?.toInt() ?? 0;
    final remaining = (total - returned - paid + refunded).clamp(0, 1 << 62).toInt();
    if (remaining <= 0) return;
    final wallet = CustomerWalletRepository();
    final balance = await wallet.getBalance(customerId);
    if (!mounted) return;
    if (balance <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saldo pelanggan masih kosong.')));
      return;
    }
    final controller = TextEditingController(text: (balance < remaining ? balance : remaining).toString());
    final amount = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Bayar dari saldo pelanggan'),
        content: TextField(controller: controller, keyboardType: TextInputType.number,
          inputFormatters: const [CurrencyInputFormatter()],
          decoration: InputDecoration(labelText: 'Nominal digunakan (Rp)', helperText: 'Saldo: ${_rupiah(balance)} • Sisa tagihan: ${_rupiah(remaining)}', border: const OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Batal')),
          FilledButton(onPressed: () {
            final value = int.tryParse(controller.text.replaceAll(RegExp(r'[^0-9]'), ''));
            if (value != null && value > 0) Navigator.pop(dialogContext, value);
          }, child: const Text('Gunakan saldo')),
        ],
      ),
    );
    controller.dispose();
    if (amount == null || !mounted) return;
    try {
      await _repository.addSaleWalletPayment(id: id, amount: amount);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pembayaran penjualan dari saldo berhasil.')));
      _loadSales();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal menggunakan saldo: $error')));
    }
  }

  Future<void> _showDetail(int id) async {
    try {
      final sale = await _repository.getSaleById(id);
      if (!mounted || sale == null) return;
      final returnSummary = await SaleReturnRepository().getSaleReturnSummary(id);
      final items = List<Map<String, Object?>>.from(
        sale['items'] as List? ?? const [],
      );
      final businessProfile = await BusinessProfileRepository().getProfile();
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => Theme(
          data: Theme.of(context).copyWith(
            brightness: Brightness.light,
            colorScheme: const ColorScheme.light(
              primary: Color(0xFF245A9A),
              onPrimary: Colors.white,
              surface: Colors.white,
              onSurface: Color(0xFF202833),
              error: Colors.red,
            ),
            dialogTheme: const DialogThemeData(
              backgroundColor: Colors.white,
              surfaceTintColor: Colors.white,
            ),
          ),
          child: AlertDialog(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.white,
            title: const Text('Detail Penjualan'),
          content: SizedBox(
            width: 520,
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Color(0xFF202833)),
              child: SingleChildScrollView(
                child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  BusinessIdentityHeader(profile: businessProfile),
                  Text(
                    sale['invoice_number']?.toString() ?? '-',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Text(_dateLabel(sale['transaction_date'])),
                  Text('Pelanggan: ${sale['customer_name']?.toString() ?? 'Pelanggan Umum'}'),
                  const Divider(height: 20),
                  ...items.map((item) {
                    final quantity = item['quantity'] as int? ?? 0;
                    final price = item['unit_price'] as int? ?? 0;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              '${item['product_name']}\n$quantity × ${_rupiah(price)}',
                            ),
                          ),
                          Text(
                            _rupiah(item['subtotal'] as int? ?? price * quantity),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    );
                  }),
                  const Divider(height: 16),
                  _detailRow('Subtotal', sale['subtotal'] as int? ?? 0),
                  _detailRow('Diskon', sale['discount'] as int? ?? 0),
                  _detailRow('Total', sale['total'] as int? ?? 0, bold: true),
                  _detailRow('Dibayar', sale['paid'] as int? ?? 0),
                  if ((sale['payment_method']?.toString().trim().isNotEmpty ?? false))
                    Text('Metode pembayaran: ${sale['payment_method']}'),
                  _detailRow('Total retur', returnSummary['returned_amount'] as int? ?? 0),
                  _detailRow('Uang dikembalikan', returnSummary['refunded_amount'] as int? ?? 0),
                  _detailRow('Sisa tagihan', ((sale['total'] as int? ?? 0) - (sale['paid'] as int? ?? 0) - (returnSummary['returned_amount'] as int? ?? 0) + (returnSummary['refunded_amount'] as int? ?? 0)).clamp(0, 1 << 62).toInt()),
                  _detailRow('Kembalian', sale['change_amount'] as int? ?? 0),
                  const SizedBox(height: 8),
                  Text('Status: ${_statusLabel(sale['payment_status'])}'),
                ],
                ),
              ),
            ),
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (['partial', 'unpaid'].contains(sale['payment_status']?.toString()) && sale['customer_id'] != null)
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(dialogContext);
                        _paySaleFromWallet(sale, returnSummary);
                      },
                      icon: const Icon(Icons.account_balance_wallet_outlined),
                      label: const Text('Bayar dari saldo'),
                    ),
                  if (['partial', 'unpaid'].contains(sale['payment_status']?.toString()))
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(dialogContext);
                        final total = sale['total'] as int? ?? 0;
                        final paid = sale['paid'] as int? ?? 0;
                        final returned = returnSummary['returned_amount'] as int? ?? 0;
                        final refunded = returnSummary['refunded_amount'] as int? ?? 0;
                        _addPayment(id, (total - returned - paid + refunded).clamp(0, 1 << 62).toInt());
                      },
                      icon: const Icon(Icons.payments_outlined),
                      label: const Text('Catat pembayaran'),
                    ),
                  if (sale['payment_status']?.toString() != 'cancelled')
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(dialogContext);
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => SaleReturnsPage(initialSaleId: id)),
                        );
                      },
                      icon: const Icon(Icons.assignment_return_outlined),
                      label: const Text('Retur barang'),
                    ),
                  if (['paid', 'partial', 'unpaid'].contains(sale['payment_status']?.toString()))
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(dialogContext);
                        _confirmCancel(id, sale['invoice_number']?.toString() ?? '-');
                      },
                      icon: const Icon(Icons.cancel_outlined, color: Colors.red),
                      label: const Text('Batalkan nota', style: TextStyle(color: Colors.red)),
                    ),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      ReceiptShareLauncher.showHistory(context, sourceType: 'sale', sourceId: id);
                    },
                    icon: const Icon(Icons.history),
                    label: const Text('Riwayat Nota'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      ReceiptShareLauncher.sale(context, id);
                    },
                    icon: const Icon(Icons.receipt_long_outlined),
                    label: const Text('Nota / Bagikan'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Tutup'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gagal membuka detail: $error')),
      );
    }
  }

  Widget _detailRow(String label, int amount, {bool bold = false}) {
    final style = TextStyle(
      fontWeight: bold ? FontWeight.bold : FontWeight.normal,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          Text(_rupiah(amount), style: style),
        ],
      ),
    );
  }

  String _statusLabel(Object? status) {
    switch (status?.toString()) {
      case 'cancelled':
        return 'Dibatalkan';
      case 'paid':
        return 'Lunas';
      case 'partial':
        return 'Belum Lunas (Sebagian)';
      case 'unpaid':
        return 'Belum Dibayar';
      default:
        return status?.toString() ?? 'Tidak diketahui';
    }
  }

  Future<void> _confirmCancel(int id, String invoice) async {
    final reasonController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Batalkan transaksi?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Nota $invoice akan ditandai dibatalkan. Stok akan dikembalikan dan pembalikan kas dicatat sebagai pengeluaran.'),
            const SizedBox(height: 8),
            TextField(
              controller: reasonController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Alasan pembatalan (opsional)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Kembali'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Ya, batalkan'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      reasonController.dispose();
      return;
    }

    try {
      await _repository.cancelSale(id: id, reason: reasonController.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Transaksi dibatalkan. Stok dan kas sudah disesuaikan.')),
      );
      await _loadSales();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Pembatalan gagal: $error')),
      );
    } finally {
      reasonController.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Riwayat Penjualan'),
        actions: [
          IconButton(
            tooltip: 'Muat ulang',
            onPressed: _loadSales,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: TextField(
              controller: _search,
              onChanged: (_) => _loadSales(),
              decoration: InputDecoration(
                hintText: 'Cari nota, pelanggan, produk, atau varian',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  onPressed: () {
                    _search.clear();
                    _loadSales();
                  },
                  icon: const Icon(Icons.close),
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                DropdownButton<String>(
                  value: _paymentFilter,
                  isDense: true,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: '', child: Text('Semua pembayaran')),
                    DropdownMenuItem(value: 'paid', child: Text('Lunas')),
                    DropdownMenuItem(value: 'partial', child: Text('Sebagian')),
                    DropdownMenuItem(value: 'unpaid', child: Text('Belum lunas')),
                    DropdownMenuItem(value: 'cancelled', child: Text('Dibatalkan')),
                  ],
                  onChanged: (value) { setState(() => _paymentFilter = value ?? ''); _loadSales(); },
                ),
                OutlinedButton.icon(
                  onPressed: () => _pickFilterDate(start: true),
                  icon: const Icon(Icons.calendar_today, size: 14),
                  label: Text('Dari ${_filterDateLabel(_fromDate)}'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _pickFilterDate(start: false),
                  icon: const Icon(Icons.event, size: 14),
                  label: Text('Sampai ${_filterDateLabel(_toDate)}'),
                ),
                if (_paymentFilter.isNotEmpty || _fromDate != null || _toDate != null)
                  TextButton(
                    onPressed: () { setState(() { _paymentFilter = ''; _fromDate = null; _toDate = null; }); _loadSales(); },
                    child: const Text('Reset filter'),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _sales.isEmpty
                    ? const Center(child: Text('Belum ada transaksi penjualan.'))
                    : RefreshIndicator(
                        onRefresh: _loadSales,
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                          itemCount: _sales.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 2),
                          itemBuilder: (context, index) {
                            final sale = _sales[index];
                            final status = sale['payment_status']?.toString() ?? 'paid';
                            final cancelled = status == 'cancelled';
            final remaining = sale['remaining_amount'] as int? ?? 0;
                            return Card(
                              child: ListTile(
                                onTap: () => _showDetail(sale['id'] as int),
                                leading: CircleAvatar(
                                  backgroundColor: cancelled
                                      ? Colors.red.withValues(alpha: 0.12)
                                      : Colors.green.withValues(alpha: 0.12),
                                  child: Icon(
                                    cancelled ? Icons.cancel_outlined : (status == 'paid' ? Icons.receipt_long : Icons.pending_actions),
                                    color: cancelled ? Colors.red : (status == 'paid' ? Colors.green : Colors.orange),
                                  ),
                                ),
                                title: Text(
                                  sale['invoice_number']?.toString() ?? '-',
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                ),
                                subtitle: Text(
                                  '${_dateLabel(sale['transaction_date'])}\n${_statusLabel(status)}${remaining > 0 && !cancelled ? '\nSisa: ${_rupiah(remaining)}' : ''}',
                                ),
                                isThreeLine: true,
                                trailing: Text(
                                  _rupiah(sale['total'] as int? ?? 0),
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: cancelled ? Colors.grey : null,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}
