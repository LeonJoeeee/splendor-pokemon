// Clean single-screen solo match configuration.
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../ai/policy.dart';
import '../pokezero_loader.dart';
import '../theme.dart';

class SoloSetupConfig {
  final String playerName;
  final int playerCount;
  final AiDifficulty difficulty;
  final int seed;

  const SoloSetupConfig({
    required this.playerName,
    required this.playerCount,
    required this.difficulty,
    required this.seed,
  });
}

class SoloSetupScreen extends StatefulWidget {
  final String initialName;
  final AiDifficulty initialDifficulty;
  final bool hasExistingSave;

  const SoloSetupScreen({
    super.key,
    required this.initialName,
    required this.initialDifficulty,
    required this.hasExistingSave,
  });

  @override
  State<SoloSetupScreen> createState() => _SoloSetupScreenState();
}

class _SoloSetupScreenState extends State<SoloSetupScreen> {
  late final TextEditingController _nameCtrl;
  final TextEditingController _seedCtrl = TextEditingController();
  int _playerCount = 4;
  late AiDifficulty _difficulty;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.initialName);
    _difficulty = widget.initialDifficulty;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _seedCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty || name.length > 10) {
      setState(() => _error = '请输入 1–10 字的训练家昵称');
      return;
    }
    final seedText = _seedCtrl.text.trim();
    int seed;
    if (seedText.isEmpty) {
      seed = Random().nextInt(0x7FFFFFFF);
    } else {
      final parsed = int.tryParse(seedText);
      if (parsed == null || parsed < 0 || parsed > 0xFFFFFFFF) {
        setState(() => _error = '种子需为 0–4294967295 的整数');
        return;
      }
      seed = parsed;
    }

    if (widget.hasExistingSave) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('覆盖现有单机进度？'),
          content: const Text('开始新对局会替换当前保存的单机进度，确定继续吗？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('覆盖并开局'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    Navigator.of(context).pop(
      SoloSetupConfig(
        playerName: name,
        playerCount: _playerCount,
        difficulty: _difficulty,
        seed: seed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('单机对战设置')),
      body: RetroFeltBackground(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.all(20),
        children: [
          const Text(
            '训练家昵称',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('solo_name_field'),
            controller: _nameCtrl,
            maxLength: 10,
            decoration: InputDecoration(
              filled: true,
              fillColor: AppPalette.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              hintText: '输入你的名字',
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            '对局人数',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 2, label: Text('2 人局')),
              ButtonSegment(value: 3, label: Text('3 人局')),
              ButtonSegment(value: 4, label: Text('4 人局')),
            ],
            selected: {_playerCount},
            onSelectionChanged: (s) => setState(() => _playerCount = s.first),
          ),
          const SizedBox(height: 20),
          const Text(
            '电脑对手难度',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          for (final d in AiDifficulty.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: InkWell(
                onTap: () => setState(() => _difficulty = d),
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: _difficulty == d
                        ? AppPalette.gold.withValues(alpha: 0.16)
                        : AppPalette.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _difficulty == d
                          ? AppPalette.gold
                          : AppPalette.borderSubtle,
                      width: _difficulty == d ? 1.8 : 1,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _difficulty == d
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: _difficulty == d
                            ? AppPalette.gold
                            : AppPalette.textSecondary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ValueListenableBuilder<bool>(
                              valueListenable:
                                  PokeZeroFlutterLoader.readyNotifier,
                              builder: (_, ready, _) {
                                final effectiveElo = (!d.usesPokeZero || ready)
                                    ? d.eloEstimate
                                    : AiDifficulty.master.eloEstimate;
                                return Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      d.labelZh,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppPalette.gold
                                            .withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: AppPalette.gold
                                              .withValues(alpha: 0.45),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Text(
                                        'Elo ~$effectiveElo',
                                        style: const TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: AppPalette.gold,
                                        ),
                                      ),
                                    ),
                                    if (d.usesPokeZero)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: (ready
                                                  ? AppPalette.emerald
                                                  : Colors.amber)
                                              .withValues(alpha: 0.18),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                            color: ready
                                                ? AppPalette.emerald
                                                : Colors.amber,
                                            width: 0.9,
                                          ),
                                        ),
                                        child: Text(
                                          ready ? '神经网络已就绪' : '降级 ISMC',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: ready
                                                ? AppPalette.emerald
                                                : Colors.amberAccent,
                                          ),
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                            Text(
                              d.descZh,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppPalette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(height: 12),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text(
              '高级选项：牌局种子（可选）',
              style: TextStyle(fontSize: 13, color: AppPalette.textSecondary),
            ),
            children: [
              TextField(
                controller: _seedCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: AppPalette.surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  hintText: '留空自动随机生成',
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: const TextStyle(color: Colors.redAccent, fontSize: 13),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const Key('start_solo_confirm_btn'),
            onPressed: _submit,
            style: FilledButton.styleFrom(
              backgroundColor: AppPalette.gold,
              foregroundColor: AppPalette.inkDark,
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text(
              '开始对战',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
      ),
      ),
      ),
    );
  }
}
