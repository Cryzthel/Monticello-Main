import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

import 'package:monticello_villas_app/core/theme/app_theme.dart';
import 'package:monticello_villas_app/core/widgets/leaf_loader.dart';
import 'package:monticello_villas_app/core/widgets/staged_progress.dart'
    show AnimatedCheckmark;
import 'package:monticello_villas_app/features/auth/widgets/verification_lock.dart';
import 'package:monticello_villas_app/features/panic_button/services/panic_alert_service.dart';
import 'package:monticello_villas_app/features/panic_button/models/sos_payload.dart';
import 'package:monticello_villas_app/features/panic_button/services/sos_alert_status.dart';
import 'package:monticello_villas_app/features/panic_button/services/sos_sms_fallback.dart';
import 'package:monticello_villas_app/features/panic_button/services/sos_sms_recipients.dart';

/// Opens the emergency countdown over whatever the resident was doing.
///
/// The sheet arms ITSELF. Tapping SOS is the trigger — there is no second
/// button to press inside, because a resident reaching for the panic control
/// has already decided, and asking them to confirm on a screen they have never
/// seen before is asking them to read during an emergency. The five seconds are
/// the confirmation, and they run in the resident's favour: doing nothing sends
/// the alert, and only a deliberate hold stops it.
///
/// [dispatcher] and [smsComposer] exist for tests, which must be able to drive
/// the whole timing, cancellation and offline flow without a Firebase app, a
/// GPS fix or a messaging app.
///
/// ── NO SIGNAL: THE SMS FALLBACK ─────────────────────────────────────────
/// When the alert cannot reach the server — no connection at all, or no
/// acknowledgement within the first-send timeout (five seconds) — it is queued on
/// the phone and a "No Internet Connection" prompt offers to text it to the
/// guardhouse numbers in [SosSmsRecipients]. Dismissable: the queued alert
/// still sends itself when the connection returns, and the same "Send SMS
/// alert" button stays on the sheet.
///
/// ── LOCKED FOR AN UNVERIFIED ACCOUNT ─────────────────────────────────────
/// Like filing a report, raising an SOS needs an account the HOA office has
/// verified (the user's decision, 2026-10-18). A resident whose standing we
/// have OBSERVED as pending or rejected gets the sheet in its locked form:
/// no countdown, and the reason.
/// [verification] reads the standing; it is checked on open, on every tick
/// of the countdown and once more right before dispatch, so a status that
/// lands mid-countdown still stops the alert. An UNKNOWN standing does not
/// lock — see [ResidentVerificationX.locksReporting] for why a check that
/// could not be made must not read as "not verified".
Future<void> showSosCountdown(
  BuildContext context, {
  Future<SosDispatchReceipt> Function()? dispatcher,
  SosStatusStream? statusStream,
  ResidentVerification Function()? verification,
  Future<bool> Function(SosPayload payload, SmsRecipient to)? singleComposer,
  Future<bool> Function(SosPayload payload, List<SmsRecipient> to)? groupComposer,
  Future<bool> Function()? offlineCheck,
}) async {
  final stream = statusStream ?? watchSosAlert;
  final handoff = await showModalBottomSheet<_OfflineHandoff>(
    context: context,
    // None of the usual escape hatches. A barrier tap, a downward drag or a
    // back gesture must not abort an alert that is already counting down —
    // those are exactly the motions a phone makes in a pocket or a struggle.
    // The hold-to-cancel control is the only way out, and that is on purpose.
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _SosCountdownSheet(
      dispatcher: dispatcher ?? PanicAlertService.dispatch,
      statusStream: stream,
      verification: verification ?? cachedResidentVerification,
      offlineCheck: offlineCheck ?? PanicAlertService.isOffline,
    ),
  );
  // ── NO SIGNAL: ONE MODAL, NOTHING ELSE ─────────────────────────────────
  // The sheet closed itself and handed the alert over: from here the only
  // thing on screen is "No Internet Connection" (2026-10-29, by request —
  // the sheet's own offline state and its "saved on this phone" copy were a
  // second, competing surface). The alert is still queued and sends itself.
  if (handoff == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _NoInternetDialog(
      payload: handoff.payload,
      singleComposer: singleComposer ?? SosSmsFallback.composeTo,
      groupComposer: groupComposer ?? SosSmsFallback.composeToAll,
      statusStream: stream,
    ),
  );
}

/// What the sheet hands over when it closes for want of a connection: the
/// alert, or the promise of it while the GPS fix and save finish.
class _OfflineHandoff {
  const _OfflineHandoff(this.payload);

  final Future<SosPayload> payload;
}

/// `queued` is a success state, not a failure one — the alert is on disk and
/// the sync service owns it from here. It is separate from `sent` only so the
/// sheet can avoid claiming the guardhouse has seen something it has not.
enum _Phase { counting, sending, sent, queued, failed }

class _SosCountdownSheet extends StatefulWidget {
  const _SosCountdownSheet({
    required this.dispatcher,
    required this.statusStream,
    required this.verification,
    required this.offlineCheck,
  });

  /// Whether the phone has no network at all. See [showSosCountdown].
  final Future<bool> Function() offlineCheck;

  /// The resident's standing as last observed. See [showSosCountdown].
  final ResidentVerification Function() verification;

  final Future<SosDispatchReceipt> Function() dispatcher;

  /// The live feed for one alert: `watchSosAlert` in the app, a fake in
  /// tests. See [_SosCountdownSheetState._watch].
  final SosStatusStream statusStream;

  @override
  State<_SosCountdownSheet> createState() => _SosCountdownSheetState();
}

