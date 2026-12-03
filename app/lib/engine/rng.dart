// Deterministic mulberry32 PRNG matching src/engine/rng.ts bit-for-bit.

class Mulberry32 {
  int _a;

  Mulberry32(int seed) : _a = seed & 0xFFFFFFFF;

  static int _imul32(int x, int y) =>
      (x.toSigned(32) * y.toSigned(32)) & 0xFFFFFFFF;

  double next() {
    _a = (_a + 0x6D2B79F5) & 0xFFFFFFFF;
    var t = _imul32(_a ^ (_a >> 15), 1 | _a);
    t = ((t + _imul32(t ^ (t >> 7), 61 | t)) & 0xFFFFFFFF) ^ t;
    return ((t ^ (t >> 14)) & 0xFFFFFFFF) / 4294967296.0;
  }

  int nextInt(int maxExclusive) => (next() * maxExclusive).floor();

  List<T> shuffleInPlace<T>(List<T> list) {
    for (var i = list.length - 1; i > 0; i--) {
      final j = nextInt(i + 1);
      final tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
    return list;
  }
}
