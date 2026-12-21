import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quax/utils/timeline_cache.dart';

void main() {
  test('Should delete thread bodies older than the 30-day shelf', () async {
    final dir = await Directory.systemTemp.createTemp('timeline_cache');
    addTearDown(() => dir.delete(recursive: true));

    final stale = File(p.join(dir.path, 'stale.json'));
    final fresh = File(p.join(dir.path, 'fresh.json'));
    await stale.writeAsString('{}');
    await fresh.writeAsString('{}');
    await stale.setLastModified(DateTime.now().subtract(const Duration(days: 31)));

    await TimelineCache.prune(dir);

    expect(await stale.exists(), isFalse,
        reason: 'A body older than 30 days must leave the disk, not just the in-memory count: '
            'the offline shelf reads every file that is still there');
    expect(await fresh.exists(), isTrue,
        reason: 'A body the reader opened recently is still worth opening offline');
  });

  test('Should keep only the newest 200 bodies when the folder is over the count bound', () async {
    final dir = await Directory.systemTemp.createTemp('timeline_cache_count');
    addTearDown(() => dir.delete(recursive: true));

    final now = DateTime.now();
    for (var i = 0; i < 205; i++) {
      final file = File(p.join(dir.path, 'body$i.json'));
      await file.writeAsString('{}');
      await file.setLastModified(now.subtract(Duration(minutes: i)));
    }

    await TimelineCache.prune(dir);

    final remaining = await dir.list().where((e) => e is File).length;
    expect(remaining, 200,
        reason: 'The shelf caps the folder at 200 bodies: without the ceiling every opened '
            'thread adds a file the offline shelf then reads whole');
    expect(await File(p.join(dir.path, 'body0.json')).exists(), isTrue,
        reason: 'The newest body is the one the reader is most likely to reopen');
    expect(await File(p.join(dir.path, 'body204.json')).exists(), isFalse,
        reason: 'Overflow evicts the oldest bodies first, not arbitrary files');
  });

  test('Should evict the oldest bodies until the folder fits the 64 MB budget', () async {
    final dir = await Directory.systemTemp.createTemp('timeline_cache_bytes');
    addTearDown(() => dir.delete(recursive: true));

    final now = DateTime.now();
    const size = 17 * 1024 * 1024;
    for (var i = 0; i < 4; i++) {
      final file = File(p.join(dir.path, 'big$i.json'));
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(size);
      await handle.close();
      await file.setLastModified(now.subtract(Duration(minutes: i)));
    }
    expect(await dir.list().where((e) => e is File).length, 4,
        reason: 'Four 17 MB bodies sit at 68 MB, over the 64 MB budget');

    await TimelineCache.prune(dir);

    final files = await dir.list().where((e) => e is File).toList();
    expect(files.length, 3,
        reason: 'One body must leave so the remaining 51 MB fits the 64 MB budget');
    expect(await File(p.join(dir.path, 'big3.json')).exists(), isFalse,
        reason: 'The byte budget evicts from the oldest end of the shelf');
    expect(await File(p.join(dir.path, 'big0.json')).exists(), isTrue,
        reason: 'The newest body survives a byte-budget prune');
  });
}
