import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'scan_page.dart';

// ---------------------------------------------------------------------------
// كل المعالجة هنا بدون أي مكتبة جديدة (Dart خالص + حزمة image الموجودة أصلاً)
// وبتشتغل في Isolate منفصل عشان الواجهة ما تهنجش.
// ---------------------------------------------------------------------------

/// نتيجة تجهيز الصورة: صورة مصححة الاتجاه + أركان المستند المكتشفة تلقائياً
class ScanPrepared {
  final Uint8List bytes;
  final int width;
  final int height;
  final List<double> corners;

  const ScanPrepared({
    required this.bytes,
    required this.width,
    required this.height,
    required this.corners,
  });
}

/// نتيجة المعالجة النهائية للصفحة
class ScanResult {
  final Uint8List bytes;
  final int width;
  final int height;

  const ScanResult({
    required this.bytes,
    required this.width,
    required this.height,
  });
}

class ScanProcessParams {
  final Uint8List sourceBytes;
  final List<double> corners;
  final int filterIndex;
  final int turns;
  final int maxSide;

  const ScanProcessParams({
    required this.sourceBytes,
    required this.corners,
    required this.filterIndex,
    required this.turns,
    required this.maxSide,
  });
}

class ScanPdfParams {
  final List<Uint8List> pages;

  /// [عرض1, ارتفاع1, عرض2, ارتفاع2, ...]
  final List<int> sizes;

  const ScanPdfParams({required this.pages, required this.sizes});
}

const List<double> _insetCorners = [0.06, 0.06, 0.94, 0.06, 0.94, 0.94, 0.06, 0.94];

// ---------------------------------------------------------------------------
// أدوات مساعدة
// ---------------------------------------------------------------------------

int _lumaAt(img.Image image, int x, int y) {
  final p = image.getPixel(x, y);
  final r = p.r.toInt();
  if (image.numChannels < 3) return r;
  return (299 * r + 587 * p.g.toInt() + 114 * p.b.toInt()) ~/ 1000;
}

/// تحويل الصورة لمصفوفة RGB مسطحة (3 بايت لكل بيكسل)
Uint8List _toRgb(img.Image image) {
  final w = image.width;
  final h = image.height;
  final out = Uint8List(w * h * 3);
  final single = image.numChannels < 3;
  int i = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final p = image.getPixel(x, y);
      final r = p.r.toInt();
      out[i++] = r;
      out[i++] = single ? r : p.g.toInt();
      out[i++] = single ? r : p.b.toInt();
    }
  }
  return out;
}

Uint8List _lumaPlane(Uint8List rgb, int w, int h) {
  final n = w * h;
  final lum = Uint8List(n);
  for (int i = 0, j = 0; i < n; i++, j += 3) {
    lum[i] = (299 * rgb[j] + 587 * rgb[j + 1] + 114 * rgb[j + 2]) ~/ 1000;
  }
  return lum;
}

double _dist(double ax, double ay, double bx, double by) {
  final dx = ax - bx;
  final dy = ay - by;
  return math.sqrt(dx * dx + dy * dy);
}

/// مساحة الشكل الرباعي (بنسبة من مساحة الصورة)
double _quadArea(List<double> q) {
  double sum = 0;
  for (int i = 0; i < 4; i++) {
    final j = (i + 1) % 4;
    sum += q[i * 2] * q[j * 2 + 1] - q[j * 2] * q[i * 2 + 1];
  }
  return sum.abs() / 2;
}

int _otsu(Uint8List gray) {
  final hist = List<int>.filled(256, 0);
  for (final v in gray) {
    hist[v]++;
  }
  final total = gray.length;
  double sum = 0;
  for (int i = 0; i < 256; i++) {
    sum += i * hist[i];
  }
  double sumB = 0;
  int wB = 0;
  double maxVar = -1;
  int thr = 127;
  for (int t = 0; t < 256; t++) {
    wB += hist[t];
    if (wB == 0) continue;
    final wF = total - wB;
    if (wF == 0) break;
    sumB += t * hist[t];
    final mB = sumB / wB;
    final mF = (sum - sumB) / wF;
    final between = wB.toDouble() * wF * (mB - mF) * (mB - mF);
    if (between > maxVar) {
      maxVar = between;
      thr = t;
    }
  }
  return thr;
}

