import 'dart:math' as math;
import 'dart:typed_data';

/// Pure-Dart 40-MFCC + delta summary feature extractor (160-d).
///
/// Matches `ml/autosense_ml/export_app_model.py` (`portable_mfcc_stats`)
/// 1:1 so on-device inference produces identical features to Python training.
class MfccExtractor {
  MfccExtractor({
    this.sampleRate = 16000,
    this.nFft = 1024,
    this.hopLength = 320,
    this.nMels = 64,
    this.nMfcc = 40,
    this.deltaWidth = 9,
  }) : assert((nFft & (nFft - 1)) == 0, 'nFft must be a power of 2') {
    _hann = _buildHann(nFft);
    _melFilterbank = _buildMelFilterbank(sampleRate, nFft, nMels);
    _dct = _buildDctMatrix(nMfcc, nMels);
    _bitRev = _buildBitReversal(nFft);
    _cosTable = Float64List(nFft ~/ 2);
    _sinTable = Float64List(nFft ~/ 2);
    for (var i = 0; i < nFft ~/ 2; i++) {
      final angle = -2.0 * math.pi * i / nFft;
      _cosTable[i] = math.cos(angle);
      _sinTable[i] = math.sin(angle);
    }
  }

  final int sampleRate;
  final int nFft;
  final int hopLength;
  final int nMels;
  final int nMfcc;
  final int deltaWidth;

  late final Float64List _hann;
  late final List<Float64List> _melFilterbank;
  late final List<Float64List> _dct;
  late final Int32List _bitRev;
  late final Float64List _cosTable;
  late final Float64List _sinTable;

  /// Extracts a 160-d vector: [mean(40 MFCC), mean(40 delta), std(40 MFCC), std(40 delta)].
  Float64List extract(Float32List samples) {
    final sigLen = math.max(samples.length, nFft);
    final sig = Float64List(sigLen);
    for (var i = 0; i < samples.length; i++) {
      sig[i] = samples[i];
    }

    final nFrames = 1 + (sigLen - nFft) ~/ hopLength;
    final nBins = nFft ~/ 2 + 1;
    final re = Float64List(nFft);
    final im = Float64List(nFft);
    final power = Float64List(nBins);
    final logMel = Float64List(nMels);

    final mfccFrames = List<Float64List>.generate(nFrames, (_) => Float64List(nMfcc));

    for (var f = 0; f < nFrames; f++) {
      final offset = f * hopLength;
      for (var i = 0; i < nFft; i++) {
        re[i] = sig[offset + i] * _hann[i];
        im[i] = 0.0;
      }
      _fft(re, im);

      for (var b = 0; b < nBins; b++) {
        power[b] = re[b] * re[b] + im[b] * im[b];
      }

      for (var m = 0; m < nMels; m++) {
        final weights = _melFilterbank[m];
        var sum = 0.0;
        for (var b = 0; b < nBins; b++) {
          final w = weights[b];
          if (w != 0.0) sum += power[b] * w;
        }
        logMel[m] = math.log(sum + 1e-10);
      }

      final frameMfcc = mfccFrames[f];
      for (var k = 0; k < nMfcc; k++) {
        final row = _dct[k];
        var sum = 0.0;
        for (var m = 0; m < nMels; m++) {
          sum += logMel[m] * row[m];
        }
        frameMfcc[k] = sum;
      }
    }

    // First-order delta via linear regression (edge-padded)
    final half = nFrames >= deltaWidth ? (deltaWidth - 1) ~/ 2 : 1;
    var denom = 0.0;
    for (var n = 1; n <= half; n++) {
      denom += 2.0 * n * n;
    }

    final deltaFrames = List<Float64List>.generate(nFrames, (_) => Float64List(nMfcc));
    for (var f = 0; f < nFrames; f++) {
      final dFrame = deltaFrames[f];
      for (var n = 1; n <= half; n++) {
        final next = mfccFrames[(f + n).clamp(0, nFrames - 1)];
        final prev = mfccFrames[(f - n).clamp(0, nFrames - 1)];
        for (var k = 0; k < nMfcc; k++) {
          dFrame[k] += n * (next[k] - prev[k]);
        }
      }
      for (var k = 0; k < nMfcc; k++) {
        dFrame[k] /= denom;
      }
    }

    final dim = nMfcc * 2;
    final out = Float64List(dim * 2);

    // Mean
    for (var f = 0; f < nFrames; f++) {
      final m = mfccFrames[f];
      final d = deltaFrames[f];
      for (var k = 0; k < nMfcc; k++) {
        out[k] += m[k];
        out[nMfcc + k] += d[k];
      }
    }
    for (var i = 0; i < dim; i++) {
      out[i] /= nFrames;
    }

    // Standard deviation (ddof = 0)
    for (var f = 0; f < nFrames; f++) {
      final m = mfccFrames[f];
      final d = deltaFrames[f];
      for (var k = 0; k < nMfcc; k++) {
        final dm = m[k] - out[k];
        final dd = d[k] - out[nMfcc + k];
        out[dim + k] += dm * dm;
        out[dim + nMfcc + k] += dd * dd;
      }
    }
    for (var i = 0; i < dim; i++) {
      out[dim + i] = math.sqrt(out[dim + i] / nFrames);
    }

    return out;
  }

