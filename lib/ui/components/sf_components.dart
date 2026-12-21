import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../icons/sf_icons.dart';
import '../theme/theme.dart';

/*
 * Shared building blocks matching the approved mock's CSS classes
 * (.card, .list, .ico, .pill, .eyebrow, .big, .sw, .btn, .btn.ghost, .note, .dot).
 */

const _cardRadius = BorderRadius.all(Radius.circular(16));
const _buttonRadius = BorderRadius.all(Radius.circular(9));

/// Vertical stack with even spacing (Compose's Arrangement.spacedBy).
class Gap extends StatelessWidget {
  const Gap(this.children, {super.key, this.spacing = 0, this.crossAxisAlignment = CrossAxisAlignment.stretch});
  final List<Widget> children;
  final double spacing;
  final CrossAxisAlignment crossAxisAlignment;
  @override
  Widget build(BuildContext context) {
    final out = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0 && spacing > 0) out.add(SizedBox(height: spacing));
      out.add(children[i]);
    }
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: crossAxisAlignment, children: out);
  }
}

/// Horizontal row with even spacing.
class HGap extends StatelessWidget {
  const HGap(this.children, {super.key, this.spacing = 0, this.crossAxisAlignment = CrossAxisAlignment.center});
  final List<Widget> children;
  final double spacing;
  final CrossAxisAlignment crossAxisAlignment;
  @override
  Widget build(BuildContext context) {
    final out = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0 && spacing > 0) out.add(SizedBox(width: spacing));
      out.add(children[i]);
    }
    return Row(crossAxisAlignment: crossAxisAlignment, children: out);
  }
}

/// `.card`: surface, 1 dp line border, 16 dp corners, 14 dp padding.
class SfCard extends StatelessWidget {
  const SfCard({super.key, required this.children, this.onTap, this.padding = const EdgeInsets.all(14), this.spacing = 0});
  final List<Widget> children;
  final VoidCallback? onTap;
  final EdgeInsets padding;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(borderRadius: _cardRadius, side: BorderSide(color: c.line)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding, child: Gap(children, spacing: spacing)),
      ),
    );
  }
}

/// `.list`: one bordered surface holding rows separated by hairlines.
class SfList extends StatelessWidget {
  const SfList({super.key, required this.children, this.dividers = true});
  final List<Widget> children;
  final bool dividers;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final out = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0 && dividers) out.add(const SfDivider());
      out.add(children[i]);
    }
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(borderRadius: _cardRadius, side: BorderSide(color: c.line)),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: out),
    );
  }
}

/// Hairline between list rows.
class SfDivider extends StatelessWidget {
  const SfDivider({super.key});
  @override
  Widget build(BuildContext context) => Container(height: 1, color: SfTheme.of(context).line);
}

/// `.list > *`: a row with optional icon tile, title, subtitle and trailing content.
class SfListRow extends StatelessWidget {
  const SfListRow({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleMono = false,
    this.icon,
    this.iconLive = false,
    this.onTap,
    this.hue,
    this.trailing,
    this.leading,
  });
  final String title;
  final String? subtitle;
  final bool subtitleMono;
  final SfIconData? icon;
  final bool iconLive;
  final VoidCallback? onTap;
  final SfHue? hue;
  final Widget? trailing;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: LayoutBuilder(builder: (context, box) => Row(children: [
            if (leading != null) ...[leading!, const SizedBox(width: 12)],
            if (icon != null) ...[
              hue != null ? HueTile(icon: icon!, hue: hue!) : IconTile(icon: icon!, live: iconLive),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.ink, fontWeight: FontWeight.w600, fontSize: 15)),
                if (subtitle != null)
                  Text(subtitle!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: (subtitleMono ? SfText.mono : SfText.sub).copyWith(color: c.muted)),
              ]),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 12),
              // On a narrow screen with large text the trailing part shrinks instead of overflowing.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * 0.45),
                child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: trailing!),
              ),
            ],
          ])),
        ),
      ),
    );
  }
}

