/// Pattern of an asset's `qrToken`; kept identical to `firestore.rules`.
final RegExp qrTokenPattern = RegExp(r'^[A-Za-z0-9_-]{22,64}$');

/// Prefix of the URL printed in asset QR labels.
const qrLabelPrefix = 'fieldproof://asset/';

/// Reads the token from what a QR scan (or a technician typing the code
/// printed under the label) produced.
///
/// Accepts the bare token or the label URL `fieldproof://asset/<token>`,
/// with surrounding whitespace. Returns null for anything else, including a
/// serial number, so a label cannot be faked from the serial plate.
String? parseQrPayload(String raw) {
  var text = raw.trim();
  if (text.toLowerCase().startsWith(qrLabelPrefix)) {
    text = text.substring(qrLabelPrefix.length);
  }
  return qrTokenPattern.hasMatch(text) ? text : null;
}

/// An asset as the mobile app reads it: `orgs/{orgId}/assets/{assetId}`.
final class AssetRecord {
  const AssetRecord({
    required this.id,
    required this.siteId,
    required this.type,
    required this.serial,
    required this.qrToken,
  });

  /// Reads a stored asset. Returns null if a field is missing or malformed,
  /// so one bad document never breaks the whole cached list.
  static AssetRecord? fromMap(String id, Map<String, Object?> data) {
    final siteId = data['siteId'];
    final type = data['type'];
    final serial = data['serial'];
    final qrToken = data['qrToken'];
    if (siteId is! String ||
        type is! String ||
        serial is! String ||
        qrToken is! String) {
      return null;
    }
    return AssetRecord(
      id: id,
      siteId: siteId,
      type: type,
      serial: serial,
      qrToken: qrToken,
    );
  }

  final String id;
  final String siteId;

  /// Asset type, e.g. `fire_extinguisher`; matches a template's `assetType`.
  final String type;
  final String serial;
  final String qrToken;

  /// The type in words: `fire_extinguisher` → `Fire extinguisher`.
  String get typeLabel {
    final words = type.replaceAll('_', ' ').trim();
    return words.isEmpty
        ? type
        : '${words[0].toUpperCase()}${words.substring(1)}';
  }
}

/// Outcome of looking up a scanned code.
sealed class QrLookupResult {
  const QrLookupResult();
}

/// The code is not a FieldProof asset label.
final class QrNotALabel extends QrLookupResult {
  const QrNotALabel();
}

/// A well-formed token that no cached asset of the org carries.
final class QrUnknownAsset extends QrLookupResult {
  const QrUnknownAsset(this.token);

  final String token;
}

/// The asset carrying the token.
final class QrFound extends QrLookupResult {
  const QrFound(this.asset);

  final AssetRecord asset;
}

/// Resolves QR tokens against the org's assets.
///
/// Built from the asset list the app keeps in Firestore's offline cache, so
/// a scan works without a connection. Tokens are compared exactly (they are
/// case-sensitive random strings).
final class AssetIndex {
  AssetIndex(Iterable<AssetRecord> assets)
    : _byToken = {for (final asset in assets) asset.qrToken: asset},
      _byId = {for (final asset in assets) asset.id: asset};

  final Map<String, AssetRecord> _byToken;
  final Map<String, AssetRecord> _byId;

  int get length => _byId.length;

  AssetRecord? byId(String id) => _byId[id];

  QrLookupResult lookup(String raw) {
    final token = parseQrPayload(raw);
    if (token == null) return const QrNotALabel();
    final asset = _byToken[token];
    return asset == null ? QrUnknownAsset(token) : QrFound(asset);
  }
}
