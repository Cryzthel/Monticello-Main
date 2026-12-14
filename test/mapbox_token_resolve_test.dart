import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:monticello_villas_app/core/config/map_constants.dart';

/// Proves the asset fallback actually loads a token, rather than trusting
/// that it would. The dart-define is absent in a test build, so this is the
/// exact path a `flutter run` with no flags takes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('resolveAccessToken reads the token from the bundled asset', () async {
    expect(MapConstants.hasMapboxToken, isFalse,
        reason: 'a test build carries no compiled token, so this starts from '
            'the same place a plain `flutter run` does');

    const fake = 'pk.testtokentesttokentesttoken0123456789';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (ByteData? message) async {
      final key = const StringCodec().decodeMessage(message);
      if (key == MapConstants.tokenAssetPath) {
        // Trailing newline on purpose: an editor-saved file has one, and the
        // real token must survive it.
        return ByteData.sublistView(
            Uint8List.fromList(utf8.encode('$fake\n')));
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', null);
    });

    await MapConstants.resolveAccessToken();

    expect(MapConstants.mapboxAccessToken, fake,
        reason: 'the trailing newline must be trimmed off');
    expect(MapConstants.hasMapboxToken, isTrue,
        reason: 'this is the whole point: a build with no dart-define still '
            'gets a token, so the maps draw');
  });
}
