# AGENTS.md

Flutter macOS VoIP softphone (SIP) using PJSIP via Dart FFI. Comments in code are in Russian.

## Commands

- `flutter analyze` — lint/typecheck. ~200 pre-existing `avoid_print` infos and unused_field warnings in generated bindings are expected; only worry about NEW errors/warnings (baseline check: `git stash && flutter analyze | grep -cE "warning •|error •"`).
- `flutter build macos --release` — release build. Output: `build/macos/Build/Products/Release/siplogo.app`.
- `flutter test` — the default `test/widget_test.dart` is a stale template counter test and FAILS against the real app; don't trust it as a signal.
- Bindings codegen: `dart run ffigen --config ffigen.yaml` — requires a locally built pjproject-2.17 tree; `ffigen.yaml` contains hardcoded `/Users/jocker/...` paths that must be adjusted per machine.

## Architecture

- `lib/main.dart` — app entrypoint; creates the single `SipService` instance and initializes flutter_local_notifications.
- `lib/sip_service.dart` — all PJSIP integration: dylib loading, UA init, callbacks, call state machine. Global top-level state (`_activeCallId`, `_isMuted`, `_lastCallState`) drives broadcast streams (`sipCallStateStream`, `sipRegistrationStatus`) consumed by UI.
- `lib/pjsip_bindings.dart` — GENERATED, do not hand-edit; regenerate via ffigen.
- `lib/pjsip_binder.dart` — legacy/unused duplicate of the dylib-loading logic (only instantiated in main.dart, not actually used for calls); real loading is in `SipService.initAndStart`.
- `lib/screens/` — UI (register, dialpad, contacts, call). `call_screen.dart` has a global `_isCallScreenOpen` flag guarding single-open via `showCallScreen()`; pass `peerName:` there when the name is already known (contacts screen) to skip the async contacts lookup.
- `lib/utils/contacts_manager.dart` — contacts stored in SharedPreferences as JSON (`sip_contacts` key); static `nameForNumber()` does digits-only lookup.
- `lib/utils/ringtone_player.dart` — incoming-call ringtone; started/stopped by call screen based on state.
- `lib/notifications/test_notification.dart` — notification test helper.
- `macos/libs/libpjsua2.dylib` — prebuilt native lib. At runtime it is loaded from `$EXE/../Frameworks/libpjsua2.dylib` (see `SipService.initAndStart`), so the dylib must be embedded in the app bundle via Xcode (Embed Frameworks).
- `thirdparty/` — vendored pjproject-2.17 and mbedtls-3.6.7 sources used to build the dylib; `Build.md` has the exact clang link command and configure flags.
- `build_deps.py` — helper script with hardcoded `/Users/jocker/...` paths; not portable as-is.

## Gotchas

- Call state is communicated as Russian string labels ("Разговор", "Входящий вызов...", "Вызываю...", "Завершен") — some UI code still compares these strings literally; prefer the semantic getters on `SipCallState` (`isEstablished`, `isDisconnected`, `isRinging`, backed by numeric `stateCode`) which survive label changes.
- Global call-lifecycle guard: `isCallActive` (top-level getter in sip_service.dart) — `_activeCallId != -1 && !_lastCallState.isDisconnected`. Contacts/dialpad block new calls with it (showing "Звонок уже идёт" snackbar) and `showCallScreen()` refuses to open when it's false. Keep new call-initiation paths guarded by it.
- `toggleMute`/`toggleVideo` emit new `SipCallState` events through the same broadcast stream; any UI listener that resets state on every event (e.g. call timer) must use edge detection, not per-event handling.
- FFI callbacks are `NativeCallable.listener` stored on the SipService instance to keep GC from collecting them; new callbacks must be stored the same way.
- Audio mute is implemented via conf-bridge surgery (`pjsua_conf_disconnect/connect` on the call's conf slot), not a PJSIP mute API. The conf slot is captured in `dartOnCallMediaState`; check it != -1 before use.
- PJSIP core is a singleton (`_isInitialized` static); `terminate()` calls `pjsua_destroy()` which cannot be restarted in-process.
- Native dylib rebuild steps live in `Build.md` (mbedtls -> pjproject configure -> force_load link). README.md has an older/duplicate flow.

## TODO

Таймер сбрасывается при переходе со звонка и обратно
сделать нормальный переход между экраном звонка и остальными