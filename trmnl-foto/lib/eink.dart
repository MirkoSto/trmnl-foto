// Obrada slike za TRMNL 7.5" (800x480, 4 nijanse sive).
// Ista logika kao img2header.py: isecanje/uklapanje, izoštravanje,
// autokontrast, Atkinson dithering, pakovanje 4 bita po pikselu.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

const int panelW = 800;
const int panelH = 480;
const int imageBytes = panelW * panelH ~/ 2; // 192000
const List<int> levels = [0, 85, 170, 255]; // crna, tamnosiva, svetlosiva, bela

enum FitMode { crop, pad }

enum DitherMode { atkinson, floydSteinberg, none }

class EinkParams {
  final Uint8List sourceBytes;
  final FitMode fit;
  final DitherMode dither;
  final bool sharpen;
  final int white;
  final int black;

  const EinkParams({
    required this.sourceBytes,
    this.fit = FitMode.crop,
    this.dither = DitherMode.atkinson,
    this.sharpen = true,
    this.white = 248,
    this.black = 12,
  });
}

class EinkResult {
  /// 192000 bajtova za ploču (800x480, levi piksel u bitovima 7..4, 0=crno 3=belo)
  final Uint8List packed;

  /// PNG pregled u tonovima e-ink panela, u orijentaciji fotografije
  final Uint8List previewPng;
  final bool portrait;

  const EinkResult(this.packed, this.previewPng, this.portrait);
}

/// Pokreće se u pozadinskom izolatu (compute), da UI ne zastaje.
EinkResult processImage(EinkParams p) {
  final decoded = img.decodeImage(p.sourceBytes);
  if (decoded == null) {
    throw const FormatException('Ne mogu da pročitam sliku');
  }
  final src = img.bakeOrientation(decoded);

  final portrait = src.height > src.width;
  final tw = portrait ? panelH : panelW;
  final th = portrait ? panelW : panelH;

  // 1. Uklapanje u ekran -> sivi bafer tw x th
  Float64List g = _fitToGray(src, tw, th, p.fit);

  // 2. Izoštravanje (smanjivanje omekša ivice)
  if (p.sharpen) g = _unsharp(g, tw, th, 1.2);

  // 3. Autokontrast + skoro belo -> belo, skoro crno -> crno
  _tones(g, p.white, p.black);

  // 4. Dithering na 4 nivoa -> indeksi 0..3
  final Uint8List idx = switch (p.dither) {
    DitherMode.atkinson => _atkinson(g, tw, th),
    DitherMode.floydSteinberg => _floydSteinberg(g, tw, th),
    DitherMode.none => _quantize(g),
  };

  // 5. Pregled (u orijentaciji fotografije)
  final preview = _previewPng(idx, tw, th);

  // 6. Za ploču: uspravnu sliku rotiramo 90° suprotno od kazaljke -> 800x480
  final dev = portrait ? _rotateCcw(idx, tw, th) : idx;

  // 7. Pakovanje: 2 piksela u bajtu, levi u gornjim bitovima
  final packed = Uint8List(imageBytes);
  for (var i = 0, j = 0; i < packed.length; i++, j += 2) {
    packed[i] = (dev[j] << 4) | dev[j + 1];
  }
  return EinkResult(packed, preview, portrait);
}

Float64List _fitToGray(img.Image src, int tw, int th, FitMode fit) {
  final sx = tw / src.width, sy = th / src.height;
  final scale = fit == FitMode.crop ? math.max(sx, sy) : math.min(sx, sy);
  final rw = math.max(1, (src.width * scale).round());
  final rh = math.max(1, (src.height * scale).round());
  final resized = img.copyResize(src,
      width: rw, height: rh, interpolation: img.Interpolation.average);

  final out = Float64List(tw * th)..fillRange(0, tw * th, 255.0);
  final ox = ((tw - rw) / 2).floor(); // negativno kod isecanja
  final oy = ((th - rh) / 2).floor();
  for (var y = 0; y < th; y++) {
    final ry = y - oy;
    if (ry < 0 || ry >= rh) continue;
    for (var x = 0; x < tw; x++) {
      final rx = x - ox;
      if (rx < 0 || rx >= rw) continue;
      final px = resized.getPixel(rx, ry);
      out[y * tw + x] = 255.0 *
          (0.299 * px.rNormalized + 0.587 * px.gNormalized + 0.114 * px.bNormalized);
    }
  }
  return out;
}

