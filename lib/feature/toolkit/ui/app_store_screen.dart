import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/util/json.dart';
import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../router/router_reader.dart';
import '../packages.dart';
import '../router_toolbox.dart';

/// Where the store gets its lists and sends its installs. [RouterStoreBackend] or the demo.
abstract interface class StoreBackend {
  bool get demo;
  Future<StoreState> load();

  /// Free space on the router's storage, in bytes, when it says.
  Future<int?> freeSpace();
  Future<PackageRun> refresh();
  Future<PackageRun> install(List<String> names);
  Future<PackageRun> remove(List<String> names);
  Future<PackageRun> upgrade(List<String> names);
}

class RouterStoreBackend implements StoreBackend {
  RouterStoreBackend(this.toolbox, this.reader);
  final RouterToolbox toolbox;
  final RouterReader reader;

  @override
  bool get demo => false;

  @override
  Future<StoreState> load() async {
    final installed = PackageParsers.parse(await toolbox.listInstalled());
    final available = PackageParsers.parse(await toolbox.listAvailable());
    return StoreState(installed, available);
  }

  /// `system info` reports the root file system in KiB (procd system.c, "root": {"free": ...}).
  @override
  Future<int?> freeSpace() async {
    try {
      final info = await reader.optional('system', 'info');
      final kb = asIntOrNull(asObj(info?['root'])?['avail']) ?? asIntOrNull(asObj(info?['root'])?['free']);
      return kb == null ? null : kb * 1024;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<PackageRun> refresh() => toolbox.refreshCatalogue();
  @override
  Future<PackageRun> install(List<String> names) async =>
      _check(await toolbox.install(names), (installed) => names.every(installed.containsKey));
  @override
  Future<PackageRun> remove(List<String> names) async =>
      _check(await toolbox.remove(names), (installed) => !names.any(installed.containsKey));

  /// After an error code, looks at what is really installed now.
  Future<PackageRun> _check(PackageRun run, bool Function(Map<String, PackageInfo> installed) done) async {
    if (run.ok) return run;
    try {
      return done(PackageParsers.parse(await toolbox.listInstalled())) ? run.reached() : run;
    } catch (_) {
      return run;
    }
  }
  @override
  Future<PackageRun> upgrade(List<String> names) => toolbox.upgrade(names);
}

/// The router's software as an app store: featured add-ons, categories, search, updates.
class AppStoreScreen extends StatefulWidget {
  const AppStoreScreen({super.key, required this.backend, this.onOpenFeature, this.onActivity});
  final StoreBackend backend;

  /// Opens the ZashFi screen an add-on powers.
  final void Function(String featureId)? onOpenFeature;
  final void Function(String title, String result)? onActivity;

  @override
  State<AppStoreScreen> createState() => _AppStoreScreenState();
}

enum _Tab { discover, installed, updates }

class _AppStoreScreenState extends State<AppStoreScreen> {
  StoreState? state;
  int? free;
  Object? failure;
  bool loading = true;
  _Tab tab = _Tab.discover;
  final _search = TextEditingController();
  String query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      failure = null;
    });
    try {
      final s = await widget.backend.load();
      final f = await widget.backend.freeSpace();
      if (!mounted) return;
      setState(() {
        state = s;
        free = f;
      });
    } catch (e) {
      if (mounted) setState(() => failure = e);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  String _failureText(Object e) => switch (e) {
        FeatureNotInstalled() => "This router has no package manager the app can use. LuCI's Software page "
            '(luci-app-package-manager, or luci-app-opkg on older OpenWrt) provides it.',
        FeatureNotPermitted() => "The router's access rules do not allow managing software. Sign in as root, or "
            "install the app's router permission file (docs/router).",
        FeatureUnreachable() => "Can't reach the router. Check that this phone is on its Wi-Fi or VPN.",
        _ => 'Could not read the software list (${e.runtimeType}).',
      };

  /// Runs an install, removal, update or refresh with a progress dialog, then shows the outcome.
  Future<void> _run({
    required String confirmTitle,
    required String confirmText,
    required String confirmButton,
    required String working,
    required String doneTitle,
    required Future<PackageRun> Function() action,
    bool destructive = false,
  }) async {
    if (widget.backend.demo) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Demo: nothing is sent.')));
      return;
    }
    final ok = await confirmDialog(context, title: confirmTitle, message: confirmText, confirm: confirmButton, destructive: destructive);
    if (!ok || !mounted) return;
    final nav = Navigator.of(context);
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: [
            const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3)),
            const SizedBox(width: 16),
            Expanded(child: Text(working)),
          ]),
        ),
      ),
    ));
    PackageRun? run;
    Object? error;
    try {
      run = await action();
    } catch (e) {
      error = e;
    }
    nav.pop();
    if (!mounted) return;
    final success = run != null && (run.ok || run.goalReached);
    final warned = run != null && !run.ok && run.goalReached;
    widget.onActivity?.call(doneTitle, success ? 'Done' : 'Failed');
    await showDialog<void>(
      context: context,
      builder: (context) {
        final c = SfTheme.of(context);
        final log = run?.log ?? '';
        return AlertDialog(
          title: Text(success ? doneTitle : 'That did not work'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(
                  warned
                      ? 'Done. The router also reported problems with other software it has, shown below. '
                          'Those are about other packages, not this one.'
                      : success
                      ? 'The router finished without errors.'
                      : error != null
                          ? _failureText(error)
                          : 'The router reported a problem (code ${run?.code}). Its message is below.',
                  style: SfText.sub.copyWith(color: success ? c.muted : c.bad)),
              if (log.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  constraints: const BoxConstraints(maxHeight: 220),
                  decoration: BoxDecoration(color: c.sunk, borderRadius: BorderRadius.circular(10)),
                  child: SingleChildScrollView(child: SelectableText(log, style: SfText.mono.copyWith(color: c.ink, fontSize: 11))),
                ),
              ],
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
        );
      },
    );
    await _load();
  }

  String _spaceNote(int? bytes) {
    final f = free;
    if (bytes == null) return '';
    final need = 'Downloads ${sizeText(bytes)}.';
    if (f == null) return need;
    if (bytes * 3 > f) return '$need Only ${sizeText(f)} is free on the router, so this may not fit.';
    return '$need ${sizeText(f)} is free on the router.';
  }

  void _installApp(StoreApp app) {
    final s = state!;
    final names = s.toInstall(app);
    if (names.isEmpty) return;
    _run(
      confirmTitle: 'Install ${app.title}?',
      confirmText: '${_spaceNote(s.downloadSize(app))}\n\nThe router installs: ${names.join(', ')}.'.trim(),
      confirmButton: 'Install',
      working: 'Installing ${app.title}... this can take a minute.',
      doneTitle: '${app.title} installed',
      action: () => widget.backend.install(names),
    );
  }

  void _removeApp(StoreApp app) {
    final s = state!;
    final names = app.packages.where((p) {
      final info = s.installed[p];
      return info != null && !ProtectedPackages.isProtected(info);
    }).toList();
    if (names.isEmpty) return;
    _run(
      confirmTitle: 'Remove ${app.title}?',
      confirmText: 'Its settings stay on the router, so installing it again brings them back.\n\n'
          'The router removes: ${names.join(', ')}.',
      confirmButton: 'Remove',
      destructive: true,
      working: 'Removing ${app.title}...',
      doneTitle: '${app.title} removed',
      action: () => widget.backend.remove(names),
    );
  }

  void _installPackage(PackageInfo p) => _run(
        confirmTitle: 'Install ${p.name}?',
        confirmText: '${p.description.isEmpty ? '' : '${p.description.split('\n').first}\n\n'}${_spaceNote(p.size)}'.trim(),
        confirmButton: 'Install',
        working: 'Installing ${p.name}...',
        doneTitle: '${p.name} installed',
        action: () => widget.backend.install([p.name]),
      );

  void _removePackage(PackageInfo p) => _run(
        confirmTitle: 'Remove ${p.name}?',
        confirmText: 'Packages that only it needed are removed too. Anything that depends on it may stop working.',
        confirmButton: 'Remove',
        destructive: true,
        working: 'Removing ${p.name}...',
        doneTitle: '${p.name} removed',
        action: () => widget.backend.remove([p.name]),
      );

  void _upgrade(List<String> names) => _run(
        confirmTitle: names.length == 1 ? 'Update ${names.first}?' : 'Update ${names.length} packages?',
        confirmText: 'The router downloads and installs the newer versions. Services restart by themselves.',
        confirmButton: 'Update',
        working: 'Updating...',
        doneTitle: 'Updated',
        action: () => widget.backend.upgrade(names),
      );

  void _refresh() => _run(
        confirmTitle: 'Download the app list?',
        confirmText: 'The router fetches the latest list of software from the OpenWrt servers. It needs the '
            'internet and takes up to a minute.',
        confirmButton: 'Download',
        working: 'Downloading the app list...',
        doneTitle: 'App list updated',
        action: widget.backend.refresh,
      );

  void _openDetails(StoreApp app) {
    final s = state;
    if (s == null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: SfTheme.of(context).surface,
      builder: (context) => _AppDetails(
        app: app,
        state: s,
        freeText: _spaceNote(s.downloadSize(app)),
        onInstall: () {
          Navigator.pop(context);
          _installApp(app);
        },
        onRemove: () {
          Navigator.pop(context);
          _removeApp(app);
        },
        onUpdate: () {
          Navigator.pop(context);
          _upgrade(app.packages.where(s.hasUpdate).toList());
        },
        onOpen: app.unlocks == null || widget.onOpenFeature == null
            ? null
            : () {
                Navigator.pop(context);
                widget.onOpenFeature!(app.unlocks!);
              },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final s = state;
    if (loading && s == null) return ColoredBox(color: c.bg, child: const LoadingView('Opening the app store...'));
    if (s == null) {
      return ColoredBox(
        color: c.bg,
        child: ListView(padding: const EdgeInsets.all(16), children: [
          _StoreBanner(installed: 0, updates: 0, free: null),
          const SizedBox(height: 12),
          SfCard(spacing: 10, children: [
            Text(_failureText(failure ?? 'unknown'), style: SfText.sub.copyWith(color: c.bad)),
            GhostButton('Try again', onPressed: _load),
          ]),
        ]),
      );
    }
    final installedApps = StoreCatalogue.apps.where((a) => s.installed.containsKey(a.primary)).length;
    final updates = s.updates;
    return ColoredBox(
      color: c.bg,
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 28), children: [
          _StoreBanner(installed: installedApps, updates: updates.length, free: free),
          const SizedBox(height: 12),
          TextField(
            controller: _search,
            onChanged: (v) => setState(() => query = v),
            decoration: InputDecoration(
              hintText: 'Search all router software',
              prefixIcon: Padding(padding: const EdgeInsets.all(12), child: SfIcon(SfIcons.search, size: 18, color: c.muted)),
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      icon: SfIcon(SfIcons.close, size: 18, color: c.muted),
                      onPressed: () => setState(() {
                            _search.clear();
                            query = '';
                          })),
            ),
          ),
          const SizedBox(height: 12),
          if (s.catalogueEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SfCard(spacing: 8, children: [
                Text('App list not downloaded', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
                Text('The router forgets its software list when it restarts. Download it to see what you can install.',
                    style: SfText.sub.copyWith(color: c.muted)),
                PrimaryButton('Download app list', onPressed: _refresh),
              ]),
            ),
          if (query.trim().length >= 2)
            ..._searchResults(s)
          else ...[
            Wrap(spacing: 8, children: [
              for (final t in _Tab.values)
                Pill(
                  switch (t) {
                    _Tab.discover => 'Discover',
                    _Tab.installed => 'Installed',
                    _Tab.updates => updates.isEmpty ? 'Updates' : 'Updates (${updates.length})',
                  },
                  tone: t == tab ? PillTone.ok : PillTone.off,
                  onTap: () => setState(() => tab = t),
                ),
            ]),
            const SizedBox(height: 12),
            ...switch (tab) {
              _Tab.discover => _discover(s),
              _Tab.installed => _installed(s),
              _Tab.updates => _updates(updates),
            },
          ],
        ]),
      ),
    );
  }

  List<Widget> _discover(StoreState s) {
    final featured = StoreCatalogue.apps.where((a) => a.featured).toList();
    return [
      SizedBox(
        height: 188,
        child: PageView(
          controller: PageController(viewportFraction: 0.9),
          padEnds: false,
          children: [
            for (final app in featured)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: _FeaturedCard(app: app, status: s.statusOf(app), onTap: () => _openDetails(app), onGet: () => _installApp(app)),
              ),
          ],
        ),
      ),
      for (final cat in StoreCategory.values) ...[
        const SizedBox(height: 16),
        SectionBar(cat.label, _hue(cat)),
        const SizedBox(height: 8),
        _AppGrid(
          apps: StoreCatalogue.apps.where((a) => a.category == cat).toList(),
          state: s,
          onTap: _openDetails,
          onGet: _installApp,
        ),
      ],
      const SizedBox(height: 16),
      const Note('These are hand-picked add-ons that suit a home network. Search above to find any other '
          'OpenWrt package. Installs come from the official OpenWrt servers.'),
    ];
  }

  List<Widget> _installed(StoreState s) {
    final apps = StoreCatalogue.apps.where((a) => s.installed.containsKey(a.primary)).toList();
    final all = s.installed.values.toList()..sort((a, b) => a.name.compareTo(b.name));
    return [
      if (apps.isEmpty)
        const Note('None of the featured add-ons are installed yet. Have a look in Discover.')
      else
        _AppGrid(apps: apps, state: s, onTap: _openDetails, onGet: _installApp),
      const SizedBox(height: 16),
      SectionBar('Everything on the router (${all.length})', SfHue.slate),
      const SizedBox(height: 8),
      _PackageList(packages: all, state: s, onInstall: _installPackage, onRemove: _removePackage, onUpdate: (p) => _upgrade([p.name])),
    ];
  }

  List<Widget> _updates(List<PackageInfo> updates) {
    final c = SfTheme.of(context);
    if (updates.isEmpty) {
      return [
        SfCard(spacing: 6, children: [
          Text('Everything is up to date', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
          Text('Compared with the app list the router downloaded last.', style: SfText.sub.copyWith(color: c.muted)),
        ]),
        const SizedBox(height: 10),
        GhostButton('Download the latest app list', onPressed: _refresh),
      ];
    }
    return [
      PrimaryButton('Update all (${updates.length})', onPressed: () => _upgrade(updates.map((p) => p.name).toList())),
      const SizedBox(height: 12),
      _PackageList(packages: updates, state: state!, onInstall: _installPackage, onRemove: _removePackage, onUpdate: (p) => _upgrade([p.name])),
      const SizedBox(height: 12),
      const Note('Updating many packages at once on a router with little space can fail part way. If space is '
          'tight, update the ones you care about one at a time.'),
    ];
  }

  List<Widget> _searchResults(StoreState s) {
    final hits = s.search(query);
    final apps = StoreCatalogue.apps
        .where((a) => '${a.title} ${a.tagline}'.toLowerCase().contains(query.trim().toLowerCase()))
        .toList();
    return [
      if (apps.isNotEmpty) ...[
        _AppGrid(apps: apps, state: s, onTap: _openDetails, onGet: _installApp),
        const SizedBox(height: 12),
      ],
      if (hits.isEmpty && apps.isEmpty)
        Note(s.catalogueEmpty ? 'Download the app list to search everything.' : 'Nothing matches "$query".')
      else if (hits.isNotEmpty)
        _PackageList(packages: hits, state: s, onInstall: _installPackage, onRemove: _removePackage, onUpdate: (p) => _upgrade([p.name])),
    ];
  }
}

