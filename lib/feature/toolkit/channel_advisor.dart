import 'dart:math' as math;

import '../router/router_changes.dart';
import '../router/wifi_radio.dart';

/*
 * Picks the least crowded Wi-Fi channel from a neighbour scan (`iwinfo scan`), the way a person
 * reading LuCI's scan list would: count the networks that share or overlap each channel, and
 * count a strong neighbour for more than a faint one.
 *
 * 2.4 GHz: channels 5 apart (1, 6, 11) do not overlap at 20 MHz; closer ones do, more the closer
 *   they are. Only 1, 6 and 11 are offered when the radio has them.
 * 5 and 6 GHz: 20 MHz channels do not overlap, but wide networks (40/80/160 MHz) cover a block of
 *   4 or more channels, so a neighbour anywhere in the same 80 MHz block counts for half.
 *   Radar (DFS) channels 52-144 get a penalty: the router must listen for a minute before
 *   using them and may have to move if radar shows up.
 */

/// How busy one channel is.
class ChannelScore {
  const ChannelScore(this.channel, this.load, this.networks, {this.dfs = false});
  final int channel;

  /// Weighted count of the neighbours that overlap this channel (0 = nobody).
  final double load;

  /// Networks heard on exactly this channel.
  final int networks;
  final bool dfs;

  ChannelBusy get busy => load < 1.0
      ? ChannelBusy.quiet
      : load < 4.0
          ? ChannelBusy.some
          : ChannelBusy.busy;
}

enum ChannelBusy {
  quiet('Quiet'),
  some('Some traffic'),
  busy('Busy');

  const ChannelBusy(this.label);
  final String label;
}

/// The advice for one radio.
class ChannelAdvice {
  const ChannelAdvice({
    required this.radio,
    required this.scores,
    required this.best,
    required this.current,
    required this.networksHeard,
  });
  final RadioInfo radio;

  /// Every candidate channel, in channel order (for the chart).
  final List<ChannelScore> scores;
  final ChannelScore best;

  /// The radio's fixed channel, or null when it is on auto or off the candidate list.
  final ChannelScore? current;
  final int networksHeard;

  bool get onAuto => radio.channel.toLowerCase() == 'auto';

  /// Moving is worth it only when it clearly helps: a whole strong neighbour less, or a third less load.
  bool get worthChanging {
    final cur = current;
    if (best.channel == cur?.channel) return false;
    if (cur == null) return true;
    final gain = cur.load - best.load;
    return gain >= 1.0 && gain >= cur.load / 3;
  }

  String get headline {
    if (networksHeard == 0) return 'No other networks nearby. Any channel is fine.';
    final cur = current;
    if (cur != null && !worthChanging) return 'Channel ${cur.channel} is already one of the quietest here.';
    final what = best.networks == 0 ? 'no networks on it' : '${best.networks} network${best.networks == 1 ? '' : 's'} on it';
    return 'Channel ${best.channel} is the quietest: $what.';
  }

  /// The change that moves the radio to [best]: only the channel changes.
  PlanResult plan() => WifiRadio.radioSettings(radio, '${best.channel}', radio.htmode, '', radio.txpower ?? 'default');
}

class ChannelAdvisor {
  ChannelAdvisor._();

  static const _clean24 = [1, 6, 11];

  static bool isDfs(int channel) => channel >= 52 && channel <= 144;

  /// A radar channel must be clearly quieter to be suggested: about one faint neighbour's worth.
  static const dfsPenalty = 1.5;

  /// How much a neighbour counts: faint (-95 dBm) about 0.5, close (-40 dBm) about 6.
  static double weight(int? signal) {
    if (signal == null) return 1.0;
    return ((signal + 100) / 10).clamp(0.3, 7.0).toDouble();
  }

  /// How much a network on [other] gets in the way of a network on [channel] (0 to 1).
  static double overlap(String band, int channel, int other) {
    if (band == '2g') return math.max(0, 1 - (channel - other).abs() / 5);
    if (channel == other) return 1;
    return _block(band, channel) == _block(band, other) ? 0.5 : 0;
  }

  /// The 80 MHz block a 5 or 6 GHz channel belongs to.
  static int _block(String band, int channel) {
    if (band == '6g') return (channel - 1) ~/ 16;
    if (channel >= 149) return 100 + (channel - 149) ~/ 16;
    return (channel - 36) ~/ 16;
  }

  /// Channels worth suggesting on this radio.
  static List<int> candidates(RadioInfo radio) {
    final offered = [...radio.channels]..sort();
    if (radio.band == '2g') {
      final clean = _clean24.where(offered.contains).toList();
      return clean.isNotEmpty ? clean : offered;
    }
    return offered;
  }

  /// Null when the radio offers no channels to choose from.
  static ChannelAdvice? advise(RadioInfo radio, List<ScanEntry> scan) {
    final options = candidates(radio);
    if (options.isEmpty) return null;
    final heard = scan.where((e) => e.channel != null && _sameBand(radio.band, e.channel!)).toList();
    final scores = [
      for (final ch in options)
        ChannelScore(
          ch,
          heard.fold<double>(0, (sum, e) => sum + weight(e.signal) * overlap(radio.band, ch, e.channel!)) +
              (isDfs(ch) ? dfsPenalty : 0),
          heard.where((e) => e.channel == ch).length,
          dfs: isDfs(ch),
        ),
    ];
    // Quietest first; on a tie, the non-radar and then the lower channel.
    final ranked = [...scores]..sort((a, b) {
        final c = a.load.compareTo(b.load);
        if (c != 0) return c;
        if (a.dfs != b.dfs) return a.dfs ? 1 : -1;
        return a.channel.compareTo(b.channel);
      });
    final current = int.tryParse(radio.channel);
    return ChannelAdvice(
      radio: radio,
      scores: scores,
      best: ranked.first,
      current: current == null ? null : scores.where((s) => s.channel == current).firstOrNull,
      networksHeard: heard.length,
    );
  }

  /// A scan from one radio can include other bands on some drivers; keep only this one.
  static bool _sameBand(String band, int channel) => switch (band) {
        '2g' => channel >= 1 && channel <= 14,
        '5g' => channel >= 32 && channel <= 177,
        _ => true,
      };
}
