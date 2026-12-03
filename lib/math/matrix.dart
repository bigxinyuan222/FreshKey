typedef Matrix = List<List<double>>;

Matrix zeros(int rows, int cols) =>
    List<Matrix>.generate(rows, (_) => List<double>.filled(cols, 0.0));

Matrix clone(Matrix a) =>
    List<Matrix>.generate(a.length, (i) => List<double>.from(a[i]));

Matrix matMul(Matrix a, Matrix b) {
  final n = a.length;
  final m = b.length;
  final p = b[0].length;
  final out = zeros(n, p);
  for (var i = 0; i < n; i++) {
    final ai = a[i];
    for (var k = 0; k < m; k++) {
      final aik = ai[k];
      if (aik == 0) continue;
      final bk = b[k];
      for (var j = 0; j < p; j++) {
        out[i][j] += aik * bk[j];
      }
    }
  }
  return out;
}

Matrix transpose(Matrix a) {
  final out = zeros(a[0].length, a.length);
  for (var i = 0; i < a.length; i++) {
    for (var j = 0; j < a[0].length; j++) {
      out[j][i] = a[i][j];
    }
  }
  return out;
}

Matrix matAdd(Matrix a, Matrix b) {
  final out = zeros(a.length, a[0].length);
  for (var i = 0; i < a.length; i++) {
    for (var j = 0; j < a[0].length; j++) {
      out[i][j] = a[i][j] + b[i][j];
    }
  }
  return out;
}

Matrix matSub(Matrix a, Matrix b) {
  final out = zeros(a.length, a[0].length);
  for (var i = 0; i < a.length; i++) {
    for (var j = 0; j < a[0].length; j++) {
      out[i][j] = a[i][j] - b[i][j];
    }
  }
  return out;
}