SfHue _hue(StoreCategory c) => switch (c) {
      StoreCategory.protection => SfHue.green,
      StoreCategory.speed => SfHue.orange,
      StoreCategory.remote => SfHue.blue,
      StoreCategory.insight => SfHue.violet,
      StoreCategory.home => SfHue.pink,
      StoreCategory.tools => SfHue.slate,
    };

SfIconData _icon(StoreCategory c) => switch (c) {
      StoreCategory.protection => SfIcons.shield,
      StoreCategory.speed => SfIcons.bolt,
      StoreCategory.remote => SfIcons.link,
      StoreCategory.insight => SfIcons.chart,
      StoreCategory.home => SfIcons.tv,
      StoreCategory.tools => SfIcons.tools,
    };

class _StoreBanner extends StatelessWidget {
  const _StoreBanner({required this.installed, required this.updates, required this.free});
  final int installed, updates;
  final int? free;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (fg, bg) = SfHue.violet.colors(c);
    final (fg2, bg2) = SfHue.teal.colors(c);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(colors: [bg, bg2], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(14)),
            child: SfIcon(SfIcons.bag, size: 26, color: fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Router App Store', style: Theme.of(context).textTheme.titleLarge?.copyWith(color: c.ink)),
              Text('Add features to your router in one tap', style: SfText.sub.copyWith(color: fg, fontWeight: FontWeight.w600)),
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        Wrap(spacing: 8, runSpacing: 6, children: [
          _Stat('$installed add-on${installed == 1 ? '' : 's'} installed', c.surface, c.ink),
          if (updates > 0) _Stat('$updates update${updates == 1 ? '' : 's'}', fg2, c.surface),
          if (free != null) _Stat('${sizeText(free)} free', c.surface, c.ink),
        ]),
      ]),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.text, this.bg, this.fg);
  final String text;
  final Color bg, fg;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: SfText.sub.copyWith(color: fg, fontWeight: FontWeight.w600, fontSize: 12.5)),
      );
}

