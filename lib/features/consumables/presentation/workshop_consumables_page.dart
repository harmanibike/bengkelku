import 'package:material_ui/material_ui.dart';

import '../../../core/auth/auth_session.dart';
import '../../../core/formatters/currency_input_formatter.dart';
import '../data/workshop_consumables_repository.dart';

class WorkshopConsumablesPage extends StatefulWidget {
  const WorkshopConsumablesPage({super.key});

  @override
  State<WorkshopConsumablesPage> createState() => _WorkshopConsumablesPageState();
}

class _WorkshopConsumablesPageState extends State<WorkshopConsumablesPage> {
  final _repository = WorkshopConsumablesRepository();
  final _search = TextEditingController();
  late Future<List<Map<String, Object?>>> _future;

  @override
  void initState() {
    super.initState();
    _future = _repository.getItems();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _reload() => setState(() => _future = _repository.getItems(query: _search.text));

  String _quantity(Object? value) {
    final number = (value as num?)?.toDouble() ?? 0;
    return number.toStringAsFixed(3).replaceFirst(RegExp(r'\\.?0+
    final digits = ((value as num?)?.toInt() ?? 0).toString();
    final out = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write('.');
      out.write(digits[i]);
    }
    return 'Rp$out';
  }

  Future<void> _addItem() async {
    final form = GlobalKey<FormState>();
    final name = TextEditingController();
    final unit = TextEditingController(text: 'pcs');
    final minimum = TextEditingController(text: '1');
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Tambah Bahan Habis Pakai'),
      content: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextFormField(controller: name, decoration: const InputDecoration(labelText: 'Nama bahan *'),
          validator: (v) => v == null || v.trim().isEmpty ? 'Wajib diisi' : null),
        TextFormField(controller: unit, decoration: const InputDecoration(labelText: 'Satuan (tube, kaleng, botol, pcs) *'),
          validator: (v) => v == null || v.trim().isEmpty ? 'Wajib diisi' : null),
        TextFormField(controller: minimum, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Peringatan stok minimum'),
          validator: (v) => (int.tryParse(v ?? '') ?? -1) < 0 ? 'Jumlah tidak valid' : null),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
        FilledButton(onPressed: () { if (form.currentState?.validate() ?? false) Navigator.pop(dialogContext, true); }, child: const Text('Simpan')),
      ],
    ));
    if (saved == true) {
      try {
        await _repository.createItem(name: name.text, unit: unit.text,
          minimumStock: _parseQuantity(minimum.text));
        _reload();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Bahan berhasil ditambahkan.')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal: $e')));
      }
    }
    name.dispose(); unit.dispose(); minimum.dispose();
  }

  Future<void> _stockDialog(Map<String, Object?> item, {required bool purchase}) async {
    final id = (item['id'] as num).toInt();
    final quantity = TextEditingController(text: '1');
    final cost = TextEditingController();
    final notes = TextEditingController();
    var method = 'cash';
    final form = GlobalKey<FormState>();
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: Text(purchase ? 'Catat Pembelian' : 'Catat Pemakaian'),
        content: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Bahan: ${item['name']} • Stok: ${_quantity(item['stock'])} ${item['unit']}'),
          TextFormField(controller: quantity, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Jumlah ${purchase ? 'dibeli' : 'dipakai'}'),
            validator: (v) => (_parseQuantity(v ?? '')) <= 0 ? 'Jumlah harus lebih dari 0' : null),
          if (purchase) ...[
            TextFormField(controller: cost, keyboardType: TextInputType.number,
              inputFormatters: const [CurrencyInputFormatter()],
              decoration: const InputDecoration(labelText: 'Total biaya pembelian (Rp)'),
              validator: (v) => parseCurrencyInput(v) <= 0 ? 'Biaya harus lebih dari 0' : null),
            DropdownButtonFormField<String>(initialValue: method,
              decoration: const InputDecoration(labelText: 'Dibayar melalui'),
              items: const [
                DropdownMenuItem(value: 'cash', child: Text('Tunai')),
                DropdownMenuItem(value: 'bank_transfer', child: Text('Transfer bank')),
              ], onChanged: (v) { if (v != null) setDialogState(() => method = v); }),
          ],
          TextFormField(controller: notes, decoration: const InputDecoration(labelText: 'Catatan (opsional)')),
          if (purchase) const Text('Pembelian langsung dicatat sebagai biaya operasional. Pemakaian stok berikutnya tidak menambah biaya lagi.',
            style: TextStyle(fontSize: 11, color: Colors.grey)),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
          FilledButton(onPressed: () { if (form.currentState?.validate() ?? false) Navigator.pop(dialogContext, true); }, child: const Text('Simpan')),
        ],
      ),
    ));
    if (saved == true) {
      try {
        final qty = _parseQuantity(quantity.text);
        if (purchase) {
          await _repository.purchaseStock(itemId: id, quantity: qty,
            totalCost: parseCurrencyInput(cost.text), paymentMethod: method, notes: notes.text);
        } else {
          await _repository.useStock(itemId: id, quantity: qty, notes: notes.text);
        }
        _reload();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(purchase ? 'Pembelian dicatat sebagai biaya operasional dan stok bertambah.' : 'Pemakaian dicatat dan stok berkurang. Tidak ada biaya service tambahan.')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal: $e')));
      }
    }
    quantity.dispose(); cost.dispose(); notes.dispose();
  }

  Future<void> _history(Map<String, Object?> item) async {
    final rows = await _repository.getHistory((item['id'] as num).toInt());
    if (!mounted) return;
    showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: Text('Riwayat ${item['name']}'),
      content: SizedBox(width: 460, child: rows.isEmpty
        ? const Text('Belum ada riwayat.')
        : ListView(shrinkWrap: true, children: rows.map((row) => ListTile(
            dense: true,
            leading: Icon(row['event_type'] == 'purchase' ? Icons.add_circle_outline : Icons.remove_circle_outline),
            title: Text('${row['event_type'] == 'purchase' ? 'Pembelian' : 'Pemakaian'} • ${row['quantity']} ${row['unit']}'),
            subtitle: Text('${_quantity(row['stock_before'])} → ${_quantity(row['stock_after'])} ${row['unit']}' • ${row['notes'] ?? '-'}'),
            trailing: row['event_type'] == 'purchase' ? Text(_money(row['purchase_cost'])) : null,
          )).toList())),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Tutup'))],
    ));
  }

  @override
  Widget build(BuildContext context) {
    AuthSession.instance.requireCashierOrAdmin('Bahan habis pakai hanya dapat diakses Admin dan Kasir.');
    return Scaffold(
      appBar: AppBar(title: const Text('Bahan Habis Pakai')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addItem, icon: const Icon(Icons.add), label: const Text('Tambah Bahan')),
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: TextField(controller: _search, onChanged: (_) => _reload(),
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Cari bahan...', border: OutlineInputBorder()))),
        Expanded(child: FutureBuilder<List<Map<String, Object?>>>(
          future: _future, builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) return const Center(child: CircularProgressIndicator());
            if (snapshot.hasError) return Center(child: Text('Gagal memuat: ${snapshot.error}'));
            final items = snapshot.data ?? [];
            if (items.isEmpty) return const Center(child: Text('Belum ada bahan habis pakai. Tekan Tambah Bahan.'));
            return RefreshIndicator(onRefresh: () async => _reload(), child: ListView(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 90),
              children: items.map((item) {
                final stock = (item['stock'] as num).toDouble();
                final min = (item['minimum_stock'] as num).toDouble();
                final low = stock <= min;
                return Card(child: Padding(padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(children: [
                    ListTile(
                      title: Text(item['name'].toString(), style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('Stok: $stock ${item['unit']} • Minimum: $min ${item['unit']}${low ? ' • Stok menipis' : ''}'),
                      trailing: Icon(low ? Icons.warning_amber_rounded : Icons.inventory_2_outlined,
                        color: low ? Colors.deepOrange : Colors.blueGrey),
                      onTap: () => _history(item),
                    ),
                    Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 8), child: Row(children: [
                      Expanded(child: OutlinedButton.icon(onPressed: () => _stockDialog(item, purchase: false),
                        icon: const Icon(Icons.remove), label: const Text('Pakai'))),
                      const SizedBox(width: 8),
                      Expanded(child: FilledButton.icon(onPressed: () => _stockDialog(item, purchase: true),
                        icon: const Icon(Icons.add), label: const Text('Beli / Isi Stok'))),
                    ])),
                  ])));
              }).toList(),
            ));
          })),
      ]),
    );
  }
}
), '');
  }

  double _parseQuantity(String value) => double.tryParse(value.trim().replaceAll(',', '.')) ?? 0;

  String _money(Object? value) {
    final digits = ((value as num?)?.toInt() ?? 0).toString();
    final out = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write('.');
      out.write(digits[i]);
    }
    return 'Rp$out';
  }

  Future<void> _addItem() async {
    final form = GlobalKey<FormState>();
    final name = TextEditingController();
    final unit = TextEditingController(text: 'pcs');
    final minimum = TextEditingController(text: '1');
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Tambah Bahan Habis Pakai'),
      content: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextFormField(controller: name, decoration: const InputDecoration(labelText: 'Nama bahan *'),
          validator: (v) => v == null || v.trim().isEmpty ? 'Wajib diisi' : null),
        TextFormField(controller: unit, decoration: const InputDecoration(labelText: 'Satuan (tube, kaleng, botol, pcs) *'),
          validator: (v) => v == null || v.trim().isEmpty ? 'Wajib diisi' : null),
        TextFormField(controller: minimum, keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Peringatan stok minimum'),
          validator: (v) => (int.tryParse(v ?? '') ?? -1) < 0 ? 'Jumlah tidak valid' : null),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
        FilledButton(onPressed: () { if (form.currentState?.validate() ?? false) Navigator.pop(dialogContext, true); }, child: const Text('Simpan')),
      ],
    ));
    if (saved == true) {
      try {
        await _repository.createItem(name: name.text, unit: unit.text,
          minimumStock: int.tryParse(minimum.text) ?? 0);
        _reload();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Bahan berhasil ditambahkan.')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal: $e')));
      }
    }
    name.dispose(); unit.dispose(); minimum.dispose();
  }

  Future<void> _stockDialog(Map<String, Object?> item, {required bool purchase}) async {
    final id = (item['id'] as num).toInt();
    final quantity = TextEditingController(text: '1');
    final cost = TextEditingController();
    final notes = TextEditingController();
    var method = 'cash';
    final form = GlobalKey<FormState>();
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: Text(purchase ? 'Catat Pembelian' : 'Catat Pemakaian'),
        content: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Bahan: ${item['name']} • Stok: ${item['stock']} ${item['unit']}'),
          TextFormField(controller: quantity, keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: 'Jumlah ${purchase ? 'dibeli' : 'dipakai'}'),
            validator: (v) => (int.tryParse(v ?? '') ?? 0) <= 0 ? 'Jumlah harus lebih dari 0' : null),
          if (purchase) ...[
            TextFormField(controller: cost, keyboardType: TextInputType.number,
              inputFormatters: const [CurrencyInputFormatter()],
              decoration: const InputDecoration(labelText: 'Total biaya pembelian (Rp)'),
              validator: (v) => parseCurrencyInput(v) <= 0 ? 'Biaya harus lebih dari 0' : null),
            DropdownButtonFormField<String>(initialValue: method,
              decoration: const InputDecoration(labelText: 'Dibayar melalui'),
              items: const [
                DropdownMenuItem(value: 'cash', child: Text('Tunai')),
                DropdownMenuItem(value: 'bank_transfer', child: Text('Transfer bank')),
              ], onChanged: (v) { if (v != null) setDialogState(() => method = v); }),
          ],
          TextFormField(controller: notes, decoration: const InputDecoration(labelText: 'Catatan (opsional)')),
          if (purchase) const Text('Pembelian langsung dicatat sebagai biaya operasional. Pemakaian stok berikutnya tidak menambah biaya lagi.',
            style: TextStyle(fontSize: 11, color: Colors.grey)),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
          FilledButton(onPressed: () { if (form.currentState?.validate() ?? false) Navigator.pop(dialogContext, true); }, child: const Text('Simpan')),
        ],
      ),
    ));
    if (saved == true) {
      try {
        final qty = int.parse(quantity.text);
        if (purchase) {
          await _repository.purchaseStock(itemId: id, quantity: qty,
            totalCost: parseCurrencyInput(cost.text), paymentMethod: method, notes: notes.text);
        } else {
          await _repository.useStock(itemId: id, quantity: qty, notes: notes.text);
        }
        _reload();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(purchase ? 'Pembelian dicatat sebagai biaya operasional dan stok bertambah.' : 'Pemakaian dicatat dan stok berkurang. Tidak ada biaya service tambahan.')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal: $e')));
      }
    }
    quantity.dispose(); cost.dispose(); notes.dispose();
  }

  Future<void> _history(Map<String, Object?> item) async {
    final rows = await _repository.getHistory((item['id'] as num).toInt());
    if (!mounted) return;
    showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: Text('Riwayat ${item['name']}'),
      content: SizedBox(width: 460, child: rows.isEmpty
        ? const Text('Belum ada riwayat.')
        : ListView(shrinkWrap: true, children: rows.map((row) => ListTile(
            dense: true,
            leading: Icon(row['event_type'] == 'purchase' ? Icons.add_circle_outline : Icons.remove_circle_outline),
            title: Text('${row['event_type'] == 'purchase' ? 'Pembelian' : 'Pemakaian'} • ${row['quantity']} ${row['unit']}'),
            subtitle: Text('${row['stock_before']} → ${row['stock_after']} ${row['unit']} • ${row['notes'] ?? '-'}'),
            trailing: row['event_type'] == 'purchase' ? Text(_money(row['purchase_cost'])) : null,
          )).toList())),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Tutup'))],
    ));
  }

  @override
  Widget build(BuildContext context) {
    AuthSession.instance.requireCashierOrAdmin('Bahan habis pakai hanya dapat diakses Admin dan Kasir.');
    return Scaffold(
      appBar: AppBar(title: const Text('Bahan Habis Pakai')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addItem, icon: const Icon(Icons.add), label: const Text('Tambah Bahan')),
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: TextField(controller: _search, onChanged: (_) => _reload(),
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Cari bahan...', border: OutlineInputBorder()))),
        Expanded(child: FutureBuilder<List<Map<String, Object?>>>(
          future: _future, builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) return const Center(child: CircularProgressIndicator());
            if (snapshot.hasError) return Center(child: Text('Gagal memuat: ${snapshot.error}'));
            final items = snapshot.data ?? [];
            if (items.isEmpty) return const Center(child: Text('Belum ada bahan habis pakai. Tekan Tambah Bahan.'));
            return RefreshIndicator(onRefresh: () async => _reload(), child: ListView(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 90),
              children: items.map((item) {
                final stock = (item['stock'] as num).toInt();
                final min = (item['minimum_stock'] as num).toInt();
                final low = stock <= min;
                return Card(child: Padding(padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(children: [
                    ListTile(
                      title: Text(item['name'].toString(), style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('Stok: $stock ${item['unit']} • Minimum: $min ${item['unit']}${low ? ' • Stok menipis' : ''}'),
                      trailing: Icon(low ? Icons.warning_amber_rounded : Icons.inventory_2_outlined,
                        color: low ? Colors.deepOrange : Colors.blueGrey),
                      onTap: () => _history(item),
                    ),
                    Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 8), child: Row(children: [
                      Expanded(child: OutlinedButton.icon(onPressed: () => _stockDialog(item, purchase: false),
                        icon: const Icon(Icons.remove), label: const Text('Pakai'))),
                      const SizedBox(width: 8),
                      Expanded(child: FilledButton.icon(onPressed: () => _stockDialog(item, purchase: true),
                        icon: const Icon(Icons.add), label: const Text('Beli / Isi Stok'))),
                    ])),
                  ])));
              }).toList(),
            ));
          })),
      ]),
    );
  }
}