class _SosCountdownSheetState extends State<_SosCountdownSheet>
    with TickerProviderStateMixin {
  /// Grace period before the alert goes out.
  static const Duration countdown = Duration(seconds: 5);

  /// How long "cancel" has to be held.
  static const Duration holdToCancel = Duration(seconds: 1);

  /// ONE clock for both the ring and the digit.
  ///
  /// A `Timer.periodic` for the number plus an animation for the ring is two
  /// clocks that drift apart within a second or two, and the resident then
  /// watches a ring that is nearly empty above a digit that still says 2.
  /// Everything here derives from this controller's value.
  late final AnimationController _clock;

  /// Drives the cancel button's fill while held.
  late final AnimationController _hold;

  /// Slow pulse behind the ring — the only purely decorative animation here.
  late final AnimationController _pulse;

  _Phase _phase = _Phase.counting;
  int _lastTick = 5;

  /// Set the moment a cancel is accepted, before the pop actually happens.
  /// Without it a second hold landing in the same frame could pop twice.
  bool _closing = false;

  /// Set when the account's standing locks SOS. The sheet then shows
  /// [_SosLockedBody] instead of anything below, and nothing is dispatched.
  ResidentVerification? _locked;

  /// True (and the sheet switched to its locked form) when the standing now
  /// locks SOS.
  bool _lockIfUnverified() {
    if (_locked != null) return true;
    final standing = widget.verification();
    if (!standing.locksReporting) return false;
    _clock.stop();
    _hold.stop();
    if (mounted) setState(() => _locked = standing);
    return true;
  }

  int get _secondsLeft =>
      (countdown.inSeconds * (1 - _clock.value)).ceil().clamp(0, countdown.inSeconds);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced motion: the halo and the dot hold still. The countdown ring and
    // the number still count — they are the information, not decoration.
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
      _pulse.value = 0;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void initState() {
    super.initState();

    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);

    _hold = AnimationController(vsync: this, duration: holdToCancel)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) _cancel();
      });

    _clock = AnimationController(vsync: this, duration: countdown)
      ..addListener(_onTick)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) _dispatch();
      });

    final standing = widget.verification();
    if (standing.locksReporting) {
      // No countdown, and no firm "it's armed" tap: nothing was armed.
      _locked = standing;
      HapticFeedback.selectionClick();
      return;
    }

    // The modal may never ask for the payload; a failure nobody awaits must
    // not surface as an unhandled async error.
    unawaited(_payloadReady.future.then((_) {}, onError: (Object _) {}));

    // The guardhouse numbers, fetched while the countdown runs: if this alert
    // ends up needing the SMS fallback, the list is as fresh as it can be.
    unawaited(SosSmsRecipients.refresh());

    // A firm tap the instant the sheet appears, so the resident knows the
    // trigger registered before they have looked at the screen.
    HapticFeedback.heavyImpact();
    _clock.forward();
  }

  void _onTick() {
    if (_phase == _Phase.counting && _lockIfUnverified()) return;
    final left = _secondsLeft;
    if (left == _lastTick) return;
    _lastTick = left;
    if (left > 0) {
      // One tick per second — the tactile metronome that tells a resident the
      // alert is still coming while the phone is at their side.
      HapticFeedback.mediumImpact();
    }
    setState(() {});
  }

  /// The alert this sheet raised, once it has; what its document says now.
  String? _alertId;

  /// Completes with the alert once the dispatch has built it (GPS included),
  /// so the offline modal's SMS can wait for it rather than go without.
  final Completer<SosPayload> _payloadReady = Completer<SosPayload>();

  /// The sheet has closed itself and handed the alert to the offline modal.
  bool _handedOff = false;

  /// Closes the sheet and leaves the "No Internet Connection" modal as the
  /// only thing on screen. `pop`, not `maybePop`: the sheet's PopScope guards
  /// against an accidental back gesture, not against this.
  void _handOff() {
    if (_handedOff || !mounted) return;
    _handedOff = true;
    HapticFeedback.heavyImpact();
    Navigator.of(context).pop(_OfflineHandoff(_payloadReady.future));
  }
  SosAlertStatus _status = SosAlertStatus.unknown;
  StreamSubscription<SosAlertStatus>? _statusSub;

  /// Follows `panic_alerts/{alertId}` for as long as the sheet is open.
  ///
  /// -- WHAT THIS CHANGES ON SCREEN --
  /// The tracker under the caption, step by step, and nothing else is
  /// inferred from it. Plus one transition: a QUEUED alert whose document
  /// reaches the server (the sync service landed it while the sheet was
  /// still open) becomes SENT. The resident was told "the guardhouse has not
  /// seen it yet"; leaving that up once the guardhouse has would be the
  /// sheet misleading them in the other direction.
  ///
  /// -- AND IT RESUBSCRIBES WHEN THE FEED ENDS --
  /// firestore.rules lets a resident read an alert only by checking
  /// `resource.data.residentUid`, which DENIES a listen on a document that
  /// does not exist yet. A queued alert's document does not exist until the
  /// sync service lands it, so the first listen can be refused, and a refused
  /// snapshot stream closes for good. Without a retry the tracker would sit
  /// on "Waiting for signal" after the alert had in fact landed. Every
  /// [_retryDelay] while the sheet is open and the alert unresolved, it asks
  /// again; once the document exists the listen is allowed.
  static const Duration _retryDelay = Duration(seconds: 5);
  Timer? _resubscribe;

  void _watch(String alertId, {bool fresh = true}) {
    _resubscribe?.cancel();
    _statusSub?.cancel();
    if (fresh) _status = SosAlertStatus.unknown;
    _statusSub = widget.statusStream(alertId).listen(
      (status) {
        if (!mounted) return;
        final newlyResponded = status.responded && !_status.responded;
        final newlyLanded =
            _phase == _Phase.queued && status.serverAcknowledged;
        setState(() {
          _status = status;
          if (newlyLanded) _phase = _Phase.sent;
        });
        // A guard taking the alert is the moment the resident is waiting
        // for; it should be felt even with the phone held at their side.
        if (newlyResponded || newlyLanded) HapticFeedback.heavyImpact();
      },
      // The production stream already swallows its errors; this covers any
      // other feed. A dead tracker is no reason to take the sheet down.
      onError: (Object _) {},
      onDone: () {
        if (!mounted || _status.resolved) return;
        _resubscribe = Timer(_retryDelay, () {
          if (mounted) _watch(alertId, fresh: false);
        });
      },
    );
  }

  @override
  void dispose() {
    _resubscribe?.cancel();
    _statusSub?.cancel();
    _clock.dispose();
    _hold.dispose();
    _pulse.dispose();
    super.dispose();
  }

  void _cancel() {
    if (_phase != _Phase.counting || _closing) return;
    _closing = true;
    _clock.stop();
    HapticFeedback.heavyImpact();

    // Popped AFTER the frame, not inside the hold controller's status
    // listener. Tearing the sheet down mid-callback disposes the very
    // AnimationController that is still notifying its listeners, and the
    // finger has not lifted yet — the button's onTapUp would then reverse a
    // disposed controller.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  Future<void> _dispatch() async {
    if (!mounted) return;
    // The last check before anything is written.
    if (_lockIfUnverified()) return;
    setState(() => _phase = _Phase.sending);
    // No network at all: the prompt comes up NOW, not after the GPS fix and
    // the save that the dispatch below still has to do. Its "Send SMS Alert"
    // waits for that payload, so the text still carries the location.
    unawaited(widget.offlineCheck().then((offline) {
      if (offline && mounted && _phase == _Phase.sending) _handOff();
    }).catchError((Object _) {}));
    try {
      final receipt = await widget.dispatcher();
      // Before the mounted check: the sheet may already have handed off, and
      // the modal it left behind is waiting on this for the SMS.
      if (!_payloadReady.isCompleted) _payloadReady.complete(receipt.payload);
      if (!mounted) return;
      // ── THE SERVER SAID NO ────────────────────────────────────────────────
      // The app's own check passed (the standing was unknown, so it could not
      // lock), but firestore.rules refused the alert because the account is
      // not verified. Same locked form as an observed pending account, never
      // "saved, will send itself": nothing is queued, and nothing will send.
      // The cached standing names which lock it is when it is known; when it
      // is not, pending is the common case and the copy that fits it.
      if (receipt.outcome == SosDispatchOutcome.refused) {
        final known = widget.verification();
        setState(() => _locked = known.locksReporting
            ? known
            : ResidentVerification.pending);
        HapticFeedback.heavyImpact();
        return;
      }
      if (receipt.outcome == SosDispatchOutcome.queued) {
        _handOff();
        return;
      }
      setState(() {
        _alertId = receipt.alertId;
        _phase = _Phase.sent;
      });
      HapticFeedback.heavyImpact();
      _watch(receipt.alertId);
    } catch (err) {
      if (!_payloadReady.isCompleted) _payloadReady.completeError(err);
      if (!mounted) return;
      setState(() => _phase = _Phase.failed);
      HapticFeedback.heavyImpact();
    }
  }

  Future<void> _retry() async {
    setState(() => _phase = _Phase.sending);
    await _dispatch();
  }

  @override
  Widget build(BuildContext context) {
    final locked = _locked;
    if (locked != null) {
      return _SheetSurface(child: _SosLockedBody(standing: locked));
    }
    return PopScope(
      // Same reasoning as the barrier: a back gesture must not silently abort
      // an alert. Once dispatched the sheet pops normally via Done.
      canPop: _phase == _Phase.sent ||
          _phase == _Phase.queued ||
          _phase == _Phase.failed,
      child: _SheetSurface(
        // ── CENTRED RING, LEFT-ALIGNED TEXT ─────────────────────────────────
        // The ring (or the outcome badge) is centred: it is the one graphic on
        // the sheet, and a timer off to one side reads as misplaced. Every
        // line of text — the status header and the caption beneath the ring —
        // shares the left edge. Centred, the caption's two or three lines of
        // instructions read under stress were a ragged block with no edge for
        // the eye to return to.
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _header(),
            const SizedBox(height: 20),
            Center(child: _dial()),
            const SizedBox(height: 20),
            _caption(),
            if (_alertId != null &&
                (_phase == _Phase.sent || _phase == _Phase.queued)) ...[
              const SizedBox(height: 16),
              _SosTracker(
                status: _status,
                delivered: _phase == _Phase.sent,
              ),
            ],
            const SizedBox(height: 24),
            _action(),
          ],
        ),
      ),
    );
  }

  /// One place deciding what colour the outcome is, so the glyph and the label
  /// cannot end up disagreeing about whether the alert got through.
  Color get _outcomeTint => switch (_phase) {
        _Phase.sent => AppColors.success,
        _Phase.queued => AppColors.warning,
        _ => AppColors.panicOxblood,
      };

  Widget _header() {
    final counting = _phase == _Phase.counting;
    return Row(
      children: [
        Icon(
          switch (_phase) {
            _Phase.sent => PhosphorIconsFill.shieldCheck,
            _Phase.queued => PhosphorIconsFill.cloudSlash,
            _ => PhosphorIconsFill.siren,
          },
          size: 18,
          color: _outcomeTint,
        ),
        const SizedBox(width: 8),
        Text(
          switch (_phase) {
            _Phase.counting => 'EMERGENCY ALERT',
            _Phase.sending => 'SENDING ALERT',
            _Phase.sent => 'SECURITY NOTIFIED',
            _Phase.queued => 'NO INTERNET CONNECTION',
            _Phase.failed => 'ALERT NOT SENT',
          },
          style: sfPro(
            fontSize: AppFontSize.caption,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.2,
            color: _outcomeTint,
          ),
        ),
        if (counting) ...[
          const SizedBox(width: 8),
          FadeTransition(
            opacity: Tween<double>(begin: 0.25, end: 1).animate(_pulse),
            child: const DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.panicOxblood,
              ),
              child: SizedBox(width: 7, height: 7),
            ),
          ),
        ],
      ],
    );
  }

  /// The countdown ring, or the outcome glyph once the alert has resolved.
  Widget _dial() {
    if (_phase == _Phase.sent ||
        _phase == _Phase.queued ||
        _phase == _Phase.failed) {
      final ok = _phase != _Phase.failed;
      final tint = _outcomeTint;
      // Smaller than the countdown ring: the number was the thing to read,
      // the outcome is the title and caption, and the badge only confirms it.
      //
      // The check is DRAWN (AnimatedCheckmark), not the Phosphor glyph it
      // replaces. The glyph's artwork sits low and left of its own em box,
      // so in a circle it looked dropped off-centre; a stroked path is
      // centred by construction, and drawing itself on (~380ms) is the one
      // moment of motion that says "this just happened".
      return Container(
        width: 88,
        height: 88,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: tint.withValues(alpha: 0.12),
          border: Border.all(color: tint, width: 2),
        ),
        child: ok
            ? AnimatedCheckmark(color: tint, size: 40)
            : Icon(PhosphorIconsBold.warning, size: 38, color: tint),
      );
    }

    return AnimatedBuilder(
      animation: Listenable.merge([_clock, _pulse]),
      builder: (context, _) {
        return SizedBox(
          width: 132,
          height: 132,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Pulsing halo, sized off the pulse controller so it breathes.
              Container(
                width: 118 + (_pulse.value * 14),
                height: 118 + (_pulse.value * 14),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.panicOxblood
                      .withValues(alpha: 0.10 * (1 - _pulse.value)),
                ),
              ),
              CustomPaint(
                size: const Size(132, 132),
                painter: _RingPainter(progress: 1 - _clock.value),
              ),
              if (_phase == _Phase.sending)
                // The app's one waiting mark, so "sending" on the emergency
                // sheet looks like every other wait the resident has seen.
                const LeafLoader(size: 34, color: AppColors.panicOxblood)
              else
                Text(
                  '$_secondsLeft',
                  style: sfPro(
                    // THE ONE DELIBERATE EXCEPTION to AppFontSize. This
                    // numeral is not text on a screen, it is the dial inside
                    // a 132pt ring — it is sized to that ring, and the next
                    // step down (AppFontSize.hero, 28) would leave it
                    // floating in the middle of one. Every other size in the
                    // app is a step of the scale; if a second exception ever
                    // seems necessary, it is probably a missing scale step.
                    fontSize: 54,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                    height: 1,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _caption() {
    final text = switch (_phase) {
      _Phase.counting =>
        'Alerting security in $_secondsLeft second${_secondsLeft == 1 ? '' : 's'}.\n'
            'Your location and property details will be sent.',
      _Phase.sending => 'Sending your location and property details…',
      // "en route" was a claim this sheet cannot make — the write landing in
      // Firestore says a record exists, not that anyone has read it or left
      // the guardhouse. Same problem the panic screen's fabricated "ETA 2
      // minutes" had, and the same fix: say what happened.
      _Phase.sent =>
        'Security has your alert, with your location and property details.\n'
            'Stay where you are if it is safe to do so.',
      // Not shown in practice: a queued alert closes the sheet and the
      // No Internet Connection modal takes over (see _handOff).
      _Phase.queued => 'The guardhouse has not received your alert yet.',
      _Phase.failed =>
        'The alert could not be sent. Check your connection and try again, '
            'or call the security hotline.',
    };

    return Text(
      text,
      textAlign: TextAlign.left,
      style: sfPro(
        fontSize: AppFontSize.callout,
        color: AppColors.textPrimary,
        height: 1.45,
      ),
    );
  }

  Widget _action() {
    switch (_phase) {
      case _Phase.counting:
        return _HoldToCancelButton(hold: _hold);
      case _Phase.sending:
        return const SizedBox(height: 54);
      case _Phase.sent:
        return _FlatButton(
          label: 'Done',
          background: AppColors.success,
          foreground: AppColors.background,
          onTap: () => Navigator.of(context).pop(),
        );
      case _Phase.queued:
        return _FlatButton(
          label: 'Done',
          background: AppColors.backgroundElevated,
          foreground: AppColors.textSecondary,
          onTap: () => Navigator.of(context).pop(),
        );
      case _Phase.failed:
        return Row(
          children: [
            Expanded(
              child: _FlatButton(
                label: 'Close',
                background: AppColors.backgroundElevated,
                foreground: AppColors.textSecondary,
                onTap: () => Navigator.of(context).pop(),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _FlatButton(
                label: 'Try again',
                background: AppColors.panicOxblood,
                foreground: Colors.white,
                onTap: _retry,
              ),
            ),
          ],
        );
    }
  }
}

/// The sheet's panel: one surface for the countdown and the locked form, so
/// the two cannot drift apart in fill, radius or inset.
class _SheetSurface extends StatelessWidget {
  const _SheetSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
          24, 18, 24, 24 + MediaQuery.of(context).padding.bottom),
      decoration: const BoxDecoration(
        color: AppColors.backgroundSecondary,
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
        border: Border(
          top: BorderSide(color: AppColors.glassBorderLight),
        ),
      ),
      child: child,
    );
  }
}

/// SOS for an account that is not verified: why it is unavailable.
///
/// Same layout as the live sheet (left-aligned header, centred badge,
/// left-aligned caption, actions at the foot), so a resident who has seen
/// one recognises the other. The badge is a lock, not a warning: nothing has
/// gone wrong, the control simply is not available to this account yet.
///
/// The "Call main gate" button that used to lead this sheet was removed by
/// request (2026-10-29); the copy points to 911 instead.
class _SosLockedBody extends StatelessWidget {
  const _SosLockedBody({required this.standing});

  final ResidentVerification standing;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(PhosphorIconsFill.lockSimple,
                size: 18, color: AppColors.textSecondary),
            const SizedBox(width: 8),
            Text(
              'SOS UNAVAILABLE',
              style: sfPro(
                fontSize: AppFontSize.caption,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Center(
          child: Container(
            width: 88,
            height: 88,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.textSecondary.withValues(alpha: 0.10),
              border: Border.all(color: AppColors.borderNeutral, width: 2),
            ),
            child: const Icon(PhosphorIconsBold.lockSimple,
                size: 36, color: AppColors.textSecondary),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          standing.lockHeadline,
          style: sfPro(
            fontSize: AppFontSize.headline,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
            letterSpacing: -0.2,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          standing.sosLockBody,
          style: sfPro(
            fontSize: AppFontSize.callout,
            color: AppColors.textSecondary,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 24),
        _FlatButton(
          label: 'Close',
          background: AppColors.backgroundElevated,
          foreground: AppColors.textSecondary,
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

/// "No Internet Connection" — the ONLY thing on screen once an SOS cannot
/// reach the server: the sheet has closed itself (see `_handOff`).
///
///   Send SMS Alert → the guard list (2026-10-30, by request): one row per
///                    guardhouse number. Tapping a guard opens the SMS app
///                    addressed to THAT guard alone, with the alert written —
///                    one recipient, so no messaging app can fail to start the
///                    conversation over how several numbers are separated.
///                    The list stays up to text another guard.
///   Close          → closes; the queued alert still sends itself.
///
/// It also watches the alert: if the queue gets it through while this is
/// open, the modal says it was delivered instead of asking for an SMS that
/// is no longer needed.
class _NoInternetDialog extends StatefulWidget {
  const _NoInternetDialog({
    required this.payload,
    required this.singleComposer,
    required this.groupComposer,
    required this.statusStream,
  });

  final Future<SosPayload> payload;
  final Future<bool> Function(SosPayload payload, SmsRecipient to) singleComposer;

  /// Opens one composer for every guard picked. The fallback when it will
  /// not open is [singleComposer] with the first of them.
  final Future<bool> Function(SosPayload payload, List<SmsRecipient> to) groupComposer;
  final SosStatusStream statusStream;

  @override
  State<_NoInternetDialog> createState() => _NoInternetDialogState();
}

class _NoInternetDialogState extends State<_NoInternetDialog> {
  bool _delivered = false;

  /// Showing the guard list (after "Send SMS Alert").
  bool _choosing = false;

  /// The guards picked to text. Keyed by number, which is what identifies a
  /// row — two guardhouse lines can share a label ("Gate"), never a number.
  final Set<String> _selected = {};

  /// True while a composer is being opened, and the guards already sent to.
  bool _opening = false;
  final Set<String> _texted = {};
  String? _error;
  StreamSubscription<SosAlertStatus>? _sub;
  Timer? _relisten;

  @override
  void initState() {
    super.initState();
    widget.payload.then((p) {
      if (mounted) _watch(p.alertId);
    }, onError: (Object _) {});
  }

  // A listen on a document that does not exist yet is refused by the rules
  // and closes; ask again every few seconds while the modal is open.
  void _watch(String alertId) {
    _sub?.cancel();
    _sub = widget.statusStream(alertId).listen(
      (status) {
        if (!mounted || !status.serverAcknowledged || _delivered) return;
        HapticFeedback.heavyImpact();
        setState(() => _delivered = true);
      },
      onError: (Object _) {},
      onDone: () {
        if (!mounted || _delivered) return;
        _relisten = Timer(const Duration(seconds: 5), () {
          if (mounted) _watch(alertId);
        });
      },
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    _relisten?.cancel();
    super.dispose();
  }

  void _send() => setState(() {
        _choosing = true;
        _error = null;
      });

  /// The guards currently ticked, in roster order (not tap order), so the
  /// composer's recipient list reads the same way the list on screen does.
  List<SmsRecipient> get _chosen =>
      [for (final g in SosSmsRecipients.current) if (_selected.contains(g.number)) g];

  void _toggle(SmsRecipient guard) {
    HapticFeedback.selectionClick();
    setState(() {
      _error = null;
      if (!_selected.remove(guard.number)) _selected.add(guard.number);
    });
  }

  /// Select-all / clear-all. The control mirrors the rows and the rows mirror
  /// it: there is one source of truth ([_selected]) and both read from it, so
  /// they cannot disagree.
  void _toggleAll() {
    final all = SosSmsRecipients.current;
    HapticFeedback.selectionClick();
    setState(() {
      _error = null;
      if (_selected.length == all.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(all.map((g) => g.number));
      }
    });
  }

  /// Opens ONE composer addressed to every ticked guard.
  ///
  /// If the multi-recipient composer will not open — a messaging app that
  /// refuses the list — it falls back to one composer for the first guard
  /// rather than failing outright, because in this situation reaching one
  /// guard beats reaching none.
  Future<void> _sendToSelected() async {
    if (_opening || _selected.isEmpty) return;
    final chosen = _chosen;
    setState(() {
      _opening = true;
      _error = null;
    });
    SosPayload? payload;
    try {
      // Built while the countdown ran; at most a few seconds more for the
      // GPS fix if Send was pressed straight away.
      payload = await widget.payload.timeout(const Duration(seconds: 8));
    } catch (_) {
      payload = null;
    }

    var opened = false;
    if (payload != null) {
      opened = await widget.groupComposer(payload, chosen);
      if (!opened && chosen.length > 1) {
        opened = await widget.singleComposer(payload, chosen.first);
      }
    }

    if (!mounted) return;
    setState(() {
      _opening = false;
      if (opened) {
        _texted.addAll(chosen.map((g) => g.number));
        _selected.clear();
      } else {
        _error = payload == null
            ? "Your alert couldn't be prepared. Call the guardhouse if you can."
            : "This phone couldn't open a messaging app. Call the guardhouse if you can.";
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final delivered = _delivered;
    if (_choosing && !delivered) return _guardPicker(context);
    return AlertDialog(
      backgroundColor: AppColors.backgroundSecondary,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        side: const BorderSide(color: AppColors.innerStroke),
      ),
      icon: Icon(
        delivered ? PhosphorIconsFill.shieldCheck : PhosphorIconsFill.wifiSlash,
        size: 30,
        color: delivered ? AppColors.success : AppColors.panicOxblood,
      ),
      title: Text(
        delivered ? 'Alert delivered' : 'No Internet Connection',
        textAlign: TextAlign.center,
        style: sfPro(fontSize: AppFontSize.headline, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            delivered
                ? 'Your connection came back and security has your alert, with your '
                    'location and property details.'
                : "We couldn't reach emergency servers over mobile data. Would you like to "
                    'send an Emergency SMS alert to guardhouse personnel instead?',
            textAlign: TextAlign.center,
            style: sfPro(fontSize: AppFontSize.body, color: AppColors.textSecondary, height: 1.45),
          ),
          if (_error != null && !delivered) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: sfPro(fontSize: AppFontSize.footnote, color: AppColors.dangerInk, height: 1.4),
            ),
          ],
        ],
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      actionsAlignment: delivered ? MainAxisAlignment.center : MainAxisAlignment.end,
      actions: delivered
          ? [
              ElevatedButton(
                onPressed: () => Navigator.of(context).pop(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.success,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                ),
                child: Text('Done',
                    style: sfPro(fontSize: AppFontSize.body, fontWeight: FontWeight.w700, color: Colors.white)),
              ),
            ]
          : [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text('Close',
                    style: sfPro(fontSize: AppFontSize.body, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
              ),
              ElevatedButton.icon(
                onPressed: _send,
                icon: const Icon(PhosphorIconsBold.chatText, size: 16),
                label: Text('Send SMS Alert',
                    style: sfPro(fontSize: AppFontSize.body, fontWeight: FontWeight.w700, color: Colors.white)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.panicOxblood,
                  disabledBackgroundColor: AppColors.panicOxblood.withValues(alpha: 0.6),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                ),
              ),
            ],
    );
  }
}

extension on _NoInternetDialogState {
  /// "Text the guardhouse": pick the guards, then open one message.
  ///
  /// ── WHY PICKING, AND NOT A TAP PER GUARD ───────────────────────
  ///
  /// This list used to send on tap, one guard at a time, which meant a
  /// resident in an emergency opened the messaging app, pressed Send, came
  /// back, tapped the next guard, and repeated. Selecting first and sending
  /// once is fewer actions at the worst possible moment, and "Select all" is
  /// one of them.
  ///
  /// [_selected] is the only state: the Select-all control and every row read
  /// from it, so ticking the last guard ticks Select all and unticking any
  /// guard unticks it, with nothing to keep in step by hand.
  Widget _guardPicker(BuildContext context) {
    final guards = SosSmsRecipients.current;
    final chosen = _selected.length;
    final allChosen = chosen == guards.length && guards.isNotEmpty;

    return AlertDialog(
      backgroundColor: AppColors.backgroundSecondary,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        side: const BorderSide(color: AppColors.innerStroke),
      ),
      titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
      contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      title: Column(
        children: [
          Text(
            'Text the guardhouse',
            textAlign: TextAlign.center,
            style: displayFont(
              fontSize: AppFontSize.headline,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Choose who to text, then press Send in your messaging app.',
            textAlign: TextAlign.center,
            style: sfPro(
              fontSize: AppFontSize.footnote,
              color: AppColors.textSecondary,
              height: 1.45,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: double.maxFinite,
        // SCROLLABLE, because an AlertDialog's content is not by default.
        // Three guards is the most an administrator can save, but their names
        // come from a 60-character field, and on a small phone three long
        // names plus the Select-all row and the note above them are taller
        // than the dialog. Unscrolled that is a bottom overflow: in release
        // no exception, just a row of guards the resident cannot reach — in
        // the one screen where not reaching a guard is the whole problem.
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SelectAllRow(
                allChosen: allChosen,
                chosen: chosen,
                total: guards.length,
                onTap: _opening ? null : _toggleAll,
              ),
              const SizedBox(height: 4),
              for (final g in guards)
                _GuardRow(
                  guard: g,
                  selected: _selected.contains(g.number),
                  texted: _texted.contains(g.number),
                  onTap: _opening ? null : () => _toggle(g),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
                  child: Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: sfPro(
                      fontSize: AppFontSize.footnote,
                      color: AppColors.dangerInk,
                      height: 1.4,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      actions: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 48,
              child: FilledButton(
                onPressed: (_opening || chosen == 0) ? null : _sendToSelected,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.panicOxblood,
                  disabledBackgroundColor: AppColors.panicOxblood.withValues(alpha: 0.35),
                  foregroundColor: Colors.white,
                  disabledForegroundColor: Colors.white70,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                ),
                child: _opening
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : Text(
                        // The count is in the button because the button is
                        // what the resident is about to press: "Text 3 guards"
                        // says what will happen without reading the list back.
                        switch (chosen) {
                          0 => 'Choose a guard',
                          1 => 'Text 1 guard',
                          _ => 'Text $chosen guards',
                        },
                        style: sfPro(
                          fontSize: AppFontSize.body,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: _opening ? null : () => Navigator.of(context).pop(),
              child: Text(
                'Done',
                style: sfPro(
                  fontSize: AppFontSize.body,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// The Select-all control: a tick, a label, and how many are chosen.
class _SelectAllRow extends StatelessWidget {
  const _SelectAllRow({
    required this.allChosen,
    required this.chosen,
    required this.total,
    required this.onTap,
  });

  final bool allChosen;
  final int chosen;
  final int total;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final some = chosen > 0 && !allChosen;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(
            children: [
              _SelectionTick(selected: allChosen, partial: some),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  allChosen ? 'Clear all' : 'Select all',
                  style: sfPro(
                    fontSize: AppFontSize.callout,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              Text(
                // Live, and said in words rather than as a bare "2/3", which
                // reads as a score.
                chosen == 0 ? 'None chosen' : '$chosen of $total chosen',
                style: sfPro(
                  fontSize: AppFontSize.caption,
                  fontWeight: FontWeight.w600,
                  color: chosen == 0 ? AppColors.textMuted : AppColors.panicOxblood,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The tick itself: empty, part-chosen (Select all with some rows ticked), or
/// chosen. One widget so the control and the rows cannot drift apart.
class _SelectionTick extends StatelessWidget {
  const _SelectionTick({required this.selected, this.partial = false});

  final bool selected;
  final bool partial;

  @override
  Widget build(BuildContext context) {
    final on = selected || partial;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      width: 24,
      height: 24,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: on ? AppColors.panicOxblood : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.xs),
        border: Border.all(
          color: on ? AppColors.panicOxblood : AppColors.innerStroke,
          width: 1.5,
        ),
      ),
      child: on
          ? Icon(
              partial ? PhosphorIconsBold.minus : PhosphorIconsBold.check,
              size: 15,
              color: Colors.white,
            )
          : null,
    );
  }
}

/// One guard in the picker: photo (or initials), name, number, duty state,
/// and whether they are ticked.
class _GuardRow extends StatelessWidget {
  const _GuardRow({
    required this.guard,
    required this.selected,
    required this.texted,
    required this.onTap,
  });

  final SmsRecipient guard;
  final bool selected;
  final bool texted;
  final VoidCallback? onTap;

  static String _initials(String name) {
    final parts = name.split(RegExp(r'\s+')).where((p) => p.isNotEmpty && RegExp(r'[A-Za-z]').hasMatch(p[0])).toList();
    if (parts.isEmpty) return '#';
    return (parts.first[0] + (parts.length > 1 ? parts.last[0] : '')).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            decoration: BoxDecoration(
              // The chosen row is tinted and edged rather than only ticked:
              // at a glance, in the dark, the shape of the list says how many
              // are chosen without counting ticks.
              color: selected ? AppColors.panicOxblood.withValues(alpha: 0.06) : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: selected ? AppColors.panicOxblood.withValues(alpha: 0.45) : Colors.transparent,
              ),
            ),
            child: Row(
              children: [
                _GuardAvatar(photoUrl: guard.photoUrl, initials: _initials(guard.label)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        guard.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: sfPro(
                          fontSize: AppFontSize.callout,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          // Flexible, like the number beside it. Everything in
                          // this Row used to be free to take its natural width
                          // except the number, so on a narrow phone the pill
                          // alone could overrun the row and paint the striped
                          // overflow band — which in release is not an
                          // exception, just a broken-looking row nobody is
                          // told about. Both children can now give way.
                          Flexible(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                              decoration: BoxDecoration(
                                color: texted
                                    ? AppColors.success.withValues(alpha: 0.12)
                                    : AppColors.primaryDark.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(AppRadius.pill),
                              ),
                              child: Text(
                                texted ? 'Texted' : 'Guardhouse',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: sfPro(
                                  fontSize: AppFontSize.micro,
                                  fontWeight: FontWeight.w700,
                                  color: texted ? AppColors.success : AppColors.primaryDark,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              guard.number,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: sfPro(fontSize: AppFontSize.caption, color: AppColors.textMuted),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _SelectionTick(selected: selected),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A guard's photo, or their initials.
///
/// ── WHY THE URL IS MIRRORED AND NOT READ LIVE ────────────────────
///
/// Two reasons, and either on its own would be enough. A resident may not
/// read `users/{uid}` — firestore.rules makes a guard's account owner-or-
/// admin — so there is no live document here to listen to. And this screen
/// exists for the moment the phone has no connection, when a listener would
/// have nothing to deliver anyway.
///
/// So the portal copies the guard's current photo into the recipients mirror
/// the app already reads and caches, and this draws whatever arrived with it.
/// A guard who has set no photo, or a line like "Main gate" that is a handset
/// rather than a person, falls back to initials — which is most of them.
class _GuardAvatar extends StatelessWidget {
  const _GuardAvatar({required this.photoUrl, required this.initials});

  final String? photoUrl;
  final String initials;

  @override
  Widget build(BuildContext context) {
    final fallback = Text(
      initials,
      style: sfPro(
        fontSize: AppFontSize.body,
        fontWeight: FontWeight.w700,
        color: AppColors.panicOxblood,
      ),
    );
    return Container(
      width: 42,
      height: 42,
      alignment: Alignment.center,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.panicOxblood.withValues(alpha: 0.10),
        border: Border.all(color: AppColors.panicOxblood.withValues(alpha: 0.25)),
      ),
      child: photoUrl == null
          ? fallback
          : Image.network(
              photoUrl!,
              width: 42,
              height: 42,
              fit: BoxFit.cover,
              // Offline this throws at once and the initials show, which is
              // the same thing the resident would have seen before.
              errorBuilder: (_, __, ___) => Center(child: fallback),
              loadingBuilder: (context, child, progress) =>
                  progress == null ? child : Center(child: fallback),
            ),
    );
  }
}

/// The live tracker: three steps, each ticked only by something a person
/// actually did to the alert document.
///
///   1. Received by the guardhouse   (the write reached the server)
///   2. Acknowledged by `officer`  (an operator pressed Dispatch)
///   3. Responder on the way         (shown only once step 2 is true)
///      then Marked resolved         (an operator closed it out)
///
/// No ETA, no "en route" before anyone has acknowledged, and no step that
/// advances on a timer. See the class note on [SosAlertStatus].
class _SosTracker extends StatelessWidget {
  const _SosTracker({required this.status, required this.delivered});

  final SosAlertStatus status;

  /// The sheet's own phase says delivered: the dispatch got a server ack, or
  /// the live feed has since confirmed it. That ticks step 1 before the first
  /// snapshot arrives, since the dispatch itself already proved it.
  final bool delivered;

  @override
  Widget build(BuildContext context) {
    final received = delivered || status.serverAcknowledged;
    final who = status.respondedBy ?? 'an officer';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _TrackerStep(
          done: received,
          label: received ? 'Received by the guardhouse' : 'Waiting for signal',
        ),
        _TrackerStep(
          done: status.responded,
          label: status.responded
              ? 'Acknowledged by $who'
              : 'Waiting for an officer to acknowledge',
        ),
        if (status.resolved)
          const _TrackerStep(done: true, label: 'Marked resolved')
        else if (status.responded)
          const _TrackerStep(done: false, label: 'Responder on the way'),
      ],
    );
  }
}

class _TrackerStep extends StatelessWidget {
  const _TrackerStep({required this.done, required this.label});

  final bool done;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A filled tick for what has happened, a hollow ring for what has
          // not. Cross-faded (180ms) so a step completing reads as a change
          // rather than a redraw.
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: Icon(
              done ? PhosphorIconsFill.checkCircle : PhosphorIconsBold.circle,
              key: ValueKey(done),
              size: 18,
              color: done ? AppColors.success : AppColors.textMuted,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: sfPro(
                fontSize: AppFontSize.body,
                fontWeight: done ? FontWeight.w600 : FontWeight.w400,
                color: done ? AppColors.textPrimary : AppColors.textSecondary,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Cancel, guarded by a one-second hold.
///
/// A plain tap would be the wrong control here. The failure that matters is not
/// "the resident could not cancel quickly enough" — they have five seconds and
/// the button is the largest thing on the sheet. It is a false cancel: a
/// knuckle, a pocket, a grab at the phone during the emergency the alert was
/// raised for. A hold cannot be produced by any of those.
class _HoldToCancelButton extends StatelessWidget {
  const _HoldToCancelButton({required this.hold});

  final AnimationController hold;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => hold.forward(),
      onTapUp: (_) => hold.reverse(),
      onTapCancel: () => hold.reverse(),
      child: Semantics(
        button: true,
        label: 'Cancel emergency alert. Press and hold for one second.',
        child: AnimatedBuilder(
          animation: hold,
          builder: (context, _) {
            // ── DARK BUTTON, WHITE LABEL, BOTH STATES ───────────────────────
            // Was slate-900 text on a near-white button, with the red fill
            // sweeping UNDER the label — so "Keep holding…", the one word
            // that matters mid-gesture, sat dark-on-red at about 3:1. A
            // slate-900 base with white text clears 17:1, and white on the
            // red fill still clears 4.8:1, so the label is legible wherever
            // the sweep has reached.
            return Container(
              height: 56, // comfortably over the 48px minimum
              decoration: BoxDecoration(
                color: AppColors.textPrimary,
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  // The fill IS the progress indicator — it sweeps left to
                  // right and the cancel lands when it reaches the far edge.
                  FractionallySizedBox(
                    widthFactor: hold.value,
                    child: Container(color: AppColors.panicOxblood),
                  ),
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(PhosphorIconsBold.handPalm,
                            size: 17, color: Colors.white),
                        const SizedBox(width: 8),
                        Text(
                          hold.value > 0 ? 'Keep holding…' : 'Hold to cancel',
                          style: sfPro(
                            fontSize: AppFontSize.headline,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _FlatButton extends StatelessWidget {
  const _FlatButton({
    required this.label,
    required this.background,
    required this.foreground,
    required this.onTap,
  });

  final String label;
  final Color background;
  final Color foreground;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        height: 54,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(AppRadius.sm),
        ),
        child: Text(
          label,
          style: sfPro(
            fontSize: AppFontSize.callout,
            fontWeight: FontWeight.w700,
            color: foreground,
          ),
        ),
      ),
    );
  }
}

/// Depleting arc: a full ring at 5 seconds, empty at 0.
class _RingPainter extends CustomPainter {
  const _RingPainter({required this.progress});

  /// 1.0 at the start of the countdown, 0.0 when it fires.
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 8.0;
    final rect = Offset.zero & size;
    final centre = rect.center;
    final radius = (math.min(size.width, size.height) - stroke) / 2;

    // Neutral track. An 18% red track behind a red arc left the spent part
    // of the ring the same hue as the remaining part, so the time left was
    // only readable by its slightly deeper shade.
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = AppColors.borderNeutral;
    canvas.drawCircle(centre, radius, track);

    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = AppColors.panicOxblood;
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius),
      -math.pi / 2, // twelve o'clock
      2 * math.pi * progress.clamp(0.0, 1.0),
      false,
      arc,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) => old.progress != progress;
}