class _AppIcon extends StatelessWidget {
  const _AppIcon(this.app, {this.size = 48});
  final StoreApp app;
  final double size;
  @override
  Widget build(BuildContext context) {
    final (fg, bg) = _hue(app.category).colors(SfTheme.of(context));
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(size * 0.28)),
      child: SfIcon(_icon(app.category), size: size * 0.5, color: fg),
    );
  }
}

/// The small Get / Open / Update button of an app tile.
class _GetButton extends StatelessWidget {
  const _GetButton({required this.status, required this.onGet, required this.onTap});
  final AppStatus status;
  final VoidCallback onGet, onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (label, filled, action) = switch (status) {
      AppStatus.available => ('Get', true, onGet),
      AppStatus.updatable => ('Update', true, onTap),
      AppStatus.installed => ('Installed', false, onTap),
      AppStatus.unavailable => ('Not offered', false, onTap),
    };
    return SizedBox(
      height: 32,
      child: filled
          ? FilledButton(
              onPressed: action,
              style: FilledButton.styleFrom(
                backgroundColor: c.accent,
                foregroundColor: c.accentInk,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                shape: const StadiumBorder(),
                textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, fontFamily: sfBodyFont),
              ),
              child: Text(label))
          : OutlinedButton(
              onPressed: action,
              style: OutlinedButton.styleFrom(
                foregroundColor: status == AppStatus.installed ? c.accent : c.muted,
                side: BorderSide(color: c.line),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: const StadiumBorder(),
                textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5, fontFamily: sfBodyFont),
              ),
              child: Text(label)),
    );
  }
}

