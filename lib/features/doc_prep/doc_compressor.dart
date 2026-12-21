import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as img;

class CompressRequest {
  final Uint8List bytes;
  final int maxBytes;
  final bool enhanceDocument; // أبيض وأسود / تباين واضح للمستندات
  final int maxSide;

  const CompressRequest({
    required this.bytes,
    required this.maxBytes,
    this.enhanceDocument = false,
    this.maxSide = 1600,
  });
}

class DualMergeRequest {
  final Uint8List frontBytes;
  final Uint8List backBytes;
  final int maxBytes;
  final bool enhanceDocument;

  const DualMergeRequest({
    required this.frontBytes,
    required this.backBytes,
    required this.maxBytes,
    this.enhanceDocument = false,
  });
}

img.Image _prepare(img.Image src, {required bool enhance, required int maxSide}) {
  var work = img.bakeOrientation(src);
  if (work.width > maxSide || work.height > maxSide) {
    if (work.width >= work.height) {
      work = img.copyResize(work, width: maxSide, interpolation: img.Interpolation.average);
    } else {
      work = img.copyResize(work, height: maxSide, interpolation: img.Interpolation.average);
    }
  }
  if (enhance) {
    work = img.grayscale(work);
    work = img.adjustColor(work, contrast: 1.28, brightness: 1.06);
  }
  return work;
}

Uint8List _encodeUnderLimit(img.Image source, int maxBytes) {
  var current = source;
  Uint8List best = Uint8List.fromList(img.encodeJpg(current, quality: 82));
  if (best.length <= maxBytes) return best;

  for (var round = 0; round < 5; round++) {
    // بحث ثنائي سريع لأعلى جودة تحافظ على الحجم تحت الحد المطلوب.
    var low = 20;
    var high = 82;
    Uint8List? fit;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      final candidate = Uint8List.fromList(img.encodeJpg(current, quality: mid));
      if (candidate.length <= maxBytes) {
        fit = candidate;
        low = mid + 1;
      } else {
        best = candidate;
        high = mid - 1;
      }
    }
    if (fit != null) return fit;

    // لو حتى أقل جودة ما زالت أكبر من الحد، نصغّر الأبعاد تدريجيًا.
    final nextW = (current.width * 0.78).round().clamp(320, current.width);
    final nextH = (current.height * 0.78).round().clamp(320, current.height);
    if (nextW == current.width && nextH == current.height) break;
    current = img.copyResize(current, width: nextW, height: nextH, interpolation: img.Interpolation.average);
  }
  return best;
}

Uint8List _compressSync(CompressRequest req) {
  final decoded = img.decodeImage(req.bytes);
  if (decoded == null) return req.bytes;
  final prepared = _prepare(decoded, enhance: req.enhanceDocument, maxSide: req.maxSide);
  return _encodeUnderLimit(prepared, req.maxBytes);
}

Uint8List _mergeDualSync(DualMergeRequest req) {
  final frontRaw = img.decodeImage(req.frontBytes);
  final backRaw = img.decodeImage(req.backBytes);
  if (frontRaw == null || backRaw == null) {
    return req.frontBytes;
  }
  final front = _prepare(frontRaw, enhance: req.enhanceDocument, maxSide: 1200);
  final back = _prepare(backRaw, enhance: req.enhanceDocument, maxSide: 1200);

  const pad = 28;
  final canvasW = (front.width > back.width ? front.width : back.width) + pad * 2;
  final canvasH = front.height + back.height + pad * 3;
  final canvas = img.Image(width: canvasW, height: canvasH);
  img.fill(canvas, color: img.ColorRgb8(255, 255, 255));

  final fx = (canvasW - front.width) ~/ 2;
  final bx = (canvasW - back.width) ~/ 2;
  img.compositeImage(canvas, front, dstX: fx, dstY: pad);
  img.compositeImage(canvas, back, dstX: bx, dstY: pad * 2 + front.height);

  return _encodeUnderLimit(canvas, req.maxBytes);
}

/// ضغط حقيقي للصور (JPEG) داخل Isolate حتى لا تهنج الواجهة.
class DocCompressor {
  DocCompressor._();

  /// الحد الافتراضي للرفع الآمن أقل من 500 ك.ب (نستهدف 480 ك.ب كهامش أمان).
  static const int safe500Kb = 480 * 1024;

  static Future<Uint8List> compressToLimit({
    required Uint8List bytes,
    int maxBytes = safe500Kb,
    bool enhanceDocument = false,
    int maxSide = 1600,
  }) =>
      compute(
        _compressSync,
        CompressRequest(
          bytes: bytes,
          maxBytes: maxBytes,
          enhanceDocument: enhanceDocument,
          maxSide: maxSide,
        ),
      );

  /// دمج وجه وظهر البطاقة (أو صورتين) في صورة واحدة مضغوطة أقل من الحد المطلوب.
  static Future<Uint8List> mergeTwoVertical({
    required Uint8List frontBytes,
    required Uint8List backBytes,
    int maxBytes = safe500Kb,
    bool enhanceDocument = false,
  }) =>
      compute(
        _mergeDualSync,
        DualMergeRequest(
          frontBytes: frontBytes,
          backBytes: backBytes,
          maxBytes: maxBytes,
          enhanceDocument: enhanceDocument,
        ),
      );
}
