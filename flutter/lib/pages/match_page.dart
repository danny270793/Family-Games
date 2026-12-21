import 'package:family_games/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../core/di/injection.dart';
import '../core/theme/family_theme.dart';
import '../features/games/domain/entities/family_game.dart';
import '../features/games/domain/entities/score_draft.dart';
import '../features/games/domain/entities/standings.dart';
import '../features/games/presentation/cubit/game_cubit.dart';
import '../widgets/app_sheet.dart';

class MatchPage extends StatelessWidget {
  const MatchPage({super.key, required this.gameId, this.matchId});

  final String gameId;
  final String? matchId;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => getIt<GameCubit>(),
      child: _MatchView(gameId: gameId, matchId: matchId),
    );
  }
}

class _MatchView extends StatefulWidget {
  const _MatchView({required this.gameId, this.matchId});

  final String gameId;
  final String? matchId;

  @override
  State<_MatchView> createState() => _MatchViewState();
}

class _MatchViewState extends State<_MatchView> {
  GameCubit get _cubit => context.read<GameCubit>();

  FamilyGame? _game;
  GameMatch? _match;
  DateTime _playedAt = DateTime.now();
  final List<_Draft> _drafts = [];
  /// Player ids in placement order for ranking games (first place first).
  List<String> _order = [];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await _cubit.load(widget.gameId);
    if (!mounted) return;
    final game = _cubit.game;
    if (game == null) {
      setState(() {
        _loading = false;
        _error = 'load';
      });
      return;
    }
    GameMatch? match;
    if (widget.matchId != null) {
      for (final row in game.matches) {
        if (row.id == widget.matchId) {
          match = row;
          break;
        }
      }
    }
    final drafts = [
      for (final member in game.members)
        _Draft.fromMember(member, match, game.type),
    ];
    setState(() {
      _game = game;
      _match = match;
      _order = match == null
          ? []
          : (List.of(match.scores)..sort((a, b) => b.points.compareTo(a.points)))
                .map((score) => score.userId)
                .toList();
      _playedAt = match?.playedAt ?? DateTime.now();
      _drafts
        ..clear()
        ..addAll(drafts);
      _loading = false;
      _error = match == null && widget.matchId != null ? 'missing' : null;
    });
  }

  @override
  void dispose() {
    for (final draft in _drafts) {
      draft.dispose();
    }
    super.dispose();
  }

  /// The selected players in placement order. Players not yet in the order go to the end.
  List<_Draft> _ranked(List<_Draft> selected) {
    final byId = {for (final draft in selected) draft.userId: draft};
    return [
      for (final id in _order)
        if (byId[id] != null) byId[id]!,
      for (final draft in selected)
        if (!_order.contains(draft.userId)) draft,
    ];
  }

  /// Points per selected player: the total for seven wonders and other games, and the
  /// placement (first place gets the most) for ranking games.
  Map<String, int> _points(List<_Draft> selected) {
    final game = _game;
    if (game == null) return {};
    if (game.type != GameType.ranking) {
      return {for (final draft in selected) draft.userId: _total(draft)};
    }
    final ordered = _ranked(selected);
    return {
      for (var i = 0; i < ordered.length; i++)
        ordered[i].userId: ordered.length - i,
    };
  }

  int _total(_Draft draft) {
    final game = _game;
    if (game == null) return 0;
    if (game.type == GameType.sevenWonders) {
      return sevenWondersTotal(
        maravilla: draft.value(WonderCategory.maravilla),
        monedas: draft.value(WonderCategory.monedas),
        rojo: draft.value(WonderCategory.rojo),
        azul: draft.value(WonderCategory.azul),
        amarillo: draft.value(WonderCategory.amarillo),
        verde: draft.value(WonderCategory.verde),
        morado: draft.value(WonderCategory.morado),
        leaders: draft.value(WonderCategory.leaders),
        cities: draft.value(WonderCategory.cities),
      );
    }
    return draft.pointsValue();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _playedAt,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      _playedAt = DateTime(
        picked.year,
        picked.month,
        picked.day,
        _playedAt.hour,
        _playedAt.minute,
      );
    });
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_playedAt),
    );
    if (picked == null) return;
    setState(() {
      _playedAt = DateTime(
        _playedAt.year,
        _playedAt.month,
        _playedAt.day,
        picked.hour,
        picked.minute,
      );
    });
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final game = _game;
    if (game == null) return;
    final selected = _drafts.where((draft) => draft.selected).toList();
    if (selected.length < 2) {
      _snack(l10n.atLeastTwoPlayers);
      return;
    }
    for (final draft in selected) {
      if (!draft.isValid(game.type)) {
        _snack(l10n.pointsMustBeWhole);
        return;
      }
    }
    final points = _points(selected);
    setState(() => _saving = true);
    final error = await _cubit.saveMatch(
      gameId: game.id,
      matchId: _match?.id,
      playedAt: _playedAt,
      scores: [
        for (final draft in selected)
          game.type == GameType.sevenWonders
              ? ScoreDraft(
                  userId: draft.userId,
                  points: _total(draft),
                  maravilla: draft.value(WonderCategory.maravilla),
                  monedas: draft.value(WonderCategory.monedas),
                  rojo: draft.value(WonderCategory.rojo),
                  azul: draft.value(WonderCategory.azul),
                  amarillo: draft.value(WonderCategory.amarillo),
                  verde: draft.value(WonderCategory.verde),
                  morado: draft.value(WonderCategory.morado),
                  leaders: draft.value(WonderCategory.leaders),
                  cities: draft.value(WonderCategory.cities),
                )
              : ScoreDraft(userId: draft.userId, points: points[draft.userId] ?? 0),
      ],
    );
    if (!mounted) return;
    if (error == null) {
      context.pop(true);
    } else {
      setState(() => _saving = false);
      _snack(gamesErrorMessage(l10n, error));
    }
  }

  Future<void> _delete() async {
    final match = _match;
    if (match == null) return;
    final l10n = AppLocalizations.of(context);
    final ok = await showConfirmSheet(
      context: context,
      title: l10n.deleteMatch,
      body: l10n.deleteMatchBody,
      confirmLabel: l10n.delete,
      cancelLabel: l10n.cancel,
    );
    if (ok != true || !mounted) return;
    final error = await _cubit.deleteMatch(match.id);
    if (!mounted) return;
    if (error == null) {
      context.pop(true);
    } else {
      _snack(l10n.unexpectedError);
    }
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_error != null || _game == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(l10n.unexpectedError)),
      );
    }
    final game = _game!;
    final selected = _drafts.where((draft) => draft.selected).toList();
    final points = _points(selected);
    final placement = _ranked(selected);
    final lines = [
      for (final draft in selected)
        ScoreLine(
          userId: draft.userId,
          email: draft.email,
          points: points[draft.userId] ?? 0,
        ),
    ];
    final results = scoreResults(lines);
    final locale = Localizations.localeOf(context).toString();
    final dateLabel = DateFormat.yMMMd(locale).format(_playedAt);
    final timeLabel = DateFormat.jm(locale).format(_playedAt);

    return Scaffold(
      appBar: AppBar(
        title: Text(_match == null ? l10n.newMatch : l10n.editMatch),
        actions: [
          if (_match != null)
            IconButton(
              tooltip: l10n.deleteMatch,
              onPressed: _saving ? null : _delete,
              icon: const Icon(Icons.delete_outline_rounded),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        children: [
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: const Icon(Icons.event_outlined),
            title: Text(l10n.matchDate),
            subtitle: Text(dateLabel),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _saving ? null : _pickDate,
          ),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: const Icon(Icons.schedule_rounded),
            title: Text(l10n.matchTime),
            subtitle: Text(timeLabel),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _saving ? null : _pickTime,
          ),
          if (results.isNotEmpty) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _LeaderBanner(results: results),
            ),
          ],
          const SizedBox(height: 16),
          for (final draft in _drafts) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _PlayerScoreCard(
                draft: draft,
                type: game.type,
                total: game.type == GameType.ranking
                    ? placement.indexOf(draft) + 1
                    : _total(draft),
                won: results.any(
                  (row) => row.userId == draft.userId && row.won,
                ),
                enabled: !_saving,
                onChanged: () => setState(() {}),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (game.type == GameType.ranking && placement.length >= 2) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                l10n.placementOrder,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: ReorderableListView(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  onReorderItem: (oldIndex, newIndex) {
                    final ids = [for (final draft in placement) draft.userId];
                    ids.insert(newIndex, ids.removeAt(oldIndex));
                    setState(() => _order = ids);
                  },
                  children: [
                    for (var i = 0; i < placement.length; i++)
                      ListTile(
                        key: ValueKey(placement[i].userId),
                        leading: CircleAvatar(
                          radius: 14,
                          child: Text('${i + 1}'),
                        ),
                        title: Text(placement[i].email),
                        trailing: ReorderableDragStartListener(
                          index: i,
                          child: const Icon(Icons.drag_handle_rounded),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l10n.save),
            ),
          ),
        ],
      ),
    );
  }
}