/// `.ico` / `.ico.live`: 38 dp tile, 11 dp corners, 20 dp line icon.
class IconTile extends StatelessWidget {
  const IconTile({super.key, required this.icon, this.live = false});
  final SfIconData icon;
  final bool live;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: live ? c.accentSoft : c.sunk, borderRadius: BorderRadius.circular(11)),
      child: SfIcon(icon, size: 20, color: live ? c.accent : c.ink),
    );
  }
}

/// `.pill`: small rounded label. Tappable when [onTap] is set.
class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.tone = PillTone.ok, this.onTap});
  final String text;
  final PillTone tone;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final (bg, fg) = pillColors(tone, SfTheme.of(context));
    final label = Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(7)),
      child: Text(text, maxLines: 1, style: SfText.eyebrow.copyWith(color: fg, letterSpacing: 0)),
    );
    if (onTap == null) return label;
    return Material(
      color: Colors.transparent,
      child: InkWell(borderRadius: BorderRadius.circular(7), onTap: onTap, child: label),
    );
  }
}

/// `.eyebrow`: small uppercase label above a value or section.
class Eyebrow extends StatelessWidget {
  const Eyebrow(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) =>
      Text(text.toUpperCase(), style: SfText.eyebrow.copyWith(color: SfTheme.of(context).muted));
}

/// `.big` with an optional unit: "42.6 Mbps".
class BigNumber extends StatelessWidget {
  const BigNumber(this.value, {super.key, this.unit});
  final String value;
  final String? unit;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
      Text(value, style: SfText.big.copyWith(color: c.ink)),
      if (unit != null) ...[
        const SizedBox(width: 4),
        Padding(padding: const EdgeInsets.only(bottom: 3), child: Text(unit!, style: SfText.sub.copyWith(color: c.muted))),
      ],
    ]);
  }
}

/// `.sw`: the mock's 44 x 26 switch. Display only; put the toggle on the surrounding row.
class SfSwitch extends StatelessWidget {
  const SfSwitch({super.key, required this.checked, this.enabled = true});
  final bool checked;
  final bool enabled;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final track = checked ? c.accent : c.line;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: 44,
      height: 26,
      decoration: BoxDecoration(color: enabled ? track : track.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(13)),
      child: AnimatedAlign(
        duration: const Duration(milliseconds: 150),
        alignment: checked ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.all(3),
          width: 20,
          height: 20,
          decoration: BoxDecoration(color: c.surface, shape: BoxShape.circle),
        ),
      ),
    );
  }
}

/// A card that toggles, with title, subtitle and switch.
class SwitchCard extends StatelessWidget {
  const SwitchCard({super.key, required this.title, required this.checked, required this.onToggle, this.subtitle, this.enabled = true});
  final String title;
  final bool checked;
  final ValueChanged<bool> onToggle;
  final String? subtitle;
  final bool enabled;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(borderRadius: _cardRadius, side: BorderSide(color: c.line)),
      clipBehavior: Clip.antiAlias,
      child: _SwitchBody(title: title, checked: checked, onToggle: onToggle, subtitle: subtitle, enabled: enabled),
    );
  }
}

/// A switch row for use inside [SfList].
class SwitchRow extends StatelessWidget {
  const SwitchRow({super.key, required this.title, required this.checked, required this.onToggle, this.subtitle, this.enabled = true});
  final String title;
  final bool checked;
  final ValueChanged<bool> onToggle;
  final String? subtitle;
  final bool enabled;
  @override
  Widget build(BuildContext context) =>
      _SwitchBody(title: title, checked: checked, onToggle: onToggle, subtitle: subtitle, enabled: enabled);
}

