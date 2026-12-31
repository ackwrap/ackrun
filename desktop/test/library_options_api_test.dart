import 'package:ackwrap_desktop/library_options_api.dart';
import 'package:flutter_test/flutter_test.dart';

const _url = 'http://127.0.0.1:18080/sub?sig=fixture%2Ftoken';
const _secondUrl = 'https://127.0.0.1:18081/sub?sig=fixture%2ftwo';

void main() {
  test(
    'creates a subscription with backend schedule and timeout keys',
    () async {
      final api = LibraryOptionsApi((method, path, {query, body}) async {
        expect(method, 'POST');
        expect(path, ['subscriptions']);
        expect(query, isNull);
        expect(body, {
          'name': 'Fixture daily',
          'url': _secondUrl,
          'user_agent': 'Test agent/1.2',
          'sync_mode': 'daily',
          'sync_time': '06:45:09',
          'sync_weekday': 0,
          'sync_timeout_seconds': 120,
        });
        return {..._subscription, ...body!};
      });

      final startsSync = await api.saveSubscription(
        name: ' Fixture daily ',
        url: _secondUrl.replaceFirst('https', 'HTTPS'),
        options: const LibrarySubscriptionOptions(
          userAgent: 'Test agent/1.2',
          mode: SubscriptionSyncMode.daily,
          time: '06:45:09',
          day: 6,
          timeoutSeconds: 120,
        ),
      );
      expect(startsSync, isTrue);
    },
  );

  test(
    'edit preserves unchanged URL, legacy interval, and fresh expiry',
    () async {
      final methods = <String>[];
      final api = LibraryOptionsApi((method, path, {query, body}) async {
        methods.add(method);
        if (method == 'GET') {
          expect(path, ['subscriptions']);
          return [_subscription];
        }
        expect(method, 'PUT');
        expect(path, ['subscriptions', '12']);
        expect(body, {
          'name': 'Fixture edited',
          'url': _url,
          'user_agent': 'clash-meta/2.4.0',
          'sync_mode': 'off',
          'sync_time': '',
          'sync_weekday': 0,
          'sync_timeout_seconds': 60,
          'sync_interval_minutes': 45,
          'expire_at': 1791234567890,
        });
        return {..._subscription, ...body!};
      });

      expect(
        await api.saveSubscription(
          id: 12,
          name: 'Fixture edited',
          options: const LibrarySubscriptionOptions(time: 'unknown', day: 8),
        ),
        isFalse,
      );
      expect(methods, ['GET', 'PUT']);
    },
  );

  test(
    'only sends a changed URL after validating editable remote state',
    () async {
      final items = [
        {..._subscription, 'id': 7, 'url': 'manual://local'},
        {..._subscription, 'id': 8, 'sync_status': 'syncing'},
        _subscription,
      ];
      final mutations = <Map<String, Object?>>[];
      final api = LibraryOptionsApi((method, path, {query, body}) async {
        if (method == 'GET') return items;
        expect(method, 'PUT');
        expect(path, ['subscriptions', '12']);
        mutations.add(body!);
        return {..._subscription, ...body};
      });

      const options = LibrarySubscriptionOptions();
      for (final id in [7, 8, 72]) {
        await expectLater(
          api.saveSubscription(
            id: id,
            name: 'Fixture blocked',
            url: _secondUrl,
            options: options,
          ),
          throwsStateError,
        );
      }
      expect(mutations, isEmpty);
      expect(
        await api.saveSubscription(
          id: 12,
          name: 'Fixture changed',
          url: _secondUrl,
          options: options,
        ),
        isTrue,
      );
      expect(mutations.single['url'], _secondUrl);
    },
  );

  test(
    'validates time, weekday, and timeout without making requests',
    () async {
      final api = LibraryOptionsApi((method, path, {query, body}) async {
        fail('Invalid schedule made a request.');
      });
      for (final options in const [
        LibrarySubscriptionOptions(
          mode: SubscriptionSyncMode.daily,
          time: '24:00:00',
        ),
        LibrarySubscriptionOptions(
          mode: SubscriptionSyncMode.weekly,
          time: '01:02:03',
        ),
        LibrarySubscriptionOptions(
          mode: SubscriptionSyncMode.monthly,
          time: '01:02:03',
          day: 32,
        ),
        LibrarySubscriptionOptions(timeoutSeconds: 301),
        LibrarySubscriptionOptions(userAgent: 'test\r\nHeader: insert'),
      ]) {
        await expectLater(
          api.saveSubscription(
            name: 'Fixture invalid',
            url: _url,
            options: options,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'keeps facet counts independent and sends explicit boolean filters',
    () async {
      final api = LibraryOptionsApi((method, path, {query, body}) async {
        expect(method, 'GET');
        expect(body, isNull);
        if (path.length == 2) {
          expect(path, ['nodes', 'facets']);
          expect(query, isNull);
          return {
            'total': 71,
            'types': [
              {'value': 'socks', 'label': 'socks', 'count': 71},
            ],
            'subscriptions': [
              {'value': '12', 'label': _url, 'count': 71},
            ],
          };
        }
        expect(path, ['nodes']);
        expect(query, {
          'keyword': 'fixture',
          'subscription_id': '12',
          'type': 'socks',
          'status': 'available',
          'enabled': 'false',
          'preferred': 'true',
          'offset': '50',
          'limit': '50',
        });
        return {
          'total': 51,
          'items': [
            {
              'uid': 'fixture-id',
              'name': 'connection-host',
              'subscription_name': _url,
              'type': 'socks',
              'server': 'connection-host',
              'raw': 'socks://127.0.0.1:1081',
              'enabled': false,
              'preferred': true,
              'latency_ms': 21,
              'status': 'available',
            },
          ],
        };
      });

      final facets = await api.getNodeFacets();
      expect(facets.total, 71);
      expect(facets.protocols.single.count, 71);
      expect(facets.subscriptions.single.label, '未命名订阅');
      final page = await api.listNodes(
        keyword: ' fixture ',
        subscriptionId: 12,
        protocol: 'socks',
        status: LibraryNodeStatus.available,
        enabled: false,
        preferred: true,
        offset: 50,
      );
      expect(page.total, 51);
      final node = page.items.single as LibraryNode;
      expect(node.status, LibraryNodeStatus.available);
      expect(node.latencyMs, 21);
      expect(node.traceHost, 'connection-host');
      expect(node.name, isEmpty);
      expect(node.source, isEmpty);
    },
  );

  test(
    'invalid API responses return an error without the response content',
    () async {
      final api = LibraryOptionsApi(
        (method, path, {query, body}) async => _url,
      );
      for (final read in <Future<Object?> Function()>[
        api.listSubscriptions,
        api.listUserAgents,
        api.getNodeFacets,
        api.listNodes,
      ]) {
        await expectLater(
          read(),
          throwsA(
            isA<FormatException>().having(
              (error) => error.toString(),
              'public error',
              isNot(contains(_url)),
            ),
          ),
        );
      }
    },
  );
}

const _subscription = {
  'id': 12,
  'name': 'Fixture subscription',
  'url': _url,
  'user_agent': 'clash-meta/2.4.0',
  'sync_mode': 'weekly',
  'sync_time': '04:42:00',
  'sync_weekday': 7,
  'sync_timeout_seconds': 75,
  'sync_interval_minutes': 45,
  'sync_status': 'updated',
  'sync_progress': 100,
  'node_count': 15,
  'last_sync_at': 1781234567890,
  'traffic_used_bytes': 21000,
  'traffic_total_bytes': 30000,
  'expire_at': 1791234567890,
};