  void _fft(Float64List re, Float64List im) {
    final n = nFft;
    for (var i = 0; i < n; i++) {
      final j = _bitRev[i];
      if (j > i) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }
    for (var size = 2; size <= n; size <<= 1) {
      final halfSize = size >> 1;
      final tableStep = n ~/ size;
      for (var i = 0; i < n; i += size) {
        var k = 0;
        for (var j = i; j < i + halfSize; j++) {
          final l = j + halfSize;
          final cos = _cosTable[k];
          final sin = _sinTable[k];
          final tpre = re[l] * cos - im[l] * sin;
          final tpim = re[l] * sin + im[l] * cos;
          re[l] = re[j] - tpre;
          im[l] = im[j] - tpim;
          re[j] += tpre;
          im[j] += tpim;
          k += tableStep;
        }
      }
    }
  }

  static Float64List _buildHann(int n) {
    final w = Float64List(n);
    for (var i = 0; i < n; i++) {
      w[i] = 0.5 - 0.5 * math.cos(2.0 * math.pi * i / n);
    }
    return w;
  }

  static Int32List _buildBitReversal(int n) {
    final bits = (math.log(n) / math.ln2).round();
    final rev = Int32List(n);
    for (var i = 0; i < n; i++) {
      var x = i;
      var y = 0;
      for (var b = 0; b < bits; b++) {
        y = (y << 1) | (x & 1);
        x >>= 1;
      }
      rev[i] = y;
    }
    return rev;
  }

  static double _hzToMel(double hz) => 2595.0 * (math.log(1.0 + hz / 700.0) / math.ln10);
  static double _melToHz(double mel) => 700.0 * (math.pow(10.0, mel / 2595.0) - 1.0);

  static List<Float64List> _buildMelFilterbank(int sr, int nFft, int nMels) {
    final nBins = nFft ~/ 2 + 1;
    final melMin = _hzToMel(0.0);
    final melMax = _hzToMel(sr / 2.0);
    final hzPts = List<double>.generate(nMels + 2, (i) {
      final mel = melMin + (melMax - melMin) * i / (nMels + 1);
      return _melToHz(mel);
    });
    final binFreqs = List<double>.generate(nBins, (b) => (sr / 2.0) * b / (nBins - 1));

    return List<Float64List>.generate(nMels, (m) {
      final row = Float64List(nBins);
      final left = hzPts[m];
      final center = hzPts[m + 1];
      final right = hzPts[m + 2];
      for (var b = 0; b < nBins; b++) {
        final f = binFreqs[b];
        if (center > left && f >= left && f <= center) {
          row[b] = (f - left) / (center - left);
        } else if (right > center && f > center && f <= right) {
          row[b] = (right - f) / (right - center);
        }
      }
      return row;
    });
  }

  static List<Float64List> _buildDctMatrix(int nMfcc, int nMels) {
    final s0 = math.sqrt(1.0 / nMels);
    final sk = math.sqrt(2.0 / nMels);
    return List<Float64List>.generate(nMfcc, (k) {
      final row = Float64List(nMels);
      final scale = k == 0 ? s0 : sk;
      for (var n = 0; n < nMels; n++) {
        row[n] = scale * math.cos(math.pi * k * (2 * n + 1) / (2 * nMels));
      }
      return row;
    });
  }
}
