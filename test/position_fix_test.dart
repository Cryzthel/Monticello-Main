import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart' as geo;

import 'package:monticello_villas_app/core/location/position_fix.dart';

geo.Position _pos(double lat, double lng) => geo.Position(
      latitude: lat,
      longitude: lng,
      timestamp: DateTime.utc(2026, 12, 14),
      accuracy: 10,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

/// A geolocator that answers however a test needs it to.
class _Fake {
  _Fake({
    this.cached,
    this.medium,
    this.high,
    this.services = true,
    this.permission = geo.LocationPermission.whileInUse,
    this.cachedThrows = false,
  });

  final geo.Position? cached;
  final geo.Position? medium;
  final geo.Position? high;
  final bool services;
  final geo.LocationPermission permission;
  final bool cachedThrows;

  final List<geo.LocationAccuracy> asked = [];

  Future<geo.Position?> readCached() async {
    if (cachedThrows) throw Exception('no cache');
    return cached;
  }

  /// A stage with no answer HANGS, exactly as a real one does indoors: it is
  /// the timeout that must end it, not a null returned politely.
  Future<geo.Position> readCurrent({
    geo.LocationAccuracy desiredAccuracy = geo.LocationAccuracy.best,
  }) {
    asked.add(desiredAccuracy);
    final answer = desiredAccuracy == geo.LocationAccuracy.medium ? medium : high;
    if (answer == null) return Completer<geo.Position>().future;
    return Future.value(answer);
  }

  PositionFixFinder get finder => PositionFixFinder(
        cached: readCached,
        current: readCurrent,
        serviceEnabled: () async => services,
        permission: () async => permission,
        mediumBudget: const Duration(milliseconds: 40),
        highBudget: const Duration(milliseconds: 40),
      );
}

void main() {
  group('finding the resident without inventing a failure', () {
    test('the cached fix answers first, and asks the chip for nothing',
        () async {
      final fake = _Fake(cached: _pos(10.7, 122.5));
      final result = await fake.finder.find();

      expect(result.isFound, isTrue);
      expect(result.position?.latitude, 10.7);
      // The whole point of trying the cache first: no GPS, no waiting.
      expect(fake.asked, isEmpty);
    });

    test('network positioning answers when there is no cache', () async {
      final fake = _Fake(medium: _pos(10.76, 122.51));
      final result = await fake.finder.find();

      expect(result.isFound, isTrue);
      expect(fake.asked, [geo.LocationAccuracy.medium]);
    });

    test('GPS is asked only after the network stage comes up empty', () async {
      final fake = _Fake(high: _pos(10.77, 122.52));
      final result = await fake.finder.find();

      expect(result.isFound, isTrue);
      expect(result.position?.latitude, 10.77);
      expect(fake.asked,
          [geo.LocationAccuracy.medium, geo.LocationAccuracy.high]);
    });

    test(
        'a phone that simply has not acquired yet is SEARCHING, not a failure',
        () async {
      // THE BUG. Services on, permission granted, nothing to report yet —
      // which is an ordinary indoor cold start, and used to be reported to
      // the resident as "couldn't get your location", advising them to check
      // a setting that was already right.
      final fake = _Fake();
      final result = await fake.finder.find();

      expect(result.isFound, isFalse);
      expect(result.outcome, PositionFixOutcome.searching);
    });

    test('location switched off IS worth telling the resident about',
        () async {
      final result = await _Fake(services: false).finder.find();
      expect(result.outcome, PositionFixOutcome.unavailable);
    });

    test('permission not granted is unavailable, not searching', () async {
      final fake = _Fake(permission: geo.LocationPermission.denied);
      expect((await fake.finder.find()).outcome,
          PositionFixOutcome.unavailable);
    });

    test('a cache read that throws does not abort the later stages', () async {
      final fake = _Fake(cachedThrows: true, medium: _pos(10.5, 122.4));
      final result = await fake.finder.find();

      expect(result.isFound, isTrue);
      expect(result.position?.latitude, 10.5);
    });

    test('an unanswerable "why" errs towards searching, never towards blame',
        () async {
      final finder = PositionFixFinder(
        cached: () async => null,
        current: ({geo.LocationAccuracy desiredAccuracy = geo.LocationAccuracy.best}) =>
            Completer<geo.Position>().future,
        serviceEnabled: () async => throw Exception('plugin unavailable'),
        permission: () async => geo.LocationPermission.whileInUse,
        mediumBudget: const Duration(milliseconds: 40),
        highBudget: const Duration(milliseconds: 40),
      );

      expect((await finder.find()).outcome, PositionFixOutcome.searching);
    });
  });
}