class _FeaturedCard extends StatelessWidget {
  const _FeaturedCard({required this.app, required this.status, required this.onTap, required this.onGet});
  final StoreApp app;
  final AppStatus status;
  final VoidCallback onTap, onGet;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (fg, bg) = _hue(app.category).colors(c);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Stack(children: [
          Positioned(
            right: -24,
            top: -24,
            child: Opacity(opacity: 0.12, child: SfIcon(_icon(app.category), size: 150, color: fg)),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('FEATURED', style: SfText.eyebrow.copyWith(color: fg)),
              const SizedBox(height: 6),
              Text(app.title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: c.ink)),
              const SizedBox(height: 4),
              Text(app.tagline, maxLines: 2, overflow: TextOverflow.ellipsis, style: SfText.sub.copyWith(color: c.ink)),
              const Spacer(),
              Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(8)),
                  child: Text(app.category.label, style: SfText.sub.copyWith(color: fg, fontSize: 12)),
                ),
                const Spacer(),
                _GetButton(status: status, onGet: onGet, onTap: onTap),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _AppGrid extends StatelessWidget {
  const _AppGrid({required this.apps, required this.state, required this.onTap, required this.onGet});
  final List<StoreApp> apps;
  final StoreState state;
  final void Function(StoreApp) onTap, onGet;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final columns = box.maxWidth > 560 ? 3 : 2;
        final width = (box.maxWidth - 10 * (columns - 1)) / columns;
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (final app in apps)
            SizedBox(width: width, child: _AppTile(app: app, status: state.statusOf(app), onTap: () => onTap(app), onGet: () => onGet(app))),
        ]);
      });
}

