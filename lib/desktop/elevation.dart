import 'dart:io';

/// Marks the copy of the app that was started with administrator rights. Without it, a build
/// where [isElevated] could not see the rights would restart itself forever.
const elevationArgument = '--elevated';

/// Windows needs administrator rights for a whole-system tunnel: creating the TUN adapter,
/// rewriting the default routes and adding the WFP filters all require them.
///
/// Asking for those rights in the executable's manifest (`trustInfo`) does not work here — the
/// linker writes its own manifest and merging a second one fails the build (LNK1327) — so the
/// app asks Windows itself: when the account belongs to Administrators, a second, elevated
/// copy takes over and this one returns from `main`. A standard account is not prompted at
/// every start; it runs as it is and the tunnel falls back to the system proxy.
///
/// Returns true when this process should carry on, false when it must stop (its elevated copy
/// is starting).
Future<bool> continueAfterElevation() async {
  if (!Platform.isWindows) return true;
  final rights = await windowsPrivileges();
  if (rights.elevated) return true;
  if (!rights.administrator) return true;
  final started = await relaunchElevated();
  return !started;
}

/// Whether this token is elevated, and whether the account could be (its token contains the
/// Administrators group even when it is filtered).
Future<({bool elevated, bool administrator})> windowsPrivileges() async {
  if (!Platform.isWindows) return (elevated: false, administrator: false);
  const script =
      r"$id = [Security.Principal.WindowsIdentity]::GetCurrent(); "
      r"$admin = [bool]($id.Groups | Where-Object { $_.Value -eq 'S-1-5-32-544' }); "
      r"$elevated = (New-Object Security.Principal.WindowsPrincipal $id)"
      r".IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator); "
      r"Write-Output ADMIN=$admin ELEVATED=$elevated";
  try {
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      script,
    ]);
    final out = '${result.stdout}'.toLowerCase();
    return (
      elevated: out.contains('elevated=true'),
      administrator: out.contains('admin=true'),
    );
  } catch (_) {
    // No PowerShell (or it is blocked): run as it is and let the tunnel fall back.
    return (elevated: false, administrator: false);
  }
}

/// True when PowerShell started an elevated copy, i.e. the user consented to the UAC prompt.
Future<bool> relaunchElevated() async {
  final exe = Platform.resolvedExecutable.replaceAll("'", "''");
  try {
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      "Start-Process -FilePath '$exe' -ArgumentList '$elevationArgument' -Verb RunAs",
    ]);
    // A refused prompt is an error from Start-Process: this copy stays as it is.
    return result.exitCode == 0 && '${result.stderr}'.trim().isEmpty;
  } catch (_) {
    return false;
  }
}
