import '../../core/platform/platform_io.dart';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../data/db.dart';
import '../../data/models.dart';
import '../../services/security.dart';
import '../scanner/quick_crop_screen.dart';
import '../scanner/scan_page.dart';
import '../scanner/scanner_service.dart';
import 'doc_compressor.dart';

class _PrepPage {
  String label;
  final int originalLength;
  final Uint8List sourceBytes;
  final int sourceWidth;
  final int sourceHeight;
  List<double> corners;
  ScanFilter filter;
  int turns;
  Uint8List compressedBytes;
  int width;
  int height;

  _PrepPage({
    required this.label,
    required this.originalLength,
    required this.sourceBytes,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.corners,
    required this.filter,
    required this.turns,
    required this.compressedBytes,
    required this.width,
    required this.height,
  });
}

/// أداة تجهيز المستندات المدمجة (ماسح ضوئي بقص وفلاتر + ضغط حقيقي ≤ 500 ك.ب + تصدير PDF/JPG باسم الموكل).
class DocPrepScreen extends StatefulWidget {
  final String initialClientName;
  const DocPrepScreen({super.key, this.initialClientName = ''});

  @override
  State<DocPrepScreen> createState() => _DocPrepScreenState();
}

class _DocPrepScreenState extends State<DocPrepScreen> {
  final _picker = ImagePicker();
  final _clientCtrl = TextEditingController();
  final _titleCtrl = TextEditingController(text: 'مستندات دعوى');
  final List<_PrepPage> _pages = [];
  List<Client> _clients = [];

  int _targetKb = 480; // أقل من 500 ك.ب بهامش أمان
  ScanFilter _defaultFilter = ScanFilter.auto;
  bool _autoDetectCrop = true;
  bool _busy = false;
  List<PFile> _savedClientFiles = [];
  String _lastSavedInfo = '';

  @override
  void initState() {
    super.initState();
    _clientCtrl.text = widget.initialClientName;
    _loadClients();
    _loadSavedFiles();
  }

  @override
  void dispose() {
    _clientCtrl.dispose();
    _titleCtrl.dispose();
    super.dispose();
  }

  int get _targetBytes => _targetKb * 1024;

  Future<void> _loadClients() async {
    try {
      final list = await Db.i.clients();
      if (!mounted) return;
      setState(() => _clients = list);
    } catch (_) {}
  }

  String _safeName(String raw, String fallback) {
    final cleaned = raw.trim().replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_').replaceAll(RegExp(r'\s+'), ' ');
    return cleaned.isEmpty ? fallback : cleaned;
  }

