import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../router_discovery.dart';

/// Looks for routers on this Wi-Fi and lets the person pick one. Returns the chosen router,
/// or null (closed, or "Type the address instead").
Future<FoundRouter?> showFindRouterSheet(BuildContext context, RouterDiscovery discovery) =>
    showModalBottomSheet<FoundRouter>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SfTheme.of(context).surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (context) => _FindRouter(discovery: discovery),
    );

class _FindRouter extends StatefulWidget {
  const _FindRouter({required this.discovery});
  final RouterDiscovery discovery;
  @override
  State<_FindRouter> createState() => _FindRouterState();
}

class _FindRouterState extends State<_FindRouter> {
  int _checked = 0, _total = 0;
  List<FoundRouter>? _found;

  @override
  void initState() {
    super.initState();
    widget.discovery.find(onProgress: (done, total) {
      if (mounted) {
        setState(() {
          _checked = done;
          _total = total;
        });
      }
    }).then((list) {
      if (mounted) setState(() => _found = list);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final found = _found;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(found == null ? 'Looking for your router' : (found.isEmpty ? 'No router found' : 'Pick your router'),
              style: TextStyle(fontFamily: sfDisplayFont, fontWeight: FontWeight.w700, fontSize: 20, color: c.ink)),
          const SizedBox(height: 4),
          Text(
            found == null
                ? 'Checking the Wi-Fi this phone is connected to. This takes a few seconds.'
                : found.isEmpty
                    ? "Make sure this phone is on your home Wi-Fi (not mobile data), then try again. "
                        'You can also type the address from the sticker on the router.'
                    : 'These answered like OpenWrt routers. Your main router is usually the first.',
            style: SfText.sub.copyWith(color: c.muted),
          ),
          const SizedBox(height: 14),
          if (found == null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: _total == 0 ? null : _checked / _total,
                minHeight: 6,
                color: c.accent,
                backgroundColor: c.sunk,
              ),
            ),
            const SizedBox(height: 6),
            Text(_total == 0 ? 'Starting' : 'Checked $_checked of $_total addresses',
                style: SfText.mono.copyWith(color: c.muted)),
          ] else
            for (final r in found)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: c.sunk,
                  borderRadius: BorderRadius.circular(18),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => Navigator.of(context).pop(r),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(children: [
                        Container(
                          width: 42,
                          height: 42,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(14)),
                          child: SfIcon(SfIcons.router, size: 22, color: c.accent),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(r.name,
                                style: TextStyle(fontFamily: sfBodyFont, fontWeight: FontWeight.w600, fontSize: 16, color: c.ink)),
                            Text('${r.host}${r.https ? '' : ' · no HTTPS'}', style: SfText.mono.copyWith(color: c.muted)),
                          ]),
                        ),
                        if (r.isGateway) const Pill('Main router', tone: PillTone.ok),
                      ]),
                    ),
                  ),
                ),
              ),
          const SizedBox(height: 6),
          GhostButton('Type the address instead', onPressed: () => Navigator.of(context).pop()),
        ]),
      ),
    );
  }
}