/// صورة تكاملية لحساب متوسط أي مستطيل بسرعة
Int32List _integral(Uint8List lum, int w, int h) {
  final stride = w + 1;
  final ii = Int32List(stride * (h + 1));
  for (int y = 0; y < h; y++) {
    int rowSum = 0;
    for (int x = 0; x < w; x++) {
      rowSum += lum[y * w + x];
      ii[(y + 1) * stride + (x + 1)] = ii[y * stride + (x + 1)] + rowSum;
    }
  }
  return ii;
}

double _boxMean(Int32List ii, int w, int h, int x, int y, int r) {
  final x1 = math.max(0, x - r);
  final y1 = math.max(0, y - r);
  final x2 = math.min(w, x + r + 1);
  final y2 = math.min(h, y + r + 1);
  final stride = w + 1;
  final sum = ii[y2 * stride + x2] - ii[y1 * stride + x2] - ii[y2 * stride + x1] + ii[y1 * stride + x1];
  return sum / ((x2 - x1) * (y2 - y1));
}

// ---------------------------------------------------------------------------
// 1) اكتشاف حواف المستند تلقائياً
//    الفكرة: الورقة غالباً أفتح من الخلفية. بنفصل الفاتح عن الغامق (Otsu)
//    وناخد أكبر منطقة فاتحة ونحدد أركانها الأربعة.
//    لو الاكتشاف مش مضمون بنرجع لحواف افتراضية والمستخدم يضبطها بإيده.
// ---------------------------------------------------------------------------
List<double> _detectCorners(img.Image image) {
  try {
    final iw = image.width;
    final ih = image.height;
    final longest = math.max(iw, ih);
    const target = 320;
    final scale = longest > target ? target / longest : 1.0;
    final sw = math.max(8, (iw * scale).round());
    final sh = math.max(8, (ih * scale).round());

    // تصغير بالمتوسط لرمادي صغير
    final gray = Uint8List(sw * sh);
    for (int sy = 0; sy < sh; sy++) {
      final y0 = (sy * ih / sh).floor();
      final y1 = math.max(y0 + 1, ((sy + 1) * ih / sh).floor());
      for (int sx = 0; sx < sw; sx++) {
        final x0 = (sx * iw / sw).floor();
        final x1 = math.max(x0 + 1, ((sx + 1) * iw / sw).floor());
        int sum = 0;
        for (int ky = 0; ky < 3; ky++) {
          final py = math.min(ih - 1, y0 + ((y1 - y0) * (ky + 0.5) / 3).floor());
          for (int kx = 0; kx < 3; kx++) {
            final px = math.min(iw - 1, x0 + ((x1 - x0) * (kx + 0.5) / 3).floor());
            sum += _lumaAt(image, px, py);
          }
        }
        gray[sy * sw + sx] = sum ~/ 9;
      }
    }

    final thr = _otsu(gray);
    final total = sw * sh;
    final visited = Uint8List(total);
    final stack = Int32List(total);

    int bestArea = 0;
    List<int>? bestExt;

    for (int start = 0; start < total; start++) {
      if (visited[start] == 1 || gray[start] <= thr) continue;

      int sp = 0;
      stack[sp++] = start;
      visited[start] = 1;
      int area = 0;

      int tlS = 1 << 30, tlX = 0, tlY = 0; // أقل x+y
      int brS = -(1 << 30), brX = 0, brY = 0; // أكبر x+y
      int trD = -(1 << 30), trX = 0, trY = 0; // أكبر x-y
      int blD = 1 << 30, blX = 0, blY = 0; // أقل x-y

      while (sp > 0) {
        final cur = stack[--sp];
        final cx = cur % sw;
        final cy = cur ~/ sw;
        area++;
        final s = cx + cy;
        final d = cx - cy;
        if (s < tlS) {
          tlS = s;
          tlX = cx;
          tlY = cy;
        }
        if (s > brS) {
          brS = s;
          brX = cx;
          brY = cy;
        }
        if (d > trD) {
          trD = d;
          trX = cx;
          trY = cy;
        }
        if (d < blD) {
          blD = d;
          blX = cx;
          blY = cy;
        }

        if (cx > 0) {
          final n = cur - 1;
          if (visited[n] == 0 && gray[n] > thr) {
            visited[n] = 1;
            stack[sp++] = n;
          }
        }
        if (cx < sw - 1) {
          final n = cur + 1;
          if (visited[n] == 0 && gray[n] > thr) {
            visited[n] = 1;
            stack[sp++] = n;
          }
        }
        if (cy > 0) {
          final n = cur - sw;
          if (visited[n] == 0 && gray[n] > thr) {
            visited[n] = 1;
            stack[sp++] = n;
          }
        }
        if (cy < sh - 1) {
          final n = cur + sw;
          if (visited[n] == 0 && gray[n] > thr) {
            visited[n] = 1;
            stack[sp++] = n;
          }
        }
      }

      if (area > bestArea) {
        bestArea = area;
        bestExt = [tlX, tlY, trX, trY, brX, brY, blX, blY];
      }
    }

    final ext = bestExt;
    if (ext == null) return _insetCorners;
    final ratio = bestArea / total;
    if (ratio < 0.15 || ratio > 0.97) return _insetCorners;

    final result = <double>[];
    for (int i = 0; i < 8; i += 2) {
      result.add(((ext[i] + 0.5) / sw).clamp(0.0, 1.0).toDouble());
      result.add(((ext[i + 1] + 0.5) / sh).clamp(0.0, 1.0).toDouble());
    }
    if (_quadArea(result) < 0.12) return _insetCorners;
    return result;
  } catch (_) {
    return _insetCorners;
  }
}

