import 'dart:io';
import 'package:zashfi/feature/toolkit/speed_limits.dart';
void main() {
  final cases = {
    'two': SpeedLimits.render(const [
      SpeedLimit(mac: 'AA:BB:CC:00:00:02', ip: '192.168.1.20', name: 'Smart TV', downMbps: 10, upMbps: 5),
      SpeedLimit(mac: 'AA:BB:CC:00:00:01', name: 'Phone', downMbps: 2.5),
      SpeedLimit(mac: 'AA:BB:CC:00:00:03', name: 'Up only', upMbps: 1),
    ]),
    'empty': SpeedLimits.render(const []),
  };
  for (final e in cases.entries) {
    File('/tmp/claude-0/-home-user/64e63476-6ad2-50c9-9a3d-c52eae71d8c9/scratchpad/nfttest/r_${e.key}.nft').writeAsStringSync(e.value);
  }
}