class _SwitchBody extends StatelessWidget {
  const _SwitchBody({required this.title, required this.checked, required this.onToggle, this.subtitle, this.enabled = true});
  final String title;
  final bool checked;
  final ValueChanged<bool> onToggle;
  final String? subtitle;
  final bool enabled;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Semantics(
      toggled: checked,
      enabled: enabled,
      child: InkWell(
        onTap: enabled ? () => onToggle(!checked) : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: TextStyle(color: c.ink, fontWeight: FontWeight.w600, fontSize: 15)),
                  if (subtitle != null) Text(subtitle!, style: SfText.sub.copyWith(color: c.muted)),
                ]),
              ),
              const SizedBox(width: 12),
              SfSwitch(checked: checked, enabled: enabled),
            ]),
          ),
        ),
      ),
    );
  }
}

/// `.btn`: full-width accent button.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton(this.text, {super.key, required this.onPressed, this.enabled = true});
  final String text;
  final VoidCallback? onPressed;
  final bool enabled;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        onPressed: enabled ? onPressed : null,
        style: FilledButton.styleFrom(
          backgroundColor: c.accent,
          foregroundColor: c.accentInk,
          disabledBackgroundColor: c.line,
          disabledForegroundColor: c.muted,
          shape: const RoundedRectangleBorder(borderRadius: _buttonRadius),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15, fontFamily: sfBodyFont),
        ),
        child: Text(text, textAlign: TextAlign.center),
      ),
    );
  }
}

/// `.btn.ghost`: full-width surface button with a line border.
class GhostButton extends StatelessWidget {
  const GhostButton(this.text, {super.key, required this.onPressed, this.enabled = true});
  final String text;
  final VoidCallback? onPressed;
  final bool enabled;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        onPressed: enabled ? onPressed : null,
        style: OutlinedButton.styleFrom(
          backgroundColor: c.surface,
          foregroundColor: c.ink,
          disabledForegroundColor: c.muted,
          side: BorderSide(color: c.line),
          shape: const RoundedRectangleBorder(borderRadius: _buttonRadius),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15, fontFamily: sfBodyFont),
        ),
        child: Text(text, textAlign: TextAlign.center),
      ),
    );
  }
}

/// `.note`: small muted text in a dashed box.
class Note extends StatelessWidget {
  const Note(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return CustomPaint(
      painter: _DashedBorder(c.line),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: SizedBox(
          width: double.infinity,
          child: Text(text, style: SfText.sub.copyWith(fontSize: 12.5, color: c.muted)),
        ),
      ),
    );
  }
}

class _DashedBorder extends CustomPainter {
  _DashedBorder(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(10)));
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, math.min(d + 6, metric.length)), paint);
        d += 11;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color;
}

/// `.dot`: a small status dot.
class StatusDot extends StatelessWidget {
  const StatusDot({super.key, this.on = true});
  final bool on;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Container(width: 9, height: 9, decoration: BoxDecoration(color: on ? c.accent : c.muted, shape: BoxShape.circle));
  }
}

/// A coloured rounded tile with a line icon.
class HueTile extends StatelessWidget {
  const HueTile({super.key, required this.icon, required this.hue, this.size = 38, this.round = false});
  final SfIconData icon;
  final SfHue hue;
  final double size;
  final bool round;
  @override
  Widget build(BuildContext context) {
    final (fg, bg) = hue.colors(SfTheme.of(context));
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        shape: round ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: round ? null : BorderRadius.circular(size * 0.3),
      ),
      child: SfIcon(icon, size: size * 0.53, color: fg),
    );
  }
}

/// The coloured page header used on every screen.
class PageHero extends StatelessWidget {
  const PageHero({super.key, required this.icon, required this.hue, required this.title, required this.kicker, this.summary, this.pills});
  final SfIconData icon;
  final SfHue hue;
  final String title;
  final String kicker;
  final String? summary;
  final List<Widget>? pills;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (fg, bg) = hue.colors(c);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Gap(spacing: 10, crossAxisAlignment: CrossAxisAlignment.start, [
        Row(children: [
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.surface, shape: BoxShape.circle),
            child: SfIcon(icon, size: 24, color: fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: c.ink)),
              Text(kicker, style: SfText.sub.copyWith(color: fg, fontWeight: FontWeight.w600)),
            ]),
          ),
        ]),
        if (summary != null) Text(summary!, style: SfText.sub.copyWith(color: c.ink)),
        if (pills != null && pills!.isNotEmpty) Wrap(spacing: 8, runSpacing: 6, children: pills!),
      ]),
    );
  }
}

