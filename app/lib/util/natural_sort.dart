/// Compares strings the way people expect: "Ch 2" < "Ch 10".
///
/// Splits both strings into runs of digits and non-digits and compares run by
/// run: digit runs by value, other runs as text (case ignored). Scans the
/// strings in place: sorting hundreds of page names calls this thousands of
/// times, so it builds no lists or regexes.
int compareNatural(String a, String b) {
  a = a.toLowerCase();
  b = b.toLowerCase();
  var i = 0, j = 0;
  while (i < a.length && j < b.length) {
    final aDigits = _isDigit(a.codeUnitAt(i)), bDigits = _isDigit(b.codeUnitAt(j));
    var ie = i + 1, je = j + 1;
    while (ie < a.length && _isDigit(a.codeUnitAt(ie)) == aDigits) {
      ie++;
    }
    while (je < b.length && _isDigit(b.codeUnitAt(je)) == bDigits) {
      je++;
    }
    final int c;
    if (aDigits && bDigits) {
      // Compare by value without parsing (numbers can be longer than an int):
      // drop leading zeros, then the longer number is bigger.
      var x = i, y = j;
      while (x < ie - 1 && a.codeUnitAt(x) == 0x30) {
        x++;
      }
      while (y < je - 1 && b.codeUnitAt(y) == 0x30) {
        y++;
      }
      c = ie - x != je - y ? (ie - x).compareTo(je - y) : _compareRuns(a, x, ie, b, y, je);
    } else {
      c = _compareRuns(a, i, ie, b, j, je);
    }
    if (c != 0) return c;
    i = ie;
    j = je;
  }
  // Equal so far: the one with runs left over is longer.
  return (i < a.length ? 1 : 0) - (j < b.length ? 1 : 0);
}

/// Same order as String.compareTo on the two substrings.
int _compareRuns(String a, int i, int ie, String b, int j, int je) {
  final n = (ie - i) < (je - j) ? ie - i : je - j;
  for (var k = 0; k < n; k++) {
    final c = a.codeUnitAt(i + k) - b.codeUnitAt(j + k);
    if (c != 0) return c;
  }
  return (ie - i).compareTo(je - j);
}

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;
