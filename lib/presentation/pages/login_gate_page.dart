import 'dart:math' as math;
import 'package:auvy/core/desktop/desktop_platform.dart';
import 'package:auvy/providers/home_provider.dart';
import 'dart:async';
import 'package:auvy/presentation/desktop/desktop_shell.dart';
import 'package:flutter/material.dart';
import 'package:auvy/presentation/theme/auvy_tokens.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:auvy/presentation/widgets/splash_screen.dart' show hasEstablishedLocalUser;
import 'package:auvy/logic/session_auth_service.dart';
import 'package:auvy/logic/session_cookie_manager.dart';
import 'package:auvy/presentation/widgets/dynamic_background.dart';
import 'package:auvy/presentation/pages/onboarding_page.dart';
import 'package:auvy/presentation/pages/terms_page.dart';
import 'package:auvy/presentation/main_layout.dart';
import 'package:auvy/providers/account_provider.dart';
import 'package:auvy/providers/theme_provider.dart';
import 'package:auvy/presentation/widgets/expressive_shapes.dart';
import 'package:auvy/presentation/widgets/setup_chrome.dart';
import 'package:auvy/services/haptic_service.dart';

/// Mandatory YouTube sign-in, the first screen a new user sees, so it doubles as
/// the welcome screen: Auvy's mark on a hero badge, a headline, one call to
/// action (laid out after Flow's welcome; see setup_chrome.dart).
///
/// A signed-in session is what unlocks unthrottled, smooth-seeking streaming
/// (those clients refuse guests), so sign-in is required. Afterwards the user goes
/// to onboarding (first run) or the app. There's intentionally no skip.
class LoginGatePage extends ConsumerStatefulWidget {
  final bool hasOnboarded;

  /// Set when the user was EJECTED mid-session (blocked, or put back in the
  /// queue) rather than arriving here normally. The page then opens already
  /// showing the verdict and which account it applies to, instead of a blank
  /// sign-in screen that gives no hint why they were thrown out.
  final String? initialStatus;
  final String? initialIdentity;

  const LoginGatePage({
    super.key,
    required this.hasOnboarded,
    this.initialStatus,
    this.initialIdentity,
  });

  @override
  ConsumerState<LoginGatePage> createState() => _LoginGatePageState();
}