ScanPrepared _prepareInIsolate(Uint8List input) {
  final decoded = img.decodeImage(input);
  if (decoded == null) {
    throw Exception('فشل فك تشفير الصورة');
  }
  var image = img.bakeOrientation(decoded);

  const maxSide = 2000;
  final longest = math.max(image.width, image.height);
  if (longest > maxSide) {
    image = image.width >= image.height
        ? img.copyResize(image, width: maxSide)
        : img.copyResize(image, height: maxSide);
  }

  final corners = _detectCorners(image);
  final jpg = Uint8List.fromList(img.encodeJpg(image, quality: 92));
  return ScanPrepared(
    bytes: jpg,
    width: image.width,
    height: image.height,
    corners: corners,
  );
}

// ---------------------------------------------------------------------------
// 2) القص بتصحيح المنظور (تحويل رباعي -> مستطيل)
//    معادلات Heckbert لتحويل مربع الوحدة إلى أي شكل رباعي.
// ---------------------------------------------------------------------------
List<double> _squareToQuad(List<double> q) {
  final x0 = q[0], y0 = q[1];
  final x1 = q[2], y1 = q[3];
  final x2 = q[4], y2 = q[5];
  final x3 = q[6], y3 = q[7];

  final dx1 = x1 - x2;
  final dx2 = x3 - x2;
  final dx3 = x0 - x1 + x2 - x3;
  final dy1 = y1 - y2;
  final dy2 = y3 - y2;
  final dy3 = y0 - y1 + y2 - y3;

  double g = 0;
  double h = 0;
  if (dx3.abs() > 1e-9 || dy3.abs() > 1e-9) {
    final den = dx1 * dy2 - dx2 * dy1;
    if (den.abs() > 1e-9) {
      g = (dx3 * dy2 - dx2 * dy3) / den;
      h = (dx1 * dy3 - dx3 * dy1) / den;
    }
  }
  final a = x1 - x0 + g * x1;
  final b = x3 - x0 + h * x3;
  final c = x0;
  final d = y1 - y0 + g * y1;
  final e = y3 - y0 + h * y3;
  final f = y0;
  return [a, b, c, d, e, f, g, h];
}

Uint8List _warp(Uint8List src, int sw, int sh, List<double> m, int ow, int oh) {
  final out = Uint8List(ow * oh * 3);
  final a = m[0], b = m[1], c = m[2], d = m[3];
  final e = m[4], f = m[5], g = m[6], h = m[7];
  final maxX = sw - 1.0;
  final maxY = sh - 1.0;
  int o = 0;
  for (int oy = 0; oy < oh; oy++) {
    final v = (oy + 0.5) / oh;
    for (int ox = 0; ox < ow; ox++) {
      final u = (ox + 0.5) / ow;
      final den = g * u + h * v + 1.0;
      double sx = (a * u + b * v + c) / den - 0.5;
      double sy = (d * u + e * v + f) / den - 0.5;
      if (sx < 0) {
        sx = 0;
      } else if (sx > maxX) {
        sx = maxX;
      }
      if (sy < 0) {
        sy = 0;
      } else if (sy > maxY) {
        sy = maxY;
      }
      final ix = sx.floor();
      final iy = sy.floor();
      final ix1 = ix + 1 < sw ? ix + 1 : ix;
      final iy1 = iy + 1 < sh ? iy + 1 : iy;
      final tx = sx - ix;
      final ty = sy - iy;
      final i00 = (iy * sw + ix) * 3;
      final i10 = (iy * sw + ix1) * 3;
      final i01 = (iy1 * sw + ix) * 3;
      final i11 = (iy1 * sw + ix1) * 3;
      for (int k = 0; k < 3; k++) {
        final top = src[i00 + k] * (1 - tx) + src[i10 + k] * tx;
        final bot = src[i01 + k] * (1 - tx) + src[i11 + k] * tx;
        out[o++] = (top * (1 - ty) + bot * ty + 0.5).floor();
      }
    }
  }
  return out;
}