class _AppTile extends StatelessWidget {
  const _AppTile({required this.app, required this.status, required this.onTap, required this.onGet});
  final StoreApp app;
  final AppStatus status;
  final VoidCallback onTap, onGet;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 172,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(border: Border.all(color: c.line), borderRadius: BorderRadius.circular(18)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _AppIcon(app, size: 44),
            const SizedBox(height: 8),
            Text(app.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.ink, fontWeight: FontWeight.w700, fontSize: 15)),
            const SizedBox(height: 2),
            Expanded(
              child: Text(app.tagline, maxLines: 2, overflow: TextOverflow.ellipsis, style: SfText.sub.copyWith(color: c.muted, fontSize: 12.5)),
            ),
            _GetButton(status: status, onGet: onGet, onTap: onTap),
          ]),
        ),
      ),
    );
  }
}

class _AppDetails extends StatelessWidget {
  const _AppDetails({
    required this.app,
    required this.state,
    required this.freeText,
    required this.onInstall,
    required this.onRemove,
    required this.onUpdate,
    required this.onOpen,
  });
  final StoreApp app;
  final StoreState state;
  final String freeText;
  final VoidCallback onInstall, onRemove, onUpdate;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final status = state.statusOf(app);
    final primary = state.installed[app.primary] ?? state.available[app.primary];
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            _AppIcon(app, size: 64),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(app.title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: c.ink)),
                Text(app.category.label, style: SfText.sub.copyWith(color: _hue(app.category).colors(c).$1, fontWeight: FontWeight.w600)),
              ]),
            ),
          ]),
          const SizedBox(height: 14),
          Text(app.about, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: c.ink)),
          const SizedBox(height: 14),
          SfList(children: [
            SfListRow(
                title: 'Status',
                trailing: Pill(
                    switch (status) {
                      AppStatus.installed => 'Installed',
                      AppStatus.updatable => 'Update ready',
                      AppStatus.available => 'Not installed',
                      AppStatus.unavailable => 'Not offered for this router',
                    },
                    tone: switch (status) {
                      AppStatus.installed => PillTone.ok,
                      AppStatus.updatable => PillTone.warn,
                      _ => PillTone.off,
                    })),
            if (primary != null && primary.version.isNotEmpty)
              SfListRow(title: 'Version', trailing: Text(primary.version, style: SfText.mono.copyWith(color: c.muted))),
            if (status == AppStatus.available && state.downloadSize(app) != null)
              SfListRow(title: 'Download', trailing: Text(sizeText(state.downloadSize(app)), style: SfText.mono.copyWith(color: c.muted))),
            SfListRow(title: 'Includes', subtitle: app.packages.join(', '), subtitleMono: true),
          ]),
          if (status == AppStatus.available && freeText.isNotEmpty) ...[
            const SizedBox(height: 10),
            Note(freeText),
          ],
          const SizedBox(height: 16),
          switch (status) {
            AppStatus.available => PrimaryButton('Install', onPressed: onInstall),
            AppStatus.updatable => PrimaryButton('Update', onPressed: onUpdate),
            AppStatus.installed => onOpen != null ? PrimaryButton('Open in ZashFi', onPressed: onOpen) : const SizedBox.shrink(),
            AppStatus.unavailable => const Note('The OpenWrt servers do not offer this for your router\'s model or '
                'version, or the app list needs downloading again.'),
          },
          if (status == AppStatus.installed || status == AppStatus.updatable) ...[
            const SizedBox(height: 8),
            if (status == AppStatus.updatable && onOpen != null) ...[
              GhostButton('Open in ZashFi', onPressed: onOpen),
              const SizedBox(height: 8),
            ],
            GhostButton('Remove', onPressed: onRemove),
          ],
        ]),
      ),
    );
  }
}

