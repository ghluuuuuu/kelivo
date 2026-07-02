import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/core/services/sub_agent/sub_agent_context.dart';

void main() {
  group('SubAgentContext', () {
    test('wouldCycle returns true for IDs in ancestor set', () {
      final ctx = SubAgentContext(
        ancestorAssistantIds: {'a', 'b'},
        registry: SubAgentCancellationRegistry(),
        parentRequestId: 'parent',
      );
      expect(ctx.wouldCycle('a'), isTrue);
      expect(ctx.wouldCycle('b'), isTrue);
      expect(ctx.wouldCycle('c'), isFalse);
    });

    test('descend adds assistant ID to ancestor set', () {
      final registry = SubAgentCancellationRegistry();
      final ctx = SubAgentContext(
        ancestorAssistantIds: {'a'},
        registry: registry,
        parentRequestId: 'parent',
      );
      final child = ctx.descend('b', 'child-request');
      expect(child.wouldCycle('a'), isTrue);
      expect(child.wouldCycle('b'), isTrue);
      expect(child.wouldCycle('c'), isFalse);
      // Original unchanged
      expect(ctx.wouldCycle('b'), isFalse);
    });

    test('descend preserves registry reference', () {
      final registry = SubAgentCancellationRegistry();
      final ctx = SubAgentContext(
        ancestorAssistantIds: {'a'},
        registry: registry,
        parentRequestId: 'parent',
      );
      final child = ctx.descend('b', 'child');
      expect(identical(child.registry, registry), isTrue);
    });
  });

  group('SubAgentCancellationRegistry', () {
    test('register and unregister track active IDs', () {
      final reg = SubAgentCancellationRegistry();
      reg.register('parent1', 'sub1');
      reg.register('parent1', 'sub2');
      expect(reg.hasActiveForParent('parent1'), isTrue);

      reg.unregister('sub1');
      expect(reg.hasActiveForParent('parent1'), isTrue);

      reg.unregister('sub2');
      expect(reg.hasActiveForParent('parent1'), isFalse);
    });

    test('unregister with unknown ID is a no-op', () {
      final reg = SubAgentCancellationRegistry();
      reg.unregister('unknown');
      // Should not throw
    });

    test('cancelAllForParent removes all entries for that parent', () {
      final reg = SubAgentCancellationRegistry();
      reg.register('parent1', 'sub1');
      reg.register('parent1', 'sub2');
      reg.register('parent2', 'sub3');

      reg.cancelAllForParent('parent1');
      expect(reg.hasActiveForParent('parent1'), isFalse);
      // Other parent unaffected
      expect(reg.hasActiveForParent('parent2'), isTrue);
    });

    test('cancelAllForParent with no registered IDs is a no-op', () {
      final reg = SubAgentCancellationRegistry();
      reg.cancelAllForParent('unknown');
      // Should not throw
    });
  });

  group('subAgentToolName', () {
    test('produces valid function name with prefix', () {
      final name = subAgentToolName('abc123');
      expect(name, startsWith('subagent_'));
      expect(name, 'subagent_abc123');
    });

    test('replaces non-alphanumeric characters', () {
      final name = subAgentToolName('a-b@c.d');
      expect(name, startsWith('subagent_'));
      // All chars after prefix should be alphanumeric, _, or -
      final suffix = name.substring(subAgentToolPrefix.length);
      expect(RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(suffix), isTrue);
    });

    test('stays within 64 character limit', () {
      final longId = 'a' * 100;
      final name = subAgentToolName(longId);
      expect(name.length, lessThanOrEqualTo(64));
    });

    test('handles UUID format', () {
      final name = subAgentToolName('550e8400-e29b-41d4-a716-446655440000');
      expect(name, startsWith('subagent_'));
      expect(name.length, lessThanOrEqualTo(64));
    });
  });
}
