import 'package:material_ui/material_ui.dart';

import '../../../core/auth/auth_session.dart';
import '../../../core/formatters/currency_input_formatter.dart';
import '../data/balance_sheet_repository.dart';

class BalanceSheetPage extends StatefulWidget {
  const BalanceSheetPage({super.key});

  @override
  State<BalanceSheetPage> createState() => _BalanceSheetPageState();
}

class _BalanceSheetPageState extends State<BalanceSheetPage> {
  final _repository = BalanceSheetRepository();
  late Future<Map<String, Object?>> _future;
  @override
  void initState() { super.initState(); _future = _repository.getBalanceSheet(); }
  void _refresh() => setState(() => _future = _repository.getBalanceSheet());

  String _money(Object? value) {
    final amount = (value as num?)?.toInt() ?? 0;
    final digits = amount.abs().toString();
    final out = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write('.');
      out.write(digits[i]);
    }
    return '${amount < 0 ? '-' : ''}Rp$out';
  }

  Future<void> _editOpening(Map<String, int> current) async {
    final keys = <String, String>{
      'cash': 'Saldo awal kas (sebelum memakai Bike POS)',
      'bank': 'Saldo awal bank / QRIS',
      'other_assets': 'Aset lancar lainnya',
      'fixed_assets': 'Aset tetap (nilai perolehan)',
      'depreciation': 'Akumulasi penyusutan aset tetap',
      'other_liabilities': 'Kewajiban lainnya',
      'capital': 'Modal awal pemilik',
    };
    final controllers = <String, TextEditingController>{
      for (final entry in keys.entries)
        entry.key: TextEditingController(text: current[entry.key] == 0 ? '' : current[entry.key].toString()),
    };
    final formKey = GlobalKey<FormState>();
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Saldo Awal Neraca'),
      content: SizedBox(width: 420, child: SingleChildScrollView(child: Form(
        key: formKey,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Isi hanya saldo sebelum pencatatan di Bike POS dimulai. Jangan masukkan ulang transaksi yang sudah tercatat di buku kas.', style: TextStyle(fontSize: 12)),
          const SizedBox(height: 12),
          ...keys.entries.map((entry) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TextFormField(
              controller: controllers[entry.key], keyboardType: TextInputType.number,
              inputFormatters: const [CurrencyInputFormatter()],
              decoration: InputDecoration(labelText: entry.value, border: const OutlineInputBorder(), prefixText: 'Rp '),
              validator: (value) => parseCurrencyInput(value) < 0 ? 'Nominal tidak valid' : null,
            ),
          )),
        ]),
      ))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
        FilledButton(onPressed: () { if (formKey.currentState?.validate() ?? false) Navigator.pop(dialogContext, true); }, child: const Text('Simpan')),
      ],
    ));
    if (saved == true) {
      final values = {for (final key in keys.keys) key: parseCurrencyInput(controllers[key]!.text)};
      try {
        await _repository.saveOpeningBalances(values);
        _refresh();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saldo awal neraca disimpan.')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal menyimpan: $e')));
      }
    }
    for (final controller in controllers.values) { controller.dispose(); }
  }

  Widget _line(String title, Object? value, {bool bold = false, bool indent = false}) => Padding(
    padding: EdgeInsets.only(left: indent ? 16 : 0, top: 6, bottom: 6),
    child: Row(children: [
      Expanded(child: Text(title, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.normal))),
      Text(_money(value), style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.w500)),
    ]),
  );

  Widget _section(String title, List<Widget> children) => Card(
    child: Padding(padding: const EdgeInsets.all(14), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)), const Divider(), ...children],
    )),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Neraca'), actions: [
        IconButton(tooltip: 'Atur saldo awal', onPressed: AuthSession.instance.isAdmin ? () async {
          final opening = await _repository.getOpeningBalances(); if (mounted) await _editOpening(opening);
        } : null, icon: const Icon(Icons.edit_note)),
        IconButton(tooltip: 'Muat ulang', onPressed: _refresh, icon: const Icon(Icons.refresh)),
      ]),
      body: FutureBuilder<Map<String, Object?>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) return const Center(child: CircularProgressIndicator());
          if (snapshot.hasError) return Center(child: Padding(padding: const EdgeInsets.all(20), child: Text('Gagal memuat neraca: ${snapshot.error}')));
          final d = snapshot.data ?? {};
          final balanced = (d['difference'] as num? ?? 0) == 0;
          return RefreshIndicator(onRefresh: () async => _refresh(), child: ListView(padding: const EdgeInsets.all(12), children: [
            Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('POSISI KEUANGAN', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey)),
              const SizedBox(height: 6),
              Text('Per ${(d['as_of'] as DateTime?)?.toLocal().toString().substring(0,10) ?? '-'}'),
              const SizedBox(height: 10),
              Text(_money(d['total_assets']), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
              const Text('Total Aset'),
            ]))),
            _section('ASET', [
              _line('Kas', d['cash'], indent: true),
              _line('Bank / QRIS', d['bank'], indent: true),
              _line('Piutang pelanggan', d['receivable'], indent: true),
              _line('Persediaan (nilai HPP)', d['inventory'], indent: true),
              _line('Aset lancar lainnya', d['other_assets'], indent: true),
              _line('Aset tetap saldo awal (neto)', d['opening_fixed_assets'], indent: true),
              _line('Inventaris terdaftar (nilai buku)', d['registered_asset_book_value'], indent: true),
              const Divider(), _line('TOTAL ASET', d['total_assets'], bold: true),
            ]),
            _section('KEWAJIBAN', [
              _line('Utang pemasok', d['supplier_payable'], indent: true),
              _line('Deposit pelanggan', d['customer_deposit'], indent: true),
              _line('Tip belum diserahkan', d['held_tips'], indent: true),
              _line('Kewajiban lainnya', d['other_liabilities'], indent: true),
              const Divider(), _line('TOTAL KEWAJIBAN', d['total_liabilities'], bold: true),
            ]),
            _section('MODAL / EKUITAS', [
              _line('Modal pemilik', d['capital'], indent: true),
              _line('Laba (rugi) sebelum penyusutan', d['retained_profit_before_depreciation'], indent: true),
              _line('Akumulasi penyusutan inventaris', -((d['accumulated_asset_depreciation'] as num?)?.toInt() ?? 0), indent: true),
              _line('Laba (rugi) setelah penyusutan', d['retained_profit'], indent: true),
              const Divider(), _line('TOTAL EKUITAS', d['total_equity'], bold: true),
            ]),
            Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(children: [
              _line('Kewajiban + Ekuitas', d['total_liabilities_equity'], bold: true),
              const Divider(), _line('SELISIH NERACA', d['difference'], bold: true),
              const SizedBox(height: 8),
              Row(children: [
                Icon(balanced ? Icons.check_circle_outline : Icons.warning_amber_rounded, color: balanced ? Colors.green : Colors.orange),
                const SizedBox(width: 8),
                Expanded(child: Text(balanced ? 'Neraca seimbang.' : 'Neraca belum seimbang. Periksa saldo awal dan transaksi yang belum dicatat.', style: TextStyle(color: balanced ? Colors.green : Colors.deepOrange, fontWeight: FontWeight.w600))),
              ]),
            ]))),
            const Padding(padding: EdgeInsets.all(8), child: Text('Catatan: kas dan bank dihitung dari buku kas; stok menggunakan nilai HPP batch dan harga pokok cadangan; piutang dan utang dihitung dari saldo transaksi aktif. Saldo awal hanya untuk nilai sebelum Bike POS digunakan. Aset yang sudah didaftarkan di menu Inventaris otomatis masuk ke nilai buku aset tetap, jadi jangan masukkan aset yang sama lagi ke saldo awal aset tetap. Laba berjalan memakai data laba-rugi yang tercatat.', style: TextStyle(fontSize: 11, color: Colors.grey))),
          ]));
        },
      ),
    );
  }
}