class _PackageList extends StatelessWidget {
  const _PackageList({required this.packages, required this.state, required this.onInstall, required this.onRemove, required this.onUpdate});
  final List<PackageInfo> packages;
  final StoreState state;
  final void Function(PackageInfo) onInstall, onRemove, onUpdate;

  static const _pageSize = 200;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final shown = packages.take(_pageSize).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SfList(children: [
        for (final p in shown)
          SfListRow(
            title: p.name,
            subtitle: [
              if (state.hasUpdate(p.name)) '${p.version} → ${state.available[p.name]!.version}' else p.version,
              if (p.description.isNotEmpty) p.description.split('\n').first,
            ].join(' · '),
            trailing: _action(context, p),
          ),
      ]),
      if (packages.length > shown.length) ...[
        const SizedBox(height: 8),
        Text('Showing ${shown.length} of ${packages.length}. Search to narrow it down.', style: SfText.sub.copyWith(color: c.muted)),
      ],
    ]);
  }

  Widget _action(BuildContext context, PackageInfo p) {
    final c = SfTheme.of(context);
    final installed = state.installed[p.name];
    if (installed == null) {
      return SfTextButton('Install', onPressed: () => onInstall(p));
    }
    if (state.hasUpdate(p.name)) return SfTextButton('Update', onPressed: () => onUpdate(p));
    if (ProtectedPackages.isProtected(installed)) {
      return Tooltip(message: 'The router needs this', child: SfIcon(SfIcons.lock, size: 18, color: c.muted));
    }
    return SfTextButton('Remove', color: c.bad, onPressed: () => onRemove(p));
  }
}

