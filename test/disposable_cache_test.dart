import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:homecloud15tb/models/remote_file_entry.dart';
import 'package:homecloud15tb/services/disposable_cache.dart';

void main() {
  late Directory root;
  late DateTime now;
  late DisposableCache cache;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('homecloud-cache-test-');
    now = DateTime.utc(2026, 1, 1);
    cache = DisposableCache(
      cacheDirectory: root,
      listingTtl: const Duration(minutes: 5),
      maxThumbnailBytes: 5,
      clock: () => now,
    );
    await cache.initialize();
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('listing cache returns fresh data then marks it stale', () async {
    final entries = [
      const RemoteFileEntry(name: 'photo.jpg', path: 'Photos/photo.jpg', isDirectory: false, sizeBytes: 12),
    ];
    await cache.putListing('profile|/Photos', entries);

    final fresh = await cache.getListing('profile|/Photos');
    expect(fresh, isNotNull);
    expect(fresh!.isStale, isFalse);
    expect(fresh.entries.single.name, 'photo.jpg');

    now = now.add(const Duration(minutes: 6));
    final stale = await cache.getListing('profile|/Photos');
    expect(stale, isNotNull);
    expect(stale!.isStale, isTrue);
    expect(stale.fetchedAt, DateTime.utc(2026, 1, 1));
  });

  test('listing becomes stale exactly at its TTL boundary', () async {
    await cache.putListing('profile|ttl-boundary', [
      const RemoteFileEntry(name: 'boundary.txt', path: 'boundary.txt', isDirectory: false),
    ]);
    now = now.add(const Duration(minutes: 5));
    final result = await cache.getListing('profile|ttl-boundary');
    expect(result, isNotNull);
    expect(result!.isStale, isTrue);
  });

  test('listing freshness uses one clock sample per read', () async {
    await cache.putListing('profile|single-clock-sample', [
      const RemoteFileEntry(name: 'clock.txt', path: 'clock.txt', isDirectory: false),
    ]);
    var reads = 0;
    final tickingCache = DisposableCache(
      cacheDirectory: root,
      listingTtl: const Duration(minutes: 5),
      clock: () {
        reads++;
        return DateTime.utc(2026, 1, 1).add(
          Duration(minutes: reads == 1 ? 4 : 6),
        );
      },
    );
    final result = await tickingCache.getListing('profile|single-clock-sample');
    expect(result, isNotNull);
    expect(result!.isStale, isFalse);
    expect(reads, 1);
  });

  test('future-dated listing is treated as stale after clock rollback', () async {
    await cache.putListing('profile|future', [
      const RemoteFileEntry(name: 'future.txt', path: 'future.txt', isDirectory: false),
    ]);
    now = now.subtract(const Duration(minutes: 1));
    final result = await cache.getListing('profile|future');
    expect(result, isNotNull);
    expect(result!.isStale, isTrue);
  });

  test('corrupt listing is discarded instead of breaking file manager', () async {
    await cache.putListing('profile|corrupt', [
      const RemoteFileEntry(name: 'x', path: 'x', isDirectory: false),
    ]);
    final listingDirectory = Directory('${root.path}/listings');
    final file = listingDirectory.listSync().whereType<File>().single;
    await file.writeAsString('{invalid-json');
    expect(await cache.getListing('profile|corrupt'), isNull);
    expect(await file.exists(), isFalse);
  });

  test('listing keys are isolated', () async {
    await cache.putListing('profile-a|/Photos', [
      const RemoteFileEntry(name: 'a.jpg', path: 'a.jpg', isDirectory: false),
    ]);
    expect(await cache.getListing('profile-b|/Photos'), isNull);
  });

  test('listing cache has a bounded LRU entry count', () async {
    cache = DisposableCache(
      cacheDirectory: root,
      maxListingEntries: 2,
      clock: () => now,
    );
    Future<void> put(String key) => cache.putListing(key, [
      RemoteFileEntry(name: '$key.txt', path: '$key.txt', isDirectory: false),
    ]);

    await put('first');
    now = now.add(const Duration(seconds: 1));
    await put('second');
    now = now.add(const Duration(seconds: 1));
    expect(await cache.getListing('first'), isNotNull); // Refresh first's LRU age.
    now = now.add(const Duration(seconds: 1));
    await put('third');

    expect(await cache.getListing('first'), isNotNull);
    expect(await cache.getListing('second'), isNull);
    expect(await cache.getListing('third'), isNotNull);
    expect(Directory('${root.path}/listings').listSync().whereType<File>().length, 2);
  });

  test('thumbnail cache evicts the least recently used entry', () async {
    cache = DisposableCache(
      cacheDirectory: root,
      maxThumbnailBytes: 6,
      clock: () => now,
    );
    await cache.putThumbnail('one', [1, 2, 3]);
    now = now.add(const Duration(seconds: 1));
    await cache.putThumbnail('two', [4, 5, 6]);

    // Touch the older entry so the second one becomes least recently used.
    now = now.add(const Duration(seconds: 1));
    expect(await cache.getThumbnail('one'), [1, 2, 3]);
    now = now.add(const Duration(seconds: 1));
    await cache.putThumbnail('three', [7, 8, 9]);

    expect(await cache.getThumbnail('one'), [1, 2, 3]);
    expect(await cache.getThumbnail('two'), isNull);
    expect(await cache.getThumbnail('three'), [7, 8, 9]);
    expect(await cache.thumbnailBytesUsed(), 6);
  });

  test('concurrent thumbnail writes leave one complete cache entry', () async {
    cache = DisposableCache(
      cacheDirectory: root,
      maxThumbnailBytes: 8192,
      clock: () => now,
    );
    final first = List<int>.filled(4096, 17);
    final second = List<int>.filled(4096, 29);
    await Future.wait([
      cache.putThumbnail('race', first),
      cache.putThumbnail('race', second),
    ]);
    final stored = await cache.getThumbnail('race');
    expect(stored, isNotNull);
    expect(stored, anyOf(equals(first), equals(second)));
    final leftovers = Directory('${root.path}/thumbnails')
        .listSync()
        .where((entity) => entity.path.endsWith('.tmp'));
    expect(leftovers, isEmpty);
  });

  test('concurrent writes of the same byte list use distinct temporary files', () async {
    cache = DisposableCache(
      cacheDirectory: root,
      maxThumbnailBytes: 8192,
      clock: () => now,
    );
    final sharedBytes = List<int>.filled(4096, 23);
    await Future.wait([
      cache.putThumbnail('same-buffer', sharedBytes),
      cache.putThumbnail('same-buffer', sharedBytes),
      cache.putThumbnail('same-buffer', sharedBytes),
    ]);
    expect(await cache.getThumbnail('same-buffer'), sharedBytes);
    final leftovers = Directory('${root.path}/thumbnails')
        .listSync()
        .where((entity) => entity.path.endsWith('.tmp'));
    expect(leftovers, isEmpty);
  });

  test('thumbnail cache rejects an entry that exceeds the current limit', () async {
    cache = DisposableCache(
      cacheDirectory: root,
      maxThumbnailBytes: 16,
      clock: () => now,
    );
    await cache.putThumbnail('within-limit', List<int>.filled(8, 1));
    cache = DisposableCache(
      cacheDirectory: root,
      maxThumbnailBytes: 4,
      clock: () => now,
    );
    expect(await cache.getThumbnail('within-limit'), isNull);
  });

  test('failed atomic write removes its temporary cache file', () async {
    final key = 'blocked-target';
    final hashedKey = sha256.convert(utf8.encode(key)).toString();
    final blockedTarget = Directory('${root.path}/thumbnails/$hashedKey');
    await blockedTarget.create(recursive: true);

    await expectLater(
      cache.putThumbnail(key, [1, 2, 3]),
      throwsA(isA<FileSystemException>()),
    );

    final leftovers = Directory('${root.path}/thumbnails')
        .listSync()
        .where((entity) => entity.path.endsWith('.tmp'));
    expect(leftovers, isEmpty);
  });

  test('oversized thumbnail is not cached', () async {
    await cache.putThumbnail('large', [1, 2, 3, 4, 5, 6]);
    expect(await cache.getThumbnail('large'), isNull);
    expect(await cache.thumbnailBytesUsed(), 0);
  });

  test('cache cleanup cannot touch sibling durable data or partials', () async {
    final durable = File('${root.path}/durable-state.db');
    final partial = File('${root.path}/download.part');
    await durable.writeAsString('persistent');
    await partial.writeAsString('partial-transfer');

    await cache.putThumbnail('a', [1, 2, 3, 4]);
    await cache.putThumbnail('b', [5, 6, 7, 8]);

    expect(await durable.readAsString(), 'persistent');
    expect(await partial.readAsString(), 'partial-transfer');
  });
  test('filesystem-invalid cache entries become safe cache misses', () async {
    final listingKey = 'filesystem-invalid-listing';
    final listingHash = sha256.convert(utf8.encode(listingKey)).toString();
    final listingPath = Directory('${root.path}/listings/$listingHash.json');
    await listingPath.create(recursive: true);

    final thumbnailKey = 'filesystem-invalid-thumbnail';
    final thumbnailHash = sha256.convert(utf8.encode(thumbnailKey)).toString();
    final thumbnailPath = Directory('${root.path}/thumbnails/$thumbnailHash');
    await thumbnailPath.create(recursive: true);

    expect(await cache.getListing(listingKey), isNull);
    expect(await cache.getThumbnail(thumbnailKey), isNull);
    // Failed best-effort cleanup must not escape into the caller.
    expect(await listingPath.exists(), isTrue);
    expect(await thumbnailPath.exists(), isTrue);
  });

  test('concurrent listing writes preserve the configured entry limit', () async {
    cache = DisposableCache(
      cacheDirectory: root,
      maxListingEntries: 2,
      clock: () => now,
    );
    await Future.wait(List.generate(8, (index) => cache.putListing(
      'parallel-$index',
      [
        RemoteFileEntry(
          name: 'file-$index.txt',
          path: 'file-$index.txt',
          isDirectory: false,
        ),
      ],
    )));
    final files = Directory('${root.path}/listings')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.json'));
    expect(files.length, lessThanOrEqualTo(2));
  });

  test('concurrent thumbnail writes preserve the configured byte limit', () async {
    cache = DisposableCache(
      cacheDirectory: root,
      maxThumbnailBytes: 6,
      clock: () => now,
    );
    await Future.wait([
      cache.putThumbnail('parallel-a', [1, 1, 1, 1]),
      cache.putThumbnail('parallel-b', [2, 2, 2, 2]),
      cache.putThumbnail('parallel-c', [3, 3, 3, 3]),
    ]);
    expect(await cache.thumbnailBytesUsed(), lessThanOrEqualTo(6));
  });

}
