import 'package:material_ui/material_ui.dart';

import '../../../core/auth/auth_session.dart';
import '../../../core/formatters/currency_input_formatter.dart';
import '../data/asset_inventory_repository.dart';

class AssetInventoryPage extends StatefulWidget {
  const AssetInventoryPage({super.key});

  @override
  State<AssetInventoryPage> createState() => _AssetInventoryPageState();
}

class _AssetInventoryPageState extends State<AssetInventoryPage> {
  final _repository = AssetInventoryRepository();
  final _search = TextEditingController();
  late Future<List<Map<String, Object?>>> _future;

  @override
  void initState() {
    super.initState();
    _future = _repository.getAssets();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _reload() => setState(() => _future = _repository.getAssets(query: _search.text));

  String _money(Object? value) {
    final amount = (value as num?)?.toInt() ?? 0;
    final digits = amount.toString();
    final out = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write('.');
      out.write(digits[i]);
    }
    return 'Rp$out';
  }

  Future<void> _addAsset() async {
    final formKey = GlobalKey<FormState>();
    final name = TextEditingController();
    final brand = TextEditingController();
    final model = TextEditingController();
    final serial = TextEditingController();
    final category = TextEditingController(text: 'Peralatan Bengkel');
    final quantity = TextEditingController(text: '1');
    final unit = TextEditingController(text: 'unit');
    final cost = TextEditingController();
    final residual = TextEditingController(text: '0');
    final life = TextEditingController(text: '48');
    final location = TextEditingController();
    final notes = TextEditingController();
    final paid = TextEditingController();
    String condition = 'good';
    String status = 'available';
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('Tambah Inventaris'),
        content: SizedBox(width: 460, child: SingleChildScrollView(child: Form(
          key: formKey,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextFormField(controller: name, decoration: const InputDecoration(labelText: 'Nama alat / aset *'), validator: (v) => v == null || v.trim().isEmpty ? 'Wajib diisi' : null),
            TextFormField(controller: category, decoration: const InputDecoration(labelText: 'Kategori')),
            Row(children: [
              Expanded(child: TextFormField(controller: quantity, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Jumlah'), validator: (v) => (int.tryParse(v ?? '') ?? 0) < 1 ? 'Minimal 1' : null)),
              const SizedBox(width: 8),
              Expanded(child: TextFormField(controller: unit, decoration: const InputDecoration(labelText: 'Satuan'))),
            ]),
            TextFormField(controller: brand, decoration: const InputDecoration(labelText: 'Merek')),
            TextFormField(controller: model, decoration: const InputDecoration(labelText: 'Tipe / model')),
            TextFormField(controller: serial, decoration: const InputDecoration(labelText: 'Nomor seri')),
            TextFormField(controller: cost, enabled: wasSample, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Harga perolehan total *', prefixText: 'Rp '), validator: (v) => parseCurrencyInput(v) < 0 ? 'Nominal tidak valid' : null),
            TextFormField(controller: residual, enabled: wasSample, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Nilai sisa', prefixText: 'Rp ')),
            TextFormField(controller: life, enabled: wasSample, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Umur manfaat (bulan, 0 = tanpa penyusutan)')),
            TextFormField(controller: location, decoration: const InputDecoration(labelText: 'Lokasi penyimpanan')),
            DropdownButtonFormField<String>(
              initialValue: condition,
              decoration: const InputDecoration(labelText: 'Kondisi'),
              items: const [
                DropdownMenuItem(value: 'good', child: Text('Baik')),
                DropdownMenuItem(value: 'fair', child: Text('Cukup')),
                DropdownMenuItem(value: 'damaged', child: Text('Rusak')),
              ],
              onChanged: (v) => setDialogState(() => condition = v ?? 'good'),
            ),
            DropdownButtonFormField<String>(
              initialValue: status,
              decoration: const InputDecoration(labelText: 'Status penggunaan'),
              items: const [
                DropdownMenuItem(value: 'available', child: Text('Tersedia')),
                DropdownMenuItem(value: 'in_use', child: Text('Digunakan')),
                DropdownMenuItem(value: 'repair', child: Text('Dalam perbaikan')),
              ],
              onChanged: (v) => setDialogState(() => status = v ?? 'available'),
            ),
            const SizedBox(height: 8),
            TextFormField(controller: paid, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Dibayar dari kas sekarang (opsional)', prefixText: 'Rp ')),
            TextFormField(controller: notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Catatan')),
            const Padding(padding: EdgeInsets.only(top: 8), child: Text('Harga perolehan dicatat sebagai nilai total seluruh jumlah. Isi pembayaran kas sebesar harga perolehan penuh hanya untuk pembelian yang dibayar lunas melalui kas Bike POS. Biarkan 0 untuk aset lama/saldo awal agar tidak menggandakan transaksi.', style: TextStyle(fontSize: 11, color: Colors.grey))),
          ]),
        ))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
          FilledButton(onPressed: () {
            if (formKey.currentState?.validate() ?? false) Navigator.pop(dialogContext, true);
          }, child: const Text('Simpan')),
        ],
      ),
    ));
    if (saved == true) {
      try {
        await _repository.createAsset(
          name: name.text, category: category.text,
          quantity: int.tryParse(quantity.text) ?? 1, unit: unit.text,
          acquisitionCost: parseCurrencyInput(cost.text),
          residualValue: parseCurrencyInput(residual.text),
          usefulLifeMonths: int.tryParse(life.text) ?? 0,
          brand: brand.text, model: model.text, serialNumber: serial.text,
          location: location.text, conditionStatus: condition, usageStatus: status,
          notes: notes.text, cashPaidNow: parseCurrencyInput(paid.text),
        );
        _reload();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Inventaris berhasil ditambahkan.')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal menyimpan inventaris: $e')));
      }
    }
    for (final c in [name, brand, model, serial, category, quantity, unit, cost, residual, life, location, notes, paid]) { c.dispose(); }
  }

  Future<void> _editAsset(Map<String, Object?> asset) async {
    final id = (asset['id'] as num).toInt();
    final formKey = GlobalKey<FormState>();
    final name = TextEditingController(text: asset['name']?.toString() ?? '');
    final brand = TextEditingController(text: asset['brand']?.toString() ?? '');
    final model = TextEditingController(text: asset['model']?.toString() ?? '');
    final serial = TextEditingController(text: asset['serial_number']?.toString() ?? '');
    final category = TextEditingController(text: asset['category']?.toString() ?? 'Lainnya');
    final quantity = TextEditingController(text: asset['quantity']?.toString() ?? '1');
    final unit = TextEditingController(text: asset['unit']?.toString() ?? 'unit');
    final cost = TextEditingController(text: asset['acquisition_cost']?.toString() ?? '0');
    final residual = TextEditingController(text: asset['residual_value']?.toString() ?? '0');
    final life = TextEditingController(text: asset['useful_life_months']?.toString() ?? '0');
    final location = TextEditingController(text: asset['location']?.toString() ?? '');
    final notes = TextEditingController(text: asset['notes']?.toString() ?? '');
    var condition = asset['condition_status']?.toString() ?? 'good';
    var status = asset['usage_status']?.toString() ?? 'available';
    final wasSample = (asset['is_sample'] as num? ?? 0) == 1;
    final saved = await showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('Edit Inventaris'),
        content: SizedBox(width: 460, child: SingleChildScrollView(child: Form(
          key: formKey,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (wasSample)
              const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Data ini masih contoh. Isi harga perolehan sebenarnya di atas Rp0 untuk mengubahnya menjadi inventaris asli.', style: TextStyle(color: Colors.blueGrey, fontSize: 12))),
            if (!wasSample)
              const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Nilai akuntansi aset terkunci setelah pencatatan. Untuk mengubah harga perolehan, nilai sisa, atau umur manfaat, gunakan proses koreksi akuntansi agar riwayat dan neraca tetap benar.', style: TextStyle(color: Colors.blueGrey, fontSize: 12))),
            TextFormField(controller: name, decoration: const InputDecoration(labelText: 'Nama alat / aset *'), validator: (v) => v == null || v.trim().isEmpty ? 'Wajib diisi' : null),
            TextFormField(controller: category, decoration: const InputDecoration(labelText: 'Kategori')),
            Row(children: [
              Expanded(child: TextFormField(controller: quantity, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Jumlah'), validator: (v) => (int.tryParse(v ?? '') ?? 0) < 1 ? 'Minimal 1' : null)),
              const SizedBox(width: 8),
              Expanded(child: TextFormField(controller: unit, decoration: const InputDecoration(labelText: 'Satuan'))),
            ]),
            TextFormField(controller: brand, decoration: const InputDecoration(labelText: 'Merek')),
            TextFormField(controller: model, decoration: const InputDecoration(labelText: 'Tipe / model')),
            TextFormField(controller: serial, decoration: const InputDecoration(labelText: 'Nomor seri')),
            TextFormField(controller: cost, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Harga perolehan total *', prefixText: 'Rp '), validator: (v) => parseCurrencyInput(v) < 0 ? 'Nominal tidak valid' : null),
            TextFormField(controller: residual, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Nilai sisa', prefixText: 'Rp ')),
            TextFormField(controller: life, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Umur manfaat (bulan, 0 = tanpa penyusutan)')),
            TextFormField(controller: location, decoration: const InputDecoration(labelText: 'Lokasi penyimpanan')),
            DropdownButtonFormField<String>(
              initialValue: condition,
              decoration: const InputDecoration(labelText: 'Kondisi'),
              items: const [
                DropdownMenuItem(value: 'good', child: Text('Baik')),
                DropdownMenuItem(value: 'fair', child: Text('Cukup')),
                DropdownMenuItem(value: 'damaged', child: Text('Rusak')),
              ],
              onChanged: (v) => setDialogState(() => condition = v ?? 'good'),
            ),
            DropdownButtonFormField<String>(
              initialValue: status,
              decoration: const InputDecoration(labelText: 'Status penggunaan'),
              items: [
                if (status == 'disposed')
                  const DropdownMenuItem(value: 'disposed', child: Text('Dilepas (status lama)')),
                const DropdownMenuItem(value: 'available', child: Text('Tersedia')),
                const DropdownMenuItem(value: 'in_use', child: Text('Digunakan')),
                const DropdownMenuItem(value: 'repair', child: Text('Dalam perbaikan')),
              ],
              onChanged: status == 'disposed'
                  ? null
                  : (v) => setDialogState(() => status = v ?? 'available'),
            ),
            TextFormField(controller: notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Catatan')),
          ]),
        ))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
          FilledButton(onPressed: () {
            if (formKey.currentState?.validate() ?? false) Navigator.pop(dialogContext, true);
          }, child: const Text('Simpan perubahan')),
        ],
      ),
    ));
    if (saved == true) {
      try {
        await _repository.updateAsset(
          id: id, name: name.text, category: category.text,
          quantity: int.tryParse(quantity.text) ?? 1, unit: unit.text,
          acquisitionCost: parseCurrencyInput(cost.text),
          residualValue: parseCurrencyInput(residual.text),
          usefulLifeMonths: int.tryParse(life.text) ?? 0,
          brand: brand.text, model: model.text, serialNumber: serial.text,
          location: location.text, conditionStatus: condition, usageStatus: status,
          notes: notes.text,
        );
        _reload();
        if (mounted) {
          final converted = wasSample && parseCurrencyInput(cost.text) > 0;
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
            converted ? 'Data contoh berhasil dikonversi menjadi inventaris asli.' : 'Inventaris berhasil diperbarui.',
          )));
        }
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal mengubah inventaris: $e')));
      }
    }
    for (final c in [name, brand, model, serial, category, quantity, unit, cost, residual, life, location, notes]) { c.dispose(); }
  }

  Future<void> _showDetails(Map<String, Object?> asset) async {
    final id = (asset['id'] as num).toInt();
    final maintenance = await _repository.getMaintenance(id);
    final events = await _repository.getEvents(id);
    if (!mounted) return;
    showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: Text(asset['name']?.toString() ?? 'Detail Inventaris'),
      content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Kode: ${asset['asset_code']}'),
          Text('Kategori: ${asset['category']}'),
          Text('Jumlah: ${asset['quantity']} ${asset['unit']}'),
          Text('Merek / tipe: ${asset['brand'] ?? '-'} / ${asset['model'] ?? '-'}'),
          Text('Nomor seri: ${asset['serial_number'] ?? '-'}'),
          Text('Lokasi: ${asset['location'] ?? '-'}'),
          Text('Harga perolehan: ${_money(asset['acquisition_cost'])}'),
          const Divider(),
          const Text('Riwayat perawatan', style: TextStyle(fontWeight: FontWeight.bold)),
          if (maintenance.isEmpty) const Text('Belum ada perawatan.'),
          ...maintenance.map((m) => ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(m['maintenance_type']?.toString() ?? 'Perawatan'),
            subtitle: Text('${m['service_date']} • ${_money(m['cost'])}\n${m['notes'] ?? ''}'),
          )),
          const Divider(),
          const Text('Riwayat perubahan', style: TextStyle(fontWeight: FontWeight.bold)),
          ...events.take(20).map((e) => ListTile(
            dense: true, contentPadding: EdgeInsets.zero,
            title: Text(e['event_type']?.toString() ?? ''),
            subtitle: Text('${e['created_at']} • ${e['notes'] ?? e['new_value'] ?? ''}'),
          )),
        ],
      ))),
      actions: [
        if (AuthSession.instance.isAdmin)
          TextButton(onPressed: () { Navigator.pop(context); _addMaintenance(id); }, child: const Text('Catat perawatan')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Tutup')),
      ],
    ));
  }

  Future<void> _addMaintenance(int assetId) async {
    final type = TextEditingController(text: 'Servis rutin');
    final cost = TextEditingController();
    final paid = TextEditingController();
    final nextDate = TextEditingController();
    final notes = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final saved = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Catat Perawatan'),
      content: SizedBox(width: 420, child: Form(
        key: formKey,
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextFormField(controller: type, decoration: const InputDecoration(labelText: 'Jenis perawatan'), validator: (v) => v == null || v.trim().isEmpty ? 'Wajib diisi' : null),
          TextFormField(controller: cost, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Total biaya', prefixText: 'Rp ')),
          TextFormField(controller: paid, keyboardType: TextInputType.number, inputFormatters: const [CurrencyInputFormatter()], decoration: const InputDecoration(labelText: 'Dibayar dari kas sekarang', helperText: 'Biaya Rp0, atau isi jumlah biaya yang dibayar lunas. Biaya belum dibayar belum dapat dicatat.', prefixText: 'Rp ')),
          TextFormField(controller: nextDate, decoration: const InputDecoration(labelText: 'Jadwal perawatan berikutnya (YYYY-MM-DD)')),
          TextFormField(controller: notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Catatan')),
        ])),
      )),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')),
        FilledButton(onPressed: () {
          if (formKey.currentState?.validate() ?? false) Navigator.pop(context, true);
        }, child: const Text('Simpan')),
      ],
    ));
    if (saved == true) {
      try {
        await _repository.addMaintenance(
          assetId: assetId,
          maintenanceType: type.text.trim(),
          serviceDate: DateTime.now(),
          cost: parseCurrencyInput(cost.text),
          cashPaidNow: parseCurrencyInput(paid.text),
          nextServiceDate: nextDate.text.trim().isEmpty ? null : DateTime.tryParse(nextDate.text.trim()),
          notes: notes.text.trim(),
        );
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Riwayat perawatan disimpan.')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal menyimpan perawatan: $e')));
      }
    }
    for (final c in [type, cost, paid, nextDate, notes]) { c.dispose(); }
  }

  Future<void> _manageExamples() async {
    final count = await _repository.getSampleCount();
    if (!mounted) return;
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Contoh Inventaris Bengkel'),
        content: Text(
          count > 0
              ? 'Sudah ada $count data contoh. Anda dapat memuat contoh jika belum ada, atau menghapus seluruh data contoh. Inventaris asli tidak akan terhapus.'
              : 'Muat 12 contoh inventaris bengkel lengkap dengan harga perolehan Rp0, kondisi, lokasi, status, dan sebagian riwayat perawatan?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Batal')),
          if (count > 0)
            TextButton(onPressed: () => Navigator.pop(dialogContext, 'delete'), child: const Text('Hapus contoh')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, 'load'), child: Text(count > 0 ? 'Muat jika belum ada' : 'Muat 12 contoh')),
        ],
      ),
    );
    if (action == null) return;
    try {
      final changed = action == 'load'
          ? await _repository.seedExampleData()
          : await _repository.deleteSampleData();
      _reload();
      if (mounted) {
        final message = action == 'load'
            ? (changed == 0 ? 'Data contoh sudah pernah dimuat.' : '$changed contoh inventaris berhasil ditambahkan.')
            : '$changed data contoh dihapus. Inventaris asli tetap aman.';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal mengelola contoh inventaris: $e')));
    }
  }

  Future<void> _archive(Map<String, Object?> asset) async {
    final ok = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Arsipkan inventaris?'),
      content: Text('Data "${asset['name']}" tetap tersimpan beserta riwayatnya, tetapi tidak lagi tampil pada daftar aktif.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Arsipkan')),
      ],
    ));
    if (ok == true) {
      await _repository.setActive((asset['id'] as num).toInt(), false, reason: 'Diarsipkan oleh Admin');
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Inventaris'),
        actions: [
          if (AuthSession.instance.isAdmin)
            IconButton(tooltip: 'Contoh inventaris', onPressed: _manageExamples, icon: const Icon(Icons.science_outlined)),
          if (AuthSession.instance.isAdmin)
            IconButton(tooltip: 'Tambah inventaris', onPressed: _addAsset, icon: const Icon(Icons.add)),
        ],
      ),
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 12, 12, 4), child: TextField(
          controller: _search,
          decoration: InputDecoration(
            hintText: 'Cari nama, kode, merek, nomor seri',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(icon: const Icon(Icons.clear), onPressed: () { _search.clear(); _reload(); }),
            border: const OutlineInputBorder(),
          ),
          onChanged: (_) => _reload(),
        )),
        Expanded(child: FutureBuilder<List<Map<String, Object?>>>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) return const Center(child: CircularProgressIndicator());
            if (snapshot.hasError) return Center(child: Text('Gagal memuat inventaris: ${snapshot.error}'));
            final items = snapshot.data ?? [];
            if (items.isEmpty) return const Center(child: Text('Belum ada data inventaris.'));
            return RefreshIndicator(onRefresh: () async => _reload(), child: ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                final active = (item['is_active'] as num? ?? 1) == 1;
                return Card(child: ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.home_repair_service_outlined)),
                  title: Row(children: [
                    Expanded(child: Text(item['name']?.toString() ?? '-', style: const TextStyle(fontWeight: FontWeight.w600))),
                    if ((item['is_sample'] as num? ?? 0) == 1)
                      const Chip(label: Text('CONTOH', style: TextStyle(fontSize: 10)), visualDensity: VisualDensity.compact, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  ]),
                  subtitle: Text('${item['asset_code']} • ${item['category']}\n${item['quantity']} ${item['unit']} • ${_money(item['acquisition_cost'])}\nLokasi: ${item['location'] ?? '-'}'),
                  isThreeLine: true,
                  trailing: PopupMenuButton<String>(
                    onSelected: (value) {
                      if (value == 'detail') _showDetails(item);
                      if (value == 'edit') _editAsset(item);
                      if (value == 'archive') _archive(item);
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'detail', child: Text('Detail & riwayat')),
                      if (active && AuthSession.instance.isAdmin)
                        const PopupMenuItem(value: 'edit', child: Text('Edit inventaris')),
                      if (active && AuthSession.instance.isAdmin)
                        const PopupMenuItem(value: 'archive', child: Text('Arsipkan')),
                    ],
                  ),
                  onTap: () => _showDetails(item),
                ));
              },
            ));
          },
        )),
      ]),
    );
  }
}
