import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';

import '../api/api_error.dart';
import '../api/api_models.dart';
import '../auth/session_controller.dart';
import '../theme/suchi_theme.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/suchi_widgets.dart';
import 'jd_category_store.dart';

/// Scoped to the row's InkWell: never handles typing in a search field.
class FilingRow extends StatelessWidget {
  const FilingRow({
    required this.child,
    required this.onOpen,
    required this.onFile,
    required this.first,
    required this.last,
    super.key,
  });

  final Widget child;
  final VoidCallback onOpen;
  final void Function({required bool keyboard})? onFile;
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final file = onFile;
    return CallbackShortcuts(
      bindings: {
        if (!last)
          const SingleActivator(LogicalKeyboardKey.keyJ): () =>
              FocusScope.of(context).nextFocus(),
        if (!first)
          const SingleActivator(LogicalKeyboardKey.keyK): () =>
              FocusScope.of(context).previousFocus(),
        const SingleActivator(LogicalKeyboardKey.enter): onOpen,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): onOpen,
        if (file != null)
          const SingleActivator(
            LogicalKeyboardKey.keyF,
            includeRepeats: false,
          ): () =>
              file(keyboard: true),
      },
      child: file == null
          ? child
          : Semantics(
              customSemanticsActions: {
                const CustomSemanticsAction(label: 'File under'): () =>
                    file(keyboard: false),
              },
              child: GestureDetector(
                onLongPress: () => file(keyboard: false),
                child: child,
              ),
            ),
    );
  }
}

Future<void> chooseDocumentFiling(
  BuildContext context, {
  required BuildContext row,
  required JdCategoryStore store,
  required SessionController session,
  required DocumentSummary document,
  required bool keyboard,
}) async {
  final identity = session.identity;
  bool current() =>
      context.mounted &&
      identity != null &&
      session.state == SessionState.signedIn &&
      session.identity == identity &&
      session.client == store.client;
  if (!current() || !row.mounted || store.filing(document.id)) return;
  final category = await showJdCategorySheet(
    context,
    store: store,
    session: session,
    anchor: row.findRenderObject()! as RenderBox,
    title: 'File “${document.title}” under',
    selectedId: document.jdCategoryId,
    keyboard: keyboard,
  );
  if (!context.mounted ||
      !row.mounted ||
      !current() ||
      category == null ||
      category.id == document.jdCategoryId) {
    return;
  }
  final messenger = ScaffoldMessenger.of(context);
  final moved = document.withCategory(category);

  Future<bool> apply({bool undo = false}) async {
    if (!current()) return false;
    try {
      return await store.refile(
        undo ? moved : document,
        undo ? document : moved,
      );
    } on ApiException catch (error) {
      if (!current()) return false;
      if (error.expiresSession) {
        session.expire(error);
      } else {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              friendlyApiMessage(
                error,
                fallback: undo
                    ? 'Filing could not be undone.'
                    : 'The document could not be filed.',
              ),
            ),
          ),
        );
      }
      return false;
    }
  }

  if (!await apply() || !current()) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        persist: false,
        duration: const Duration(seconds: 6),
        content: Text('Filed under ${category.label}.'),
        action: document.jdCategoryId == null
            ? null
            : SnackBarAction(label: 'Undo', onPressed: () => apply(undo: true)),
      ),
    );
}

