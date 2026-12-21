import 'dart:typed_data';

/// فلاتر الماسح الضوئي
enum ScanFilter { original, auto, gray, blackWhite }

extension ScanFilterLabel on ScanFilter {
  String get label {
    switch (this) {
      case ScanFilter.original:
        return 'الأصلي';
      case ScanFilter.auto:
        return 'تلقائي';
      case ScanFilter.gray:
        return 'رمادي';
      case ScanFilter.blackWhite:
        return 'أبيض وأسود';
    }
  }
}

/// صفحة واحدة في الماسح الضوئي
class ScanPage {
  final String id;

  /// الصورة المصدر بعد تصحيح الاتجاه وتصغيرها (JPEG)
  final Uint8List sourceBytes;
  final int sourceWidth;
  final int sourceHeight;

  /// أركان المستند بنسب من 0 إلى 1 بالترتيب:
  /// [يسار-أعلى x,y ، يمين-أعلى x,y ، يمين-أسفل x,y ، يسار-أسفل x,y]
  List<double> corners;

  ScanFilter filter;

  /// عدد لفّات 90 درجة مع عقارب الساعة (0 إلى 3)
  int rotationTurns;

  /// الصفحة بعد القص والفلتر
  Uint8List? resultBytes;
  int resultWidth;
  int resultHeight;

  /// رقم إصدار لتجاهل نتائج المعالجة القديمة لو المستخدم غيّر حاجة بسرعة
  int version = 0;

  ScanPage({
    required this.id,
    required this.sourceBytes,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.corners,
    this.filter = ScanFilter.auto,
    this.rotationTurns = 0,
    this.resultBytes,
    this.resultWidth = 0,
    this.resultHeight = 0,
  });
}
