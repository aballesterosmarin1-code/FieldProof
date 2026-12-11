import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_console/app.dart';
import 'package:fieldproof_console/conflicts/conflict_repository.dart';
import 'package:fieldproof_console/photos/photo_gallery_page.dart';
import 'package:fieldproof_console/photos/photo_repository.dart';
import 'package:fieldproof_console/review/review_repository.dart';
import 'package:fieldproof_console/templates/template_repository.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_conflict_repository.dart';
import 'support/fake_review_repository.dart';
import 'support/fake_photo_repository.dart';
import 'support/fake_template_repository.dart';

const _supervisor = ActiveSession(
  uid: 'u-priya',
  email: 'priya.supervisor@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: Role.supervisor),
);

final _inspection = InspectionSummary(
  inspectionId: 'insp_1',
  assetId: 'acme-asset-007',
  templateId: 'extinguisher-quarterly',
  templateVersion: 1,
  status: 'in_progress',
  assignees: const ['luis', 'mara'],
  dueAt: DateTime.utc(2026, 12, 12, 16),
);

/// A 1×1 PNG, enough for `Image.memory` to decode.
final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/'
  'PchI7wAAAABJRU5ErkJggg==',
);

PhotoRecord _accepted(String id, String questionId, String by) => PhotoRecord(
  photoId: id,
  status: PhotoRecordStatus.accepted,
  questionId: questionId,
  uploadedBy: by,
  uploadedAt: DateTime.utc(2026, 12, 11, 9, 4),
  processedAt: DateTime.utc(2026, 12, 11, 9, 4, 3),
  photoPath: 'orgs/acme/inspections/insp_1/photos/$id/photo.jpg',
  thumbPath: 'orgs/acme/inspections/insp_1/photos/$id/thumb.jpg',
  width: 2048,
  height: 1536,
  sha256: 'ab' * 32,
);

PhotoRecord _refused(String id, String? questionId, String reason) =>
    PhotoRecord(
      photoId: id,
      status: PhotoRecordStatus.rejected,
      questionId: questionId,
      uploadedBy: questionId == null ? null : 'mara',
      uploadedAt: DateTime.utc(2026, 12, 11, 9, 10),
      processedAt: DateTime.utc(2026, 12, 11, 9, 10, 2),
      reason: PhotoRejectionReason.fromWire(reason),
    );

Future<FakePhotoRepository> _pump(WidgetTester tester) async {
  final photos = FakePhotoRepository()..inspections.add(_inspection);
  final templates = FakeTemplateRepository()
    ..seed(
      'acme',
      jsonDecode(
        File(
          '../../fixtures/scoring-golden/templates/'
          'extinguisher-quarterly-v1.json',
        ).readAsStringSync(),
      ) as Map<String, Object?>,
    );
  tester.view.physicalSize = const Size(1280, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(
          FakeAuthGateway(initial: _supervisor),
        ),
        reviewRepositoryProvider.overrideWithValue(FakeReviewRepository()),
        conflictRepositoryProvider.overrideWithValue(FakeConflictRepository()),
        photoRepositoryProvider.overrideWithValue(photos),
        templateRepositoryProvider.overrideWithValue(templates),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
  await tester.pumpAndSettle();
  return photos;
}

Future<void> _openGallery(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(OutlinedButton, 'Photos'));
  await tester.pumpAndSettle();
}

void main() {
  test('formats statuses and UTC times for the console', () {
    expect(inspectionStatusLabel('in_progress'), 'In progress');
    expect(inspectionStatusLabel('later_status'), 'later_status');
    expect(
      formatUtc(DateTime.parse('2026-12-11T10:04:00+01:00')),
      '2026-12-11 09:04 UTC',
    );
    expect(formatUtc(null), 'unknown time');
  });

  testWidgets('lists inspections with a Photos button', (tester) async {
    await _pump(tester);
    final row = find.byKey(const ValueKey('inspection-insp_1'));
    expect(row, findsOneWidget);
    expect(
      find.descendant(
        of: row,
        matching: find.text(
          'In progress · due 2026-12-12 16:00 UTC · luis, mara',
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('an inspection without photos says so', (tester) async {
    await _pump(tester);
    await _openGallery(tester);
    expect(find.text('Photos · Asset acme-asset-007'), findsOneWidget);
    expect(
      find.text('No photos have been uploaded for this inspection yet.'),
      findsOneWidget,
    );
  });

  testWidgets('groups photos by question and explains refusals', (
    tester,
  ) async {
    final photos = await _pump(tester);
    final first = _accepted(
      '01JFPH0T0000000000000000A1',
      'seal_condition',
      'luis',
    );
    photos.images[first.thumbPath!] = Uint8List.fromList(_pixel);
    photos.images[first.photoPath!] = Uint8List.fromList(_pixel);
    photos.setPhotos('insp_1', [
      _refused('01JFPH0T0000000000000000A3', 'seal_condition', 'not_jpeg'),
      first,
      _accepted('01JFPH0T0000000000000000A2', 'seal_condition', 'mara'),
      _refused('01JFPH0T0000000000000000A4', null, 'bad_metadata'),
    ]);
    await _openGallery(tester);

    expect(find.text('2 accepted · 2 refused'), findsOneWidget);
    // The template's prompt names the group; untrusted uploads come last.
    final template = TemplateVersion.fromJson(
      jsonDecode(
        File(
          '../../fixtures/scoring-golden/templates/'
          'extinguisher-quarterly-v1.json',
        ).readAsStringSync(),
      ) as Map<String, Object?>,
    );
    expect(
      find.text(template.question('seal_condition')!.prompt),
      findsOneWidget,
    );
    expect(find.text('Other uploads'), findsOneWidget);
    expect(find.text('The file was not a JPEG photo.'), findsOneWidget);
    expect(
      find.text('The upload did not say which question it belongs to.'),
      findsOneWidget,
    );
    expect(find.text('luis · 2026-12-11 09:04 UTC'), findsOneWidget);
    expect(find.text('Thumbnail unavailable'), findsOneWidget);
    // Oldest photo first inside the group.
    final ids = [
      for (final e in find.byType(SizedBox).evaluate())
        if (e.widget.key case ValueKey<String>(:final value)
            when value.startsWith('photo-01'))
          value,
    ];
    expect(ids, [
      'photo-01JFPH0T0000000000000000A1',
      'photo-01JFPH0T0000000000000000A2',
      'photo-01JFPH0T0000000000000000A3',
      'photo-01JFPH0T0000000000000000A4',
    ]);

    await tester.tap(find.byType(InkWell).first);
    await tester.pumpAndSettle();
    expect(find.text('2048 × 1536 px'), findsOneWidget);
    expect(photos.loaded, contains(first.photoPath));
    expect(find.textContaining('SHA-256 ${'ab' * 32}'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('2048 × 1536 px'), findsNothing);
  });
}