class _LeaderBanner extends StatelessWidget {
  const _LeaderBanner({required this.results});

  final List<PlayerResult> results;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final winners = results.where((row) => row.won).toList();
    final label = winners.length > 1 ? l10n.tie : l10n.leader;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          Icon(
            Icons.emoji_events_rounded,
            color: theme.colorScheme.onPrimaryContainer,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onPrimaryContainer,
                  ),
                ),
                Text(
                  winners
                      .map(
                        (row) =>
                            '${row.email.split('@').first} · ${row.points}',
                      )
                      .join(', '),
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayerScoreCard extends StatelessWidget {
  const _PlayerScoreCard({
    required this.draft,
    required this.type,
    required this.total,
    required this.won,
    required this.enabled,
    required this.onChanged,
  });

  final _Draft draft;
  final GameType type;
  final int total;
  final bool won;
  final bool enabled;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
        child: Column(
          children: [
            Row(
              children: [
                Checkbox(
                  value: draft.selected,
                  onChanged: enabled
                      ? (value) {
                          draft.selected = value ?? false;
                          onChanged();
                        }
                      : null,
                ),
                Expanded(
                  child: Text(
                    draft.email,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (draft.selected && won)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Icon(
                      Icons.emoji_events_rounded,
                      color: theme.colorScheme.primary,
                      size: 18,
                    ),
                  ),
                if (draft.selected)
                  Text(
                    '$total',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
            if (draft.selected && type == GameType.other)
              TextField(
                controller: draft.points,
                enabled: enabled,
                onTap: () => _selectAll(draft.points),
                keyboardType: const TextInputType.numberWithOptions(
                  signed: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'^-?\d*')),
                ],
                decoration: InputDecoration(labelText: l10n.points),
                onChanged: (_) => onChanged(),
              ),
            if (draft.selected && type == GameType.sevenWonders)
              for (final category in WonderCategory.values) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: draft.categories[category],
                  enabled: enabled,
                  onTap: () => _selectAll(draft.categories[category]!),
                  keyboardType: const TextInputType.numberWithOptions(
                    signed: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'^-?\d*')),
                  ],
                  decoration: InputDecoration(
                    labelText: wonderCategoryLabel(l10n, category),
                    prefixIcon: wonderCategoryIcon(category) != null
                        ? Icon(wonderCategoryIcon(category))
                        : Icon(
                            Icons.circle,
                            size: 14,
                            color: wonderCategoryColor(category),
                          ),
                  ),
                  onChanged: (_) => onChanged(),
                ),
              ],
          ],
        ),
      ),
    );
  }
}