/// لفّ 90 درجة مع عقارب الساعة. الأبعاد الجديدة: العرض = h ، الارتفاع = w
Uint8List _rotate90(Uint8List src, int w, int h) {
  final out = Uint8List(src.length);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final from = (y * w + x) * 3;
      final nx = h - 1 - y;
      final ny = x;
      final to = (ny * h + nx) * 3;
      out[to] = src[from];
      out[to + 1] = src[from + 1];
      out[to + 2] = src[from + 2];
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 3) الفلاتر
// ---------------------------------------------------------------------------

/// "تلقائي": تعديل الإضاءة غير المتساوية (ظلال) + تبييض الورق + تعميق الحبر
void _applyAuto(Uint8List rgb, int w, int h) {
  final lum = _lumaPlane(rgb, w, h);
  final ii = _integral(lum, w, h);
  final r = math.max(12, math.min(w, h) ~/ 8);
  int i = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final bg = _boxMean(ii, w, h, x, y, r);
      double gain = 250.0 / math.max(bg, 60.0);
      if (gain < 1.0) gain = 1.0;
      if (gain > 3.0) gain = 3.0;
      for (int k = 0; k < 3; k++) {
        double v = rgb[i + k] * gain;
        // ضبط المستويات: ما تحت 20 يبقى أسود وما فوق 225 يبقى أبيض
        v = (v - 20) * 255 / 205;
        if (v < 0) v = 0;
        if (v > 255) v = 255;
        rgb[i + k] = v.round();
      }
      i += 3;
    }
  }
}

void _applyGray(Uint8List rgb, int w, int h) {
  final lum = _lumaPlane(rgb, w, h);
  final hist = List<int>.filled(256, 0);
  for (final v in lum) {
    hist[v]++;
  }
  final n = lum.length;
  int lo = 0;
  int hi = 255;
  int acc = 0;
  for (int t = 0; t < 256; t++) {
    acc += hist[t];
    if (acc >= n * 0.01) {
      lo = t;
      break;
    }
  }
  acc = 0;
  for (int t = 255; t >= 0; t--) {
    acc += hist[t];
    if (acc >= n * 0.01) {
      hi = t;
      break;
    }
  }
  if (hi - lo < 20) hi = math.min(255, lo + 20);
  final range = (hi - lo).toDouble();
  for (int p = 0, i = 0; p < n; p++, i += 3) {
    double v = (lum[p] - lo) * 255 / range;
    if (v < 0) v = 0;
    if (v > 255) v = 255;
    final iv = v.round();
    rgb[i] = iv;
    rgb[i + 1] = iv;
    rgb[i + 2] = iv;
  }
}

/// أبيض وأسود بعتبة تكيفية (بتفرق بين الحبر والورق حتى مع الظل)
void _applyBlackWhite(Uint8List rgb, int w, int h) {
  final lum = _lumaPlane(rgb, w, h);
  final ii = _integral(lum, w, h);
  final r = math.max(10, w ~/ 16);
  int i = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final mean = _boxMean(ii, w, h, x, y, r);
      final l = lum[y * w + x];
      final threshold = math.max(10.0, mean * 0.1);
      final v = (mean - l > threshold) ? 0 : 255;
      rgb[i] = v;
      rgb[i + 1] = v;
      rgb[i + 2] = v;
      i += 3;
    }
  }
}