/// A section title with a small coloured bar.
class SectionBar extends StatelessWidget {
  const SectionBar(this.text, this.hue, {super.key});
  final String text;
  final SfHue hue;
  @override
  Widget build(BuildContext context) {
    final (fg, _) = hue.colors(SfTheme.of(context));
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(children: [
        Container(width: 4, height: 16, decoration: BoxDecoration(color: fg, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 8),
        Flexible(child: Eyebrow(text)),
      ]),
    );
  }
}

class PageHeading extends StatelessWidget {
  const PageHeading(this.title, {super.key, this.subtitle = '', this.status, this.tone = PillTone.ok, this.actions});
  final String title;
  final String subtitle;
  final String? status;
  final PillTone tone;
  final List<Widget>? actions;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Gap(spacing: 6, crossAxisAlignment: CrossAxisAlignment.start, [
      Text(title, style: Theme.of(context).textTheme.displayLarge?.copyWith(color: c.ink)),
      if (subtitle.isNotBlankStr) Text(subtitle, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: c.muted)),
      if (status != null || actions != null)
        Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (status != null) Pill(status!, tone: tone),
          ...?actions,
        ]),
    ]);
  }
}

extension on String {
  bool get isNotBlankStr => trim().isNotEmpty;
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.title, {super.key});
  final String title;
  @override
  Widget build(BuildContext context) =>
      Text(title, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: SfTheme.of(context).ink));
}

class PageLink extends StatelessWidget {
  const PageLink(this.label, {super.key, required this.onTap, this.back = false});
  final String label;
  final VoidCallback onTap;
  final bool back;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 42),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (back) ...[SfIcon(SfIcons.chevronLeft, size: 15, color: c.muted), const SizedBox(width: 5)],
            Flexible(
                child: Text(label, style: SfText.sub.copyWith(fontWeight: FontWeight.w600, color: back ? c.muted : c.accent))),
            if (!back) ...[const SizedBox(width: 5), SfIcon(SfIcons.chevronRight, size: 15, color: c.accent)],
          ]),
        ),
      ),
    );
  }
}

class MetricTile extends StatelessWidget {
  const MetricTile(this.label, this.value, {super.key, this.note, this.percent, this.blue = false});
  final String label;
  final String value;
  final String? note;
  final int? percent;
  final bool blue;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final fill = blue ? SfHue.blue.colors(c).$1 : c.accent;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(color: c.sunk, borderRadius: BorderRadius.circular(11), border: Border.all(color: c.line)),
      child: Gap(spacing: 4, crossAxisAlignment: CrossAxisAlignment.start, [
        Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.muted)),
        Text(value, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: c.ink)),
        if (note != null && note!.trim().isNotEmpty) Text(note!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.muted)),
        if (percent != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              height: 5,
              child: Stack(children: [
                Container(color: c.line),
                FractionallySizedBox(widthFactor: percent!.clamp(0, 100) / 100, child: Container(color: fill)),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// "1 min" / "5 min" selector for traffic charts.
class HistoryRange extends StatelessWidget {
  const HistoryRange({super.key, required this.minutes, required this.onRange});
  final int minutes;
  final ValueChanged<int> onRange;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: c.sunk, borderRadius: BorderRadius.circular(9), border: Border.all(color: c.line)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final range in const [1, 5])
          Semantics(
            selected: minutes == range,
            button: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => onRange(range),
              child: Container(
                constraints: const BoxConstraints(minHeight: 35),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(color: minutes == range ? c.line : c.sunk, borderRadius: BorderRadius.circular(6)),
                child: Text('$range min',
                    style: TextStyle(color: minutes == range ? c.ink : c.muted, fontSize: 12, fontWeight: FontWeight.w600)),
              ),
            ),
          ),
      ]),
    );
  }
}