void _selectAll(TextEditingController controller) {
  if (controller.text != '0') return;
  controller.selection = TextSelection(
    baseOffset: 0,
    extentOffset: controller.text.length,
  );
}

class _Draft {
  _Draft({required this.userId, required this.email, required this.selected})
    : points = TextEditingController(text: '0'),
      categories = {
        for (final category in WonderCategory.values)
          category: TextEditingController(text: '0'),
      };

  final String userId;
  final String email;
  bool selected;
  final TextEditingController points;
  final Map<WonderCategory, TextEditingController> categories;

  factory _Draft.fromMember(
    GameMember member,
    GameMatch? match,
    GameType type,
  ) {
    MatchScore? score;
    if (match != null) {
      for (final row in match.scores) {
        if (row.userId == member.userId) score = row;
      }
    }
    final draft = _Draft(
      userId: member.userId,
      email: member.email,
      selected: match == null || score != null,
    );
    if (score != null) {
      if (type == GameType.sevenWonders &&
          score.maravilla == 0 &&
          score.monedas == 0 &&
          score.rojo == 0 &&
          score.azul == 0 &&
          score.amarillo == 0 &&
          score.verde == 0 &&
          score.morado == 0 &&
          score.leaders == 0 &&
          score.cities == 0 &&
          score.points != 0) {
        draft.categories[WonderCategory.maravilla]!.text = '${score.points}';
      } else if (type == GameType.sevenWonders) {
        draft.categories[WonderCategory.maravilla]!.text = _text(
          score.maravilla,
        );
        draft.categories[WonderCategory.monedas]!.text = _text(score.monedas);
        draft.categories[WonderCategory.rojo]!.text = _text(score.rojo);
        draft.categories[WonderCategory.azul]!.text = _text(score.azul);
        draft.categories[WonderCategory.amarillo]!.text = _text(score.amarillo);
        draft.categories[WonderCategory.verde]!.text = _text(score.verde);
        draft.categories[WonderCategory.morado]!.text = _text(score.morado);
        draft.categories[WonderCategory.leaders]!.text = _text(score.leaders);
        draft.categories[WonderCategory.cities]!.text = _text(score.cities);
      } else {
        draft.points.text = '${score.points}';
      }
    }
    return draft;
  }

  static String _text(int value) => '$value';

  int pointsValue() => _parse(points.text);

  int value(WonderCategory category) => _parse(categories[category]!.text);

  bool isValid(GameType type) {
    if (type != GameType.sevenWonders) return _ok(points.text);
    return WonderCategory.values.every(
      (category) => _ok(categories[category]!.text),
    );
  }

  bool _ok(String raw) {
    final text = raw.trim();
    if (text.isEmpty || text == '-') return true;
    return int.tryParse(text) != null;
  }

  int _parse(String raw) {
    final text = raw.trim();
    if (text.isEmpty || text == '-') return 0;
    return int.tryParse(text) ?? 0;
  }

  void dispose() {
    points.dispose();
    for (final controller in categories.values) {
      controller.dispose();
    }
  }
}