Future<JDCategory?> showJdCategorySheet(
  BuildContext context, {
  required JdCategoryStore store,
  SessionController? session,
  RenderBox? anchor,
  int? selectedId,
  bool keyboard = false,
  String title = 'File under',
}) {
  Widget picker(BuildContext context) => JdIndex(
    store: store,
    session: session,
    title: title,
    selectedId: selectedId,
    autofocus: keyboard,
    onSelected: (category) => Navigator.pop(context, category),
  );

  final overlay =
      Navigator.of(
            context,
            rootNavigator: true,
          ).overlay!.context.findRenderObject()!
          as RenderBox;
  if (anchor != null && overlay.size.width >= kSuchiWideBreakpoint) {
    final rect =
        anchor.localToGlobal(Offset.zero, ancestor: overlay) & anchor.size;
    return showDialog<JDCategory>(
      context: context,
      useSafeArea: false,
      animationStyle: keyboard
          ? AnimationStyle.noAnimation
          : SuchiMotion.standardStyle(context),
      builder: (context) => LayoutBuilder(
        builder: (context, constraints) {
          final media = MediaQuery.of(context);
          final insets = media.viewPadding;
          final bounds = Rect.fromLTRB(
            insets.left + 12,
            insets.top + 12,
            constraints.maxWidth - insets.right - 12,
            constraints.maxHeight -
                math.max(insets.bottom, media.viewInsets.bottom) -
                12,
          );
          final right = bounds.right - rect.right - 8;
          final left = rect.left - bounds.left - 8;
          final width = math.min(
            bounds.width,
            math.max(left, right).clamp(300.0, 420.0),
          );
          final height = math.min(bounds.height, 540.0);
          return Stack(
            children: [
              Positioned(
                left: (right >= left ? rect.right + 8 : rect.left - width - 8)
                    .clamp(bounds.left, bounds.right - width),
                top: (rect.center.dy - height / 2).clamp(
                  bounds.top,
                  bounds.bottom - height,
                ),
                width: width,
                height: height,
                child: Material(
                  color: SuchiColors.of(context).paper,
                  borderRadius: BorderRadius.circular(20),
                  clipBehavior: Clip.antiAlias,
                  child: picker(context),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
  return showModalBottomSheet<JDCategory>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: SuchiColors.of(context).paper,
    sheetAnimationStyle: keyboard
        ? AnimationStyle.noAnimation
        : SuchiMotion.sheetStyle(context),
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: AdaptiveSheetContent(
        padding: EdgeInsets.zero,
        includeKeyboardInset: false,
        child: FractionallySizedBox(heightFactor: 0.86, child: picker(context)),
      ),
    ),
  );
}

class JdIndex extends StatefulWidget {
  const JdIndex({
    required this.store,
    required this.onSelected,
    super.key,
    this.title = 'JD Index',
    this.session,
    this.autofocus = false,
    this.browseFolders = false,
    this.hideEmpty = false,
    this.onHideEmptyChanged,
    this.selectedId,
    this.includeAll = false,
    this.onAllSelected,
    this.offlineSelected = false,
    this.offlineCount = 0,
    this.onOfflineSelected,
    this.sharedSelected = false,
    this.onSharedSelected,
  });

  final JdCategoryStore store;
  final ValueChanged<JDCategory> onSelected;
  final String title;
  final SessionController? session;
  final bool autofocus;
  final bool browseFolders;
  final bool hideEmpty;
  final ValueChanged<bool>? onHideEmptyChanged;
  final int? selectedId;
  final bool includeAll;
  final VoidCallback? onAllSelected;
  final bool offlineSelected;
  final int offlineCount;
  final VoidCallback? onOfflineSelected;
  final bool sharedSelected;
  final VoidCallback? onSharedSelected;

  @override
  State<JdIndex> createState() => _JdIndexState();
}

class _JdIndexState extends State<JdIndex> {
  final _query = TextEditingController();
  final _searchKey = GlobalKey();
  Map<int, int>? _counts;
  ApiException? _folderError;

  @override
  void initState() {
    super.initState();
    widget.store.load();
    if (!widget.includeAll) widget.session?.addListener(_checkAccount);
    if (widget.browseFolders) _loadCounts();
  }

  void _checkAccount() {
    if (widget.session?.client == widget.store.client) return;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Future<void> _loadCounts() async {
    final store = widget.store;
    try {
      final counts = await store.client.documentFolders();
      if (!mounted ||
          store != widget.store ||
          widget.session?.client != store.client) {
        return;
      }
      setState(() => _counts = counts);
    } on ApiException catch (error) {
      if (!mounted ||
          store != widget.store ||
          widget.session?.client != store.client) {
        return;
      }
      if (error.expiresSession) store.onUnauthorized(error);
      setState(() => _folderError = error);
    }
  }

  @override
  void dispose() {
    if (!widget.includeAll) widget.session?.removeListener(_checkAccount);
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final normalizedQuery = _query.text.trim().toLowerCase();
      final counts = widget.browseFolders ? _counts : null;
      final categories = widget.store.categories
          .where((category) {
            if (counts != null &&
                widget.hideEmpty &&
                (counts[category.id] ?? 0) == 0) {
              return false;
            }
            if (normalizedQuery.isEmpty) return true;
            return category.code.toString().contains(normalizedQuery) ||
                category.name.toLowerCase().contains(normalizedQuery) ||
                category.areaName.toLowerCase().contains(normalizedQuery);
          })
          .toList(growable: false);
      final header = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 18, 0, 12),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    label: widget.title,
                    excludeSemantics: true,
                    child: Text(
                      widget.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          TextField(
            key: _searchKey,
            controller: _query,
            autofocus: widget.autofocus,
            onSubmitted: (_) {
              if (categories.length == 1 && !widget.includeAll) {
                widget.onSelected(categories.single);
              }
            },
            onChanged: (_) => setState(() {}),
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(
              hintText: 'Code, area, or category',
              prefixIcon: Icon(Icons.search),
            ),
          ),
          const SizedBox(height: 12),
        ],
      );
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // On a short landscape screen the keyboard can leave less room than
            // the heading and search field alone. Let those scroll as well.
            final pinHeader =
                constraints.maxHeight >=
                140 + MediaQuery.textScalerOf(context).scale(80);
            final list = ListView(
              padding: const EdgeInsets.only(top: 2, bottom: 28),
              children: [
                if (!pinHeader) header,
                if (widget.includeAll)
                  ListTile(
                    minTileHeight: 52,
                    selected:
                        widget.selectedId == null &&
                        !widget.offlineSelected &&
                        !widget.sharedSelected,
                    leading: const Icon(Icons.all_inbox_outlined),
                    title: const Text('All documents'),
                    onTap: widget.onAllSelected,
                  ),
                if (widget.onOfflineSelected != null)
                  ListTile(
                    minTileHeight: 52,
                    selected: widget.offlineSelected,
                    leading: const Icon(Icons.offline_pin_outlined),
                    title: const Text('Saved offline'),
                    trailing: Text('${widget.offlineCount}'),
                    onTap: widget.onOfflineSelected,
                  ),
                if (widget.onSharedSelected != null)
                  ListTile(
                    minTileHeight: 52,
                    selected: widget.sharedSelected,
                    leading: const Icon(Icons.link_outlined),
                    title: const Text('Shared documents'),
                    onTap: widget.onSharedSelected,
                  ),
                if (widget.browseFolders)
                  if (_folderError case final error?)
                    InlineError(
                      message: friendlyApiMessage(
                        error,
                        fallback: 'Folder counts are unavailable.',
                      ),
                      onRetry: () {
                        setState(() => _folderError = null);
                        _loadCounts();
                      },
                    )
                  else if (counts == null)
                    const LinearProgressIndicator()
                  else
                    SwitchListTile.adaptive(
                      title: const Text('Hide empty folders'),
                      value: widget.hideEmpty,
                      onChanged: widget.onHideEmptyChanged,
                    ),
                ..._content(categories, counts),
              ],
            );
            return pinHeader
                ? Column(
                    children: [
                      header,
                      Expanded(child: list),
                    ],
                  )
                : list;
          },
        ),
      );
    },
  );

  List<Widget> _content(List<JDCategory> categories, Map<int, int>? counts) {
    if (widget.store.loading && widget.store.categories.isEmpty) {
      return const [Center(child: CircularProgressIndicator())];
    }
    if (widget.store.error case final error?) {
      return [
        InlineError(
          message: friendlyApiMessage(
            error,
            fallback: 'The JD Index could not be loaded.',
          ),
          requestId: error.requestId,
          onRetry: () => widget.store.load(force: true),
        ),
      ];
    }
    if (categories.isEmpty) {
      return [
        EmptyState(
          title: 'No matching category',
          message: counts != null && widget.hideEmpty
              ? 'Try a different search or show empty folders.'
              : 'Try a JD code, area, or category name.',
          icon: Icons.folder_off_outlined,
        ),
      ];
    }
    final grouped = <String, List<JDCategory>>{};
    for (final category in categories) {
      (grouped[category.areaName] ??= []).add(category);
    }
    return [
      for (final entry in grouped.entries) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 18, 4, 7),
          child: SectionLabel(entry.key),
        ),
        SuchiCard(
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                for (var index = 0; index < entry.value.length; index++) ...[
                  ListTile(
                    minTileHeight: 52,
                    selected: widget.selectedId == entry.value[index].id,
                    leading: JdChip(code: entry.value[index].code),
                    title: Text(entry.value[index].name),
                    subtitle: entry.value[index].description.isEmpty
                        ? null
                        : Text(
                            entry.value[index].description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                    trailing: counts == null
                        ? const Icon(Icons.chevron_right)
                        : ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 72),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '${counts[entry.value[index].id] ?? 0}',
                              ),
                            ),
                          ),
                    onTap: () => widget.onSelected(entry.value[index]),
                  ),
                  if (index != entry.value.length - 1) const Divider(),
                ],
              ],
            ),
          ),
        ),
      ],
    ];
  }
}