class TrafficReading extends StatelessWidget {
  const TrafficReading(this.label, this.reading, this.color, {super.key});
  final String label;
  final String reading;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final sp = reading.indexOf(' ');
    final value = sp < 0 ? reading : reading.substring(0, sp);
    final suffix = sp < 0 ? '' : reading.substring(sp + 1);
    final unit = switch (suffix) { 'Gbit/s' => 'Gbps', 'Mbit/s' => 'Mbps', 'kbit/s' => 'Kbps', 'bit/s' => 'bps', _ => suffix };
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.muted)),
      const SizedBox(height: 2),
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Flexible(
          child: Text(value,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: sfDisplayFont, fontWeight: FontWeight.w700, fontSize: 34, color: color, height: 1.1)),
        ),
        if (unit.trim().isNotEmpty) ...[
          const SizedBox(width: 3),
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(unit, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.muted)),
          ),
        ],
      ]),
    ]);
  }
}

class WifiNetworkCard extends StatelessWidget {
  const WifiNetworkCard({super.key, required this.name, required this.band, required this.channel, required this.enabled, this.clients, required this.onTap});
  final String name, band, channel;
  final bool enabled;
  final int? clients;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final hue = band == '5 GHz' ? SfHue.blue : SfHue.iris;
    final info = [band, if (channel.trim().isNotEmpty) 'Ch $channel'].where((s) => s.trim().isNotEmpty).join(' · ');
    return Material(
      color: c.sunk,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13), side: BorderSide(color: c.line)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Gap(spacing: 6, crossAxisAlignment: CrossAxisAlignment.start, [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              HueTile(icon: SfIcons.wifi, hue: hue, size: 35),
              Pill(enabled ? 'On' : 'Off', tone: enabled ? PillTone.ok : PillTone.off),
            ]),
            Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
            Row(children: [
              Expanded(child: Text(info, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.muted))),
              if (clients != null)
                Flexible(
                  child: Text(clients == 1 ? '1 device' : '$clients devices',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.muted)),
                ),
            ]),
            Text('View network ›', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.accent, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }
}

/// A full-width coloured message strip.
class SfBanner extends StatelessWidget {
  const SfBanner(this.text, {super.key, required this.background, required this.foreground});
  final String text;
  final Color background, foreground;
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(10)),
        child: Text(text, style: TextStyle(color: foreground, fontSize: 13, fontWeight: FontWeight.w600)),
      );
}

/// One action in an overflow menu.
class TopBarAction {
  const TopBarAction(this.label, this.onTap, {this.destructive = false});
  final String label;
  final VoidCallback onTap;
  final bool destructive;
}

/// An overflow (vertical dots) menu.
class OverflowMenu extends StatelessWidget {
  const OverflowMenu({super.key, required this.actions, this.tooltip = 'More actions', this.size = 20});
  final List<TopBarAction> actions;
  final String tooltip;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return PopupMenuButton<int>(
      tooltip: tooltip,
      icon: SfIcon(SfIcons.moreVertical, size: size, color: c.muted),
      onSelected: (i) => actions[i].onTap(),
      itemBuilder: (_) => [
        for (var i = 0; i < actions.length; i++)
          PopupMenuItem(value: i, child: Text(actions[i].label, style: SfText.sub.copyWith(color: actions[i].destructive ? c.bad : c.ink))),
      ],
    );
  }
}

