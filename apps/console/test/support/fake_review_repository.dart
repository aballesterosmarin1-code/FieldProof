import 'dart:async';

import 'package:fieldproof_console/review/review_repository.dart';

/// In-memory [ReviewRepository]: [submitted] and [open] are what the two
/// Firestore queries would return; [emit] pushes a change.
final class FakeReviewRepository implements ReviewRepository {
  final List<ReviewItem> submitted = [];
  final List<ReviewItem> open = [];
  final _changes = StreamController<void>.broadcast();

  void emit() => _changes.add(null);

  Stream<List<ReviewItem>> _watch(List<ReviewItem> Function() read) async* {
    yield [...read()];
    await for (final _ in _changes.stream) {
      yield [...read()];
    }
  }

  @override
  Stream<List<ReviewItem>> watchSubmitted(String orgId) =>
      _watch(() => submitted);

  @override
  Stream<List<ReviewItem>> watchOpen(String orgId) => _watch(() => open);
}