  Future<PDir> _clientFolder(String clientName) async {
    final base = await getApplicationDocumentsDirectory();
    final safeClient = _safeName(clientName, 'موكل_عام');
    final dir = PDir(p.join(base.path, 'مجلدات_الموكلين', safeClient));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<void> _loadSavedFiles() async {
    if (kIsWeb) return;
    final name = _clientCtrl.text.trim();
    if (name.isEmpty) {
      if (mounted) setState(() => _savedClientFiles = []);
      return;
    }
    try {
      final base = await getApplicationDocumentsDirectory();
      final dir = PDir(p.join(base.path, 'مجلدات_الموكلين', _safeName(name, 'موكل_عام')));
      if (!await dir.exists()) {
        if (mounted) setState(() => _savedClientFiles = []);
        return;
      }
      final files = (await dir.list().toList())
          
          .where((f) {
            final lower = f.path.toLowerCase();
            return lower.endsWith('.pdf') || lower.endsWith('.jpg') || lower.endsWith('.jpeg');
          })
          .toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (mounted) setState(() => _savedClientFiles = files);
    } catch (_) {}
  }

  Future<void> _processAndAdd(Uint8List raw, String label) async {
    final prepared = await ScannerService.prepare(raw);
    final corners = _autoDetectCrop ? prepared.corners : List<double>.from(ScannerService.fullCorners);
    final scanned = await ScannerService.process(
      sourceBytes: prepared.bytes,
      corners: corners,
      filter: _defaultFilter,
      turns: 0,
      maxSide: 1600,
    );
    final compressed = await DocCompressor.compressToLimit(
      bytes: scanned.bytes,
      maxBytes: _targetBytes,
      enhanceDocument: false, // الفلتر طُبق بالفعل من الماسح الضوئي
      maxSide: 1600,
    );
    _pages.add(_PrepPage(
      label: label,
      originalLength: raw.length,
      sourceBytes: prepared.bytes,
      sourceWidth: prepared.width,
      sourceHeight: prepared.height,
      corners: corners,
      filter: _defaultFilter,
      turns: 0,
      compressedBytes: compressed,
      width: scanned.width,
      height: scanned.height,
    ));
  }

  Future<void> _reprocessPage(_PrepPage pg) async {
    final scanned = await ScannerService.process(
      sourceBytes: pg.sourceBytes,
      corners: pg.corners,
      filter: pg.filter,
      turns: pg.turns,
      maxSide: 1600,
    );
    final compressed = await DocCompressor.compressToLimit(
      bytes: scanned.bytes,
      maxBytes: _targetBytes,
      enhanceDocument: false,
      maxSide: 1600,
    );
    pg.compressedBytes = compressed;
    pg.width = scanned.width;
    pg.height = scanned.height;
  }

  Future<void> _pickImages(ImageSource source) async {
    setState(() => _busy = true);
    try {
      if (source == ImageSource.gallery) {
        final picked = await Security.guard(() => _picker.pickMultiImage());
        if (picked.isEmpty) return;
        for (final xf in picked) {
          final raw = await xf.readAsBytes();
          await _processAndAdd(raw, 'مستند ${_pages.length + 1}');
        }
      } else {
        final xf = await Security.guard(() => _picker.pickImage(source: ImageSource.camera));
        if (xf == null) return;
        final raw = await xf.readAsBytes();
        await _processAndAdd(raw, 'مستند ${_pages.length + 1}');
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) toast(context, 'تعذّر إضافة ومعالجة الصورة: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recompressAll() async {
    if (_pages.isEmpty) return;
    setState(() => _busy = true);
    try {
      for (final pg in _pages) {
        await _reprocessPage(pg);
      }
      if (mounted) {
        setState(() {});
        toast(context, 'تم تحديث جميع المستندات تحت $_targetKb ك.ب');
      }
    } catch (e) {
      if (mounted) toast(context, 'تعذّرت إعادة المعالجة: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cropPage(int index) async {
    final pg = _pages[index];
    final newCorners = await Navigator.push<List<double>>(
      context,
      MaterialPageRoute(
        builder: (_) => QuickCropScreen(
          imageBytes: pg.sourceBytes,
          imageWidth: pg.sourceWidth,
          imageHeight: pg.sourceHeight,
          initialCorners: pg.corners,
        ),
      ),
    );
    if (newCorners == null) return;
    setState(() => _busy = true);
    try {
      pg.corners = newCorners;
      await _reprocessPage(pg);
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) toast(context, 'تعذّر تطبيق القص: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rotatePage(int index) async {
    final pg = _pages[index];
    setState(() => _busy = true);
    try {
      pg.turns = (pg.turns + 1) % 4;
      await _reprocessPage(pg);
      if (mounted) setState(() {});
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPageFilter(int index, ScanFilter f) async {
    final pg = _pages[index];
    setState(() => _busy = true);
    try {
      pg.filter = f;
      await _reprocessPage(pg);
      if (mounted) setState(() {});
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// دمج صورتين (وجه وظهر البطاقة) في صورة واحدة مضغوطة أقل من الحد المطلوب.
  Future<void> _mergeWithNext(int index) async {
    if (index + 1 >= _pages.length) return;
    setState(() => _busy = true);
    try {
      final first = _pages[index];
      final second = _pages[index + 1];
      final merged = await DocCompressor.mergeTwoVertical(
        frontBytes: first.compressedBytes,
        backBytes: second.compressedBytes,
        maxBytes: _targetBytes,
        enhanceDocument: false,
      );
      final prepared = await ScannerService.prepare(merged);
      setState(() {
        _pages[index] = _PrepPage(
          label: '${first.label} + ${second.label} (وجه وظهر)',
          originalLength: first.originalLength + second.originalLength,
          sourceBytes: prepared.bytes,
          sourceWidth: prepared.width,
          sourceHeight: prepared.height,
          corners: List<double>.from(ScannerService.fullCorners),
          filter: ScanFilter.original,
          turns: 0,
          compressedBytes: merged,
          width: prepared.width,
          height: prepared.height,
        );
        _pages.removeAt(index + 1);
      });
      if (mounted) toast(context, 'تم دمج الصورتين وضغطهما (${fmtBytes(merged.length)})');
    } catch (e) {
      if (mounted) toast(context, 'تعذّر دمج الصورتين: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportCompressedImages({bool shareAfter = false}) async {
    if (_pages.isEmpty) {
      toast(context, 'أضف صورة واحدة على الأقل أولًا');
      return;
    }
    if (_clientCtrl.text.trim().isEmpty) {
      toast(context, 'اكتب اسم الموكل أو اختره لحفظ المجلد باسمه');
      return;
    }
    setState(() => _busy = true);
    try {
      final folder = await _clientFolder(_clientCtrl.text.trim());
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final stamp = '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}';
      final saved = <XFile>[];

      for (var i = 0; i < _pages.length; i++) {
        final pg = _pages[i];
        final name = '${_safeName(pg.label, 'مستند_${i + 1}')}_$stamp.jpg';
        final file = PFile(p.join(folder.path, name));
        await file.writeAsBytes(pg.compressedBytes, flush: true);
        saved.add(XFile(file.path));
      }

      _lastSavedInfo = 'تم حفظ ${saved.length} صورة مضغوطة في مجلد «${_safeName(_clientCtrl.text, 'موكل_عام')}»';
      await _loadSavedFiles();
      if (!mounted) return;
      toast(context, _lastSavedInfo);
      if (shareAfter) {
        await Security.guard(() => Share.shareXFiles(saved, text: 'مستندات مضغوطة - ${_clientCtrl.text.trim()}'));
      }
    } catch (e) {
      if (mounted) toast(context, 'تعذّر حفظ الصور: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// إنشاء PDF فائق الصغر بتضمين صور JPEG المضغوطة مباشرة داخل PDF (بدون WebView/base64)!
  Future<void> _exportCompactPdf({bool shareAfter = false}) async {
    if (_pages.isEmpty) {
      toast(context, 'أضف صورة مستند واحدة على الأقل أولًا');
      return;
    }
    if (_clientCtrl.text.trim().isEmpty) {
      toast(context, 'اكتب اسم الموكل أو اختره لحفظ المجلد باسمه');
      return;
    }
    setState(() => _busy = true);
    try {
      // توزيع ميزانية حجم الـ PDF على عدد الصفحات مع هامش 12% لهيكل ملف PDF
      final perPageBudget = ((_targetBytes * 0.88) / _pages.length).round().clamp(35 * 1024, _targetBytes);
      final scanResults = <ScanResult>[];
      for (final pg in _pages) {
        final bytes = pg.compressedBytes.length <= perPageBudget
            ? pg.compressedBytes
            : await DocCompressor.compressToLimit(
                bytes: pg.compressedBytes,
                maxBytes: perPageBudget,
                enhanceDocument: false,
                maxSide: _pages.length >= 4 ? 1150 : 1450,
              );
        scanResults.add(ScanResult(bytes: bytes, width: pg.width, height: pg.height));
      }

      final pdfBytes = await ScannerService.buildPdf(scanResults);
      String? savedPath;
      if (!kIsWeb) {
        final folder = await _clientFolder(_clientCtrl.text.trim());
        final now = DateTime.now();
        String two(int v) => v.toString().padLeft(2, '0');
        final stamp = '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}';
        final fileName = '${_safeName(_titleCtrl.text, 'مستندات')}_$stamp.pdf';
        final file = PFile(p.join(folder.path, fileName));
        await file.writeAsBytes(pdfBytes, flush: true);
        savedPath = file.path;
        final okMark = pdfBytes.length <= 500 * 1024 ? '✓ أقل من 500 ك.ب' : 'مضغوط لأصغر حجم ممكن';
        _lastSavedInfo = 'تم حفظ PDF بحجم ${fmtBytes(pdfBytes.length)} ($okMark)\n$savedPath';
        await _loadSavedFiles();
      }

      if (!mounted) return;
      if (shareAfter && savedPath != null) {
        await Security.guard(() => Share.shareXFiles(
              [XFile(savedPath!)],
              text: '${_titleCtrl.text.trim()} - ${_clientCtrl.text.trim()} (${fmtBytes(pdfBytes.length)})',
            ));
      } else {
        await Security.guard(() => Printing.layoutPdf(
              name: '${_safeName(_clientCtrl.text, 'موكل')}_${_safeName(_titleCtrl.text, 'مستندات')}',
              onLayout: (_) async => pdfBytes,
            ));
      }
      if (mounted) toast(context, 'تم إنشاء PDF بحجم ${fmtBytes(pdfBytes.length)} وحفظه في مجلد الموكل');
    } catch (e) {
      if (mounted) toast(context, 'تعذّر إنشاء PDF: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _renamePage(int index) async {
    final ctrl = TextEditingController(text: _pages[index].label);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تسمية المستند'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'مثال: بطاقة الرقم القومي، التوكيل...'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('حفظ')),
        ],
      ),
    );
    if (res != null && res.isNotEmpty) {
      setState(() => _pages[index].label = res);
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalOrig = _pages.fold<int>(0, (s, p) => s + p.originalLength);
    final totalComp = _pages.fold<int>(0, (s, p) => s + p.compressedBytes.length);

    return Scaffold(
      appBar: AppBar(title: const Text('ماسح وضغط المستندات')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('إعدادات الضغط والمسح الضوئي', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final kb in const [250, 480, 900])
                        ChoiceChip(
                          label: Text(kb == 480 ? 'أقل من 500 ك.ب' : (kb == 250 ? '250 ك.ب' : '900 ك.ب')),
                          selected: _targetKb == kb,
                          onSelected: (_) {
                            setState(() => _targetKb = kb);
                            if (_pages.isNotEmpty) _recompressAll();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text('الفلتر الافتراضي للمستند:', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final f in ScanFilter.values)
                        ChoiceChip(
                          label: Text(f.label),
                          selected: _defaultFilter == f,
                          onSelected: (_) => setState(() => _defaultFilter = f),
                        ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('اكتشاف وقص أركان الورقة تلقائيًا'),
                    subtitle: const Text('تصحيح منظور الورقة المصورة بزاوية'),
                    value: _autoDetectCrop,
                    onChanged: (v) => setState(() => _autoDetectCrop = v),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('بيانات مجلد الموكل', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                  const SizedBox(height: 10),
                  if (_clients.isNotEmpty)
                    DropdownButtonFormField<String>(
                      value: null,
                      decoration: const InputDecoration(
                        labelText: 'اختر موكلًا مسجلًا (اختياري)',
                        prefixIcon: Icon(Icons.person_search_outlined),
                      ),
                      items: [
                        for (final c in _clients)
                          DropdownMenuItem(value: c.name, child: Text(c.name, overflow: TextOverflow.ellipsis)),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          _clientCtrl.text = v;
                          _loadSavedFiles();
                        }
                      },
                    ),
                  if (_clients.isNotEmpty) const SizedBox(height: 10),
                  TextField(
                    controller: _clientCtrl,
                    onChanged: (_) => _loadSavedFiles(),
                    decoration: const InputDecoration(
                      labelText: 'اسم الموكل (اسم المجلد)',
                      prefixIcon: Icon(Icons.folder_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _titleCtrl,
                    decoration: const InputDecoration(
                      labelText: 'عنوان ملف PDF',
                      prefixIcon: Icon(Icons.description_outlined),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _pickImages(ImageSource.camera),
                  icon: const Icon(Icons.document_scanner_outlined),
                  label: const Text('مسح بالكاميرا'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _pickImages(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('اختيار صور'),
                ),
              ),
            ],
          ),
          if (_busy) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
          ],
          const SizedBox(height: 10),
          if (_pages.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(22),
                child: Column(
                  children: [
                    Icon(Icons.document_scanner, size: 46, color: Theme.of(context).colorScheme.outline),
                    const SizedBox(height: 8),
                    Text(
                      'صوّر أو اختر المستندات ليتم قصّها تلقائيًا وتطبيق فلتر الوضوح وضغطها أقل من 500 ك.ب، مع إمكانية تعديل الأركان ودمج وجه وظهر البطاقة.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Theme.of(context).colorScheme.outline),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.emerald.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.check_circle_outline, color: AppColors.emerald, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'الحجم: ${fmtBytes(totalOrig)} ← ${fmtBytes(totalComp)} (${_pages.length} صفحة)',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _pages.clear()),
                    child: const Text('مسح'),
                  ),
                ],
              ),
            ),
            for (var i = 0; i < _pages.length; i++)
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.memory(
                              _pages[i].compressedBytes,
                              width: 58,
                              height: 70,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_pages[i].label, style: const TextStyle(fontWeight: FontWeight.bold)),
                                const SizedBox(height: 2),
                                Text(
                                  '${fmtBytes(_pages[i].originalLength)} ← ${fmtBytes(_pages[i].compressedBytes.length)}'
                                  '${_pages[i].compressedBytes.length <= 500 * 1024 ? ' ✓' : ''}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _pages[i].compressedBytes.length <= 500 * 1024
                                        ? AppColors.emerald
                                        : AppColors.amber,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 4,
                                  children: [
                                    for (final f in ScanFilter.values)
                                      InkWell(
                                        onTap: _busy ? null : () => _setPageFilter(i, f),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: _pages[i].filter == f
                                                ? AppColors.navy
                                                : Theme.of(context).colorScheme.surfaceContainerHighest,
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            f.label,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              color: _pages[i].filter == f ? Colors.white : null,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 14),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          TextButton.icon(
                            onPressed: _busy ? null : () => _cropPage(i),
                            icon: const Icon(Icons.crop, size: 17),
                            label: const Text('قص', style: TextStyle(fontSize: 12)),
                          ),
                          TextButton.icon(
                            onPressed: _busy ? null : () => _rotatePage(i),
                            icon: const Icon(Icons.rotate_right, size: 17),
                            label: const Text('تدوير', style: TextStyle(fontSize: 12)),
                          ),
                          if (i + 1 < _pages.length)
                            TextButton.icon(
                              onPressed: _busy ? null : () => _mergeWithNext(i),
                              icon: const Icon(Icons.view_agenda_outlined, size: 17),
                              label: const Text('دمج وجه/ظهر', style: TextStyle(fontSize: 12)),
                            ),
                          TextButton.icon(
                            onPressed: () => _renamePage(i),
                            icon: const Icon(Icons.edit_outlined, size: 17),
                            label: const Text('اسم', style: TextStyle(fontSize: 12)),
                          ),
                          IconButton(
                            tooltip: 'حذف',
                            icon: const Icon(Icons.delete_outline, size: 19, color: AppColors.crimson),
                            onPressed: () => setState(() => _pages.removeAt(i)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _busy ? null : () => _exportCompressedImages(shareAfter: false),
            style: FilledButton.styleFrom(backgroundColor: AppColors.emerald, foregroundColor: Colors.white),
            icon: const Icon(Icons.image_outlined),
            label: Text('حفظ الصور مضغوطة (≤ $_targetKb ك.ب) في مجلد الموكل'),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _busy ? null : () => _exportCompactPdf(shareAfter: false),
            icon: const Icon(Icons.picture_as_pdf_rounded),
            label: Text('تصدير PDF فائق الصغر (≤ $_targetKb ك.ب) وحفظه'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _exportCompactPdf(shareAfter: true),
            icon: const Icon(Icons.share_outlined),
            label: const Text('تصدير وحفظ PDF + مشاركة الملف'),
          ),
          if (_lastSavedInfo.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.emerald.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(_lastSavedInfo, style: const TextStyle(fontSize: 12)),
            ),
          ],
          if (_savedClientFiles.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text(
              'ملفات مجلد الموكل (${_savedClientFiles.length})',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 6),
            for (final f in _savedClientFiles)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: Icon(
                    f.path.toLowerCase().endsWith('.pdf') ? Icons.picture_as_pdf : Icons.image,
                    color: f.path.toLowerCase().endsWith('.pdf') ? AppColors.crimson : AppColors.emerald,
                  ),
                  title: Text(p.basename(f.path), maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(fmtBytes(f.lengthSync())),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (f.path.toLowerCase().endsWith('.pdf'))
                        IconButton(
                          tooltip: 'عرض / طباعة',
                          icon: const Icon(Icons.print_outlined),
                          onPressed: () async {
                            final bytes = await f.readAsBytes();
                            await Security.guard(() => Printing.layoutPdf(
                                  name: p.basenameWithoutExtension(f.path),
                                  onLayout: (_) async => bytes,
                                ));
                          },
                        ),
                      IconButton(
                        tooltip: 'مشاركة',
                        icon: const Icon(Icons.share_outlined),
                        onPressed: () => Security.guard(() => Share.shareXFiles([XFile(f.path)])),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