/// The signed-in shell's top bar: router name (tap to switch), demo pill, theme, overflow menu.
class ReviewRouterBar extends StatelessWidget {
  const ReviewRouterBar({super.key, required this.name, required this.demo, required this.dark, required this.onSwitch, required this.onTheme, required this.menu});
  final String name;
  final bool demo, dark;
  final VoidCallback onSwitch, onTheme;
  final List<TopBarAction> menu;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Container(
      color: c.bg,
      child: Column(children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 55),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(
                child: Semantics(
                  button: true,
                  label: 'Switch router',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: onSwitch,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Row(children: [
                        Container(
                          width: 35,
                          height: 35,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: c.line)),
                          child: SfIcon(SfIcons.router, size: 21, color: c.accent),
                        ),
                        const SizedBox(width: 9),
                        Flexible(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.ink, fontSize: 14, fontWeight: FontWeight.w700)),
                            Text(demo ? 'Online · OpenWrt' : 'OpenWrt', style: TextStyle(color: c.muted, fontSize: 11)),
                          ]),
                        ),
                        const SizedBox(width: 6),
                        SfIcon(SfIcons.chevronRight, size: 13, color: c.muted),
                      ]),
                    ),
                  ),
                ),
              ),
              if (demo) const Padding(padding: EdgeInsets.only(right: 6), child: Pill('Demo', tone: PillTone.off)),
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: c.line)),
                child: IconButton(
                  padding: EdgeInsets.zero,
                  tooltip: dark ? 'Use light theme' : 'Use dark theme',
                  onPressed: onTheme,
                  icon: SfIcon(dark ? SfIcons.sun : SfIcons.moon, size: 20, color: c.muted),
                ),
              ),
              if (menu.isNotEmpty) OverflowMenu(actions: menu),
            ]),
          ),
        ),
        const SfDivider(),
      ]),
    );
  }
}

class BottomBarItem {
  const BottomBarItem(this.label, this.icon, {this.accessibleLabel});
  final String label;
  final SfIconData icon;
  final String? accessibleLabel;
}

/// The mock's `.nav`: surface bar with a top hairline, line icons, accent for the current tab.
class SfBottomBar extends StatelessWidget {
  const SfBottomBar({super.key, required this.items, required this.selectedIndex, required this.onSelect});
  final List<BottomBarItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Container(
      color: c.surface,
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SfDivider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
            child: Row(children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: Semantics(
                    selected: i == selectedIndex,
                    label: items[i].accessibleLabel,
                    button: true,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => onSelect(i),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(color: i == selectedIndex ? c.accentSoft : c.surface, borderRadius: BorderRadius.circular(10)),
                        child: Column(children: [
                          SfIcon(items[i].icon, size: 22, color: i == selectedIndex ? c.accent : c.muted),
                          const SizedBox(height: 3),
                          Text(items[i].label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: i == selectedIndex ? c.accent : c.muted, fontSize: 11, fontWeight: FontWeight.w500)),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Muted text helper.
Text mutedText(BuildContext context, String text, {TextStyle? style}) =>
    Text(text, style: (style ?? SfText.sub).copyWith(color: SfTheme.of(context).muted));

/// A small text button.
class SfTextButton extends StatelessWidget {
  const SfTextButton(this.label, {super.key, required this.onPressed, this.color});
  final String label;
  final VoidCallback? onPressed;
  final Color? color;
  @override
  Widget build(BuildContext context) =>
      TextButton(onPressed: onPressed, child: Text(label, style: color != null ? TextStyle(color: color) : null));
}

/// Centered spinner with a caption.
class LoadingView extends StatelessWidget {
  const LoadingView(this.caption, {super.key});
  final String caption;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        CircularProgressIndicator(color: c.accent),
        const SizedBox(height: 12),
        Text(caption, style: TextStyle(color: c.muted, fontSize: 14)),
      ]),
    );
  }
}

/// A centred message with one action (signed out, unreachable...).
class MessageView extends StatelessWidget {
  const MessageView({super.key, required this.title, required this.body, required this.action, required this.onAction});
  final String title, body, action;
  final VoidCallback onAction;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(title, textAlign: TextAlign.center, style: TextStyle(color: c.ink, fontSize: 22, fontWeight: FontWeight.w700, fontFamily: sfDisplayFont)),
          const SizedBox(height: 8),
          Text(body, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: 14)),
          const SizedBox(height: 20),
          PrimaryButton(action, onPressed: onAction),
        ]),
      ),
    );
  }
}
