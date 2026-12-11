/// Explicit local proxy route for app-originated health probes.
///
/// Android excludes the app package from its own VPN so native core sockets do
/// not recurse into the TUN. Consequently DIRECT app sockets bypass the VPN.
/// Probes must instead enter Mihomo's loopback mixed-port. Keep this in sync
/// with MihomoProfileBuilder's `mixed-port` setting.
class MihomoProbeRoute {
  const MihomoProbeRoute._();

  static const int mixedPort = 7892;
  static const String host = '127.0.0.1';
  static const String directive = 'PROXY $host:$mixedPort';
}