class _LoginGatePageState extends ConsumerState<LoginGatePage>
    with WidgetsBindingObserver {
  final _auth = SessionAuthService();
  bool _busy = false;
  bool _failed = false;

  /// Replaces the generic "sign-in didn't complete" line when the real reason is
  /// known and different — currently: the account signed in, but the cloud backup
  /// could not be reached, so the empty device must NOT be treated as a new user.
  String? _failureNote;
  bool _finishing = false;

  /// Set when the Worker recognised the account but REFUSED it — `pending`,
  /// `blocked`, `closed`, `throttled` or `capacity`. Sign-in itself succeeded, so
  /// this must not read as a sign-in failure: the account is fine, it simply isn't
  /// approved yet. Null while nothing has been refused.
  String? _gateStatus;

  /// True while [_resumeIfApproved] checks whether the stored verdict still holds.
  /// The verdict this page opens with is from the last check, and it's re-checked
  /// immediately, so the page says "checking" rather than stating a refusal that may
  /// be about to reverse.
  bool _recheckingVerdict = false;

  /// Which account was refused, as the Worker resolved it. Shown so whoever
  /// approves accounts can be told exactly which address to approve.
  String? _gateIdentity;

  /// The HTTP code and error the Worker actually returned.
  ///
  /// Shown for the UNREACHABLE case only. Release builds don't forward `print` to
  /// logcat, so without this on screen there is no way to tell a genuine refusal
  /// from an outage, which is exactly what made this take three passes to
  /// diagnose.
  String? _gateDetail;

  /// True when the refusal was about the ACCOUNT (pending/blocked/closed), so the
  /// session has been dropped and the next attempt will offer the account chooser.
  /// Drives the button label — "Try a different account" rather than "Try again",
  /// because retrying the same one can only fail again.
  bool _canSwitchAccount = false;

  /// Shown under the button while something is genuinely being waited on, so a
  /// pause is explained rather than mysterious.
  String? _busyNote;

  @override
  void initState() {
    super.initState();
    // Ejected here by MainLayout — show the verdict immediately.
    _gateStatus = widget.initialStatus;
    _gateIdentity = widget.initialIdentity;
    _canSwitchAccount = widget.initialStatus != null;
    WidgetsBinding.instance.addObserver(this);
    // Someone told to wait may have been approved since. Check without being
    // asked, so being let in costs them nothing.
    if (_gateStatus == 'device_revoked') {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          await SessionCookieManager().clearCookies();
          await ref.read(accountProvider.notifier).resetDeviceSession();
        } catch (_) {}
      });
    } else if (_gateStatus == 'pending') {
      WidgetsBinding.instance.addPostFrameCallback((_) => _resumeIfApproved());
    }
  }

  /// The invite code field. Owned here so it is disposed with the page — the
  /// code itself lives on AccountNotifier, which is what the gate request reads.
  final TextEditingController _inviteCtrl = TextEditingController();

  @override
  void dispose() {
    _inviteCtrl.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Approval usually lands while Auvy is closed, so returning to it is the
  /// natural moment to find out.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _gateStatus == 'pending') {
      _resumeIfApproved();
    }
  }

  /// Waits for cloud activation only when its answer decides where the user lands.
  /// Routing needs only `has_onboarded` from it; a user who already has that flag
  /// locally gains nothing by waiting (activation can take ten seconds or more,
  /// mostly Firebase sign-in and App Check). Bounded either way.
  Future<void> _awaitCloudIfItCanChangeRouting() async {
    final notifier = ref.read(accountProvider.notifier);
    final prefs = await SharedPreferences.getInstance();
    final alreadyOnboarded = (prefs.getBool('has_onboarded') ?? false) || hasEstablishedLocalUser(prefs);
    final cloud = notifier.enableCloudBackup(interactive: true);

    // Already onboarded on this device: the restore cannot change the routing, so
    // enter now and let it finish behind the app.
    if (alreadyOnboarded) {
      print('login: already onboarded — entering now, cloud restore continues');
      return;
    }

    // With no local flag the account looks new, and only the backup can say
    // otherwise. A restore can take the better part of half a minute before
    // `has_onboarded` lands, so wait for the real answer and say why; routing early
    // would send a returning user to onboarding. The cap is generous but finite, so a
    // genuinely new account isn't held at a spinner forever.
    if (mounted) {
      setState(() => _busyNote = 'Checking for your library backup…');
    }
    try {
      await cloud.timeout(const Duration(seconds: 45), onTimeout: () {
        print('login: backup check timed out at 45s — treating as a new account');
        return false;
      });
    } finally {
      if (mounted) setState(() => _busyNote = null);
    }
  }

  Future<void> _resumeIfApproved() async {
    if (_busy || _finishing || !mounted) return;
    if (_gateStatus != 'pending') return;
    if (!await SessionCookieManager().hasAuthCookies()) return;
    if (!mounted) return;

    final notifier = ref.read(accountProvider.notifier);
    setState(() => _recheckingVerdict = true);
    // try/finally so the flag comes down on every outcome (approved, refused, thrown);
    // otherwise the spinner could stay forever.
    final ({String status, String? identity, String? detail}) access;
    try {
      // force: this call exists to notice approval changing since the verdict this page
      // opened with, which is exactly what the cache holds.
      access = await notifier.verifyAccess(force: true);
    } finally {
      if (mounted) setState(() => _recheckingVerdict = false);
    }
    if (!mounted || access.status != 'approved') return;

    _finishing = true;
    setState(() => _busy = true);
    print('gate: approved since last time — entering without a new sign-in');
    try {
      await notifier.registerAccountFromSession(
        force: true,
        fallbackIdentity: access.identity,
      );
      if (!mounted) return;
      await _awaitCloudIfItCanChangeRouting();
      if (!mounted) return;
      await _proceed();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _finishing = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _startLogin() async {
    if (_busy) return;
    HapticService.light();
    setState(() { _busy = true; _failed = false; _failureNote = null; });

    // NATIVE sign-in screen (LoginActivity — a plain WebView, which Google's
    // sign-in accepts where a custom-tab flow is refused).
    bool success = false;
    try {
      success = await _auth.signInWithNativeWebView();
    } catch (_) {
      success = false;
    }

    if (!mounted) return;
    if (success && !_finishing) {
      _finishing = true;
      try {
        final notifier = ref.read(accountProvider.notifier);

        // Approval gate: ask the Worker whether this account may use Auvy before letting
        // it in.
        //
        // `unavailable` (Worker unreachable, or no cookie) is forgiven only for a device
        // approved before for this account, and only within 14 days of the last
        // successful check. Established users keep their music through an outage (playback
        // needs no server); a never-approved device gets no benefit of the doubt, and a
        // revoked user can't keep access by staying offline.
        final access = await notifier.verifyAccess();
        if (!mounted) return;
        final bool tolerated =
            access.status == 'unavailable' && await notifier.withinOfflineGrace();
        if (!mounted) return;
        if (access.status != 'approved' && !tolerated) {
          // For a pending verdict the session is kept, so the user can be let in later with
          // no second sign-in (see _resumeIfApproved); the button below clears it when the
          // user asks to use a different account (LoginActivity skips the account chooser
          // while a Google session is present). `invite_required` does drop the session and
          // bring the chooser back, since a one-tap re-login would retry the same account.
          // Transient verdicts (`unavailable`/`throttled`/`capacity`) keep the session.
          // Revocation (an account that had access) is handled in MainLayout._ejectTo.
          final aboutTheAccount = access.status == 'pending' ||
              access.status == 'invite_required' ||
              access.status == 'blocked' ||
              access.status == 'closed';
          if (!mounted) return;
          setState(() {
            _busy = false;
            _finishing = false;
            _gateStatus = access.status;
            _gateIdentity = access.identity;
            _gateDetail = access.detail;
            _canSwitchAccount = aboutTheAccount;
          });
          return;
        }

        // Register the new cookie session so the account icon shows the signed-in user
        // immediately. The Worker's verified identity is the fallback when account_menu
        // won't answer, so the app doesn't show "Guest" after a successful sign-in.
        await notifier.registerAccountFromSession(
          force: true,
          fallbackIdentity: access.identity,
        );
        if (!mounted) return;
        // Cloud activation, waited on only where it can change the routing —
        // see _awaitCloudIfItCanChangeRouting.
        await _awaitCloudIfItCanChangeRouting();
        if (mounted) await _proceed();
      } catch (_) {
        if (mounted) {
          setState(() {
            _busy = false;
            _finishing = false;
            _failed = true;
          });
        }
      }
    } else {
      setState(() { _busy = false; _failed = true; });
    }
  }

  Future<void> _proceed() async {
    // Re-read the onboarding flag after the cloud restore: a returning user's backup
    // sets has_onboarded=true, so they go straight into the app.
    final prefs = await SharedPreferences.getInstance();
    final hasOnboarded =
        (prefs.getBool('has_onboarded') ?? widget.hasOnboarded) || hasEstablishedLocalUser(prefs);
    print('DIAG: LoginGatePage _proceed: hasOnboarded=$hasOnboarded '
        '(prefs=${prefs.getBool('has_onboarded')}, widget=${widget.hasOnboarded})');
    if (hasOnboarded && !(prefs.getBool('has_onboarded') ?? false)) {
      await prefs.setBool('has_onboarded', true);
    }
    // Into the app: the feed is built now if nothing else has started it (see
    // HomeNotifier.ensureLoaded). Onboarding builds its own.
    if (hasOnboarded) unawaited(ref.read(homeProvider.notifier).ensureLoaded());

    // "No local data" isn't the same as "new user". If the restore failed because the
    // service couldn't be reached, running onboarding would write a fresh profile over
    // the backup about to be restored. So for a transient failure, say so and let the
    // user retry; a definite "no backup" still onboards normally.
    if (!hasOnboarded &&
        ref.read(accountProvider.notifier).cloudActivationUnreachable) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _finishing = false;
        _failed = true;
        _failureNote =
            "Couldn't reach your backup just now — your library is safe. "
            'Check your connection and try again.';
      });
      return;
    }

    if (!mounted) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder(
      pageBuilder: (_, anim, secondary) =>
          hasOnboarded ? const MainLayout() : const OnboardingPage(),
      transitionsBuilder: (_, anim, secondary, child) => FadeTransition(
          opacity: anim.drive(CurveTween(curve: Curves.easeInOut)),
          child: child),
      transitionDuration: const Duration(milliseconds: 700),
    ));
  }

  Widget _column(BuildContext context, Widget page) =>
      DesktopShell.phoneColumn(page);

  /// Auvy's mark: the app icon as a rounded tile, [size] across.
  Widget _mark(double size) => ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.24),
        child: Image.asset('assets/icons/app_icon.webp',
            width: size, height: size, fit: BoxFit.cover, filterQuality: FilterQuality.high),
      );

  /// The hero: the mark on its badge, with what Auvy plays (songs, podcasts,
  /// radio) on three small shapes around it. Sizes and offsets are for a
  /// 300 px stage and scale with [size].
  Widget _stage(SetupColors colors, double size) {
    final k = size / 300;
    Widget badge(int index, ExpressiveShape shape, IconData icon, double across, Offset at) =>
        Transform.translate(
          offset: at * k,
          child: SetupPopIn(
            index: index,
            child: SetupBadge(shape: shape, icon: icon, size: across * k),
          ),
        );
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          SetupHero(
            step: SetupStep.welcome,
            size: SetupHero.large * k,
            colors: colors,
            mark: _mark(SetupHero.large * k * 0.46),
          ),
          badge(1, ExpressiveShape.cookie6, Icons.music_note_outlined, 64, const Offset(-112, -96)),
          badge(2, ExpressiveShape.clover4, Icons.podcasts_rounded, 56, const Offset(116, -104)),
          badge(3, ExpressiveShape.circle, Icons.radio_outlined, 60, const Offset(118, 96)),
        ],
      ),
    );
  }

  /// The small mark and the name, above the headline.
  Widget _brand(SetupColors colors) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _mark(26),
          const SizedBox(width: 8),
          Text('Auvy',
              style: TextStyle(
                  color: colors.primary,
                  fontSize: AuvyTokens.fontLg,
                  fontWeight: FontWeight.w600)),
        ],
      );

  /// A quiet line with a glyph: the small print under the button, or a
  /// warning above it.
  Widget _line(IconData icon, String text, {Color color = AuvyTokens.textMuted}) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 15, color: color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(color: color, fontSize: AuvyTokens.fontXs, height: 1.4)),
          ),
        ],
      );

  /// The Worker's answer about this account, on a card above the button. The
  /// account signed in fine and was then refused, so it never reads as a
  /// failed sign-in (that would send someone waiting on approval into a retry
  /// loop that cannot succeed).
  Widget _verdict() {
    final status = _gateStatus;
    final (IconData icon, String message) = switch (status) {
      'pending' => (
          Icons.hourglass_top_rounded,
          'This account needs to be approved before Auvy can be used.'
        ),
      'device_revoked' => (
          Icons.devices_other_rounded,
          'This device was signed out from another device.'
        ),
      'invite_required' => (
          Icons.key_rounded,
          'Auvy is invite-only. Enter the code you were given, then sign in again.'
        ),
      'blocked' => (Icons.block_rounded, 'Access for this account has been removed.'),
      'closed' => (
          Icons.do_not_disturb_on_outlined,
          'Auvy is not accepting new accounts right now.'
        ),
      'unavailable' => (Icons.cloud_off_rounded, "Couldn't reach the approval service."),
      'throttled' => (
          Icons.schedule_rounded,
          'Too many sign-ins for this account today. Try again tomorrow.'
        ),
      'capacity' => (Icons.schedule_rounded, 'Auvy is at capacity today. Try again tomorrow.'),
      _ => (Icons.info_outline_rounded, 'This account cannot use Auvy at the moment.'),
    };
    const detail = TextStyle(color: AuvyTokens.textSecondary, fontSize: AuvyTokens.fontXs, height: 1.45);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: AuvyTokens.card(radius: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: AuvyTokens.textPrimary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message,
                    style: const TextStyle(
                        color: AuvyTokens.textPrimary,
                        fontSize: AuvyTokens.fontMd,
                        fontWeight: FontWeight.w600,
                        height: 1.4)),
                // The raw reason, for the unreachable case: the only channel
                // that tells a refusal from an outage on the screen itself.
                if (status == 'unavailable' && _gateDetail != null) ...[
                  const SizedBox(height: 6),
                  Text(_gateDetail!,
                      style: TextStyle(
                          color: Colors.orange.withValues(alpha: 0.85),
                          fontSize: 11,
                          fontWeight: FontWeight.w600)),
                ],
                if (_gateIdentity != null) ...[
                  const SizedBox(height: 8),
                  Text(_gateIdentity!,
                      style: const TextStyle(
                          color: AuvyTokens.textPrimary,
                          fontSize: AuvyTokens.fontSm,
                          fontWeight: FontWeight.w600)),
                ],
                if (status == 'pending') ...[
                  const SizedBox(height: 8),
                  const Text(
                      'Send that address to whoever gave you Auvy. '
                      'Once approved, just reopen Auvy — you are let '
                      'straight in, with no need to sign in again.',
                      style: detail),
                ],
                // The code is typed here, not on a screen of its own: the
                // person is already looking at the refusal that asked for it.
                if (status == 'invite_required') ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _inviteCtrl,
                    autocorrect: false,
                    textCapitalization: TextCapitalization.characters,
                    textAlign: TextAlign.center,
                    // The last field on this screen: the action key submits
                    // rather than hunting for a button.
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _startLogin(),
                    style: AuvyTokens.field(const TextStyle(
                        color: AuvyTokens.textPrimary,
                        fontSize: 15,
                        letterSpacing: 2,
                        fontWeight: FontWeight.w600)),
                    decoration: InputDecoration(
                      hintText: 'XXXX-XXXX-XXXX',
                      // The hint shows the code's shape (its only clue to
                      // length), so it has to meet 4.5:1 contrast.
                      hintStyle: AuvyTokens.field(TextStyle(color: Colors.white.withValues(alpha: 0.6), letterSpacing: 2)),
                      filled: true,
                      fillColor: AuvyTokens.raised,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: (v) {
                      // Carried to the next sign-in attempt. Uppercased
                      // because the code alphabet is, and a lowercase paste
                      // should not read as a wrong code.
                      AccountNotifier.pendingInviteCode =
                          v.trim().isEmpty ? null : v.trim().toUpperCase();
                    },
                  ),
                  const SizedBox(height: 8),
                  const Text('Enter the code, then sign in again.', style: detail),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Everything about signing in: what it ran into (if anything), the
  /// button, and the small print.
  Widget _signIn(SetupColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_failed)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: _line(Icons.error_outline_rounded,
                _failureNote ?? "Sign-in didn't complete. Give it another try.",
                color: Colors.orange.withValues(alpha: 0.95)),
          ),
        if (_gateStatus != null && _recheckingVerdict)
          const Padding(
            padding: EdgeInsets.only(bottom: 14),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: AuvyTokens.textPrimary),
                ),
                SizedBox(width: 10),
                Text('Checking your account…',
                    style: TextStyle(
                        color: AuvyTokens.textPrimary,
                        fontSize: AuvyTokens.fontMd,
                        fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        if (_gateStatus != null && !_recheckingVerdict)
          Padding(padding: const EdgeInsets.only(bottom: 14), child: _verdict()),
        if (_busyNote != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(_busyNote!,
                style: const TextStyle(
                    color: AuvyTokens.textSecondary,
                    fontSize: AuvyTokens.fontSm,
                    fontWeight: FontWeight.w600)),
          ),
        SetupActionButton(
          colors: colors,
          busy: _busy,
          label: _gateStatus == 'device_revoked'
              ? 'Sign in again'
              : (_canSwitchAccount ? 'Try a different account' : 'Continue with YouTube'),
          leading: _gateStatus == 'device_revoked'
              ? Icons.login_rounded
              : (_canSwitchAccount ? Icons.switch_account_rounded : null),
          trailing: _gateStatus == 'device_revoked' || _canSwitchAccount
              ? null
              : Icons.arrow_forward_rounded,
          onPressed: () async {
            // Clearing here, not on the verdict, keeps a pending session
            // alive while still giving the chooser back on request: the
            // sign-in window skips it whenever a live Google session sits in
            // its cookie jar.
            if (_canSwitchAccount || _gateStatus == 'device_revoked') {
              await SessionCookieManager().clearCookies();
              if (!mounted) return;
              await ref.read(accountProvider.notifier).resetDeviceSession();
              if (!mounted) return;
            }
            await _startLogin();
          },
        ),
        const SizedBox(height: 18),
        _line(
            Icons.lock_outline_rounded,
            'Auvy never sees your password. Signing in registers '
            'this account and ${DesktopPlatform.isComputer ? 'computer' : 'phone'} '
            'with Auvy for approval.'),
        const SizedBox(height: 10),
        // Use-at-your-own-risk notice, on this screen because this is where a
        // person hands over an account. Auvy uses interfaces the service
        // doesn't publish for third-party apps, and any consequence falls on
        // the signed-in account, so people should know before signing in.
        // Deliberately generic about the mechanism. Quiet text beside the
        // privacy line, not a blocking consent dialog.
        _line(
            Icons.info_outline_rounded,
            'Use at your own risk. Auvy is an independent, '
            'unofficial app and is not affiliated with any '
            'music service. It reaches them through interfaces '
            'not intended for third-party apps, which may stop '
            'working or affect the account you sign in with.'),
        // What is sent and kept, readable before anything is: the same
        // statement as Settings → Privacy → Terms & data.
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              HapticService.selection();
              Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const TermsPage()));
            },
            style: TextButton.styleFrom(
              padding: const EdgeInsets.only(left: 23, right: 8),
              foregroundColor: AuvyTokens.textSecondary,
            ),
            child: const Text('What Auvy sends and keeps',
                style: TextStyle(
                    fontSize: AuvyTokens.fontXs,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.underline,
                    decorationColor: AuvyTokens.textMuted)),
          ),
        ),
      ],
    );
  }


  /// The computer's sign-in: the artwork large in the left half of the
  /// window, and Auvy, the welcome and signing in, vertically centred in a
  /// reading-width column on the right, as a desktop app's first screen is.
  Widget _computerLayout(SetupColors colors, Widget copy) {
    return DynamicBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            Positioned.fill(child: SetupBackdrop(step: SetupStep.welcome)),
            SafeArea(
              child: Row(
                children: [
                  Expanded(
                    flex: 11,
                    child: LayoutBuilder(
                      builder: (context, box) => Center(
                        child: _stage(colors,
                            math.min(box.maxWidth * 0.72, box.maxHeight * 0.62).clamp(240.0, 440.0)),
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 10,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(8, 40, 48, 40),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _brand(colors),
                              const SizedBox(height: 14),
                              copy,
                              const SizedBox(height: 32),
                              _signIn(colors),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SetupColors(ref.watch(themeProvider));
    // The computer layout says plainly what Auvy is; the phones keep their
    // headline.
    final copy = SetupCopy(
      display: true,
      title: 'Millions of songs.\nZero interruptions.',
      subtitle: 'Welcome to Auvy — your music, podcasts and radio, beautifully in one place.',
    );

    // A computer window: the artwork and the words side by side
    // (_computerLayout). The phones, and a narrow computer window (a
    // phone-width column centred in it, DesktopShell.phoneColumn), stack them.
    if (DesktopShell.computer(context)) return _computerLayout(colors, copy);
    return DynamicBackground(
      child: _column(
        context,
        Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            children: [
              Positioned.fill(child: SetupBackdrop(step: SetupStep.welcome)),
              SafeArea(
                child: LayoutBuilder(
                        builder: (context, viewport) {
                          final stage = (viewport.maxHeight * 0.36).clamp(180.0, 300.0);
                          // A tall screen (a tablet): the artwork and the words
                          // together in the middle, not at the two ends with
                          // the screen's height between them.
                          final tall = viewport.maxHeight > 960;
                          return SingleChildScrollView(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(minHeight: viewport.maxHeight),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                                child: Column(
                                  mainAxisAlignment:
                                      tall ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Center(child: _stage(colors, stage)),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const SizedBox(height: 24),
                                        _brand(colors),
                                        const SizedBox(height: 10),
                                        copy,
                                        const SizedBox(height: 24),
                                        _signIn(colors),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