ScanResult _processInIsolate(ScanProcessParams p) {
  final decoded = img.decodeImage(p.sourceBytes);
  if (decoded == null) {
    throw Exception('فشل فك تشفير الصورة');
  }
  final sw = decoded.width;
  final sh = decoded.height;
  final src = _toRgb(decoded);

  var c = p.corners;
  if (c.length != 8) c = _insetCorners;
  var px = <double>[
    c[0] * sw, c[1] * sh,
    c[2] * sw, c[3] * sh,
    c[4] * sw, c[5] * sh,
    c[6] * sw, c[7] * sh,
  ];

  double ow = math.max(_dist(px[0], px[1], px[2], px[3]), _dist(px[6], px[7], px[4], px[5]));
  double oh = math.max(_dist(px[0], px[1], px[6], px[7]), _dist(px[2], px[3], px[4], px[5]));
  if (ow < 16 || oh < 16) {
    // أركان غير صالحة -> الصورة كلها
    px = <double>[0, 0, sw.toDouble(), 0, sw.toDouble(), sh.toDouble(), 0, sh.toDouble()];
    ow = sw.toDouble();
    oh = sh.toDouble();
  }
  final longest = math.max(ow, oh);
  final scale = longest > p.maxSide ? p.maxSide / longest : 1.0;
  int w = math.max(16, (ow * scale).round());
  int h = math.max(16, (oh * scale).round());

  final m = _squareToQuad(px);
  var rgb = _warp(src, sw, sh, m, w, h);

  final turns = ((p.turns % 4) + 4) % 4;
  for (int t = 0; t < turns; t++) {
    rgb = _rotate90(rgb, w, h);
    final tmp = w;
    w = h;
    h = tmp;
  }

  final filterIdx = math.min(math.max(p.filterIndex, 0), ScanFilter.values.length - 1);
  final filter = ScanFilter.values[filterIdx];
  switch (filter) {
    case ScanFilter.original:
      break;
    case ScanFilter.auto:
      _applyAuto(rgb, w, h);
      break;
    case ScanFilter.gray:
      _applyGray(rgb, w, h);
      break;
    case ScanFilter.blackWhite:
      _applyBlackWhite(rgb, w, h);
      break;
  }

  final out = img.Image(width: w, height: h);
  int i = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      out.setPixelRgb(x, y, rgb[i], rgb[i + 1], rgb[i + 2]);
      i += 3;
    }
  }
  final jpg = Uint8List.fromList(img.encodeJpg(out, quality: 88));
  return ScanResult(bytes: jpg, width: w, height: h);
}

// ---------------------------------------------------------------------------
// 4) إنشاء ملف PDF من الصفحات (بدون خطوط ولا إنترنت، وبحجم صغير لأن الـ JPEG
//    بيتضمن زي ما هو من غير إعادة ضغط)
// ---------------------------------------------------------------------------
Future<Uint8List> _buildScanPdfInIsolate(ScanPdfParams params) async {
  final pdf = pw.Document();
  for (int i = 0; i < params.pages.length; i++) {
    final image = pw.MemoryImage(params.pages[i]);
    final w = params.sizes[i * 2];
    final h = params.sizes[i * 2 + 1];
    final landscape = w > h;
    pdf.addPage(
      pw.Page(
        pageFormat: landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
        margin: pw.EdgeInsets.zero,
        build: (context) => pw.Center(
          child: pw.Image(image, fit: pw.BoxFit.contain),
        ),
      ),
    );
  }
  return await pdf.save();
}

class ScannerService {
  /// الصورة كلها (بدون قص)
  static const List<double> fullCorners = [0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0];

  /// تجهيز صورة جديدة: تصحيح الاتجاه + تصغير + اكتشاف الحواف
  static Future<ScanPrepared> prepare(Uint8List bytes) {
    return compute(_prepareInIsolate, bytes);
  }

  /// قص + لف + فلتر
  static Future<ScanResult> process({
    required Uint8List sourceBytes,
    required List<double> corners,
    required ScanFilter filter,
    required int turns,
    int maxSide = 2000,
  }) {
    return compute(
      _processInIsolate,
      ScanProcessParams(
        sourceBytes: sourceBytes,
        corners: List<double>.from(corners),
        filterIndex: filter.index,
        turns: turns,
        maxSide: maxSide,
      ),
    );
  }

  static Future<Uint8List> buildPdf(List<ScanResult> pages) {
    final sizes = <int>[];
    for (final p in pages) {
      sizes.add(p.width);
      sizes.add(p.height);
    }
    return compute(
      _buildScanPdfInIsolate,
      ScanPdfParams(pages: pages.map((p) => p.bytes).toList(), sizes: sizes),
    );
  }
}
