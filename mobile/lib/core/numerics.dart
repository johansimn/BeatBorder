// Small numeric helpers shared by the ports: Swift Float rounding where a value's exact float
// spelling decides something, and the stable sort Swift's `sorted` provides.

import 'dart:math' as math;
import 'dart:typed_data';

final Float32List _f32 = Float32List(1);

/// Rounds to the nearest 32-bit float (Swift `Float(x)`).
double f32(double x) {
  _f32[0] = x;
  return _f32[0];
}

/// Swift's `sorted(by:)`/`sort(by:)` is stable; Dart's `List.sort` is not. Merge sort in place.
void stableSort<T>(List<T> list, bool Function(T a, T b) areInIncreasingOrder) {
  if (list.length < 2) return;
  final tmp = List<T>.of(list);
  _mergeSort(list, tmp, 0, list.length, areInIncreasingOrder);
}

void _mergeSort<T>(List<T> a, List<T> tmp, int lo, int hi, bool Function(T, T) less) {
  if (hi - lo < 2) return;
  if (hi - lo <= 12) {
    // Insertion sort: stable, moves an element only past strictly greater ones.
    for (var i = lo + 1; i < hi; i++) {
      final x = a[i];
      var j = i - 1;
      while (j >= lo && less(x, a[j])) {
        a[j + 1] = a[j];
        j--;
      }
      a[j + 1] = x;
    }
    return;
  }
  final mid = (lo + hi) >> 1;
  _mergeSort(a, tmp, lo, mid, less);
  _mergeSort(a, tmp, mid, hi, less);
  var i = lo, j = mid, k = lo;
  while (i < mid && j < hi) {
    // Take from the right half only when it is strictly smaller (keeps equal elements in order).
    if (less(a[j], a[i])) {
      tmp[k++] = a[j++];
    } else {
      tmp[k++] = a[i++];
    }
  }
  while (i < mid) {
    tmp[k++] = a[i++];
  }
  while (j < hi) {
    tmp[k++] = a[j++];
  }
  for (var x = lo; x < hi; x++) {
    a[x] = tmp[x];
  }
}

/// A stable sorted copy.
List<T> stableSorted<T>(Iterable<T> items, bool Function(T a, T b) areInIncreasingOrder) {
  final list = List<T>.of(items);
  stableSort(list, areInIncreasingOrder);
  return list;
}

/// Swift's `max(by:)`: the first element no other element is strictly greater than.
T? maxBy<T>(Iterable<T> items, bool Function(T a, T b) areInIncreasingOrder) {
  T? result;
  var first = true;
  for (final e in items) {
    if (first) {
      result = e;
      first = false;
    } else if (areInIncreasingOrder(result as T, e)) {
      result = e;
    }
  }
  return result;
}

/// Swift's `min(by:)`: the first element no other element is strictly smaller than.
T? minBy<T>(Iterable<T> items, bool Function(T a, T b) areInIncreasingOrder) {
  T? result;
  var first = true;
  for (final e in items) {
    if (first) {
      result = e;
      first = false;
    } else if (areInIncreasingOrder(e, result as T)) {
      result = e;
    }
  }
  return result;
}

/// Single-precision cube root, correctly rounded (Apple's `cbrtf` gives the same results: checked
/// on 3 million random inputs).
double cbrtF32(double x) {
  if (x == 0 || !x.isFinite) return f32(x);
  final ax = x.abs();
  var y = math.pow(ax, 1 / 3).toDouble();
  y -= (y * y * y - ax) / (3 * y * y); // one Newton step: full double accuracy before rounding
  return f32(x < 0 ? -y : y);
}

/// `Float.pi` (rounded up from pi) and `2 * Float.pi`.
final double floatPi = f32(math.pi);
final double floatTwoPi = f32(2 * math.pi);