Float64List _unsharp(Float64List g, int w, int h, double amount) {
  final out = Float64List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var sum = 0.0;
      var n = 0;
      for (var dy = -1; dy <= 1; dy++) {
        final yy = y + dy;
        if (yy < 0 || yy >= h) continue;
        for (var dx = -1; dx <= 1; dx++) {
          final xx = x + dx;
          if (xx < 0 || xx >= w) continue;
          sum += g[yy * w + xx];
          n++;
        }
      }
      final v = g[y * w + x];
      out[y * w + x] = (v + amount * (v - sum / n)).clamp(0.0, 255.0);
    }
  }
  return out;
}

void _tones(Float64List g, int white, int black) {
  // autokontrast sa odsecanjem 1% sa obe strane
  final hist = List<int>.filled(256, 0);
  for (final v in g) {
    hist[v.round().clamp(0, 255)]++;
  }
  final cut = g.length ~/ 100;
  var lo = 0, acc = 0;
  while (lo < 255 && acc + hist[lo] <= cut) {
    acc += hist[lo];
    lo++;
  }
  var hi = 255;
  acc = 0;
  while (hi > 0 && acc + hist[hi] <= cut) {
    acc += hist[hi];
    hi--;
  }
  if (hi <= lo) {
    lo = 0;
    hi = 255;
  }
  final span = math.max(1, white - black);
  for (var i = 0; i < g.length; i++) {
    final v = ((g[i] - lo) * 255.0 / (hi - lo)).clamp(0.0, 255.0);
    g[i] = v <= black
        ? 0.0
        : v >= white
            ? 255.0
            : (v - black) * 255.0 / span;
  }
}

Uint8List _quantize(Float64List g) {
  final out = Uint8List(g.length);
  for (var i = 0; i < g.length; i++) {
    out[i] = _nearest(g[i]);
  }
  return out;
}

int _nearest(double v) => v < 42.5 ? 0 : v < 127.5 ? 1 : v < 212.5 ? 2 : 3;

Uint8List _atkinson(Float64List g, int w, int h) {
  final px = Float64List.fromList(g);
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      final q = _nearest(px[i]);
      out[i] = q;
      final e = (px[i] - levels[q]) / 8.0;
      if (x + 1 < w) px[i + 1] += e;
      if (x + 2 < w) px[i + 2] += e;
      if (y + 1 < h) {
        final j = i + w;
        if (x > 0) px[j - 1] += e;
        px[j] += e;
        if (x + 1 < w) px[j + 1] += e;
        if (y + 2 < h) px[j + w] += e;
      }
    }
  }
  return out;
}

Uint8List _floydSteinberg(Float64List g, int w, int h) {
  final px = Float64List.fromList(g);
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      final q = _nearest(px[i]);
      out[i] = q;
      final e = px[i] - levels[q];
      if (x + 1 < w) px[i + 1] += e * 7 / 16;
      if (y + 1 < h) {
        if (x > 0) px[i + w - 1] += e * 3 / 16;
        px[i + w] += e * 5 / 16;
        if (x + 1 < w) px[i + w + 1] += e * 1 / 16;
      }
    }
  }
  return out;
}

/// Rotacija 90° suprotno od kazaljke (kao PIL rotate(90, expand=True)).
Uint8List _rotateCcw(Uint8List src, int w, int h) {
  final nw = h, nh = w;
  final out = Uint8List(nw * nh);
  for (var y = 0; y < nh; y++) {
    for (var x = 0; x < nw; x++) {
      out[y * nw + x] = src[x * w + (w - 1 - y)];
    }
  }
  return out;
}

Uint8List _previewPng(Uint8List idx, int w, int h) {
  const ink = [38, 38, 42], paper = [214, 211, 202];
  final im = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final t = levels[idx[y * w + x]] / 255.0;
      im.setPixelRgb(
        x,
        y,
        (ink[0] + (paper[0] - ink[0]) * t).round(),
        (ink[1] + (paper[1] - ink[1]) * t).round(),
        (ink[2] + (paper[2] - ink[2]) * t).round(),
      );
    }
  }
  return Uint8List.fromList(img.encodePng(im));
}
