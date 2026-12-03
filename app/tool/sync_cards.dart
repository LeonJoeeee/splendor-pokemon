// Generates app/lib/data/cards.dart directly from ../src/data/cards.ts (Golden Oracle).
// Usage (from app/): dart run tool/sync_cards.dart

import 'dart:convert';
import 'dart:io';

void main() {
  final scriptDir = File.fromUri(Platform.script).parent;
  final appDir = scriptDir.parent;
  final repoDir = appDir.parent;
  final srcFile = File('${repoDir.path}/src/data/cards.ts');
  if (!srcFile.existsSync()) {
    stderr.writeln('Error: ${srcFile.path} not found.');
    exitCode = 1;
    return;
  }

  final ts = srcFile.readAsStringSync();
  final match = RegExp(
    r'export const CARDS: Card\[\] = (\[[\s\S]*\]);',
  ).firstMatch(ts);
  if (match == null) {
    stderr.writeln('Error: could not locate CARDS JSON array in cards.ts');
    exitCode = 1;
    return;
  }

  final rawList = jsonDecode(match.group(1)!) as List<dynamic>;
  final buf = StringBuffer()
    ..writeln('// GENERATED CODE - DO NOT MODIFY BY HAND.')
    ..writeln('// Source: ../src/data/cards.ts (synced via tool/sync_cards.dart)')
    ..writeln("import '../engine/types.dart';")
    ..writeln()
    ..writeln('const List<CardDef> allCards = <CardDef>[');

  String escape(String s) => s.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  String formatTokenPool(Map<String, dynamic> cost) {
    final parts = <String>[];
    for (final k in const ['red', 'blue', 'black', 'pink', 'yellow', 'master']) {
      final v = (cost[k] as num?)?.toInt() ?? 0;
      if (v > 0) parts.add('$k: $v');
    }
    if (parts.isEmpty) return 'TokenPool.zero';
    return 'TokenPool(${parts.join(', ')})';
  }

  String formatColorVector(Map<String, dynamic> cost) {
    final parts = <String>[];
    for (final k in const ['red', 'blue', 'black', 'pink', 'yellow']) {
      final v = (cost[k] as num?)?.toInt() ?? 0;
      if (v > 0) parts.add('$k: $v');
    }
    if (parts.isEmpty) return 'ColorVector.zero';
    return 'ColorVector(${parts.join(', ')})';
  }

  for (var i = 0; i < rawList.length; i++) {
    final c = rawList[i] as Map<String, dynamic>;
    final kind = c['kind'] as String;
    final bonus = c['bonus'] as String;
    final cost = c['cost'] as Map<String, dynamic>;
    final evoCost = c['evolveCost'] as Map<String, dynamic>?;
    final evoTo = c['evolvesToSpeciesId'] as String?;

    buf
      ..writeln('  CardDef(')
      ..writeln('    index: $i,')
      ..writeln("    id: '${escape(c['id'] as String)}',")
      ..writeln("    speciesId: '${escape(c['speciesId'] as String)}',")
      ..writeln("    name: '${escape(c['name'] as String)}',")
      ..writeln("    nameZh: '${escape(c['nameZh'] as String)}',")
      ..writeln('    dexId: ${(c['dexId'] as num).toInt()},')
      ..writeln('    kind: CardKind.$kind,')
      ..writeln('    stage: ${(c['stage'] as num).toInt()},')
      ..writeln('    cost: ${formatTokenPool(cost)},')
      ..writeln('    bonus: BallColor.$bonus,')
      ..writeln('    bonusAmount: ${(c['bonusAmount'] as num).toInt()},')
      ..writeln('    points: ${(c['points'] as num).toInt()},');
    if (evoCost != null) {
      buf.writeln('    evolveCost: ${formatColorVector(evoCost)},');
    }
    if (evoTo != null) {
      buf.writeln("    evolvesToSpeciesId: '${escape(evoTo)}',");
    }
    buf.writeln('  ),');
  }

  buf
    ..writeln('];')
    ..writeln()
    ..writeln('final Map<String, CardDef> cardById = <String, CardDef>{')
    ..writeln('  for (final card in allCards) card.id: card,')
    ..writeln('};')
    ..writeln()
    ..writeln('CardDef cardByIndex(int index) => allCards[index];');

  final outFile = File('${appDir.path}/lib/data/cards.dart');
  outFile.parent.createSync(recursive: true);
  outFile.writeAsStringSync(buf.toString());
  stdout.writeln('Generated ${rawList.length} cards -> ${outFile.path}');
}