/// Sample lists for the demo: a few installed, a few on offer, one update.
class DemoStoreBackend implements StoreBackend {
  @override
  bool get demo => true;

  @override
  Future<StoreState> load() async {
    PackageInfo p(String n, String v, [int? size, String d = '']) => PackageInfo(name: n, version: v, size: size, description: d);
    final installed = {
      for (final x in [
        p('base-files', '1667-r28739'),
        p('dnsmasq', '2.90-r4'),
        p('luci', '25.010'),
        p('nlbwmon', '2024.02.21-r1'),
        p('luci-app-nlbwmon', '25.010'),
        p('wireguard-tools', '1.0.20210914-r4'),
        p('luci-proto-wireguard', '25.010'),
        p('tailscale', '1.80.2-r1'),
      ])
        x.name: x,
    };
    final available = {
      for (final x in [
        ...installed.values,
        p('tailscale', '1.82.0-r1', 9200000, 'Zero config VPN'),
        p('adguardhome', '0.107.57-r1', 11800000, 'Network-wide ads and trackers blocking DNS server'),
        p('sqm-scripts', '1.6.0-r1', 9000, 'Smart Queue Management'),
        p('luci-app-sqm', '25.010', 7000),
        p('vnstat2', '2.12-r1', 52000),
        p('luci-app-vnstat2', '25.010', 6000),
        p('banip', '1.5.6-r1', 48000),
        p('luci-app-banip', '25.010', 21000),
        p('ddns-scripts', '2.8.2-r58', 18000),
        p('luci-app-ddns', '25.010', 16000),
        p('luci-app-upnp', '25.010', 9000),
        p('etherwake', '1.09-r6', 6000),
        p('iperf3', '3.18-r1', 40000, 'Internet Protocol bandwidth measuring tool'),
        p('htop', '3.3.0-r1', 80000, 'Interactive processes viewer'),
      ])
        x.name: x,
    };
    return StoreState(installed, available);
  }

  @override
  Future<int?> freeSpace() async => 74 * 1000 * 1000;
  @override
  Future<PackageRun> refresh() async => const PackageRun(0, '', '');
  @override
  Future<PackageRun> install(List<String> names) async => const PackageRun(0, '', '');
  @override
  Future<PackageRun> remove(List<String> names) async => const PackageRun(0, '', '');
  @override
  Future<PackageRun> upgrade(List<String> names) async => const PackageRun(0, '', '');
}
