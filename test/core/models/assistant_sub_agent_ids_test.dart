import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/core/models/assistant.dart';

void main() {
  group('Assistant subAgentIds', () {
    test('fromJson defaults to empty list when key is missing', () {
      final a = Assistant.fromJson({'id': 'test-id', 'name': 'Test'});
      expect(a.subAgentIds, isEmpty);
    });

    test('toJson round-trips subAgentIds', () {
      final a = Assistant(
        id: 'test-id',
        name: 'Test',
        subAgentIds: const ['sub1', 'sub2'],
      );
      final json = a.toJson();
      expect(json['subAgentIds'], ['sub1', 'sub2']);

      final restored = Assistant.fromJson(json);
      expect(restored.subAgentIds, ['sub1', 'sub2']);
    });

    test('copyWith updates subAgentIds', () {
      final a = Assistant(id: 'test-id', name: 'Test');
      expect(a.subAgentIds, isEmpty);

      final updated = a.copyWith(subAgentIds: const ['sub1']);
      expect(updated.subAgentIds, ['sub1']);
      // Original unchanged
      expect(a.subAgentIds, isEmpty);
    });

    test('encodeList/decodeList preserves subAgentIds', () {
      final list = [
        Assistant(id: 'a1', name: 'A', subAgentIds: const ['b1', 'b2']),
        Assistant(id: 'a2', name: 'B', subAgentIds: const []),
      ];
      final encoded = Assistant.encodeList(list);
      final decoded = Assistant.decodeList(encoded);
      expect(decoded[0].subAgentIds, ['b1', 'b2']);
      expect(decoded[1].subAgentIds, isEmpty);
    });
  });
}
